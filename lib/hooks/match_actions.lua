-- Part of lib/hooks/match.lua: the buttons in the match overlays (End PvP, deck draft clicks, rematch, forfeit, ready, leave).
-- Each press sends one action to the server; what shows next is the server's reply.
--
-- Technical notes:
-- Covers END PVP, the deck draft clicks, rematch, cancel by agreement, the timer button, forfeit, unready and leave. Installed at mod load by
-- install_funcs in lib/hooks/match.lua (W.install_actions). Each press is ONE action; what the screen shows next is the server's push,
-- never the press itself. Loaded through ctx.load_lib; not a module (see bridge_files.parts).
return function(S, F, ctx, M, W)
local log, messages = ctx.log, ctx.messages
local baseline_of = W.baseline_of
local cancel_alert = W.cancel_alert
local cancel_close = W.cancel_close
local cancel_refusal_text = W.cancel_refusal_text
local match_live = W.match_live
local Menus = ctx.load_lib("lib/ui/menus.lua")

-- Back to the lobby from a match screen (the server accepted returnToLobby, or told us the match was cancelled by agreement and
-- took us back): the run and every match screen go, the competitive session STAYS (socket, lobby role, lobbyState) and the title
-- menu comes up with the lobby page reopened (match_end.lua notice_tick reads W.reopen_lobby). A subset of F.leave_competitive:
-- no close, no S.LOBBY / S.AUTHED reset, so the go_to_menu add-on (S.COMPETITIVE false) leaves the session alone.
function F.back_to_lobby_ui()
	S.ONLINE, S.RUN_LIVE, S.COMPETITIVE = false, false, false
	F.view_clear()
	S.PENDING_PLAY, S.PENDING_RUN, S.MATCH, S.DRAFT = nil, nil, nil, nil
	S.TAG_PACK_WATCH = false
	pcall(function() if G and G.GAME and G.GAME.probabilities then G.GAME.probabilities.normal = 1 end end)
	W.match_over, W.forfeit_exit, W.pending_end = false, nil, nil
	W.cancel_shown, W.cancel_suppressed, W.cancel_pending, W.cancel_shown_kind = nil, nil, false, nil
	W.hide_status_plate()
	F.end_draft_ui()
	pcall(function() if S.UI_MOD then S.UI_MOD.hide_pvp_hud() end end)
	pcall(function() if S.UI_MOD and S.UI_MOD.hide_forfeit then S.UI_MOD.hide_forfeit() end end)
	pcall(function() if S.UI_MOD and S.UI_MOD.hide_cancel then S.UI_MOD.hide_cancel() end end)
	pcall(function() G.FUNCS.exit_overlay_menu() end)
	W.reopen_lobby = true
	F.logln("back to the lobby")
	pcall(function() G.FUNCS.go_to_menu() end)
end

function W.install_actions()
	-- END PVP (the HUD button): solo -> win the Nemesis blind now; match -> STAND on the current score
	-- (PVP_PENDING; the match resolves it like exhausting the hands). Server-authoritative either way.
	G.FUNCS.slatro_end_pvp = function(e)
		-- Async (lib/action.lua): sends and returns; the reply is handled from the frame step. Another action in flight
		-- means the runner says "waiting for server" and re-arms the button.
		local prev_phase = S.VIEW and S.VIEW.phase -- the phase before the send: server truth, not native
		local pre_view = S.VIEW
		F.action("endPvp", "", function(r)
			if r and r.accepted then
				F.voice_reply(r, r.view, baseline_of(pre_view, r.view, r.replay))
				pcall(F.end_native_blind, prev_phase, r.view, pre_view, type(r.roundEndReplay) == "table" and r.roundEndReplay or nil)
				if r.view and r.view.phase == "PVP_PENDING" then
					-- BMP discards the held hand when the blind is stood on (game_state.lua:211-214): vanilla's own sweep, now
					local RE = F.render and F.render.roundend
					if RE and RE.stand_sweep then pcall(RE.stand_sweep, r.view) end
					F.popup("STOOD - waiting for the opponent", G.C.ORANGE)
				else
					F.logln("END PVP -> blind won (solo)")
				end
			else
				F.popup("CAN'T END PVP: " .. string.upper(F.fail_text(r)), G.C.RED)
				if e then e.disable_button = nil end
			end
		end, { e = e, label = "endPvp" })
	end

	-- Deck-draft screen (BMP's DECK BAN layout, API api/ban_pick.lua): a tile click only SELECTS (config.id = the pool INDEX), Random
	-- fills the selection, Confirm sends one banDeck per selected tile (or the pickDeck). Only your turn acts; the server's draftUpdate /
	-- matchStart push refreshes or closes the overlay. The selection is a pending UI choice, never server truth.
	local function reshow_draft() if S.DRAFT and S.UI_MOD then pcall(function() S.UI_MOD.show_draft(S.DRAFT) end) end end
	G.FUNCS.slatro_draft_tile = function(e)
		local idx = tonumber(e and e.config and e.config.id)
		if not (idx and S.DRAFT and S.DRAFT.yourTurn) then return end
		S.DRAFT.selected = Menus.draft_toggle(S.DRAFT, idx)
		reshow_draft()
	end
	G.FUNCS.slatro_draft_random = function()
		if not (S.DRAFT and S.DRAFT.yourTurn) then return end
		S.DRAFT.selected = Menus.draft_random(S.DRAFT, function(n) return math.random(n) end) -- only picks which legal intents to send
		reshow_draft()
	end
	G.FUNCS.slatro_draft_confirm = function()
		if not (S.DRAFT and S.DRAFT.yourTurn) then return end
		local chosen = S.DRAFT.selected or {}
		if #chosen ~= Menus.draft_limit(S.DRAFT) then return end
		local pick = S.DRAFT.phase == "PICK"
		S.DRAFT.selected = {}
		for _, idx in ipairs(chosen) do
			F.action_tracked(pick and "pickDeck" or "banDeck", ',"index":' .. idx, { label = pick and "deck pick" or "deck ban" })
		end
	end
	G.FUNCS.slatro_draft_clock = function(e) -- the "Time left" row: counts down to the deadline the server's turnSeconds set
		local d = S.DRAFT
		if not (d and d.clock and d.deadline) then return end
		d.clock.text = Menus.draft_clock_text(Menus.draft_seconds_left(d, W.draft_now()))
	end
	-- The screen's changing nodes follow the draft table the open overlay is bound to (menus.draft_apply fills it in place on every
	-- draftUpdate, ui_comp_end.show_draft); each frame these three only restyle their own node from it. They decide nothing.
	G.FUNCS.slatro_draft_tint = function(e) -- the status pill: green on your turn, blue while the opponent acts
		local live = e.config.ref_table
		local c = live and Menus.status_tint(G.C, live.kind)
		if c and e.config.colour ~= c then e.config.colour = c end
	end
	local function set_visible(e, on)
		e.states.visible = on
		for _, child in pairs(e.children or {}) do
			if type(child) == "table" and child.states then set_visible(child, on) end
		end
	end
	G.FUNCS.slatro_draft_turn = function(e) -- a row that shows on your turn only: hidden, it can neither be seen nor clicked
		local on = e.config.ref_table and e.config.ref_table.turn == true
		if e.config.bbr_shown ~= on then e.config.bbr_shown = on; set_visible(e, on) end
	end
	G.FUNCS.slatro_draft_confirm_state = function(e) -- Confirm: pressable once the selection is full (the can_play pattern)
		local ready = e.config.ref_table and e.config.ref_table.ready == true
		e.config.button = ready and "slatro_draft_confirm" or nil
		local c = ready and G.C.GREEN or G.C.UI.BACKGROUND_INACTIVE
		if e.config.colour ~= c then e.config.colour = c end
	end
	G.FUNCS.slatro_draft_back = function() -- the draft can't be dismissed; re-show it
		if S.DRAFT and S.UI_MOD then pcall(function() S.UI_MOD.show_draft(S.DRAFT) end)
		else pcall(function() G.FUNCS.exit_overlay_menu() end) end -- no draft left (match cancelled): nothing to re-show
	end
	-- Next-game first-banner choice (the previous loser's call).
	-- The overlay closes only on the server's ack: a refusal, a lost line or no line leaves it open (with the failure toast) so the
	-- player can click again and the draft cannot stall behind a closed choice.
	local function choose_first(me_first)
		F.action_tracked("chooseFirstBanner", ',"meFirst":' .. tostring(me_first), { label = "first banner",
			on_ok = function() pcall(function() G.FUNCS.exit_overlay_menu() end) end })
	end
	G.FUNCS.slatro_first_me = function() choose_first(true) end
	G.FUNCS.slatro_first_opp = function() choose_first(false) end

	-- Match-end screen actions.
	-- The press is one action and nothing else. The end screen STAYS: what it shows next is the server's answer (rematchPending ->
	-- waiting, rematchDeclined -> the opponent left), and it closes when the new game's matchStart is taken in, for both seats.
	--   CLASS: the client moved on without the reply. The press closed the end screen at once, which dropped the player onto the
	--   finished run's table with nothing saying a rematch was asked for, and the one-sided state had no place on screen at all.
	G.FUNCS.slatro_rematch = function()
		if not F.send_fire("requestRematch") then F.popup("REMATCH FAILED: NOT CONNECTED", G.C.RED) end
	end
	-- RETURN TO LOBBY (solo pause menu, the end screens): ONE returnToLobby. The screen leaves on the server's accept (the lobbyState
	-- it pushed first already holds the lobby); a refusal says why and changes nothing.
	G.FUNCS.slatro_return_lobby = function()
		pcall(function() G.FUNCS.exit_overlay_menu() end)
		if not (S.CONN and S.AUTHED) then F.popup("NOT CONNECTED TO THE SERVER", G.C.RED) return end
		F.action("returnToLobby", "", function(r)
			W.return_reply(r, F.back_to_lobby_ui, function(refusal)
				-- The end screen kept offering a lobby the server says does not exist (no match for this seat, or the host left):
				-- the server's word ends it, with its reason, and no local copy of "I am in a lobby" survives.
				F.ui_lobby_status(cancel_refusal_text(refusal, "there is no lobby to return to"))
				W.lobby_role, S.LOBBY = nil, nil
				F.ui_lobby_view(nil)
				W.leave_to_menu()
			end, function(refusal)
				cancel_alert("CAN'T RETURN - " .. cancel_refusal_text(refusal, "not allowed now"), G.C.RED, 3)
			end)
		end, { notify = true, label = "returnToLobby" })
	end
	-- NEW SEED (solo pause menu): ONE newSeed. The server ends this game and starts a fresh one on a new secret seed; its matchStart
	-- push replaces the run (the same adoption as a rematch). The client never picks or sees the seed.
	G.FUNCS.slatro_new_seed = function()
		pcall(function() G.FUNCS.exit_overlay_menu() end)
		if not (S.CONN and S.AUTHED) then F.popup("NOT CONNECTED TO THE SERVER", G.C.RED) return end
		-- two-player: the server turns it into a request to the opponent (the cancel prompt, other words) and answers accepted = the request
		-- is open; the restart itself arrives as the matchStart push if they accept. cancel_pending hides the entries until the view shows it.
		local two_player = S.MATCH ~= nil and S.MATCH.solo ~= true
		if two_player then W.cancel_pending = true end
		F.action("newSeed", "", function(r)
			if not (r and r.accepted) then
				if two_player then W.cancel_pending = false end
				cancel_alert("CAN'T ROLL A NEW SEED - " .. cancel_refusal_text(r, "not allowed now"), G.C.RED, 3)
			end -- accepted: cancel_tick clears the flag once the view shows the request (as for a cancel)
		end, { notify = true, label = "newSeed" })
	end
	-- Cancel-by-agreement (the in-run Options menu's CANCEL MATCH and the two prompts). Each press is one action; what the screen
	-- shows next comes from the server's push (cancelProposed / Declined / Withdrawn / Expired, matchCancelled), never from the press.
	G.FUNCS.slatro_cancel_match = function()
		pcall(function() G.FUNCS.exit_overlay_menu() end)
		local sent
		sent = F.send_fire("proposeCancel", nil, function(r)
			-- the server refuses a cancel action ONLY as the seq'd reply to it (never a push): clear the flag, show the reason
			if W.cancel_pending and W.cancel_state() == nil then
				W.cancel_pending = false
				cancel_alert(cancel_refusal_text(r, "The cancel request was refused."), G.C.RED, 3)
			end
		end)
		if sent then W.cancel_pending = true else F.popup("NOT CONNECTED TO THE SERVER", G.C.RED) end
	end
	-- One answer action: the overlay closes whatever the local state, a refusal (the proposal is gone) says so, offline says so.
	-- The answer names the request the prompt showed (W.cancel_shown_kind, read before the close clears it): the server refuses it when
	-- another request has taken that one's place, so a stale press can never answer a request the player was not asked.
	local function cancel_answer(typ, extra)
		local kind = W.cancel_shown_kind == "newSeed" and "newSeed" or "cancel"
		pcall(function() if S.UI_MOD and S.UI_MOD.hide_cancel then S.UI_MOD.hide_cancel() end end)
		cancel_close()
		if typ == "answerCancel" then extra = (extra or "") .. ',"kind":"' .. kind .. '"' end
		local gone = kind == "newSeed" and "The new seed request is no longer open." or "The cancel request is no longer open."
		local sent = F.send_fire(typ, extra, function(r)
			cancel_alert(kind == "newSeed" and gone or cancel_refusal_text(r, gone), G.C.RED, 3)
		end)
		if not sent then F.popup("NOT CONNECTED TO THE SERVER", G.C.RED) end
	end
	G.FUNCS.slatro_cancel_withdraw = function() cancel_answer("withdrawCancel") end
	G.FUNCS.slatro_cancel_accept = function()
		cancel_answer("answerCancel", ',"accept":true') -- the matchCancelled push takes both players to the end of the match
	end
	G.FUNCS.slatro_cancel_decline = function() cancel_answer("answerCancel", ',"accept":false') end
	-- OK on the cancel notice: remember the text so a resend on a later auth stays closed.
	G.FUNCS.slatro_notice_ok = function()
		W.cancel_dismissed, W.cancel_notice = W.cancel_notice or W.cancel_dismissed, nil
		pcall(function() G.FUNCS.exit_overlay_menu() end)
	end
	-- TIMER (BMP's timer box, mp_timer_button ui/game/timer.lua:18-31): one press = one action. Which one is the server's word in the
	-- view at the press (actions.canPauseOpponentTimer: pause, else start); nothing here remembers what the last press did. The server
	-- accepts or refuses; the new button state arrives in the next view. A refusal is the seq'd error reply and is shown as given.
	G.FUNCS.slatro_pvp_timer = function()
		local typ = messages.timer_action(S.VIEW)
		local sent = F.send_fire(typ, nil, function(r)
			cancel_alert("TIMER REFUSED - " .. cancel_refusal_text(r, "not allowed now"), G.C.RED, 3)
		end)
		if not sent then F.popup("NOT CONNECTED TO THE SERVER", G.C.RED) end
	end
	-- CLAIM WIN (the opponentWaitOver modal): claimWin, and the server decides. The accept is the matchResult push (the result screen);
	-- a refusal (the opponent came back first, the claim was already made) is the seq'd error reply, shown as given. KEEP WAITING is that
	-- modal's BACK (slatro_away_wait): no message, the server never forfeits a pair in play until it is claimed.
	G.FUNCS.slatro_claim_win = function()
		pcall(function() if S.UI_MOD and S.UI_MOD.hide_away then S.UI_MOD.hide_away() end end)
		local sent = F.send_fire("claimWin", nil, function(r)
			cancel_alert("CAN'T CLAIM THE WIN - " .. cancel_refusal_text(r, "not allowed now"), G.C.RED, 3)
		end)
		if not sent then F.popup("NOT CONNECTED TO THE SERVER", G.C.RED) end
	end
	-- FORFEIT (Options menu): the confirm dialog; the matchResult push puts the lost screen up.
	G.FUNCS.slatro_forfeit = function()
		if S.WATCH then F.watch_link.close("left the replay"); return end -- a recording has nothing to forfeit: Main Menu is the watch's own exit
		pcall(function() G.FUNCS.exit_overlay_menu() end)
		if match_live() and S.UI_MOD and S.UI_MOD.show_forfeit_confirm then
			W.forfeit_exit = nil
			S.UI_MOD.show_forfeit_confirm()
		end
	end
	-- the one way out of a match screen to the main menu (forfeit YES and LEAVE both end here)
	local function leave_to_menu()
		if S.WATCH then F.watch_link.close("left the replay"); return end -- watching: the one exit (lib/watch_link.lua), never the player's own leave
		F.leave_competitive()
		pcall(function() if S.UI_MOD then S.UI_MOD.hide_pvp_hud() end end)
		pcall(function() G.FUNCS.exit_overlay_menu() end)
		pcall(function() G.FUNCS.go_to_menu() end)
	end
	W.leave_to_menu = leave_to_menu
	G.FUNCS.slatro_forfeit_no = function()
		W.forfeit_exit = nil
		pcall(function() G.FUNCS.exit_overlay_menu() end)
	end
	-- YES: the existing `forfeit` action (Match.concede). From Main Menu the server's reply decides the leave (a refusal means the game
	-- is not in play, so leaving is harmless); from FORFEIT the matchResult push shows the result and a refusal is toasted.
	G.FUNCS.slatro_forfeit_yes = function()
		if S.WATCH then F.watch_link.close("left the replay"); return end
		local leaving_menu = W.forfeit_exit == "menu"
		W.forfeit_exit = nil
		pcall(function() G.FUNCS.exit_overlay_menu() end)
		local leave = leave_to_menu
		-- C2: leaveMatch (the reply is always accepted: a PLAYING match is conceded, any other started one is cancelled). Leaving the
		-- screen follows the ACCEPT, never the press; with no line at all (nothing can ever answer) the player may still go.
		-- a notify action (no lock): its k(r, why) runs from the frame step with the reply, or with r = nil when none can come
		F.action("leaveMatch", "", function(r)
			if r and r.accepted then
				if leaving_menu then leave() end -- FORFEIT: the matchResult push puts the result screen up
			elseif leaving_menu and r == nil then
				leave() -- no answer can ever come (no line): the connection is gone anyway, the player may go
			elseif leaving_menu then
				cancel_alert("CAN'T LEAVE - " .. cancel_refusal_text(r, "not allowed now"), G.C.RED, 3)
			else
				cancel_alert("CAN'T FORFEIT - " .. cancel_refusal_text(r, "not allowed now"), G.C.RED, 3)
			end
		end, { notify = true, label = "leaveMatch" })
	end
	-- C8: UNREADY on the WAITING FOR OPPONENT plate. The accept fills from server the HUD like a pvpReady{false,false} push; entry is decided from the server views (blind.lua).
	G.FUNCS.slatro_unready_blind = function()
		F.action("unreadyBlind", "", function(r)
			if r and r.accepted then
				F.pvp_ready_push({ you = false, opponent = false })
			else
				F.popup("CAN'T UNREADY: " .. string.upper(F.fail_text(r)), G.C.RED)
			end
		end, { notify = true, label = "unreadyBlind" })
	end
	-- LEAVE (the out-of-lives screen, the decided screen, the link banner): leaving a match IS conceding it. With a match on the server and
	-- a line, one leaveMatch goes first (Match.concede: the opponent wins at once and both see the result; a finished or earlier-phase match
	-- is just cancelled) and the screen is left on its reply, whatever it says; with no match or no line there is nothing to tell the
	-- server and the leave is immediate.
	G.FUNCS.slatro_reconnect_close = function() F.reconnect_close() end -- CANCEL / OK on the reconnect screen (lib/resume.lua)
	G.FUNCS.slatro_out_watch = function() F.hide_out_screen() end -- KEEP WATCHING on the out-of-the-game screen
	G.FUNCS.slatro_leave_match = function()
		if S.WATCH then F.watch_link.close("left the replay"); return end
		if S.MATCH ~= nil and S.CONN and S.AUTHED then
			F.action("leaveMatch", "", function() leave_to_menu() end, { notify = true, label = "leaveMatch" })
		else
			leave_to_menu()
		end
	end
end
end
