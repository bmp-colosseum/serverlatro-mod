-- The Balanced sticker on reworked jokers and the Multiplayer badge on multiplayer-only jokers, as in BMP.
--
-- Technical notes:
-- Technical notes:
-- BMP 1.0.6's card markers on the mod's jokers: the BALANCED sticker on jokers the current ruleset reworks, and the MULTIPLAYER
-- badge plus the Nemesis info box on the jokers that BMP made for multiplayer.
--
--   * Balanced (BMP objects/stickers/balanced.lua and lovely/cards.toml:48-63): an SMODS.Sticker drawn by SMODS's own sticker draw step
--     (same icon, same card position), with the badge label "Balanced" in G.C.MULTIPLAYER and an info box under the card. The box text
--     is BMP's per-card string (localization/en-us.lua mp_sticker_balanced_<key>) where 1.0.6 has one, else BMP's generic line.
--   * Which cards wear it is decided only by server data, through one lookup. M.reworked asks messages.differs (S.VIEW.jokerVariant,
--     the active ruleset S.RULESET, and the generated `differs` table) whether the card's entry has `balanced = true`. That flag comes
--     from the ruleset's declared list of reworked cards. A changed card without the flag, such as a silent tweak, gets no sticker.
--     F.write_server_reworks (lib/hooks/run.lua) and the joker description read the same table through the same function. BMP's own
--     list of reworked cards is never read, and neither is any native table. M.tick sets `card.ability[<sticker key>]` from that answer
--     on every card area (joker row, consumable row, shop, pack cards, playing cards), so a card changes the moment the view does.
--   * Cards that are not jokers sit in the same table under their own key (a consumable c_*, an enhancement m_*). The manifest keys are
--     the vanilla card keys; only jokers are renamed to j_srv_*. The server puts a card there when a ruleset rule that DECLARES the card
--     (Rules.Spec.cards) gives an answer other than vanilla's. BMP does the same: the sticker follows the card's CURRENT center
--     (objects/stickers/_stickers.lua:16-26), so a Glass playing card wears it and a Glass card turned into Steel does not. The box text
--     is BMP's per-card string where 1.0.6 has one (Ouija), else the rule's own plain-English answer text from the entry.
--   * Jokers made for multiplayer (generated content with `mp = true`): BMP's `mp_credits` badge (overrides/mod_badges.lua) is a
--     "MULTIPLAYER" badge that cycles through the idea, art and code credits. The six jokers that affect the opponent also get BMP's
--     `current_nemesis` info box naming the opponent (the target seat's name, from the server's match push). Both are set once on the card
--     definitions (set_badges, or a loc_vars wrap on OUR registered jokers), never on a vanilla native card.
--   * M.register runs at LOAD, because SMODS adds stickers and atlases once, before frame 200. Everything else runs from M.tick.
-- Shape: `return function(S, F, ctx) ... return M end`.
--

return function(S, F, ctx) --@wrap
local log = ctx.log --@wrap
local messages = ctx.messages --@wrap
local M = {} --@wrap

-- ---- BMP's text, keyed by OUR messages key (assets/NOTICE.md credits it) -----------------------------------------------------------

M.GENERIC = { "This card has been rebalanced" } -- mp_sticker_balanced (en-us.lua:918)

-- mp_sticker_balanced_j_mp_<name> (en-us.lua:924-989)
M.CARD_TEXT = {
	j_srv_hanging_chad = { "Retriggers first {C:attention}2{} cards", "instead of first card twice" },
	j_srv_ticket = { "Now {C:green}Uncommon{}", "No {C:attention}Gold{} card requirement" },
	j_srv_selzer = { "Lasts {C:attention}8{} hands", "instead of {C:attention}10{}" },
	j_srv_turtle_bean = { "{C:attention}+4{} hand size", "instead of {C:attention}+5{}" },
	j_srv_baron = { "Now {C:green}Uncommon{} ({C:money}$5{})", "instead of {C:red}Rare{} ({C:money}$8{})" },
	j_srv_mime = { "Now {C:red}Rare{} ({C:money}$8{})", "instead of {C:green}Uncommon{} ({C:money}$5{})" },
	j_srv_todo_list = { "Earns {C:money}$5{} instead of {C:money}$4{}", "Picks from {C:attention}all{} poker hands,", "not just discovered ones" },
	j_srv_bloodstone = { "In {C:attention}PvP{}, the {C:green}1 in 2{} rolls", "come from a {C:attention}fixed sequence{}",
		"shared between both players and", "{C:attention}reused{} every hand of the round" },
	-- mp_sticker_balanced_c_mp_ouija_standard (en-us.lua:991-997); c_mp_ouija_standard is our c_ouija. BMP has no per-card string
	-- for m_glass (its generic line shows there); ours shows the rule's own text from the generated card table.
	c_ouija = { "Destroys {C:attention}3{} cards instead of", "converting all cards and losing", "{C:attention}-1{} hand size" },
}

-- objects/jokers/<name>.lua mp_credits (idea / art / code), the nine MP-original jokers; a consumable BMP made carries its credits
-- on its registration row (messages.CONSUMABLE_ART) and is added below
M.MP_CREDITS = {
	j_srv_conjoined = { idea = { "Zilver" }, art = { "Nas4xou" }, code = { "Virtualized" } },
	j_srv_defensive_joker = { idea = { "didon't" }, art = { "TheTrueRaven" }, code = { "Virtualized" } },
	j_srv_lets_go_gambling = { idea = { "Dr. Monty" }, art = { "Carter" }, code = { "Virtualized" } },
	j_srv_pacifist = { idea = { "Zilver" }, art = { "zeathemays" }, code = { "Virtualized" } },
	j_srv_penny_pincher = { idea = { "Nxkoozie" }, art = { "Coo29" }, code = { "Virtualized" } },
	j_srv_pizza = { idea = { "Virtualized" }, art = { "TheTrueRaven" }, code = { "Virtualized" } },
	j_srv_skip_off = { idea = { "Dr. Monty", "Carter" }, art = { "Aura!" }, code = { "Virtualized" } },
	j_srv_speedrun = { idea = { "Virtualized" }, art = { "Aura!" }, code = { "Virtualized" } },
	j_srv_taxes = { idea = { "Zwei" }, art = { "DottyKitty" }, code = { "Virtualized" } },
}
for key, art in pairs(messages.CONSUMABLE_ART) do M.MP_CREDITS[key] = art.credits end

-- the jokers BMP gives the Nemesis info box (PVP.UTILS.add_nemesis_info callers in objects/jokers/*.lua loc_vars)
M.NEMESIS_INFO = {
	j_srv_conjoined = true, j_srv_penny_pincher = true, j_srv_pizza = true,
	j_srv_skip_off = true, j_srv_speedrun = true, j_srv_taxes = true,
}

M.NEMESIS_BOX = { name = "Nemesis", text = { "{X:purple,C:white}#1#{}", "Your one and only Nemesis" } } -- en-us.lua:1013

M.ATLAS_KEY, M.STICKER_KEY = "bbr_sticker_balanced", "bbr_balanced"
M.CARD_LOC_PREFIX = "bbr_balanced_" -- descriptions.Other key of a per-card box

-- ---- pure: the decisions -------------------------------------------------------------------------------------------------------

function M.is_joker_key(key) -- "j_..." (bytes compared: a key:sub() would build a string per card per frame)
	return type(key) == "string" and key:byte(1) == 106 and key:byte(2) == 95
end

-- Does the CURRENT ruleset play card `key` (a joker, a consumable, an enhancement) differently from the real game? Server data
-- only, one lookup: messages.differs picks the table in force (the view's variant, the match's ruleset, the generated `differs`
-- table `gen` carries) and the sticker is that entry's server-declared `balanced` flag (messages.is_balanced). F.write_server_reworks reads
-- the same table but asks messages.is_changed: a changed card is not necessarily a Balanced one.
function M.reworked(view, match, ruleset, gen, key)
	if type(key) ~= "string" then return false end
	return messages.is_balanced(messages.differs(view, ruleset, match and true or false, gen), key)
end

M.synced = {} -- non-joker key -> { text = the generated text, entry = the parsed entry written for it }

-- The info-box key for a card: its own per-card string (BMP's, or the generated rule text synced into the descriptions), else nil
-- (the sticker's own generic box).
function M.box_key(key)
	if M.CARD_TEXT[key] or M.synced[key] then return M.CARD_LOC_PREFIX .. key end
	return nil
end

-- Writes the generated rule text of every changed non-joker card of the table in force (messages.differs) into `other` (descriptions.Other) under its
-- box key, except where BMP's per-card string stands. The entry is built PARSED (messages.loc_entry: this runs long after the game's
-- own parse pass); with no parser nothing is written and the card keeps the sticker's generic box. Idempotent: an entry is rewritten
-- only when its text changed or the table no longer holds it (the game rebuilds its localization on a language change).
function M.sync_card_text(other, active, parse)
	if type(other) ~= "table" or type(active) ~= "table" then return end
	for key, entry in pairs(active) do
		if not M.is_joker_key(key) and not M.CARD_TEXT[key] and messages.is_balanced(active, key) then
			local k, have = M.CARD_LOC_PREFIX .. key, M.synced[key]
			if not (have and have.text == entry.text and other[k] == have.entry) then
				local built = messages.loc_entry("Balanced", messages.loc_lines(entry.text), parse)
				M.synced[key] = built and { text = entry.text, entry = built } or nil
				other[k] = built
			end
		end
	end
end

-- The lines of the box a card shows: BMP's per-card string where one exists, else the generic line.
function M.text_of(key)
	return M.CARD_TEXT[key] or M.GENERIC
end

-- The credit strings of the MULTIPLAYER badge, BMP's order (overrides/mod_badges.lua:29-38): MULTIPLAYER, then Art, Idea, Code.
function M.credit_strings(key)
	local c = M.MP_CREDITS[key]
	local out = { "MULTIPLAYER" }
	if not c then return out end
	for _, kind in ipairs({ "art", "idea", "code" }) do
		for _, who in ipairs(c[kind] or {}) do
			out[#out + 1] = (kind == "art" and "Art: " or kind == "idea" and "Idea: " or "Code: ") .. who
		end
	end
	return out
end

-- The Nemesis box vars for a card: { opponent name } when the card gets the box AND a match is live, else nil. The name is the
-- server match push's (BMP: the other lobby member's username).
function M.nemesis_vars(key, match, view)
	if not M.NEMESIS_INFO[key] then return nil end
	if messages.opponent_name(view, match) == nil then return nil end -- no match / no name known: no box
	return { messages.opponent_display(view, match) }
end

-- ---- registration (at load: SMODS injects atlases and stickers once, before frame 200) -------------------------------------------

local sticker -- the sticker object (its .key is the ability flag)

local function add_loc()
	local other = G and G.localization and G.localization.descriptions and G.localization.descriptions.Other
	if not other then return end
	local parse = rawget(_G, "loc_parse_string")
	for key, lines in pairs(M.CARD_TEXT) do
		other[M.CARD_LOC_PREFIX .. key] = messages.loc_entry("Balanced", lines, parse)
	end
	other.current_nemesis = messages.loc_entry(M.NEMESIS_BOX.name, M.NEMESIS_BOX.text, parse)
end

function M.register(smods, hex) -- the bootstrap passes the sticker API and the colour builder
	if sticker or not (smods and smods.Sticker and smods.Atlas) then return end
	local ok, err = pcall(function()
		smods.Atlas{ key = M.ATLAS_KEY, prefix_config = false, path = "sticker_balanced.png", px = 71, py = 95 }
		sticker = smods.Sticker{
			key = M.STICKER_KEY, prefix_config = false, atlas = M.ATLAS_KEY, pos = { x = 0, y = 0 },
			badge_colour = hex("AC3232"), -- BMP's G.C.MULTIPLAYER (core.lua:107)
			rate = 0, default_compat = false, needs_enable_flag = false, hide_badge = false,
			should_apply = function() return false end, -- never rolled: the stamp below is the only way it is set
			loc_txt = { name = "Balanced", text = M.GENERIC, label = "Balanced" },
			process_loc_text = function(self)
				smods.Sticker.process_loc_text(self)
				add_loc()
			end,
			loc_vars = function(_, _, card)
				local k = M.box_key(M.center_key(card))
				if k then return { key = k } end
				return {}
			end,
		}
	end)
	if not ok then log.warn("stickers: register failed: " .. tostring(err)) end
end

-- ---- centers: the MULTIPLAYER badge + the Nemesis box, once per registered MP joker ---------------------------------------------

local function credit_badge(key)
	local strings = M.credit_strings(key)
	local size, min_fac = 0.9, 1
	local ct = {}
	for i, s in ipairs(strings) do
		ct[i] = { string = s }
		pcall(function() -- BMP's fit-to-badge scale (mod_badges.lua:11-27); an unmeasurable font keeps scale 1
			local font = G.LANG.font
			local w = 0
			for _, c in utf8.chars(s) do
				w = w + (font.FONT:getWidth(c) * (0.33 * size) * G.TILESCALE * font.FONTSCALE + 2.7 * G.TILESCALE * font.FONTSCALE) / (G.TILESIZE * G.TILESCALE)
			end
			local maxw = 2 - 2 * 0.05 - 4 * 0.03 * size - 2 * 0.03
			if w > maxw then min_fac = math.min(min_fac, maxw / w) end
		end)
	end
	return { n = G.UIT.R, config = { align = "cm" }, nodes = {
		{ n = G.UIT.R, config = { align = "cm", colour = G.C.MULTIPLAYER or G.C.RED, r = 0.1, minw = 2 / min_fac, minh = 0.36, emboss = 0.05, padding = 0.03 * 0.9 }, nodes = {
			{ n = G.UIT.B, config = { h = 0.1, w = 0.03 } },
			{ n = G.UIT.O, config = { object = DynaText({ string = ct, colours = { G.C.WHITE }, silent = true, float = true, shadow = true,
				offset_y = -0.03, spacing = 1, scale = 0.33 * 0.9 }) } },
			{ n = G.UIT.B, config = { h = 0.1, w = 0.03 } },
		} },
	} }
end

local centers_done = false
local function mark_centers()
	if centers_done or not (G and G.P_CENTERS and G.UIT) then return end
	centers_done = true
	for key in pairs(M.MP_CREDITS) do
		local center = G.P_CENTERS[key]
		if center then
			center.set_badges = function(_, _, badges)
				badges[#badges + 1] = credit_badge(key)
			end
			if M.NEMESIS_INFO[key] then
				local ref = center.loc_vars
				center.loc_vars = function(self, info_queue, card)
					local vars = M.nemesis_vars(key, S.MATCH, S.VIEW)
					if vars then info_queue[#info_queue + 1] = { set = "Other", key = "current_nemesis", vars = vars } end
					if ref then return ref(self, info_queue, card) end
					return {}
				end
			end
		end
	end
end

-- ---- the stamp --------------------------------------------------------------------------------------------------------------------

-- The key of the card's CURRENT center (BMP reads the new center, not the old ability: a Glass card turned Steel stops being Balanced).
function M.center_key(card)
	local c = card and card.config
	if not c then return nil end
	return (c.center and c.center.key) or c.center_key
end

-- The card areas a marker can sit in, by NAME: a nil area (no shop open) must not end the walk.
local AREAS = { "jokers", "consumeables", "shop_jokers", "pack_cards", "hand", "play", "discard", "deck" }

local function each_card(fn)
	for i = 1, #AREAS do
		local area = G[AREAS[i]]
		local cards = area and area.cards
		if cards then
			for j = 1, #cards do fn(cards[j]) end
		end
	end
end

local function card_total() -- how many cards the areas hold: the dirty signal of a tick with no table in force
	local n = 0
	for i = 1, #AREAS do
		local area = G[AREAS[i]]
		local cards = area and area.cards
		if cards then n = n + #cards end
	end
	return n
end

-- The stamp of one tick: every card's flag = "its CURRENT center is in the table in force". Returns how many cards wear the marker after it.
-- No closure and no table: this is the walk a frame with a table in force pays.
M.stamped = 0 -- how many cards the walks worked out (a card already stamped for its center is only looked at): read by test/perf_gates_spec.lua
local function stamp(differs, flag)
	local worn = 0
	for i = 1, #AREAS do
		local area = G[AREAS[i]]
		local cards = area and area.cards
		if cards then
			for j = 1, #cards do
				local card = cards[j]
				local ability = card.ability
				if ability then
					local config = card.config
					local center = config and config.center
					-- on change (perffix): the flag is a function of the card's center and the table in force, and it lives in the ability table. A card
					-- stamped under this very center, ability table and card table has nothing to work out: three reads instead of two calls. A
					-- new card, a center changed in place (set_ability also replaces the ability table) and a new table in force all miss.
					if center ~= nil and card.bbr_stamp_center == center and card.bbr_stamp_ability == ability and card.bbr_stamp_differs == differs then
						if ability[flag] then worn = worn + 1 end
					else
						M.stamped = M.stamped + 1
						local want = messages.is_balanced(differs, M.center_key(card)) or nil -- M.reworked's answer, the table chosen once per tick
						if ability[flag] ~= want then ability[flag] = want end
						card.bbr_stamp_center, card.bbr_stamp_ability, card.bbr_stamp_differs = center, ability, differs
						if want then worn = worn + 1 end
					end
				end
			end
		end
	end
	return worn
end

-- What the last tick left behind (CLASS: per-frame polling that does the full work even when nothing changed).
--   clean_total  with NO table in force: the card count of the last walk that found every card unmarked; nil = a walk is owed. With no
--                table nothing can gain a marker, so a frame whose count equals it has nothing to clear and returns before any walk; a
--                card that arrives already marked (a loaded save) changes the count.
--   text_for / text_in  the card table and the descriptions table the box text was last synced for (the game REPLACES its localization
--                on a language change, and M.sync_card_text is idempotent per pair).
-- With a table in force the walk still runs every frame: a card's center changes in place (Glass turned Steel: no count, view or ruleset
-- change says so), and a shop reroll swaps N cards for N within one frame. It allocates nothing.
local clean_total, text_for, text_in
-- What messages.differs was last asked with, and its answer (perffix): the view table is replaced by every reply, so identity is the change signal.
local for_view, for_variant, for_ruleset, for_match, for_differs, for_table

function M.tick(done)
	if not (done and sticker and G and G.jokers) then return end
	if not centers_done then pcall(mark_centers) end
	local view, match, ruleset = S.VIEW, S.MATCH, S.RULESET
	local in_match = match and true or false
	local variant = type(view) == "table" and view.jokerVariant or nil
	local table_now = ctx.content.raw() -- the content table in force: a switch (content_store.activate) changes it with no view change
	if view ~= for_view or variant ~= for_variant or ruleset ~= for_ruleset or in_match ~= for_match or table_now ~= for_table then
		for_view, for_variant, for_ruleset, for_match, for_table = view, variant, ruleset, in_match, table_now
		for_differs = ctx.content.differs(view, ruleset, in_match) -- the table in force, chosen once per view / ruleset / match change
	end
	local differs = for_differs
	if differs == nil or next(differs) == nil then
		local total = card_total()
		if total == clean_total then return end
		stamp(nil, sticker.key) -- clears every marker
		clean_total = total
		return
	end
	clean_total = nil
	local other = G.localization and G.localization.descriptions and G.localization.descriptions.Other
	if differs ~= text_for or other ~= text_in then
		local ok = pcall(M.sync_card_text, other, differs, rawget(_G, "loc_parse_string"))
		if ok and other ~= nil and rawget(_G, "loc_parse_string") ~= nil then text_for, text_in = differs, other end -- (no parser yet: nothing was written, ask again)
	end
	stamp(differs, sticker.key)
end

ctx.on_leave(function() -- leaving the session: no card keeps a marker into the next screen
	clean_total, text_for, text_in = nil, nil, nil
	for_view, for_variant, for_ruleset, for_match, for_differs = nil, nil, nil, nil, nil
	if not (sticker and G and G.jokers) then return end
	pcall(each_card, function(card) card.bbr_stamp_ability = nil; if card.ability then card.ability[sticker.key] = nil end end)
end)

return M --@wrap
end --@wrap
