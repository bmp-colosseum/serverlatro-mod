-- The connection to the server: socket, login, reading lines, sending, heartbeat and reconnect.
-- The decisions about the connection are in lib/link.lua. Runs every frame.
--
-- Technical notes:
-- The mod's connection to the server. Owns the socket, the HTTP login (menu path only), the line reader and its buffers,
-- check_messages, and the async request API. M.tick runs from the Game.update frame hook.
--
-- THE SHAPE: every DECISION about the connection lives in the pure Link.step (lib/link.lua). This file is the shell: socket activity
-- becomes EVENTS (drive), the machine's COMMANDS are executed (exec) -- send, deliver, fail, ping, connect, auth, close, run_lost -- and
-- nothing else decides.
--   * F.request(typ, extra, on_reply): async. The reply (or the retried reply after a reconnect) is correlated by seq and handed to
--     on_reply(line) exactly once; on_reply(nil, reason) when it cannot come (RUN_LOST, reset, cancel, offline). Stale and duplicate
--     replies are dropped once. Pushes (no seq) queue in the INBOX and are rendered only from a quiet line (Link.pushes_ready).
--   * A dropped line reconnects by itself with the cached JWT over a non-blocking connect; the request that was in flight is re-sent with
--     the SAME seq and "retry":true (the server answers from its per-player reply cache and applies nothing twice). The server refusing
--     the token (it restarted) or "no active run" after a reconnect is the terminal RUN_LOST: nothing is ever re-opened with a newRun here.
--   * ASYNC ACTIONS (async-actions): lib/action.lua F.action sends through F.request and returns at once; F.connect and
--     F.start_server_run(opts, k) are the non-blocking login / run entry points. The reply callback only stores the line; the
--     continuation runs from the frame hook's action step, never inside drive. There is no synchronous request path: nothing in the
--     mod waits on the socket. (S.NET_STATS keeps its blocking_reads / stall_frames counters at 0 and nothing in the mod writes
--     them; the headless harness measures a blocking wait itself, at its socket layer.)
-- Shape: `return function(S, F, ctx) ... return M end`, loaded by serverlatro.lua (SMODS.load_file). S is the shared state table, F the
-- function table, ctx the bootstrap's libs; nothing here loads lib/state.lua itself.
--

return function(S, F, ctx) --@wrap
local log, json, messages, Link, DEV = ctx.log, ctx.json, ctx.messages, ctx.Link, ctx.DEV --@wrap
local M = {} --@wrap

-- Load luasocket DEFENSIVELY: this is the only thing that runs unguarded at mod-load time, so if it ever
-- fails (load order / first cold boot) a raw `require` would crash Balatro on launch. On failure we just
-- run with socket=nil -> the mod degrades to vanilla (every networking call guards on socket below).
-- TRANSPORT HOOK POINT: the headless conformance harness (tools/headless/) has no luasocket on plain
-- LuaJIT and injects its own socket-shaped client (tools/headless/win_socket.lua, an FFI ws2_32 TCP
-- client) via this global, set BEFORE this file loads. In real Balatro, _G.SLATRO_SOCKET_OVERRIDE is
-- never set, so this is a no-op and the require("socket") path below is exactly what shipped before.
local socket = rawget(_G, "SLATRO_SOCKET_OVERRIDE")
if not socket then
	local ok_socket
	ok_socket, socket = pcall(require, "socket")
	if not ok_socket then socket = nil end
end

-- ---- tuning (seconds) ------------------------------------------------------------------------------------
local POLL_LINES = 64    -- most lines read per poll
local LOGIN_TIMEOUT = 15.0 -- F.connect: how long the async HTTP login may stay silent before the connect fails
local DELAY_MAX_MS = 4000  -- dev_reply_delay_ms is clamped to this: below Link.REPLY_TIMEOUT (7 s = the server's 5 s retry wait + margin), or every request looks hung

-- ---- module-private state (resets through ctx.on_leave at the bottom) ------------------------------------
local PLAY_HOLD_MAX = 5 -- s a view push may wait behind an accepted play whose native evaluate_play has not consumed it yet
-- The dropped-line indicator (lib/ui/link_banner.lua): a plain UI file, absent in a spec that does not hand ctx.load_lib in.
local BANNER = nil
if ctx.load_lib then
	local loaded, banner = pcall(function() return ctx.load_lib("lib/ui/link_banner.lua").new() end)
	if loaded and type(banner) == "table" then BANNER = banner
	else log.warn("[LINK] the RECONNECTING banner failed to load (no indicator will show): " .. tostring(banner)) end
end
-- The connection's state, shared with the parts in lib/transport/ (W.<NAME>); leaving drops all of it (ctx.on_leave below).
local W = { INBOX = {}, PLAY_HOLD_SINCE = nil, PLAY_HOLD_FOR = nil, RXBUF = "", TXBUF = "", PENDING = {}, FIRE_ERR = {}, TLS_PENDING = false,
	CONNECTING = nil, EVQ = {}, DRIVING = false, SNAP_SEEN = false, CONNECT_JOB = nil, DELAYQ = {}, DELAY_LOGGED = 0, LOGIN_NAME = nil,
	RELOGIN_GEN = 0, MESSAGES_MISMATCH = nil, BANNER_UP = false, BANNER = BANNER }

-- The machine's state lives in S.LINK (the headless driver and the specs read its phase).
local function link()
	if not S.LINK then S.LINK = Link.new() end
	return S.LINK
end

-- The scalar mirrors other modules still read (fail_text, the leave reset).
local function sync_mirrors()
	local L = link()
	S.LINK_DEAD = Link.is_down(L)
end

W.log, W.json, W.messages, W.Link, W.DEV, W.socket = log, json, messages, Link, DEV, socket
W.POLL_LINES, W.LOGIN_TIMEOUT, W.DELAY_MAX_MS, W.PLAY_HOLD_MAX = POLL_LINES, LOGIN_TIMEOUT, DELAY_MAX_MS, PLAY_HOLD_MAX
W.link, W.sync_mirrors = link, sync_mirrors
ctx.load_lib("lib/transport/login.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/transport/wire.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/transport/api.lua")(S, F, ctx, M, W)
local close_quietly, connect_tick, drive, exec, mask_token = W.close_quietly, W.connect_tick, W.drive, W.exec, W.mask_token
local poll, release_pending, take_update_snapshot, wire_log = W.poll, W.release_pending, W.take_update_snapshot, W.wire_log

function M.tick(frames, done) --@wrap
	-- PUSH CHECK_MESSAGES: whenever the competitive connection is live (or being made), read pending server pushes
	-- (matchStart, opponentUpdate, pvpResult, the un-seq'd view update...) without blocking, and drain the inbox.
	-- Runs every frame while the connection is live or being made (no every-15th throttle; an idle frame costs a non-blocking poll).
	-- Gated on the CONNECTION (not the COMPETITIVE flag): while sitting in a lobby the flag is
	-- still false, but matchStart must arrive. Vanilla never opens a connection, so vanilla never message checks.
	if not done then return end
	if (S.CONN and S.AUTHED) or W.CONNECTING then
		pcall(F.check_messages_pushes)
	end
	if W.CONNECT_JOB then pcall(connect_tick) end -- the async connect: watch the line (and the login's own timeout)
end --@wrap

-- Leaving competitive mode drops everything this module holds: pending callers fail ("reset"), the buffers empty,
-- the machine starts over and the cached JWT goes.
ctx.on_leave(function() --@wrap
	W.RELOGIN_GEN, W.LOGIN_NAME = W.RELOGIN_GEN + 1, nil
	release_pending()
	drive({ type = "reset" })
	if BANNER then BANNER.hide() end
	W.BANNER_UP = false
	close_quietly(W.CONNECTING and W.CONNECTING.sock)
	W.CONNECTING, W.TLS_PENDING, W.MESSAGES_MISMATCH, W.CONNECT_JOB = nil, false, nil, nil
	W.PENDING, W.INBOX, W.EVQ, W.RXBUF, W.TXBUF, W.SNAP_SEEN, W.DELAYQ = {}, {}, {}, "", "", false, {}
	W.FIRE_ERR = {}
	W.PLAY_HOLD_SINCE, W.PLAY_HOLD_FOR = nil, nil
	S.LINK, S.TOKEN, S.RUN_LOST = Link.new(), false, false
	sync_mirrors()
end) --@wrap

M.test_exports = { --@wrap
	recv_line_test = function(s) return F.recv_line(s) end,
	mask_token = mask_token, -- token_resume_spec: the received-line log masking
	wire_log = wire_log, -- quiet_heartbeat_spec: ping and pong never reach the log
	exec = function(c) return exec(c) end, -- login_spec: the re-login command
	take_update_snapshot = function(line) return take_update_snapshot(line) end, -- the reconnect resume
	get_play_hold = function() return W.PLAY_HOLD_SINCE end,
	set_pending_play = function(v) S.PENDING_PLAY = v end, -- the play-reply hold on pushes (stale_push_spec g)
	-- drive the quick-win fixes end to end against a fake socket / fake G.
	parse_reply = F.parse_reply,
	-- the async API and the machine's shell, driven tick by tick against a fake socket.
	request = F.request,
	poll = function() poll(); drive({ type = "tick" }) end, -- (an unconditional tick: the specs step the machine by hand)
	link_state = function() return link() end,
	net_stats = function() if F.reply_p99_ms then S.NET_STATS.reply_p99_ms = F.reply_p99_ms() end; return S.NET_STATS end,
	inbox_size = function() return #W.INBOX end,
	-- async actions (lib/action.lua): the connect, the continuation-context probe and the harness' pacing gate.
	connect = F.connect, start_server_run = F.start_server_run,
	connect_tick = function() connect_tick() end, -- the frame hook's watch on an async connect, for the specs' check_messages
	driving = function() return W.DRIVING end, -- true only inside Link drive/exec: a continuation must never see it
	-- a reply (or a connect) is still on its way: the headless harness paces virtual time to wall time while this holds
	net_busy = function() return Link.is_busy(link()) or W.CONNECTING ~= nil or W.CONNECT_JOB ~= nil or #W.DELAYQ > 0 end,
} --@wrap

return M --@wrap
end --@wrap
