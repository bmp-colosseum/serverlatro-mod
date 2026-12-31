-- Holds the game content the server generated (jokers, decks, stakes, rulesets) in one place.
-- Everything that needs that content reads it here, so there is only one copy. Pure; the loader is handed in.
--
-- Technical notes:
-- Holds the decoded content tables the server generated (jokers, decks, stakes, bundles, differs, ...). Every read the mod makes of
-- them goes through here, so there is no second copy to go stale. Pure: no native globals, no SMODS, no I/O. The boot copy comes from an
-- injected loader (the bootstrap passes the real one, specs pass a fixture).
-- Shape: new({ load_boot = fn, messages = <lib/messages.lua> }) -> store. Every method is a closure (call as store.jokers(), no self).
--   boot()              load the boot copy once (a loader that errors or returns a non-table leaves the store empty); returns it or nil
--   add(hash, decoded)  hold a decoded table under `hash` (does not activate it); false when either argument is not usable
--   activate(hash|nil)  make `hash` the table every accessor reads (nil = the boot copy); false, and nothing changes, if it was never added
--   active_hash()       the hash in force (nil = the boot copy); is_active(hash) = it is `hash`
--   raw()               the table in force (nil when the boot load failed and nothing else is active)
--   jokers() consumables() vouchers() tags() blinds() decks() stakes() bundles()   the rows of the table in force (nil when absent)
--   joker(key)          the ACTIVE row of one joker by key; name_of(key) its display name
--   keep_ours()         joker key -> the reason it keeps our sentence (messages.keep_ours of the table in force)
--   differs(view, ruleset, in_match)   messages.differs over the table in force (the one "which cards differ" lookup)
-- Per-table indexes are cached by the identity of the table in force, so a switch rebuilds them and a repeat read costs a lookup.
--

local FIELDS = { "jokers", "consumables", "vouchers", "tags", "blinds", "decks", "stakes", "bundles" }

local function new(opts)
	opts = opts or {}
	local messages = opts.messages
	local load_boot = opts.load_boot
	local booted, boot_table = false, nil
	local held = {} -- hash -> decoded table
	local active_h = nil
	local idx_for, idx = nil, nil -- the table the cached indexes were built for, and the indexes

	local store = {}

	function store.boot()
		if not booted then
			booted = true
			if type(load_boot) == "function" then
				local ok, t = pcall(load_boot)
				if ok and type(t) == "table" then boot_table = t end
			end
		end
		return boot_table
	end

	function store.add(hash, decoded)
		if type(hash) ~= "string" or hash == "" or type(decoded) ~= "table" then return false end
		held[hash] = decoded
		return true
	end

	function store.activate(hash)
		if hash == nil then
			active_h = nil
			return true
		end
		if held[hash] == nil then return false end
		active_h = hash
		return true
	end

	function store.active_hash() return active_h end
	function store.is_active(hash) return active_h == hash end

	function store.raw()
		if active_h ~= nil then return held[active_h] end
		return store.boot()
	end

	local function indexes()
		local t = store.raw()
		if idx_for ~= t or idx == nil then
			idx_for = t
			idx = { jokers = {}, keep = nil }
			for _, j in ipairs(type(t) == "table" and t.jokers or {}) do
				if type(j) == "table" and j.key ~= nil then idx.jokers[j.key] = j end
			end
		end
		return idx
	end

	for _, field in ipairs(FIELDS) do
		store[field] = function()
			local t = store.raw()
			return type(t) == "table" and t[field] or nil
		end
	end

	function store.joker(key) return indexes().jokers[key] end

	function store.name_of(key)
		local row = indexes().jokers[key]
		return row and row.name or nil
	end

	function store.keep_ours()
		local ix = indexes()
		if ix.keep == nil then ix.keep = messages.keep_ours(store.raw()) end
		return ix.keep
	end

	function store.differs(view, ruleset, in_match)
		return messages.differs(view, ruleset, in_match and true or false, store.raw())
	end

	return store
end

return { new = new }
