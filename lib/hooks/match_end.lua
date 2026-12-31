-- Part of lib/hooks/match.lua: how a match ends or is cancelled: end screen, forfeit confirm, cancel prompts, Options menu gating.
-- It shows what the server announced; it never works out an outcome.
--
-- Technical notes:
-- Covers the queued match-end screen, the pending-death plate, the cancel-by-agreement prompts and notice, the forfeit confirm, and the
-- Options / go_to_menu gates. Called from lib/hooks/match.lua (install, picker_tick), route_push (match_push) and the G.FUNCS actions
-- (match_actions). Never sends an action and never answers "did the match end" from native state; it only shows what the server pushed.
-- Loaded through ctx.load_lib; not a module (see bridge_files.parts).
return function(S, F, ctx, M, W)
local log, messages = ctx.log, ctx.messages
local mh_lib = W.mh_lib

W.last_cancel_reason = nil -- the last matchCancelled reason toasted (a stored notice arrives once, at the next sign-in); reset on leave

-- The persistent cancel notice. A matchCancelled with no live match (boot, splash, menu) is HELD here until the main menu is
-- up, then shown as an OK dialog that stays until dismissed. `dismissed` is the text the player already acknowledged: since W1c1 the
-- server sends a stored cancel notice once and drops it, but a repeat of the same words (a resend) must still not reopen. Cleared by
-- the next matchStart (a new match can be cancelled again for the same words). Deliberately NOT reset on leave.
W.cancel_notice = nil -- the English text waiting for / on screen
W.cancel_dismissed = nil

-- Cancel-by-agreement: the server owns the proposal and the VIEW carries it (cancelProposal, messages.cancel_state). `cancel_shown` is only
-- which prompt is ON SCREEN (a render target, nil | "waiting" | "prompt"); cancel_tick brings it to what the view says. `cancel_suppressed` is
-- the view in force when the player (or a decided push) closed the prompt: that view still lists the request, so it must not reopen it.
-- `cancel_pending` = we just sent proposeCancel, so a server refusal reason that follows is shown as given. Module-private; reset on leave.
W.cancel_shown = nil
W.cancel_suppressed = nil
W.cancel_pending = false
local function cancel_state() return messages.cancel_state(S.VIEW, S.PLAYER_ID) end
W.cancel_state = cancel_state

-- A match game is LIVE from its matchStart until its matchResult / matchCancelled: the one question "is leaving a forfeit?" and the
-- Options menu's FORFEIT button ask. Server pushes only (take_update_match, matchResult, matchCancelled), never native state.
W.match_over = false
local function match_live() return S.MATCH ~= nil and not W.match_over end

-- M2: the match-end screen is QUEUED behind the play that decided the match. The matchResult push is routed after the final `update`
-- (transport holds both behind S.PENDING_PLAY); its steps is voiced by the event player, so the screen opens only once the play's
-- reply has been consumed and native has nothing blocking left to animate (bounded, so a stuck event cannot hide the result).
-- pending_end = { won, opp, since } | nil. Module-private; reset on leave.
W.pending_end = nil
local END_WAIT_MAX = 12 -- seconds of the game's REAL timer (now_s)
W.status_plate_up = false -- the pendingDeath waiting plate (ours) is on screen

-- The bound is counted on the clock the play behind it is drawn on (the game's REAL timer), not the link clock: on a machine whose frames run
-- slower than the wall clock the link clock ran out mid-steps and the screen opened over the hand that decided the match, its life popup and
-- its cleanup still to come (12 s of wall for 5.3 s of the hand).
--   CLASS: a visible animation's timing read from a second clock (the link clock) while its drawing runs on the game's REAL timer.
local function now_s() return (G and G.TIMERS and G.TIMERS.REAL) or (F.link_clock and F.link_clock()) or 0 end

local function end_gate_open()
	if S.PENDING_PLAY ~= nil then return false end
	local q = G and G.E_MANAGER and G.E_MANAGER.queues and G.E_MANAGER.queues.base
	if q then
		for i = 1, #q do
			local ev = q[i]
			if ev and not ev.complete and ev.blocking ~= false and not ev.slatro_awaits_reply then return false end
		end
	end
	return true
end

-- The out-of-lives overlay (pendingDeath, ours): the native UIBox we opened, so closing it is identity, never a guess.
W.pending_death_ref = nil

-- Open BMP's out-of-lives screen: the end screen's body in its pending variant (lib/ui_competitive.lua show_pending_death builds it
-- from the dead seat's own roster). Returns false when the overlay did not open (the caller falls back to the waiting plate).
local function show_pending_death_screen(players, out)
	if not (S.UI_MOD and S.UI_MOD.show_pending_death) then return false end
	local ok, up = pcall(S.UI_MOD.show_pending_death, players, messages.opponent_display(S.VIEW, S.MATCH), out)
	if ok and up then W.pending_death_ref = G.OVERLAY_MENU or true end
	return ok and up == true
end

local function hide_status_plate()
	W.pending_death = nil -- a queued (not yet opened) out-of-lives screen goes with it
	if W.pending_death_ref then
		local ref = W.pending_death_ref
		W.pending_death_ref = nil
		if ref == G.OVERLAY_MENU then pcall(function() G.FUNCS.exit_overlay_menu() end) end
	end
	if W.status_plate_up then
		W.status_plate_up = false
		pcall(function() if S.UI_MOD and S.UI_MOD.hide_status_plate then S.UI_MOD.hide_status_plate() end end)
	end
end

-- Where the rematch stands, by the server's push ("waiting" = rematchPending, "offered" = rematchOffered, "declined" =
-- rematchDeclined). It goes to the end screen: the queued one's result while the deciding play is still being shown, otherwise the
-- screen on show (its Rematch button and status line read it; ui_competitive M.set_rematch). No copy is kept here.
local function rematch_stands(state)
	if W.pending_end then W.pending_end.result.rematch = state end
	pcall(function() if S.UI_MOD and S.UI_MOD.set_rematch then S.UI_MOD.set_rematch(state) end end)
end

local function show_end_now()
	local p = W.pending_end
	if not p then return end
	W.pending_end = nil
	hide_status_plate()
	pcall(F.hud_flush_cues) -- the opponent's last life / skip, voiced before the HUD that polls them is hidden
	if S.UI_MOD then
		local shown, err = pcall(function() S.UI_MOD.hide_pvp_hud(); S.UI_MOD.show_match_end(p.won, p.opp, p.result) end)
		F.logln(shown and ("MATCH END SCREEN requested (" .. (p.won and "won" or "lost") .. ")") or ("MATCH END SCREEN failed: " .. tostring(err)))
	else
		F.popup(p.won and "MATCH WON!" or "MATCH LOST", p.won and G.C.GREEN or G.C.RED)
	end
end

-- C: the out-of-lives screen is queued behind the play that cost the last life exactly as the match-end screen is (same gate, same
-- bound): it must not open the moment the push is routed, over the hand still scoring.
--   CLASS: two screens that end a seat's game opened by two different triggers; one trigger now (end_gate_open) for both.
-- pending_death = { players, blind, since, out } | nil. `out`: out of a game of three or more, which goes on (seatEliminated).
W.pending_death = nil

-- The opponent's name for a toast or prompt: the shared display function (cut to fit, "Opponent" when unnamed), never read off S.MATCH here.
local function short_name()
	return messages.opponent_display(S.VIEW, S.MATCH)
end

local function open_pending_death(p)
	W.status_plate_up = true
	-- BMP's out-of-lives screen (end_screen pending variant); the plate stays the fallback where the native overlay constructors are absent
	if not show_pending_death_screen(p.players, p.out) then pcall(function()
		if p.out then return S.UI_MOD.show_status_plate("You're out. The others are still playing") end
		if S.UI_MOD and S.UI_MOD.show_status_plate then
			S.UI_MOD.show_status_plate("Waiting for " .. short_name() .. " to finish "
				.. ((type(p.blind) == "string" and p.blind ~= "") and p.blind or "the blind"))
		end
	end) end
end

local function end_tick()
	if W.pending_end and (end_gate_open() or now_s() - W.pending_end.since > END_WAIT_MAX) then show_end_now() end
	local d = W.pending_death
	if d and (end_gate_open() or now_s() - d.since > END_WAIT_MAX) then
		W.pending_death = nil
		open_pending_death(d)
	end
end

-- We are out of a game of three or more (the server's seatEliminated names us) and it goes on: the out-of-lives screen, behind the play
-- that cost the last life like every end screen. "Keep Watching" takes it down; a press of Cash Out brings it back.
function F.show_we_are_out()
	if W.match_over or W.pending_end then return end
	W.pending_death = { out = true, since = now_s() }
	end_tick()
end

-- run.lua's cash_out wrap asks these (C6/M3): the match is decided, so a Cash Out press sends nothing.
function F.hide_out_screen() hide_status_plate() end
function F.match_is_over() return W.match_over end
function F.match_cashout_blocked()
	if W.pending_end then show_end_now(); return end -- the result is in and queued: raise it now
	if W.match_over then
		F.popup("THE MATCH IS OVER", G.C.ORANGE)
	elseif S.MATCH and S.MATCH.we_are_out then
		F.show_we_are_out()
	else
		F.popup("WAITING FOR OPPONENT", G.C.ORANGE) -- the other side is still playing the deciding blind
	end
end
-- The forfeit confirm dialog was opened from Main Menu ("menu": leaving follows the server's answer) or from FORFEIT (nil: the
-- matchResult push puts the result screen up). Module-private.
W.forfeit_exit = nil

-- A cancel notice (declined / withdrawn / expired / refused). F.popup's line sits at the top-left where a long one covers the
-- blind-name plate; this one is centred on the played-cards area (the vanilla `major` idiom of Tag/Blind popups), which is clear
-- of the left HUD panel. Same native attention_text; F.popup itself is untouched.
local function cancel_alert(text, colour, hold)
	text = tostring(text)
	pcall(function()
		attention_text({
			text = text, scale = math.min(0.75, 0.75 * 40 / math.max(1, #text)), hold = hold or 3, colour = colour or G.C.ORANGE, align = "cm",
			major = G.play, offset = { x = 0, y = -2.2 }, -- G.play centres on the hand top: lift into the empty table
			pos = { x = (G.ROOM and G.ROOM.T.w or 20) * 0.6, y = (G.ROOM and G.ROOM.T.h or 11) * 0.3 }, -- only used when G.play is absent
			maxw = 11,
		})
	end)
end

-- BMP's survivor notice (ui/game/pending_death.lua:25-33): the opponent is out of lives on a blind this seat is still playing. Native
-- attention_text with the numbers lib/ui/match_hud.lua SURVIVOR_NOTICE holds (BMP's wording, scale, hold and offset; default colour).
local function survivor_notice()
	local n = mh_lib().SURVIVOR_NOTICE
	-- BMP show_pending_death_notice (ui/game/pending_death.lua:26-28) shows nothing without a play area; so do we
	if not (G and G.play) then return end
	pcall(function()
		attention_text({ scale = n.scale, text = n.text, hold = n.hold, align = "cm", offset = { x = 0, y = n.offset_y }, major = G.play })
	end)
end

-- The text for a refused cancel action: the server's words as given, else a short fallback.
local function cancel_refusal_text(r, fallback)
	if type(r) == "table" then
		if type(r.rejection) == "string" and r.rejection ~= "" then return r.rejection end
		if type(r.message) == "string" and r.message ~= "" then return r.message end
	end
	return fallback
end

-- The main menu is up and nothing covers it (render readiness only: the splash and the menu fade-in are over).
local function menu_up()
	if not (G and G.STATES and G.STATE == G.STATES.MENU) then return false end
	local ui = G.MAIN_MENU_UI
	return ui ~= nil and ui.states ~= nil and ui.states.visible == true and G.OVERLAY_MENU == nil
end

local function notice_tick()
	-- back from a match to its lobby (F.back_to_lobby_ui): once the title menu is up the lobby page comes back with it
	if W.reopen_lobby and menu_up() then
		W.reopen_lobby = false
		if S.LOBBY ~= nil and G.FUNCS.slatro_competitive_menu then pcall(G.FUNCS.slatro_competitive_menu) end
	end
	if not W.cancel_notice or not menu_up() then return end
	if S.UI_MOD and S.UI_MOD.show_notice then pcall(S.UI_MOD.show_notice, W.cancel_notice) end
end

-- Close whatever cancel prompt is up (no note = silent), with an optional toast for the player. The view in force still lists the
-- request until the server's next view, so it is remembered as closed-against (cancel_tick reopens only for a newer view).
local function cancel_close(note, colour)
	local was = W.cancel_shown or cancel_state()
	W.cancel_shown, W.cancel_pending = nil, false
	W.cancel_suppressed = S.VIEW
	if was and S.UI_MOD and S.UI_MOD.hide_cancel then pcall(S.UI_MOD.hide_cancel) end
	if was and note then cancel_alert(note, colour or G.C.ORANGE, 3) end
end

-- Bring the prompt on screen to the one the view says (frame tick): render only, it decides nothing and sends nothing.
local function cancel_tick()
	local want = S.MATCH ~= nil and cancel_state() or nil
	if want ~= nil and S.VIEW == W.cancel_suppressed then want = nil end
	if want ~= nil then W.cancel_pending = false end -- the proposal stands: a refusal can no longer be the answer to the press
	local kind = want ~= nil and messages.cancel_kind(S.VIEW) or nil
	if want == W.cancel_shown and kind == W.cancel_shown_kind then return end
	local ui = S.UI_MOD
	if W.cancel_shown ~= nil and ui and ui.hide_cancel then pcall(ui.hide_cancel) end
	W.cancel_shown, W.cancel_shown_kind = want, kind
	if want == nil or not ui then return end
	if want == "waiting" then if ui.show_cancel_waiting then pcall(ui.show_cancel_waiting, kind) end
	elseif ui.show_cancel_prompt then pcall(ui.show_cancel_prompt, messages.opponent_display(S.VIEW, S.MATCH), kind) end
end

-- The in-match Esc menu: Settings, Mods, Collection, NEW SEED (when allowed), RETURN TO LOBBY, FORFEIT (two-player), BACK. The plan is pure
-- (lib/ui/esc_menu.lua): a two-player RETURN TO LOBBY is the agreed cancel, a solo one goes at once; NEW SEED: solo rolls at once, two-player asks.
local esc_lib
local function esc() -- built on first use (a spec swaps nothing here)
	if not esc_lib then esc_lib = ctx.load_lib("lib/ui/esc_menu.lua") end
	return esc_lib
end
function W.esc_plan(solo, cancel_offered) return esc().plan(solo, cancel_offered) end

-- Whether the in-run Options menu offers CANCEL MATCH (and with it the new-seed entry): never when the server says this match offers no
-- agreements (a game of three or more, S.MATCH.agreements_offered false, from matchStart); otherwise the HUD's own rule.
function W.cancel_menu_offered()
	local m = S.MATCH
	if m ~= nil and m.agreements_offered == false then return false end
	return mh_lib().cancel_offered(m, cancel_state(), W.cancel_pending)
end

-- Edits the native Options tree in place: the plan's entries go in right after Collection (inserted bottom-up so the list reads top-down),
-- then the entries that make no sense mid-match come out. Each step is its own pcall so one failing edit never leaves the menu half cut.
local function slim_options(def, plan)
	local ui = S.UI_MOD
	if not (ui and ui.insert_after_button) then return end
	for i = #plan.entries, 1, -1 do
		local e = plan.entries[i]
		local node = UIBox_button({ label = { e.label }, button = e.button, colour = G.C[e.colour], minw = 5 })
		ui.insert_after_button({ def }, "your_collection", node)
	end
	for _, name in ipairs(plan.hide) do pcall(esc().remove_button, { def }, name) end
end

-- 6g) the in-run Options menu's CANCEL MATCH / FORFEIT buttons (M.install calls this once)
function W.install_options_menu()
	-- 6g) create_UIBox_options: the in-run Options menu (Main Menu there is the forfeit) gains CANCEL MATCH under it while a match
	-- is live and no proposal is open. A tree edit of what the native builder returned; everywhere else a pure pass-through.
	-- Now the lovely patch menu.options_menu (lovely/menu.toml): it calls BB.options_menu(t) with the definition the native just built,
	-- before its `return t`; the edit is in place, so the returned def is the same table. Guard = none (the old wrap had none): the
	-- Options menu is built offline too, the checks below read S.MATCH / match_live themselves.
	-- the dev autopilot's pause-menu shots (menushots only): the real Options builder with a canned match standing
	if os.getenv("SRVLATRO_AUTOPILOT") == "menushots" then
		for kind, m in pairs({ pause_solo = { solo = true, opponent = "Robot" }, pause_pvp = { opponent = "Rival" } }) do
			G.FUNCS["slatro_demo_" .. kind] = function()
				S.MATCH, W.match_over = m, false
				local stage = G.STAGE -- the in-run Options (the one with Main Menu) is what the shot is about
				G.STAGE = G.STAGES.RUN
				pcall(G.FUNCS.options, {})
				G.STAGE, S.MATCH = stage, nil
			end
		end
	end
	BB.options_menu = function(def)
		if not match_live() then return end -- outside a match the menu is vanilla's
		local solo = S.MATCH ~= nil and S.MATCH.solo == true
		local plan = W.esc_plan(solo, W.cancel_menu_offered())
		local ok, err = pcall(slim_options, def, plan)
		if not ok then F.logln("options: in-match menu failed: " .. tostring(err)) end
	end
end

-- 8) go_to_menu (M.install calls this once)
function W.install_go_to_menu()
	-- 8) go_to_menu: leaving to the main menu ends the competitive session (the run is abandoned on the
	-- server after the reconnect grace). Resets ALL competitive state so the next vanilla run is untouched.
	-- A add-on of BB.go_to_menu (menu.go_to_menu, header gate, offline: the old wrap ran whether or not S.ONLINE). nil = answered
	-- (the forfeit confirm replaces the native), BB.PASS = the side effects ran and vanilla's go_to_menu body follows.
	BB.round_add_on("go_to_menu", function(native_run, e)
		-- Main Menu while a match game is live is a forfeit (otherwise only the 5-minute grace): ask first. YES sends the
		-- forfeit and leaves once the server has answered (slatro_forfeit_yes); BACK stays in the run.
		-- Watching a recording: no forfeit question and nothing sent. Main Menu is the watch's own exit, which goes to the menu itself
		-- (this add-on lets that one call through to the native menu).
		if S.WATCH then
			if F.watch_link.closing() then return BB.PASS end
			F.watch_link.close("left the replay")
			return
		end
		if match_live() and S.UI_MOD and S.UI_MOD.show_forfeit_confirm then
			W.forfeit_exit = "menu"
			pcall(function() G.FUNCS.exit_overlay_menu() end)
			S.UI_MOD.show_forfeit_confirm()
			return
		end
		-- Main Menu on the win screen: the run ends on the server (endRun -> RUN_WON) before the session is left, so it is not
		-- abandoned mid-choice. The server's word (actions.canEndRun), written straight to the line: leaving does not wait.
		local a = S.ONLINE and S.RUN_LIVE and messages.actions_of(S.VIEW) or nil
		if a and a.canEndRun == true then pcall(F.send_fire, "endRun", "") end
		if S.COMPETITIVE then pcall(F.leave_competitive) end
		pcall(function() if S.UI_MOD then S.UI_MOD.hide_pvp_hud() end end)
		return BB.PASS
	end)
end

W.resets[#W.resets + 1] = function() -- the end / cancel / forfeit state (cancel_notice and cancel_dismissed are deliberately NOT reset)
	W.last_cancel_reason = nil
	W.reopen_lobby = false
	W.cancel_shown, W.cancel_suppressed, W.cancel_pending, W.cancel_shown_kind = nil, nil, false, nil
	W.match_over, W.forfeit_exit = false, nil
	W.return_pending = false
	W.pending_end = nil
	hide_status_plate()
	pcall(function() if S.UI_MOD and S.UI_MOD.hide_forfeit then S.UI_MOD.hide_forfeit() end end)
	pcall(function() if S.UI_MOD and S.UI_MOD.hide_cancel then S.UI_MOD.hide_cancel() end end)
end

W.match_live = match_live
W.now_s = now_s
W.hide_status_plate = hide_status_plate
W.show_pending_death_screen = show_pending_death_screen
W.rematch_stands = rematch_stands
W.end_tick = end_tick
W.short_name = short_name
W.cancel_alert = cancel_alert
W.survivor_notice = survivor_notice
W.cancel_refusal_text = cancel_refusal_text
-- Whether a refused returnToLobby says the server holds NO lobby for this seat: reason key notInMatch (no match for this seat) or
-- hostLeftNoLobby (the host left). Keys only, never the server's wording. Pure.
function W.no_lobby_refusal(r)
	if type(r) ~= "table" or type(r.reason) ~= "table" then return false end
	return r.reason.key == "notInMatch" or r.reason.key == "hostLeftNoLobby"
end

-- The ONE decision on a returnToLobby reply: accepted -> on_back(); the server says there is no lobby -> on_gone(r); any other
-- answer (a refusal that changes nothing, or no reply at all) -> on_other(r). Every returnToLobby caller goes through here.
function W.return_reply(r, on_back, on_gone, on_other)
	if type(r) == "table" and r.accepted then return on_back() end
	if W.no_lobby_refusal(r) then return on_gone(r) end
	return on_other(r)
end
W.notice_tick = notice_tick
W.cancel_close = cancel_close
W.cancel_tick = cancel_tick
end
