-- The round-end and cash-out screen. The server decides the outcome; this file only draws it.
-- Won, lost, saved, PvP result, win choice and match over are all shown from the server's data.
--
-- Technical notes:
-- Loaded by serverlatro.lua after the renderer (its add-ons sit outside the renderer's). A plain chunk: `local S, F, ctx = ...` ...
-- `return M` (F.load_render_modules calls chunk(S, F, ctx)).
-- The server decides the round outcome; this module only DRAWS it. When lib/render/screen_areas.lua names `roundend` as a site's screen
-- area, a game-started end_round / evaluate_round / get_end_of_round_effect / draw_from_hand_to_discard call never runs its body (each
-- add-on answers nil), so nothing in the game decides win, loss, ante or money. While this module owns the screen no other writer snaps the
-- hand or the money; the event player is the ONE money author.
--   begin        the gate in update_new_round: settleRound is sent ONCE (through the action add-on's own queue; a refusal is shown and the
--                screen stays, it never draws past a cleanup the server did not accept) when the view still carries the window. Then ONE
--                call of the game's own end_round, with every decision in it answered from the reply (native_round_end below): the walk,
--                the held-card pass through the event player, the sweeps, the Boss block, then the screen label (ROUND_EVAL, or GAME_OVER
--                for a lost run / match).
--   eval         the gate in update_round_eval: the eval UIBox is built here, its rows emitted through the game's add_round_eval_row (a row
--                drawer; its body answers nothing) from Core.eval_rows(view); the red MAX label comes from cashOutCapped.
--   cash_out     the button: F.action("cashOut"). On accept, the reply's view is taken in (renderer.take_update + F.apply_server_writes),
--                the eval slides away, the label becomes SHOP, and the reply's stream plays through F.player.animation_steps/emit from the
--                view before the reply (the player eases the money). A refusal goes through renderer.refuse: eval kept, money untouched.
--   scenes       F.render_scene.cashout / .roundend (view, animation steps): a reconnect rebuilds the eval from the view alone (no stream).
--   enter        M.enter(pre_view, view[, entries]): a round end reached from a push (PV, run_end) starts the same begin gate.
-- CLASS: the game decides the round outcome by proxy (the chips-lift in run.lua, pvp_decision_inputs in sync.lua); here the outcome is
-- answered from the server's view. (Fix round 1, same class: two writers of one row -> claims; the client moving on without the reply ->
-- cleanup through the action queue and drawing only an accepted reply.)
-- Legacy lib/hooks/** dependencies that W3 must sequence around: F.clear_round_end (hooks/scoring.lua, the stream's holds), F.pop_eval_tags
-- (hooks/run.lua, the tags row = P5a), F.match_cashout_blocked (hooks/match.lua, the popup only), and the action / sync / player add-ons
-- (not hooks). The shop gate, the tags screen repair, voice_reply and match_is_over are no longer read here.

local S, F, ctx = ...  -- the render-module chunk contract: F.load_render_modules calls chunk(S, F, ctx)
local log = ctx.log
local Core = ctx.load_lib("lib/render/roundend_core.lua")
local ScreenAreas = ctx.load_lib("lib/render/screen_areas.lua")
local ROUND_END = ctx.load_lib("lib/effect_animations/round_end.lua")
local Present = ctx.load_lib("lib/present.lua")
local Census = ctx.load_lib("lib/census.lua")
local CensusCore = ctx.load_lib("lib/census_core.lua")
local DEEP_CENSUS = os.getenv("BBR_CENSUS") == "1" -- the whole-graph census at round end: off unless a leak hunt asks (see finish)
local census_prev = nil -- the previous round end's group counts (reset when a run is left)

local M = { stats = { begins = 0, evals = 0, cash_outs = 0, refusals = 0, streams = 0, cleanups = 0, stall_ms = nil, stall_log = {} } }

local staged = nil -- { entries, pre_view, view }: the stream of the play reply (the round end's held-card pass)
local entered_with_stream = nil -- the view whose round end was entered WITH its stream: a push of the same round that carries it again stages nothing (M.round_entered)
-- THE ONE LATCH of a round end: the view of the round end now RUNNING (its begin ran, its Cash Out not yet taken, the run not left or restarted).
-- Its identity is the blind (ante + blind key). The begin gate (update_new_round -> M.begin) and the push / refusal entry (M.enter) are two
-- CARRIERS of one round end; neither decides alone: the first to arrive starts it, every later arrival of the same blind only hands its view
-- and its stream to the one running (M.join), and never builds a scene over it.
--   CLASS: two deciders of "this blind's round end starts" (the begin gate on a view that moved to the round-end screen area, and the push /
--   refusal entry), each acting on its own with its own latch (begun / round_open); there is one latch and one start now.
local round_open = nil
-- The stood PvP blind (its PVP_PENDING view) whose stand (wait text, held pass, sweep) is owed to its round end; the begin plays it, whichever
-- carrier starts the round end. Recorded by the hand-off (M.stand_eval) and by the entry that carries the stood pre-view.
local stand_owed = nil
local emitting = false -- my own add_round_eval_row calls: the native row body runs

local function now_ms() return (os.clock() or 0) * 1000 end
local function real_s() return (G and G.TIMERS and G.TIMERS.REAL) or os.clock() or 0 end -- the render clock, seconds (the dwell effect animation)

local owned = ScreenAreas.owned_by("roundend", S) -- owned(site, subject): the taken in view's screen area of the site is this module

local function ev(trigger, delay, func, blocking)
	if not Event then func(); return end
	F.bb_event(Event({ trigger = trigger, delay = delay, blocking = blocking, blockable = blocking, func = func }))
end

local function state(name) return G and G.STATES and G.STATES[name] end

local function stood_pvp(view) return S.ONLINE and type(view) == "table" and view.inPvpBlind == true and view.phase == "PVP_PENDING" end

-- the stream of a play reply, handed over by the renderer's play_accepted before the state flips
-- the stream held for the next round end (nil when none): a caller that enters the scene itself hands it back to enter
function M.after_animations_entries() return staged and staged.entries or nil end
function M.after_animations_events() return staged and staged.events or nil end -- the stream's own events (they travel with its entries)
-- Has the round end of THIS round (same ante and blind) already been entered with its held-card stream? A push that carries the stream again
-- (one held behind a refused action whose reply already answered the blind's end) stages nothing: the stream plays once, in the round end running.
function M.round_entered_with_stream(view) return entered_with_stream ~= nil and Core.same_round(entered_with_stream, view) end

local after_animations_marks = nil -- the targets of the walk-owned DESTROY entries, marked at the stage (see M.after_animations)

-- A reply that carries a round-end stream has its rows laid (rows.apply) BEFORE the round end plays, and that view already lacks a
-- target the round end destroys: mark the walk-owned targets now (lib/calc.lua mark_targets, the setting_blind marking) so the row
-- fix the screen leaves them for the walk. The ONE marker for both carriers of the stream: a play reply (M.after_animations) and a settleRound reply.
local function mark_walk_targets(steps)
	local jc = F.joker_calc
	for _, v in ipairs(after_animations_marks or {}) do if not v.getting_sliced then v.slatro_dissolving = nil end end
	after_animations_marks = nil
	if jc and jc.mark_targets and type(steps) == "table" and #steps > 0 then
		local okm, marks = pcall(jc.mark_targets, steps)
		if okm and type(marks) == "table" and #marks > 0 then after_animations_marks = marks end
	end
end

function M.after_animations(steps, pre_view, view, events)
	mark_walk_targets(steps)
	-- a stream staged from a STOOD blind's pre-view: the stand of that blind (text, held pass, sweep) is owed to its round end, the begin plays it
	if stood_pvp(pre_view) and stood_swept ~= pre_view then stand_owed = pre_view end
	if type(steps) == "table" and #steps > 0 then
		staged = { entries = steps, pre_view = pre_view, view = view, events = events }
	elseif type(pre_view) == "table" and type(view) == "table" then
		-- no stream, but the round end still needs the server's pre-state (the ante effect animation compares it with the reply): entries stay nil
		staged = { entries = nil, pre_view = pre_view, view = view }
	else
		staged = nil
	end
end

-- ---- the round-end stream ----------------------------------------------------------------------------------------------------

-- the "+1 <set>" words of a created card and the colour path its step's style names: the style table's (Present.create_text)
local function create_text_name(key, style)
	local center = G and G.P_CENTERS and key and G.P_CENTERS[key]
	return Present.create_text(center and center.set, rawget(_G, "localize"), style)
end

-- animation steps -> dollars_first -> ROUND_END.shape -> emit. Returns true when the player voiced it.
local function play_stream(entries, view, pre_view, events)
	local pl = F.player
	if not (pl and pl.animation_steps and pl.emit and pl.has_present and pl.has_present()) then return false end
	entries = ROUND_END.order_entries(entries)
	local okp, ops = pcall(pl.animation_steps, { kind = "round_end", entries = entries, events = {} }, view, Core.round_end_pre_view(pre_view, view, entries))
	if not (okp and type(ops) == "table") then log.warn("[ROUNDEND] animation steps failed: " .. tostring(ops)); return false end
	if pl.round_ended then pl.round_ended() end -- the round end leaves native's running popup percent near 1 (utils.lua:2307)
	ops = Core.dollars_first(ops, entries)
	local uids = {}
	for i, c in ipairs(G and G.hand and G.hand.cards or {}) do uids[i] = c.slatro_uid or false end
	ops = ROUND_END.shape(ops, entries, uids, Present.fill, create_text_name)
	-- Vanilla's hand-played speed-up (Game:update, game.lua:2486-2494) grows G.ACC every second the state stays HAND_PLAYED / NEW_ROUND and is zeroed
	-- on a state change. A solo round end starts in a fresh NEW_ROUND (ACC 0); the PvP stand plays inside the last hand's HAND_PLAYED, after the whole
	-- count-up and the settleRound wait, so its popups ran at the grown factor. Every round-end stream starts from the same ACC 0 as solo.
	--   CLASS: the PvP round end inherited the speed-up of a state it did not enter fresh; the pacing start point is now the stream's, not the state's.
	if G then G.ACC = 0 end
	pl.emit(ops, { no_handoff = true }) -- vanilla's end_round has no hand-off frame between the held pass and the hand sweep
	M.stats.streams = M.stats.streams + 1
	return true
end

-- ---- the cards, the blind, the ante -------------------------------------------------------------------------------------------

-- vanilla's delay(t) (functions/misc_functions.lua): a bare timed event on the base queue; nothing to delay without the game
local function delay(t)
	local d = rawget(_G, "delay")
	if d then pcall(d, t) end
end

-- The STAND's hand sweep is VANILLA's own G.FUNCS.draw_from_hand_to_discard (state_events.lua:1131): its cadence, direction, mute /
-- volume pattern and card order are vanilla's. The two deciders inside draw_card are switched off at their source (lovely/round.toml;
-- the stay_flipped add-on), and the function's header gate (lovely/roundend.toml) answers PASS while `sweeping` is set. (The round
-- end's own two sweeps are called by the game's end_round itself.)
--   CLASS: a hand-ported sweep (its own order, its own events queued a frame behind vanilla's) beside vanilla's tuned one: the mechanism
--   is deleted, the vanilla function runs.
local sweeping = false -- my own call of vanilla's draw_from_hand_to_discard: its native body runs (the header gate passes)
local function vanilla_sweep(name)
	local fn = G and G.FUNCS and G.FUNCS[name]
	if type(fn) ~= "function" then return false end
	sweeping = true
	local ok, err = pcall(fn)
	sweeping = false
	if not ok then log.warn("[ROUNDEND] " .. name .. " failed: " .. tostring(err)) end
	return ok
end

-- The ante the round end LEAVES BEHIND is the newest view the store holds, not the view the round end animates: a PvP loss's reply
-- (ante 1) is often followed by the SHOP update (ante 2) before the round end's events run, that update is a different blind so it never
-- joins this round end (M.join), and nothing on the shop path writes the ante again (it stayed 1 until blind select, r475 pvp_solo).
--   CLASS: capturing a view for a deferred step dropped state only a NEWER view carries, when no later apply writes it.
local function landed_ante(view)
	local cur = S.VIEW
	if type(cur) == "table" and type(cur.ante) == "number" then return cur.ante end
	return type(view) == "table" and view.ante or nil
end

local function set_ante(view)
	local ante = landed_ante(view)
	if type(ante) ~= "number" or not (G and G.GAME and G.GAME.round_resets) then return end
	local rr = G.GAME.round_resets
	if rr.ante == ante then return end
	rr.ante = ante
	rr.blind_ante = ante
	pcall(function()
		if G.hand_text_area and G.hand_text_area.ante then G.hand_text_area.ante.config.object:update() end
		if G.HUD then G.HUD:recalculate() end
	end)
end

-- ---- begin: cleanup, stream, sweep, label --------------------------------------------------------------------------------------

local defeat_owed = false -- the blind this round end owes a Blind:defeat: played by the eval, behind its blind row (vanilla evaluate_round)

-- the hand cap and the hands / discards counters are the server's: written back from the view (the Manacle's native change_size(1), a
-- Blind:defeat side effect, never survives). Runs at the label AND again right behind the defeat the eval plays.
local function write_back(view)
	pcall(function()
		local R = F.render.renderer
		if R and R.write_hand_total then R.write_hand_total(view) end -- (the one writer of the hand total)
		local cr = G.GAME and G.GAME.current_round
		if cr then
			if type(view.handsLeft) == "number" then cr.hands_left = view.handsLeft end
			if type(view.discardsLeft) == "number" then cr.discards_left = view.discardsLeft end
		end
	end)
end

local function finish(view, t0)
	local scene = Core.scene(view)
	-- Blind:defeat is part of the EVAL, not of the label: vanilla calls it from evaluate_round (state_events.lua:1135) in a timed event right
	-- behind the blind row, so the chip dissolves while the reward ticks. It is owed here and played by build_eval.
	--   CLASS: the blind's defeat fired before the eval screen existed (a presentation effect animation moved ahead of the screen it belongs to).
	defeat_owed = Core.shows_eval(scene) and G.GAME and G.GAME.blind and G.GAME.blind.defeat and true or false
	if G.GAME then G.GAME.facing_blind = nil end
	set_ante(view)
	-- Blind:defeat's native side effect (The Manacle: G.hand:change_size(1), blind.lua:340-342) is a state write the server owns; the eval
	-- plays the defeat later, so the write-back runs again right behind it (build_eval)
	write_back(view)
	pcall(F.clear_round_end) -- the stream is played: the legacy stage and its holds are let go
	local label = Core.state_label(scene)
	local st = state(label)
	if st then G.STATE, G.STATE_COMPLETE = st, false end
	local ms = now_ms() - t0
	M.stats.stall_ms = ms
	M.stats.stall_log[#M.stats.stall_log + 1] = ms
	F.logln(string.format("[ROUNDEND] %s -> %s (begin to label %.0f ms cpu)", scene, label, ms))
	-- the lagleak probe: the live-object counts at every round end, so a long match's log shows which pile grows (lib/census.lua)
	-- Only the flat counts run by default: the deep walks (which groups grew, box kinds, event sites, table sizes) are one long frame right
	-- before the cash-out screen slides in, which made it jump (lib/census.lua round_end_lines). BBR_CENSUS=1 turns them on for a leak hunt.
	local okc, lines = pcall(function()
		local classes = {}
		if DEEP_CENSUS then
			for _, name in ipairs({ "Card", "CardArea", "UIBox", "UIElement", "Sprite", "AnimatedSprite", "DynaText", "Particles", "Blind", "Moveable", "Node" }) do
				classes[name] = rawget(_G, name)
			end
		end
		local out, counts = Census.round_end_lines(G, S, classes, census_prev, DEEP_CENSUS, function(prev, records)
			local grow, now = CensusCore.grow(prev, records)
			return CensusCore.line(grow), now
		end)
		census_prev = counts
		return out
	end)
	if okc then for _, line in ipairs(lines) do F.logln(line) end end
end

-- vanilla's own walk over the jokers with end_of_round (SMODS.calculate_context, the first thing end_round's 'after' 0.2 event does;
-- lovely roundend.er_walk calls this in its place): each joker's generic calculate (lib/calc.lua) answers from the stream's entries (the
-- origin-JOKER ones Core.context_owned names) and decides nothing; the player skips those entries. game_over is the SERVER's word (a
-- lost or saved blind), never the native chips test.
--   CLASS: a joker's own round-end reaction voiced by the steps player at an effect_animation of its own instead of by vanilla's end_of_round walk.
-- A run-ending round shows none of it: vanilla queues the messages, then sets GAME_OVER in the same call (state_events.lua:114-116) and
-- update_game_over pauses the game (game.lua:3781), so no queued attention text ever plays and the negative / whoosh2 sit at the walk's own
-- frame (the vanilla trace play-todo-list: popup, negative, GAME_OVER all at 7.70 s). The mod sets GAME_OVER behind the stream's events, so a
-- message that does play would hold the game over (8.68 s). The walk of a lost scene (the server's word, Core.scene) therefore runs with SMODS'
-- own no_resolve flag (calculate_context's third argument, utils.lua:2198): the jokers still answer (the entries stay the walk's, never the
-- player's second voice), nothing is shown.
--   CLASS: an effect_animation vanilla queues but never plays (the game-over pause) planned as a played one, holding GAME_OVER behind it.
local function silent_walk(context) return SMODS.calculate_context(context, nil, true) end

local function end_of_round_walk(entries, view, pre_view, eval)
	local jc = F.joker_calc
	if not (jc and jc.arm_native and jc.raise and type(entries) == "table" and #entries > 0) then return end
	local marks = after_animations_marks
	after_animations_marks = nil
	if jc.arm_native("end_of_round", entries, view, pre_view, nil) ~= 0 then
		jc.raise("end_of_round", { game_over = (not eval) or (type(view) == "table" and view.savedBy ~= nil), scoring_hand = {}, full_hand = {} },
			(not eval) and silent_walk or nil)
		jc.walk_done("end_of_round")
	end
	-- a target no joker sliced is the fix the screen's again (the view the round end applies removes it)
	for _, v in ipairs(marks or {}) do if not v.getting_sliced then v.slatro_dissolving = nil end end
end

-- A PvP round end that reaches a player still IN the blind (its timer ran out, or the opponent's result landed first) is vanilla's own
-- end_round: BMP's update_selecting_hand / update_hand_played set G.STATE = NEW_ROUND themselves (MultiplayerPvP ui/game/game_state.lua
-- :228-230, :319-324) and clear end_pvp, so Game:update_new_round's hand -> deck / discard -> deck pair (:233-237, gated on
-- G.STATE ~= NEW_ROUND while update_new_round only runs IN NEW_ROUND) never runs. BMP's recorded timer-out timeline is the proof: hand ->
-- discard (state_events.lua:1058, 8 card1 at 0.27-0.97), then discard -> deck (:1041), ROUND_EVAL, cardFan2 2.88
-- (test/fixtures/pvp/bmp106/timer_out.txt). So no PvP-specific sweep exists here.
--   CLASS: a PvP round-end effect animation modeled from an unreachable branch of BMP's code instead of its recorded timeline; removed (the round end
--   keeps vanilla's order for every scene).

local stood_swept = nil -- the PVP_PENDING view whose stand ran (its held hand went to the discard); let go when its round end begins

-- BMP's text over the play area while a stood blind waits (game_state.lua:195-202 attention_text + localization k_wait_enemy): its wording,
-- scale, hold and offset, in the colour attention_text defaults to. Plain data; stand() passes it to vanilla's attention_text.
M.STAND_WAIT = { text = "Waiting for enemy to finish...", scale = 0.8, hold = 5, offset_y = -1.5 }


-- THE STAND of a PvP blind whose last hand is spent (BMP update_hand_played, game_state.lua:188-214), in BMP's order: the wait text, the
-- held-card pass on the cards still in hand (Gold $, Blue Seal Planet, Mime / Red Seal retriggers: eval_hand_and_jokers), then vanilla's
-- own draw_from_hand_to_discard. BMP runs it for every spent last hand, also when the result is already in. The ONE screen area: the hand-off
-- (M.stand_eval), END PVP (M.stand_sweep) and a round end whose result landed before the hand-off (M.begin) all come here.
local function stand(view, entries, v, pre_view, events)
	stood_swept = view
	stand_owed = nil -- the stand is played: nothing is owed to the round end
	local at, n = rawget(_G, "attention_text"), M.STAND_WAIT
	if at and G and G.play then -- BMP's text hangs on the play area (major = G.play)
		pcall(at, { scale = n.scale, text = n.text, hold = n.hold, align = "cm", offset = { x = 0, y = n.offset_y }, major = G.play })
	end
	if entries ~= nil and #entries > 0 then play_stream(entries, v, pre_view, events) end
	return vanilla_sweep("draw_from_hand_to_discard")
end

-- A round-end stream as its two screen areas: the HELD pass (the server's own phase tag on each held-card entry: Gold $, Blue Seal Planet, the
-- retriggers) is the stand's, the rest (the jokers' end of round) is end_round's. `held_view` = the view the held pass animation step lists to: the
-- reply's money less what the rest still has to pay. New lists; the entries are not copied.
local function split_held(entries, view)
	local held, rest = {}, {}
	for _, e in ipairs(type(entries) == "table" and entries or {}) do
		if type(e) == "table" and e.phase == "HELD" then held[#held + 1] = e else rest[#rest + 1] = e end
	end
	local held_view = {}
	for k, val in pairs(type(view) == "table" and view or {}) do held_view[k] = val end
	if type(held_view.money) == "number" then held_view.money = held_view.money - Core.entries_dollars(rest) end
	return held, rest, held_view
end

-- A stood PvP blind (its last hand was played, or END PVP): the stand, at that moment, long before the round result. Once per stood view.
function M.stand_sweep(view)
	if not stood_pvp(view) then return false end
	if stood_swept == view then return false end
	-- the held pass is staged by the stand-eval reply (M.stand_eval, roundEndReplay) or by a still-stood push that landed first (pvp_wait held
	-- branch); this is its one player. One screen area: the round end finds nothing
	-- left staged to play.
	local st = staged
	local entries = st and st.entries
	if st then st.entries = nil end
	return stand(view, entries, st and st.view or view, st and st.pre_view, st and st.events)
end

-- The stand's held-card pass is OWED by the server until this eval (the player may still reorder jokers: BMP evaluates after the count-up,
-- game_state.lua:188-214): the hand-off sends ONE settleRound for it, then plays its stream and sweeps. A view that owes nothing (the pass
-- already paid, or a push took the round end) only sweeps. The reply's stream is staged by THIS function and consumed at once: the single stager.
--   CLASS: the held pass paid inside the play action closed the reorder window that joker-reorder player tech needs.
function M.stand_eval(view)
	if not stood_pvp(view) then return false end
	if stood_swept == view or not (Core.needs_cleanup(view)) then return M.stand_sweep(view) end
	stand_owed = view -- the held pass is the server's to settle: whichever carrier starts the round end plays the stand (even a refused reply's)
	local function done(r)
		-- An accepted reply only. A refusal (alreadySettled: the opponent's finish cleaned up the round while this eval was on the messages) or no
		-- reply stages nothing and sweeps nothing: the server's transition out of PVP_PENDING owns the stand (begin's owed stand, or
		-- pvp_wait's held branch for a decided match), held effect animations THEN the sweep. Sweeping here sent the hand away first and played the
		-- held effect animations over an empty hand (Mime popped off with no cards).
		--   CLASS: two writers of ONE stand (this refusal path and the round end's owed stand); the refusal's writer is removed, the stand
		--   has one screen area: the server's transition out of PVP_PENDING.
		if type(r) == "table" and r.accepted and r.view then
			local R = F.render.renderer
			if R and R.take_update then R.take_update(r.view) else F.view_take_update(r.view) end
			-- the stream rides the reply, or a push that landed first (pvp_wait staged it): the reply never erases a staged pass
			local carried = staged and staged.entries
			local own = type(r.roundEndReplay) == "table" and #r.roundEndReplay > 0 and r.roundEndReplay or nil
			M.after_animations(own or carried, view, r.view, r.events)
			M.stand_sweep(S.VIEW)
		end
	end
	-- (the opponent's finish can cleanup the round while this eval is on the messages: the server answers alreadySettled, or staleScreen when
	-- the shop is already up, or matchOver when it decided the match; none of them is a problem to show)
	local began = F.action("settleRound", "", done, { label = "standEval", quiet_reasons = { alreadySettled = true, staleScreen = true, matchOver = true },
		guard = function(v) if Core.needs_cleanup(v) then return true end return false, "ROUND ALREADY SETTLED" end,
		undo_press = function(r) done(r) end })
	if began == false then return M.stand_sweep(view) end
	return true
end

-- ---- the round end is the game's own end_round ---------------------------------------------------------------------------------
-- The mod calls end_round ONCE per server round end and types none of its skeleton (the 'after' 0.2 event, the win_game event, the
-- sweeps, the Boss block's delay / ease_ante / delay, the 'after' 0.3 ROUND_EVAL event: the SMODS-patched body, BMP's inserts included).
-- Every DECIDER in that body is a lovely gate (lovely/roundend.toml roundend.er_*) answered from ACTIVE, the reply's facts captured before the
-- call (Core.round_end_facts: server against server); the hooks below are what the gates call.
--   CLASS: a hand-written copy of a vanilla / SMODS presentation chain drifts from the function it copied. The copy is deleted.
local Check = ctx.load_lib("lib/lovely_check.lua")
local ACTIVE = nil -- the active round end, from the call to its tail / lost hook: the facts plus what the hooks play
local own_call = false -- one shot: the next end_round call is the mod's own (the end_round add-on passes it to the game's body)
local function mine(r) return r ~= nil and r == ACTIVE end

-- lovely roundend.end_round: ACTIVE for the mod's own call, once (a later native-initiated call that reaches the body finds nil)
function M.round_end()
	local r = ACTIVE
	if not (r and r.fresh and S.ONLINE) then return nil end
	r.fresh = nil
	return r
end

-- The markers the path just taken must have set (lib/lovely_check.lua ER_*) sit in event bodies, so a pattern that stopped matching
-- is only visible now: native decided a line the server owns. Said through the frame-200 check's own line and plate.
local function check_gates(...)
	local seen = {}
	for _, list in ipairs({ ... }) do for _, id in ipairs(list) do seen[id] = true end end
	local msg = Check.message(Check.runtime_missing(rawget(_G, "BBR_LOVELY"), seen, F.lovely_rt_done))
	if type(F.lovely_rt_done) == "table" then for id in pairs(seen) do F.lovely_rt_done[id] = true end end
	-- recorded beside F.lovely_rt_done: F.go_online_refusal answers it, so the next connect refuses with the same line
	if msg then F.lovely_gate_missed = msg; F.logln(msg); F.popup(msg, G.C.RED, 12) end
end

-- er_walk: vanilla's own SMODS.calculate_context at its own place, active with the stream's entries
function M.round_end_walk(r) if mine(r) then r.walked = true; end_of_round_walk(r.entries, r.view, r.pre_view, not r.over) end end

-- er_held: the held-card pass at the place of SMODS.calculate_end_of_round_effects (behind the win_game event, ahead of the hand sweep)
function M.round_end_held(r)
	if mine(r) then r.walked = true end -- the stream is read from here on: a later arrival's stream can no longer join (M.join)
	return mine(r) and r.entries ~= nil and #r.entries > 0 and play_stream(r.entries, r.v, r.pre_view, r.events)
end

-- er_ante: the view's ante lands right behind vanilla's ease. NON-blocking: a blocking marker holds the rest of its pass
-- (engine/event.lua:185) and cost the delay(0.4) behind it one frame.
function M.round_end_ante(r)
	if not (mine(r) and Event) then return end
	F.bb_event(Event({ trigger = "immediate", blocking = false, func = function()
		local rr = G and G.GAME and G.GAME.round_resets
		local ante = landed_ante(r.view)
		if rr and ante then rr.ante = ante; rr.blind_ante = ante end
		return true
	end }))
end

-- er_lost: a round the server ended without an eval. Native's GAME_OVER branch (the state, the streak write, save_settings) is never
-- reached; the label lands behind the stream's own events when there is one, in the call when not.
function M.round_end_lost(r)
	if not mine(r) then return end
	local streamed = M.round_end_held(r)
	ACTIVE = nil
	check_gates(Check.ER_LOST)
	if streamed then ev("immediate", nil, function() finish(r.view, r.t0); return true end) else finish(r.view, r.t0) end
end

-- er_tail: inside the game's ROUND_EVAL event, behind its own state lines: the label, the write-back, the owed defeat
function M.round_end_tail(r)
	if not mine(r) then return end
	ACTIVE = nil
	check_gates(Check.ER_WON, r.boss and Check.ER_BOSS or {})
	finish(r.view, r.t0)
end

local function native_round_end(entries, v, pre_view, events, t0)
	if not S.ONLINE then return end -- left since the reply: an offline end_round is vanilla's, never the mod's to call
	-- the view this round end was started for (it can run from an event behind the stand, after S.VIEW was replaced)
	--   CLASS: a deferred render step read the newer S.VIEW instead of the view its sequence animates.
	local r = Core.round_end_facts(v, pre_view)
	r.entries, r.v, r.view, r.pre_view, r.events, r.t0, r.fresh = entries, v, v, pre_view, events, t0, true
	if ACTIVE then log.warn("[ROUNDEND] a round end is active over a live one") end
	ACTIVE = r
	local q = G and G.E_MANAGER and G.E_MANAGER.queues and G.E_MANAGER.queues.base
	local n0 = q and #q or 0
	own_call = true
	local ok, err = pcall(rawget(_G, "end_round"))
	own_call = false
	local outer = q and q[n0 + 1] -- end_round's own 'after' 0.2 event
	local function overdue() if r.over then M.round_end_lost(r) else M.round_end_tail(r) end end
	if not ok or (q and not outer) then
		log.warn("[ROUNDEND] end_round queued nothing (" .. tostring(err) .. "): the label comes from the view alone")
		-- no event body ran, so the held pass did not either: a won round plays it here, the label behind it (the lost hook does its own)
		if not r.over and M.round_end_held(r) then return ev("immediate", nil, function() M.round_end_tail(r); return true end) end
		return overdue()
	end
	if not (q and Event) then return end
	-- The KEEPER: the game's events are unmarked, so one mod event stays queued until a hook lets ACTIVE go (the idle report stays
	-- honest). It also watches the body: its events ran to the end and no hook came = a gate is gone; the hook then runs from here and
	-- its marker check names the miss. Non-blocking and non-blockable: it costs no frame and holds nothing.
	local keeper
	keeper = Event({ trigger = "immediate", blocking = false, blockable = false, func = function()
		if ACTIVE ~= r then return true end
		if not outer.complete then return false end
		if not r.over then -- the tail hook sits in the last event the body queued (the 'after' 0.3 ROUND_EVAL event)
			r.last = r.last or q[#q]
			if r.last ~= keeper and not r.last.complete then return false end
		end
		overdue()
		return true
	end })
	F.bb_event(keeper)
end

local function settle_guard(v) if Core.needs_cleanup(v) then return true end return false, "ROUND ALREADY SETTLED" end

-- THE EARLY SETTLE: a won blind's settleRound goes out as the last hand's count-up ends (lib/hooks/scoring.lua play_frame), so its round
-- trip runs under the cards' slide to the discard instead of after it; M.begin plays the reply (or waits for it) and never sends twice.
-- Nothing is shown early: the reply is held here, untouched, until the round end begins. Not in a PvP blind (the round end there is the
-- match's), and not when the press is held (M.begin sends as before).
--   CLASS: a server round trip started only after a client-only animation that could have hidden it (the settle was sent at the label
--   flip, not at the end of the window it closes).
local awaiting = false -- the round end is waiting for the push that answers a failed blind (logged once)
local prefetch = nil -- { view, done, r, on_done }: the settleRound sent early for this blind
function M.prefetch_settle(view)
	if not (S.ONLINE and type(view) == "table") then return end
	if view.inPvpBlind == true or not Core.needs_cleanup(view) or not Core.needs_cleanup(S.VIEW) then return end -- checked here so a background send never toasts
	if M.is_running(view) or (prefetch and Core.same_blind(prefetch.view, view)) then return end
	local p = { view = view }
	local function land(r)
		if prefetch ~= p and p.on_done == nil then return end -- a left run (or a reset) dropped it
		p.r, p.done = r, true
		local f = p.on_done
		p.on_done = nil
		if f then f(r) end
	end
	prefetch = p
	local began = F.action("settleRound", "", land, { label = "settleRound", optimistic = true, quiet_busy = true, guard = settle_guard,
		undo_press = function() land(nil) end })
	if began == false and prefetch == p then prefetch = nil end -- held or guarded: M.begin sends it as before
end

function M.begin()
	local view = S.VIEW
	if not (S.ONLINE and type(view) == "table") then return end
	if M.is_running(view) then return end -- this blind's round end already started (an entry got there first)
	round_open = view
	M.stats.begins = M.stats.begins + 1
	local t0 = now_ms()
	local scene = Core.scene(view)
	F.logln("[RENDER] phase owned: roundend (" .. scene .. ")")
	local st = staged
	staged = nil
	-- A round end out of a STOOD blind (the server's pre-view, never native state) whose stand has not run: the result landed during the
	-- last hand's count-up, so the hand-off found no stood view. BMP still stands first (the text, the held pass, the sweep), then
	-- end_round runs over an empty hand (game_state.lua:188-214, then end_pvp -> NEW_ROUND). The same stand(), in its own 'immediate' event
	-- as BMP's (:190), with the stream's held pass; end_round's event is queued from inside it, behind the stand's own.
	--   CLASS: a round that ends on a spent last hand had two end shapes (the stand, and the idle round end when the result came first).
	local stand_view = stand_owed
	stand_owed = nil
	local owed = stand_view ~= nil and stood_swept == nil
	stood_swept = nil -- the stood blind is over: its stand belongs to this round end
	local function run_stream(entries, v, pre, events)
		if not owed then return native_round_end(entries, v, pre, events, t0) end
		owed = false
		local held, rest, held_view = split_held(entries, v)
		ev("immediate", nil, function()
			stand(nil, held, held_view, pre, events)
			native_round_end(entries ~= nil and rest or nil, v, pre, events, t0)
			return true
		end)
	end
	local pf = prefetch
	prefetch = nil
	local took_prefetch = pf ~= nil and Core.same_blind(pf.view, view)
	if took_prefetch or Core.needs_cleanup(view) then
		M.stats.cleanups = M.stats.cleanups + 1
		-- ONE settleRound through the action add-on's own queue (a press-time hold queues it behind the held action; its guard reads
		-- the completed reply's view at dequeue). No retry loop: a refusal is shown and the screen stays, it never renders past a
		-- cleanup the server did not take. Only a view that no longer carries the window (the server moved on) plays the stream.
		-- A settleRound already sent at the count-up's end (M.prefetch_settle) is that ONE send: its reply is played here, never a second send.
		local pre = (st and st.pre_view) or view
		local R = F.render.renderer
		local function declined(r, text)
			M.stats.refusals = M.stats.refusals + 1
			log.warn("[ROUNDEND] settleRound not taken: " .. tostring(text))
			if R and R.refuse then R.refuse(nil, "cleanup round: " .. tostring(text), r)
			elseif type(r) == "table" and r.view then F.view_take_update(r.view) end
			if not Core.needs_cleanup(S.VIEW) then run_stream(nil, S.VIEW, pre) end
		end
		local function settled(r)
			if r and r.accepted and r.view then
				-- the cleanup reply carries the round end a play reply carries when the pass runs at once: its rows are laid the same way,
				-- targets marked for the walk first. CLASS: a reply's row truth taken in but never laid (the jokers Blind:defeat turns face up
				-- stayed Amber Acorn stand-ins until the shop, a second copy of the row drifting from the view).
				mark_walk_targets(r.roundEndReplay)
				if R and R.take_update then R.take_update(r.view) else F.view_take_update(r.view) end
				pcall(F.apply_server_writes, r.view, true)
				run_stream(r.roundEndReplay, r.view, pre, r.events)
			else
				declined(r, r and (F.fail_text(r) or "refused") or "no reply")
			end
		end
		if took_prefetch then
			if pf.done then settled(pf.r) else pf.on_done = settled end
			return
		end
		local began = F.action("settleRound", "", settled, { label = "settleRound", queue = true, guard = settle_guard,
			undo_press = function(r) declined(r, "no reply") end })
		if began == false then declined(nil, "not sent") end
		return
	end
	pcall(F.apply_server_writes, view)
	run_stream(st and st.entries, (st and st.view) or view, (st and st.pre_view) or stand_view or view, st and st.events)
end

-- Is the round end of THIS blind (ante + blind key) the one running? The one question both carriers ask before they start anything.
function M.is_running(view)
	return round_open ~= nil and type(view) == "table" and (round_open == view or Core.same_blind(round_open, view))
end

-- A later arrival of the round end already running: it takes its view in (a stale one is refused there) and hands over its stream, so that the
-- stream plays once, in the round end running, whichever carrier brought it. Only a stream the running round end does not have yet and whose
-- hooks have not run yet can still play; anything else is a copy of what plays (or too late) and is dropped, said in the log.
function M.join(view, entries, events)
	F.view_take_update(view)
	local r = ACTIVE
	if type(entries) == "table" and #entries > 0 then
		if r and r.entries == nil and not r.walked then
			mark_walk_targets(entries)
			r.entries, r.events = entries, events
			entered_with_stream = view
			F.logln("[ROUNDEND] late stream handed to the round end running (" .. #entries .. " entries)")
		else
			F.logln("[ROUNDEND] stream of a round end already running not played again (" .. #entries .. " entries)")
		end
	end
	F.logln("[ROUNDEND] joined the round end already running for ante " .. tostring(view.ante) .. " " .. tostring(view.blindKey))
	return true
end

-- ---- the eval screen ------------------------------------------------------------------------------------------------------------

local function joker_row_card(uid, key)
	for _, c in ipairs(G and G.jokers and G.jokers.cards or {}) do
		if uid and c.slatro_uid == uid then return c end
	end
	local center = G and G.P_CENTERS and G.P_CENTERS[key]
	return { config = { center = center or { set = "Joker", key = key } }, juice_up = function() end }
end

local function add_label(row_name, text, colour_key)
	pcall(function()
		if not (G and G.round_eval and G.round_eval.get_UIE_by_ID and G.UIT and DynaText) then return end
		local dollar = G.round_eval:get_UIE_by_ID("dollar_" .. row_name)
		local row = dollar and dollar.parent and dollar.parent.parent
		local left = row and row.children and row.children[1]
		if not left then return end
		G.round_eval:add_child({ n = G.UIT.O, config = { object = DynaText({ string = { text },
			colours = { G.C[colour_key] or G.C.UI.TEXT_LIGHT }, shadow = true, pop_in = 0, scale = 0.6 * 0.9, silent = true }) } }, left)
	end)
	return true
end

local function localized(key, fallback)
	local lz = rawget(_G, "localize")
	if lz and key then
		local ok, text = pcall(lz, key)
		if ok and type(text) == "string" then return text end
	end
	return fallback or ""
end

local worn = nil -- { copy, def, pos }: the nemesis copy the blind wears for a row's build, and the originals it replaced
local function emit_row(r, pitch, view)
	local cfg = { dollars = r.dollars, name = r.name, pitch = pitch }
	local restore_atlas = nil
	if r.kind == "blind" and G and G.GAME and G.GAME.blind then
		-- the row's "Score at least" text has ONE producer, the view the rows are built from: a PvP blind's row shows the enemy's final
		-- score as BMP's add_round_eval_row override does (blind_hud.lua:197-199), any other blind the requirement it was scored against
		-- (beatenRequirement). Never native chip_text / blind.chips, which the HUD fill from server and SMODS rewrite every frame.
		--   CLASS: the cash-out row read a native field a second writer owns (chip_text) for every blind but the PvP one.
		local v = view or S.VIEW
		local W_ = ctx.messages or ctx.load_lib("lib/messages.lua")
		-- The text and its number ride on the row's config; the patched add_round_eval_row (lovely roundend.cash_blind_text) reads
		-- them inside its queued event, so nothing a per-frame writer does to native chip_text / chips in between reaches the row.
		local text, score = nil, nil
		if S.UI_MOD and S.UI_MOD.eval_blind_text then
			local okt, t = pcall(S.UI_MOD.eval_blind_text, S.MATCH, v, rawget(_G, "number_format"))
			if okt then text = t end
			if text ~= nil then score = type(v) == "table" and v.pvpEnemyScore or nil end
		end
		if text == nil and type(v) == "table" then
			score = W_.requirement_of(v)
			text = W_.requirement_text(score)
		end
		cfg.bbr_blind_text = text or ""
		cfg.bbr_blind_score = type(score) == "number" and score or 0
		-- ... and its chip is the nemesis avatar (blind_hud.lua:201-202): the smods row patch reads the blind def's atlas, the pos is
		-- the nemesis key's row; the def's atlas goes back in an event right behind the row (BMP's own restore, blind_hud.lua:204-211)
		local okk, nkey = false, nil
		if S.UI_MOD and S.UI_MOD.eval_blind_nemesis_key then okk, nkey = pcall(S.UI_MOD.eval_blind_nemesis_key, S.MATCH, view or S.VIEW) end
		local nem = okk and nkey and ctx.load_lib("lib/ui/nemesis.lua")
		local def = nem and G.P_BLINDS and G.P_BLINDS[nkey]
		local cur = G.GAME.blind.config and G.GAME.blind.config.blind
		if def and def.pos and cur and G.ANIMATION_ATLAS and G.ANIMATION_ATLAS[nem.ATLAS] then
			-- the shared G.P_BLINDS def is never written: the blind wears a copy for the row's build, and the event puts back the ORIGINAL
			-- reference and pos (only if the copy is still the blind's, so a double emit or a cleared queue cannot corrupt a def)
			-- a second emit while the first still wears its copy keeps the FIRST emit's originals
			local was_def, was_pos = cur, G.GAME.blind.pos
			if worn and worn.copy == cur then was_def, was_pos = worn.def, worn.pos end
			local copy = {}
			for k, v in pairs(cur) do copy[k] = v end
			copy.atlas = nem.ATLAS
			G.GAME.blind.pos = { x = def.pos.x, y = def.pos.y }
			G.GAME.blind.config.blind = copy
			worn = { copy = copy, def = was_def, pos = was_pos }
			restore_atlas = function()
				if G.GAME.blind.config.blind == copy then G.GAME.blind.config.blind = was_def; G.GAME.blind.pos = was_pos end
				if worn and worn.copy == copy then worn = nil end
			end
		end
	end
	if r.kind == "bottom" then cfg = { dollars = r.dollars, name = "bottom" }
	else
		if r.kind ~= "blind" then cfg.bonus = true end
		if r.kind == "blind" then cfg.saved = r.saved
		elseif r.kind == "hands" or r.kind == "discards" then
			cfg.disp = r.disp
			-- the "$X each" words read these two (common_events.lua:996/:999), which only a native deck would have set
			if r.rate and G.GAME and G.GAME.modifiers then G.GAME.modifiers[r.kind == "hands" and "money_per_hand" or "money_per_discard"] = r.rate end
		elseif r.kind == "joker" then cfg.card = joker_row_card(r.uid, r.key)
		elseif r.kind == "tag" then
			-- vanilla pops the tag where evaluate_round calls apply_to_run({type="eval"}), just before the row (state_events.lua:1184-1186)
			--   CLASS: the eval tag popped by a cash-out backstop (the shop delayed 1.1 s) instead of by the row that pays it. The row is the
			--   ONLY screen area now (the cash-out / shop backstops and the apply_to_run hook point are deleted), and it pops the tag it pays, by key.
			pcall(F.pop_eval_tags, r.key)
			local def = G and G.P_TAGS and G.P_TAGS[r.key]
			cfg.condition, cfg.pos = localized(r.locKey), (def and def.pos) or { x = 0, y = 0 }
		end
	end
	emitting = true
	local ok, err = pcall(add_round_eval_row, cfg)
	emitting = false
	if restore_atlas then ev("before", 0, function() restore_atlas(); return true end) end
	if not ok then log.warn("[ROUNDEND] row " .. tostring(r.name) .. " failed: " .. tostring(err)) end
end

M.emit_row = emit_row -- the one row producer (specs drive it directly)
M.landed_ante = landed_ante -- the ante a round end leaves behind (specs pin it)
local building = false -- vanilla's update_round_eval was let run for this eval: its box / slide-in is not finished (it must not build twice)
local pending = nil -- { view, rows, sum, owed }: what the evaluate_round add-on plays once vanilla's slide-in calls evaluate_round
local mine = nil -- the eval box native built for this module's scene
local sliding = nil -- the ONE eval box that is sliding out after Cash Out
-- Is the eval on screen on its way out? update_round_eval must not rebuild it then. Asked of the box itself, so a scene built after it (a
-- reconnect, a jump in a replay) is never "leaving" because an older one was.
--   CLASS: a flag about one screen kept beside it and cleared by hand at each exit; a new scene inherited it and never built its screen.
local function leaving() return sliding ~= nil and G ~= nil and G.round_eval == sliding end
-- Is the cash-out screen this module built on screen (built, not yet sliding out)? The module's own box, never native's state: the
-- win overlay (lib/hooks/run.lua raise_win_screen) opens over it, not over the round end's own animation.
function M.eval_up() return mine ~= nil and G ~= nil and G.round_eval == mine and not leaving() end
-- The eval screen is vanilla's own: Game:update_round_eval (game.lua:3487) runs natively (the box, the slide-in at -7.8, the room jiggle,
-- cardFan2, delay(0.1)) and calls G.FUNCS.evaluate_round, whose add-on below plays the rows. What is switched off at its source is what
-- DECIDES (the lovely roundend.update_round_eval / roundend.evaluate_round gates: the native chips test, blind / hands / discards / joker /
-- tag / interest amounts, save_run); the rows come from the server's view and go through vanilla's own add_round_eval_row.
--   CLASS: a vanilla presentation re-typed by hand (the slide-in and its effect animations) beside the vanilla function that owns it.
-- build_eval prepares what native's create_UIBox_round_evaluation reads, remembers the view's rows, and lets native run (returns true).
local function build_eval(view)
	M.stats.evals = M.stats.evals + 1
	local rows = Core.eval_rows(view)
	log.info(Core.payout_line("eval built", view))
	local cr = G.GAME and G.GAME.current_round
	if cr then cr.dollars_to_be_earned = Core.dollar_signs(rows[1] and rows[1].dollars or 0) end
	pending = { view = view, rows = rows, sum = Core.summary(view), owed = defeat_owed }
	defeat_owed = false
	building = true
	G.STATE_COMPLETE = false -- native's `if not G.STATE_COMPLETE` branch builds the box
end

-- evaluate_round's rows, from the server's view, in vanilla's order (state_events.lua:1010-1130)
local function play_rows(p)
	local blind = G.GAME and G.GAME.blind
	local pitch = 0.95
	local owed = p.owed
	for _, r in ipairs(p.rows) do
		if r.kind == "bottom" then
			pitch = pitch + 0.06
			if p.sum.capped and p.sum.max_row then
				local row_name = p.sum.max_row
				ev("immediate", nil, function() return add_label(row_name, "MAX", "RED") end)
			end
		end
		emit_row(r, pitch, p.view)
		if r.kind == "blind" then
			-- evaluate_round's effect animations right behind the blind row (state_events.lua:1147-1163), in vanilla's order: the blind's defeat in a
			-- 'before' event whose length is the reward's tick time, delay(0.2), then the eval's background colour
			if owed then
				owed = false
				-- vanilla's delay reads the BLIND's reward (G.GAME.blind.dollars, state_events.lua:1024), also on a saved row that pays 0;
				-- a duration only, never a number the screen shows
				local reward = tonumber(blind and blind.dollars) or tonumber(r.dollars) or 0
				ev("before", 1.3 * math.min(reward + 2, 7) / 2 * 0.15 + 0.5, function()
					pcall(function()
						if G.GAME and G.GAME.blind and G.GAME.blind.defeat then
							Core.retire_blind_emitter(G.GAME.blind) -- the last round's dissolve emitter: vanilla's defeat never removes it
							G.GAME.blind:defeat()
							-- BMP's Blind:defeat override resets the PvP panel right behind vanilla's defeat (blind_hud.lua:217-221)
							local okt, final = false, nil
							if S.UI_MOD and S.UI_MOD.eval_blind_text then okt, final = pcall(S.UI_MOD.eval_blind_text, S.MATCH, p.view, rawget(_G, "number_format")) end
							F.match_hud_defeated(okt and final or nil)
						end
					end)
					write_back(p.view) -- nothing the defeat decided natively (the Manacle's hand size) survives it
					return true
				end, true)
			end
			delay(0.2)
			ev("immediate", nil, function()
				pcall(function() if ease_background_colour_blind then ease_background_colour_blind(state("ROUND_EVAL"), "") end end)
				return true
			end)
			-- the deck's eval grant (Anaglyph's Double Tag): vanilla's own Back:trigger_effect queues its one event here, right behind the
			-- background (state_events.lua:1163, back.lua:111-120); the row render owed it to this screen (hooks/run.lua eval_grants)
			if F.eval_grants_owed and F.eval_grants_owed() then pcall(F.grant_eval_tags) end
		end
		if r.kind == "comeback" then ev("immediate", nil, function() return add_label("comeback", "Comeback", "PURPLE") end) end
		if r.kind ~= "bottom" then pitch = pitch + 0.06 end
	end
end

local press = nil -- the pressed cash-out between its press and its reply: { e, box, button, events, unwound, expected }
local function run_resets()
	building, pending, press, stood_swept, ACTIVE, own_call = false, nil, nil, nil, nil, false
	census_prev = nil
	entered_with_stream, round_open, stand_owed = nil, nil, nil
	prefetch = nil
	staged, defeat_owed, after_animations_marks = nil, false, nil -- a left run's staged stream never plays into the next run's round end
end
if ctx.on_leave then ctx.on_leave(run_resets) end
-- A new run (a rematch, a New Run) that never left the old one: a round end that never cashed out (match over, forfeit, run lost / won) must
-- not make the next run's same blind "already running".
function M.install_run_reset()
	if ctx.on_run_start then ctx.on_run_start(run_resets) end
end

-- ---- cash out ------------------------------------------------------------------------------------------------------------------------
-- Vanilla's own G.FUNCS.cash_out chain runs AT THE PRESS (opts.start below): the eval slides away, coin7, delay(0.3), the flip to SHOP, ease_chips(0),
-- delay(0.6), all native, at vanilla's times (button_callbacks.lua:2966-3012). The six lines of that body that decide what the server owns
-- (the payout ease, the next blinds' hands / discards, the tag rolls, reset_blinds) are switched off at their source while online
-- (lovely/roundend.toml roundend.cash_*); the reply writes the server's values (and plays the money through the event player, the one money author).
-- What waits for the reply is only hidden information: the shop's cards, vouchers and packs (the shop frame opens from the pre-view with an empty
-- shelf, lib/render/shop.lua's gap, and the reply's view fills it) and the next blinds / tags (the reply's view). A refused cash-out unwinds the
-- pressed state (M.cash_unwind).
--   CLASS: a press whose native chain was driven by the reply (the flip, the frame and the money behind the round trip) instead of by the press,
--   with only the hidden-information fill waiting.

local function refusal(r, e)
	M.stats.refusals = M.stats.refusals + 1
	F.logln("cash_out REJECTED: " .. tostring(F.fail_log(r)))
	local R = F.render.renderer
	local text = tostring(F.fail_text(r) or "refused")
	if R and R.refuse then
		R.refuse(e, "cash out: " .. text, r) -- takes in the reply's view, popups, re-arms the button; money and the eval are untouched
	else
		if type(r) == "table" and r.view then F.view_take_update(r.view) end
		F.popup("CAN'T CASH OUT: " .. string.upper(text), G.C.RED)
		if e then e.disable_button = nil end
	end
end


-- Is a cash-out pressed and its reply not yet taken in? The shop's gap (lib/render/shop.lua) opens its frame from this, never from native state.
function M.cashing_out() return press ~= nil and not press.unwound end

-- The eval box back on screen after a press that has not flipped yet.
local function press_undo()
	sliding = nil
	pcall(function()
		if G.round_eval then G.round_eval.alignment.offset.y = -7.8; G.round_eval.alignment.offset.x = 0 end
	end)
end

-- Run vanilla's cash_out at the press. Records what a refusal unwinds from: the eval box, the button, the events native queued.
local function press_start(native, e)
	local q = G and G.E_MANAGER and G.E_MANAGER.queues and G.E_MANAGER.queues.base
	local n0 = q and #q or 0
	local p = { e = e, box = G and G.round_eval, button = e and e.config and e.config.button, events = {}, pre = S.VIEW }
	press = p
	sliding = p.box
	local ok, err = pcall(native, e) -- the add-on's native_run: the gate does not re-enter (BB round_dispatch IN_NATIVE)
	if not ok then log.warn("[ROUNDEND] native cash_out threw at the press: " .. tostring(err)) end
	if q then for i = n0 + 1, #q do p.events[#p.events + 1] = q[i] end end
	pcall(F.bb_sentinel, nil, true) -- native queued unmarked events: the mod's marker runs behind them, on no frame of its own
	return p
end

-- A refused / lost cash-out: everything the press started goes back. Idempotent (nil = nothing pressed). Native's events that have not run
-- become no-ops; the button is given back; if the eval was still on screen it slides back, else (the flip ran) the shop frame is taken down,
-- the label returns to ROUND_EVAL and native's own update_round_eval rebuilds the eval from the pre-view (STATE_COMPLETE = false).
-- The payout ease of the press (M.cash_money) either has not run (its event is a no-op now) or has: the money shown goes back to the view's.
function M.cash_unwind(p)
	p = p or press
	if not p or p.unwound then return end
	p.unwound = true
	if press == p then press = nil end
	for _, event in ipairs(p.events or {}) do
		if type(event) == "table" and not event.complete then event.func = function() return true end end
	end
	sliding = nil
	if p.e and p.e.config and p.button ~= nil then p.e.config.button = p.button end
	if not G then return end
	if p.box ~= nil and G.round_eval == p.box then press_undo(); return end
	if G.shop then pcall(function() G.shop:remove() end); G.shop = nil end
	if state("ROUND_EVAL") then G.STATE, G.STATE_COMPLETE = state("ROUND_EVAL"), false end
	local v = S.VIEW
	if type(v) == "table" and type(v.money) == "number" and G.GAME then G.GAME.dollars = v.money end
	if type(v) == "table" and ease_chips then pcall(ease_chips, type(v.roundScore) == "number" and v.roundScore or 0) end
	pcall(F.bb_sentinel)
end

-- The payout ease, at the place vanilla queues it (lovely roundend.cash_money replaces native's ease_dollars(current_round.dollars) with this
-- call, inside the press frame): the amount is the SERVER's, already in the pressed view (the credited total of the rows on screen), eased through
-- the money game call (F.game_call.ease_dollars, vanilla's own ease_dollars with SMODS money_altered off) from the view's money to the view's money plus the
-- payout. The reply then animation step lists only what is left between this expected view and its own (nothing, normally).
-- It reads the press's own view (press.pre): this runs inside an event behind the press, and a re-auth snapshot may have replaced S.VIEW by then.
-- It is a NATIVE queued event, never an event-player stream: a re-auth drops the player's tagged streams (player.reauth), and press.expected promises
-- this ease reaches the screen, so the promise and the event must share one lifetime (a cut link between the press and its reply left the money short).
function M.cash_money()
	local pre = press and press.pre
	local lf = F.game_call.ease_dollars
	if not (press and type(pre) == "table" and lf) then return end
	log.info(Core.payout_line("payout ease", pre))
	local total, money = Core.summary(pre).total, tonumber(pre.money)
	if type(total) ~= "number" or money == nil then return end -- a zero payout is eased too: ease_dollars(0) still plays coin1 and pops "+$0" (button_callbacks.lua:2929, common_events.lua:96)
	local expected = {}
	for k, v in pairs(pre) do expected[k] = v end
	expected.money = money + total
	press.expected = expected
	local ok, err = pcall(lf, { game_call = "ease_dollars", amount = total, cite = "U:1314" })
	if not ok then
		press.expected = nil
		log.warn("[ROUNDEND] cashOut payout ease failed: " .. tostring(err))
	end
end

local function cash_out(native, e)
	local v = S.VIEW
	local function rearm() if e then e.disable_button = nil end end
	if type(v) ~= "table" then return rearm() end
	if Core.scene(v) == "WIN_CHOICE" then return rearm() end
	if v.matchOver == true or (S.MATCH ~= nil and Core.can_cash_out(v) == false) then
		rearm()
		if F.match_cashout_blocked then F.match_cashout_blocked() else F.popup("WAITING FOR OPPONENT", G.C.ORANGE) end
		return
	end
	if Core.can_cash_out(v) ~= true then log.warn("[ROUNDEND] cash out not offered: canCashOut=" .. tostring(v.actions and v.actions.canCashOut) .. " canSettleRound=" .. tostring(v.actions and v.actions.canSettleRound) .. " phase=" .. tostring(v.phase)); return rearm() end
	M.stats.cash_outs = M.stats.cash_outs + 1
	local pre_view = v
	F.action("cashOut", "", function(r)
		local p = press
		if not (r and r.accepted) then M.cash_unwind(p); return refusal(r, e) end
		local R = F.render.renderer
		local view = r.view or S.VIEW
		if R and R.take_update then R.take_update(view) else F.view_take_update(view) end
		S.RUN_LIVE = not (type(view) == "table" and view.phase == "RUN_LOST")
		-- native cash_out's reset_blinds(): the next select screen's blind on deck and states, written from the reply's view (server truth)
		do
			local nb = ctx.FixScreenAll and ctx.FixScreenAll.native_blinds(r.view)
			if nb and G and G.GAME and G.GAME.round_resets then
				G.GAME.blind_on_deck = nb.on_deck
				local st = {}
				for k, v in pairs(nb.states) do st[k] = v end
				G.GAME.round_resets.blind_states = st
			end
		end
		-- the hands / discards counters after the cash-out are the reply's (the server reset them for the next blind; native's lines are gated)
		do
			local cr = G and G.GAME and G.GAME.current_round
			if cr and type(view) == "table" then
				if type(view.handsLeft) == "number" then cr.hands_left = view.handsLeft end
				if type(view.discardsLeft) == "number" then cr.discards_left = view.discardsLeft end
			end
		end
		press = nil -- the reply is taken in: the shop owns the view now and fills its shelf
		round_open = nil -- this blind's round end is over (cashed out)
		-- the event player is the ONE money author: animation steps from the pre-view (money before the credit) to the reply's view, ALWAYS (an
		-- empty stream still animation step lists the cleanup that eases the money); the drain applies the view. Not voiced -> apply the fills from server here.
		local pl = F.player
		local voiced = false
		if pl and pl.animation_steps and pl.emit then
			local okp, ops = pcall(pl.animation_steps, { kind = "cashOut", entries = type(r.replay) == "table" and r.replay or {},
				events = type(r.events) == "table" and r.events or {} }, view, (p and p.expected) or pre_view)
			if okp and type(ops) == "table" then pl.emit(ops, { no_handoff = true }); voiced = true
			else log.warn("[ROUNDEND] cashOut animation steps failed: " .. tostring(ops)) end
		end
		if not voiced then pcall(F.apply_server_writes, view) end
	end, { e = e, label = "cash_out", still_valid = function() return S.ONLINE == true end,
		-- with start set the runner consults only still_valid_started (action.lua:381): the online gate must be restated there
		still_valid_started = function() return S.ONLINE == true end,
		moved_on = function(r, rec) M.cash_unwind(press); return F.moved_on_take_update(r, rec) end,
		start = function() press_start(native, e) end, -- vanilla's chain at the press; only the shop's contents wait for the reply
		undo_press = function(r) M.cash_unwind(press); refusal(r, e) end })
end

-- ---- reconnect scenes ------------------------------------------------------------------------------------------------------------

-- The scene a relink / a push enters. `pre_view` is the view before (nil on a relink: there is no stream to play). One writer per
-- row: the money / hand rows are CLAIMED by this module while it owns the phase, so the view is applied through F.apply_server_writes (the
-- claim-aware path) and the only direct money write is the relink snapshot below (a relaunched game has no pre-state to ease from).
local function enter_scene(pre_view, view, animation_steps, entries, events)
	if type(view) ~= "table" then return false end
	-- ONE stream, ONE path: the stream a push (or a play reply) already staged for this round end is the scene's stream whoever enters it. A
	-- caller that hands none (the reconnect scene, a push entry with no table pre-view) inherits it instead of wiping it, so a late-landing
	-- round end plays the same held-card effect animations (Gold, Blue Seal, retriggers) the live path plays. Server-vs-server: the staged value is the
	-- server's own reply, never native state.
	--   CLASS: the relink / entry path rebuilt the round end from the view alone (a second scene builder) and dropped the stream the live
	--   path plays; there is now one entry and it reads the one staged stream.
	-- Only THIS round's stream: the staged record names its round by the view it was staged with (same ante and blind, and not newer than the
	-- entering view's server revision); a record of another round is dropped, never played into this one.
	local held = staged
	local held_events = events -- the events that came with the caller's own stream
	if held and not Core.same_round(held.view, view) then held = nil end
	if held and entries == nil and held.entries ~= nil then
		entries, held_events = held.entries, held.events -- the events are the stream's own: they travel with it or not at all
		if pre_view == nil then pre_view = held.pre_view end
	end
	F.relink_reset()
	if not F.view_take_update(view) then return false end -- a stale view enters no scene
	entered_with_stream = type(entries) == "table" and #entries > 0 and view or nil -- the view whose round end got its stream (round_entered)
	staged, round_open, defeat_owed = nil, nil, false -- a scene built from scratch: the round end it arms has not started
	-- ONE stager: M.after_animations (target marking, the stream, the pre-state with entries nil for a push that has no stream). It runs BEFORE
	-- apply_server_writes lays the view's rows: a joker that destroys itself at the round end (Gros Michel, Cavendish, Popcorn, Turtle Bean,
	-- Mr. Bones) is absent from that view, and unmarked it is screen fixed away before its walk ("not voiced by the context walk").
	--   CLASS: a second staging path re-implemented M.after_animations and dropped its duties one at a time (the pre-state, then the target
	--   marking); the entry path now has no staging code of its own and cannot drift from the one stage.
	M.after_animations(entries, pre_view, view, held_events)
	local gg = G and G.GAME
	if pre_view == nil and gg and type(view.money) == "number" then gg.dollars = view.money end -- relink snapshot: nothing to ease from
	if gg and animation_steps and animation_steps.on_deck and animation_steps.states then
		local st = {}
		for k, v in pairs(animation_steps.states) do st[k] = v end
		gg.blind_on_deck = animation_steps.on_deck
		gg.round_resets = gg.round_resets or {}
		gg.round_resets.blind_states = st
	end
	pcall(F.apply_server_writes, view)
	local scene = Core.scene(view)
	F.logln("[ROUNDEND] enter: server phase " .. tostring(view.phase) .. " -> roundend scene " .. scene .. (pre_view == nil and " (no stream)" or ""))
	if G.round_eval then pcall(function() G.round_eval:remove() end); G.round_eval = nil end
	set_ante(view)
	-- a live entry (a pre-view) starts on the begin's label so its stream is played; a relink on the scene's own (Core.entry_label)
	local label = Core.entry_label(view, pre_view ~= nil, ScreenAreas.phase_screen_area(view) == "roundend")
	if state(label) then G.STATE, G.STATE_COMPLETE = state(label), false end
	building, pending = false, nil -- an earlier scene's box never blocks or doubles this one
	return true
end

-- push entry (PV, run_end): M.enter(pre_view, view[, entries]); relink entry: the scene function (view, animation steps) with no pre-view
-- ONCE per blind: when this blind's round end is already running (its begin ran), the entry only takes the view in (a stale one is refused there)
-- and answers "entered". It never rebuilds the scene: that removed G.round_eval under the running round end's queued rows and crashed.
function M.enter(pre_view, view, entries, events)
	if M.is_running(view) then return M.join(view, entries, events) end
	return enter_scene(pre_view, view, nil, entries, events)
end

-- ---- install ---------------------------------------------------------------------------------------------------------------------------

function M.install()
	if M.did then return end
	M.did = true
	if not (BB and BB.round_add_on) then log.warn("[ROUNDEND] no BB.round_add_on: not installed"); return end
	local function silent(site)
		BB.round_add_on(site, function(_native, ...)
			if not owned(site) then return BB.PASS end
			return nil
		end)
	end
	M.install_run_reset()
	BB.cash_money = M.cash_money -- lovely roundend.cash_money: the payout ease at its place in vanilla's chain
	-- lovely roundend.end_round / roundend.er_*: the facts of the mod's own end_round call and the hooks its gates call
	BB.round_end = M.round_end
	BB.round_end_walk, BB.round_end_held, BB.round_end_ante = M.round_end_walk, M.round_end_held, M.round_end_ante
	BB.round_end_lost, BB.round_end_tail = M.round_end_lost, M.round_end_tail
	BB.round_add_on("update_new_round", function(_native, self, dt)
		if not owned("update_new_round") then return BB.PASS end
		for _, field in ipairs({ "buttons", "shop" }) do -- the round's Play / Discard box and a shop left over: neither belongs to the round end
			local box = self[field]
			if box then box:remove(); self[field] = nil end
		end
		if not G.STATE_COMPLETE then
			-- the PvP result effect animation: the play screen holds (nothing begun, STATE_COMPLETE untouched) while the cleaned up blind's two scores are read
			local res = S.MATCH and S.MATCH.pvp_result
			if Core.dwell_holds(res, real_s(), Present.STYLE.pvp_result.dwell, S.VIEW and S.VIEW.ante) then return nil end
			-- a failed blind of a match: the play screen holds the same way until the push that carries the run on is in (Core.awaits_next)
			if S.MATCH and Core.awaits_next(S.VIEW, S.MATCH.yourLives) and not F.match_is_over() then
				if not awaiting then awaiting = true; F.logln("[ROUNDEND] the failed blind's answer is not in yet: the round end waits") end
				return nil
			end
			awaiting = false
			if res then res.done = true end -- the record is this round end's alone: spent as it begins, a later one never waits on it
			G.STATE_COMPLETE = true
			M.begin()
		end
		return nil
	end)
	-- (A call no area claims never gets here: the dispatcher swallows an unclaimed round-end decider site online, serverlatro.lua
	-- swallow_unclaimed; this module answers only the sites it lists.)
	BB.round_add_on("end_round", function()
		if own_call then own_call = false; return BB.PASS end -- the mod's own call (one shot): the game's body runs, answered from ACTIVE
		if not owned("end_round") then return BB.PASS end
		M.begin() -- a native-initiated end_round is only the cue: swallowed, also while ACTIVE is still active from the mod's own call
		return nil
	end)
	BB.round_add_on("update_round_eval", function(_native, self, dt)
		if not owned("update_round_eval") then return BB.PASS end
		if self.buttons then self.buttons:remove(); self.buttons = nil end
		if self.shop then self.shop:remove(); self.shop = nil end
		-- a win-choice round end (run_end's, via the legacy win overlay) reaches ROUND_EVAL with STATE_COMPLETE already set and no eval
		-- screen: build it here too, but never in the 0.3 s between the Cash Out press and the label flipping to SHOP (leaving)
		-- (and a box native built before this module owned the phase has no rows coming: its evaluate_round is silenced now)
		-- native built its box in the last frame: it is this scene's (the win overlay is the win_game event the game's own end_round
		-- queued, ahead of this box's events)
		if building and pending and mine ~= G.round_eval and G.round_eval ~= nil then
			mine = G.round_eval
		end
		if not leaving() and not building and (not G.STATE_COMPLETE or G.round_eval == nil or G.round_eval ~= mine) then
			if G.round_eval and G.round_eval ~= mine then pcall(function() G.round_eval:remove() end); G.round_eval = nil end
			mine = nil
			-- No payout in the view yet (its settle is still owed): the eval is built when the settle reply lands, never from rows that are all 0
			if not Core.payout_known(S.VIEW) then return nil end
			build_eval(S.VIEW)
			return BB.PASS -- vanilla's own body: the box, the slide-in, cardFan2, delay(0.1), evaluate_round
		end
		if building then return BB.PASS end -- the box / slide-in is vanilla's; its STATE_COMPLETE is set, nothing to rebuild
		return nil
	end)
	-- A decided match has its own result screen (the matchResult push, lib/ui_competitive.lua show_match_end). Without that push pending,
	-- native's game-over driver would add the lost pair
	-- (game.lua:3832-3833: negative + whoosh2, room jiggle) and its own overlay on top, for the winner too. The gate is the server's
	-- word (view.matchOver, Core.scene), and the screen is simply complete: nothing of vanilla's is built, so nothing is undone.
	-- the matchResult's own screen IS native's (BMP action_lose_game / action_draw_game set STATE = GAME_OVER): while it is
	-- pending, vanilla's body runs (sounds, pause, overlay, jiggle, quip) and the overlay's definition is ours (lib/ui_competitive.lua).
	BB.round_add_on("update_game_over", function()
		if S.UI_MOD and S.UI_MOD.match_end_native and S.UI_MOD.match_end_native("game_over") then return BB.PASS end
		if not owned("update_game_over") then return BB.PASS end
		G.STATE_COMPLETE = true
		return nil
	end)
	for _, kind in ipairs({ "win", "game_over" }) do
		BB.round_add_on("create_UIBox_" .. kind, function()
			local ui = S.UI_MOD
			local def = ui and ui.match_end_def and ui.match_end_def(kind)
			if def then return def end
			return BB.PASS
		end)
	end
	-- vanilla's slide-in calls G.FUNCS.evaluate_round (game.lua:3503); its deciders never run (native chips test, amounts, save_run): the
	-- rows are the server's view's, played through vanilla's own add_round_eval_row. No pending eval (a box native built before this
	-- module owned the phase) = no rows.
	BB.round_add_on("evaluate_round", function()
		if not owned("evaluate_round") then return BB.PASS end
		local p = pending
		pending, building = nil, false
		if p then
			if G.round_eval then mine = G.round_eval end
			play_rows(p)
		end
		return nil
	end)
	silent("get_end_of_round_effect")
	-- vanilla's hand sweep: silent while another writer owns the round end; native's own body for the stand's call (`sweeping`) and for
	-- the call inside the game's own end_round while the mod's round end is active
	BB.round_add_on("draw_from_hand_to_discard", function()
		if sweeping or ACTIVE ~= nil or not owned("draw_from_hand_to_discard") then return BB.PASS end
		return nil
	end)
	BB.round_add_on("add_round_eval_row", function(native_run, config)
		if emitting then return native_run(config) end
		if not owned("add_round_eval_row") then return BB.PASS end
		return nil
	end)
	BB.round_add_on("cash_out", function(_native, e)
		if not owned("cash_out") then return BB.PASS end
		return cash_out(_native, e)
	end)
	F.render_scene = F.render_scene or {}
	local function scene(view, animation_steps) return enter_scene(nil, view, animation_steps, nil) end
	F.render_scene.cashout = scene
	F.render_scene.roundend = scene
	F.logln("[ROUNDEND] installed")
end

return M
