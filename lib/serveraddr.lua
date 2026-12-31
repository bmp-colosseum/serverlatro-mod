-- Works out which server the mod connects to from the config, with local-test defaults for missing values. Pure.
-- Any server that is not on your own machine is always reached over TLS (encrypted).
--
-- Technical notes:
-- Pure: no socket, no SMODS, no G. The raw config goes in; a sanitised {host, ports, tls, ...} comes out, with local-dev defaults for
-- anything missing. lib/transport.lua connects with resolve(); the competitive overlay shows label().
--
-- MANDATORY TLS: a host that is not loopback (127.0.0.0/8, ::1, localhost) is ALWAYS reached over TLS (game socket, port game_port) and
-- HTTPS (login), whatever a saved config says: Steamodded persists a saved value over a new zip's default, so an old `tls = false` must
-- not be able to downgrade a remote connection. tcp_port stays the plaintext LOOPBACK port. tls_ca_file (a dev proxy's CA) is honoured
-- on loopback only.
-- Run its spec:  cd tools/serverlatro && luajit test/config_spec.lua
--

local M = {}

M.DEFAULTS = { host = "127.0.0.1", http_port = 28788, tcp_port = 28789, game_port = 28790, tls = false, https = false }

-- The public server moved to its own domain. Steamodded keeps a saved host over a new zip's default, so a config saved before the move
-- still names the old address: it is read as the new one here, in the one place that decides the address.
local MOVED = { ["cbmp.balatroleague.com"] = "serverlatro.bmpcolosseum.com" }

local function port_or(v, default)
	local n = tonumber(v)
	if n and n >= 1 and n <= 65535 and n == math.floor(n) then return n end
	return default
end

-- A tester may paste a URL or add spaces; keep just the hostname.
local function clean_host(v)
	if type(v) ~= "string" then return M.DEFAULTS.host end
	local h = v:gsub("^%s+", ""):gsub("%s+$", "")
	h = h:gsub("^%a[%w+.-]*://", ""):gsub("/.*$", "")
	local inner = h:match("^%[([%x:.]+)%]:?%d*$") -- [::1] or [::1]:28790 -> ::1
	if inner then
		h = inner
	elseif select(2, h:gsub(":", "")) == 1 then
		h = h:gsub(":%d*$", "") -- host:port (a pasted port is not used; game_port / tcp_port decide)
	end
	h = h:gsub("%.$", "") -- "localhost." / "example.org."
	if h == "" then return M.DEFAULTS.host end
	return MOVED[h:lower()] or h
end

-- true for 127.0.0.0/8, ::1 (bare or bracketed) and localhost; everything else (names, other IPs) is remote.
function M.is_loopback(host)
	if type(host) ~= "string" then return false end
	local h = host:lower()
	if h == "localhost" or h == "::1" or h == "[::1]" then return true end
	local a, b, c, d = h:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
	if not a then return false end
	for _, o in ipairs({ a, b, c, d }) do
		if #o > 3 or tonumber(o) > 255 then return false end
	end
	return tonumber(a) == 127
end

function M.resolve(cfg)
	cfg = type(cfg) == "table" and cfg or {}
	local host = clean_host(cfg.host)
	local local_host = M.is_loopback(host)
	local tls = (not local_host) or cfg.tls == true
	local ca = (type(cfg.tls_ca_file) == "string" and cfg.tls_ca_file ~= "") and cfg.tls_ca_file or nil
	local a = {
		host = host,
		http_port = port_or(cfg.http_port, M.DEFAULTS.http_port),
		tcp_port = port_or(cfg.tcp_port, M.DEFAULTS.tcp_port),
		game_port = port_or(cfg.game_port, M.DEFAULTS.game_port),
		tls = tls,
		https = (not local_host) or cfg.https == true,
		https_port = port_or(cfg.https_port, nil),
		tls_ca_file = local_host and ca or nil,
		tls_ca_ignored = (not local_host) and ca ~= nil or nil, -- a CA file on a remote host: ignored (the caller logs it)
	}
	a.port = tls and a.game_port or a.tcp_port -- the game-socket port actually dialled
	return a
end

-- The login URL: https -> https://host (443 implicit; https_port only when set and not 443), else http://host:http_port.
function M.login_url(a)
	if a.https then
		local p = a.https_port
		return "https://" .. a.host .. ((p and p ~= 443) and (":" .. p) or "")
	end
	return "http://" .. a.host .. ":" .. a.http_port
end

-- The overlay line: what the tester is (about to be) connected to.
function M.label(cfg)
	local a = M.resolve(cfg)
	return "login " .. M.login_url(a) .. "  game " .. a.host .. ":" .. a.port .. (a.tls and " (TLS)" or "")
end

return M
