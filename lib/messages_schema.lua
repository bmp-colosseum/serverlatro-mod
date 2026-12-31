-- Part of lib/messages.lua: checks that a decoded server message matches the format in generated/wire_types.lua, to catch drift. Pure.
--
-- Technical notes:
-- Part of lib/messages.lua: SCHEMA. generated/wire_types.lua parsed into a schema (schema_of) and a decoded value checked against it
-- (validate): the mod's drift detector. Pure. Not loaded on its own: lib/messages.lua runs this installer against the one `messages`
-- table, so callers keep using messages.<name>.

return function(messages)

-- ---- the generated contract, decoded -------------------------------------------------------------------------
-- generated/wire_types.lua is LuaLS annotation text (---@class / ---@field / ---@alias) plus a returned table.
-- schema_of parses the annotation lines of that text (handed in as a string: this module does no file IO) into a
-- schema; validate checks a decoded JSON value against it. The two together are the mod's drift detector: a server
-- that adds, drops or retypes a field shows up as a named path, not as a nil three renderers later.

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- Split `s` on `sep` at angle-bracket depth 0, outside double quotes.
local function split_top(s, sep)
	local out, depth, quote, start = {}, 0, false, 1
	for i = 1, #s do
		local c = s:sub(i, i)
		if c == '"' then
			quote = not quote
		elseif not quote then
			if c == "<" then depth = depth + 1
			elseif c == ">" then depth = depth - 1
			elseif c == sep and depth == 0 then
				out[#out + 1] = trim(s:sub(start, i - 1))
				start = i + 1
			end
		end
	end
	out[#out + 1] = trim(s:sub(start))
	return out
end

-- `integer` is LuaLS's whole number: on this client still a Lua number (a double), checked to have no fraction.
local BASIC_ANIMATIONS = { number = true, integer = true, string = true, boolean = true }
local parse_union

-- One type atom -> {k = "any"|"basic animation"|"lit"|"arr"|"map"|"ref", ...}; "nil" is handled by parse_union.
local function parse_atom(a)
	if a == "any" then return { k = "any" } end
	local lit = a:match('^"(.*)"$')
	if lit then return { k = "lit", v = lit } end
	local inner = a:match("^(.*)%[%]$")
	if inner then return { k = "arr", of = (parse_union(inner)) } end
	local kv = a:match("^table<(.*)>$")
	if kv then return { k = "map", of = (parse_union(split_top(kv, ",")[2] or "any")) } end
	if BASIC_ANIMATIONS[a] then return { k = "basic_animation", n = a } end
	return { k = "ref", n = a }
end

-- "A|B[]|nil" -> atoms {A, arr(B)}, nullable=true, text="A|B[]" (the text without its nil member; "nil" if only nil).
function parse_union(text)
	local atoms, texts, nullable = {}, {}, false
	for _, m in ipairs(split_top(text, "|")) do
		if m == "nil" then
			nullable = true
		elseif m ~= "" then
			atoms[#atoms + 1] = parse_atom(m)
			texts[#texts + 1] = m
		end
	end
	return atoms, nullable, (#texts > 0) and table.concat(texts, "|") or "nil"
end

-- Parse the annotation lines of generated/wire_types.lua text. Returns
--   { classes = { Name = { fields = { wireName = { type, optional, nullable, union } },  -- inherited fields included
--                          parent = "Name"|nil,   -- the envelope of `---@class X : Parent`
--                          extra = <atoms>|nil,   -- the `[string] any` open-ended index, if declared
--                          present = "key"|nil }, -- the `--- present: key` marker of a presence-discriminated member
--     aliases = { Name = { type = "A|B", members = { "A", "B" }, union = <atoms>, nullable = bool } } }
-- `field?` -> optional (the key may be absent); `|nil` -> nullable (JSON null: a decoded null is just a missing key
-- in Lua, so the two only differ for a REQUIRED non-nullable field, which must be present).
function messages.schema_of(text)
	local schema = { classes = {}, aliases = {} }
	local cur, pending_present = nil, nil
	for raw in tostring(text or ""):gmatch("[^\n]+") do
		local line = trim(raw)
		local present = line:match("^%-%-%- present: (%S+)")
		if present then
			pending_present = present
		else
			local cname, parent = line:match("^%-%-%-@class%s+([%w_]+)%s*:?%s*([%w_]*)")
			if cname then
				cur = { fields = {}, present = pending_present, parent = parent ~= "" and parent or nil }
				schema.classes[cname] = cur
				pending_present = nil
			else
				local aname, arest = line:match("^%-%-%-@alias%s+([%w_]+)%s+(.+)$")
				if aname then
					local body = arest:find(" %-%- ") and arest:sub(1, arest:find(" %-%- ") - 1) or arest
					local atoms, nullable, t = parse_union(trim(body))
					local members = {}
					for _, m in ipairs(split_top(t, "|")) do members[#members + 1] = m end
					schema.aliases[aname] = { type = t, members = members, union = atoms, nullable = nullable }
					cur, pending_present = nil, nil
				else
					local fname, frest = line:match("^%-%-%-@field%s+(%S+)%s+(.+)$")
					if fname and cur then
						local body = frest:find(" %-%- ") and frest:sub(1, frest:find(" %-%- ") - 1) or frest
						local atoms, nullable, t = parse_union(trim(body))
						if fname:match("^%[string%]$") then
							cur.extra = atoms
						else
							local optional = fname:sub(-1) == "?"
							if optional then fname = fname:sub(1, -2) end
							cur.fields[fname] = { type = t, optional = optional, nullable = nullable, union = atoms }
						end
					elseif line ~= "" and not line:match("^%-%-%-") then
						cur, pending_present = nil, nil
					end
				end
			end
		end
	end
	-- `---@class X : Parent`: X carries the parent's fields too (its own declaration wins), so a class reads flat.
	local function inherit(cls, depth)
		local up = cls.parent and schema.classes[cls.parent]
		if not up or depth > 8 then return end
		inherit(up, depth + 1)
		for fname, f in pairs(up.fields) do
			if cls.fields[fname] == nil then cls.fields[fname] = f end
		end
		if cls.extra == nil then cls.extra = up.extra end
	end
	for _, cls in pairs(schema.classes) do inherit(cls, 0) end
	return schema
end

-- Expand alias refs so a union becomes a flat candidate list (class refs, literals, basic animations, arrays, maps, any).
local function flatten(atoms, schema, out, depth)
	for _, a in ipairs(atoms) do
		local al = a.k == "ref" and schema.aliases[a.n]
		if al and depth < 16 then
			flatten(al.union, schema, out, depth + 1)
		else
			out[#out + 1] = a
		end
	end
	return out
end

local function describe(a)
	if a.k == "ref" then return a.n elseif a.k == "lit" then return '"' .. a.v .. '"'
	elseif a.k == "basic_animation" then return a.n elseif a.k == "arr" then return "array"
	elseif a.k == "map" then return "map" else return a.k end
end

local check_union

-- Errors (a fresh list of "path: message") for `value` against one candidate atom.
local function try_atom(value, a, path, schema)
	local errs = {}
	local function bad(msg) errs[#errs + 1] = path .. ": " .. msg end
	local tv = type(value)
	if a.k == "any" then
		return errs
	elseif a.k == "basic_animation" then
		if a.n == "integer" then
			if tv ~= "number" then bad("expected integer, got " .. tv)
			elseif value % 1 ~= 0 then bad("expected integer, got a fraction") end
		elseif a.n ~= tv then
			bad("expected " .. a.n .. ", got " .. tv)
		end
	elseif a.k == "lit" then
		if value ~= a.v then bad('expected "' .. a.v .. '", got ' .. (tv == "string" and ('"' .. value .. '"') or tv)) end
	elseif a.k == "arr" then
		if tv ~= "table" then
			bad("expected array, got " .. tv)
		else
			local n = 0
			for _ in pairs(value) do n = n + 1 end
			if n ~= #value then
				bad("expected array, got object")
			else
				for i, e in ipairs(value) do
					check_union(e, flatten(a.of, schema, {}, 0), path .. "[" .. (i - 1) .. "]", errs, schema)
				end
			end
		end
	elseif a.k == "map" then
		if tv ~= "table" then
			bad("expected map, got " .. tv)
		else
			local keys, arraylike = {}, false
			for k in pairs(value) do
				keys[#keys + 1] = k
				if type(k) ~= "string" then arraylike = true end
			end
			if arraylike then
				bad("expected map, got array") -- an empty table passes: rxi decodes [] and {} alike
			else
				table.sort(keys)
				for _, k in ipairs(keys) do
					check_union(value[k], flatten(a.of, schema, {}, 0), path .. "." .. k, errs, schema)
				end
			end
		end
	elseif a.k == "ref" then
		local cls = schema.classes[a.n]
		if not cls then
			bad("unknown type " .. a.n)
		elseif tv ~= "table" then
			bad("expected " .. a.n .. " object, got " .. tv)
		else
			local keys = {}
			for k in pairs(value) do keys[#keys + 1] = k end
			table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
			for _, k in ipairs(keys) do
				local f = type(k) == "string" and cls.fields[k]
				local sub = path .. "." .. tostring(k)
				if f then
					if #f.union == 0 then
						errs[#errs + 1] = sub .. ": must be absent"
					else
						check_union(value[k], flatten(f.union, schema, {}, 0), sub, errs, schema)
					end
				elseif cls.extra then
					check_union(value[k], flatten(cls.extra, schema, {}, 0), sub, errs, schema)
				else
					errs[#errs + 1] = sub .. ": unknown field"
				end
			end
			local names = {}
			for fname in pairs(cls.fields) do names[#names + 1] = fname end
			table.sort(names)
			for _, fname in ipairs(names) do
				local f = cls.fields[fname]
				if value[fname] == nil and not f.optional and not f.nullable then
					errs[#errs + 1] = path .. "." .. fname .. ": missing required field"
				end
			end
		end
	end
	return errs
end

-- Check a present value against a flat candidate list, appending errors to `errs`. A single candidate reports its
-- own errors. Several candidates (a union): any clean match wins; otherwise the candidates are narrowed the way the
-- annotations express a discriminated union -- by the literal `type` tag, then by the `--- present: key` marker --
-- and the closest remaining candidate's errors are reported.
function check_union(value, cands, path, errs, schema)
	if #cands == 0 then
		errs[#errs + 1] = path .. ": must be absent"
		return
	end
	local results = {}
	for i, a in ipairs(cands) do
		results[i] = try_atom(value, a, path, schema)
		if #results[i] == 0 then return end
	end
	local keep = {}
	for i = 1, #cands do keep[i] = i end
	if type(value) == "table" then
		if type(value.type) == "string" then
			local tagged, matched = false, {}
			for _, i in ipairs(keep) do
				local cls = cands[i].k == "ref" and schema.classes[cands[i].n]
				local tf = cls and cls.fields.type
				if tf then
					tagged = true
					for _, t in ipairs(tf.union) do
						if t.k == "lit" and t.v == value.type then matched[#matched + 1] = i; break end
					end
				end
			end
			if tagged then
				if #matched == 0 then
					errs[#errs + 1] = path .. '.type: unexpected type "' .. value.type .. '"'
					return
				end
				keep = matched
			end
		end
		local marked = {}
		for _, i in ipairs(keep) do
			local cls = cands[i].k == "ref" and schema.classes[cands[i].n]
			if cls and cls.present and value[cls.present] ~= nil then marked[#marked + 1] = i end
		end
		if #marked > 0 then keep = marked end
	end
	local best = keep[1]
	for _, i in ipairs(keep) do
		if #results[i] < #results[best] then best = i end
	end
	if #cands > 1 and #keep == #cands and type(value) ~= "table" then
		local names = {}
		for _, a in ipairs(cands) do names[#names + 1] = describe(a) end
		errs[#errs + 1] = path .. ": expected " .. table.concat(names, "|") .. ", got " .. type(value)
		return
	end
	for _, e in ipairs(results[best]) do errs[#errs + 1] = e end
end

-- Validate a decoded value against a class or alias of the schema. Returns ok, errors (a list of strings, each
-- naming the path: "view.jokers[3].liveValues[0].kind: expected string, got number"; array indexes are 0-based like
-- the JSON). STRICT: an unknown field is an error (the server adds fields additively, so a new key is a real drift
-- signal); a required field must be present unless it is `|nil`/`?`; a decoded JSON null is a missing key in Lua.
function messages.validate(value, type_name, schema, path)
	local errs = {}
	local root = path or type_name
	if type(schema) ~= "table" or not (schema.classes[type_name] or schema.aliases[type_name]) then
		return false, { root .. ": unknown type " .. tostring(type_name) }
	end
	if value == nil then
		return false, { root .. ": missing value" }
	end
	check_union(value, flatten({ { k = "ref", n = type_name } }, schema, {}, 0), root, errs, schema)
	return #errs == 0, errs
end

end
