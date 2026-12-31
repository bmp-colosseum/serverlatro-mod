-- Part of lib/messages.lua: card description text helpers (line splitting, loc entries, our text versus the real game's text). Pure.
--
-- Technical notes:
-- Part of lib/messages.lua: TEXT. The description and loc-text helpers: the one line splitter and loc entry builder, the round-target
-- jokers' value line, our text vs the real game's text (keep_ours, differs, vanilla_looks_like, vanilla_render). Pure. Not loaded on its
-- own: lib/messages.lua runs this installer against the one `messages` table, so callers keep using messages.<name>.

return function(messages)

-- The generated text is the wrapped, tagged lines joined with a newline; a loc text table takes one entry per line.
-- The ONE splitter: jokers (serverlatro.lua), reworks (run.lua) and registered backs (register_decks) all use it.
function messages.loc_lines(s)
	local t = {}
	for line in ((s or "") .. "\n"):gmatch("([^\n]*)\n") do t[#t + 1] = line end
	return t
end

-- DESCRIPTION ENTRIES WRITTEN AFTER THE GAME PARSED ITS TEXT. Vanilla parses every description once (init_localization,
-- misc_functions.lua:1552-1575: text -> text_parsed, name -> name_parsed) and the info box reads ONLY the parsed tables
-- (localize, type "other" / "descriptions"), so an entry that carries text alone crashes the hover. These two functions are
-- the only way the mod builds such text: lines always travel with their parsed form, and with no parser there is NO
-- entry (nil: the caller writes nothing and keeps its fallback). PURE: `parse` is the game's loc_parse_string.
function messages.loc_parsed(lines, parse)
	if type(parse) ~= "function" or type(lines) ~= "table" then return nil end
	local out = {}
	for i, line in ipairs(lines) do out[i] = parse(line) end
	return out
end

function messages.loc_entry(name, lines, parse)
	local text_parsed = messages.loc_parsed(lines, parse)
	local name_parsed = messages.loc_parsed(type(name) == "table" and name or { name }, parse)
	if not (text_parsed and name_parsed) then return nil end
	return { name = name, text = lines, text_parsed = text_parsed, name_parsed = name_parsed }
end

-- ROUND-TARGET JOKERS (Mail-In Rebate, The Idol, Ancient Joker, Castle, To Do List). The generated description says
-- "this round's rank" with no value. The SERVER resolves the joker's current target into the game's words and sends it on the
-- joker's row (owned, shop or open-pack item) as `target` = { vars = {..}, label = "..", suit = ".." }. The mod plugs it in for
-- ANY row that carries one: no key is checked here, so a new round-target joker needs no mod change. PURE; server rows only.

-- The server's target of the joker card with this uid (a table), or nil for a card with none.
function messages.target_of(view, uid)
	local row = messages.joker_row(view, uid)
	local t = row and row.target
	if type(t) ~= "table" or type(t.vars) ~= "table" then return nil end
	return t
end

-- The target as OVERRIDES of the game's own loc vars, keyed by the game's variable index (var 1 is the game's own number, so the
-- server's first word lands in slot 2: card.lua:808-894). nil without a target.
function messages.target_vars(target)
	if type(target) ~= "table" or type(target.vars) ~= "table" then return nil end
	local out = {}
	for i, v in ipairs(target.vars) do out[i + 1] = v end
	return out
end


-- The native slots a joker's target lives in. Every joker row (owned, shop, open-pack item) whose server `target` names a
-- `nativeSlot` ("idol_card", "mail_card", "ancient_card", "castle_card") gives that slot's value in the game's own shape
-- ({ suit, rank, id }, only the parts the server rolled). The slot name comes from the server's declaration of the joker's target
-- (never from a joker key), so a card with no row of its own (collection, tooltip) and JokerDisplay's native reads show the same
-- value. Owned rows win over shop and pack rows (they carry the same run value). PURE; server rows only.
local function slot_value(t)
	return { suit = type(t.suit) == "string" and t.suit or nil, rank = type(t.rank) == "string" and t.rank or nil,
		id = type(t.rankId) == "number" and t.rankId or nil }
end

function messages.target_slots(view)
	local out = {}
	if type(view) ~= "table" then return out end
	-- the server's own list of every rolled slot (counters.targetSlots), owned joker or not: the base. A card in the collection has no
	-- row, and its joker may not even be owned, so the slot cannot depend on which rows the view holds.
	for _, t in ipairs(type(view.targetSlots) == "table" and view.targetSlots or {}) do
		if type(t) == "table" and type(t.nativeSlot) == "string" and out[t.nativeSlot] == nil then out[t.nativeSlot] = slot_value(t) end
	end
	local lists = { view.jokers or false, view.shop or false, type(view.openPack) == "table" and view.openPack.items or false } -- false keeps ipairs going
	for _, rows in ipairs(lists) do
		for _, row in ipairs(type(rows) == "table" and rows or {}) do
			local t = type(row) == "table" and row.target
			local slot = type(t) == "table" and t.nativeSlot
			-- a row only fills a slot the list above lacks (a view that carries rows but no list: an end-screen roster, an older server)
			if type(slot) == "string" and out[slot] == nil then out[slot] = slot_value(t) end
		end
	end
	return out
end

-- Write the view's slot values into the game's round-target table `cr` (G.GAME.current_round): the ONE writer of the slots, used by the
-- run (lib/sync.lua) and by the match end screen (a player's final rows). Returns true when anything was written. Server values only.
function messages.apply_target_slots(cr, view)
	if type(cr) ~= "table" then return false end
	local wrote = false
	for slot, value in pairs(messages.target_slots(view)) do
		if type(cr[slot]) ~= "table" then cr[slot] = {} end
		for k, v in pairs(value) do cr[slot][k] = v end
		wrote = true
	end
	return wrote
end

-- The server row that IS the joker card with this uid, wherever the card sits: an owned row (view.jokers), a shop row
-- (view.shop) or an item of the open pack (view.openPack.items). uids are unique across the three, so the first match
-- is the card. PURE; server rows only.
local function row_in(rows, uid)
	for _, row in ipairs(type(rows) == "table" and rows or {}) do
		if row.uid == uid then return row end
	end
	return nil
end
function messages.joker_row(view, uid)
	if uid == nil or type(view) ~= "table" then return nil end
	return row_in(view.jokers, uid) or row_in(view.shop, uid)
		or row_in(type(view.openPack) == "table" and view.openPack.items, uid)
end

-- The "(Currently ...)" value line of a joker card: its server row's `display` (JokerDisplay.currentValue for an owned
-- joker, JokerDisplay.offeredValue for one on offer in the shop or an open pack, e.g. "+12 Mult"), the row found by
-- uid in the view. nil for a card with no row (collection), an empty or absent display (none, or a face-down copier
-- chain). PURE; server rows only, never native ability values:
-- the server computes the line, this prints it.
-- Jokers whose vanilla line is the bare value, not "(Currently X)": Loyalty Card's "5 remaining" / "Active!"
-- (en-us.lua j_loyalty_card text "#3#", loyalty_inactive / loyalty_active).
local BARE_DISPLAY = { j_srv_loyalty_card = true }

-- The server's raw value text of the joker card with this uid (row.display), or nil when absent / empty. PURE.
function messages.value_display(view, uid)
	local row = messages.joker_row(view, uid)
	local d = row and row.display
	if type(d) ~= "string" or d == "" then return nil end
	return d
end

function messages.value_line(view, uid)
	local d = messages.value_display(view, uid)
	if not d then return nil end
	if BARE_DISPLAY[messages.joker_row(view, uid).key] then return d end
	return "(Currently " .. d .. ")"
end

-- The number the server's value text carries ("+12 Mult" -> "12", "x1.5 Mult" -> "1.5", "$5" -> "5", "2/3" -> "2"), or nil when it
-- carries none. The vanilla template ("{C:inactive}(Currently {C:red}+#2#{C:inactive} Mult)") owns the sign, the unit and every
-- colour; the server owns the number. PURE.
function messages.value_number(display)
	if type(display) ~= "string" then return nil end
	local rest = display:match("^%s*[%+xX%$]?%s*(.-)%s*$")
	-- one number as the server writes it: commas from 100 ("1,250"), "d.dddeN" from 1e6 ("1.234e6")
	local function take(s)
		local num = s:match("^%d[%d,]*%.?%d*e[%+%-]?%d+") or s:match("^%d[%d,]*%.?%d*")
		return num
	end
	local num = take(rest)
	if not num then return nil end
	-- what may follow: nothing, "/m" (counter), or one unit word ("Mult", "Chips"); any other text means a longer sentence (Yorick's
	-- "x1.25 Mult, 7 discards left") whose extra part the vanilla template cannot show, so no number is taken
	local after = rest:sub(#num + 1)
	if after == "" or after:match("^/%s*%d[%d,]*%.?%d*$") or after:match("^%s+%a+$") then return num end
	return nil
end

-- The index of the var that holds the value in a vanilla "(Currently ...)" line: the first #n# after "(Currently ". PURE.
function messages.currently_var(line)
	if type(line) ~= "string" or not line:find("^{C:inactive}%(Currently") then return nil end
	local n = line:match("#(%d+)#")
	return n and tonumber(n) or nil
end

-- The (index, line) of an entry's Currently line that takes the server's value var, or nil. Loyalty Card's bare "#3#" line is
-- a Currently line too but its value is the server's whole text (see messages.vanilla_render). PURE.
function messages.currently_slot(entry)
	for _, line in ipairs(type(entry) == "table" and type(entry.text) == "table" and entry.text or {}) do
		local idx = messages.currently_var(line)
		if idx then return idx end
	end
	return nil
end

-- The Compatible / Incompatible box of a copier (vanilla's Blueprint / Brainstorm tooltip, card.lua:4225-4238 + :810 / :900), read
-- from the server's `copying` field on the owned row: the server walks the row and applies the copy rule, the mod only draws it.
-- Vanilla's box ignores a debuffed target, so "debuffed" shows Compatible. Returns "compatible" | "incompatible", or nil when the
-- row sends no `copying` (not a copier, or a face-down row). No native state is read and no copy rule is re-applied here. PURE.
function messages.copy_compat(view, uid)
	if uid == nil or type(view) ~= "table" or view.partial then return nil end
	for _, r in ipairs(type(view.jokers) == "table" and view.jokers or {}) do
		if r.uid == uid then
			local c = type(r.copying) == "table" and r.copying.state or nil
			if c == nil then return nil end
			return c == "incompatible" and "incompatible" or "compatible"
		end
	end
	return nil
end

-- VANILLA LOOKS-LIKE COPIES. A joker the active ruleset plays exactly as vanilla shows the GAME'S OWN localization entry
-- (text, formatting, language) rendered with the vanilla vars, instead of our generated copy of the sentence. The decision
-- uses server data only (the manifest key, the view's jokerVariant, S.RULESET, the generated differs table); native G.* is read
-- only as the static content the vars/text are rendered from, never to decide who is reworked.
-- OUR text shows only where the game's cannot:
--   a joker row that carries `keep = "<reason>"` in generated/content.lua (the server's list, ModContentCodegen.KEEP_OURS: the five
--     round-target jokers, Yorick, Misprint and the jokers whose sentence carries a number that changes during a run)
--   a changed joker (messages.differs, kind "changed"): the ruleset's sentence, from the differs entry
--   the MP-exclusive jokers (`mp = true`, no vanilla center)
-- Every other joker row ships NO sentence: the game's entry is the only text there is. When it cannot be rendered the card
-- shows its name and messages.TEXT_UNAVAILABLE and the failure is logged; there is no shipped copy to fall back to.
messages.TEXT_UNAVAILABLE = "{C:inactive}(text unavailable){}"

-- The loc_txt lines of an item the mod registers: our generated text split per line, or the one visible "text unavailable" line
-- for a row that ships none. PURE.
function messages.own_lines(text)
	if type(text) ~= "string" or text == "" then return { messages.TEXT_UNAVAILABLE } end
	return messages.loc_lines(text)
end

-- The loc_txt of a stake the mod registers. A stake that carries a win sticker (sticker_pos) MUST carry the sticker's text too:
-- SMODS registers the sticker in G.sticker_map, a joker won on that stake queues "<stake>_sticker" in its tooltip (common_events
-- generate_card_ui), and a sticker with no loc entry renders an empty info box. So the sticker text is built here, with the stake,
-- never left to the caller. Shape matches vanilla's white_sticker (en-us.lua). PURE.
function messages.stake_loc(name, text, has_sticker)
	local loc = { name = name, text = messages.own_lines(text) }
	if has_sticker then
		local short = tostring(name or ""):gsub("%s+Stake$", "")
		loc.sticker = { name = short .. " Sticker", text = { "Used this Joker", "to win on {C:attention}" .. short, "{C:attention}Stake{} difficulty" } }
	end
	return loc
end

-- joker key -> the reason it stays on our text, read from the generated joker rows (`gen` = generated/content.lua). PURE.
function messages.keep_ours(gen)
	local out = {}
	for _, j in ipairs(type(gen) == "table" and gen.jokers or {}) do
		if j.keep then out[j.key] = j.keep end
	end
	return out
end

-- THE "which cards differ from the real game right now" lookup: the generated `differs` table of the ruleset in force
-- (key -> { kind = "ours" | "changed" | "unavailable", text, rarity, cost }), or nil when no ruleset's table is in force.
-- Every reader goes through it: the joker description (loc_vars -> messages.vanilla_render), the rework feed (lib/hooks/run.lua
-- F.write_server_reworks), the Balanced sticker and the card box text (lib/ui/stickers.lua). A key with no entry is unchanged: the game's
-- own text, no sticker. Server data only: the view's jokerVariant, the ruleset name, the generated tables (`gen` =
-- generated/content.lua). A match whose ruleset name is unknown (relaunch on an older server) shows the real game; a run with no
-- name outside a match (a solo run resumed after a relaunch) reads the table `differs_default` names; a named bundle is read only
-- when its `bundles` row names an overlay (a bundle that folds none differs in nothing). PURE.
local NOTHING_DIFFERS = {}
function messages.differs(view, ruleset, in_match, gen)
	if not (type(view) == "table" and view.jokerVariant == "multiplayer") then return nil end
	if in_match and not ruleset then return nil end
	if type(gen) ~= "table" then return NOTHING_DIFFERS end
	local name = gen.differs_default
	for _, row in ipairs(gen.bundles or {}) do
		if row.name == ruleset then
			-- Repeats what the table lookup below would answer (a bundle without an overlay has no table). Kept on purpose:
			-- design finding 4 asked that the mod read `differs` only when the row names an overlay.
			if not row.overlay then return NOTHING_DIFFERS end
			name = ruleset
			break
		end
	end
	return (type(gen.differs) == "table" and name ~= nil and gen.differs[name]) or NOTHING_DIFFERS
end

-- Is `key` a real-game card the table in force plays differently (our text, the Balanced sticker)? `differs` is messages.differs's
-- answer (nil = no table in force). An "ours" card (not in the real game) and an "unavailable" one are not changed cards. PURE.
function messages.is_changed(differs, key)
	local e = type(differs) == "table" and key ~= nil and differs[key] or nil
	return type(e) == "table" and e.kind == "changed"
end

-- Does `key` wear the Balanced sticker? ONLY when the server's entry says so (`balanced = true`, the ruleset's declared reworked
-- list, Differs.Entry#balanced): a changed card with no such flag (a silent tweak, Ice Cream's clock melt) plays differently but is
-- not stickered. Never derived from `kind`. PURE.
function messages.is_balanced(differs, key)
	return messages.is_changed(differs, key) and differs[key].balanced == true
end

-- The vanilla joker key a manifest joker plays as, or nil + why not. has_center(vkey) says whether the game has that center.
-- `differs` is messages.differs's answer, `keep` messages.keep_ours's (nil = none kept). reason: "reworked" | the row's keep reason
-- ("round_target", ...) | "no_looks_like". A changed joker is "reworked" whatever its keep reason: the ruleset's sentence wins. PURE.
function messages.vanilla_looks_like(key, differs, has_center, keep)
	-- a changed joker whose entry carries no sentence plays differently but reads as the game's own text (a behaviour-only rework)
	if messages.is_changed(differs, key) and differs[key].text ~= nil then return nil, "reworked" end
	if type(keep) == "table" and keep[key] then return nil, keep[key] end
	local suffix = type(key) == "string" and key:match("^j_srv_(.+)$")
	local vkey = suffix and ("j_" .. suffix)
	if not (vkey and has_center(vkey)) then return nil, "no_looks_like" end
	return vkey
end

-- A vanilla "(Currently ...)" line: it carries run-state vars computed from the pristine card, so the server's own value
-- line (messages.value_line) replaces it. Loyalty Card's is the bare "#3#" line (BARE_DISPLAY). PURE.
local BARE_LINE = { j_loyalty_card = "{C:inactive}#3#" }
function messages.is_currently_line(line, vkey)
	if type(line) ~= "string" then return false end
	return line:find("^{C:inactive}%(Currently") ~= nil or line == BARE_LINE[vkey]
end

-- The vanilla localization entry minus its Currently line(s); text and text_parsed filtered together (the info box reads
-- text_parsed). nil when the entry has no text. PURE (returns a new table, the vanilla one untouched).
function messages.derived_entry(entry, vkey, keep_currently)
	if type(entry) ~= "table" or type(entry.text) ~= "table" then return nil end
	local text, parsed = {}, entry.text_parsed and {} or nil
	for i, line in ipairs(entry.text) do
		if keep_currently or not messages.is_currently_line(line, vkey) then
			text[#text + 1] = line
			if parsed then parsed[#text] = entry.text_parsed[i] end
		end
	end
	return { name = entry.name, name_parsed = entry.name_parsed, text = text, text_parsed = parsed }
end

-- The loc_vars fields that render a manifest joker as its vanilla looks-like copy, or nil + why not. env = { centers = G.P_CENTERS,
-- loc = G.localization.descriptions.Joker, copy_table = fn, generate = Card.generate_UIBox_ability_table }. The vars come from
-- the game's own generator on the fake card vanilla's generate_card_ui builds for a collection entry (common_events.lua:
-- 2932-2945), so every number is the game's. The derived (Currently-free) entry is cached in env.loc under key.."__vanilla".
-- env.target = messages.target_vars(...) (sparse overrides of the game's vars, a round-target joker's server target) and env.colour (the {V:1}
-- suit colour: the game's own reads the NATIVE round's suit, so it is replaced by the colour of the SERVER's suit, the target's `suit`).
-- env.keep = messages.keep_ours(gen). why: a messages.vanilla_looks_like reason (the joker is not meant to render as the game's), or
-- "no_entry" / "vars_failed" (it is, and the game's text could not be rendered: a failure, see messages.looks_like_failed).
function messages.vanilla_render(key, differs, env)
	local vkey, why = messages.vanilla_looks_like(key, differs, function(k) return env.centers and env.centers[k] ~= nil end, env.keep)
	if not vkey then return nil, why end
	local center, entry = env.centers[vkey], env.loc and env.loc[vkey]
	if type(center) ~= "table" or type(center.config) ~= "table" or not entry then return nil, "no_entry" end
	-- The vanilla "(Currently ...)" line keeps the game's own colour codes: when the server has a number for it, the entry is
	-- kept WITH that line and the number goes in as the line's var; otherwise the line is dropped (the caller may print the
	-- server's plain value line instead).
	local slot = messages.currently_slot(entry)
	local number = slot and messages.value_number(env.display) or nil
	local dkey = key .. "__vanilla"
	if number then dkey = dkey .. "_cur" end
	local derived = env.loc[dkey]
	if not derived then
		derived = messages.derived_entry(entry, vkey, number ~= nil)
		if not derived then return nil, "no_entry" end
		env.loc[dkey] = derived
	end
	-- the ability of a fresh card of the center, built by the game itself (env.new_ability = Card:set_ability on a throwaway table):
	-- every field its loc_vars read exists, with no second copy of that code here
	local ability = env.new_ability(center)
	if type(ability) ~= "table" then return nil, "vars_failed" end
	local ok, vars = pcall(env.generate, { ability = ability, config = { center = center }, bypass_lock = true }, true)
	if not ok or (vars ~= nil and type(vars) ~= "table") then return nil, "vars_failed" end -- nil = a joker with no vars (vanilla passes none)
	vars = vars or {}
	for i, v in pairs(env.target or {}) do vars[i] = v end
	if env.target and env.colour and type(vars.colours) == "table" then vars.colours = { env.colour } end
	if number then vars[slot] = number end
	return { vars = vars, key = dkey, set = "Joker", name_key = vkey, name_set = "Joker", value_in_text = number ~= nil }
end

-- Did a joker row that ships no sentence fail to get the game's? `row` is its generated row, `why` messages.vanilla_render's reason
-- when it returned nil. A row with our own text (`keep`, `mp`) never fails: its text is registered. A "reworked" joker reads the
-- ruleset's sentence the rework feed writes. Anything else ("no_looks_like", "no_entry", "vars_failed") leaves the card on
-- messages.TEXT_UNAVAILABLE, and the caller logs it. PURE.
function messages.looks_like_failed(row, why)
	if why == nil or why == "reworked" then return false end
	return not (type(row) == "table" and type(row.text) == "string" and row.text ~= "")
end

-- NIGHTMARE BUFFER refusals (L6): the plain-English popup for the server's reason key ("buffer.cardGone"; the bare "cardGone" reads
-- the same). Popups are uppercase like the game's own. An unknown key says the generic line, never the key. PURE.
local BUFFER_REFUSAL = {
	notPvpBlind = "BUFFER IS PVP ONLY",
	cardGone = "A BUFFERED CARD IS GONE",
	opponentLocked = "OPPONENT HAS LOCKED IN",
	clockExpired = "THE CLOCK RAN OUT",
}
function messages.buffer_refusal_text(key)
	local bare = type(key) == "string" and key:gsub("^buffer%.", "") or nil
	return BUFFER_REFUSAL[bare] or "BUFFER REFUSED"
end


end
