-- Decides the health of the server connection: when to ping, when the line is dead, when to reconnect.
-- Pure (no socket, no clock; the caller passes the time). The server drops a silent connection after 45 seconds, so this keeps it alive.
--
-- Technical notes:
-- Pure decisions about the health of the server connection (when to ping, when the line is dead, when to reconnect). No G, no socket, no
-- clock reads (the caller injects `now`); plain Lua so the headless spec loads it directly.
--
-- Why it exists: the server closes a TCP connection that sends it nothing for 45 s (GameServer.serveTcp: socket.setSoTimeout(45_000),
-- "~3 missed 15s heartbeats"). A player reading the shop for a minute is enough. The mod never sent the heartbeat the server asks for
-- and never noticed the hung-up socket, so every later request vanished (`buy REJECTED slot 1: nil`, `proceed` unanswered) while the
-- game carried on playing alone. Three small decisions fix that:
--   * ping_due       -- send a `ping` when the line has been quiet long enough (well inside 45 s);
--   * reconnect_due  -- after the line is found dead, retry with a backoff instead of every frame;
--   * describe       -- say WHAT went wrong in words (the server's own reason, or "no reply"), never nil.
--

local Link = {}

Link.PING_INTERVAL = 15    -- seconds of silence before a heartbeat (the server's limit is 45)
Link.RECONNECT_BACKOFF = 3 -- seconds before the first retry while the line is dead
Link.RECONNECT_BACKOFF_MAX = 30 -- ... doubling per failed attempt up to this (an outage must not freeze every frame)

-- ---- the timing, derived from what the server advertises on `authed` (replyWaitMs / heartbeatSeconds / graceSeconds) ----
-- One source: the server's own numbers. The mod's reply timeout must sit STRICTLY ABOVE the server's retry wait (a retried request is
-- answered "pending" only after that wait, so a shorter mod timeout declares the line hung while the server is still answering: the
-- reconnect churn), the heartbeat is a fraction of the server's dead-line window, and the Leave button appears when the server's own
-- reconnect grace has run out. The literals below are only the fallback for a server that advertises nothing (an old build).
Link.SERVER_REPLY_WAIT = 5  -- s: GameServer's ReplyCache wait (a retry:true resend is answered or "pending" after this); the fallback for a server that does not advertise replyWaitMs
Link.REPLY_MARGIN = 2.0     -- s added above the server's retry wait: the round trip + the server's own scheduling
Link.REPLY_TIMEOUT = Link.SERVER_REPLY_WAIT + Link.REPLY_MARGIN -- s: the fallback reply timeout, derived the same way Link.timing derives it from the advertised wait
Link.MISSED_HEARTBEATS_DEAD = 3 -- GameServer.MISSED_HEARTBEATS_DEAD: the server drops a line silent for this many heartbeats
Link.PING_DIVISOR = 3       -- probes per server heartbeat window: a dead line is noticed in about a third of it
Link.SUSPECT_AFTER = 2.0    -- s an unanswered heartbeat may be outstanding before the RECONNECTING indicator shows
Link.GRACE_DEFAULT = 240    -- s: GameServer.DEFAULT_GRACE_SECONDS, the fallback when graceSeconds is not advertised

Link.LEAVE_AFTER = 15        -- s the line may be down before the freeze screen offers Leave: it takes every click, so it may never be the only thing on screen for the whole grace

local function positive(v) return type(v) == "number" and v > 0 and v == v and v < math.huge end

-- timing(adv) -> { reply_timeout, ping_interval, grace } (seconds). `adv` is plain numbers or nil: { replyWaitMs, heartbeatSeconds, graceSeconds }.
function Link.timing(adv)
	adv = type(adv) == "table" and adv or {}
	local wait = positive(adv.replyWaitMs) and adv.replyWaitMs / 1000 or Link.SERVER_REPLY_WAIT
	local grace = positive(adv.graceSeconds) and adv.graceSeconds or Link.GRACE_DEFAULT
	return {
		reply_timeout = wait + Link.REPLY_MARGIN,
		ping_interval = positive(adv.heartbeatSeconds) and (adv.heartbeatSeconds / Link.PING_DIVISOR) or Link.PING_INTERVAL,
		grace = grace,
	}
end

-- A heartbeat is due once `interval` seconds have passed since we last sent anything. An unknown
-- last-send time (nothing sent yet on this connection) is never "due".
function Link.ping_due(now, last_tx, interval)
	if type(now) ~= "number" or type(last_tx) ~= "number" then return false end
	return now - last_tx >= (interval or Link.PING_INTERVAL)
end

-- A reconnect attempt is due on the first try, then once per `backoff` seconds.
function Link.reconnect_due(now, last_try, backoff)
	if type(last_try) ~= "number" then return true end
	if type(now) ~= "number" then return false end
	return now - last_try >= (backoff or Link.RECONNECT_BACKOFF)
end

-- The wait before reconnect attempt number `fails + 1`: 3 s, 6 s, 12 s, 24 s, then 30 s.
function Link.backoff(fails)
	local b = Link.RECONNECT_BACKOFF * 2 ^ math.max(0, tonumber(fails) or 0)
	return math.min(b, Link.RECONNECT_BACKOFF_MAX)
end

-- Did a socket error mean the peer is gone? LuaSocket's "timeout" is a quiet line, and a non-blocking LuaSec (TLS)
-- socket says "wantread" / "wantwrite" for the same thing; "closed", a reset ("connection reset by peer"), a
-- broken pipe... are a dead one. nil is no error at all.
function Link.read_error_is_fatal(err)
	return err ~= nil and err ~= "timeout" and err ~= "wantread" and err ~= "wantwrite"
end

-- The server's answer to the "no active run" question: the ONLY rejection after which a stale local
-- run flag may be dropped and a fresh run opened (anything else must never restart the player's run).
-- `reply` is F.parse_reply's table ({rejection, reason}); refused_with (defined with the retry markers below) decides.
local refused_with -- defined below, with the retry-marker keys it shares
function Link.run_is_gone(reply)
	return refused_with(reply, Link.NO_RUN_KEY, Link.NO_RUN_REJECTION)
end

-- The reason key of a reply, or nil: for the log lines next to the English text.
function Link.reason_key(reply)
	return type(reply) == "table" and type(reply.reason) == "table" and reply.reason.key or nil
end

-- classify(reply) -> "accepted" | "rejected" | "no_reply". `reply` is F.parse_reply's table (or nil).
function Link.classify(reply)
	if type(reply) ~= "table" then return "no_reply" end
	if reply.accepted == true then return "accepted" end
	return "rejected"
end

-- describe(reply, link_dead) -> one line for the log and the on-screen message. Never "nil".
function Link.describe(reply, link_dead)
	local c = Link.classify(reply)
	if c == "no_reply" then
		if link_dead then return "NO CONNECTION to the server" end
		return "NO REPLY from the server"
	end
	if c == "rejected" then
		if type(reply.rejection) == "string" and reply.rejection ~= "" then return reply.rejection end
		if type(reply.message) == "string" and reply.message ~= "" then return reply.message end -- an error reply's own text
		return "the server refused it (no reason given)"
	end
	return "accepted"
end

-- ====================================================================================================
-- THE LINK MACHINE. A pure state machine over the server connection: Link.step(state, event, now)
-- -> new_state, commands. No socket, no clock read, no G: plain tables in, plain tables out. The shell
-- (lib/transport.lua) turns socket activity into EVENTS, calls step, and executes the COMMANDS it gets back.
--
-- phases:  IDLE         connected, nothing in flight (also the state of a never-opened link: online=false)
--          IN_FLIGHT    one request is on the messages, its reply not seen yet
--          RECONNECTING the line is gone: back-off, TCP connect, auth (cached JWT). The request in flight
--                       (if any) is HELD for a same-seq retry; queued ones wait
--          FULL SCREEN FIX       re-authed: the server's resume snapshot (or a short silence) is awaited before resending
--          RUN_LOST     terminal: the server cannot give the run back (auth refused = it restarted; or
--                       "no active run" after a reconnect = the grace window ran out). Every pending request
--                       fails with reason "run_lost"; nothing is sent again until reset/open.
--
-- Rules the specs pin (test/link_spec.lua: table cases + >= 2000 seeded random event sequences):
--   1. at most ONE request is on the messages at a time (a retry is the same seq again, never a second request);
--   2. every submitted request ends in exactly one terminal command: deliver or fail (RUN_LOST, reset,
--      cancel, offline) -- never both, never twice;
--   3. the machine never invents a request: every `send` names a seq the caller submitted, with the caller's
--      type, and a re-send is that same seq with retry=true. In particular it never emits a newRun of its own.
-- An action's outcome is decided ONLY by its reply (or the retried reply). Timers here only decide that the
-- LINK is hung (REPLY_TIMEOUT) and trigger the reconnect + same-seq retry; they never fail a request.
--
-- events (tables; `type` selects):
--   open                          start a fresh connection (the shell has the JWT)
--   request {seq,typ,txn?}        submit an action
--   reply {seq,reply?,rejection?} a seq'd line from the server
--   snapshot                      the resume snapshot line arrived (the shell taken in it)
--   lost {why}                    socket error / closed / write failed
--   connected | connect_failed {why}      TCP connect completed / failed
--   authed | auth_invalid                 the server accepted / refused our token (a refusal triggers ONE re-login first)
--   messages_mismatch {why}                   the server speaks another messages major: terminal RUN_LOST, no re-login
--   relogin_done {ok,why?}                the shell's re-login finished (ok: a fresh token is in place)
--   ping_sent {seq}               the shell wrote the heartbeat       tx   any other write (fire-and-forget)
--   cancel {seq,why}              the caller gives up on one request
--   nudge                         a caller needs the line now: retry at once, skipping the remaining back-off
--   tick                          time passed (decisions use `now`)
--   reset                         leave competitive: drop everything
-- commands:
--   {cmd="send",seq,typ,retry}  {cmd="deliver",seq,reply,retried}  {cmd="fail",seq,reason}  {cmd="drop",seq,why}
--   {cmd="ping",rtt}  {cmd="connect"}  {cmd="auth"}  {cmd="close"}  {cmd="run_lost",why}  {cmd="relogin"}

-- Link.REPLY_TIMEOUT (defined with the timing block above, SERVER_REPLY_WAIT + REPLY_MARGIN = 7 s): a request in flight this long with no
-- reply = the line is hung (NAT/Wi-Fi drops send no FIN); the game stays locked that long before the reconnect starts. The window is
-- PER SEND: each retry (after a reconnect, or after a "pending" answer) gets its own, as the server starts a fresh wait per retry.
Link.CONNECT_TIMEOUT = 10 -- s: one connect+auth attempt
Link.RELOGIN_TIMEOUT = 15 -- s: the one automatic re-login after a refused token may stay silent this long
Link.FIX_SCREEN_ALL_WAIT = 0.3   -- s: how long to wait for the resume snapshot before assuming there is none
Link.RETRY_AGAIN = 0.5    -- s: the server said a retried request's reply is still pending; ask again after this
-- The reason KEYS (Reason.ReasonKey messages names) the machine branches on; the English strings below are the FALLBACK
-- compared only when a reply carries no `reason` (an old server).
Link.PENDING_KEY, Link.UNAVAILABLE_KEY, Link.NO_RUN_KEY = "replyPending", "replyUnavailable", "noActiveRun"
Link.PENDING_REJECTION = "reply pending, retry again" -- GameServer.sendRetry PENDING (fallback compare)
Link.UNAVAILABLE_REJECTION = "reply unavailable"      -- GameServer.sendRetry UNAVAILABLE (fallback compare)
Link.NO_RUN_REJECTION = "no active run"               -- GameServer no-run refusal (fallback compare)
Link.MATCH_OVER_KEY = "matchOver" -- a finished match answering a connection whose run is not proven back: the server holds no run for it (key only: no old-server English)

-- Is this reply (or machine event) the refusal `key`? The key decides whenever the reply carries a reason; the English
-- `rejection` is compared ONLY when no reason is present (an old server).
function refused_with(ev, key, english)
	if type(ev) ~= "table" then return false end
	if type(ev.reason) == "table" and type(ev.reason.key) == "string" then return ev.reason.key == key end
	return ev.rejection == english
end

function Link.new()
	return {
		phase = "IDLE", online = false, sub = nil, resume = false,
		resumed = false,     -- the first reply after a resume: "no active run" there is final
		reconnected = false, -- the run is NOT proven back since the last reconnect: "no active run" is final until an accepted reply or a snapshot clears it
		queue = {}, inflight = nil, txn = nil, last_done = 0,
		ping_seq = nil, ping_at = nil, last_tx = nil, rtt = nil, -- rtt: seconds, last request/pong round trip (nil until measured)
		fails = 0, last_try = nil, attempt_at = nil, fix_screen_all_at = nil, why = nil,
		up_at = nil, flaps = 0, -- up_at: when the line last authed; flaps: consecutive losses of a line that never stayed up
		down_at = nil,          -- when the line was lost (kept through every failed reconnect attempt, cleared on authed): the grace clock
		timing = Link.timing(nil), -- the server's advertised timing (authed event), else the fallback literals
	}
end

local function clone(s)
	local c = {}
	for k, v in pairs(s) do c[k] = v end
	c.queue = {}
	for i, r in ipairs(s.queue) do c.queue[i] = r end
	return c -- inflight is replaced, never mutated, so sharing it is safe
end

local function emit(cmds, c) cmds[#cmds + 1] = c end

local function fail_all(s, cmds, reason)
	if s.inflight then emit(cmds, { cmd = "fail", seq = s.inflight.seq, reason = reason }); s.inflight = nil end
	for _, r in ipairs(s.queue) do emit(cmds, { cmd = "fail", seq = r.seq, reason = reason }) end
	s.queue = {}
end

-- the next eligible queued request goes on the messages (only from a quiet, connected line)
local function check_messages(s, cmds, now)
	if s.phase ~= "IDLE" or not s.online or s.inflight then return end
	for i, r in ipairs(s.queue) do
		if s.txn == nil or r.txn == s.txn then
			table.remove(s.queue, i)
			s.inflight = { seq = r.seq, typ = r.typ, txn = r.txn, sent_at = now }
			s.phase, s.last_tx = "IN_FLIGHT", now
			emit(cmds, { cmd = "send", seq = r.seq, typ = r.typ, retry = false })
			return
		end
	end
end

local function start_connect(s, cmds, now)
	s.sub, s.attempt_at, s.last_try = "connecting", now, now
	emit(cmds, { cmd = "connect" })
end

local function maybe_connect(s, cmds, now)
	if s.sub == "backoff" and Link.reconnect_due(now, s.last_try, Link.backoff(s.fails)) then start_connect(s, cmds, now) end
end

local function go_lost(s, cmds, now, why)
	if s.phase == "RUN_LOST" or s.phase == "RECONNECTING" or not s.online then return end
	emit(cmds, { cmd = "close" })
	s.phase, s.sub, s.resume, s.ping_seq, s.fix_screen_all_at, s.why = "RECONNECTING", "backoff", true, nil, nil, why
	s.reconnected = true
	s.down_at = now
	s.ping_rtt = nil -- a new line is a new path: report nothing until it has been measured
	-- A line that stayed up at least RECONNECT_BACKOFF seconds was healthy: the first retry is immediate. A line that
	-- authed and dropped at once (crash on resume, duplicate-session kick) is FLAPPING: it keeps its last attempt
	-- time and the back-off grows per flap, so a sick server is not hammered at frame rate.
	if s.up_at and now - s.up_at < Link.RECONNECT_BACKOFF then
		s.flaps = s.flaps + 1
		s.fails = s.flaps - 1
	else
		s.flaps, s.last_try = 0, nil
	end
	maybe_connect(s, cmds, now)
end

local function run_lost(s, cmds, why)
	fail_all(s, cmds, "run_lost")
	emit(cmds, { cmd = "close" })
	emit(cmds, { cmd = "run_lost", why = why })
	s.phase, s.online, s.sub, s.ping_seq, s.fix_screen_all_at, s.txn, s.why = "RUN_LOST", false, nil, nil, nil, nil, why
end

-- the line is back and the snapshot (if any) is in: resend the held request (same seq, retry) or move on
local function finish_screen_fix_wait(s, cmds, now)
	s.phase, s.fix_screen_all_at, s.last_tx = "IDLE", nil, now
	if s.inflight then
		s.phase, s.inflight = "IN_FLIGHT", { seq = s.inflight.seq, typ = s.inflight.typ, txn = s.inflight.txn, sent_at = now, retried = true }
		emit(cmds, { cmd = "send", seq = s.inflight.seq, typ = s.inflight.typ, retry = true })
	else
		check_messages(s, cmds, now)
	end
end

local H = {}

function H.open(s, ev, cmds, now)
	if s.online or s.phase == "RECONNECTING" then return s end
	local fresh = Link.new()
	fresh.phase, fresh.sub, fresh.resume = "RECONNECTING", "backoff", false
	start_connect(fresh, cmds, now)
	return fresh
end

function H.request(s, ev, cmds, now)
	if s.phase == "RUN_LOST" then emit(cmds, { cmd = "fail", seq = ev.seq, reason = "run_lost" }); return s end
	if not s.online and s.phase ~= "RECONNECTING" then emit(cmds, { cmd = "fail", seq = ev.seq, reason = "offline" }); return s end
	s.queue[#s.queue + 1] = { seq = ev.seq, typ = ev.typ, txn = ev.txn }
	check_messages(s, cmds, now)
	return s
end

function H.reply(s, ev, cmds, now)
	if s.ping_seq ~= nil and ev.seq == s.ping_seq then
		s.ping_seq, s.rtt = nil, math.max(0, now - (s.ping_at or now))
		s.ping_rtt = s.rtt -- the heartbeat's own round trip: the next ping reports it (a request reply also times server work, so it never feeds the server)
		emit(cmds, { cmd = "drop", seq = ev.seq, why = "pong" })
	elseif s.inflight and ev.seq == s.inflight.seq then
		-- CLASS: "no active run" was final only for the FIRST reply after a reconnect (a flag cleared by any reply), so a request sent
		-- later on the same re-established line (a server restart drops every run) came back as an ordinary refusal the screen showed.
		-- Now final until the run is proven back (an accepted reply or a snapshot), so a healthy session's own noActiveRun stays ordinary.
		if (s.resumed or s.reconnected) and (refused_with(ev, Link.NO_RUN_KEY, Link.NO_RUN_REJECTION) or (type(ev.reason) == "table" and ev.reason.key == Link.MATCH_OVER_KEY)) then run_lost(s, cmds, "no active run after a reconnect"); return s end
		if ev.rejection == nil and type(ev.reason) ~= "table" then s.reconnected = false end -- an accepted reply: the server has our run
		if s.inflight.retried and refused_with(ev, Link.PENDING_KEY, Link.PENDING_REJECTION) then
			-- not the reply yet: the server is still working on the original; ask again shortly (each re-send gets its own REPLY_TIMEOUT window, see tick)
			s.inflight = { seq = s.inflight.seq, typ = s.inflight.typ, txn = s.inflight.txn, sent_at = s.inflight.sent_at,
				retried = true, retry_at = now + Link.RETRY_AGAIN }
			emit(cmds, { cmd = "drop", seq = ev.seq, why = "pending" })
			return s
		end
		local unavailable = s.inflight.retried and refused_with(ev, Link.UNAVAILABLE_KEY, Link.UNAVAILABLE_REJECTION)
		emit(cmds, unavailable and { cmd = "fail", seq = ev.seq, reason = "reply_unavailable" }
			or { cmd = "deliver", seq = ev.seq, reply = ev.reply, retried = s.inflight.retried == true })
		s.rtt = math.max(0, now - (s.inflight.sent_at or now))
		s.inflight, s.last_done, s.resumed = nil, ev.seq, false
		if s.phase == "IN_FLIGHT" then s.phase = "IDLE"; check_messages(s, cmds, now) end
	elseif ev.seq == s.last_done then
		emit(cmds, { cmd = "drop", seq = ev.seq, why = "duplicate" })
	else
		emit(cmds, { cmd = "drop", seq = ev.seq, why = "stale" })
	end
	return s
end

function H.snapshot(s, ev, cmds, now)
	s.reconnected = false -- a snapshot carries the run's view (the shell raises it only when one was taken in): the run is back
	if s.phase == "FIX_SCREEN_ALL" then finish_screen_fix_wait(s, cmds, now) end
	return s
end

function H.lost(s, ev, cmds, now)
	go_lost(s, cmds, now, ev.why)
	return s
end

function H.connected(s, ev, cmds, now)
	if s.phase == "RECONNECTING" and s.sub == "connecting" then s.sub = "authing"; emit(cmds, { cmd = "auth" }) end
	return s
end

function H.connect_failed(s, ev, cmds, now)
	if s.phase == "RECONNECTING" and (s.sub == "connecting" or s.sub == "authing") then
		emit(cmds, { cmd = "close" })
		s.fails, s.sub, s.why = s.fails + 1, "backoff", ev.why
		maybe_connect(s, cmds, now)
	end
	return s
end

function H.authed(s, ev, cmds, now)
	if not (s.phase == "RECONNECTING" and s.sub == "authing") then return s end
	s.online, s.fails, s.sub, s.last_tx, s.up_at, s.relogin_used = true, 0, nil, now, now, false
	s.down_at = nil
	if type(ev.timing) == "table" then s.timing = ev.timing end -- the shell derived it from authed (Link.timing)
	if s.resume then
		s.phase, s.fix_screen_all_at, s.resumed = "FIX_SCREEN_ALL", now, true
	else
		s.phase = "IDLE"
		check_messages(s, cmds, now)
	end
	return s
end

-- A refused token (it expired, or the server restarted) is answered with ONE automatic re-login using the saved name
-- (the shell does the HTTP and reports relogin_done). RUN_LOST only when that re-login fails or the fresh token
-- is refused too: s.relogin_used stays set until a line actually auths.
function H.auth_invalid(s, ev, cmds, now)
	if s.phase == "RECONNECTING" and s.sub == "authing" then
		if s.relogin_used then
			run_lost(s, cmds, "the server refused our token (it restarted)")
		else
			emit(cmds, { cmd = "close" })
			s.relogin_used, s.sub, s.attempt_at = true, "relogin", now
			emit(cmds, { cmd = "relogin" })
		end
	end
	return s
end

-- The server speaks another messages major: terminal at once, never a re-login (a fresh token cannot fix a version).
function H.messages_mismatch(s, ev, cmds, now)
	if s.phase == "RECONNECTING" and s.sub == "authing" then run_lost(s, cmds, ev.why) end
	return s
end

function H.relogin_done(s, ev, cmds, now)
	if not (s.phase == "RECONNECTING" and s.sub == "relogin") then return s end
	if ev.ok then
		start_connect(s, cmds, now)
	else
		run_lost(s, cmds, ev.why or "the server refused our token and signing in again failed")
	end
	return s
end

function H.ping_sent(s, ev, cmds, now)
	if s.phase == "IDLE" and s.online then s.ping_seq, s.ping_at, s.last_tx = ev.seq, now, now end
	return s
end

function H.tx(s, ev, cmds, now)
	if s.online then s.last_tx = now end
	return s
end

function H.cancel(s, ev, cmds, now)
	if s.inflight and s.inflight.seq == ev.seq then
		s.inflight = nil
		emit(cmds, { cmd = "fail", seq = ev.seq, reason = ev.why or "cancelled" })
		if s.phase == "IN_FLIGHT" then s.phase = "IDLE"; check_messages(s, cmds, now) end
		return s
	end
	for i, r in ipairs(s.queue) do
		if r.seq == ev.seq then
			table.remove(s.queue, i)
			emit(cmds, { cmd = "fail", seq = ev.seq, reason = ev.why or "cancelled" })
			break
		end
	end
	return s
end

function H.reset(s, ev, cmds, now)
	fail_all(s, cmds, "reset")
	if s.online or s.phase == "RECONNECTING" then emit(cmds, { cmd = "close" }) end
	return Link.new()
end

-- a caller (the player acted) wants the line NOW: skip the rest of the back-off once (fails keep counting)
function H.nudge(s, ev, cmds, now)
	if s.phase == "RECONNECTING" and s.sub == "backoff" then s.last_try = nil; maybe_connect(s, cmds, now) end
	return s
end

function H.tick(s, ev, cmds, now)
	if s.phase == "IDLE" and s.online then
		if s.ping_seq then
			if now - (s.ping_at or now) > s.timing.reply_timeout then go_lost(s, cmds, now, "no pong") end
		elseif Link.ping_due(now, s.last_tx, s.timing.ping_interval) then
			emit(cmds, { cmd = "ping", rtt = s.ping_rtt }) -- seconds of the last ping-to-pong, nil until one completed
		end
	elseif s.phase == "IN_FLIGHT" then
		local inf = s.inflight
		local rt = s.timing.reply_timeout
		if inf.retry_at and now >= inf.retry_at and now - inf.sent_at <= rt then
			s.inflight = { seq = inf.seq, typ = inf.typ, txn = inf.txn, sent_at = now, retried = true } -- a fresh window for this send
			s.last_tx = now
			emit(cmds, { cmd = "send", seq = inf.seq, typ = inf.typ, retry = true })
		elseif now - s.inflight.sent_at > rt then go_lost(s, cmds, now, "no reply within " .. rt .. " s") end
	elseif s.phase == "RECONNECTING" then
		if s.sub == "backoff" then
			maybe_connect(s, cmds, now)
		elseif s.sub == "relogin" then
			-- the shell reports relogin_done; this only bounds a login that never answers
			if s.attempt_at and now - s.attempt_at > Link.RELOGIN_TIMEOUT then
				run_lost(s, cmds, "the server refused our token and signing in again got no answer")
			end
		elseif s.attempt_at and now - s.attempt_at > Link.CONNECT_TIMEOUT then
			emit(cmds, { cmd = "close" })
			s.fails, s.sub, s.why = s.fails + 1, "backoff", "connect timed out"
		end
	elseif s.phase == "FIX_SCREEN_ALL" then
		if s.fix_screen_all_at and now - s.fix_screen_all_at >= Link.FIX_SCREEN_ALL_WAIT then finish_screen_fix_wait(s, cmds, now) end
	end
	return s
end

-- Would a `tick` at `now` do anything? false = Link.step(s, { type = "tick" }, now) returns an equal state and no command, so the shell
-- may skip the step (and the copy of the whole state it costs) on that frame. Pure; H.tick above stays the one place that ACTS, this
-- only repeats its conditions (test/link_spec.lua walks the machine and holds the two against each other at every state it reaches).
function Link.tick_due(s, now)
	local phase = s.phase
	if phase == "IDLE" then
		if not s.online then return false end
		if s.ping_seq then return now - (s.ping_at or now) > s.timing.reply_timeout end
		return Link.ping_due(now, s.last_tx, s.timing.ping_interval)
	elseif phase == "IN_FLIGHT" then
		local inf, rt = s.inflight, s.timing.reply_timeout
		if inf.retry_at and now >= inf.retry_at and now - inf.sent_at <= rt then return true end
		return now - inf.sent_at > rt
	elseif phase == "RECONNECTING" then
		if s.sub == "backoff" then return Link.reconnect_due(now, s.last_try, Link.backoff(s.fails)) end
		if s.sub == "relogin" then return s.attempt_at ~= nil and now - s.attempt_at > Link.RELOGIN_TIMEOUT end
		return s.attempt_at ~= nil and now - s.attempt_at > Link.CONNECT_TIMEOUT
	elseif phase == "FIX_SCREEN_ALL" then
		return s.fix_screen_all_at ~= nil and now - s.fix_screen_all_at >= Link.FIX_SCREEN_ALL_WAIT
	end
	return false
end

-- step(state, event, now) -> new_state, commands. `state` is never mutated.
function Link.step(state, event, now)
	local cmds = {}
	local handler = type(event) == "table" and H[event.type]
	if not handler then return state, cmds end
	local s = handler(clone(state), event, cmds, now)
	return s, cmds
end

-- ---- queries the shell and the specs use (pure) -----------------------------------------------------------
-- A request pending, or a connection being re-made.
function Link.is_busy(s) return s.phase == "IN_FLIGHT" or s.phase == "RECONNECTING" or s.phase == "FIX_SCREEN_ALL" end
-- Server pushes are rendered only from a quiet line (they queue meanwhile).
function Link.pushes_ready(s) return s.phase == "IDLE" and s.online end
-- The RECONNECTING indicator (nil = show nothing; else { text, leave, freeze }). freeze = the line is being re-made: the whole screen
-- stops (lib/ui/freeze_screen.lua). Without freeze it is the small banner, shown BEFORE
-- that when the heartbeat has gone unanswered for SUSPECT_AFTER (an idle Wi-Fi drop sends no FIN: without this nothing shows until
-- the pong times out). `leave` is true once the line has been down for LEAVE_AFTER: the way out (the existing leave_competitive path). Never shown for a line that was never up (the
-- first connect and the boot auto-resume have their own plates) nor after RUN_LOST (its own popup).
-- `in_use` = something of the player's is on the line (a competitive run, a lobby, a match, a draft). A line that is merely open (the
-- boot login, the pre-lobby bar) is re-made silently: a vanilla run started from the title never sees RECONNECTING or LEAVE.
function Link.indicator(s, now, in_use)
	if in_use ~= true then return nil end
	if not s.up_at or type(now) ~= "number" then return nil end
	if s.phase == "RECONNECTING" then
		return { text = "RECONNECTING...", leave = s.down_at ~= nil and now - s.down_at >= Link.LEAVE_AFTER, freeze = true }
	end
	if s.phase == "IDLE" and s.online and s.ping_seq and now - (s.ping_at or now) >= Link.SUSPECT_AFTER then
		return { text = "RECONNECTING...", leave = false }
	end
	return nil
end
-- The peer is gone (or being replaced): nothing may be written into the old socket.
function Link.is_down(s) return s.phase == "RECONNECTING" end

return Link
