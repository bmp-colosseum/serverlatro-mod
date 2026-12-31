-- Display bundle, pure part: checks and names for a display bundle the server delivers (schema, URL, response checks, cache names).
-- Plain data in, plain data out; no I/O, no native globals. The shell (lib/display_cache.lua) injects sha256 and json decode,
-- does the HTTP GET and the file writes; this file only decides.
--
--   validate(decoded)                  -> bundle | nil, code, detail    the v:1 schema; a fresh allowlisted COPY, never the input
--   url_for(base_url, hash)            -> url | nil, code               base comes only from the caller (serveraddr.login_url)
--   accept(status, body, hash, sha256_fn, decode_fn) -> bundle | nil, code, detail
--        order: status (non-200 fails, 3xx named) -> advertised hash shape -> body cap (and empty) -> sha256 -> decode -> validate
--        sha256_fn(body) -> hex string; decode_fn(body) -> value | nil, err. Both must be total (the shell wraps them in pcall);
--        a decode that yields nothing usable is "decode_failed".
--   cache_name(hash) / tmp_name(hash)  -> "<hash>.json" / "<hash>.tmp" | nil
--   stale_hashes(cached, offered)        -> sorted hashes to delete: the cached ones not offered (valid hash names only, so a
--                                         directory listing can never smuggle a path into a delete)
--
-- The bundle is exactly the shape of generated/content.lua plus `v = 1`: the top-level fields and each row's fields below are the keys
-- that file contains (the spec loads it and round-trips it). `name` is a plain display string here; the rule that a name is never passed
-- into SMODS belongs to registration (L7), not to validation. No function, Lua source, `assets` field or any field outside the
-- allowlists passes. Whether a key already exists is NOT decided here (L7 does that); only its shape is.
--

local MAX_BODY = 256 * 1024
local MAX_ROWS = 1000
local MAX_STRING = 2048
local MAX_NUMBER = 1000000
local MAX_CELL = 31
local MAX_DEPTH = 8

local RARITIES = { COMMON = true, UNCOMMON = true, RARE = true, LEGENDARY = true }

-- field kinds
local K = "key"
local S = "str"
local I = "int" -- non-negative integer (cost, reward, order, level)
local BK = "backkey" -- a deck's back: a key with the b_ prefix
local N = "num"
local R = "rarity"
local B = "bool"
local C = "cell"
local Z = "size" -- a joker's pixel_size / display_size: a table with only w and/or h, positive numbers
local RG = "range" -- a joker's static roll range (Misprint): exactly min and max, integers, min <= max

-- Row fields per table: the keys generated/content.lua carries (every table's rows listed there).
local SPECS = {
	jokers = { prefix = "j_", fields = { key = K, name = S, text = S, ax = C, ay = C, sx = C, sy = C, pixel_size = Z, display_size = Z, cost = I, keep = S, rarity = R, mp = B, bp = B, range = RG } },
	consumables = { prefix = "c_", fields = { key = K, name = S, text = S, type = S } },
	vouchers = { prefix = "v_", fields = { key = K, name = S, cost = I } },
	tags = { prefix = "tag_", fields = { key = K, name = S } },
	decks = { prefix = "d_", fields = { key = K, name = S, text = S, order = I, back = BK, drafts = B, stackOf = K, copies = I, compose = I, slotCopies = I, playsOnce = B } },
	stakes = { prefix = "stake_", fields = { key = K, name = S, text = S, level = I, mp = B, noSmallReward = B, scaling = I, eternals = B, perishables = B, rentals = B } },
	blinds = { prefix = "bl_", fields = { key = K, name = S, mult = N, reward = I } },
}
local TABLE_ORDER = { "jokers", "consumables", "vouchers", "tags", "decks", "stakes", "blinds" }
-- Free-shaped pure data (rows of bundles, the differs map): depth / string / number capped, no functions. bundles must be an array.
local DATA_FIELDS = { bundles = "array", differs = "object" }
local TOP_FIELDS = { v = true, jokers = true, consumables = true, vouchers = true, tags = true, decks = true, stakes = true, blinds = true,
	bundles = true, differs = true, differs_default = true }

local function is_hash(h)
	return type(h) == "string" and #h == 64 and h:find("^[0-9a-f]+$") ~= nil
end

local function good_number(x)
	return type(x) == "number" and x == x and x >= -MAX_NUMBER and x <= MAX_NUMBER
end

-- Text only: no control bytes but newline (rules out Lua bytecode, which opens with ESC, and embedded NULs).
local function good_string(s)
	if type(s) ~= "string" or #s > MAX_STRING then return false end
	return s:find("[%z\1-\9\11-\31\127]") == nil
end

local function good_key(k, prefix)
	return type(k) == "string" and #k <= 64 and k:sub(1, #prefix) == prefix and k:find("^[a-z][a-z0-9_]*$") ~= nil
end

local function is_array(t)
	if type(t) ~= "table" then return false end
	local n = 0
	for k in pairs(t) do
		if type(k) ~= "number" or k < 1 or k ~= math.floor(k) then return false end
		n = n + 1
	end
	return n == #t
end

-- Deep copy of free-shaped pure data; nil + detail on a function, a bad string/number, a non-string object key or too much depth.
local function copy_data(v, depth, path)
	local tv = type(v)
	if tv == "string" then
		if good_string(v) then return v end
		return nil, path
	elseif tv == "number" then
		if good_number(v) then return v end
		return nil, path
	elseif tv == "boolean" then
		return v
	elseif tv ~= "table" or depth > MAX_DEPTH then
		return nil, path
	end
	if getmetatable(v) ~= nil then return nil, path end
	local out = {}
	local arr = is_array(v)
	for k, x in pairs(v) do
		if not arr and (type(k) ~= "string" or not good_string(k)) then return nil, path end
		local c, bad = copy_data(x, depth + 1, path .. "." .. tostring(k))
		if c == nil then return nil, bad end
		out[k] = c
	end
	return out
end

local function check_field(kind, v)
	if kind == K or kind == S then return good_string(v) end
	if kind == I then return good_number(v) and v == math.floor(v) and v >= 0 end
	if kind == BK then return good_key(v, "b_") end
	if kind == N then return good_number(v) end
	if kind == C then return good_number(v) and v == math.floor(v) and v >= 0 and v <= MAX_CELL end
	if kind == R then
		if type(v) == "string" then return RARITIES[v] == true end
		return good_number(v) and v == math.floor(v) and v >= 1 and v <= 4
	end
	if kind == B then return type(v) == "boolean" end
	if kind == Z then
		if type(v) ~= "table" or getmetatable(v) ~= nil then return false end
		local n = 0
		for k, x in pairs(v) do
			if (k ~= "w" and k ~= "h") or not good_number(x) or x <= 0 then return false end
			n = n + 1
		end
		return n > 0
	end
	if kind == RG then
		if type(v) ~= "table" or getmetatable(v) ~= nil then return false end
		for k in pairs(v) do if k ~= "min" and k ~= "max" then return false end end
		local lo, hi = v.min, v.max
		return good_number(lo) and good_number(hi) and lo == math.floor(lo) and hi == math.floor(hi) and lo <= hi
	end
	return false
end

local function validate_row(tname, row, path)
	if type(row) ~= "table" or is_array(row) and #row > 0 then return nil, "bad_row", path end
	if getmetatable(row) ~= nil then return nil, "bad_row", path end
	local spec = SPECS[tname]
	local out = {}
	for k, v in pairs(row) do
		local p = path .. "." .. tostring(k)
		local kind = type(k) == "string" and spec.fields[k] or nil
		if not kind then return nil, "unknown_field", p end
		if not check_field(kind, v) then return nil, "bad_value", p end
		out[k] = v
	end
	if out.key == nil then return nil, "missing_key", path end
	if not good_key(out.key, spec.prefix) then return nil, "bad_key", path .. ".key" end
	return out
end

local function validate(decoded)
	if type(decoded) ~= "table" then return nil, "not_object", "root" end
	if getmetatable(decoded) ~= nil then return nil, "not_object", "root" end
	for k in pairs(decoded) do
		if type(k) ~= "string" or not TOP_FIELDS[k] then return nil, "unknown_field", tostring(k) end
	end
	if decoded.v ~= 1 then return nil, "bad_version", tostring(decoded.v) end
	if decoded.differs_default ~= nil and not good_string(decoded.differs_default) then return nil, "bad_value", "differs_default" end
	local out = { v = 1, differs_default = decoded.differs_default }
	local total = 0
	for _, tname in ipairs(TABLE_ORDER) do
		local rows = decoded[tname]
		if rows ~= nil then
			if not is_array(rows) or getmetatable(rows) ~= nil then return nil, "bad_table", tname end
			total = total + #rows
			if total > MAX_ROWS then return nil, "too_many_rows", tname end
			local copy = {}
			for i = 1, #rows do
				local r, code, detail = validate_row(tname, rows[i], tname .. "[" .. i .. "]")
				if not r then return nil, code, detail end
				copy[i] = r
			end
			out[tname] = copy
		end
	end
	for field, shape in pairs(DATA_FIELDS) do
		if decoded[field] ~= nil then
			if type(decoded[field]) ~= "table" or (shape == "array" and not is_array(decoded[field])) then return nil, "bad_table", field end
			local c, bad = copy_data(decoded[field], 1, field)
			if c == nil then return nil, "bad_value", bad end
			out[field] = c
		end
	end
	return out
end

local function url_for(base_url, hash)
	if not is_hash(hash) then return nil, "bad_hash" end
	if type(base_url) ~= "string" or base_url:find("^https?://[^%s/?#]+[^%s?#]*$") == nil then return nil, "bad_base" end
	local base = base_url:gsub("/+$", "")
	return base .. "/content/display?h=" .. hash
end

local function accept(status, body, advertised_hash, sha256_fn, decode_fn)
	if status ~= 200 then
		if type(status) == "number" and status >= 300 and status < 400 then return nil, "redirect", tostring(status) end
		return nil, "bad_status", tostring(status)
	end
	if not is_hash(advertised_hash) then return nil, "bad_hash" end
	if type(body) ~= "string" or #body == 0 then return nil, "empty_body" end
	if #body > MAX_BODY then return nil, "too_large", tostring(#body) end
	local got = sha256_fn(body)
	if type(got) ~= "string" or got:lower() ~= advertised_hash then return nil, "hash_mismatch" end
	local decoded = decode_fn(body)
	if type(decoded) ~= "table" then return nil, "decode_failed" end
	return validate(decoded)
end

local function cache_name(hash)
	if not is_hash(hash) then return nil end
	return hash .. ".json"
end

local function tmp_name(hash)
	if not is_hash(hash) then return nil end
	return hash .. ".tmp"
end

local function stale_hashes(cached, offered)
	local keep = {}
	for _, h in ipairs(offered or {}) do keep[h] = true end
	local seen, animation_steps = {}, {}
	for _, h in ipairs(cached or {}) do
		if is_hash(h) and not keep[h] and not seen[h] then
			seen[h] = true
			animation_steps[#animation_steps + 1] = h
		end
	end
	table.sort(animation_steps)
	return animation_steps
end

return {
	validate = validate, url_for = url_for, accept = accept, cache_name = cache_name, tmp_name = tmp_name, stale_hashes = stale_hashes,
	is_hash = is_hash, MAX_BODY = MAX_BODY, MAX_ROWS = MAX_ROWS,
}
