-- Part of lib/transport.lua: the line: TX buffer, connect + auth, the machine's commands, RX and the poll.
-- Moved as-is from lib/transport.lua. Loaded through ctx.load_lib; not a module (see bridge_files.parts).
-- The connection state is on W (INBOX, RXBUF, TXBUF, PENDING, CONNECTING, ...), shared with the other parts.
return function(S, F, ctx, M, W)
local DELAY_MAX_MS, Link, POLL_LINES, json = W.DELAY_MAX_MS, W.Link, W.POLL_LINES, W.json
local log, messages, socket = W.log, W.messages, W.socket
local link, sync_mirrors = W.link, W.sync_mirrors
local Addr, drop_token, save_token, send_login = W.Addr, W.drop_token, W.save_token, W.send_login
local start_tls, take_login, wire_log = W.start_tls, W.take_login, W.wire_log

local packed_line = ctx.load_lib("lib/packed_line.lua")
local pack_refused = false -- a packed line could not be read: the next sign-in asks for plain ones
local drive, poll        -- forward declarations (exec -> drive -> exec)
-- Decode one newline-delimited server line to a table (nil on failure/no json). The ONE place a server line becomes a table, so the
-- step streams take their native center keys here (messages.native_line), as the view does in messages.view_of.
function F.decode(resp)
	if not (json and resp) then return nil end
	local ok, d = pcall(json.decode, resp)
	if ok then return messages.native_line(d) end
	return nil
end

-- Read one complete line (the socket is non-blocking: settimeout(0)), reassembling across timeouts via RXBUF.
-- Returns line | nil, err ("timeout" = nothing more right now; anything else = the peer is gone). A packed line comes back as its plain JSON.
function F.recv_line(s)
	local l, err, partial = s:receive("*l")
	if l then
		if W.RXBUF ~= "" then l = W.RXBUF .. l; W.RXBUF = "" end
		local plain = packed_line.unpack(l)
		if plain then return plain end
		pack_refused = true
		log.warn("[LINK] a packed server line could not be read: signing in again for plain ones")
		return nil, "unreadable packed line"
	end
	if partial and #partial > 0 then W.RXBUF = W.RXBUF .. partial end
	return nil, err
end

-- ---- TX: one buffer, flushed whenever the socket will take it ---------------------------------------------
local function flush_send_buffer()
	if W.TXBUF == "" or not S.CONN then return end
	local sent, err, last = S.CONN:send(W.TXBUF)
	if sent then
		W.TXBUF = W.TXBUF:sub(sent + 1)
	elseif err == "timeout" or err == "wantwrite" or err == "wantread" then -- (a TLS socket's way of saying "not now")
		if type(last) == "number" and last > 0 then W.TXBUF = W.TXBUF:sub(last + 1) end -- the socket took part of it
	else
		W.TXBUF = ""
		drive({ type = "lost", why = "send failed: " .. tostring(err) })
	end
end

-- Length padding (fair play): TLS hides what a line says but not how long it is, and an action's length follows the
-- action (a shop buy and a joker sale differ by a couple of bytes), so anyone watching the connection could read the
-- action from the size. Every line sent is padded with spaces up to a multiple of PAD_FRAME bytes, newline included;
-- the server strips trailing blanks before it parses. Returns the bytes to send, newline last.
local PAD_FRAME = 1024
function F.messages_frame(line)
	local short = (#line + 1) % PAD_FRAME
	if short ~= 0 then line = line .. string.rep(" ", PAD_FRAME - short) end
	return line .. "\n"
end

local function tx(line)
	wire_log("send >> ", line)
	W.TXBUF = W.TXBUF .. F.messages_frame(line)
	flush_send_buffer()
end

-- What went wrong with an action's answer, in words (the server's own reason, or "no reply"): never "nil".
function F.fail_text(r) return Link.describe(r, S.LINK_DEAD) end

-- The same, for the LOG: the server's English text plus its reason key ("not enough money (reason=notEnoughMoney)").
-- Popups keep fail_text (English); logic branches on r.reason.key, never on either string.
function F.fail_log(r)
	local key = Link.reason_key(r)
	return F.fail_text(r) .. (key and (" (reason=" .. key .. ")") or "")
end

-- Right after a re-auth the server re-sends the run it kept for us (a solo snapshot `update`, or a match's
-- matchStart + friends). This is the SAME-PROCESS reconnect: native's scene is still up, so the snapshot is DATA ONLY -- it
-- refreshes S.VIEW (the server-vs-server baseline) and the hand map, and renders NOTHING -- with ONE exception: a pending PvP blind
-- entry (we were ready and waiting, the snapshot is the blind's first view) is rendered by F.pvp_entry_take, the same owner the
-- entry push uses, because that push arrives older than the snapshot and is refused. The screen is otherwise written by the held
-- action's own retried reply (Link resends the same seq; the reply path renders its view) or by the next push; rendering the
-- snapshot here too would create a bought joker / dealt card twice (the cutpress buy_after case). It is not a second copy of the
-- relink: the RELAUNCH reconnect (a fresh game process, no scene) is the full reconcile (relink) -> F.render_scene.<owner>, entered from
-- run.lua's start_run, and never reaches this function (a fresh link has no FULL SCREEN FIX phase). The Link FULL SCREEN FIX phase is only the
-- messages-level wait that yields this one line.
-- A match we are already in is not re-taken in (matchStart would restart the native run).
-- Returns true when `line` was such a snapshot.
local function take_update_snapshot(line)
	local d = F.decode(line)
	local resumed_match = d and d.type == "matchStart" and S.MATCH ~= nil
	if d and (d.type == "update" or resumed_match) then
		local v = messages.view_of(d)
		if v then
			-- bookkeeping every snapshot does, whichever way it renders (the entry branch below returns early)
			if resumed_match and type(d.ruleset) == "string" and d.ruleset ~= "" then S.RULESET = d.ruleset end
			if resumed_match then -- a match we are already in: take its state, never re-take in (that restarts the native run)
				messages.match_take_resume(S.MATCH, d, S.PLAYER_ID) -- lives, the seats and the start's flags, refreshed on the same match
			end
			local before = S.VIEW and S.VIEW.phase
			-- A PvP blind's entry the link cut swallowed: we were ready and waiting, the opponent readied while we were away, and the
			-- snapshot is the blind's first view (the matching entry push then arrives older than it and is refused as stale). The
			-- snapshot takes the entry exactly as that push would have (server phase -> native screen, never a native question).
			-- A reconnect entry replays no entry stream (the Asteroid launch step rode on the lost push); the view still carries the result.
			--   CLASS: a reconnect snapshot taken in a phase change that only a (now stale) push would have rendered, so native kept the old screen.
			if S.MATCH ~= nil and F.pvp_entry_take(v, nil) then
				F.logln("[LINK] reconnected; the server resumed our run (phase " .. tostring(before) .. " -> " .. tostring(v.phase) .. "), entered the PvP blind")
				return true
			end
			-- the snapshot is the full truth for decisions; nothing is rendered from it here (a baseline view: always taken in)
			F.view_take_update(v)
			F.logln("[LINK] reconnected; the server resumed our run (phase " .. tostring(before) .. " -> " .. tostring(v.phase) .. ")")
			return true
		end
	end
	return false
end

-- ---- connect + auth (non-blocking, cached JWT) -------------------------------------------------------------
local function close_quietly(sock)
	if sock and type(sock) == "table" then pcall(function() sock:close() end) end
end

-- Send small messages at once: Nagle + delayed ACK can hold a second small write 40-200 ms behind the first (a reorder notify then a play).
-- Asked for once the TCP connect is done and before the TLS wrap: LuaSocket 3 opens the real socket inside connect(), so the same call
-- on a fresh socket.tcp() has nothing to act on and is refused.
local nodelay_logged = false
local function send_at_once(s)
	local called, set, why = pcall(s.setoption, s, "tcp-nodelay", true)
	if nodelay_logged then return end
	nodelay_logged = true
	log.info("[LINK] tcp-nodelay " .. ((called and set) and "set" or ("not set: " .. tostring(called and (why or "refused") or set))))
end

local function begin_connect()
	close_quietly(W.CONNECTING and W.CONNECTING.sock)
	W.CONNECTING = nil
	if not socket then drive({ type = "connect_failed", why = "no socket library" }); return end
	local s = socket.tcp()
	if not s then drive({ type = "connect_failed", why = "no socket" }); return end
	s:settimeout(0) -- never block the frame: connect/send/receive all return at once
	W.RXBUF = "" -- a half-read line of the old socket must not prefix the new one's first line
	W.TLS_PENDING = false
	W.CONNECTING = { sock = s, started = false, authing = false, addr = Addr.resolve(F.cfg()) } -- resolved ONCE: the dial and the TLS decision agree
end

-- The TCP connect finished. Plaintext: the attempt is connected. TLS: start the wrapper, then handshake step by step.
local tls_step
local auth_flush
local function connected(c, a)
	send_at_once(c.sock)
	if not a.tls then drive({ type = "connected" }); return end
	local ok, why = start_tls(c, a)
	if not ok then
		log.warn("[TLS] " .. tostring(why))
		drive({ type = "connect_failed", why = why })
		return
	end
	tls_step(c)
end

-- One non-blocking handshake step (a sub-step of CONNECTING): wantread / wantwrite keep the state, true = connected,
-- anything else fails the attempt with the TLS reason (shown on screen by the connect).
function tls_step(c)
	local r, e = c.tls:handshake()
	if r == true then
		W.TLS_PENDING = false
		c.tls = nil
		drive({ type = "connected" })
	elseif r == nil then
		W.TLS_PENDING = false
		drive({ type = "connect_failed", why = tostring(e or "TLS: handshake failed") })
	end
end

local function connect_step(c)
	local a = c.addr
	local host, port = a.host, a.port
	if c.tls then tls_step(c); return end -- TCP is up; the TLS handshake is what we are waiting for
	if not c.started then
		c.started = true
		local ok, err = c.sock:connect(host, port)
		if ok then connected(c, a); return end
		if err ~= "timeout" then drive({ type = "connect_failed", why = "tcp :" .. tostring(port) .. " failed" }) end
		return
	end
	if socket and socket.select then
		local _, writable = socket.select(nil, { c.sock }, 0)
		if writable and writable[1] then
			if c.sock.getpeername and not c.sock:getpeername() then
				drive({ type = "connect_failed", why = "tcp :" .. tostring(port) .. " refused" })
			else
				connected(c, a)
			end
		end
		return
	end
	local ok, err = c.sock:connect(host, port) -- no select: ask again (a finished connect answers ok / "already connected")
	if ok or err == "already connected" then connected(c, a)
	elseif err ~= "timeout" then drive({ type = "connect_failed", why = "tcp :" .. tostring(port) .. " failed" }) end
end

-- The messages major this mod was generated against, handed in by the bootstrap (nil when generated/wire_types.lua is
-- missing: then nothing is sent and nothing is checked).
local function mod_messages_major() return tonumber(ctx.messages_major) end -- from the bootstrap, which loads generated/wire_types.lua

-- The schema hash of the messages this mod was generated against (informational; additive drift under one major), handed
-- in by the bootstrap from generated/wire_types.lua. nil when unknown: then nothing is sent.
local function mod_messages_hash()
	local h = ctx.messages_hash
	return (type(h) == "string" and h ~= "") and h or nil
end

-- The handshake verdict, the same four words the server logs: "MAJOR_DIFFERS" (terminal, see messages_verdict),
-- "HASH_DIFFERS" (same major, other schema hash: compatible, logged only), "SAME", "UNKNOWN" (either side did not
-- state a major or a hash, e.g. an older server).
function M.handshake_verdict(server_major, server_hash, mod_major, mod_hash)
	local s, m = tonumber(server_major), tonumber(mod_major)
	if s ~= nil and m ~= nil and s ~= m then return "MAJOR_DIFFERS" end
	if s == nil or m == nil or server_hash == nil or mod_hash == nil then return "UNKNOWN" end
	return (server_hash == mod_hash) and "SAME" or "HASH_DIFFERS"
end

-- Does the server's messages major (in `authed`) match ours? nil when they agree or either is unknown (an older server
-- never sent one: accept), else the player-facing message. A mismatch is terminal: a mod built for another major
-- would misread the server, so it disconnects with this message instead of limping on (never a crash).
function M.messages_verdict(server_major, mod_major)
	local s, m = tonumber(server_major), tonumber(mod_major)
	if s == nil or m == nil or s == m then return nil end
	return "wire version mismatch: server " .. s .. ", mod " .. m .. " -- update the mod"
end

-- Push the rest of the auth line (c.auth_out). Done -> c.authing (the reply is awaited); "not now" -> again next frame;
-- anything else fails the attempt with the socket's reason.
function auth_flush(c)
	local out = c.auth_out
	local sent, err, last = c.sock:send(out)
	if sent then
		out = out:sub(sent + 1)
	elseif err == "timeout" or err == "wantwrite" or err == "wantread" then
		if type(last) == "number" and last > 0 then out = out:sub(last + 1) end
	else
		c.auth_out = nil
		drive({ type = "connect_failed", why = "auth send failed: " .. tostring(err) })
		return
	end
	if out == "" then
		c.auth_out = nil
		c.authing = true
	else
		c.auth_out = out
	end
end

-- The auth reply of the attempt in progress: authed -> the socket becomes THE connection.
local function auth_step(c)
	for _ = 1, 8 do
		local l, err = F.recv_line(c.sock)
		if not l then
			if Link.read_error_is_fatal(err) then drive({ type = "connect_failed", why = "closed during auth: " .. tostring(err) }) end
			return
		end
		wire_log("recv << ", l)
		local attach_ok = S.WATCH and l:match('"type":"watchAttached"') ~= nil -- the watch line's answer to watchAttach (the authed of a watch)
		local bad = (l:match('"type":"authed"') or attach_ok) and M.messages_verdict(l:match('"wireMajor":(%d+)'), mod_messages_major())
		local reason = messages.reason_from_line(l)
		-- the key decides when the line carries one; the English compare is the old-server fallback
		local mismatch = l:find('"type":"error"', 1, true) and
			(reason and reason.key == "wireVersionMismatch" or (not reason and l:find("wire version mismatch", 1, true)))
		if not bad and mismatch then
			-- the server refused our wireMajor before authing: the same terminal path, with the server's text
			bad = l:match('"rejection":"([^"]*)"') or "Your Serverlatro mod does not match this server. Install the mod-latest release and restart Balatro."
		end
		if bad then
			-- the server speaks another messages major: refuse the line, say so visibly, never reconnect-loop
			log.warn("[LINK] " .. bad, "blocked")
			close_quietly(c.sock)
			W.CONNECTING = nil
			drive({ type = "messages_mismatch", why = bad }) -- terminal, never the token re-login
			S.RUN_LOST = bad
			link().why = bad
			W.MESSAGES_MISMATCH = bad
			local g = rawget(_G, "G")
			if g and g.C then pcall(F.popup, bad, g.C.RED) end
			if S.WATCH then pcall(function() F.watch_link.refused(bad) end) end -- the watch ends here and puts everything back
			return
		elseif attach_ok then
			-- THE WATCH ATTACH: online and authed as the watched seat, nothing more. No token is read or saved, nothing is resumable, no
			-- offers, no lab flag: this line carries no account.
			local d = F.decode(l)
			S.PLAYER_ID = type(d) == "table" and type(d.seat) == "string" and d.seat or nil
			local old = S.CONN
			S.CONN, S.AUTHED, W.CONNECTING, W.TXBUF = c.sock, true, nil, ""
			if old and old ~= c.sock then close_quietly(old) end
			if ctx.run_reauth then ctx.run_reauth() end
			drive({ type = "authed", timing = Link.timing({
				replyWaitMs = tonumber(l:match('"replyWaitMs":(%d+)')),
				heartbeatSeconds = tonumber(l:match('"heartbeatSeconds":(%d+)')),
				graceSeconds = tonumber(l:match('"graceSeconds":(%d+)')),
			}) })
			pcall(function() F.watch_link.attached(d) end)
			return
		elseif S.WATCH and l:find('"type":"error"', 1, true) then
			-- the watch attach was refused (the ticket is unknown, expired, or its room is gone): terminal, never a sign-in again
			close_quietly(c.sock)
			W.CONNECTING = nil
			pcall(function() F.watch_link.refused(l:match('"rejection":"([^"]*)"') or "the server refused the watch") end)
			return
		elseif l:match('"type":"authed"') then
			local verdict = M.handshake_verdict(l:match('"wireMajor":(%d+)'), l:match('"wireSchemaHash":"([^"]*)"'), mod_messages_major(), mod_messages_hash())
			if verdict == "HASH_DIFFERS" then
				log.info("[LINK] messages schema differs from the server's (same major " .. tostring(mod_messages_major()) .. "): compatible, update the mod when convenient")
			else
				log.debug("[LINK] messages handshake: " .. verdict)
			end
			S.PLAYER_ID = l:match('"playerId":"([^"]+)"')
			-- the server re-issues the token on every accepted auth: the token on disk is always the one in use, with a full lifetime
			-- left (a saved token must not age out 12 h after the last login: the relaunch after a crash would get a new player id)
			local fresh = l:match('"token":"([^"]+)"')
			if fresh then S.TOKEN = fresh; save_token(W.LOGIN_NAME or F.cfg().username or "", fresh) end
				S.RESUMABLE = messages.resumable_of(l:match('"resumable":"([^"]*)"')) -- what the server holds for us (docs/MOD-PROTOCOL.md)
			S.OFFERS = messages.offers_of(json and select(2, pcall(json.decode, l))) -- the rulesets the lobby pickers list
			S.LAB = l:find('"lab":true', 1, true) ~= nil -- the Lab menu's gate (absent or false on a server without SRVLATRO_LAB)
			local old = S.CONN
			S.CONN, S.AUTHED, W.CONNECTING, W.TXBUF = c.sock, true, nil, ""
			if old and old ~= c.sock then close_quietly(old) end
			if ctx.run_reauth then ctx.run_reauth() end -- the event player drops its tagged events on every (re-)auth
			-- the server's own link timing (authed.replyWaitMs / heartbeatSeconds / graceSeconds): the machine derives its reply
			-- timeout, heartbeat and Leave-after from it (Link.timing); an old server advertises nothing -> the fallback literals
			drive({ type = "authed", timing = Link.timing({
				replyWaitMs = tonumber(l:match('"replyWaitMs":(%d+)')),
				heartbeatSeconds = tonumber(l:match('"heartbeatSeconds":(%d+)')),
				graceSeconds = tonumber(l:match('"graceSeconds":(%d+)')),
			}) })
			return
		elseif (reason and reason.key == "invalidToken")
			or (not reason and (l:match('"rejection":"invalid token"') or l:match('invalid token'))) then
			drive({ type = "auth_invalid" })
			return
		end
		-- anything else before authed is not ours to route yet
	end
end

-- ---- executing the machine's commands -------------------------------------------------------------------
local function exec(c)
	if c.cmd == "send" then
		local p = W.PENDING[c.seq]
		if not p then return end -- cancelled while queued
		tx('{"type":"' .. c.typ .. '","seq":' .. c.seq .. p.extra .. (c.retry and ',"retry":true' or "") .. "}")
	elseif c.cmd == "deliver" then
		local p = W.PENDING[c.seq]
		W.PENDING[c.seq] = nil
		if p and p.cb then p.cb(c.reply, nil, c.retried) end
	elseif c.cmd == "fail" then
		local p = W.PENDING[c.seq]
		W.PENDING[c.seq] = nil
		if p and p.cb then p.cb(nil, c.reason) end
	elseif c.cmd == "drop" then
		log.debug("dropped a " .. tostring(c.why) .. " reply (seq " .. tostring(c.seq) .. ")")
	elseif c.cmd == "ping" then
		S.SEQ = S.SEQ + 1
		-- rttMs: the last ping-to-pong round trip, measured on this client's own monotonic clock (the link's `now`); absent until
		-- one has completed, which the server reads as "no sample".
		local rtt = type(c.rtt) == "number" and string.format(',"rttMs":%d', math.floor(c.rtt * 1000 + 0.5)) or ""
		tx('{"type":"ping","seq":' .. S.SEQ .. rtt .. "}") -- the pong is a seq'd reply the machine consumes
		drive({ type = "ping_sent", seq = S.SEQ })
	elseif c.cmd == "connect" then
		begin_connect()
	elseif c.cmd == "auth" then
		local cn = W.CONNECTING
		if S.WATCH then
			-- THE WATCH LINE says watchAttach where a game line says auth: every (re)connect of a watch, never a login, never a token.
			if not cn or type(S.WATCH.ticket) ~= "string" then drive({ type = "connect_failed", why = "no ticket" }); return end
			log.debug("send >> {\"type\":\"watchAttach\",\"seq\":0,\"ticket\":\"<redacted>\"}")
			local wm, wh = mod_messages_major(), mod_messages_hash()
			local line = '{"type":"watchAttach","seq":0,"ticket":"' .. messages.json_escape(S.WATCH.ticket) .. '"'
				.. (wm and (',"wireMajor":' .. wm) or "") .. (wh and (',"wireSchemaHash":"' .. wh .. '"') or "")
				.. ((packed_line.available() and not pack_refused) and ',"features":["packed"]' or "") .. '}' -- the chunks and baselines are the big lines of a watch
			cn.auth_out = F.messages_frame(line)
			auth_flush(cn)
			return
		end
		if not cn or not S.TOKEN then drive({ type = "connect_failed", why = "no token" }); return end
		log.debug("send >> {\"type\":\"auth\",\"seq\":0,\"token\":\"<redacted " .. #S.TOKEN .. " chars>\"}")
		local wm = mod_messages_major() -- required: the server refuses an auth with a different or absent major
		local wh = mod_messages_hash() -- informational: the server logs it per login and tolerates a difference
		-- features: what this mod can play. "seats2" = a lobby of more than two, "almanac" = the Almanac deck draft overlay (the server keeps the strings it knows; a pair is unaffected)
		-- joker: the avatar joker picked last time (mod config avatar_joker, messages.avatar_joker); the server stores it on the seat
		local mod_conf = F.cfg()
		local joker = messages.avatar_joker(type(mod_conf) == "table" and mod_conf.avatar_joker or nil)
		local line = '{"type":"auth","seq":0,"token":"' .. S.TOKEN .. '"' .. (wm and (',"wireMajor":' .. wm) or "") .. ',"features":["seats2","almanac"' .. ((packed_line.available() and not pack_refused) and ',"packed"' or "") .. ']'
			.. ',"joker":"' .. joker .. '"'
			.. (wh and (',"wireSchemaHash":"' .. wh .. '"') or "") .. '}'
		-- flushed over as many frames as the socket needs: a TLS add-on (macOS libcurl) may answer "not now" or take
		-- part of the line right after the handshake; only a hard error fails the attempt
		cn.auth_out = F.messages_frame(line)
		auth_flush(cn)
	elseif c.cmd == "close" then
		if W.CONNECTING then
			close_quietly(W.CONNECTING.sock); W.CONNECTING = nil
		elseif S.CONN then
			close_quietly(S.CONN) -- the corpse stays in S.CONN until the new socket replaces it (the UI reads it)
		end
		W.TXBUF, W.DELAYQ = "", {}
	elseif c.cmd == "relogin" and S.WATCH then
		drive({ type = "relogin_done", ok = false, why = "watching a game: no sign-in" }) -- never an automatic login while watching
	elseif c.cmd == "relogin" then
		-- the server refused our token: ONE automatic login with the same name (a fresh player id), then the normal auth path
		local gen, username = W.RELOGIN_GEN, W.LOGIN_NAME or F.cfg().username or "" -- the name captured at connect, not the cfg's current one
		local via_steam = true -- always offer Steam's ticket when it has one: the server decides whether it counts
		drop_token()
		log.info("[LINK] token refused -> signing in again as '" .. tostring(username) .. "'" .. (via_steam and " through Steam" or ""))
		send_login(username, function(ok, code, body)
			if gen ~= W.RELOGIN_GEN then return end -- left competitive mode meanwhile
			local token, why = take_login(username, ok, code, body)
			if token then S.TOKEN = token end
			drive({ type = "relogin_done", ok = token ~= nil, why = (not token) and ("signing in again failed: " .. tostring(why)) or nil })
		end, via_steam)
	elseif c.cmd == "run_lost" then
		S.RUN_LOST = c.why
		log.warn("[LINK] RUN LOST: " .. tostring(c.why) .. " -- the run cannot be resumed; leave competitive mode (no new run is opened)", "match_ended")
		-- A live match whose run the server cannot give back ends through the ONE cancel path (the server's own word: it has no run for us),
		-- with a plain-English reason, instead of every later press showing "server refused ...".
		pcall(F.run_gone_cancel)
	end
end

-- Fill from server one event to the machine and run what it asks for; events raised while executing queue behind it.
function drive(ev)
	W.EVQ[#W.EVQ + 1] = ev
	if W.DRIVING then return end
	W.DRIVING = true
	local guard = 0
	while #W.EVQ > 0 and guard < 500 do
		guard = guard + 1
		local e = table.remove(W.EVQ, 1)
		local was = link().phase
		local nxt, cmds = Link.step(link(), e, F.link_clock())
		S.LINK = nxt
		if e.type == "lost" then log.warn("[LINK] lost the connection to the server (" .. tostring(e.why) .. ") -- reconnecting", "disconnected") end
		if was ~= "FIX_SCREEN_ALL" and nxt.phase == "FIX_SCREEN_ALL" then W.SNAP_SEEN = false end
		for _, c in ipairs(cmds) do
			local ok, err = pcall(exec, c)
			if not ok then log.warn("[LINK] command " .. tostring(c.cmd) .. " failed: " .. tostring(err)) end
		end
		if was == "FIX_SCREEN_ALL" and nxt.phase ~= "FIX_SCREEN_ALL" and not W.SNAP_SEEN and nxt.phase ~= "RECONNECTING" and nxt.phase ~= "RUN_LOST" then
			F.logln("[LINK] reconnected; no run snapshot yet")
		end
	end
	W.DRIVING = false
	sync_mirrors()
end

-- ---- RX: classify every line the live socket delivers -------------------------------------------------
local function on_line(l)
	wire_log("recv << ", l)
	local seq = tonumber(l:match('"seq":(%d+)'))
	if S.WATCH then
		-- Watching: the watch messages go to the watch link whatever their seq; a heartbeat answer (a seq'd reply) still reaches the machine;
		-- any other push is not part of the recording and is dropped. Only the link's own queue feeds the push router (W.INBOX).
		if l:find('"type":"watch', 1, true) then pcall(function() F.watch_link.line(l) end); return end
		if l:find('"type":"error"', 1, true) and l:find('"key":"watchTooFast"', 1, true) then pcall(function() F.watch_link.line(l) end); return end
		if seq == 0 or seq == nil then F.watch_link.note_dropped("push"); return end
	end
	if seq == 0 or seq == nil then
		if link().phase == "FIX_SCREEN_ALL" and (l:match('"type":"update"') or l:match('"type":"matchStart"')) and take_update_snapshot(l) then
			W.SNAP_SEEN = true
			drive({ type = "snapshot" })
			return
		end
		W.INBOX[#W.INBOX + 1] = l -- a push
		return
	end
	local fire_err = W.FIRE_ERR[seq]
	if fire_err then -- a fire-and-forget send's refusal: the machine never saw this seq, so it is answered here
		W.FIRE_ERR[seq] = nil
		if l:match('"type":"error"') then pcall(fire_err, F.parse_reply("error", l)) end
		return
	end
	drive({ type = "reply", seq = seq, reply = l, rejection = l:match('"rejection":"([^"]+)"'),
		reason = messages.reason_from_line(l) })
end

-- Simulated latency: every received line is held for N ms before it is routed (a request leaves at once, so its reply, and the
-- heartbeat's pong, arrive N ms late = N ms more round trip). N comes from the config tab's "Simulated latency" option
-- (F.sim_latency_ms, runtime only, Off at every launch); while that is Off, config.lua dev_reply_delay_ms is the fallback for the
-- perf tooling. 0 / absent = inert.
local function reply_delay()
	local ms = F.sim_latency_ms()
	local src = "simulated latency option"
	if type(ms) ~= "number" or ms <= 0 then
		local ok, dev = pcall(function() return F.cfg().dev_reply_delay_ms end)
		ms, src = ok and dev or 0, "dev_reply_delay_ms"
	end
	if type(ms) ~= "number" or ms <= 0 then
		W.DELAY_LOGGED = 0
		return 0
	end
	if W.DELAY_LOGGED ~= ms then
		W.DELAY_LOGGED = ms
		log.info("[DEV] " .. src .. "=" .. ms .. ": every server line is held that long before it is routed")
	end
	return math.min(ms, DELAY_MAX_MS) / 1000
end

-- One received line: routed now, or (dev delay) queued behind the lines already waiting so the order is kept.
local function deliver_line(l)
	local d = reply_delay()
	if d <= 0 and #W.DELAYQ == 0 then on_line(l); return end
	W.DELAYQ[#W.DELAYQ + 1] = { due = F.link_clock() + d, line = l }
end

local function release_delayed()
	while W.DELAYQ[1] and W.DELAYQ[1].due <= F.link_clock() do
		local e = table.remove(W.DELAYQ, 1)
		if e.lost then drive({ type = "lost", why = e.lost }) else on_line(e.line) end
	end
end

-- A fatal read error: reported at once, or (lines still held by the dev delay) queued as a marker behind them, so the lines
-- the server sent before it closed (a refusal reason) are routed first. Same queue, same order.
local function report_lost(why)
	if #W.DELAYQ == 0 then drive({ type = "lost", why = why }); return end
	if W.DELAYQ[#W.DELAYQ].lost then return end -- the same dead socket errors again every frame; one marker is enough
	W.DELAYQ[#W.DELAYQ + 1] = { due = math.max(W.DELAYQ[#W.DELAYQ].due, F.link_clock() + reply_delay()), lost = why }
end

-- One non-blocking pass over the connection: advance a connect/auth in progress, flush TX, read every line.
function poll()
	if W.CONNECTING then
		if W.CONNECTING.auth_out then auth_flush(W.CONNECTING)
		elseif W.CONNECTING.authing then auth_step(W.CONNECTING) else connect_step(W.CONNECTING) end
	end
	local L = link()
	if not (S.CONN and L.online) or L.phase == "RECONNECTING" or L.phase == "RUN_LOST" then return end
	flush_send_buffer()
	release_delayed()
	for _ = 1, POLL_LINES do
		local l, err = F.recv_line(S.CONN)
		if not l then
			if Link.read_error_is_fatal(err) then report_lost("the server closed the connection (" .. tostring(err) .. ")") end
			break
		end
		deliver_line(l)
	end
end


W.close_quietly, W.flush_send_buffer, W.tx, W.exec, W.drive, W.poll, W.take_update_snapshot = close_quietly, flush_send_buffer, tx, exec, drive, poll, take_update_snapshot
end
