-- Layout and data for the Lab spawn panel (create a joker, card or consumable; set money, hands and so on). Pure.
-- The wiring is lib/ui/lab_spawn_messages.lua.
--
-- Technical notes:
-- The Lab spawn panel's view-model and layout (pure: data + a kit of native constructors in, node tables / plain tables out).
-- The live wiring (overlay, card areas, hotkey, F.action, reply render, export file) is lib/ui/lab_spawn_messages.lua.
-- Nothing here reads a native table or touches G.
--
-- Messages contract (the frozen lab-spawn design, section 1):
--   labSpawn {spawn:{kind,key,edition?,stickers?,card?,force?}}   labSet {set:{ante?,boss?,money?,hands?,discards?,handSize?}}
--   labExport {} -> {scenario:{...}}.   Keys are the ENGINE keys (j_srv_*, c_*, v_*, tag_*, bl_*).
--

local M = {}

-- ---------------------------------------------------------------------------------------------------
-- constants
-- ---------------------------------------------------------------------------------------------------
M.TABS = {
	{ id = "jokers", label = "JOKERS" }, { id = "tarot", label = "TAROT" }, { id = "planet", label = "PLANET" },
	{ id = "spectral", label = "SPECTRAL" }, { id = "cards", label = "CARDS" }, { id = "vouchers", label = "VOUCHERS" },
	{ id = "tags", label = "TAGS" }, { id = "run", label = "RUN" },
}
-- the card-area grid of each paged tab ({ cards in row 1, row 2, ... }): Jokers {5,5,5}, Vouchers {4,4} (the vanilla collection's)
M.GRID = { jokers = { 5, 5, 5 }, tarot = { 5, 5 }, planet = { 5, 5 }, spectral = { 5, 5 }, vouchers = { 4, 4 } }
M.TAG_COLS, M.TAG_ROWS = 4, 4 -- tags are text buttons (a tag's sprite needs a Tag object; a button is enough to pick one)
M.EDITIONS = { "NONE", "FOIL", "HOLOGRAPHIC", "POLYCHROME", "NEGATIVE" }
M.EDITION_LABEL = { NONE = "NO EDITION", FOIL = "FOIL", HOLOGRAPHIC = "HOLO", POLYCHROME = "POLY", NEGATIVE = "NEGATIVE" }
M.RANKS = { "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K", "A" }
M.RANK_NAME = { J = "JACK", Q = "QUEEN", K = "KING", A = "ACE" }
M.SUITS = { "S", "H", "D", "C" }
M.SUIT_NAME = { S = "SPADES", H = "HEARTS", D = "DIAMONDS", C = "CLUBS" }
M.ENHANCEMENTS = { "none", "bonus", "mult", "glass", "steel", "stone", "gold", "wild", "lucky" }
M.SEALS = { "none", "red", "blue", "gold", "purple" }
M.TO = { "hand", "deck" }
-- Run tab fields: label, messages name, range (the server's, D: labSet), the step buttons (largest first)
M.RUN_FIELDS = {
	{ id = "money", label = "MONEY", min = -999, max = 999999, steps = { 100, 10, 1 }, view = "money" },
	{ id = "hands", label = "HANDS", min = 1, max = 99, steps = { 1 }, view = "handsLeft" },
	{ id = "discards", label = "DISCARDS", min = 0, max = 99, steps = { 1 }, view = "discardsLeft" },
	{ id = "handSize", label = "HAND SIZE", min = 1, max = 99, steps = { 1 }, view = "handSize" },
	{ id = "ante", label = "ANTE", min = 1, max = 39, steps = { 1 }, view = "ante" },
}
M.SIZES = { label = 0.34, small = 0.28, button = 0.34 }

-- ---------------------------------------------------------------------------------------------------
-- state
-- ---------------------------------------------------------------------------------------------------
-- The panel's own state (module-private in the caller; the overlay rebuilds from it). The modifier row (edition, stickers, force)
-- lives here, so it persists across clicks, pages and tabs.
function M.new_state()
	return {
		tab = "jokers", page = 1,
		edition = "NONE", eternal = false, perishable = false, rental = false, force = false,
		card = { rank = "K", suit = "H", enhancement = "none", seal = "none", to = "hand" },
		run = { values = {}, touched = {}, boss = nil },
	}
end

-- Toast layering (decision): Balatro draws attention_text boxes (F.popup's toast) BEFORE G.OVERLAY_MENU (game.lua:2823 vs :2859; only
-- debug_tools, online_leaderboard and achievement_notification draw after it), so while the panel is open a popup sits underneath it
-- and is invisible. The panel therefore shows its own toasts as a status line inside the overlay (state.status, drawn above the tab
-- strip); F.popup is used only when no overlay is open. The line stays until the next action.
function M.set_status(state, text, tone)
	state.status = text and { text = (tostring(text):gsub("[^\32-\126]", "")), tone = tone or "info" } or nil
end

-- The next element of `list` after `cur` in direction `dir` (+1 / -1), wrapping. An unknown `cur` starts from the first. Pure.
function M.cycle(list, cur, dir)
	local at = 0
	for i, v in ipairs(list) do if v == cur then at = i; break end end
	local n = #list
	return list[((at - 1 + (dir or 1)) % n) + 1]
end

local function clamp(v, lo, hi)
	if v < lo then return lo end
	if v > hi then return hi end
	return v
end

-- ---------------------------------------------------------------------------------------------------
-- pools and paging
-- ---------------------------------------------------------------------------------------------------
-- The picks of a tab from the generated content ({ key, name }): jokers; consumables by type; vouchers; tags. Order = generated order.
-- The keys the active ruleset's bundle refuses (generated/content.lua `bundles[].unavailable`, written by ModContentCodegen from the
-- same tables LabApply checks: removed, banned, not in the bundle's joker table). `ruleset` = the run's ruleset name (the server's, S.RULESET).
-- Returns { jokers = {key=true}, consumables = ..., vouchers = ..., tags = ..., bosses = ... }; an unknown ruleset or a bundle with no list
-- filters nothing (the server still refuses a banned key with its own message). Pure.
function M.unavailable(content, ruleset)
	local out = { jokers = {}, consumables = {}, vouchers = {}, tags = {}, bosses = {} }
	if type(content) ~= "table" or type(ruleset) ~= "string" then return out end
	for _, b in ipairs(content.bundles or {}) do
		if type(b) == "table" and b.name == ruleset and type(b.unavailable) == "table" then
			for cat, set in pairs(out) do
				for _, k in ipairs(b.unavailable[cat] or {}) do set[k] = true end
			end
			break
		end
	end
	return out
end

-- The picks of a tab ({ key, name }); the ruleset's unavailable keys are left out. Pure.
local CONSUMABLE_TYPE = { tarot = "TAROT", planet = "PLANET", spectral = "SPECTRAL" }
function M.pool(content, tab, ruleset)
	local out = {}
	if type(content) ~= "table" then return out end
	local src, cat
	if tab == "jokers" then src, cat = content.jokers, "jokers"
	elseif CONSUMABLE_TYPE[tab] then src, cat = content.consumables, "consumables"
	elseif tab == "vouchers" then src, cat = content.vouchers, "vouchers"
	elseif tab == "tags" then src, cat = content.tags, "tags" end
	local gone = cat and M.unavailable(content, ruleset)[cat] or {}
	for _, it in ipairs(src or {}) do
		if type(it) == "table" and type(it.key) == "string" and not gone[it.key]
			and (not CONSUMABLE_TYPE[tab] or it.type == CONSUMABLE_TYPE[tab]) then
			out[#out + 1] = { key = it.key, name = it.name or it.key }
		end
	end
	return out
end

-- Cards per page of a tab: the grid's capacity (card tabs) or the tag button grid.
function M.per_page(tab)
	local g = M.GRID[tab]
	if g then
		local n = 0
		for _, c in ipairs(g) do n = n + c end
		return n
	end
	if tab == "tags" then return M.TAG_COLS * M.TAG_ROWS end
	return 1
end

-- One page of a list: items, the page actually shown (clamped to 1..pages) and the page count (>= 1). Pure.
function M.page_of(list, page, per)
	local n = #list
	local pages = math.max(1, math.ceil(n / per))
	page = math.max(1, math.min(tonumber(page) or 1, pages))
	local items = {}
	for i = (page - 1) * per + 1, math.min(n, page * per) do items[#items + 1] = list[i] end
	return items, page, pages
end

-- Split a page's items into the grid's rows ({ {a,b,c,d,e}, {...}, ... }). Pure.
function M.rows_of(items, widths)
	local rows, at = {}, 0
	for r, w in ipairs(widths) do
		local row = {}
		for _ = 1, w do
			at = at + 1
			if items[at] then row[#row + 1] = items[at] end
		end
		if #row > 0 then rows[r] = row end
	end
	return rows
end

-- ---------------------------------------------------------------------------------------------------
-- the Run tab
-- ---------------------------------------------------------------------------------------------------
local function field_of(id)
	for _, f in ipairs(M.RUN_FIELDS) do if f.id == id then return f end end
	return nil
end

-- The boss blind of the run, from the server's view: `bossKey` is set only while the boss blind is selected/active (null at Small/Big),
-- the coming boss is the select screen's boss row (blindSelect.boss.bossKey; absent for a PvP head-to-head). nil when neither is set. Pure.
function M.current_boss(view)
	if type(view) ~= "table" then return nil end
	if type(view.bossKey) == "string" and view.bossKey ~= "" then return view.bossKey end
	local row = type(view.blindSelect) == "table" and view.blindSelect.boss or nil
	if type(row) == "table" and type(row.bossKey) == "string" and row.bossKey ~= "" then return row.bossKey end
	return nil
end

-- Start (or restart) the Run tab's numbers from the server's view (the reply's, S.VIEW): nothing is touched yet. Pure (mutates state).
function M.seed_run(state, view)
	local r = state.run
	r.values, r.touched, r.boss = {}, {}, nil
	r.current_boss = M.current_boss(view)
	for _, f in ipairs(M.RUN_FIELDS) do
		local v = type(view) == "table" and tonumber(view[f.view]) or nil
		r.values[f.id] = v
	end
end

-- Step a Run field by `by` (a signed int), clamped to the server's range; marks it touched. A field with no starting value (the
-- view did not carry it) starts from the range's low end. Pure (mutates state).
function M.step_run(state, id, by)
	local f = field_of(id)
	if not f then return false end
	local r = state.run
	local cur = r.values[id]
	if cur == nil then cur = f.min end
	r.values[id] = clamp(cur + by, f.min, f.max)
	r.touched[id] = true
	return true
end

-- The boss choices: nil (keep) then every generated blind key in order.
function M.boss_cycle(content, ruleset)
	local out = { false } -- false = KEEP (a nil would not survive the list)
	local gone = M.unavailable(content, ruleset).bosses
	for _, b in ipairs(type(content) == "table" and content.blinds or {}) do
		if type(b) == "table" and type(b.key) == "string" and not gone[b.key] then out[#out + 1] = b.key end
	end
	return out
end

local function blind_name(content, key)
	for _, b in ipairs(type(content) == "table" and content.blinds or {}) do
		if b.key == key then return M.ascii_upper(b.name or key) end
	end
	return M.ascii_upper(key)
end

-- The boss row's text: the chosen boss, or KEEP (the current upcoming boss, from the view's bossKey, when known).
function M.boss_label(content, key, current)
	if key then return blind_name(content, key) end
	if current then return "KEEP (" .. blind_name(content, current) .. ")" end
	return "KEEP"
end

-- Step the boss choice; marks it touched (a boss other than KEEP is the only thing sent). Pure (mutates state).
function M.step_boss(state, content, dir, ruleset)
	local list = M.boss_cycle(content, ruleset)
	local cur = state.run.boss or false
	local nxt = M.cycle(list, cur, dir)
	state.run.boss = nxt or nil
	state.run.touched.boss = nxt and true or nil
end

-- ---------------------------------------------------------------------------------------------------
-- text
-- ---------------------------------------------------------------------------------------------------
-- Uppercase, ASCII only (the game font has no other glyphs). Pure.
function M.ascii_upper(s)
	s = tostring(s or ""):gsub("[^\32-\126]", "")
	return s:upper()
end

-- The one-line description of the card the Cards tab is set to ("K OF HEARTS, STEEL, GOLD SEAL, POLY"). Pure.
function M.card_name(state)
	local c, parts = state.card, {}
	parts[1] = (M.RANK_NAME[c.rank] or c.rank) .. " OF " .. (M.SUIT_NAME[c.suit] or c.suit)
	if c.enhancement ~= "none" then parts[#parts + 1] = c.enhancement:upper() end
	if c.seal ~= "none" then parts[#parts + 1] = c.seal:upper() .. " SEAL" end
	if state.edition ~= "NONE" then parts[#parts + 1] = M.EDITION_LABEL[state.edition] end
	return table.concat(parts, ", ")
end

function M.toast_spawned(name) return "SPAWNED " .. M.ascii_upper(name) end

-- The line a refused action shows: the server's own message, verbatim (it is already English), else the closed key, else a default. Pure.
function M.refusal_text(r, why)
	if type(r) == "table" and type(r.message) == "string" and r.message ~= "" then return r.message end
	local key = type(r) == "table" and type(r.reason) == "table" and r.reason.key
	if type(key) == "string" and key ~= "" then return "LAB REFUSED: " .. M.ascii_upper(key) end
	return M.ascii_upper(why or "LAB REQUEST FAILED")
end

-- ---------------------------------------------------------------------------------------------------
-- payloads (plain JSON text; the caller wraps them as the action's extra fragment)
-- ---------------------------------------------------------------------------------------------------
local ESC = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
local function jstr(s) return '"' .. tostring(s):gsub('[%c"\\]', function(c) return ESC[c] or string.format("\\u%04x", c:byte()) end) .. '"' end

-- The spawn object of one pick. `kind` = "joker" | "consumable" | "voucher" | "tag" with its `key`, or "card" (the Cards tab's
-- state: key ignored). Optional fields appear only when set, so a plain spawn is the short form. Pure.
-- The keys SPAWN ALL sends: every item of the tab's pool (all pages, minus what the ruleset removes), in the pool's order. Pure.
function M.pool_keys(content, tab, ruleset)
	local keys = {}
	for i, it in ipairs(M.pool(content, tab, ruleset)) do keys[i] = it.key end
	return keys
end

-- With `keys` (a list; SPAWN ALL) the object carries "keys":[..] in place of "key": one request spawns them all with these same toggles.
function M.spawn_json(state, kind, key, keys)
	local f = { '"kind":' .. jstr(kind) }
	if kind == "card" then
		local c = state.card
		local card = { '"rank":' .. jstr(c.rank), '"suit":' .. jstr(c.suit) }
		if c.enhancement ~= "none" then card[#card + 1] = '"enhancement":' .. jstr(c.enhancement) end
		if c.seal ~= "none" then card[#card + 1] = '"seal":' .. jstr(c.seal) end
		card[#card + 1] = '"to":' .. jstr(c.to)
		f[#f + 1] = '"card":{' .. table.concat(card, ",") .. "}"
		if state.edition ~= "NONE" then f[#f + 1] = '"edition":' .. jstr(state.edition) end
	else
		if keys then
			local q = {}
			for i, k in ipairs(keys) do q[i] = jstr(k) end
			f[#f + 1] = '"keys":[' .. table.concat(q, ",") .. "]"
		else
			f[#f + 1] = '"key":' .. jstr(key)
		end
		if (kind == "joker" or kind == "consumable") and state.edition ~= "NONE" then
			f[#f + 1] = '"edition":' .. jstr(state.edition)
		end
		if kind == "joker" then
			local st = {}
			if state.eternal then st[#st + 1] = '"eternal":true' end
			if state.perishable then st[#st + 1] = '"perishable":true' end
			if state.rental then st[#st + 1] = '"rental":true' end
			if #st > 0 then f[#f + 1] = '"stickers":{' .. table.concat(st, ",") .. "}" end
		end
		if (kind == "joker" or kind == "consumable") and state.force then f[#f + 1] = '"force":true' end
	end
	return "{" .. table.concat(f, ",") .. "}"
end

-- The tab a pick belongs to -> the messages kind.
function M.kind_of_tab(tab)
	if tab == "jokers" then return "joker" end
	if tab == "tarot" or tab == "planet" or tab == "spectral" then return "consumable" end
	if tab == "vouchers" then return "voucher" end
	if tab == "tags" then return "tag" end
	if tab == "cards" then return "card" end
	return nil
end

-- ---------------------------------------------------------------------------------------------------
-- the native Collection: a click on a Collection card during a Lab run is a pick
-- ---------------------------------------------------------------------------------------------------
-- What the player clicked, as plain data (`desc`, made by the caller from the clicked node): { tag = <tag key> } for a tag of the Tags
-- page, else { set = <the center's set>, key = <the NATIVE center key>, seal = <the card's seal or nil> }.
-- The native Collection lists the game's own centers (j_joker, c_heirophant, v_overstock_norm), the messages speaks ENGINE keys
-- (j_srv_joker, c_hierophant, v_overstock): `native_key` (messages.native_key, injected) maps engine -> native, and every joker's engine
-- key is j_srv_<vanilla key>. A center the generated content does not carry is not a pick (nil): the card keeps its vanilla click.
M.COLLECT_ENHANCEMENT = { m_bonus = "bonus", m_mult = "mult", m_glass = "glass", m_steel = "steel", m_stone = "stone", m_gold = "gold",
	m_wild = "wild", m_lucky = "lucky" }
M.COLLECT_EDITION = { e_base = "NONE", e_foil = "FOIL", e_holo = "HOLOGRAPHIC", e_polychrome = "POLYCHROME", e_negative = "NEGATIVE" }
M.COLLECT_SEAL = { Red = "red", Blue = "blue", Gold = "gold", Purple = "purple" }
local COLLECT_CONSUMABLE = { Tarot = "TAROT", Planet = "PLANET", Spectral = "SPECTRAL" }

local function content_item(list, want, native_key, typ)
	if type(want) ~= "string" then return nil end
	for _, it in ipairs(type(list) == "table" and list or {}) do
		if type(it) == "table" and type(it.key) == "string" and (typ == nil or it.type == typ)
			and (it.key == want or (native_key and native_key(it.key) == want)) then
			return it
		end
	end
	return nil
end

-- The pick of a clicked Collection node, or nil when it is not one. Pure.
--   { kind = "joker" | "consumable" | "voucher" | "tag", key = <engine key>, name }   -> labSpawn of that key
--   { kind = "card", enhancement = <id> | seal = <id>, name }                         -> labSpawn of the Cards tab's card with it
--   { kind = "edition", edition = <EDITION> }                                         -> sets the edition every later spawn carries (no action)
function M.collection_pick(content, desc, native_key)
	if type(content) ~= "table" or type(desc) ~= "table" then return nil end
	local function named(kind, it) return it and { kind = kind, key = it.key, name = it.name or it.key } or nil end
	if desc.tag ~= nil then return named("tag", content_item(content.tags, desc.tag, native_key)) end
	local set, key = desc.set, desc.key
	if M.COLLECT_SEAL[desc.seal or ""] then
		local seal = M.COLLECT_SEAL[desc.seal]
		return { kind = "card", seal = seal, name = seal:upper() .. " SEAL" }
	end
	if type(key) ~= "string" then return nil end
	if set == "Joker" then
		return named("joker", content_item(content.jokers, key, native_key)
			or content_item(content.jokers, "j_srv_" .. key:gsub("^j_", "", 1), native_key))
	elseif COLLECT_CONSUMABLE[set] then
		return named("consumable", content_item(content.consumables, key, native_key, COLLECT_CONSUMABLE[set]))
	elseif set == "Voucher" then
		return named("voucher", content_item(content.vouchers, key, native_key))
	elseif set == "Enhanced" and M.COLLECT_ENHANCEMENT[key] then
		return { kind = "card", enhancement = M.COLLECT_ENHANCEMENT[key], name = M.COLLECT_ENHANCEMENT[key]:upper() }
	elseif set == "Edition" and M.COLLECT_EDITION[key] then
		return { kind = "edition", edition = M.COLLECT_EDITION[key] }
	end
	return nil
end

-- The state a Collection pick's payload is built from (spawn_json): the panel's own state (so its edition / stickers / FORCE / rank /
-- suit / hand-or-deck choices apply to a Collection click too), with the clicked enhancement or seal on the card. The panel's state is
-- not changed. Pure.
function M.collection_state(state, pick)
	if type(pick) ~= "table" or pick.kind ~= "card" then return state end
	local card = {}
	for k, v in pairs(state.card) do card[k] = v end
	if pick.enhancement then card.enhancement = pick.enhancement end
	if pick.seal then card.seal = pick.seal end
	local out = {}
	for k, v in pairs(state) do out[k] = v end
	out.card = card
	return out
end

function M.toast_edition(edition) return "NEXT SPAWNS: " .. (M.EDITION_LABEL[edition] or M.ascii_upper(edition)) end

-- The toast shown OVER another overlay (the native Collection): a dark rounded plate with one line. The caller draws it as an ALERT
-- instance (drawn after G.OVERLAY_MENU, game.lua:2876; an attention_text popup draws under the overlay). Pure.
function M.toast_box(kit, text, tone)
	local colour = tone == "good" and kit.C.GREEN or tone == "bad" and kit.C.ORANGE or kit.C.WHITE
	return { n = kit.UIT.ROOT, config = { align = "cm", colour = kit.C.CLEAR }, nodes = {
		{ n = kit.UIT.R, config = { align = "cm", padding = 0.12, r = 0.1, colour = kit.C.BLACK, emboss = 0.05 }, nodes = {
			{ n = kit.UIT.T, config = { text = (tostring(text):gsub("[^ -~]", "")), scale = 0.4, colour = colour, shadow = true } },
		} },
	} }
end

-- The set object of the Run tab: every touched field, in a fixed order; nil when nothing is touched. Pure.
function M.set_json(state)
	local r, f = state.run, {}
	for _, fld in ipairs({ { "ante", "ante" }, { "boss", "boss" }, { "money", "money" }, { "hands", "hands" },
		{ "discards", "discards" }, { "handSize", "handSize" } }) do
		local id = fld[1]
		if r.touched[id] then
			if id == "boss" then
				if r.boss then f[#f + 1] = '"boss":' .. jstr(r.boss) end
			elseif r.values[id] ~= nil then
				f[#f + 1] = '"' .. id .. '":' .. string.format("%d", r.values[id])
			end
		end
	end
	if #f == 0 then return nil end
	return "{" .. table.concat(f, ",") .. "}"
end

-- ---------------------------------------------------------------------------------------------------
-- the reply
-- ---------------------------------------------------------------------------------------------------
-- The CREATE entries of a reply's steps that name a target, in stream order (the generic create op's input), and their uids.
function M.create_entries(server_steps)
	local entries, uids = {}, {}
	for _, e in ipairs(type(server_steps) == "table" and server_steps or {}) do
		if type(e) == "table" and e.kind == "CREATE" and e.targetUid ~= nil and e.targetKey ~= nil then
			entries[#entries + 1] = e
			uids[#uids + 1] = e.targetUid
		end
	end
	return entries, uids
end

-- ---------------------------------------------------------------------------------------------------
-- export
-- ---------------------------------------------------------------------------------------------------
local TOP_ORDER = { "seed", "stake", "ante", "blind", "money", "handsLeft", "discardsLeft", "hand", "deck", "deckOrder", "jokers",
	"consumables", "vouchers", "tags" }

local function is_array(t)
	if next(t) == nil then return true end
	local n = 0
	for k in pairs(t) do
		if type(k) ~= "number" then return false end
		n = n + 1
	end
	return n == #t
end

local function pretty(v, indent, key, out)
	local t = type(v)
	if t == "table" then
		local pad = string.rep("  ", indent + 1)
		if is_array(v) and not (next(v) == nil and key == "state") then
			if #v == 0 then out[#out + 1] = "[]"; return end
			local scalar = true
			for _, x in ipairs(v) do if type(x) == "table" then scalar = false; break end end
			if scalar then
				local parts = {}
				for _, x in ipairs(v) do local o = {}; pretty(x, indent, nil, o); parts[#parts + 1] = table.concat(o) end
				out[#out + 1] = "[" .. table.concat(parts, ", ") .. "]"
				return
			end
			out[#out + 1] = "[\n"
			for i, x in ipairs(v) do
				out[#out + 1] = pad
				pretty(x, indent + 1, nil, out)
				out[#out + 1] = (i < #v) and ",\n" or "\n"
			end
			out[#out + 1] = string.rep("  ", indent) .. "]"
		else
			local keys, seen = {}, {}
			if indent == 0 then
				for _, k in ipairs(TOP_ORDER) do if v[k] ~= nil then keys[#keys + 1] = k; seen[k] = true end end
			end
			local rest = {}
			for k in pairs(v) do if not seen[k] then rest[#rest + 1] = tostring(k) end end
			table.sort(rest)
			for _, k in ipairs(rest) do keys[#keys + 1] = k end
			if #keys == 0 then out[#out + 1] = "{}"; return end
			out[#out + 1] = "{\n"
			for i, k in ipairs(keys) do
				out[#out + 1] = pad .. jstr(k) .. ": "
				pretty(v[k], indent + 1, k, out)
				out[#out + 1] = (i < #keys) and ",\n" or "\n"
			end
			out[#out + 1] = string.rep("  ", indent) .. "}"
		end
	elseif t == "string" then out[#out + 1] = jstr(v)
	elseif t == "boolean" then out[#out + 1] = v and "true" or "false"
	elseif t == "number" then
		out[#out + 1] = (v == math.floor(v) and math.abs(v) < 1e15) and string.format("%d", v) or string.format("%.14g", v)
	else out[#out + 1] = "null" end
end

-- A decoded scenario table as readable JSON (top-level fields in the scenario's own order, the rest sorted; an empty `state` stays
-- an object). Pure.
function M.pretty_json(v)
	local out = {}
	pretty(v, 0, nil, out)
	return table.concat(out) .. "\n"
end

-- The export file's path inside the love save directory: lab/<YYYYMMDD-HHMMSS>.json. `stamp` = the formatted time (injected). Pure.
function M.export_path(stamp) return "lab/" .. tostring(stamp) .. ".json" end

-- ---------------------------------------------------------------------------------------------------
-- the view
-- ---------------------------------------------------------------------------------------------------
-- What the panel shows now: the tab strip, and for a paged tab the page of picks split into the grid's rows. Pure.
function M.view(content, state, ruleset)
	local tabs = {}
	for _, t in ipairs(M.TABS) do tabs[#tabs + 1] = { id = t.id, label = t.label, chosen = t.id == state.tab } end
	local v = { tab = state.tab, tabs = tabs, page = 1, pages = 1, items = {}, rows = {}, paged = false }
	local grid = M.GRID[state.tab]
	if grid or state.tab == "tags" then
		local items, page, pages = M.page_of(M.pool(content, state.tab, ruleset), state.page, M.per_page(state.tab))
		v.items, v.page, v.pages, v.paged = items, page, pages, true
		v.rows = M.rows_of(items, grid or { M.TAG_COLS, M.TAG_COLS, M.TAG_COLS, M.TAG_COLS })
		v.show_spawn_all = #items > 0 -- every paged tab lists spawnable items; the button makes all of them (all pages) in one request
	end
	v.show_edition = state.tab == "jokers" or state.tab == "tarot" or state.tab == "planet" or state.tab == "spectral"
		or state.tab == "cards"
	v.show_stickers = state.tab == "jokers"
	v.show_force = state.tab == "jokers" or CONSUMABLE_TYPE[state.tab] ~= nil
	return v
end

-- ---------------------------------------------------------------------------------------------------
-- nodes
-- ---------------------------------------------------------------------------------------------------
-- row / col / text are the Lab views' shared primitives (lib/ui/lab_nodes.lua); 0.04 is this view's default row / column padding.
local function load_pure(path)
	local sm = rawget(_G, "SMODS")
	if type(sm) == "table" and sm.load_file then return assert(sm.load_file(path, "serverlatro"))() end
	return assert(loadfile(path))()
end
local row, col, text = load_pure("lib/ui/lab_nodes.lua").with(0.04)

-- One button: its action travels in ref_table (the single G.FUNCS dispatcher reads it), the label is plain ASCII.
local function btn(kit, label, act, colour, minw, minh, scale)
	return kit.button({ label = { label }, button = "slatro_ls", ref_table = act, colour = colour, minw = minw or 1.4,
		minh = minh or 0.5, scale = scale or M.SIZES.button, col = true })
end

local function tab_strip(kit, view)
	local nodes = {}
	for _, t in ipairs(view.tabs) do
		nodes[#nodes + 1] = btn(kit, t.label, { act = "tab", id = t.id }, t.chosen and kit.C.RED or kit.C.L_BLACK, 1.2, 0.5, 0.3)
	end
	return row(kit, nodes, 0.03)
end

local function toggle(kit, label, on, id)
	return btn(kit, label, { act = "toggle", id = id }, on and kit.C.GREEN or kit.C.GREY, 1.45, 0.45, 0.3)
end

local function modifier_row(kit, state, view)
	local nodes = {}
	if view.show_edition then
		-- a left arrow steps back, the chip steps forward (vanilla's option cycle has both arrows; a UIBox button has no right-click)
		nodes[#nodes + 1] = btn(kit, "<", { act = "edition", dir = -1 }, kit.C.BLUE, 0.6, 0.45, 0.3)
		nodes[#nodes + 1] = btn(kit, M.EDITION_LABEL[state.edition], { act = "edition", dir = 1 },
			state.edition == "NONE" and kit.C.L_BLACK or kit.C.PURPLE, 1.9, 0.45, 0.3)
	end
	if view.show_stickers then
		nodes[#nodes + 1] = toggle(kit, "ETERNAL", state.eternal, "eternal")
		nodes[#nodes + 1] = toggle(kit, "PERISHABLE", state.perishable, "perishable")
		nodes[#nodes + 1] = toggle(kit, "RENTAL", state.rental, "rental")
	end
	if view.show_force then nodes[#nodes + 1] = toggle(kit, "FORCE", state.force, "force") end
	if #nodes == 0 then return nil end
	return row(kit, nodes, 0.04)
end

local function pager(kit, view)
	if not view.paged then return nil end
	return row(kit, {
		view.page > 1 and btn(kit, "PREV", { act = "page", dir = -1 }, kit.C.BLUE, 1.4, 0.45, 0.3)
			or { n = kit.UIT.B, config = { w = 1.4, h = 0.45 } },
		col(kit, { text(kit, "PAGE " .. view.page .. " OF " .. view.pages, M.SIZES.small) }, 0.05, { minw = 2.2 }),
		view.page < view.pages and btn(kit, "NEXT", { act = "page", dir = 1 }, kit.C.BLUE, 1.4, 0.45, 0.3)
			or { n = kit.UIT.B, config = { w = 1.4, h = 0.45 } },
	}, 0.04)
end

local function value_row(kit, label, shown, minus, plus)
	local nodes = { col(kit, { text(kit, label, M.SIZES.label) }, 0.04, { minw = 2.3, align = "cl" }) }
	for _, m in ipairs(minus) do nodes[#nodes + 1] = btn(kit, m.label, m.act, kit.C.BLUE, 0.85, 0.45, 0.3) end
	nodes[#nodes + 1] = col(kit, { text(kit, shown, M.SIZES.label, kit.C.GOLD) }, 0.04, { minw = 1.9 })
	for _, p in ipairs(plus) do nodes[#nodes + 1] = btn(kit, p.label, p.act, kit.C.BLUE, 0.85, 0.45, 0.3) end
	return row(kit, nodes, 0.03)
end

-- A `- value +` row that cycles a list (the Cards tab): the arrows send a cycle action.
local function cycle_row(kit, label, field, shown)
	return value_row(kit, label, shown,
		{ { label = "<", act = { act = "card", field = field, dir = -1 } } },
		{ { label = ">", act = { act = "card", field = field, dir = 1 } } })
end

local function cards_body(kit, state)
	local c = state.card
	return {
		row(kit, { text(kit, M.card_name(state), M.SIZES.label, kit.C.GOLD) }, 0.06),
		cycle_row(kit, "RANK", "rank", c.rank),
		cycle_row(kit, "SUIT", "suit", M.SUIT_NAME[c.suit] or c.suit),
		cycle_row(kit, "ENHANCEMENT", "enhancement", c.enhancement:upper()),
		cycle_row(kit, "SEAL", "seal", c.seal:upper()),
		cycle_row(kit, "TO", "to", c.to:upper()),
		row(kit, { btn(kit, "SPAWN", { act = "spawn_card" }, kit.C.GREEN, 3.0, 0.6, 0.4) }, 0.08),
	}
end

local function run_body(kit, state, content)
	local nodes = {}
	for _, f in ipairs(M.RUN_FIELDS) do
		local minus, plus = {}, {}
		for _, s in ipairs(f.steps) do minus[#minus + 1] = { label = "-" .. s, act = { act = "run", id = f.id, by = -s } } end
		for i = #f.steps, 1, -1 do local s = f.steps[i]; plus[#plus + 1] = { label = "+" .. s, act = { act = "run", id = f.id, by = s } } end
		local v = state.run.values[f.id]
		nodes[#nodes + 1] = value_row(kit, f.label, v ~= nil and tostring(v) or "-", minus, plus)
	end
	nodes[#nodes + 1] = value_row(kit, "BOSS", M.boss_label(content, state.run.boss, state.run.current_boss),
		{ { label = "<", act = { act = "boss", dir = -1 } } }, { { label = ">", act = { act = "boss", dir = 1 } } })
	nodes[#nodes + 1] = row(kit, {
		btn(kit, "APPLY", { act = "apply" }, kit.C.GREEN, 2.6, 0.6, 0.4),
		btn(kit, "EXPORT", { act = "export" }, kit.C.ORANGE, 2.6, 0.6, 0.4),
	}, 0.08)
	return nodes
end

local function tags_body(kit, view)
	local body = {}
	for _, r in ipairs(view.rows) do
		local line = {}
		for _, it in ipairs(r) do
			line[#line + 1] = btn(kit, M.ascii_upper(it.name):sub(1, 14), { act = "spawn", kind = "tag", key = it.key, name = it.name },
				kit.C.BLUE, 2.1, 0.55, 0.3)
		end
		body[#body + 1] = row(kit, line, 0.04)
	end
	if #body == 0 then body[1] = row(kit, { text(kit, "NOTHING HERE", M.SIZES.label, kit.C.UI.TEXT_INACTIVE) }, 0.1) end
	return body
end

-- Picks whose native center is missing (the caller's `view.missing`: { { key, name }, ... }) become text buttons under the grid,
-- so every pool item stays pickable ("spawn anything"). Five per line.
local function missing_rows(kit, view)
	local out, line = {}, {}
	local kind = M.kind_of_tab(view.tab)
	for _, it in ipairs(view.missing or {}) do
		line[#line + 1] = btn(kit, M.ascii_upper(it.name):sub(1, 12), { act = "spawn", kind = kind, key = it.key, name = it.name },
			kit.C.BLUE, 1.9, 0.45, 0.26)
		if #line == 5 then out[#out + 1] = row(kit, line, 0.02); line = {} end
	end
	if #line > 0 then out[#out + 1] = row(kit, line, 0.02) end
	return out
end

-- The panel's status line (a toast while the overlay is open), nil when there is none. Pure.
function M.status_node(kit, state)
	local s = state.status
	if not s then return nil end
	local colour = s.tone == "good" and kit.C.GREEN or s.tone == "bad" and kit.C.ORANGE or kit.C.WHITE
	return row(kit, { text(kit, s.text, M.SIZES.label, colour) }, 0.03)
end

-- The overlay body: status line, tab strip, modifier row, the tab's body, the pager. `areas` = the card areas (one per grid row, made by the
-- caller) for a card tab; `content` = the generated content (the boss names). Pure.
function M.menu_content(kit, view, state, areas, content)
	local rows = {}
	local status = M.status_node(kit, state)
	if status then rows[#rows + 1] = status end
	rows[#rows + 1] = tab_strip(kit, view)
	local mod = modifier_row(kit, state, view)
	if mod then rows[#rows + 1] = mod end
	if view.show_spawn_all then
		rows[#rows + 1] = row(kit, { btn(kit, "SPAWN ALL", { act = "spawn_all" }, kit.C.GREEN, 2.2, 0.45, 0.3) }, 0.03)
	end
	if M.GRID[view.tab] then
		local lines = {}
		for i, a in ipairs(areas or {}) do
			lines[#lines + 1] = row(kit, { { n = kit.UIT.O, config = { object = a } } }, 0.04, { no_fill = true })
			lines[i].config.id = "slatro_ls_row_" .. i
		end
		if #lines == 0 then lines[1] = row(kit, { text(kit, "NOTHING HERE", M.SIZES.label, kit.C.UI.TEXT_INACTIVE) }, 0.1) end
		rows[#rows + 1] = row(kit, { col(kit, lines, 0.04, { r = 0.1, colour = kit.C.BLACK, emboss = 0.05, padding = 0.06 }) }, 0.02)
		for _, r in ipairs(missing_rows(kit, view)) do rows[#rows + 1] = r end
	elseif view.tab == "tags" then
		rows[#rows + 1] = row(kit, { col(kit, tags_body(kit, view), 0.04, { r = 0.1, colour = kit.C.BLACK, emboss = 0.05, padding = 0.08 }) }, 0.02)
	elseif view.tab == "cards" then
		rows[#rows + 1] = row(kit, { col(kit, cards_body(kit, state), 0.03, { r = 0.1, colour = kit.C.BLACK, emboss = 0.05, padding = 0.1 }) }, 0.02)
	elseif view.tab == "run" then
		rows[#rows + 1] = row(kit, { col(kit, run_body(kit, state, content), 0.03, { r = 0.1, colour = kit.C.BLACK, emboss = 0.05, padding = 0.1 }) }, 0.02)
	end
	local pg = pager(kit, view)
	if pg then rows[#rows + 1] = pg end
	return { col(kit, rows, 0) }
end

-- The LAB button of the run HUD (a short purple button; the panel opens from it and from Ctrl+L). Pure.
function M.hud_button(kit)
	return { n = kit.UIT.ROOT, config = { align = "cm", colour = kit.C.CLEAR }, nodes = {
		kit.button({ id = "slatro_ls_open", label = { "LAB" }, button = "slatro_ls_open", colour = kit.C.PURPLE,
			minw = 1.1, minh = 0.5, scale = 0.35, col = true }),
	} }
end

return M
