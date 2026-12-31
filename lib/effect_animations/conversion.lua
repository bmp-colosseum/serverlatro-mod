-- Animation recipe for the chain of card conversions that is still described as data (Sigil / Ouija style).
-- The other conversions call the game's own code. Plain data rows.
--
-- Technical notes:
-- The conversion chain that is still written as rows. Pure data. The highlighted-card Tarot chain (card.lua:1101-1151) and the seal
-- block (:1178-1191) are NOT here: the player calls vanilla's own function for them (lib/basic_animations.lua use_show, lovely
-- use.show_* / use.seal_*). What is left is Sigil / Ouija (the SMODS fork's use function, the retired fork game_object.lua:2469-2517; it is
-- not a lovely target).
-- The seed rows are ONE card's worth; `build` expands them over ctx.cards with vanilla's percents (card.lua:1107, :1147).
local OPEN = { game_call = "event", trigger = "after", delay = 0.4, cite = "card.lua:1102-1105", rows = {
	{ game_call = "play_sound", cue = "convert_start", cite = "card.lua:1103" },
	{ game_call = "juice_up", card = "$ctx.anchor", scale = 0.3, rot_amount = 0.5, cite = "card.lua:1104" },
} }
local FLIP_IN = { game_call = "event", trigger = "after", delay = 0.15, cite = "card.lua:1108", rows = {
	{ game_call = "flip_card", card = "$ctx.card", cite = "card.lua:1108" },
	{ game_call = "play_sound", cue = "convert_flip", pitch = "$ctx.percent", cite = "card.lua:1108" },
	{ game_call = "juice_up", card = "$ctx.card", scale = 0.3, rot_amount = 0.3, cite = "card.lua:1108" },
} }
-- a bare event: no delay(0.2) ahead of it, and no `after 0.2` / unhighlight_all before the closing delay(0.5) (card.lua:1227-1263)
local RESTAMP = { game_call = "event", trigger = "immediate", cite = "card.lua:1227-1263", rows = {
	{ game_call = "restamp_card", card = "$ctx.card", sc = "$ctx.sc", cite = "card.lua:1227-1263" },
} }
local FLIP_BACK = { game_call = "event", trigger = "after", delay = 0.15, cite = "card.lua:1148", rows = {
	{ game_call = "flip_card", card = "$ctx.card", cite = "card.lua:1148" },
	{ game_call = "play_sound", cue = "convert_back", pitch = "$ctx.percent", cite = "card.lua:1148" },
	{ game_call = "juice_up", card = "$ctx.card", scale = 0.3, rot_amount = 0.3, cite = "card.lua:1148" },
} }
local CLOSE = { game_call = "delay", 0.5, cite = "card.lua:1262" }
-- Cards the use destroys in the middle of the flips (the MP Ouija, BMP ouija.lua:60-62): every held card flips in, delay(0.2), the victims
-- dissolve, delay(0.3), only the survivors convert and flip back. `ctx.gone[i]` marks card i a victim; with none, the chain is vanilla's.
local LEAD = { game_call = "delay", 0.2, cite = "ouija.lua:60" }
local LEAVE = { game_call = "event", trigger = "immediate", cite = "ouija.lua:61", rows = {
	{ game_call = "dissolve", card = "$ctx.card", cite = "ouija.lua:61" },
} }
local TAIL = { game_call = "delay", 0.3, cite = "ouija.lua:62" }
local rows = { OPEN, FLIP_IN, RESTAMP, FLIP_BACK, CLOSE } -- every seed row, for the specs that walk `flow.rows`
local function build(entry, ctx, fill)
	local cards = ctx.cards
	if type(cards) ~= "table" or #cards == 0 then return fill(rows, entry, ctx or {}) end
	local n = #cards
	local gone, any_gone = ctx.gone or {}, false
	for i = 1, n do if gone[i] then any_gone = true end end
	local function per_card(seed, percent_of, keep)
		local out = {}
		for i, card in ipairs(cards) do
			if keep == nil or keep(i) then
				local scoped = setmetatable({ card = card, sc = ctx.scs and ctx.scs[i], percent = percent_of and percent_of(i) }, { __index = ctx })
				out[#out + 1] = fill({ seed }, entry, scoped)[1]
			end
		end
		return out
	end
	local function survives(i) return not gone[i] end
	local out = fill({ OPEN }, entry, ctx)
	local function add(list) for _, r in ipairs(list) do out[#out + 1] = r end end
	add(per_card(FLIP_IN, function(i) return 1.15 - (i - 0.999) / (n - 0.998) * 0.3 end))
	if any_gone then
		add(fill({ LEAD }, entry, ctx))
		add(per_card(LEAVE, nil, function(i) return gone[i] == true end))
		add(fill({ TAIL }, entry, ctx))
	end
	add(per_card(RESTAMP, nil, survives))
	add(per_card(FLIP_BACK, function(i) return 0.85 + (i - 0.999) / (n - 0.998) * 0.3 end, survives))
	add(fill({ CLOSE }, entry, ctx))
	return out
end

return { rows = rows, leave_rows = { LEAD, LEAVE, TAIL }, build = build }
