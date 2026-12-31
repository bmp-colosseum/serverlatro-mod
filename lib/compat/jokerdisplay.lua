-- Makes the JokerDisplay mod show the server's numbers for our jokers, with no per-joker code.
-- Pure helper (no game access). Used by lib/ui/joker_badges.lua.
--
-- Technical notes:
-- Our j_srv_<x> jokers are vanilla jokers played by the server, so JokerDisplay's OWN definition for j_<x> is the right display:
-- same layout, colours, reminder text, odds lines. layout_plan reads that definition as data and lists what feeds every field its
-- nodes read; layout_values fills those fields from the server row. JD's own calc_function NEVER runs for our jokers (it would read
-- native state the server owns). A joker with no layout plan (a copier, an MP-exclusive card, a joker JD has no definition for)
-- keeps the generic server-fed definition (lib/ui/joker_badges.lua).
--
-- Callers: lib/ui/joker_badges.lua (the driver) and test/jokerdisplay_compat_spec.lua.
--

local PREFIX = "j_srv_"

local function deep_copy(v)
	if type(v) ~= "table" then return v end
	local out = {}
	for k, x in pairs(v) do out[k] = deep_copy(x) end
	return out
end

-- The vanilla key a manifest joker plays as ("j_srv_ride_the_bus" -> "j_ride_the_bus"), or nil for a key outside our namespace.
local function vanilla_key(key)
	if type(key) ~= "string" or key:sub(1, #PREFIX) ~= PREFIX or #key == #PREFIX then return nil end
	return "j_" .. key:sub(#PREFIX + 1)
end

-- Walks every number node of a definition list (nested lists and border_nodes included).
local function each_node(list, fn)
	if type(list) ~= "table" then return end
	for _, n in ipairs(list) do
		if type(n) == "table" then
			if n.ref_table ~= nil or n.text ~= nil then fn(n) end
			if n.border_nodes ~= nil then each_node(n.border_nodes, fn) end
			if n[1] ~= nil then each_node(n, fn) end
		end
	end
end

-- ---- reading a definition as data -----------------------------------------------------------------------------------------------
-- The number nodes of a definition are its `text` and `extra` entries (nested lists and border_nodes included). Every ref_table there
-- is either a native ability read ("card.ability", "card.ability.extra": re-pointed at the server values by layout_plan) or a
-- joker_display_values read (fed by layout_values). reminder_text is words.

local FED_TABLES = { ["card.ability"] = true, ["card.ability.extra"] = true }

-- BMP Skip-Off's line (compatibility/JokerDisplay.lua:99-109): how the Nemesis's skipped blinds compare with ours. Plain facts in
-- (RunFacts: blindsSkipped, opponent.blindsSkipped -- the numbers the view already gives), BMP's localisation key + count out, or nil
-- when either number is missing. "Behind" = the Nemesis has skipped more than we have (BMP's own reading).
local function skip_diff(facts)
	local own = type(facts) == "table" and facts.blindsSkipped or nil
	local opp = type(facts) == "table" and type(facts.opponent) == "table" and facts.opponent.blindsSkipped or nil
	if type(own) ~= "number" or type(opp) ~= "number" then return nil end
	local key = opp > own and "a_mp_skips_behind" or opp == own and "a_mp_skips_tied" or "a_mp_skips_ahead"
	return key, math.abs(opp - own)
end

-- What Skip-Off would ease now (BMP skip_off.lua:19-35, the server's skipOffLine): max(mine - theirs, 0) hands and as many discards.
-- Same plain facts as skip_diff; 0 when the view does not carry them (the joker's resting value).
local function skip_ease(facts)
	local own = type(facts) == "table" and facts.blindsSkipped or nil
	local opp = type(facts) == "table" and type(facts.opponent) == "table" and facts.opponent.blindsSkipped or nil
	if type(own) ~= "number" or type(opp) ~= "number" then return 0 end
	return math.max(own - opp, 0)
end

-- The identifiers a definition's calc_function mentions (its constant table, from the bytecode): the field names it reads, as data.
local function calc_names(def)
	local names = {}
	if type(def) ~= "table" or type(def.calc_function) ~= "function" then return names end
	local ok, bytes = pcall(string.dump, def.calc_function)
	if not ok then return names end
	for w in bytes:gmatch("[%a_][%w_]+") do names[w] = true end
	-- A digit list the calc_function writes after a word (Fibonacci's ",2,3,5,8)"), kept under a key no identifier can be
	names[",digits"] = bytes:match("(,[%d,]*%d)%)")
	-- a "+$" .. N constant: a dollars line that reads "+$N" while the joker is active and "-" while it is not (Trading Card)
	names[",plus_dollars"] = bytes:find("+$", 1, true) ~= nil or nil
	return names
end

-- ---- BMP's own layouts for the MP-exclusive jokers (SHAPE only) --------------------------------------------------------------------
-- BMP draws its multiplayer jokers with the layouts of compatibility/JokerDisplay.lua (1.0.6). Only the node SHAPE, colours and
-- scales are carried over; every number a node prints is a `slot` (a live kind of the server row, fed by the one generic feeder in
-- lib/ui/joker_badges.lua), never BMP's calc_function (which counts cards and reads G.GAME on the client).
-- Per-joker by JokerDisplay's own API (a definition is keyed by the card's key), keyed by the full content key. A BMP
-- layout whose number has no server source yet is NOT here and keeps the generic server definition (magnet_sandbox is not shipped).
-- pizza, ticket and hanging_chad are here (the last two are reworked looks-like copies of vanilla jokers, keyed by the content key all the same),
-- and so are lets_go_gambling, reserved_parking and bloodstone: their odds line reads the row's abilityCounters odds_num / odds_den at
-- rest (oddsCounters) and the preview's `chance` while a hand is selected. Node forms: { text = ".." [, colour, scale] } | { slot = kind [, colour, scale] } |
-- { box = { nodes.. } } (a border_nodes group). Colour names are G.C entries ("UI.TEXT_INACTIVE" reaches into G.C.UI).
-- A layout may also carry `extra` (the same nodes, the line under the box) with `extra_colour` / `extra_scale`, `view_fields` (names of joker_display_values the driver fills from the VIEW's facts, e.g. skip_diff), `reminder` (the same nodes, drawn as JokerDisplay's reminder line), `reminder_scale`, and `reminder_style`
-- = { hot_at, hot, cold, from, to }: nodes from..to of the reminder wear `hot` when the counter slot reads hot_at, else `cold` (BMP's style_function).
-- The counter slots (`counter`, `counter_start`) are the row's abilityCounters hud_counter / hud_counter_start (Seltzer's charges, Turtle
-- Bean's hand size, over what the card started with), read from card.joker_display_values that layout_values / build_definition fill from the row.
local MP_LAYOUTS = {
	["j_srv_selzer"] = { reminder = { { text = "(" }, { slot = "counter" }, { text = "/" }, { slot = "counter_start" }, { text = ")" } },
		reminder_style = { hot_at = 1, hot = "RED", cold = "UI.TEXT_INACTIVE", from = 2, to = 4 } },
	["j_srv_turtle_bean"] = { reminder = { { text = "(" }, { slot = "counter" }, { text = "/" }, { slot = "counter_start" }, { text = ")" } },
		reminder_scale = 0.35, reminder_style = { hot_at = 1, hot = "RED", cold = "UI.TEXT_INACTIVE", from = 2, to = 4 } },
	-- BMP :86-111 skip_off: "+hands +discards" (blue / red) over the "(N Skips Ahead / Behind / Tied)" line, all from the view's facts.
	["j_srv_skip_off"] = { text = { { text = "+", colour = "BLUE" }, { slot = "skip_hands", colour = "BLUE" }, { text = " " },
			{ text = "+", colour = "RED" }, { slot = "skip_discards", colour = "RED" } },
		reminder = { { slot = "skip_diff" } }, reminder_scale = 0.3, view_fields = { "skip_diff", "skip_hands", "skip_discards" } },
	-- JokerDisplay's own j_misprint (display_definitions.lua): "+" then a number cycling through every value the joker can roll, in
	-- red. The numbers are the server content row's `range` (static card data, cached once with the content), never native centers.
	["j_srv_misprint"] = { text = { { text = "+", colour = "MULT" }, { range = true, colour = "MULT" } } },
	["j_srv_conjoined"] = { text = { { box = { { text = "X" }, { slot = "xmult" } } } } },
	["j_srv_pacifist"] = { text = { { box = { { text = "X" }, { slot = "xmult" } } } } },
	["j_srv_defensive_joker"] = { text = { { text = "+" }, { slot = "chips" } }, text_colour = "CHIPS" },
	-- JokerDisplay's own j_ice_cream (display_definitions.lua:866-872): "+N" in blue; N is the row's live chips (the reworked
	-- Ice Cream keeps vanilla's look, the number comes from the server).
	["j_srv_ice_cream"] = { text = { { text = "+" }, { slot = "chips" } }, text_colour = "CHIPS" },
	["j_srv_taxes"] = { text = { { text = "+", colour = "RED" }, { slot = "mult", colour = "RED" } } },
	-- BMP :80-85 pizza: "+N" discards in red; N is the row's abilityCounters mp_discards (the def's own GrantDiscards).
	["j_srv_pizza"] = { text = { { text = "+", colour = "RED" }, { slot = "discards", colour = "RED" } } },
	-- BMP :141-167 ticket: "+$N" in gold over a "(Gold)" reminder; N is the previewed hand's server dollars.
	["j_srv_ticket"] = { text = { { text = "+$" }, { slot = "dollars" } }, text_colour = "GOLD",
		reminder = { { text = "(" }, { text = "Gold", colour = "ORANGE" }, { text = ")" } } },
	-- BMP :118-140 hanging_chad: no text, a retrigger line only. Which cards and how often come from the server's preview row
	-- (retriggers, card uid -> count), read by the one generic retrigger_function every definition carries (ui/joker_badges.lua).
	["j_srv_hanging_chad"] = {},
	-- BMP :27-54 lets_go_gambling: "X[xmult] $[dollars]" over the green "(N in M)" odds line. The odds are the row's abilityCounters
	-- odds_num / odds_den at rest (the server's listed probability, Oops! All 6s included); a selected hand's preview names them too.
	["j_srv_lets_go_gambling"] = { text = { { box = { { text = "X" }, { slot = "xmult" } } }, { text = " " },
			{ text = "$", colour = "GOLD" }, { slot = "dollars", colour = "GOLD" } },
		extra = { { slot = "chance" } }, extra_colour = "GREEN", extra_scale = 0.3 },
	-- BMP :168-199 reserved_parking: "[count]x$[dollars]" (count = the held face cards that would roll, the preview's chanceRolls).
	["j_srv_reserved_parking"] = { text = { { slot = "count" }, { text = "x", scale = 0.35 }, { text = "$", colour = "GOLD" },
			{ slot = "dollars", colour = "GOLD" } },
		extra = { { slot = "chance" } }, extra_colour = "GREEN", extra_scale = 0.3 },
	-- BMP :250-300 bloodstone: "[count]x X[xmult]" over a "(Hearts)" reminder and the odds line.
	["j_srv_bloodstone"] = { text = { { slot = "count" }, { text = "x", scale = 0.35 }, { box = { { text = "X" }, { slot = "xmult" } } } },
		reminder = { { text = "(" }, { text = "Hearts", colour = "lighten:SUITS.Hearts:0.35" }, { text = ")" } },
		extra = { { slot = "chance" } }, extra_colour = "GREEN", extra_scale = 0.3 },
	-- JD j_8_ball: "+[count]" in the Tarot colour (count = the Tarots the selected 8s could create, the preview's chance row count)
	-- over the odds line.
	["j_srv_8_ball"] = { text = { { text = "+" }, { slot = "count" } }, text_colour = "SECONDARY_SET.Tarot",
		extra = { { slot = "chance" } }, extra_colour = "GREEN", extra_scale = 0.3 },
}

local SLOT_FIELD = { xmult = "x_mult", chips = "chips", mult = "mult", dollars = "dollars", skip_diff = "skip_diff",
	skip_hands = "skip_hands", skip_discards = "skip_discards", count = "count", chance = "chance_text" }
local SLOT_ORDER = { "chips", "mult", "xmult", "dollars", "count" }

local function mp_layout(key)
	return MP_LAYOUTS[key]
end

-- the counter slots read the computed table, where the generic server calc puts the row's abilityCounters by name
local COUNTER_FIELD = { counter = "hud_counter", counter_start = "hud_counter_start", discards = "mp_discards" }

local function slots_of(list, have)
	for _, n in ipairs(list or {}) do
		if n.slot then have[n.slot] = true end
		if n.box then slots_of(n.box, have) end
	end
end

-- The shape signature (joker_badges' kind list) of a layout: the slots it prints, in display order.
local function mp_sig(layout)
	local have, parts = {}, {}
	slots_of(layout.text, have)
	for _, k in ipairs(SLOT_ORDER) do if have[k] then parts[#parts + 1] = k end end
	return table.concat(parts, ",")
end

-- The JokerDisplay definition fields of a layout (text, text_config); `C` = G.C, `R` = the joker_display_values ref table,
-- `crow` = the joker's server content row (a `range` node cycles its { min, max }; no row or no range = the node draws nothing).
local function mp_nodes(layout, C, R, crow)
	local function colour(name)
		local base, pct = tostring(name):match("^lighten:([%w_.]+):([%d.]+)$") -- BMP's lighten(G.C.X, p): the game's global when it has one
		if base then
			local c0 = colour(base)
			local fn = rawget(_G, "lighten")
			return (type(fn) == "function" and c0) and fn(c0, tonumber(pct)) or c0
		end
		local c = C
		for part in tostring(name):gmatch("[^.]+") do c = type(c) == "table" and c[part] or nil end
		return c
	end
	local function node(n)
		local out = {}
		if n.range then
			local r = type(crow) == "table" and crow.range
			if type(r) ~= "table" or type(r.min) ~= "number" or type(r.max) ~= "number" then return nil end
			local strings = {}
			for i = r.min, r.max do strings[#strings + 1] = tostring(i) end
			-- JokerDisplay's dynatext for a random roll: a random element every frame, silent, no pop-in
			return { dynatext = { string = strings, colours = { colour(n.colour or "MULT") }, pop_in_rate = 9999999, silent = true,
				random_element = true, pop_delay = 0.5, scale = 0.4, min_cycle_time = 0 } }
		end
		if COUNTER_FIELD[n.slot] then out.ref_table, out.ref_value = R, COUNTER_FIELD[n.slot]
		elseif n.slot then out.ref_table, out.ref_value = R, SLOT_FIELD[n.slot] else out.text = n.text end
		if n.colour then out.colour = colour(n.colour) end
		out.scale = n.scale
		return out
	end
	local function build(list)
		local text = {}
		for _, n in ipairs(list) do
			if n.box then
				local inner = {}
				for _, b in ipairs(n.box) do inner[#inner + 1] = node(b) end
				text[#text + 1] = { border_nodes = inner }
			else
				text[#text + 1] = node(n)
			end
		end
		return text
	end
	local def = {}
	if layout.text then def.text = build(layout.text) end
	if layout.text_colour then def.text_config = { colour = colour(layout.text_colour) } end
	if layout.extra then -- the line under the box (BMP's odds line): JokerDisplay's `extra` is a list of node lists
		def.extra = { build(layout.extra) }
		def.extra_config = { colour = layout.extra_colour and colour(layout.extra_colour) or nil, scale = layout.extra_scale }
	end
	if layout.reminder then
		def.reminder_text = build(layout.reminder)
		if layout.reminder_scale then def.reminder_text_config = { scale = layout.reminder_scale } end
		local st = layout.reminder_style
		if st then
			-- BMP's style_function: the counter's own number decides the colour of the middle nodes (read from the computed table)
			def.style_function = function(card, _text, reminder_text)
				local children = reminder_text and reminder_text.children
				local ab = card and card.joker_display_values
				if not children or type(ab) ~= "table" then return end
				local c = colour(ab.hud_counter == st.hot_at and st.hot or st.cold)
				for i = st.from, st.to do
					local child = children[i]
					if child and child.config then child.config.colour = c end
				end
			end
		end
	end
	return def
end

-- The joker row's order as one comparable string (the uids left to right). A box that depends on position (Brainstorm's leftmost,
-- Blueprint's right neighbour) or on the values a reorder reply carried is stale when this changes, so the driver recomputes every box.
local function order_key(uids)
	local parts = {}
	for i, u in ipairs(uids or {}) do parts[i] = tostring(u) end
	return table.concat(parts, "|")
end

-- True when `cur` is `prev` moved around: the same uids in a different order (a reorder, not a joker bought, sold or a new run).
local function is_reorder(prev, cur)
	if type(prev) ~= "table" or type(cur) ~= "table" or #prev ~= #cur or #cur < 2 then return false end
	if order_key(prev) == order_key(cur) then return false end
	local a, b = {}, {}
	for i = 1, #cur do a[i], b[i] = tostring(prev[i]), tostring(cur[i]) end
	table.sort(a); table.sort(b)
	return table.concat(a, "|") == table.concat(b, "|")
end

-- ---- the layout route: JokerDisplay's own nodes, numbers and words from the server ------------------------------------------------
-- A joker whose definition computes its own number would wear the generic server box ("+8" and a
-- bare reminder), not JokerDisplay's own line ("+8 (Pair)" in orange, Cavendish's "X3" box with its odds, Rough Gem's suit-coloured
-- reminder). layout_plan keeps the definition's own nodes, colours and scales and lists what feeds every field they read; its native
-- calc_function is NEVER run (it would count the hand itself: a native decision the server owns).
--   CLASS: a joker's look was rebuilt from a generic shape instead of the definition the player's JokerDisplay draws; the shape now is
--   the definition's own and only the numbers (and the few words its calc_function writes) come from elsewhere.
-- The number fields a definition reads off card.joker_display_values, fed by the server values (layout_values).
local LAYOUT_NUMBERS = { mult = true, x_mult = true, chips = true, dollars = true }
-- A definition read of the card's ability: the per-hit number the server values carry under the same name (Cavendish's extra.Xmult).
local ABILITY_NUMBERS = {
	mult = "mult", x_mult = "x_mult", Xmult = "x_mult", chips = "chips", dollars = "dollars",
	caino_xmult = "x_mult", chip_mod = "chips",
}
-- Ability fields that are a running count the server sends in the row's abilityCounters (field read -> counter name).
-- The bare names `discards` and `h_size` are read only by Yorick and Turtle Bean in JokerDisplay 2.0.6 (display_definitions.lua:2478, :1260).
local ABILITY_COUNTERS = { driver_tally = "driver_tally", discards = "yorick_cycle", h_size = "hud_counter" }
-- Fields a definition's calc_function fills with a count of its own (field read off card.joker_display_values -> counter name).
local COUNTER_FIELDS = { yorick_discards = "yorick_discards", start_count = "hud_counter_start", hud_counter = "hud_counter" }
-- Fields that name the joker's round target (the server's target.label: To Do List's hand, Mail-In's rank, The Idol's card).
local TARGET_WORDS = { to_do_poker_hand = true, mail_card_rank = true, idol_card = true, castle_card_suit = true, ancient_card_suit = true }
-- The game's vocabulary a calc_function names as a constant, by localisation set (identifiers only: the bytecode scan sees no digits).
local VOCAB = {
	Ace = "ranks", King = "ranks", Queen = "ranks", Jack = "ranks",
	Spades = "suits", Hearts = "suits", Clubs = "suits", Diamonds = "suits",
	Straight = "poker_hands", Flush = "poker_hands", Pair = "poker_hands",
}
-- Localisation keys that are not a word line (the odds and the active / inactive flag have their own sources).
local NOT_WORDS = { jdis_odds = true, jdis_active = true, jdis_inactive = true, jdis_rank_of_suit = true }

-- The suit set a calc_function localizes with ("suits_singular" / "suits_plural"); plural when it names neither.
local function suit_set(names)
	if names.suits_singular and not names.suits_plural then return "suits_singular" end
	return "suits_plural"
end

-- The one localisation key ("k_face_cards", "jdis_all_suits") or the one vocabulary word of `set` a calc_function names, or nil when it
-- names none or several.
local function only_name(names, want)
	local found, n = nil, 0
	for w in pairs(names) do
		local hit
		if want == "key" then hit = (w:match("^k_%w") or w:match("^jdis_%w")) and not NOT_WORDS[w]
		else hit = VOCAB[w] == want end
		if hit then found, n = w, n + 1 end
	end
	return n == 1 and found or nil
end

-- Counters whose "N/M" progress an inactive flag word spells out (the row's abilityCounters carry N, the vanilla config M).
local PROGRESS_COUNTERS = { invis_rounds = true }

-- How the word field `field` of a definition is fed (plain data), or nil when no source answers for it:
--   { label = true }: the server's target label;  { loc = key [, set = set] [, suit = name] }: a game localisation (the static word the
--   definition's own calc_function writes: a key or vocabulary word it names, or a word of the joker's vanilla config).
local function word_spec(field, names, config)
	if TARGET_WORDS[field] then return { label = true } end
	-- JokerDisplay's "(Active)/(Inactive)" reminder: the server's `active` flag picks the word, never native state
	if field == "active_text" or field == "active" then
		-- while inactive the word is the progress "N/M" the calc_function builds from a ticking counter and a goal (Invisible Joker's
		-- rounds held / rounds needed): N is the row's counter of that name, M the goal in the vanilla config
		local goal = type(config) == "table" and type(config.extra) == "number" and config.extra or nil
		for w in pairs(names) do
			if PROGRESS_COUNTERS[w] and goal then return { active = true, progress = { var = w, goal = goal } } end
		end
		return { active = true }
	end
	-- an "X_active" / "X_inactive" pair of game words the calc_function picks between (Loyalty Card's "Active!" / "#1# remaining"):
	-- the server's flag picks the word and the row's X_remaining counter fills its #1#
	if field:match("_text$") then
		for w in pairs(names) do
			local pre = type(w) == "string" and w:match("^(.+)_active$")
			if pre and names[pre .. "_inactive"] then
				return { active = true, pair = { w, pre .. "_inactive" }, var = names[pre .. "_remaining"] and (pre .. "_remaining") or nil }
			end
		end
	end
	local extra = type(config) == "table" and type(config.extra) == "table" and config.extra or {}
	local part = field:match("^localized_text_(.+)$")
	if part then
		if names["k_" .. part] then return { loc = "k_" .. part } end
		for w, set in pairs(VOCAB) do
			if names[w] and w:lower() == part then
				if set == "suits" then return { loc = w, set = suit_set(names), suit = w } end
				return { loc = w, set = set }
			end
		end
		return nil
	end
	if field ~= "localized_text" then return nil end
	if names.type and names.poker_hands and type(config) == "table" and type(config.type) == "string" then
		return { loc = config.type, set = "poker_hands" }
	end
	if names.poker_hand and type(extra.poker_hand) == "string" then return { loc = extra.poker_hand, set = "poker_hands" } end
	if names.suit and type(extra.suit) == "string" then return { loc = extra.suit, set = suit_set(names), suit = extra.suit } end
	local key = only_name(names, "key")
	if key then return { loc = key } end
	-- "(" .. localize("Ace", "ranks") .. ",2,3,5,8)": the one rank word it names, then its own digit list
	local rank = names[",digits"] and only_name(names, "ranks") or nil
	if rank then return { loc = rank, set = "ranks", suffix = names[",digits"] } end
	local suit = (names.suits_plural or names.suits_singular) and only_name(names, "suits") or nil
	if suit then return { loc = suit, set = suit_set(names), suit = suit } end
	return nil
end

-- True when a function's constants name game state or the computed table (a style_function that reads them decides from native state).
local function reads_state(fn)
	local names = calc_names({ calc_function = fn })
	return names.GAME == true or names.joker_display_values == true or names.ability == true
end

-- The colours a dropped style_function gives its nodes by the computed `active` flag alone (Sixth Sense's purple "+1", Trading Card's gold
-- "$3"), found by running it on stand-in nodes with active true and false. Any read beyond G.C, the node tree and the active flag errors,
-- and then nothing is kept: such a style decides from something else. Returns { text = { [i] = { hot = path, cold = path } }, ... } (paths
-- into G.C, "SECONDARY_SET.Spectral") or nil.
local SAFE_GLOBALS = { pairs = true, ipairs = true, type = true, next = true, math = true }
local function probe_active_colours(fn)
	if type(fn) ~= "function" or type(getfenv) ~= "function" then return nil end
	local function colour(path)
		return setmetatable({}, { __index = function(_, k) return colour(path == "" and tostring(k) or path .. "." .. tostring(k)) end,
			__tostring = function() return path end, slatro_path = path })
	end
	local G_stub = setmetatable({}, { __index = function(_, k)
		if k == "C" then return colour("") end
		error("state", 0)
	end })
	-- the game-table key is built, not written, so this pure module carries no bare game-table token (modules_spec)
	local env = setmetatable({ [string.char(71)] = G_stub }, { __index = function(_, k)
		if SAFE_GLOBALS[k] then return _G[k] end
		error("global", 0)
	end, __newindex = function() error("write", 0) end })
	local LINES = { "text", "reminder_text", "extra" }
	local function run(flag)
		local jdv = setmetatable({}, { __index = function(_, k)
			if k == "active" or k == "is_active" then return flag end
			error("field", 0)
		end })
		local card = setmetatable({}, { __index = function(_, k)
			if k == "joker_display_values" then return jdv end
			error("card", 0)
		end })
		local trees = {}
		for _, line in ipairs(LINES) do
			local children = {}
			for i = 1, 8 do children[i] = { config = {} } end
			trees[line] = { children = children }
		end
		local old = getfenv(fn)
		setfenv(fn, env)
		local ok = pcall(fn, card, trees.text, trees.reminder_text, trees.extra)
		setfenv(fn, old)
		if not ok then return nil end
		local out = {}
		for _, line in ipairs(LINES) do
			for i, c in ipairs(trees[line].children) do
				local col = c.config.colour
				if col ~= nil then
					local mt = type(col) == "table" and getmetatable(col) or nil
					if not (mt and mt.slatro_path) then return nil end -- a colour that is not a plain G.C entry
					out[line] = out[line] or {}
					out[line][i] = mt.slatro_path
				end
			end
		end
		return out
	end
	local hot, cold = run(true), run(false)
	if not hot or not cold then return nil end
	local res, any = {}, false
	for _, line in ipairs(LINES) do
		local h, c = hot[line] or {}, cold[line] or {}
		for i = 1, 8 do
			if h[i] or c[i] then
				if not (h[i] and c[i]) then return nil end -- coloured on one side only: not a plain two-colour switch
				res[line] = res[line] or {}
				res[line][i] = { hot = h[i], cold = c[i] }
				any = true
			end
		end
	end
	return any and res or nil
end

-- The layout plan of definition `def` for the vanilla config `config`, or nil + the reason it cannot be fed:
--   { text, reminder_text, extra, text_config, reminder_text_config, extra_config (the definition's own nodes, copied, every ability read
--     re-pointed to the computed table and retrigger_type dropped: the server's number already holds the retriggers),
--     numbers = { field = true }, words = { field = spec }, count = bool, odds = bool,
--     style_function = the definition's own when it reads no state, suit_nodes = { {index, field} } (reminder nodes coloured by a suit),
--     active_nodes = { {index, field} } (reminder nodes coloured green/grey by the server's active flag),
--     active_colours = the dropped style's own active/inactive colours by node (probe_active_colours), or nil }
local function layout_plan(def, config)
	if type(def) ~= "table" then return nil, "no_definition" end
	if type(def.get_blueprint_joker) == "function" then return nil, "copier" end
	local names = calc_names(def)
	local plan = { numbers = {}, words = {}, suit_nodes = {}, active_nodes = {}, counters = {} }
	for _, line in ipairs({ "text", "reminder_text", "extra" }) do plan[line] = deep_copy(def[line]) end
	for _, line in ipairs({ "text_config", "reminder_text_config", "extra_config" }) do plan[line] = def[line] end
	local bad = nil
	local function feed(n)
		if n.ref_table == nil then return end
		n.retrigger_type = nil
		if n.ref_table == "card" and n.ref_value == "sell_cost" then
			-- the card's sell value (Egg): the row's sellValue, not a native read
			n.ref_table, n.ref_value = "card.joker_display_values", "sell_cost"
			plan.sell = true
			return
		end
		local counted = false
		if FED_TABLES[n.ref_table] then
			local f = ABILITY_NUMBERS[n.ref_value]
			local src = ABILITY_COUNTERS[n.ref_value]
			if n.ref_table == "card.ability" and n.ref_value == "extra" then
				-- a bare `extra` number: the countdown the definition keeps a start of (Seltzer), else the per-hit dollars (Golden)
				if names.start_count then src = "hud_counter" else f = "dollars" end
			end
			if f then
				n.ref_table, n.ref_value = "card.joker_display_values", f
			elseif src then
				plan.counters[n.ref_value] = src
				n.ref_table, counted = "card.joker_display_values", true
			else
				bad = bad or ("ability." .. tostring(n.ref_value)); return
			end
		end
		if n.ref_table ~= "card.joker_display_values" then bad = bad or n.ref_table; return end
		local f = n.ref_value
		if counted then -- already listed above
		elseif COUNTER_FIELDS[f] then plan.counters[f] = COUNTER_FIELDS[f]
		elseif LAYOUT_NUMBERS[f] then plan.numbers[f] = true
		elseif f == "count" then plan.count = true
		elseif f == "odds" then plan.odds = true
		elseif plan.words[f] == nil then
			local spec = word_spec(f, names, config)
			if not spec then bad = bad or f; return end
			plan.words[f] = spec
		end
	end
	for _, line in ipairs({ "text", "reminder_text", "extra" }) do each_node(plan[line], feed) end
	if bad then return nil, bad end
	plan.dollar_gate = (plan.numbers.dollars and names[",plus_dollars"] and names.active) and true or nil
	-- A word line with no "(" of its own is bracketed in the value (JokerDisplay's "(" .. localize("k_round") .. ")")
	local paren = false
	each_node(def.reminder_text, function(n) if n.text == "(" then paren = true end end)
	for i, n in ipairs(plan.reminder_text or {}) do
		local spec = type(n) == "table" and plan.words[n.ref_value] or nil
		if spec and not paren then spec.wrap = true end
		if spec and spec.label then plan.suit_nodes[#plan.suit_nodes + 1] = { index = i, field = n.ref_value } end
		if spec and spec.active then plan.active_nodes[#plan.active_nodes + 1] = { index = i, field = n.ref_value } end
	end
	if type(def.style_function) == "function" then
		if not reads_state(def.style_function) then plan.style_function = def.style_function
		else plan.active_colours = probe_active_colours(def.style_function) end
	end
	return plan
end

-- The values one card's computed table takes under a layout plan (pure): `v` = the server values (joker_badges values: chips, mult, xmult,
-- dollars, count, chance, hit_xmult, hit_dollars, label, label_suit, active), `lz` = the game's localize (nil: words stay ""). A number the server
-- does not name rests at JokerDisplay's own neutral (+0, X1, or what ONE hit pays for a chance joker); a missing word is "".
local function layout_values(plan, v, lz)
	v = type(v) == "table" and v or {}
	-- a "count x $N" line (Business Card, Reserved Parking) prints what ONE hit pays next to the count of hits
	local per_hit = plan.count == true
	local out = {
		mult = v.mult or 0, chips = v.chips or 0,
		x_mult = per_hit and (v.hit_xmult or v.xmult) or (v.xmult or v.hit_xmult) or 1,
		dollars = per_hit and (v.hit_dollars or v.dollars) or (v.dollars or v.hit_dollars) or 0,
		count = v.count or (type(v.counters) == "table" and v.counters.count) or 0, -- a counted-jokers joker (Baseball): the server's count counter
		odds = v.chance or "",
		active = v.active == true,
	}
	-- running counts the definition reads (a countdown, a tally): the row's abilityCounters by name, resting at 0
	local ctr = type(v.counters) == "table" and v.counters or {}
	for field, src in pairs(plan.counters or {}) do out[field] = ctr[src] or 0 end
	if plan.sell then out.sell_cost = v.sell_value or 0 end
	if plan.dollar_gate then out.dollars = out.active and ("+$" .. tostring(v.dollars or v.hit_dollars or 0)) or "-" end
	for field, spec in pairs(plan.words or {}) do
		local w
		if spec.label then w = v.label
		elseif type(lz) == "function" then
			local key, set = spec.loc, spec.set
			local ok, res
			if spec.pair then
				local n = spec.var and type(v.counters) == "table" and v.counters[spec.var] or nil
				ok, res = pcall(lz, { type = "variable", key = spec.pair[v.active == true and 1 or 2], vars = { n or 0 } })
			else
				if spec.active then key, set = v.active == true and "jdis_active" or "jdis_inactive", nil end
				if spec.progress and v.active ~= true then
					local n = type(v.counters) == "table" and v.counters[spec.progress.var] or 0
					ok, res = true, tostring(n) .. "/" .. tostring(spec.progress.goal)
				else
					ok, res = pcall(lz, key, set)
				end
			end
			w = ok and type(res) == "string" and res ~= "ERROR" and res or nil
		end
		w = w or ""
		if spec.suffix and w ~= "" then w = w .. spec.suffix end
		if spec.wrap and w ~= "" then w = "(" .. w .. ")" end
		out[field] = w
	end
	return out
end

return {
	layout_plan = layout_plan,
	layout_values = layout_values,
	is_reorder = is_reorder,
	order_key = order_key,
	mp_layout = mp_layout,
	mp_sig = mp_sig,
	mp_nodes = mp_nodes,
	vanilla_key = vanilla_key,
	skip_diff = skip_diff,
	skip_ease = skip_ease,
}
