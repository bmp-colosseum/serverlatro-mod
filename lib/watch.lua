-- Watching a finished game: the part that plays the recorded moves. Every frame while S.WATCH is set it asks lib/watch_link.lua what is
-- due, hands pushes straight back to the link, and presses each recorded action through the same buttons a player clicks, so the real game
-- shows the whole game with its own cards, animations and sounds.
--
-- Technical notes:
-- One performer per recorded action type (lib/watch_press.lua holds them and the finders); this file holds the frame loop, the timing and
-- the give-up rules. A performer is a function(P) called once per frame while the game can take a press, and answers "wait" (not yet),
-- "clicked" (the click went out) or nil, why (it cannot be done). The click lands in F.action -> F.request -> F.watch_link.request, which
-- answers it from the recording; the link finishes the item. Nothing here sends to a server, changes native state by hand or asks what
-- an item is (no per-item checks): cards are found by uid, buttons by the name the game gives them.
-- WHEN. A press starts at its recorded time (next_due) once the game is ready: no action in flight, no animation playing, the screen
-- built, no blocking event, no controller lock. The mod's own readers are used, never the harness's.
-- SPEED. When an item is due more than LATE_MS ago the game catches up (4x, or 16x while the room runs faster than 4x); otherwise it follows
-- the room's speed (1x to 16x, which the room says itself). The speed is only WANTED here (M.speed_override): lib/gamespeed.lua raises the frame's speed
-- factor to it where the factor is computed. G.SETTINGS and the mod's config are never written, so the viewer's own choice is never touched
-- and nothing can reach the settings file.
-- GIVE UP. A press that cannot be made (nothing to press, the game never ready, no request after the click) is cancelled, the link goes back
-- to a baseline at the item's time, and one log line says what and why. Three in a row pause the room and say so (state().problem). The
-- waits are measured in link-clock seconds, not frames (a fast machine runs many frames a second), and do not run while the viewer sits
-- in Options (the room is told, and the press waits).
-- INPUT. The viewer's own mouse press on a card or a game button is dropped before the controller sees it (the queued press is cleared
-- when what it would hit is a card or one of the game's action buttons). Options, settings and the watch controls are untouched.
--   CLASS: the viewer's hands on a game the mod is playing for them (two writers of one game).

return function(S, F, ctx)
	local log = ctx.log
	local M = {}
	local Press = F.watch_press -- lib/watch_press.lua, loaded just before this file

	M.READY_LIMIT_S = 30 -- seconds a press waits for the game to be ready before it is given up
	M.CLICK_LIMIT_S = 4 -- seconds after the click for the request to be taken by the link
	M.LATE_MS = 500 -- an item due longer ago than this makes the game catch up
	M.STUCK_MAX = 3 -- passed-over presses in a row that pause the room
	M.VALID_SPEEDS = { 1, 2, 4, 8, 16 } -- a replay may run faster than the settings offer: it is nobody's live game
	M.CATCH_UP = 4 -- the speed a late window runs at, unless the room itself runs faster

	M.enabled = true -- a spec that plays the performer's part itself switches it off
	local HOLD = false -- start nothing new (a harness seam: a check between two items)
	local P = nil -- the press in progress: { item, frames, waited, last, clicked_at, why, s = performer scratch }
	local STUCK, PASSED, DONE, PROBLEM = 0, 0, 0, nil
	local WATCH_GEN = nil -- the generation the counters above belong to
	local FAILED_N = -1 -- the latest item that was passed over: only a LATER item finishing proves the room is moving again
	local WANT = nil -- the game speed wanted right now (nil = the viewer's own), read by lib/gamespeed.lua
	local WARNED = {}

	-- ---- pure helpers (specs) ---------------------------------------------------------------------------------------------------------
	-- the smallest valid game speed that is at least `want`, never above the fastest
	function M.valid_speed_for(want)
		for _, s in ipairs(M.VALID_SPEEDS) do if want <= s + 1e-9 then return s end end
		return M.VALID_SPEEDS[#M.VALID_SPEEDS]
	end

	-- the speed the game should run at: `own` is the viewer's setting, `rate` the room's observed speed, `late_ms` how long the head item
	-- has been due. nil = leave the viewer's own setting alone.
	function M.wanted_speed(own, rate, late_ms)
		own = tonumber(own) or 1
		local want
		if (late_ms or 0) > M.LATE_MS then want = (tonumber(rate) or 1) > M.CATCH_UP and M.VALID_SPEEDS[#M.VALID_SPEEDS] or M.CATCH_UP
		else want = M.valid_speed_for(math.max(own, tonumber(rate) or 1)) end
		if want <= own then return nil end
		return want
	end

	-- ---- speed override -----------------------------------------------------------------------------------------------------------------
	local function restore_speed() WANT = nil end
	M.restore_speed = restore_speed

	-- The speed lib/gamespeed.lua should run the frame at, or nil (the viewer's own setting). Only while a watch is open.
	function M.speed_override()
		if not S.WATCH then return nil end
		return WANT
	end

	local function speed_step(st, head)
		local late = head and (st.position - (tonumber(head.t) or 0)) or 0
		if P ~= nil and P.item then late = math.max(late, st.position - (tonumber(P.item.t) or 0)) end
		local own = G and G.SETTINGS and G.SETTINGS.GAMESPEED
		WANT = M.wanted_speed(own, st.speed, late)
	end

	-- ---- readiness -----------------------------------------------------------------------------------------------------------------------
	-- Can the game take a press right now? (render reads for WHEN, never WHAT.) Returns true, or false and why.
	function M.ready()
		if not (G and G.E_MANAGER and G.CONTROLLER) then return false, "no game" end
		if F.action_held() then return false, "an action is in flight" end
		if F.player.active() then return false, "an animation is playing" end
		if F.render.scene_built(S.VIEW) == false then return false, "the screen is being built" end
		for _, q in pairs(G.E_MANAGER.queues or {}) do
			for _, e in ipairs(q) do
				if e.blocking ~= false and not e.complete then return false, "a blocking event is queued" end
			end
		end
		for _, v in pairs(G.CONTROLLER.locks or {}) do
			if v then return false, "the controller is locked" end
		end
		return true
	end

	-- Nothing is being pressed or shown (lib/watch_link.lua tells the room).
	function M.idle() return P == nil and M.ready() == true end

	-- ---- the frame -----------------------------------------------------------------------------------------------------------------------
	local function describe(item)
		return tostring(item.action) .. " n=" .. tostring(item.n) .. " t=" .. tostring(item.t)
	end

	local function give_up(why)
		local item = P.item
		PASSED = PASSED + 1
		STUCK = STUCK + 1
		log.warn("[WATCH] passed over " .. describe(item) .. ": " .. tostring(why))
		local L = F.watch_link
		L.cancel_press(item.n)
		P = nil
		restore_speed()
		FAILED_N = math.max(FAILED_N, tonumber(item.n) or 0)
		L.rebaseline(tonumber(item.t) or 0)
		if STUCK >= M.STUCK_MAX then
			PROBLEM = "the game could not be shown: " .. tostring(why)
			L.pause()
			pcall(function() F.popup("WATCH PAUSED: COULD NOT SHOW THIS GAME", G.C.RED) end)
			STUCK = 0
		end
	end

	local function finished(st)
		return st.awaiting ~= P.item.n
	end

	-- time the press has waited, in link-clock seconds; a frame with the viewer in Options adds nothing
	local function advance(paused)
		local t = F.link_clock()
		if P.last ~= nil and not paused then P.waited = P.waited + (t - P.last) end
		P.last = t
	end

	local function press_step(st)
		P.frames = P.frames + 1
		advance(false)
		if P.clicked_at then
			if P.item.taken or finished(st) then
				if finished(st) then
					-- three passed-over presses in a row pause the room: only an item LATER than the failed one finishing breaks the run
					-- (an earlier one finishing again after a snap back proves nothing)
					if (tonumber(P.item.n) or 0) > FAILED_N then STUCK = 0 end
					P = nil; DONE = DONE + 1
				end
				return
			end
			if P.waited - P.clicked_waited > M.CLICK_LIMIT_S then give_up("no request was sent after the click") end
			return
		end
		if finished(st) then P = nil; return end -- the link ended it (a seek or a close)
		if P.waited > M.READY_LIMIT_S then give_up(P.why or "the screen was never ready"); return end
		local ok, why = M.ready()
		if not ok then P.why = why; return end
		local perform = Press.performers[P.item.action]
		local ran, res, err = pcall(perform, P, P.item)
		if P == nil then return end -- the click ended the watch (a leave resets everything, this press with it)
		if not ran then give_up("performer failed: " .. tostring(res)); return end
		if res == "clicked" then P.clicked_at, P.clicked_waited = P.frames, P.waited
		elseif res == nil then give_up(err or "nothing to press")
		else P.why = P.s.why end
	end

	local function start(item)
		local L = F.watch_link
		if item.kind ~= "act" then L.deliver_push(item.n); return end
		if Press.performers[item.action] == nil then
			if not WARNED[item.action] then
				WARNED[item.action] = true
				log.warn("[WATCH] no performer for " .. tostring(item.action) .. ": passed over")
			end
			-- passed over: the screen lands on the state after the item (a baseline at its time), so later presses find their targets
			if L.start_press(item.n) then L.cancel_press(item.n); PASSED = PASSED + 1; L.rebaseline(tonumber(item.t) or 0) end
			return
		end
		if L.start_press(item.n) then P = { item = item, frames = 0, waited = 0, s = {} } end
	end

	-- The Buffer button only shows when the viewer's own "Buffer button" option is on AND the view in force says canBuffer, and a recorded
	-- buffered hand is pressed through it. A recorded game's views leave canBuffer out, and the viewer's option may be off. While such a press
	-- is in progress lib/ui/buffer_tag.lua reads this flag as "both are on" for the frame it builds the button: nothing is written anywhere
	-- (not the view, not the mod's config), so a view replaced in the middle of the press loses nothing and nothing can reach a file.
	function M.buffer_forced()
		return S.WATCH and P ~= nil and P.item ~= nil and P.item.action == "bufferHand" or false
	end

	local frame_step
	function M.tick(done)
		frame_step(done)
	end

	-- the game window sits in Options (vanilla's own pause): nothing is pressed, no wait runs, and the room is told
	-- (vanilla's pause also stands behind the win screen the recorded game itself opened: its "continue" press is made on that screen, so
	-- that pause is the game's, not the viewer's)
	local function window_paused()
		return G ~= nil and G.SETTINGS ~= nil and G.SETTINGS.paused == true and not F.win_screen_up()
	end

	function frame_step(done)
		if not done or not M.enabled then return end
		local L = F.watch_link
		if not S.WATCH then
			if P ~= nil or WANT ~= nil then P = nil; restore_speed() end
			return
		end
		M.block_viewer_input()
		local paused = window_paused()
		L.window_paused(paused)
		if paused then
			if P ~= nil then P.last = F.link_clock() end -- the time spent in Options is not waiting time
			return
		end
		local st = L.state()
		-- a new generation (a seek, a re-attach) is a new stretch of the recording: failures counted in the old one say nothing about it
		if st.generation ~= WATCH_GEN then WATCH_GEN, FAILED_N, STUCK = st.generation, -1, 0 end
		if st.seeking or not st.ready then
			if P ~= nil then P = nil end
			restore_speed()
			return
		end
		if st.playing and PROBLEM ~= nil then PROBLEM = nil end
		if P ~= nil then
			if st.generation ~= P.generation then P = nil; restore_speed() end -- a seek moved on: the press is void
		end
		local head = nil
		if P == nil then
			head = (not HOLD) and L.next_due() or nil
			if head ~= nil then P = nil; start(head); if P ~= nil then P.generation = st.generation end end
		end
		speed_step(st, head)
		if P ~= nil then press_step(L.state()) end
	end

	-- ---- the viewer's hands -----------------------------------------------------------------------------------------------------------
	-- The game's own action buttons: a click on one of these does nothing while watching.
	M.BLOCKED_BUTTONS = {}
	for _, b in ipairs({ "play_cards_from_highlighted", "discard_cards_from_highlighted", "select_blind", "skip_blind", "cash_out",
		"toggle_shop", "reroll_shop", "skip_booster", "buy_from_shop", "sell_card", "use_card", "sort_hand_value", "sort_hand_suit",
		"reroll_boss", "slatro_end_pvp", "slatro_buffer_press", "slatro_rematch" }) do M.BLOCKED_BUTTONS[b] = true end

	-- pure: would a press on this target be dropped? (target = what the controller would press; overlay = a menu is open)
	function M.blocks(target, overlay)
		if type(target) ~= "table" then return false end
		local conf = target.config
		if type(conf) == "table" and conf.button ~= nil then return M.BLOCKED_BUTTONS[conf.button] == true end
		if overlay then return false end
		return type(target.is) == "function" and target:is(rawget(_G, "Card")) or false
	end

	function M.block_viewer_input()
		local c = G and G.CONTROLLER
		if not (c and c.L_cursor_queue) then return end
		local target = c.hovering and c.hovering.target or c.focused and c.focused.target
		if M.blocks(target, G.OVERLAY_MENU ~= nil) then c.L_cursor_queue = nil end
	end

	-- ---- the end screen -------------------------------------------------------------------------------------------------------------------
	-- pure: how the recorded result reads for the seat that is watched. `opponent_id` is the other seat's id from the match start.
	-- Returns won, draw. A result that names no winner (winnerUnknown, or an empty winner with no draw) is a draw-style result, never a loss.
	function M.result_for(d, opponent_id)
		if type(d) ~= "table" then return false, false end
		if d.draw == true then return false, true end
		if d.winnerUnknown == true or d.winner == nil or d.winner == "" then return false, true end
		if opponent_id ~= nil and opponent_id ~= "" then return d.winner ~= opponent_id, false end
		return d.winner == S.PLAYER_ID, false
	end
	function F.watch_result(d, opponent_id) return M.result_for(d, opponent_id) end

	-- ---- reads ------------------------------------------------------------------------------------------------------------------------------
	function M.state()
		return { pressing = P and P.item.n or nil, passed = PASSED, done = DONE, stuck = STUCK, problem = PROBLEM, speed = WANT }
	end
	function M.problem() return PROBLEM end
	function M.hold(on) HOLD = on == true end

	ctx.on_leave(function() --@wrap
		P, STUCK, PASSED, DONE, PROBLEM, WARNED, HOLD, FAILED_N, WATCH_GEN = nil, 0, 0, 0, nil, {}, false, -1, nil
		restore_speed()
	end) --@wrap



	F.watch_play = M
	return M
end
