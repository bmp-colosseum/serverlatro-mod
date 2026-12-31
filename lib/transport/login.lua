-- Part of lib/transport.lua: the login: the address, TLS start, the HTTP login, tickets, tokens and the log of the wire.
-- Moved as-is from lib/transport.lua. Loaded through ctx.load_lib; not a module (see bridge_files.parts).
-- The connection state is on W (INBOX, RXBUF, TXBUF, PENDING, CONNECTING, ...), shared with the other parts.
return function(S, F, ctx, M, W)
local json, log, messages = W.json, W.log, W.messages

-- Where to connect: config.lua / the tester's edited config, sanitised by lib/serveraddr.lua (the ONE resolver, loaded
-- by the bootstrap and handed in as ctx.serveraddr, like ctx.tls). Mandatory TLS: a non-loopback host is always
-- TLS (game_port) + HTTPS whatever a saved config says; tls=false and tls_ca_file are honoured on loopback only.
local Addr = ctx.serveraddr

-- TLS on the game socket: ctx.tls is the handle the bootstrap built around lib/tls.lua ({ new = fn(opts),
-- load_error = string|nil }). Start the wrapper on the connected raw socket; the handshake is then driven one step per
-- poll by tls_step. There is NO plaintext fallback: any failure here fails the attempt. Returns true | nil, reason.
local tls_ca_logged = false
local function start_tls(c, a)
	if a.tls_ca_ignored and not tls_ca_logged then
		tls_ca_logged = true
		log.warn("tls_ca_file is ignored for the remote host " .. a.host .. " (only honoured on loopback)")
	end
	local T = ctx.tls
	if not T or type(T.new) ~= "function" then return nil, "TLS: the TLS library is not available in this build" end
	if T.load_error then -- lib/tls.lua words it "cannot load OpenSSL from ..."; the screen shows only "TLS:" reasons
		local m = tostring(T.load_error)
		return nil, m:sub(1, 4) == "TLS:" and m or ("TLS: " .. m)
	end
	local ok, w, err = pcall(T.new, { host = a.host, port = a.port, ca_file = a.tls_ca_file, sock = c.sock, log = log })
	if not ok then return nil, "TLS: " .. tostring(w) end
	if not w then return nil, err or "TLS: setup failed" end
	W.TLS_PENDING = true
	c.raw, c.sock, c.tls = c.sock, w, w -- send / receive / close now go through the wrapper (it closes the raw socket)
	return true
end

-- Login over HTTP(S) through Steamodded's HTTPS library (ctx.https, loaded by the bootstrap). Returns the token on
-- 2xx, else nil plus a short reason. TEST HOOK POINT: _G.SLATRO_HTTP_OVERRIDE(url, options) -> code, body, headers.
-- The token is never logged.
local function http_request()
	local o = rawget(_G, "SLATRO_HTTP_OVERRIDE")
	if o then return o end
	local https = ctx.https -- loaded once by the bootstrap (serverlatro.lua); nil under the specs / headless harness
	if https and type(https.request) == "function" then return https.request end
	return nil
end

-- The player's avatar colour from the mod config (BMP config.blind_col): the one cosmetic choice that rides the login (messages.avatar_col).
local function cfg_col()
	local c = F.cfg()
	return messages.avatar_col(type(c) == "table" and c.blind_col or nil)
end

-- The login body: the display name and the avatar colour ({"name":...,"col":n}). The body is never logged.
-- With a Steam ticket (hex) the body also carries "ticket"; without one the key is left out.
-- guest_token: the saved guest token, when there is one; the SERVER decides what it means (Steam login wins; else the same guest again).
local function login_body(username, col, ticket, guest_token)
	col = messages.avatar_col(col)
	local has_t = ticket ~= nil and ticket ~= ""
	local has_g = type(guest_token) == "string" and guest_token ~= ""
	if json and json.encode then
		return json.encode({ name = username, col = col, ticket = has_t and ticket or nil, guestToken = has_g and guest_token or nil })
	end
	local t = has_t and (',"ticket":"' .. tostring(ticket):gsub("[^%x]", "") .. '"') or ""
	local g = has_g and (',"guestToken":"' .. tostring(guest_token):gsub("[^%w%._%-]", "") .. '"') or ""
	return '{"name":"' .. (tostring(username):gsub('[%c"\\]', "")) .. '","col":' .. col .. t .. g .. '}'
end
M.login_body = login_body

-- Plain-English text for each login error code the server answers with ({"error":CODE}).
local LOGIN_ERRORS = {
	BAD_NAME = "Pick a name of 1 to 24 characters.",
	BAD_REQUEST = "The server could not read the sign-in. Update the mod and try again.",
	SERVER_ERROR = "The server had a problem signing you in. Try again in a moment.",
}

-- Why a Steam ticket was sent and the login still came back as a guest (reply field "steam"): one plain sentence each.
local STEAM_NOTICES = {
	STEAM_OFF = "Steam login is switched off on this server, so you are playing as a guest.",
	STEAM_REFUSED = "Steam did not accept the login, so you are playing as a guest.",
	STEAM_UNAVAILABLE = "Steam could not be reached, so you are playing as a guest.",
	STEAM_BUSY = "The server is busy checking Steam logins, so you are playing as a guest.",
}

-- The login verdict from an HTTP result (pcall ok flag, status code, body): the token on 2xx, else nil plus a short
-- reason and, for a server error code, true (the reason is then already a full plain-English sentence). Through the async request or the blocking request hook point.
local function login_result(ok, code, body)
	if not ok or not code or code == 0 then
		-- the backend's own error text (curl: "Could not resolve host"), short and sanitised; never a 2xx body
		local raw = ok and body or (not ok and code) or nil
		local msg = type(raw) == "string" and raw:gsub("[^%w _%-%.:,/]", ""):sub(1, 60) or ""
		return nil, msg ~= "" and ("no response: " .. msg) or "no response"
	end
	local d = type(body) == "string" and F.decode(body) or nil
	if code < 200 or code >= 300 then
		local text = type(d) == "table" and type(d.error) == "string" and LOGIN_ERRORS[d.error] or nil
		-- 4th value: TERMINAL -- the server refused the name / the request itself, so retrying the same login can never succeed
		-- (SERVER_ERROR is transient and is not terminal)
		if text then return nil, text, true, d.error == "BAD_NAME" or d.error == "BAD_REQUEST" end
		return nil, "HTTP " .. tostring(code)
	end
	local token = type(d) == "table" and d.token or nil
	if type(token) ~= "string" or token == "" then return nil, "no token in reply" end
	-- 5th / 6th values on success: the account kind ("steam" | "guest") and the fallback code when a ticket was sent but not used
	return token, nil, nil, nil, d.kind == "steam" and "steam" or "guest", type(d.steam) == "string" and d.steam or nil
end

local function login_url_and_options(username, ticket, guest_token)
	local url = Addr.login_url(Addr.resolve(F.cfg()))
	return url, { method = "POST", data = login_body(username, cfg_col(), ticket, guest_token), headers = { ["Content-Type"] = "application/json" } }
end

-- The Steam ticket for one login: hex, handle | nil. Read at call time (the bootstrap hands ctx.steam_ticket in after this module
-- loads); nil when Steam cannot give one, and the login then goes by name as a guest. The ticket is never logged.
-- The ticket of the login in flight: { handle, cancelled }. Cancelled exactly once, by whoever comes first: the final reply (finish
-- in send_login), the login timeout, leaving competitive mode, or the next ticket request.
local PENDING_TICKET = nil
local function cancel_ticket(t)
	if not t or t.cancelled then return end
	t.cancelled = true
	if PENDING_TICKET == t then PENDING_TICKET = nil end
	local st = ctx.steam_ticket
	if st and type(st.cancel) == "function" then pcall(st.cancel, t.handle) end
end
local function release_pending() cancel_ticket(PENDING_TICKET) end

local function take_ticket()
	local st = ctx.steam_ticket
	if type(st) ~= "table" or type(st.get) ~= "function" then return nil end
	release_pending() -- never two tickets outstanding
	local ok, hex, handle = pcall(st.get)
	if ok and type(hex) == "string" and hex ~= "" then
		local t = { handle = handle, cancelled = false }
		PENDING_TICKET = t
		return hex, t
	end
	return nil
end

-- Can Steam issue a ticket right now? (the probe's ticket is cancelled at once)
local function steam_available()
	local hex, t = take_ticket()
	cancel_ticket(t)
	return hex ~= nil
end

-- Send one login (async through SMODS.https when the bootstrap found it, else the blocking hook point) and hand cb(ok, code, body)
-- the raw HTTP result. use_steam: ask Steam for a ticket and send it; the ticket is cancelled exactly once, when the final reply
-- (or failure) arrives, before cb runs. The mod never retries a login by itself: the server does.
local function send_login(username, cb, use_steam, guest_token)
	local ticket, mine
	if use_steam then ticket, mine = take_ticket() end
	local function finish(ok, code, body)
		cancel_ticket(mine)
		cb(ok, code, body)
	end
	local override = rawget(_G, "SLATRO_HTTP_OVERRIDE")
	local https = ctx.https
	if not override and https and type(https.asyncRequest) == "function" then
		local url, options = login_url_and_options(username, ticket, guest_token)
		local ok, err = pcall(https.asyncRequest, url .. "/login", options, function(code, body) finish(true, code, body) end)
		if not ok then finish(false, err) end
		return
	end
	local req = http_request()
	if not req then finish(true, nil, "https unavailable"); return end
	local url, options = login_url_and_options(username, ticket, guest_token)
	local ok, code, body = pcall(req, url .. "/login", options)
	finish(ok, code, body)
end

-- The saved login token (per-profile mod config): kept with the name it was issued for so a changed name logs in afresh.
-- A refused token is dropped; a login stores the new one. The old secrets table is deleted on sight. Never logged.
-- A raw server line for a log: the session token (authed.token) is never written out. The ONE masking site for received lines.
local function mask_token(line)
	return (line:gsub('"token":"[^"]*"', '"token":"<redacted>"'))
end
-- The ONE wire-log site, both directions. Heartbeat lines (ping out, pong back, every few seconds all session) are never
-- written: they say nothing about the game, and every round-trip line logged per heartbeat buried the real trail.
-- CLASS: noise lines came back each time a new message kind went through the raw "log every line" path, so the rule now
-- lives at that path, not at each sender. Any other line is logged as before (received lines masked).
local function wire_log(dir, line)
	if line:find('^%s*{"type":"p[io]ng"') then return end
	log.debug(dir .. (dir == "recv << " and mask_token(line) or line))
end
local function save_token(name, token, kind)
	local c = F.cfg()
	if type(c) ~= "table" then return end
	c.secrets = nil
	c.token, c.token_name, c.token_col = token, name, cfg_col() -- the token carries the colour it was issued for
	if kind ~= nil then c.token_kind = kind end -- "steam" | "guest": a token re-issued on auth keeps the kind it was first issued with
	-- the durable fact "a login succeeded as this name": the boot auto-login (lib/resume.lua) is gated on it. drop_token never clears it
	-- (a refused token is not an unsuccessful login; the server keeps no tokens across a roll)
	c.login_name = name
	pcall(F.save_cfg)
end
local function drop_token()
	local c = F.cfg()
	if type(c) ~= "table" or c.token == nil then return end
	c.token, c.token_name, c.token_col, c.token_kind = nil, nil, nil, nil
	pcall(F.save_cfg)
end

-- Fold one login result in: token | nil, reason, plain. On success the second value is the plain Steam fallback sentence when the
-- server logged us in as a guest although a ticket was sent (also shown on the message list, as the connection notices are).
local function take_login(username, ok, code, body)
	local token, why, plain, terminal, kind, steam = login_result(ok, code, body)
	if token then
		-- Always saved. The next cold connect sends this token back with a fresh Steam ticket and the SERVER decides: Steam on = a Steam
		-- login; Steam off or failing = the same guest again. The client keeps no record of what Steam is doing on the server.
		save_token(username, token, kind)
		local text = steam and STEAM_NOTICES[steam] or nil
		if steam then log.info("[LINK] login as a guest, steam code " .. steam) end
		if text then pcall(F.feed_notice, text) end
		return token, text
	end
	return nil, why, plain == true, terminal == true
end


W.Addr, W.start_tls, W.cfg_col, W.drop_token, W.save_token, W.send_login, W.take_login = Addr, start_tls, cfg_col, drop_token, save_token, send_login, take_login
W.steam_available, W.release_pending, W.mask_token, W.wire_log = steam_available, release_pending, mask_token, wire_log
end
