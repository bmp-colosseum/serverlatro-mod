-- Playing a hand and everything that scores: sending the play to the server, showing the money it earns, and drawing the accepted play.
-- The server decides the score; this file only sends the play and draws what comes back.
--
-- Technical notes:
-- Owns server_play, money rendering (render_money / queue_money_render) and its fingerprints, the play frame (F.play_accepted_render, the
-- renderer's accepted play), the post-play redraw strip (EventManager.add_event) and the discard / round-end stream helpers. The old
-- hooks on the game's own play, evaluate_play, cleanup and score-row steps are gone (W3).
-- Shape: `return function(S, F, ctx) ... return M end`; see lib/transport.lua for the conventions.

return function(S, F, ctx) --@wrap
local log, ServerDriven, messages = ctx.log, ctx.ServerDriven, ctx.messages --@wrap
local BlindCore = ctx.load_lib("lib/render/blind_core.lua") --@wrap
local M = {} --@wrap

local Present = ctx.load_lib("lib/present.lua")
-- The shared flow map (F.flows, built by serverlatro.lua; later slices add their flow files there). A bare spec ctx has no F.flows, so
-- the module falls back to loading what it needs into its own table.
local FLOWS = F.flows or {}

-- the play frame is the game's own G.FUNCS.evaluate_play (called by play_frame, below). effect animations.play keeps ONE group, the
-- un-highlight of the scoring cards (the sink primitive builds it per card and plays it through F.game_call). `Present.fill` is the one row
-- builder; the built rows are NOT run through Present.check_row (its has_key walk would recurse through a native card), the seed rows are
-- checked by effect_animations_play_spec instead.
FLOWS.play = FLOWS.play or ctx.load_lib("lib/effect_animations/play.lua")
local PLAY = FLOWS.play
local PlayCore = ctx.load_lib("lib/render/play_core.lua") -- the facts of one played hand and the cut of its ops by site (pure)
local Check = ctx.load_lib("lib/lovely_check.lua")
-- The play state, shared with the parts in lib/hooks/scoring/ (W.<name>); the on_leave in M.install drops it.
local W = {
	held_creates = nil, -- the uids a staged round-end stream's CREATEs held back from the row fix the screen (a release of exactly these is owed)
	SHOWN_GEN = 0, -- bumped on leave: a queued handShown event of the old run sends nothing
	SHOWING = 0, -- accepted plays whose count-up has not finished (see F.hand_showing)
	SHOWING_SINCE = nil, -- capped like F.player.active (player.HOLD_CAP)
	SHOWING_EVENT = nil, SHOWING_PLACE = nil, -- the newest hand's closing event, and its place in the queue when the cap last looked
	P3_MARKS = {},
	hook_uids = {},
	hook_seen = false, -- the patch's decider branch ran (the runtime check's marker); reset on leave
	sink_seen = false, -- vanilla's draw_from_play_to_discard asked the sink decider; reset on leave
	moved_now = nil, -- uids the press really moved (set by M.hook_target when it returns a card); the table the play rewrite reads (opts.press_moved)
	press_totals = nil, -- { total = the server's dollars for this press, by_n = { [n] = per-card amounts } }, set per play, read by BB.tooth_dollars
	tooth_seen = false, -- the patch's decider branch ran (the runtime check's marker); reset on leave
	PRESS = nil, -- { pre_view, landed, cancelled, rendered, tail, res, destroyed }: the press in flight (one at a time: the action add-on refuses a second)
	ACTIVE = nil, FLIGHT = nil,
}
W.PLAY, W.PlayCore, W.Present, W.ServerDriven, W.log, W.BlindCore, W.Check = PLAY, PlayCore, Present, ServerDriven, log, BlindCore, Check
W.queue_place = ctx.load_lib("lib/queue_place.lua")
ctx.load_lib("lib/hooks/scoring/money.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/hooks/scoring/press.lua")(S, F, ctx, M, W)
local create_uids, install_play_primitives = W.create_uids, W.install_play_primitives

function M.install() --@wrap
	local primitives_ok = false -- set once the play primitives are registered (below)
	-- a leave / re-auth drops the player's tagged events (the effect animations that release the play frame's marks): release them here
	ctx.on_leave(function() W.SHOWN_GEN = W.SHOWN_GEN + 1; W.SHOWING = 0; W.held_creates = nil; W.hook_uids = {}; W.moved_now = nil; W.press_totals = nil; W.hook_seen = false; W.tooth_seen = false; W.sink_seen = false; F.press_cancel(); M.play_disarm(); M.release_marks() end)
	if ctx.on_reauth then ctx.on_reauth(function() M.release_marks() end) end
	-- a native run start: the old run's cards must not stay referenced from the marks list
	if F.player and F.player.on_run_start then F.player.on_run_start(function() M.release_marks() end) end
	primitives_ok = install_play_primitives()
	BB.tooth_dollars = M.tooth_dollars -- the decider of the lovely patch round.tooth_dollars (blind.lua Blind:press_play)
	BB.hook_target = M.hook_target -- the decider of the lovely patch round.hook_target (blind.lua Blind:press_play)
	BB.press_token, BB.press_gate, BB.press_blind, BB.press_frame = M.press_token, M.press_gate, M.press_blind, M.press_frame -- the deciders of lovely/press.toml
	BB.press_tail_queued, BB.play_destroys, BB.press_released = M.press_tail_queued, M.play_destroys, M.press_released
	BB.play_eval, BB.play_flight, BB.play_blind, BB.play_modify = M.play_eval, M.play_flight, M.play_blind, M.play_modify -- the deciders of lovely/evalplay.toml
	if not primitives_ok then log.warn("[PLAY] the play frame's primitives are not installed: a play is refused on screen, native scoring never runs") end

	-- The play frame (entry point 1): online, NO CARD AND NO JOKER IS EVER SCORED NATIVELY. The accepted reply's steps is planned, the
	-- game's own evaluate_play is called with the reply's facts (M.native_play) and the planned ops are emitted through the event player at
	-- its sites; the Hook's discard leads, the destroyed played cards carry their shattered / destroyed flag BEFORE this call returns, the
	-- game's own line eases the round score to the reply view's roundScore and the player eases the money to the reply view's money: one
	-- author of each. pre_view = the view the play was sent against (captured by the renderer's press before
	-- send_action); view = the reply's own. play_frame is the ONE play-accept body (the renderer's play_accepted, F.play_accepted_render):
	-- no presentation table / a player failure is a loud refusal on screen and in the log, never a native fallback.
	local function play_frame()
		local money_due, apply_due = false, false
		local shown_due = false -- an accepted play in a PvP blind: send handShown behind its count-up
		local showing_due = false -- any accepted play: SHOWING is held until the event behind its count-up
		local counter_view -- the reply view whose counters the backstop re-asserts after the play (F.queue_counter_sync)
		local held -- the uids of the reply's CREATEs held back from the row fixes the screen: released behind the stream
		S.INFLIGHT_UIDS = {} -- the played cards are in native's G.play now: the pre-fetched action is consumed
		if S.ONLINE and S.CONN and G.play and G.play.cards then
			pcall(function()
				local res = S.PENDING_PLAY
				S.PENDING_PLAY = nil
				-- the play frame NEVER sends: the renderer's press action already carried the play. No result here means this
				-- was reached without that action; say so loudly and send nothing from a frame.
				if not res then
					log.warn("[PLAY] play frame without a pre-fetched server result; nothing sent")
					F.logln("play: no server response"); return
				end
				if not res.accepted then
					F.logln("play REJECTED: " .. tostring(res.rejection) .. (res.reason and (" (reason=" .. res.reason.key .. ")") or ""))
					F.popup("REJECTED: " .. tostring(res.rejection), G.C.RED)
					return
				end
				-- every accepted play in a match is shown when its count-up is done: the server holds back what the hand decides (a PvP score,
				-- a failed blind's life, death and match end) until then, so an ordinary blind must not wait for the deadline estimate
				shown_due = S.MATCH ~= nil and res.pre_view ~= nil
				showing_due = true; W.SHOWING = W.SHOWING + 1
				local pl = F.player
				local plays = pl ~= nil and pl.animation_steps ~= nil and pl.emit ~= nil and pl.has_present ~= nil and pl.has_present() == true and primitives_ok
				if not plays then
					log.warn("[PLAY] play without the event player / presentation table: refused, native scoring never runs")
					F.logln("play: RENDER REFUSED (no event player or presentation table); native scoring is not an option here")
					F.popup("CAN'T RENDER THIS PLAY", G.C.RED)
					-- the server ACCEPTED this play: its reply view is the truth whatever the screen can voice, taken in before the refusal
					-- (a refusal that left the old view would strand the native hand on a hand the server has already played)
					if res.view and F.view_take_update(res.view) then pcall(F.apply_view, res.view) end
					return
				end
				-- the server is the only creator: its CREATEs of this play are held back from the row fixes the screen and made on their effect animation
				held = create_uids(res.replay)
				if #held > 0 then F.wait_for_animation_creates(held) end
				local pre_view = res.pre_view or { money = res.money_before }
				local emitted = false
				local entries
				entries, pre_view = M.without_press_dollars(res.replay or {}, pre_view, res.press_paid) -- The Tooth's press already eased its dollars
				local stream = { kind = "play", entries = entries, events = {} }
				local pok, perr = pcall(function()
					local pview = M.play_money_view(res.view, res.roundEndReplay)
					-- the jokers' non-scoring answers of the per-card step (Core.CONTEXT.individual) come from vanilla's own walk: the index of this
					-- reply is open while the player's walk ops run (they run synchronously inside emit) and reported once it has
					local jc = F.joker_calc
					if jc then jc.begin(stream.entries, pview, pre_view, nil) end
					local ops = (pl.animation_steps_carried or pl.animation_steps)(stream, pview, pre_view)
					local eok, eerr = pcall(function()
						local segs, facts = M.play_ops(ops, stream.entries, pview, pre_view, { press_moved = res.press_moved })
						M.native_play(pl, segs, facts)
					end)
					if jc then jc.finish() end
					if not eok then error(eerr, 0) end
				end)
				emitted = pok
				if not pok then
					-- nothing eases the round score now: one recovery event lands the server's value (money: money_due below renders
					-- the absolute difference behind it), so the blind is still won on screen
					log.warn("[PLAY] the event player failed on the play stream: " .. tostring(perr))
					F.logln("play: RENDER FAILED " .. tostring(perr)) -- log only: the recovery event lands the server's score, nothing the player can do changes
					local target = res.view and tonumber(res.view.roundScore)
					if target ~= nil and G.E_MANAGER and Event then
						F.bb_event(Event({ trigger = "immediate", slatro_tag = "play_recovery", no_delete = true, func = function()
							if G.GAME then
								G.GAME.chips = target
								local nf = rawget(_G, "number_format")
								if nf then G.GAME.chips_text = nf(target) end
							end
							return true
						end }))
					elseif target ~= nil and G.GAME then
						G.GAME.chips = target
					else
						F.problem_feed("game_fault", "The shown score may be wrong: the play could not be drawn") -- no recovery was possible: the screen's score stays wrong, so the player is told
					end
				end
				local hs = (res.chips or 0) * (res.mult or 0)
				F.logln(string.format("play -> SERVER %s x %s = %g [round %s] handsLeft=%s",
					tostring(res.chips), tostring(res.mult), hs, tostring(res.score), tostring(res.handsLeft)))
				counter_view = res.view; if F.render then F.render.renderer.take_update(counter_view) end
				-- ONE MONEY AUTHOR: the player eases each DOLLARS effect animation and cleanups to the reply's money (it needs the pre-view's baseline)
				money_due = not (emitted and tonumber(pre_view.money) ~= nil)
				if res.handsLeft == 0 then F.logln("server: blind hands exhausted -> server decides win/lose, native renders it") end
				-- A play can GRANT things server-side (8-Ball/Vagabond/Seance consumables, joker spawns): the rows render on apply_view.
				-- The player's drain applies the view behind its effect animations; a play it did not emit applies it behind native's chain.
				apply_due = not emitted
			end)
		end
		if not (S.ONLINE and S.CONN and G.play and G.play.cards) then
			log.warn("[PLAY] render-only play without a connection / online run: nothing rendered")
		end
		if held and #held > 0 and G.E_MANAGER and Event then
			-- the holds end behind the stream (the player's drain applies the view); the row renders what it did not make
			F.bb_event(Event({ trigger = "immediate", slatro_tag = "steps_playback",
				func = function() pcall(F.release_creates, held); return true end }))
		elseif held and #held > 0 then
			pcall(F.release_creates, held)
		end
		-- handShown: the count-up of this accepted PvP hand is done once everything queued so far has drained; the server holds the
		-- hand's score from the opponent until this (fire-and-forget, any reply ignorable). One event per play_frame = once per hand.
		if showing_due then
			local gen = W.SHOWN_GEN
			local started_at = G and G.TIMERS and G.TIMERS.REAL
			local function send_hand_shown()
				if gen ~= W.SHOWN_GEN then return end -- the run was left: its count went with it
				if shown_due and S.MATCH ~= nil and S.CONN then
					-- the one place the hold ends on our side: a count-up that waited under the pause menu reports late, and this line says by how long
					local real = G and G.TIMERS and G.TIMERS.REAL
					log.info("[HOLD] count-up finished: handShown sent" .. (real and started_at and (" " .. string.format("%.1f", real - started_at) .. " s after the hand started") or ""))
					pcall(F.send_fire, "handShown")
				end
			end
			-- WHERE the send waits: BMP sends from the frame after vanilla's own HAND_PLAYED release (press.tail_release), behind the scoring and
			-- the cards' trip to the discard. A play that has vanilla's tail queued leaves the send to that release (M.press_released); a play
			-- with no tail (a bare rig) sends from the event behind its count-up.
			local tok = W.PRESS
			local at_release = shown_due and tok ~= nil and tok.tail == true and not tok.released
			if at_release then tok.send_shown = send_hand_shown end
			local function shown()
				if gen ~= W.SHOWN_GEN then return end -- the run was left: its count went with it
				W.SHOWING = math.max(0, W.SHOWING - 1)
				local R = F.render and F.render.renderer
				if R and R.hand_shown then pcall(R.hand_shown) end -- the hand total a play reply held back (renderer take in)
				if not at_release then send_hand_shown() end
			end
			if G.E_MANAGER and Event then
				W.SHOWING_EVENT = Event({ trigger = "immediate", slatro_tag = "hand_shown", no_delete = true, func = function() shown(); return true end })
				F.bb_event(W.SHOWING_EVENT)
				W.SHOWING_PLACE = W.queue_place(W.SHOWING_EVENT)
			else
				shown()
			end
		end
		-- a won blind's settleRound goes out as this count-up ends, under the slide to the discard (lib/render/roundend.lua M.prefetch_settle)
		if counter_view and G.E_MANAGER and Event then
			F.bb_event(Event({ trigger = "immediate", slatro_tag = "settle_prefetch",
				func = function() local RE = F.render and F.render.roundend; if RE and RE.prefetch_settle then pcall(RE.prefetch_settle, counter_view) end; return true end }))
		end
		if money_due then F.queue_money_render(counter_view) end -- after native's scoring chain (G12 double count)
		if counter_view then F.queue_counter_sync(counter_view) end -- behind the player's effect animations, never ahead of them
		if apply_due and G.E_MANAGER and Event then
			F.bb_event(Event({ trigger = "after", delay = 0.5, blocking = false, slatro_tag = "post_play_apply",
				func = function() pcall(function() if S.VIEW == counter_view then F.apply_view(counter_view) end end); return true end }))
		end
	end
	-- the renderer's accepted play (lib/render/renderer.lua): the same body; the game's evaluate_play is called from it, active
	F.play_accepted_render = function() return play_frame() end
end --@wrap

M.test_exports = { --@wrap
	render_money = function(m) F.render_money(m) end,
	create_op = M.create_op,
	create_entrance = M.create_entrance,
	after_animations_round_end = M.after_animations_round_end,
	clear_round_end = M.clear_round_end,
} --@wrap

return M --@wrap
end --@wrap
