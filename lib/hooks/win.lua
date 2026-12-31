-- The win screen: shows the server's win flag and the Endless / New Run buttons.
-- Split out of lib/hooks/run.lua.
--
-- Technical notes:
-- Split out of lib/hooks/run.lua, moved as-is. Owns the server's win flag (F.render_win), the win overlay raised by the server's pending
-- choice (F.raise_win_screen, with the native win_game turned off) and its two buttons, which send first (Endless = exit_overlay_menu,
-- New Run = notify_then_setup_run).
-- Written as a function that receives (S, F, ctx) and returns its table; see lib/transport.lua.

return function(S, F, ctx) --@wrap
local ServerDriven, messages = ctx.ServerDriven, ctx.messages --@wrap
local M = {} --@wrap
local verdict = ctx.load_lib("lib/run_common.lua").new(F, messages).verdict -- the helpers the run-family modules share

-- The guards read the VIEW only (never native). Exactly `true` vouches; an older server with no verdict never takes the optimistic path.
function M.continue_guard(view) return verdict(view, "canContinueEndless") == true end

-- THE WIN SCREEN (Endless). The server marks the win-ante Boss beaten and then accepts only continueEndless / endRun
-- (view.actions.canContinueEndless / canEndRun; every other action is refused WIN_CHOICE_PENDING). Native opens the same
-- overlay itself from end_round (state_events.lua:111-168 -> win_game -> create_UIBox_win, UI_definitions.lua:2785), so the
-- mod only gates it by the server's word: shown when the server says the choice is pending (also when native would not
-- have), suppressed when it does not, and its three buttons -- Endless (exit_overlay_menu), New Run (notify_then_setup_run)
-- and Main Menu (go_to_menu, lib/hooks/match.lua) -- send the action first. win_up = the overlay was asked for and its
-- choice is unanswered; module-private, a render fact only (the pending decision itself is always S.VIEW.actions).
local win_up = false
-- the mod's own flag, for the idle report (renderer scene_built): the overlay pauses the game, so the eval behind it waits for the choice
function F.win_screen_up() return win_up end

function F.win_pending() -- server-vs-server: the online run's view says the win choice is open
	return S.ONLINE == true and S.RUN_LIVE == true and messages.win_choice_pending(S.VIEW)
end

ServerDriven.register("run.won", { kind = "write_server_value", target = "G.GAME.won",
	desc = "G.GAME.won = the server's facts.won (the win-ante Boss was beaten; stays true through Endless)" })
function F.render_win(view)
	view = view or S.VIEW
	local g = G and G.GAME
	if not (view and g) then return end
	local facts = view.facts
	local won = type(facts) == "table" and facts.won
	if type(won) ~= "boolean" then return end -- an older server: native's own flag stands
	g.won = won
	ServerDriven.hit("run.won")
end

-- The check_messages step that raises the overlay when the server's choice is pending and native did not open one itself (a reconnect
-- into the window, a win-ante that differs from native's). Native's own deferred win_game sets G.GAME.win_notified in end_round, so
-- once that is set native shows it and this stays out of the way.
function F.raise_win_screen()
	if win_up or not F.win_pending() then return false end
	-- the view says round end (the cash-out screen is the round-end owner's), and that owner's own screen is up: the overlay opens over it,
	-- never over the round end's animation (the owner's box, not native's state, says when)
	local re = F.render.roundend
	if not (G and G.GAME and not G.GAME.win_notified and not G.OVERLAY_MENU and F.view_stage(S.VIEW) == "ROUND_EVAL"
		and re and re.eval_up and re.eval_up()) then return false end
	if F.action_held() then return false end
	G.GAME.win_notified = true
	F.logln("win screen: the server's win choice is pending -> opening the native win overlay")
	local ok, err = pcall(function() win_game() end)
	if not ok then F.logln("win screen: win_game FAILED: " .. tostring(err)) end
	return true
end

ctx.on_leave(function() --@wrap
	win_up = false
end) --@wrap

-- a gated source is installed only when the lovely patch it rides on matched (the BBR_LOVELY marker set at chunk load); same
-- helper as shop.lua's. Returns the ServerDriven install closure: it raises (the report shows [INSTALL FAILED]) when the marker is missing.
local needs_patch = ctx.load_lib("lib/lovely_check.lua").needs_patch

function M.install() --@wrap
	-- 5m) The win screen (see win_up above). win_game is the one native entry (end_round's deferred event, DT_win_game, our check_messages).
	ServerDriven.register("run.win_screen", { kind = "turned_off", target = "win_game",
		desc = "native win_game runs only when the server says the win choice is pending (view.actions.canContinueEndless)",
		install = needs_patch("run.win_game") })
	-- the gate is lovely/run.toml run.win_game (online only, as the old condition's first term). BB.PASS = native's body.
	BB.round_add_on("win_game", function(_, ...)
		if S.UI_MOD and S.UI_MOD.match_end_native and S.UI_MOD.match_end_native("win") then return BB.PASS end -- a decided match's win: BMP action_win_game calls win_game
		if S.RUN_LIVE and messages.actions_of(S.VIEW) and type(messages.actions_of(S.VIEW).canContinueEndless) == "boolean" then
			if not messages.win_choice_pending(S.VIEW) then
				ServerDriven.hit("run.win_screen")
				F.logln("win screen: native asked for it, the server's run has not won -> suppressed")
				return nil
			end
			win_up = true
			-- vanilla's create_UIBox_win reads G.GAME.round_scores / hand_usage: the server's totals (the view the overlay is built from)
			-- go in BEFORE native's body builds it, never after (CLASS: a vanilla UI read of a server-owned value fed after the screen).
			local re = F.render.run_end
			local summary = S.VIEW and S.VIEW.runSummary
			if re and re.write_summary and summary then re.write_summary(summary) end
		end
		return BB.PASS
	end)

	-- Endless: the overlay's button is exit_overlay_menu (UI_definitions.lua:2792). While the win choice is open and our
	-- overlay is up, closing it IS the action: send continueEndless, close on the accepted reply, keep the overlay on a refusal.
	-- the gate is lovely/run.toml run.exit_overlay_menu (open shape); native_run is native's close.
	do
		BB.round_add_on("exit_overlay_menu", function(native_run, ...)
			if not (win_up and G.OVERLAY_MENU and F.win_pending()) then return BB.PASS end
			local args = { ... }
			local closed = false
			local opts = { label = "continue_endless", still_valid = function() return G.OVERLAY_MENU ~= nil end }
			if M.continue_guard(S.VIEW) then
				-- LATENCY L5: optimistic. The overlay closes at the press (the server's verdict on the view says the choice is open);
				-- a refusal opens the win screen again through the check_messages (win_notified cleared).
				opts.guard, opts.optimistic = M.continue_guard, true
				opts.start = function() closed = true; win_up = false; native_run(unpack(args)) end
				opts.still_valid_started = function() return true end
				opts.moved_on = function(r, rec) return F.moved_on_take_update(r, rec) end
				opts.undo_press = function(r)
					if r and r.view then F.view_take_update(r.view) end
					if r and r.accepted then return end
					F.logln("continueEndless REJECTED after an optimistic close: " .. F.fail_log(r))
					F.popup("CAN'T CONTINUE: " .. string.upper(F.fail_text(r)), G.C.RED)
					if G.GAME then G.GAME.win_notified = nil end -- the check_messages raises the overlay again while the choice is pending
				end
			end
			F.action("continueEndless", "", function(r)
				if not (r and r.accepted) then
					F.logln("continueEndless REJECTED: " .. F.fail_log(r))
					F.popup("CAN'T CONTINUE: " .. string.upper(F.fail_text(r)), G.C.RED)
					return
				end
				win_up = false
				if r.view then F.view_take_update(r.view) end
				F.logln("continueEndless -> the run goes on (cash-out next)")
				if closed then return end -- the optimistic start already closed the overlay
				return native_run(unpack(args))
			end, opts)
		end)
	end

	-- New Run on the win screen (UI_definitions.lua:2788): the server run ends first (endRun -> RUN_WON), then native sets up the next.
	-- the gate is lovely/run.toml run.notify_then_setup_run (open shape); native_run is native's setup.
	do
		BB.round_add_on("notify_then_setup_run", function(native_run, e)
			if not (win_up and F.win_pending()) then return BB.PASS end
			-- LATENCY L5 (animation steps deviation): endRun stays HELD, not optimistic. native's _new starts the next run's setup, whose newRun
			-- would need a second request in flight behind this one; the run is over only on the accepted reply. L10 revisits it.
			F.action("endRun", "", function(r)
				if not (r and r.accepted) then
					F.logln("endRun REJECTED: " .. F.fail_log(r))
					F.popup("CAN'T END RUN: " .. string.upper(F.fail_text(r)), G.C.RED)
					if e then e.disable_button = nil end
					return
				end
				win_up = false
				if r.view then F.view_take_update(r.view) end; S.RUN_LIVE = false -- run over: the next Select opens a fresh run
				F.logln("endRun -> server phase " .. tostring(r.view and r.view.phase))
				return native_run(e)
			end, { e = e, label = "end_run", still_valid = function() return G.OVERLAY_MENU ~= nil end })
		end)
	end
	if F.on_check_messages then F.on_check_messages(F.raise_win_screen) end
end --@wrap

return M --@wrap
end --@wrap
