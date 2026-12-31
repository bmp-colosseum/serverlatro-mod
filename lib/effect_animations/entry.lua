-- Animation recipes for scoring steps (each chip, mult or money effect during scoring). Played by lib/player.lua.
-- Plain code and data; nothing runs at load. Each row is one call of the mod library's effect function.
--
-- Technical notes:
-- The per-step effect animations for scoring steps, played by lib/player.lua. Pure data and code: nothing runs at load except locals
-- and the return. `build` is called by present.effect_animations with the data tables present.lua owns (TOTALS_ONLY, the kind row).
--
-- A scoring entry is SMODS's own per-key step. An `effect` row is ONE call of SMODS.calculate_individual_effect (utils.lua:1299) with the
-- server's values; `running` is the server's total that the key's Scoring_Parameter:modify must land on (the player writes it from the
-- server). What SMODS queues for a key (how many readouts, the popup, their order, an edition popup's own table) is SMODS's and is not
-- written down here:
--   chips / mult / x_mult / x_chips   modify, then the numeric popup (GO:3972-4006 / :4023-4058); `edition` = its from_edition popup
--   chip_mod / mult_mod               modify alone: the readout of an entry whose popup is not that key's (a message, a joker's own reply)
--   message                           the popup alone (U:1356); `extra` is the effect table card_eval_status_text receives
-- SMODS has no key for a debuffed card's popup (U:2290 calls card_eval_status_text itself), a card-less play-area text (CE:445) or the
-- boss's hand rewrite (SE:646): each stays its one vanilla call. There is NO juice_card row: the popup juices its own card (CE:853), and
-- a joker's own pop before a per-card effect belongs to the play frame (lib/effect_animations/play.lua joker_juice_anchor, state_events.lua:705).
--
-- ctx fields this file reads (frozen shape, see present.lua): anchor, percent, plus the decisions the step builder already made
--   message   the popup text already resolved from the generated present table (nil = the kind's numeric popup)
--   colour    the messages / row colour NAME for a message popup (a G.C path; the player resolves it)
--   text_type the generated row's textType (chips / mult / x_mult / x_chips / debuff / extra / jokers)
--   totals    true when this entry also rewrites the HUD readout; quiet = true asks for that readout alone (the builder's totals step)
--   sound     true when the entry's row carries its own sound (a play-area text is then silent: CE:445)
--   sound_extra { sound, volume, pitch } of the row's sound style, set only for a popup with words on a card (merged into the popup's extra)
-- A popup `message` is a plain string, or { key = "a_chips", amount = 5 } for vanilla's own loc string (the player localizes it).
--

-- A message popup takes the stream's running percent (SMODS utils.lua:1359); design 2d bans nil, so a caller passing none gets the midpoint (CE:780).
local MESSAGE_PERCENT = 1.0
local QUIET = { chips = "chip_mod", mult = "mult_mod" } -- a parameter's modify-only key
local PARAM = { chips = "chips", mult = "mult", x_mult = "mult", x_chips = "chips" } -- a numeric popup key's parameter

local function has_anchor(a) return type(a) == "table" and (a.uid ~= nil or a.slot ~= nil) end
local function num(v) return tonumber(v) or v end

-- `_fill` is the shared flow signature (present.effect_animations passes fill to every flow); this flow computes its rows.
local function build(entry, ctx, _fill, data)
	ctx = ctx or {}
	local rows = {}
	local kind, amount, origin, phase = entry.kind, tonumber(entry.amount), entry.origin, entry.phase
	local style, anchor, message = data.kind_style(entry.kind), ctx.anchor or {}, ctx.message
	local only = ctx.totals and data.TOTALS_ONLY and data.TOTALS_ONLY[kind] or nil
	local running = tonumber(only == "chips" and entry.runningChips or only == "mult" and entry.runningMult or nil)
	local cite = only == "chips" and "GO:4010-4014" or "GO:4062-4066"
	if ctx.totals and not only then
		-- both keys at once: the boss's rewrite is vanilla's own call (state_events.lua:646; `modded` plays the blind's debuff-UI juice,
		-- Blind:juice_up and the tarot2 pair, common_events.lua:567-575; vanilla passes no delay key)
		local boss = kind == "BOSS_MODIFY"
		rows[1] = { game_call = "hand_text", config = boss and { cue = "boss_modify", modded = true } or { delay = 0 },
			vals = { chips = num(entry.runningChips), mult = num(entry.runningMult) }, cite = boss and "SE:646" or "back.lua:129" }
	end
	local mod, ttype = style.mod, ctx.text_type or style.type or "extra"
	local edition = origin == "EDITION" and (phase == "JOKER_MAIN" or phase == "PLAYED")
	-- a joker's own scoring reply and an edition speak vanilla's loc string with the *_mod flag (SE:914, SE:756-776), not the bare number
	local own = message == nil and amount ~= nil and mod ~= nil and (edition or (origin == "JOKER" and (phase == "JOKER_MAIN" or phase == "OTHER_JOKER")))
	if running ~= nil and not ctx.quiet and message == nil and amount ~= nil and ((own and edition) or (not own and PARAM[ttype] == only)) then
		rows[#rows + 1] = { game_call = "effect", key = own and style.type or ttype, amount = amount, running = running, card = anchor,
			percent = ctx.percent or 0, edition = own or nil, cite = cite }
		return rows
	end
	if running ~= nil then rows[#rows + 1] = { game_call = "effect", key = QUIET[only], amount = 0, running = running, cite = cite } end
	if ctx.quiet then return rows end
	local function say(extra, percent, c) return { game_call = "effect", key = "message", card = anchor, percent = percent, extra = extra, cite = c } end
	if message ~= nil and not has_anchor(anchor) and type(message) == "string" then
		-- no card to anchor on (Not Allowed!, Balanced!): vanilla's play-area text, silent when the row's own sound plays (CE:445)
		rows[#rows + 1] = { game_call = "play_area_status_text", text = message, silent = ctx.sound == true, cite = "CE:445" }
	elseif own then
		-- the *_mod flag picks sound + colour, edition = true plays foil2 in DARK_EDITION (CE:854-873)
		local extra = { message = { key = amount < 0 and (mod.key .. "_minus") or mod.key, amount = math.abs(amount) }, edition = edition or nil,
			colour = edition and phase == "PLAYED" and "DARK_EDITION" or mod.colour }
		extra[mod.flag] = math.abs(amount)
		rows[#rows + 1] = say(extra, ctx.percent or 0, "SE:914")
	elseif message ~= nil then
		-- the stream's running percent (SMODS utils.lua:1359); the fixed midpoint only when the caller passes none
		local colour = type(ctx.colour) == "string" and ctx.colour ~= "" and ctx.colour or nil
		local extra = { message = message, colour = colour, delay = tonumber(ctx.delay) }
		-- the row's sound rides the popup: SMODS's extra.sound / volume / pitch replace generic1 (better_calc.toml:1482-1484)
		for k, v in pairs(ctx.sound_extra or {}) do extra[k] = v end
		rows[#rows + 1] = say(extra, tonumber(ctx.percent) or MESSAGE_PERCENT, "U:1356")
	else
		-- a kind with neither a scoring key nor a message is a bare popup; vanilla's 'debuff' carries no amount (CE:815)
		rows[#rows + 1] = { game_call = "cest", card = anchor, type = ttype, amount = ttype ~= "debuff" and (amount or entry.amount) or nil,
			percent = ctx.percent or 0, cite = ttype == "debuff" and "CE:815" or "CE:809-858" }
	end
	return rows
end

-- The cited seed rows: the shapes `build` emits, one per variant (the generic test/effect_animations_spec.lua walks them for the cite + game call
-- allowlist checks); test/effect_animations_entry_spec.lua pins `build`'s real output.
local function key(name, extra)
	return { game_call = "effect", key = name, amount = "$entry.amount", running = "$entry.runningMult", card = "$ctx.anchor", percent = "$ctx.percent",
		edition = extra, cite = "GO:4062-4066" }
end
local SEEDS = {
	NUMERIC = { key("chips"), key("mult"), key("x_mult"), key("x_chips"), key("mult", true) },
	QUIET = { { game_call = "effect", key = "mult_mod", amount = 0, running = "$entry.runningMult", cite = "GO:4062-4066" } },
	MESSAGE = { { game_call = "effect", key = "message", card = "$ctx.anchor", percent = MESSAGE_PERCENT, extra = { message = "$ctx.message", colour = "$ctx.colour" }, cite = "U:1356" } },
	JOKER = { { game_call = "effect", key = "message", card = "$ctx.anchor", percent = "$ctx.percent", extra = { message = "$ctx.message", mult_mod = "$entry.amount", colour = "MULT" }, cite = "SE:914" } },
	BOSS_MODIFY = { { game_call = "hand_text", config = { cue = "boss_modify", modded = true }, vals = { mult = "$entry.runningMult", chips = "$entry.runningChips" }, cite = "SE:646" } },
	DEBUFF = { { game_call = "cest", card = "$ctx.anchor", type = "debuff", percent = "$ctx.percent", cite = "CE:815" } },
	NOT_ALLOWED = { { game_call = "play_area_status_text", text = "$ctx.message", silent = false, cite = "CE:445" } },
}

local function flatten(by)
	local names, out = {}, {}
	for name in pairs(by) do names[#names + 1] = name end
	table.sort(names)
	for _, name in ipairs(names) do
		for _, row in ipairs(by[name]) do out[#out + 1] = row end
	end
	return out
end

return { rows = flatten(SEEDS), build = build }
