-- Decides how much gets logged (debug, info or off) and hides secrets from every log line.
-- Pure: the bootstrap reads the environment once and passes the text in.
--
-- Technical notes:
-- The pure decisions behind the mod's logging (no G, no io, no clock, no os.getenv: the bootstrap reads the environment once and
-- passes the strings in), so the headless spec drives every branch.
--   * level: which of "debug" | "info" | "off" is in force (env SLATRO_LOG_LEVEL overrides config.lua's log_level, which overrides the
--     default: "info" for a shipped copy, "debug" for a dev tree and the tooling).
--   * redact: secrets never reach a log line, whichever level is on.
--   * summary: the one-line "[API] ..." an action produces at info level (what was sent, the server's key result).

local Logcfg = {}

Logcfg.DEFAULT_LEVEL = "debug"  -- a dev tree, the captures, the specs: the tooling reads the messages log
Logcfg.SHIPPED_LEVEL = "info"   -- a player's copy: the action trail and one summary line per action, no raw messages
Logcfg.RANK = { off = 0, info = 1, debug = 2 }

local function norm(v)
	if type(v) ~= "string" then return nil end
	v = v:lower():match("^%s*(.-)%s*$")
	return Logcfg.RANK[v] ~= nil and v or nil
end

-- env (string|nil), cfg (string|nil), shipped (bool|nil) -> level, source ("env" | "config" | "default")
function Logcfg.resolve(env, cfg, shipped)
	local e = norm(env)
	if e then return e, "env" end
	local c = norm(cfg)
	if c then return c, "config" end
	return shipped and Logcfg.SHIPPED_LEVEL or Logcfg.DEFAULT_LEVEL, "default"
end

-- true when a line of `line_level` is wanted at `level` ("off" keeps WARN/ERROR only: callers pass "warn")
function Logcfg.allows(level, line_level)
	if line_level == "warn" or line_level == "error" then return true end
	return (Logcfg.RANK[level] or 0) >= (Logcfg.RANK[line_level] or 0)
end

-- ---- redaction -----------------------------------------------------------------------------------------------
-- JSON string members whose value is a credential. The card/shop "key" members are NOT here: they are content keys.
local SECRET_KEYS = { "token", "password", "passwd", "secret", "authToken", "sessionToken", "accessToken", "refreshToken",
	"jwt", "apiKey", "api_key", "authorization", "cookie", "gameKey", "signature", "ticket" }
local CHEAP = { "/overlay#", "oken", "assword", "assw", "ecret", "jwt", "Bearer", "pi_key", "piKey", "uthorization", "ookie", "gameKey", "ignature",
	'"ticket"', '"tickets"' } -- the whole member name: "Golden Ticket" is in ordinary game messages

-- The cheap look that spares an ordinary message the passes below (they cost tens of ms on a big one).
function Logcfg.may_hold_secret(s)
	for _, needle in ipairs(CHEAP) do
		if s:find(needle, 1, true) then return true end
	end
	return false
end

function Logcfg.redact(s)
	if type(s) ~= "string" or not Logcfg.may_hold_secret(s) then return s end
	for _, k in ipairs(SECRET_KEYS) do
		s = s:gsub('("' .. k .. '"%s*:%s*)"([^"]*)"', function(pre, val)
			if val:find("^<redacted") then return nil end
			return pre .. '"<redacted ' .. #val .. ' chars>"'
		end)
	end
	-- a replay's seat tickets ({"tickets":{"HOST":"..","GUEST":".."}}): every string in the object is a credential
	s = s:gsub('("tickets"%s*:%s*)(%b{})', function(pre, obj)
		return pre .. obj:gsub('(:%s*)"([^"]*)"', function(c, val)
			if val:find("^<redacted") then return nil end
			return c .. '"<redacted ' .. #val .. ' chars>"'
		end)
	end)
	-- a stream overlay seat link ("/overlay#<token>", the overlayLink push): the token is the whole credential
	s = s:gsub('/overlay#[^%s"\\]+', "/overlay#<redacted>")
	s = s:gsub("([Bb]earer%s+)([%w%-%._~%+/]+=*)", function(pre, val)
		if val:find("^<redacted") then return nil end
		return pre .. "<redacted " .. #val .. " chars>"
	end)
	return s
end

-- ---- the info-level API summary ------------------------------------------------------------------------------
local function money_of(view) return view and tonumber(view.money) end

local function event_text(ev)
	if type(ev) ~= "table" then return tostring(ev) end
	if ev.kind == "MONEY" then return "money " .. tostring(ev.from) .. "->" .. tostring(ev.to) end
	local t = { tostring(ev.kind or "?") }
	if ev.zone then t[#t + 1] = tostring(ev.zone) end
	if ev.key then t[#t + 1] = tostring(ev.key) end
	return table.concat(t, " ")
end

local function item_text(it)
	if type(it) ~= "table" then return tostring(it) end
	local k = tostring(it.key or it.type or "?")
	if it.name and it.name ~= "" then k = k .. " (" .. tostring(it.name) .. ")" end
	return k
end

-- The timing suffix: rt = the mod's own send-to-reply time, server = the server's own handling time (the reply's
-- serverMicros), net = what is left (the network, plus the frame the reply waited for). rt_ms in milliseconds,
-- server_micros in microseconds; either may be nil. "" when there is no rt; rt only when the server (an old one)
-- did not report. Pure and total: any non-number is "not reported".
function Logcfg.timing(rt_ms, server_micros)
	if type(rt_ms) ~= "number" or rt_ms ~= rt_ms then return "" end
	local rt = math.max(0, rt_ms)
	local out = string.format("rt=%dms", math.floor(rt + 0.5))
	if type(server_micros) ~= "number" or server_micros ~= server_micros or server_micros < 0 then return out end
	local server = server_micros / 1000
	return out .. string.format(" server=%.1fms net=%dms", server, math.floor(math.max(0, rt - server) + 0.5))
end

-- sent: { type = "openPack", seq = 12, index = 0|nil, before = <view before the action>|nil, rt_ms = <send-to-reply ms>|nil }
-- reply: the DECODED update { accepted, rejection, view, events, serverMicros }
-- Returns one line, never nil.
function Logcfg.summary(sent, reply)
	local line = Logcfg.summary_body(sent, reply)
	local t = Logcfg.timing(sent and sent.rt_ms, type(reply) == "table" and reply.serverMicros or nil)
	return t ~= "" and (line .. "  " .. t) or line
end

function Logcfg.summary_body(sent, reply)
	local typ = tostring(sent and sent.type or "?")
	local head = "[API] " .. typ .. (sent and sent.seq and (" #" .. sent.seq) or "")
	if type(reply) ~= "table" then return head .. " -> (no reply)" end
	if reply.accepted == false then
		return head .. " -> REJECTED: " .. tostring(reply.rejection or "no reason")
	end
	local view = reply.view
	local parts = {}
	if typ == "openPack" and type(view) == "table" and type(view.openPack) == "table" then
		local op, names = view.openPack, {}
		for _, it in ipairs(op.items or {}) do names[#names + 1] = item_text(it) end
		parts[#parts + 1] = tostring(op.kind or "?") .. "/" .. tostring(op.size or "?") .. " pack offers "
			.. #names .. " item(s): " .. table.concat(names, ", ")
	elseif typ == "buyShopItem" or typ == "buyAndUse" then
		local before = sent and sent.before
		local idx = sent and sent.index
		local it = type(before) == "table" and type(before.shop) == "table" and idx ~= nil and before.shop[idx + 1] or nil
		if it then parts[#parts + 1] = "bought " .. item_text(it) .. (it.cost and (" for $" .. it.cost) or "") end
	end
	local evs = {}
	if type(reply.events) == "table" then
		for _, ev in ipairs(reply.events) do evs[#evs + 1] = event_text(ev) end
	end
	if typ == "pickPackBySlot" or typ == "buyShopItem" or typ == "buyAndUse" then
		local created = {}
		for _, ev in ipairs(type(reply.events) == "table" and reply.events or {}) do
			if type(ev) == "table" and ev.kind == "CREATED" then created[#created + 1] = tostring(ev.key or "?") .. "@" .. tostring(ev.zone or "?") end
		end
		if typ == "pickPackBySlot" then
			parts[#parts + 1] = (#created > 0) and ("created " .. table.concat(created, ", ")) or "nothing created"
		elseif #created > 0 then
			parts[#parts + 1] = "created " .. table.concat(created, ", ")
		end
	end
	if #evs > 0 and #parts == 0 then parts[#parts + 1] = "events: " .. table.concat(evs, "; ") end
	local m = money_of(view)
	local tail = {}
	if m then tail[#tail + 1] = "money=$" .. m end
	if type(view) == "table" and view.phase then tail[#tail + 1] = "phase=" .. tostring(view.phase) end
	local body = table.concat(parts, "; ")
	local t = table.concat(tail, " ")
	return head .. " -> ok" .. (body ~= "" and (": " .. body) or "") .. (t ~= "" and ("  [" .. t .. "]") or "")
end

-- Pull `"type":"x"`, `"seq":N` and `"index":N` out of a raw "send >> {...}" line without decoding it.
function Logcfg.parse_sent(line)
	local typ = line:match('"type"%s*:%s*"([%w_]+)"')
	if not typ then return nil end
	return { type = typ, seq = tonumber(line:match('"seq"%s*:%s*(%d+)')), index = tonumber(line:match('"index"%s*:%s*(%d+)')) }
end

return Logcfg
