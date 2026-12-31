-- Competitive mode and the PvP match: leaving a match, the per-frame tick, the menu hook, and loading the match_*.lua parts.
-- The parts are lib/hooks/match_actions, match_clock, match_end, match_lobby and match_push.
--
-- Technical notes:
-- One module split into several files by job. Each part is `return function(S, F, ctx, M, W)`, is loaded below in the order shown, and is
-- not a module of its own (bridge_files.parts lists them). This file keeps the shared table W, the one on_leave callback that runs every
-- part's W.resets, and the install entry points:
--   lib/hooks/match_lobby.lua    lobby actions, lobbyState, take_update_match / take_update_solo, deck picker, the menu's async hook points, the picker wraps
--   lib/hooks/match_end.lua      match-end screen queue, pending death, cancel by agreement, forfeit confirm, the Options / go_to_menu gates
--   lib/hooks/match_clock.lua    pushed PvP / ante clocks, server-time estimate, PvP countdown, opponent-away grace, matchResume, per-frame row ticks
--   lib/hooks/match_push.lua     F.route_push (every push that has no sequence number) and the money baseline
--   lib/hooks/match_actions.lua  the G.FUNCS.slatro_* overlay actions
-- A part never loads another part. What crosses between parts is either a W field (shared state) or a function a later part copies once at its top.
-- Also owns leave_competitive (the reset body; a module with its own state registers a reset through ctx.on_leave), the frame tick, and the
-- go_to_menu wrap.

return function(S, F, ctx) --@wrap
local log, messages = ctx.log, ctx.messages --@wrap
local M = {} --@wrap

-- What the parts share: state fields (each part initialises the ones it owns) and the functions a later part reads at its top.
local W = { resets = {} }

ctx.on_leave(function() --@wrap
	for i, fn in ipairs(W.resets) do
		local ok, e = pcall(fn)
		if not ok then log.warn("match reset[" .. i .. "] failed: " .. tostring(e)) end
	end
end) --@wrap

-- lib/ui/match_hud.lua (pure): the solo reads below. A bare spec gets ctx.load_lib from test/support/spec_load.lua.
local match_hud_pure
local function mh_lib()
	if not match_hud_pure then
		match_hud_pure = ctx.load_lib("lib/ui/match_hud.lua")
	end
	return match_hud_pure
end
W.mh_lib = mh_lib

-- The parts, in dependency order.
ctx.load_lib("lib/hooks/match_lobby.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/hooks/match_end.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/hooks/match_clock.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/hooks/match_push.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/hooks/match_actions.lua")(S, F, ctx, M, W)

local end_tick, notice_tick = W.end_tick, W.notice_tick

-- Exit competitive mode entirely: close the connection and reset every piece of run/match state, so the
-- next vanilla run is untouched and the next competitive entry starts clean. Called from the overlay's
-- BACK-to-vanilla path and when the player leaves to the main menu.
function F.leave_competitive()
	-- Watching a recording: this leave IS the end of the watch, and the watch has one exit (F.watch_link.close, which runs this leave itself
	-- with its closing flag up). Every caller that leaves while watching (Back on the title page, a refused start, a stray leave) gets
	-- the same order and the same restore of the player's own state.
	--   CLASS: two exits out of one session with different orders (a leave that never told the watch).
	if S.WATCH and not F.watch_link.closing() then F.watch_link.close("left the replay"); return end
	if S.CONN then pcall(function() S.CONN:close() end) end
	S.CONN, S.AUTHED, S.PLAYER_ID, S.RESUMABLE = nil, false, nil, "none"
	S.LINK_DEAD = false
	S.ONLINE, S.RUN_LIVE = false, false
	F.view_clear()
	S.PENDING_PLAY, S.PENDING_RUN, S.MATCH, S.DRAFT = nil, nil, nil, nil
	S.TAG_PACK_WATCH = false
	S.TAKE_UPDATE_RUN = false -- a native start still queued for the game being left finds its game gone and does nothing (run.lua start_run)
	S.LOBBY, S.OFFERS = nil, {}
	F.end_draft_ui()
	S.COMPETITIVE = false

	-- restore native probability rolls (the zero-odds switch off must never leak into vanilla)
	pcall(function() if G and G.GAME and G.GAME.probabilities then G.GAME.probabilities.normal = 1 end end)
	F.logln("left competitive mode -> vanilla")
	for i, fn in ipairs(S.on_leave) do
		local ok, e = pcall(fn)
		if not ok then log.warn("on_leave[" .. i .. "] failed: " .. tostring(e)) end
	end
end

-- The server ended the blind (END PVP in solo, a match resolution push, an opponent finishing first): the pvp_wait module answers it,
-- SERVER-vs-SERVER (the pre-push view against the pushed view, lib/render/pvp_wait_core.lua decide), and hands a round end / run end to
-- roundend. Native is never forced out of the blind (the old latch, blind.chips = 0 and G.STATE = NEW_ROUND are gone, W3 D-match).
-- `pre_view` (the view before the push / reply) and `entries` (the round-end stream it carried) are the render module's inputs.
-- True = the pvp_wait module answered the transition; false = nothing to do here (a live blind's non-end transition, a play in flight).
function F.end_native_blind(prev_phase, view, pre_view, entries, events)
	return F.render and F.render.pvp_wait and F.render.pvp_wait.on_push(pre_view or prev_phase, view, entries, events) or false
end

-- The deck picker's native state never outlives its screen. Called from the Game.update frame hook (serverlatro.lua), not the
-- connection-gated check_messages, so a picker replaced while disconnected is still released.
-- The deferred marker check reads sticky evidence (a press has run, a boss has acted, the menu is up), so it does not need every frame
-- (perffix): with a marker still undecided (a boss this run never meets) its whole body ran 60 times a second for the whole session.
local RT_EVERY = 15 -- frames between two checks: a report is a quarter of a second later at most
local rt_wait = RT_EVERY -- the first tick checks
function F.picker_tick()
	end_tick() -- M2: the queued match-end screen opens once the deciding play's steps has drained
	W.cancel_tick() -- the cancel prompt on screen follows the view's cancelProposal (render only)
	if S.UI_MOD and S.UI_MOD.picker_tick then S.UI_MOD.picker_tick() end
	notice_tick() -- the check_messages stops once the session is left (a cancel ends it): the held notice still needs a frame-level tick
	rt_wait = rt_wait + 1
	if rt_wait >= RT_EVERY then rt_wait = 0; pcall(F.lovely_runtime_tick) end -- the deferred body-patch marker check (lib/lovely_check.lua RUNTIME_IDS)
end

function M.install() --@wrap
	-- 6b) The post-check_messages hook point: the per-frame ticks run after the check_messages has read the snapshot and let the link cleanup.
	if F.on_check_messages then F.on_check_messages(W.away_tick); F.on_check_messages(W.countdown_tick); F.on_check_messages(W.notice_tick); F.on_check_messages(W.pvp_tick); F.on_check_messages(W.ante_tick) end
	W.install_options_menu() -- 6g
	W.install_picker_wraps() -- 6d, 6c, 6e, 6f
	W.install_go_to_menu() -- 8
end --@wrap

function M.install_funcs() --@wrap
	W.bind_async()
	W.install_actions()
	W.install_overlay_row() -- the stream overlay switch in the mod settings
end --@wrap

M.test_exports = { --@wrap
	leave_competitive = F.leave_competitive,
	route_push = F.route_push,
	result_key = W.result_key,
	reconnect_probe = { -- the reconnect spec's hook point (test/reconnect_away_spec.lua)
		away_active = function() return W.away ~= nil end,
		away_tick = W.away_tick,
		set_wall_ms = function(fn) W.wall_ms = fn end,
		lobby_state = function() return W.lobby_role, S.LOBBY end,
		no_lobby_refusal = W.no_lobby_refusal,
		return_reply = W.return_reply,
		notice_tick = W.notice_tick,
		notice = function() return W.cancel_notice, W.cancel_dismissed end,
		request_waiting = function() return W.cancel_pending end,
	},
} --@wrap

return M --@wrap
end --@wrap
