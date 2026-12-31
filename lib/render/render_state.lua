-- Part of lib/render/renderer.lua: the game's per-frame state handlers (drawing hand, selecting hand, hand played) made display-only.
--
-- Technical notes:
-- Covers the update_draw_to_hand / update_selecting_hand / update_hand_played add-ons. Loaded by renderer.lua (called with S, F, ctx, M, W),
-- which registers them in M.install. Never decides a phase from native state.
return function(S, F, ctx, M, W)
local Core, ScreenAreas, ev = W.Core, W.ScreenAreas, W.ev

-- ---- the state handlers (render-only) --------------------------------------------------------------------------------------

local function clear_screens(self)
	if self.buttons then self.buttons:remove(); self.buttons = nil end
	if self.shop then self.shop:remove(); self.shop = nil end
end

-- (a add-on of the BB.update_draw_to_hand handler, lovely/round.toml: BB.PASS = the native body runs)
local function update_draw_to_hand(self, dt)
	if not M.active("update_draw_to_hand") then return BB.PASS end
	clear_screens(self)
	if not G.STATE_COMPLETE then
		G.STATE_COMPLETE = true
		-- vanilla's round_start_bonus pass (game.lua:3207-3209), called for every held tag: Tag:apply_to_run is gated online (run.lua,
		-- apply_to_run_tag), which pops a Juggle the server consumed at Select and runs nothing else
		for _, t in ipairs(G.GAME and G.GAME.tags or {}) do pcall(t.apply_to_run, t, { type = "round_start_bonus" }) end
		pcall(function() ease_background_colour_blind(G.STATES.DRAW_TO_HAND) end)
		-- vanilla queues the draw inside one blocking immediate event (game.lua:3219-3224); that event costs the events behind it a frame
		-- the view is the one THIS frame's screen area check passed on (never re-read when the event runs: a push taken in in between is another
		-- scene's view, and M.deal abandons a deal whose view is no longer current)
		--   CLASS: a deal took its scene from the view at event time, so a deal queued in the round ran under the round end's screen area (the
		--   deal's own scene check compared the new view with itself); the scene is now fixed at the frame that queued it.
		local view = S.VIEW
		ev("immediate", nil, function() M.deal(view); return true end)
	end
end

-- The selecting-hand step is VANILLA's own function (Game:update_selecting_hand): the deck preview on hover, the Play / Discard buttons, the shop
-- removal and the focus recall run from the game's text. The two round-end tests in it are the server's and are switched off at their source
-- while this renderer owns the step (lovely/handstep.toml asks BB.hand_step_owned); save_run is a no-op while online (lovely run.save_run).
--   CLASS: a copied vanilla function drifts from the game and duplicates behaviour the game already runs; the copy is gone, the native runs.
local function hand_step_owned() return M.active("update_selecting_hand") end

-- The patch check of the markers that sit in bodies this step runs behind (lib/lovely_check.lua RUNTIME_IDS; a diagnostic, never a decision):
--   handstep.*            the native step ran under this add-on on an earlier frame (entry_round_end: one of those frames was an entry)
--   press.tail_*          vanilla's sink ran for a press (F.sink_press_seen): the tail's frame, sink and counter lines ran ahead of it or with it,
--                         and the release event right behind it in the same pass of the queue
--   rows.acorn_flip_close the Acorn branch of set_blind ran (blind_select's acorn_turn, the evidence rows.acorn_flip is asked on)
local STEP_MARKS = { step = false, entry = false, tail = false, acorn = false, ran = false, entered = false }
local function step_markers(entering)
	local m, seen = STEP_MARKS, nil
	if m.ran and not m.step then m.step = true; seen = seen or {}; seen["handstep.empty_round_end"] = true end
	if m.entered and not m.entry then m.entry = true; seen = seen or {}; seen["handstep.entry_round_end"] = true end
	if not m.tail and F.sink_press_seen() then
		m.tail = true; seen = seen or {}
		for _, id in ipairs({ "press.tail_frame", "press.tail_sink", "press.tail_counters", "press.tail_release" }) do seen[id] = true end
	end
	local bsel = F.render.blind_select
	if not m.acorn and type(bsel) == "table" and bsel.acorn_turn then m.acorn = true; seen = seen or {}; seen["rows.acorn_flip_close"] = true end
	if seen then M.check_markers(seen) end
	m.ran = true -- (the native body runs right behind this add-on's PASS)
	if entering then m.entered = true end
end

local function update_selecting_hand(self, dt)
	if not M.active("update_selecting_hand") then return BB.PASS end
	M.cleaned_up_check()
	step_markers(not G.STATE_COMPLETE)
	return BB.PASS -- the native step runs
end

-- After a played hand the NEXT state is the server's word (view.phase), never native's chips-vs-blind comparison.
local function update_hand_played(self, dt)
	if not (S.ONLINE and S.VIEW) then return BB.PASS end -- (the native step runs: this is a add-on of the BB.update_hand_played handler)
	clear_screens(self)
	if not G.STATE_COMPLETE then
		G.STATE_COMPLETE = true
		local view = S.VIEW -- the view the hand was played into: the stand below evaluates it, never a view that replaced it
		ev("immediate", nil, function()
			-- the NEXT state is the scene that is current when the hand-off runs (S.VIEW): a push taken in while the count-up played may already
			-- have entered the round end (pvp_wait.lua keeps the count-up's label and leaves this flip to the hand-off). Deciding from the
			-- captured view sent a won PvP blind back to the hand (DRAW_TO_HAND -> SELECTING_HAND) under the round end's scene, and the round
			-- end never began.
			--   CLASS: a deferred transition decided the next scene from the view of the frame that queued it, not the scene that is current.
			local nxt = Core.after_play_state(ScreenAreas.phase_screen_area(S.VIEW or view), { pvp_wait = F.render and F.render.pvp_wait ~= nil })
			if nxt == "NEW_ROUND" or nxt == "ROUND_END" then M.stats.handoffs = M.stats.handoffs + 1 end
			-- ROUND_END is a marker: roundend's add-ons own the screen; the native label NEW_ROUND only starts update_new_round's gate
			if nxt == "ROUND_END" then nxt = "NEW_ROUND" end
			-- BMP's stand: the last hand played into PVP_PENDING discards the held hand here (game_state.lua:211-214), by vanilla's own sweep;
			-- roundend.stand_sweep is once per stood view, from the view alone (the END PVP reply calls the same function)
			--   CLASS: the last-hand stand skipped BMP's stand sweep.
			if view.phase == "PVP_PENDING" then
				local RE = F.render.roundend
				if RE and RE.stand_eval then pcall(RE.stand_eval, view) end
			end
			G.STATE = G.STATES[nxt] or G.STATES.NEW_ROUND
			G.STATE_COMPLETE = false
			return true
		end)
	end
end

M.state_handlers = { draw = update_draw_to_hand, played = update_hand_played } -- (the test hook point: test/render_press_spec.lua runs the native frame step over them)

W.update_draw_to_hand, W.update_selecting_hand, W.update_hand_played, W.hand_step_owned = update_draw_to_hand, update_selecting_hand, update_hand_played, hand_step_owned
end
