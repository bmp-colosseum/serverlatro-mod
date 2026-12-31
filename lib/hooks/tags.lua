-- Tags: the held-tag row, tag popups, tags granted by skipping a blind, and the Skip Blind press.
-- Set up once at frame 200 by the bootstrap.
--
-- Technical notes:
-- Split out of lib/hooks/run.lua by screen area, moved as-is. Owns the held-tag row and its fingerprints (F.fix_screen_tags_to_server),
-- the tag popups (round eval / shop / draw), the round eval's own grant, the tag steps of a skip reply (M.tag_steps: every grant and
-- popup the server streamed, each played in the one tag style), the hand steps a consumed tag leaves, the skip_blind press (the press
-- that takes the offered tag), and where the tag effects are turned off (Tag:apply_to_run, add_tag). The fallback that opens a run after
-- a skip belongs to lib/hooks/run.lua (F.run_start_*).
-- Written as a function that receives (S, F, ctx) and returns its table; see lib/transport.lua.

return function(S, F, ctx) --@wrap
local log, ServerDriven, messages = ctx.log, ctx.ServerDriven, ctx.messages --@wrap
local M = {} --@wrap
local ScreenAreas = ctx.load_lib("lib/render/screen_areas.lua") --@wrap
local BlindCore = ctx.load_lib("lib/render/blind_core.lua") --@wrap
-- the tag / blind presentation classes: lib/present.lua, never typed here
local RV = ctx.load_lib("lib/present.lua") --@wrap
local Common = ctx.load_lib("lib/run_common.lua").new(F, messages) -- the helpers the run-family modules share
local at_state, waiting, verdict, STALE, BUSY = Common.at_state, Common.waiting, Common.verdict, Common.STALE, Common.BUSY

-- an accepted reply's stream plays through the event player (F.voice_reply, lib/hooks/shop.lua owns it); the view applies
-- at the player's drain. voice_reply returns true when the player voiced the reply (it is then the one money author).

local W = { resets = {} } -- shared with the parts in lib/hooks/tags/: the tag ledger state, the stage marks, the shared libs
W.log, W.messages, W.ScreenAreas, W.BlindCore, W.RV, W.verdict = log, messages, ScreenAreas, BlindCore, RV, verdict
W.ledger, W.ledger_n, W.stage_seq, W.last_stage = {}, 0, 0, nil

ctx.load_lib("lib/hooks/tags/pops.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/hooks/tags/orbital.lua")(S, F, ctx, M, W)
local tag_pop_colour, STEP_OF = W.tag_pop_colour, W.STEP_OF
local set_boss_tag_lock, release_boss_tag_lock = W.set_boss_tag_lock, W.release_boss_tag_lock
local add_press_tag, claim_tag_steps, run_tag_ops = W.add_press_tag, W.claim_tag_steps, W.run_tag_ops


-- Called across the split: the blind entry (lib/hooks/blind.lua take_update_selected) arms the hand steps, the win screen (lib/hooks/win.lua) asks the stage.
F.arm_hand_steps = M.arm_hand_steps
F.note_tag_steps = M.note_tag_steps -- lib/transport.lua parse_reply: every reply's steps, as they are decoded
F.view_stage = M.view_stage

ctx.on_leave(function() --@wrap
	W.last_tag_view = nil
	W.arm = nil
	W.ledger, W.ledger_n, W.stage_seq, W.last_stage = {}, 0, 0, nil
	W.eval_grants = nil
	W.pending_skip_pop = nil
	W.pop_grants = nil
	for i, fn in ipairs(W.resets) do fn() end -- the parts' own state (STEP_OF, pending_hand_steps)
end) --@wrap

function M.install() --@wrap
	-- a new run (solo New Run, a rematch, a match adoption) starts with no record of the last run's icons
	if F.player then
		F.player.on_run_start(function() W.ledger, W.ledger_n, W.stage_seq, W.last_stage = {}, 0, 0, nil end)
	end
	-- 5g) skip_blind: keep the server in lockstep (skipBlind advances the blind + deals next hand, leaving
	-- phase BLIND_SELECT). Native then shows the next blind; select_blind continues it.
	-- the gate is lovely/run.toml run.skip_blind (open shape); native_run is native's skip.
	-- Async (lib/action.lua): the Skip press sends skipBlind and RETURNS; native's skip runs from the action step, once,
	-- with this same `e`, only on an accepted reply -- and what follows it (the tag pop, the money render) runs behind it
	-- exactly as before. A refusal never reaches native: reason popup, button active again.
	BB.round_add_on("skip_blind", function(native_run, e)
		if not S.COMPETITIVE then return BB.PASS end -- vanilla skip: fully native (mode split)
		if F.run_start_pending() then waiting(e); return end
		if F.relink_block_line() then F.popup(F.relink_block_line(), G.C.RED); if e then e.disable_button = nil end; return end
		-- THE PRESS SOUND: in a server run the press is voiced ONCE, at the press, by the ONE owner (STYLE.sound.skip_press through the sound
		-- owner) -- not here but where the press BEGINS: opts.cue below makes lib/action.lua's begin_record voice it, so a click the runner
		-- refuses (a second one while the first is out) is mute and a begun press sounds exactly once, whatever the click speed. Native's own
		-- generic1 is off at its source (lovely run.skip_blind_effect_animation), so when native's skip body runs (at the press, or a round
		-- trip later at the reply, for a held skip) it adds nothing: the WHEN is the press's, always.
		-- The one press with no action to begin yet (no live run: the run is opened first) voices at the press itself, and its send carries no cue.
		local press_voiced = false
		local native_done = false
		local press_tag = nil -- the offered tag's icon, added at the press like vanilla's skip_blind (button_callbacks.lua add_tag), not 0.4 s after the reply
		local skip_called = false -- LATENCY L5: an optimistic skip's start already ran native's skip; the reply's step must not repeat it
		local function call_skip()
			if skip_called then return nil end
			skip_called = true
			return native_run(e)
		end
		-- native's skip, then the renders that must trail it: the reply's tag steps (acc.steps), each with its style.
		local function native(acc)
			if native_done then return end
			native_done = true
			acc = acc or {}
			-- the reactions to the skip are vanilla's own skip_blind walk (button_callbacks.lua :2815), answered by the generic
			-- calculate from this reply (lib/calc.lua), active in `accepted`. An optimistic skip raised the walk at the press (press_open in
			-- `start`): its answer waits in vanilla's queue and ends the walk itself (lib/calc.lua press_landed), nothing is raised here.
			-- A held skip (hidden tag) runs native's skip from this reply: active BEFORE the call it answers there.
			local walk_ran = skip_called
			local ret = call_skip()
			if not walk_ran and acc.active and acc.active > 0 then
				local done = function() pcall(F.joker_calc.walk_done, "skip_blind") end
				local queued = pcall(function() F.bb_event(Event({ trigger = "immediate", func = function() done(); return true end })) end)
				if not queued then done() end
			end
			-- the offered tag's icon is on screen the moment the reply lands (vanilla adds it in skip_blind itself): the non-optimistic path
			-- (the first skip of a run, a hidden-content tag) adds it here. The key is the SERVER's offered tag.
			if not press_tag then press_tag = add_press_tag(acc.offered, acc.hand) end
			-- the reply's tag steps claim their icons NOW (so no row fix the screen of this reply pops or removes one a second time)
			local ops = claim_tag_steps(acc.steps or {}, press_tag, acc.hand, acc.offered)
			local has_pop = ops.pops > 0
			if acc.boss_reroll then set_boss_tag_lock(true) end -- tag.lua:285-286: held until the reroll has run
			-- the skip reply's stream plays behind native's skip chain; the view applies at the drain. A skip with nothing to voice keeps
			-- its own adoption (no apply_view here, the tag fix the screen below owns the row).
			local voiced = false
			local leads = false -- the press tag's step style puts its work AHEAD of its pop (a level-up)
			local function voice()
				if voiced then return true end
				if acc.reply then
					local paid = ops.paid ~= 0
					local rep = M.skip_voice_reply(acc.reply, acc.created, paid)
					-- the player is handed the reply WITHOUT the entries the walk voices
					if acc.active and acc.active > 0 then rep = F.joker_calc.without_owned(rep) end
					-- the pops paid their steps' dollars: the stream's cleanup measures from the money AFTER them
					local base = acc.pre_view
					if paid and type(base) == "table" and tonumber(base.money) then
						local pv = {}
						for k, v in pairs(base) do pv[k] = v end
						pv.money = tonumber(base.money) + ops.paid
						base = pv
					end
					voiced = F.voice_reply(rep, acc.reply.view, base, { only_stream = true, kind = leads and "tag" or nil })
				end
				return voiced
			end
			-- what a consumed tag did (money, a level) is the stream BEHIND its pop (the server's entries follow the TAG_CONSUMED), so with a
			-- pop the stream is voiced from build_pop below, after the pops' events are queued
			if not has_pop then voice() end
			-- A re-rolled boss: vanilla rerolls it INSIDE the tag pop's func (tag.lua:284-290), i.e. after the pop's attention text and
			-- generic1/holo1. Run the reroll from the pop's func; with no pop to wait for, right behind native's skip.
			local function boss_reroll()
				if not acc.boss_reroll then return end
				local key = acc.boss_reroll
				acc.boss_reroll = nil
				pcall(function()
					if G.P_BLINDS and G.P_BLINDS[key] and G.FUNCS.reroll_boss then
						F.logln("skip re-rolled the boss to " .. key .. " (native rebuild)")
						G.from_boss_tag = true
						G.FUNCS.reroll_boss(nil)
					end
				end)
				release_boss_tag_lock() -- also when nothing was rerolled: the lock never outlives this step
			end
			-- the jokers the reply added to the row: made inside yep's func, synchronously, as tag.lua:131-137 does (the server's rows through
			-- the ONE create op), then the hold is let go of
			local function spawn_tag_jokers()
				local created = acc.created
				if not (created and #created > 0) then return end
				acc.created = nil
				local uids = {}
				for i, c in ipairs(created) do
					uids[i] = c.uid
					local info = { origin = "TAG", source = acc.offered, area = "jokers" }
					if F.player then pcall(F.player.create_card, c.uid, c.row and c.row.key, info)
					else pcall(F.spawn_created, c.uid, c.row and c.row.key, true) end
				end
				pcall(F.release_creates, uids)
			end
			-- what the offered tag's pop brings in its func: the row's new jokers, the re-rolled boss, the server's open pack
			local function after_pop()
				pcall(spawn_tag_jokers)
				pcall(boss_reroll)
				-- the pack the server opened with this reply opens here, in the pop's func (tag.lua:210-220); one this screen cannot open yet
				-- is the pack watcher's
				local opened = false
				if S.ONLINE and S.VIEW and S.VIEW.openPack and S.VIEW.phase == "BLIND_SELECT"
					and G.STATE == G.STATES.BLIND_SELECT and not G.booster_pack then
					local okp, res = pcall(F.open_tag_pack_now)
					opened = okp and res == true
				end
				if not opened then F.fix_screen_tag_pack() end
			end
			-- vanilla applies the skip tag from inside an event queued by native's skip, AFTER that event's own delay(0.3)
			-- (button_callbacks.lua:2764-2779), so the yep events and everything they append sit behind native's wait and nothing else.
			local function build_pop()
				-- a tag whose step style leads (a level-up) shows its work AHEAD of its pop: the stream is queued first, the pops behind it
				leads = M.tag_leads(ops)
				if leads then voice() end
				local hooked = run_tag_ops(ops, after_pop)
				if not hooked then pcall(spawn_tag_jokers); pcall(boss_reroll); pcall(F.fix_screen_tag_pack) end
				if has_pop and not voice() and acc.money_due and ops.paid == 0 then F.queue_money_render() end
			end
			if acc.has_pop or #ops > 0 or acc.boss_reroll then
				local ran = false
				local function run_pop()
					if ran then return end
					ran = true
					if W.pending_skip_pop and W.pending_skip_pop.run == run_pop then W.pending_skip_pop = nil end
					pcall(build_pop)
				end
				-- vanilla pops the tag from its own Tag:apply_to_run, inside native's skip event: the gate runs the steps from that call, on
				-- vanilla's frame; the event behind is only for a reply that lands after the pass
				local ctx_type = ops.press_pop and M.step_context(ops.press_pop.step)
				if ctx_type and press_tag then W.pending_skip_pop = { tag = press_tag, ctx = ctx_type, run = run_pop } end
				local queued = pcall(function()
					F.bb_event(Event({ trigger = "immediate", func = function() run_pop(); return true end }))
				end)
				if not queued then run_pop() end
			end
			-- ONE money author per reply: when the player voiced the stream its cleanup already eases the money to the view, so this render
			-- runs only for a reply nothing voiced.
			if acc.money_due and not voiced and not has_pop then F.queue_money_render() end
			return ret
		end
		local function accepted(r, preBoss, preOffered, preHeld, pre_view)
			local acc = { reply = r, pre_view = pre_view, offered = preOffered, hand = M.offered_hand(pre_view), steps = M.tag_steps(r.replay) }
			for _, s in ipairs(acc.steps) do if s.kind == "pop" then acc.has_pop = true end end
			local jc = F.joker_calc
			local active = jc and select(2, pcall(function()
				-- the walk raised at the press: the reply is indexed for its waiting answers; a held skip arms for the raise native makes next
				if jc.press_pending("skip_blind") then return jc.press_landed("skip_blind", r.replay, r.view, pre_view, r.events) end
				return jc.arm_native("skip_blind", r.replay, r.view, pre_view, r.events)
			end))
			acc.active = type(active) == "number" and active or 0
			if r.view then F.view_take_update(r.view) end
			acc.money_due = true -- a skip tag can pay on grant (Handy/Garbage/Speed/Economy): rendered after native's skip
			F.logln("skip -> server skipBlind (phase=" .. tostring(r.view and r.view.phase) ..
				" req=" .. tostring(r.view and r.view.requirement) ..
				" tag=" .. tostring(r.view and r.view.heldTags and r.view.heldTags[#r.view.heldTags]) .. ")")
			if r.view then F.view_take_update(r.view) end
			pcall(F.write_server_blind_select) -- select tables stay the server's for the (live) select screen
			-- A pack tag opened its free booster on the SERVER with this very reply (VIEW.openPack at
			-- BLIND_SELECT). The skip path takes in the view itself and never runs apply_view, so the pack
			-- watcher must be started here; it opens the native booster once native is idle.
			-- While online native's add_tag / apply_to_run are switched off: the tags this reply granted and consumed are played from its own
			-- steps (native(), below). Offline, native runs the tag itself.
			if S.ONLINE and acc.has_pop then
				-- the jokers the reply added to the row are held back from every row fix the screen until the pop's func spawns them
				acc.created = M.skip_created_jokers(pre_view, r.view)
				if #acc.created > 0 then
					local uids = {}
					for i, c in ipairs(acc.created) do uids[i] = c.uid end
					F.wait_for_animation_creates(uids)
				end
			end
			-- A pop first when the reply has one: a pack opens from the pop's own func (below), as vanilla's does (tag.lua:210-220).
			if not acc.has_pop then pcall(F.fix_screen_tag_pack) end
			-- Boss Tag: the server rerolls the ante's boss ON GRANT. The honest signal is the SERVER's
			-- boss changing ACROSS THE SKIP (pre vs post). Comparing against native's blind_choices
			-- table false-fired on EVERY pre-go online skip (the table still held native's own roll --
			-- the fills from server were ONLINE-gated), so every skip played a bogus boss-reroll animation.
			pcall(function()
				local sb = r.view and r.view.blindSelect and r.view.blindSelect.boss
					and r.view.blindSelect.boss.bossKey
				if sb and preBoss and sb ~= preBoss then acc.boss_reroll = sb end -- played by native(): behind the tag pop
			end)
			-- Native's _skip adds ITS OWN rolled tag next; fix the screen the tag row to the SERVER's held
			-- tags AFTER that (deferred), so the player sees the tag they actually earned (skip reward).
			if G.E_MANAGER and Event then
				F.bb_event(Event({ trigger = "after", delay = 0.4, blocking = false,
					func = function() pcall(F.fix_screen_tags_to_server); return true end }))
			end
			return acc
		end
		local function send()
			-- The server boss BEFORE the skip: server-vs-server is the only honest Boss-Tag signal. Captured now, before
			-- the send, from the view (never from native).
			local preBoss = S.VIEW and S.VIEW.blindSelect and S.VIEW.blindSelect.boss and S.VIEW.blindSelect.boss.bossKey
			local preOffered, preHeld = S.VIEW and S.VIEW.offeredTag, S.VIEW and S.VIEW.heldTags
			local pre_view = S.VIEW -- the player's baseline: the view the skip was sent against
			local opts = { e = e, label = "skipBlind", still_valid = function() return at_state("BLIND_SELECT") end,
				cue = (not press_voiced) and "skip_press" or nil }
			if M.skip_guard(S.VIEW) then
				-- LATENCY L5: the view declares when the offered tag fires: native's skip runs at the press (vanilla's skip chain, the tag
				-- icon), the reply's renders (the tag pop, the pack / boss / jokers / hand the tag makes, money, the tag row) trail it.
				-- Only a view that declares nothing stays held (above).
				-- The server's own verdict (canSkipBlind on a live BLIND_SELECT view) is the whole gate: the first skip of a run is the same press as
				-- every later one.
				opts.guard, opts.optimistic = M.skip_guard, true
				opts.start = function()
					-- vanilla raises skip_blind inside the event native's skip queues: the jokers asked there are answered from the reply
					if F.joker_calc then pcall(F.joker_calc.press_open, "skip_blind") end
					call_skip()
					press_tag = add_press_tag(preOffered, M.offered_hand(pre_view))
				end
				opts.still_valid_started = function() return at_state("BLIND_SELECT") end
				-- an ACCEPTED skip the screen moved on from (action.lua calls this, k never runs): the view is taken in and the answers waiting
				-- in vanilla's queue are released quietly (press_open at the start is never left held)
				opts.moved_on = function(r, rec)
					F.moved_on_take_update(r, rec)
					pcall(F.joker_calc.press_refused, "skip_blind")
				end
				opts.undo_press = function(r)
					-- a REFUSAL or no reply (never an accepted one): native already skipped. The reply's view (or, with no reply, the unchanged
					-- one) is the truth. Native's _skip advanced the blind deck and the panel states (button_callbacks.lua:2755-2762); the
					-- blind-select renderer puts them back from the view through its own writer. The view object is the SAME one after a
					-- no-reply, so its once-per-view guard is released first.
					if r and r.view then F.view_take_update(r.view) end
					-- the answers waiting in vanilla's queue are released quietly: a refused skip has no reaction to say
					if F.joker_calc then pcall(F.joker_calc.press_refused, "skip_blind") end
					if press_tag and press_tag.remove then pcall(function() press_tag:remove() end); press_tag = nil end
					local bsr = F.render and F.render.blind_select
					if bsr and bsr.rerender then pcall(bsr.rerender) end
					F.logln("skip REJECTED after an optimistic skip: " .. F.fail_log(r))
					F.popup("CAN'T SKIP: " .. string.upper(F.fail_text(r)), G.C.RED)
					if e then e.disable_button = nil end
				end
			end
			F.action("skipBlind", "", function(r)
				if not (r and r.accepted) then
					local text = F.fail_text(r)
					F.logln("skip REJECTED: " .. F.fail_log(r) .. " (boss/pvp can't skip)")
					F.arm_run_start_pack(S.VIEW) -- a server pack still open (PACK_OPEN): show it, as the select refusal does
					F.popup("CAN'T SKIP: " .. string.upper(text), G.C.RED)
					if e then e.disable_button = nil end
					return
				end
				local okp, acc = pcall(accepted, r, preBoss, preOffered, preHeld, pre_view)
				if not okp then log.warn("skip_blind: taking in the reply threw: " .. tostring(acc)); acc = nil end
				return native(acc)
			end, opts)
		end
		-- The run is opened at run start (start_run hook), so normally it's already live here. Fallback:
		-- if somehow no run is live, open one (newRun -> BLIND_SELECT, exactly where we're skipping from)
		-- before skipping -- otherwise skipBlind never reaches the server and the next select opens a fresh
		-- Small run (the "Big blind shows 300 after skipping" bug).
		if S.RUN_LIVE and S.CONN then return send() end
		local stage0, game0 = G and G.STAGE, G and G.GAME
		local tok = {}
		press_voiced = true
		if F.player and F.player.voice then pcall(F.player.voice, "skip_press") end
		F.run_start_set(tok)
		F.set_run_lock(true)
		F.start_run_async(function(v, err)
			if not F.run_start_is(tok) then return end
			F.end_run_start(tok)
			if err == STALE then return end
			if err == BUSY then waiting(e); return end
			if not v then
				F.logln("skip: server UNREACHABLE -> cannot go online")
				F.popup("NOT CONNECTED \226\128\148 competitive server unreachable", G.C.RED)
				return native()
			end
			F.view_clear(); F.view_take_update(v); S.RUN_LIVE, S.ONLINE = true, true -- the run is the server's from this reply on
			F.logln("skip: opened server run (fallback) -> phase " .. tostring(v and v.phase))
			send()
		end, function()
			return F.run_start_is(tok) and S.COMPETITIVE == true and (G and G.STAGE) == stage0 and (G and G.GAME) == game0
				and at_state("BLIND_SELECT")
		end)
	end)

	-- 6) Tag:apply_to_run -- SWITCH OFF native tag EFFECTS while online (the #1 systemic divergence). Native
	-- runs its OWN tag system in parallel: Top-up spawns jokers, Skip/Garbage/Handy ease dollars, Boss/
	-- Orbital reroll the boss -- all autonomous grants the SERVER owns authoritatively (tag.lua:115+).
	-- No-op makes native tags inert (icons still show); every caller reads the return only as
	-- `if apply_to_run() then break end`, so a nil return simply doesn't break and no flow depends on it.
	-- HIGHEST-RISK hook -> kill-switch: set `SLATRO_SWITCH_OFF_TAGS=false` in the console to restore native
	-- tags if blind-select/shop ever misbehaves. (Server-granted tag effects still apply server-side.)
	-- the gate is the srv5 fork edit in the retired fork's Tag:apply_to_run (online only, site apply_to_run_tag; the
	-- shop.lua add-on on the vanilla patch's site `apply_to_run` is a different native, the one SMODS' own Tag:apply_to_run wraps).
	do
		BB.round_add_on("apply_to_run_tag", function(_, self, ctx)
			if rawget(_G, "SLATRO_SWITCH_OFF_TAGS") ~= false then
				-- the skip's tag steps, at vanilla's call site (the pass inside native's skip event)
				local active = W.pending_skip_pop
				if active and self == active.tag and ctx and ctx.type == active.ctx then
					W.pending_skip_pop = nil
					active.run()
				end
				-- A tag the server consumed at Select pops where vanilla's does: the round_start_bonus pass of
				-- update_draw_to_hand (game.lua:3215), which calls this for every held tag.
				if self.slatro_pop_at_draw and ctx and ctx.type == "round_start_bonus" and self.yep then
					self.slatro_pop_at_draw = nil
					pcall(self.yep, self, "+", tag_pop_colour(self.key), function() return true end)
					M.write_hand_step(self.key) -- the hand size this tag left behind (its entry's), written in this call like native's change_size
				end
				-- (An eval tag the server paid pops from its round-eval tag row, F.pop_eval_tags; evaluate_round, whose tag pass
				-- called apply_to_run({type="eval"}) here, is silenced while the mod owns the round end.)
				return nil
			end
			return BB.PASS
		end)
	end

	-- Native tag-row inserts: add_tag has 5 callers (skip grant bc:2757, Diet Cola card.lua:2364,
	-- tag-in-tag tag.lua:327, Anaglyph back.lua:114, run-start game.lua:2428) -- ALL grants the
	-- server owns; fix_screen_tags renders the row from heldTags. Select-screen display tags are
	-- bare Tag() constructions (UI_definitions.lua:1464) and unaffected.
	local add_passthrough = false
	ServerDriven.register("tags.native_add", { kind = "turned_off", target = "add_tag",
		desc = "native tag-row inserts blocked; the row renders from the server's heldTags",
		install = function()
		if type(rawget(_G, "add_tag")) ~= "function" then error("no add_tag") end
		-- F.native_add_tag = the REAL add_tag, for the tag renderer: it raises add_passthrough and calls the gated global, whose add-on
		-- below answers BB.PASS at once so native's own body runs (never the switch off, never a stored reference to native)
		F.native_add_tag = function(_tag)
			local fn = rawget(_G, "add_tag")
			-- ONE-SHOT, like sel_passthrough: the add-on clears the flag first, so an add_tag nested in native's body hits the gate
			add_passthrough = true
			local ok, res = xpcall(fn, debug.traceback, _tag)
			add_passthrough = false
			if not ok then error(res, 0) end
			return res
		end
	end })
	-- the gate is the srv5 fork edit in the retired fork's add_tag (online only): while online a native tag insert is swallowed.
	BB.round_add_on("add_tag", function(_, _tag)
		if add_passthrough then add_passthrough = false; return BB.PASS end
		ServerDriven.hit("tags.native_add")
		return nil
	end)
end --@wrap

M.test_exports = { --@wrap
	fix_screen_tags = F.fix_screen_tags_to_server,
} --@wrap

return M --@wrap
end --@wrap
