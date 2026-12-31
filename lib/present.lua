-- Turns one server step into a list of game calls to make (step -> which recipe file -> rows).
-- Pure data in and out. lib/player.lua then plays the rows.
--
-- Technical notes:
-- The pure dispatcher that turns one server step into a list of game_call rows (step -> flow_of -> the flow file's `build`). Plain data in,
-- plain data out: no G, no SMODS, no clock, nothing at chunk scope but locals and the return. lib/player.lua plays the built rows through
-- F.game_call.
--
-- A row is `{ game_call = "<name>", <named args>, cite = "<file:line>", unless = "<path>", only = "<path>" }`. Args may be "$entry.field" /
-- "$ctx.field" path strings, which `fill` replaces with the value at build time. `unless` / `only` gate a row on a path being falsy /
-- truthy (the level rows that play only outside a play). `game_call` names one adapter of F.game_call in serverlatro.lua; FIELDS below
-- is the closed allowlist of section 3b of the design and check_row enforces
-- it.
--
-- ctx shape (documentation only; flows read what they need, nothing enforces the list): area, index, n, rep, percent,
-- prev = {chips, mult}, pre_view, view, hand_levels, inplay, anchor, plus the planner's resolved popup decisions: message, colour,
-- text_type, totals, sound.
-- This file also owns the DECLARED data for the player: CUES (the cue table), TOTALS_KIND / TOTALS_ONLY. lib/player.lua re-exports them
-- (M.CUES) so test/cue_coverage_spec.lua keeps pinning one table.
--


-- The style table lives in lib/present_style.lua (split out for headroom under the line cap). The mod's ctx.load_lib passes ITSELF as the
-- chunk's argument; a bare run (a spec's dofile / loadfile) passes none and reads the sibling file next to this one.
local function load_style(load_lib)
	if load_lib then return load_lib("lib/present_style.lua") end
	local dir = debug.getinfo(1, "S").source:match("^@(.*[/\\])") or ""
	return dofile(dir .. "present_style.lua")
end
local Style = load_style(...)

-- ---- the cue table (DECLARED, one owner) ---------------------------------------------------------------------------------------
-- Every server-driven presentation must have a decision about its sound / feedback: a cue, or an explicit `silent = <reason>`.
-- test/cue_coverage_spec.lua pins the kind lists the server can send (ReplayEntry.Kind, WireEvent.Kind / Cause, the generated
-- present.primitives) and fails when one has no entry here, so a new kind or primitive cannot ship without a decision.
-- Cue fields: sound = the play_sound code(s) heard; via = who plays it ("native" = the vanilla function the primitive calls,
-- "row" = STYLE.row_sound[kind], heard through STYLE.sound inside the op's own visual event (a popup with words on a card: vanilla's own flag), "player" = this module); popup = the visible feedback; juice = the
-- anchor juices. A kind entry with via = "primitive" takes its cue from CUES.primitive[<the primitive its PRESENT row names>].
local CUES = {
	-- vanilla card_eval_status_text(type): common_events.lua:809-858 (numeric types own their sound, M.emit never adds one);
	-- x_chips is SMODS's (src/game_object.lua:738 registers the xchips sound; src/game_object.lua:3991 the x_chips calc key)
	text_type = {
		chips = { sound = "chips1", popup = "+N Chips" }, mult = { sound = "multhit1", popup = "+N Mult" },
		x_mult = { sound = "multhit2", popup = "xN Mult" }, x_chips = { sound = "xchips", popup = "xN Chips" },
		dollars = { sound = "coin3", popup = "+$N" }, debuff = { sound = "cancel", popup = "Debuffed!" },
		extra = { sound = "generic1", popup = "message text" },
	},
	kind = {
		CHIPS = { via = "native", sound = "chips1", popup = "+N Chips", juice = true },
		MULT = { via = "native", sound = "multhit1", popup = "+N Mult", juice = true },
		XCHIPS = { via = "native", sound = "xchips", popup = "xN Chips", juice = true },
		XMULT = { via = "native", sound = "multhit2", popup = "xN Mult", juice = true },
		POWMULT = { via = "row", popup = "^N Mult" }, -- sound: built from STYLE.sound below
		DOLLARS = { via = "native", sound = "coin3", popup = "+$N", juice = true },
		RETRIGGER = { via = "native", sound = "generic1", popup = "Again!", juice = true },
		DESTROY = { via = "primitive" },
		COPY = { via = "primitive" },
		MUTATE = { via = "primitive" },
		CREATE = { via = "primitive" },
		LEVELUP = { via = "primitive" },
		ASTEROIDS = { via = "primitive" },
		DISCARDS = { via = "primitive" },
		INFO = { silent = "bookkeeping entry; the hand-name cue is the game's own evaluate_play line, not the entry" },
		DEBUFF = { via = "native", sound = "cancel", popup = "Debuffed!", juice = true },
		BOSS_MODIFY = { via = "primitive" },
		MESSAGE = { via = "native", sound = "generic1", popup = "message text", juice = true },
		FINAL_SCORE = { via = "primitive" },
		NOT_ALLOWED = { via = "row", popup = "Not Allowed!" },
		BALANCE = { via = "row", popup = "Balanced!" }, -- sound: built from STYLE.sound below
		HOOK_DISCARD = { via = "primitive" },
		HAND_SIZE = { via = "native", sound = "generic1", popup = "+/-N Hand Size", juice = true },
		HANDS = { via = "native", sound = "generic1", popup = "+N Hands", juice = true },
		TAG_GRANTED = { silent = "no scoring-stream effect_animation: the tag steps play the grant with the tag style (lib/hooks/tags.lua M.tag_steps)" },
		TAG_CONSUMED = { silent = "no scoring-stream effect_animation: the tag steps play the pop with the tag style (lib/hooks/tags.lua M.tag_steps)" },
		BOSS_REROLLED = { silent = "no scoring-stream effect_animation: the blind-select render voices the boss swap (phase 6 P5a)" },
	},
	-- the WireEvents no entry claimed (a2 rule 3); DESTROYED is keyed by cause
	event = {
		CREATED = { via = "primitive" },
		CHANGED = { via = "primitive" },
		LEVEL = { via = "primitive" },
		MONEY = { via = "primitive" },
		DESTROYED = { SOLD = { silent = "the sell button's own native cue (the sell_card func) already played" },
			USED = { via = "primitive" }, EFFECT = { via = "primitive" } },
	},
	-- what each primitive itself voices (the BASIC ANIMATION table below, plus the play frame's registered ones)
	primitive = {
		text = { via = "native", sound = "per text_type", popup = "card_eval_status_text / play_area_status_text" },
		juice = { via = "player", juice = true },
		totals = { silent = "update_hand_text with no sound field: a silent HUD number change (the cue is the kind's text)" },
		ease = { via = "native", popup = "counter tick", silent_sound = "ease_dollars / ease_discard play no sound of their own here; the round-score ease is a queued chips2 plus a non-blocking 0.5 s round-score ease (state_events.lua:1037-1051)" },
		materialize = { via = "native", sound = "start_materialize / create: vanilla's own", popup = "card appears" },
		dissolve = { via = "native", sound = "start_dissolve: whoosh2 + crumple1-5 (card.lua:2515-2516); Glass shatter: glass1-6 + generic1 (card.lua:2456-2457)", popup = "card leaves" },
		discard = { via = "native", sound = "draw_card's own card move", popup = "card to the discard pile" },
		-- a Tarot's hand-card conversion (origin CONSUMABLE, rank / suit / enhancement) is the player's: tarot1, card1 flips, tarot2 flips
		-- back (card.lua:1101-1152); any other restamp voices through set_ability / set_edition's own
		restamp = { via = "native", sound = "set_ability / set_edition's own; a Tarot conversion: tarot1, card1 per flip, tarot2 per flip back", juice = true, popup = "card changes identity" },
		-- the level-up cadence (level_up_hand's non-instant branch): the codes M.BASIC_ANIMATION.level plays, in order open, effect animation x3, close, reset
		level = { via = "player", popup = "hand-level count-up", juice = true,
			open = "button", effect_animation = "tarot1", close = "button", reset = "button" },
		none = { silent = "an explicit no-op row (INFO, a SOLD event): nothing to voice" },
		-- registered by other modules through M.register_primitive (the play frame); owners voice them, declared here so a decision exists
		sink = { via = "native", sound = "the play frame's card-sink move", popup = "played cards sink" },
		-- still named by the server's generated primitive list; the game's own evaluate_play plays them now, so no mod primitive is registered
		rise = { via = "native", sound = "evaluate_play's own card-rise move", popup = "played cards rise" },
		hand_name = { via = "native", sound = "evaluate_play's own update_hand_text", popup = "hand name text" },
		total = { via = "native", sound = "evaluate_play's own update_hand_text", popup = "running total" },
		total_clear = { via = "native", sound = "evaluate_play's own update_hand_text", popup = "total reset" },
		hook_discard = { via = "native", sound = "draw_card's own card move", popup = "Hook discards a card" },
		create_text = { via = "native", sound = "card_eval_status_text extra: generic1", popup = "created-card text" },
	},
}
-- CUES is BUILT from the run-time table (STYLE.sound), never written twice: a `via = "row"` kind takes its sound from STYLE.row_sound, and
-- CUES.sound lists every STYLE.sound entry (the code, pitch, volume and vanilla line it is heard with). This is the one answer to
-- "which sound, when, from which vanilla line".
local function build_cues()
	for kind, e in pairs(CUES.kind) do
		if e.via == "row" then
			local key = Style.sound_of_kind(kind)
			e.sound = key ~= nil and Style.STYLE.sound[key].name or nil
		end
	end
	CUES.sound = {}
	for key, s in pairs(Style.STYLE.sound) do
		CUES.sound[key] = { sound = s.name, pitch = s.pitch, volume = s.volume, moment = s.moment, cite = s.cite }
	end
	return true
end
local CUES_BUILT = build_cues()
-- Kinds whose running chips/mult are shown through update_hand_text (the server's values, never summed natively).
local TOTALS_KIND = { CHIPS = true, MULT = true, XCHIPS = true, XMULT = true, POWMULT = true, BOSS_MODIFY = true, BALANCE = true }
-- Which of the two readouts a kind rewrites: vanilla calls update_hand_text with the changed one alone (state_events.lua:707 chips,
-- :715 mult, :885/:894 edition chips / mult, :913 a joker's own, `false` for the one it did not touch). A kind absent here
-- (BOSS_MODIFY, BALANCE) rewrites both.
local TOTALS_ONLY = { CHIPS = "chips", XCHIPS = "chips", MULT = "mult", XMULT = "mult", POWMULT = "mult" }


-- Kind -> flow file. Every ReplayEntry Kind is either here or in KIND_NONE (the spec proves the union is total).
local KIND_FLOW = {
	CHIPS = "entry", MULT = "entry", XCHIPS = "entry", XMULT = "entry", POWMULT = "entry", RETRIGGER = "entry",
	MESSAGE = "entry", MUTATE = "entry", DEBUFF = "entry", NOT_ALLOWED = "entry", BOSS_MODIFY = "entry",
	DOLLARS = "money", LEVELUP = "level", BALANCE = "balance", CREATE = "create", COPY = "create", DESTROY = "eaten",
}

-- Kinds that play no effect_animation here, each with the reason (design 2d).
local KIND_NONE = {
	FINAL_SCORE = "no effect_animation: play.lua row 6 eases the round score to the reply view's chips (SE:1044)",
	INFO = "none: carries no presentation, only the in-play marker",
	ASTEROIDS = "none in the planner: effect_animations.asteroid rows are built from the entry by F.asteroid_ops (hooks/consumables.lua) and play as a text op (BMP asteroid.lua:42-65 use, game_state.lua:17-52 launch)",
	DISCARDS = "unchanged VIEW-fed path (hand counters)",
	HAND_SIZE = "unchanged VIEW-fed path (hand size server write)",
	HANDS = "none here: the blind-select walk voices it (lib/calc.lua, setting_blind: Burglar eases the hands and speaks inside vanilla calculate, card.lua:2907-2915)",
	HOOK_DISCARD = "unchanged VIEW-fed path (hand.lua Hook discard)",
	TAG_GRANTED = "none here: the tag steps play it with the tag style (lib/hooks/tags.lua M.tag_steps)",
	TAG_CONSUMED = "none here: the tag steps play it with the tag style (lib/hooks/tags.lua M.tag_steps)",
	BOSS_REROLLED = "none here: the blind-select render voices it (phase 6 P5a)",
}
-- The callouts whose text carries a number (the entry's `amount`: the NEW total or the counter delta), by the entry's MESSAGE / Kind: vanilla's own
-- variable loc key (localize{type='variable'}). Keyed by message and kind, never by joker; colour / juice / delay / queued are the STYLE section's below.
--   XMULT_UP: SMODS.scale_card message_key 'a_xmult', default colour G.C.FILTER (card.lua:2898-2903, the retired Steamodded fork utils.lua:3407-3411)
--   MULT_UP : the Dagger's scaling_message a_mult, G.C.RED, no_juice (card.lua:2971-2975)
--   REMAINING: the Perishable sticker's remaining rounds (card.lua :2655 a_remaining, the sticker pass is the player's step): not a joker row
local VARIABLE_MESSAGE = {
	XMULT_UP = { key = "a_xmult" }, MULT_UP = { key = "a_mult" }, XMULT_MINUS = { key = "a_xmult_minus" }, MULT_MINUS = { key = "a_mult_minus" },
	CHIPS_MINUS = { key = "a_chips_minus" }, HAND_SIZE_MINUS = { key = "a_handsize_minus" }, REMAINING = { key = "a_remaining" },
}
local COUNTER_MESSAGE = { HANDS = "a_hands" } -- a counter's own variable words (Burglar's a_hands, no colour, card.lua:2911)
-- A message that is the amount itself as plain text (Seltzer's countdown, card.lua pinned dump :4012-4016: message = self.ability.extra..'')
local AMOUNT_TEXT = { COUNT = true }

-- ---- the kind row: HOW one ReplayEntry Kind is shown (DECLARED, one owner; read through kind_style(kind)) --------------------------------
--   type     card_eval_status_text's eval type for the kind's own popup (absent = a bare "extra" popup)
--   mod      { loc key, the presentation-only *_mod flag, the base colour name } of a joker's / an edition's numeric popup
--   unpitched  vanilla voices it with no percent argument (SMODS utils.lua:2290 card_eval_status_text(card, 'debuff'); state_events.lua:1013
--            play_area_status_text): the popup pitches from its own random 0.9-1.1 and the running percent does not move
--   juiced   a joker's per-card step of this kind juices the JOKER before the status text lands on the scored / held card
--            (juice_card(effects[ii].card), state_events.lua:703-752; MESSAGE is vanilla's `extra` effect, :734-735; XCHIPS the looks-like copy of x_mult)
--   joker_says  the phases in which a joker's entry of this kind is its OWN reply: it eases first and returns a '$n' MESSAGE through the
--            'jokers' path (state_events.lua:914; To Do List card.lua:3491-3499, Matador :2737 / :3720). In any other phase it is the card's
--            own money, the 'dollars' popup on that card (Golden Ticket :3154, Business Card :3180, Rough Gem :3228, Reserved Parking :3314)
--   silent_origin  origin -> why vanilla raises NO popup there (a JOKER's hand-size message, Turtle Bean's, is a MESSAGE entry and speaks)
--   planner  an "entry"-flow kind whose op the planner shapes itself; every other "entry" kind is `migrated` (voiced by present.effect_animations)
local KIND_STYLE = {
	CHIPS = { type = "chips", juiced = true, mod = { key = "a_chips", flag = "chip_mod", colour = "CHIPS" } },
	MULT = { type = "mult", juiced = true, mod = { key = "a_mult", flag = "mult_mod", colour = "MULT" } },
	XMULT = { type = "x_mult", juiced = true, mod = { key = "a_xmult", flag = "Xmult_mod", colour = "MULT" } },
	XCHIPS = { type = "x_chips", juiced = true }, MESSAGE = { type = "extra", juiced = true }, RETRIGGER = { type = "jokers" },
	DEBUFF = { type = "debuff", unpitched = true }, NOT_ALLOWED = { unpitched = true },
	DOLLARS = { juiced = true, joker_says = { BEFORE = true, JOKER_MAIN = true, AFTER = true } },
	HAND_SIZE = { silent_origin = { CONSUMABLE = "CardArea:change_size has no popup (Ouija card.lua:1256, Ectoplasm :1496)" } },
	MUTATE = { planner = true }, BOSS_MODIFY = { planner = true },
}
local NO_STYLE = {}
local function kind_style(kind) return KIND_STYLE[kind] or NO_STYLE end
local function migrated(kind) return KIND_FLOW[kind] == "entry" and not kind_style(kind).planner end

-- Which flow file voices an entry. MUTATE inside a conversion group (ctx.conversion) is the conversion flow.
local function flow_of(entry, ctx)
	local kind = entry and entry.kind
	if kind == "MUTATE" and ctx and ctx.conversion then return "conversion" end
	return KIND_FLOW[kind]
end

-- The closed field allowlist (design 3b). Per game call: the row keys it may carry besides game_call/cite/unless/only.
local ROW_KEYS = {
	cest = { card = true, type = true, amount = true, percent = true, extra = true },
	effect = { card = true, key = true, amount = true, running = true, percent = true, edition = true, extra = true },
	juice_card = { card = true },
	hand_text = { config = true, vals = true },
	ease_dollars = { amount = true, instant = true },
	ease_colour = { target = true, colour = true, duration = true },
	ui_colour_reset = {},
	-- major "used" = the consumable being used (a use style's words sit ON it, card.lua:1821-1830): `plain` text is already words,
	-- `backdrop` a G.C path, `in_pack` the align / offset while a pack is open, `silent` no sound of the text's own
	attention_text = { text = true, scale = true, hold = true, align = true, offset = true, major = true,
		plain = true, backdrop = true, in_pack = true, silent = true },
	play_sound = { cue = true, code = true, pitch = true, volume = true }, -- an authored row names a `cue` (a STYLE.sound key); `code` is what the resolver (present_style resolve_row) writes from it. pitch / volume: a value the row computes at play time
	juice_up = { card = true, scale = true, rot_amount = true },
	delay = { [1] = true },
	highlight_card = { card = true, percent = true, dir = true },
	juice_up_blind = {},
	play_area_status_text = { text = true, silent = true },
	-- `real`: the delay is real seconds whatever the game speed (vanilla's `delay = 0.06*G.SETTINGS.GAMESPEED`, card.lua:1831)
	event = { trigger = true, delay = true, blocking = true, blockable = true, no_delete = true, rows = true, real = true, at_once = true },
	-- round 2 (reviewer finding 1): the adapters design 2c/2d rows need beyond the first closed set (each cited at its adapter).
	interrupt_pulse = { on = true },
	materialize = { card = true, area = true },
	flip_card = { card = true },
	restamp_card = { card = true, sc = true },
	set_seal = { card = true, sc = true },
	juice_until = { card = true, view = true },
	active_view = { view = true },
	unhighlight_all = {},
	tilt = { card = true },
	pinch = { card = true },
	remove_card = { card = true },
	dissolve = { card = true, time = true }, -- another card's target leaves: Card:start_dissolve in the default colours (lib/effect_animations/slice.lua)
	boss_disable = {}, -- the blind's own disable effect animation (Blind:disable's visuals from the server's status; lib/effect_animations/boss_disable.lua)
	-- a joker's round-start counter move (lib/effect_animations/counter.lua): vanilla's own eases with the server's amounts, then the reply view's counters
	ease_discard = { amount = true, instant = true, silent = true },
	ease_hands = { amount = true, instant = true },
	queue_counters = {},
	-- a playing card a joker makes into the hand (lib/effect_animations/hand_create.lua, lib/effect_animations/copy.lua): built from the server's hand row and laid hidden
	-- (`into` = the anchor later rows speak on; `unsealed` = its seal lands by a set_seal row), its entrance, the hand's order
	hand_card = { row = true, into = true, unsealed = true, made_in = true },
	start_materialize = { card = true, colour = true },
	cleanup_hand = {},
	-- a joker / consumable copy through the ONE create op (lib/effect_animations/copy.lua): `info` = the creating site
	create_card = { uid = true, key = true, info = true },
}
-- Types 3b gives each field (checked on a BUILT row; nil passes, a wrong type does not).
local NUMBER_KEYS = { "scale", "hold", "pitch", "volume", "rot_amount", "delay", "percent", "duration" }
local BOOLEAN_KEYS = { "blocking", "blockable", "no_delete", "instant", "silent", "on", "modded", "plain", "real", "at_once", "unsealed" }
-- `needs` = an anchor an earlier row of the flow fills (hand_card's `into`): the row is skipped when the anchor is still empty as it plays
local META_KEYS = { game_call = true, cite = true, unless = true, only = true, needs = true }

local CEST_TYPES = { chips = true, mult = true, x_mult = true, x_chips = true, dollars = true, debuff = true, jokers = true, extra = true }
local EFFECT_KEYS = { chips = true, mult = true, x_mult = true, x_chips = true, chip_mod = true, mult_mod = true, message = true, dollars = true }
local CEST_EXTRA = { message = true, colour = true, edition = true, delay = true, instant = true, no_juice = true, focus = true,
	chip_mod = true, mult_mod = true, Xmult_mod = true, sound = true, volume = true, pitch = true }
local HAND_CONFIG = { delay = true, immediate = true, nopulse = true, modded = true, cue = true, sound = true, volume = true, pitch = true } -- an authored config names a `cue` (a STYLE.sound key); sound / volume / pitch are what the resolver (present_style resolve_row) writes from it
local HAND_VALS = { handname = true, chips = true, mult = true, level = true, StatusText = true, chip_total = true }
local COLOUR_TARGETS = { UI_CHIPS = true, UI_MULT = true }
local COLOURS = { balanced = true, BLUE = true, RED = true }
local BACKDROPS = { ["SECONDARY_SET.Tarot"] = true }
local EVENT_TRIGGERS = { after = true, immediate = true, before = true }

local function is_path(v) return type(v) == "string" and v:sub(1, 1) == "$" end

-- Resolve "entry.amount" / "ctx.prev.chips" against the two roots.
local function lookup(path, entry, ctx)
	local v
	local first = true
	for part in path:gmatch("[^%.]+") do
		if first then
			if part == "entry" then v = entry elseif part == "ctx" then v = ctx else return nil end
			first = false
		else
			if type(v) ~= "table" then return nil end
			v = v[part]
		end
	end
	return v
end

local function copy_fill(v, entry, ctx)
	if is_path(v) then return lookup(v:sub(2), entry, ctx) end
	if type(v) ~= "table" then return v end
	local out = {}
	for k, x in pairs(v) do
		if k ~= "unless" and k ~= "only" then out[k] = copy_fill(x, entry, ctx) end
	end
	return out
end

-- A flow's `build`: deep-copy its seed rows, drop the rows an `unless` / `only` gate excludes, replace "$path" strings.
local function fill(rows, entry, ctx)
	local out = {}
	for _, row in ipairs(rows) do
		local skip = false
		if row.unless ~= nil and lookup(row.unless, entry, ctx) then skip = true end
		if row.only ~= nil and not lookup(row.only, entry, ctx) then skip = true end
		if not skip then
			local built = copy_fill(row, entry, ctx)
			if type(built.rows) == "table" then built.rows = fill(row.rows, entry, ctx) end
			out[#out + 1] = Style.resolve_row(built) -- a built row is playable by ANY executor: its cue is resolved here
		end
	end
	return out
end

local function has_key(t, name)
	if type(t) ~= "table" then return false end
	for k, v in pairs(t) do
		if k == name or v == name then return true end
		if type(v) == "table" and has_key(v, name) then return true end
	end
	return false
end

-- Validate one row against the closed allowlist; returns nil when fine, else a reason string. `built` = a build output
-- (path strings already replaced), where a cest percent must be a real number, never nil (CE:780 would draw math.random).
local function check_row(row, built)
	if type(row) ~= "table" then return "row is not a table" end
	local keys = ROW_KEYS[row.game_call]
	if not keys then return "unknown game call " .. tostring(row.game_call) end
	if type(row.cite) ~= "string" or row.cite == "" then return row.game_call .. ": row has no cite" end
	for k in pairs(row) do
		if not (META_KEYS[k] or keys[k]) then return row.game_call .. ": field " .. tostring(k) .. " is not on the allowlist" end
	end
	if has_key(row, "h_x_mult") then return row.game_call .. ": h_x_mult is not a key in this version" end
	local game_call = row.game_call
	if built then
		for _, k in ipairs(NUMBER_KEYS) do
			if row[k] ~= nil and type(row[k]) ~= "number" then return game_call .. ": " .. k .. " is not a number" end
		end
		for _, k in ipairs(BOOLEAN_KEYS) do
			if row[k] ~= nil and type(row[k]) ~= "boolean" then return game_call .. ": " .. k .. " is not a boolean" end
		end
	end
	if game_call == "cest" or game_call == "effect" then
		if game_call == "cest" and not CEST_TYPES[row.type] then return "cest: type " .. tostring(row.type) .. " is not on the allowlist" end
		if game_call == "effect" and not EFFECT_KEYS[row.key] then return "effect: key " .. tostring(row.key) .. " is not on the allowlist" end
		if row.percent == nil and (game_call == "cest" or row.card ~= nil) then return game_call .. ": percent is nil" end
		if built and row.percent ~= nil and type(row.percent) ~= "number" then return game_call .. ": percent is not a number" end
		if type(row.extra) == "table" then
			for k in pairs(row.extra) do
				if not CEST_EXTRA[k] then return game_call .. ": extra." .. tostring(k) .. " is not on the allowlist" end
				if (k == "chip_mod" or k == "mult_mod" or k == "Xmult_mod") and row.type ~= "jokers" and row.type ~= "extra" and row.key ~= "message" then
					return "cest: extra." .. k .. " only on a jokers/extra cest"
				end
			end
		end
	elseif game_call == "hand_text" then
		for k, v in pairs(row.config or {}) do
			if not HAND_CONFIG[k] then return "hand_text: config." .. tostring(k) .. " is not on the allowlist" end
			if k == "cue" and not Style.STYLE.sound[v] then return "hand_text: cue " .. tostring(v) .. " is not a STYLE.sound entry" end
			if k == "sound" and (not built or not Style.sound_names()[v]) then return "hand_text: config.sound is written by the resolver only (name a cue)" end
		end
		for k in pairs(row.vals or {}) do
			if not HAND_VALS[k] then return "hand_text: vals." .. tostring(k) .. " is not on the allowlist" end
		end
	elseif game_call == "ease_colour" then
		if not COLOUR_TARGETS[row.target] then return "ease_colour: target " .. tostring(row.target) .. " is not on the allowlist" end
		if not COLOURS[row.colour] then return "ease_colour: colour " .. tostring(row.colour) .. " is not on the allowlist" end
		if row.duration ~= nil and row.duration ~= 2 then return "ease_colour: duration must be nil or 2" end
	elseif game_call == "attention_text" then
		if row.major ~= nil and row.major ~= "play" and row.major ~= "used" then return "attention_text: major must be 'play' or 'used'" end
		if row.backdrop ~= nil and not BACKDROPS[row.backdrop] then return "attention_text: backdrop " .. tostring(row.backdrop) .. " is not on the allowlist" end
	elseif game_call == "play_sound" then
		if row.cue == nil or not Style.STYLE.sound[row.cue] then return "sound row: cue " .. tostring(row.cue) .. " is not a STYLE.sound entry (a row names a cue, never a code)" end
		if not built and row.code ~= nil then return "sound row: an authored row names no code (only the resolver writes it)" end
		if built and row.code ~= nil and row.code ~= Style.STYLE.sound[row.cue].name then return "sound row: code " .. tostring(row.code) .. " is not the cues own" end
	elseif game_call == "highlight_card" then
		if row.dir ~= "up" and row.dir ~= "down" then return "highlight_card: dir must be up or down" end
	elseif game_call == "delay" then
		if not (type(row[1]) == "number" or (not built and is_path(row[1]))) then return "delay: one number" end
	elseif game_call == "hand_card" then
		if row.made_in ~= nil and row.made_in ~= "hand" then return "hand_card: made_in " .. tostring(row.made_in) .. " is not on the allowlist (only \"hand\")" end
	elseif game_call == "event" then
		if not EVENT_TRIGGERS[row.trigger] then return "event: trigger " .. tostring(row.trigger) .. " is not on the allowlist" end
		for i, sub in ipairs(row.rows or {}) do
			local why = check_row(sub, built)
			if why then return "event.rows[" .. i .. "]: " .. why end
		end
	end
	return nil
end

-- The effect animations for one entry: pick the flow, build, and check every built row (errors on a violation, so a bad flow file
-- can never reach an adapter). `flows` = { entry = <flow>, play = <flow>, ... } as loaded by the caller.
local function effect_animations(entry, ctx, flows)
	local name = flow_of(entry, ctx)
	if name == nil then return {} end
	local flow = flows and flows[name]
	if not flow then error("present.effect_animations: no flow file loaded for " .. name) end
	local rows = flow.build(entry, ctx, fill, { TOTALS_KIND = TOTALS_KIND, TOTALS_ONLY = TOTALS_ONLY, kind_style = kind_style })
	for i, row in ipairs(rows) do
		local why = check_row(row, true)
		if why then error("present.effect_animations: " .. name .. " row " .. i .. ": " .. why) end
	end
	return rows
end

return {
	KIND_FLOW = KIND_FLOW,
	KIND_NONE = KIND_NONE,
	CUES = CUES,
	TOTALS_KIND = TOTALS_KIND,
	TOTALS_ONLY = TOTALS_ONLY,
	KIND_STYLE = KIND_STYLE, kind_style = kind_style, migrated = migrated,
	CLOCK_JUICE = Style.CLOCK_JUICE, sound_of = Style.sound_of, sound_of_kind = Style.sound_of_kind, sound_names = Style.sound_names, cue_args = Style.cue_args, resolve_row = Style.resolve_row,
	CREATE_SAYS = Style.CREATE_SAYS, CREATE_SAYS_PLAYING = Style.CREATE_SAYS_PLAYING, CREATE_SAYS_COLOUR = Style.CREATE_SAYS_COLOUR, create_says = Style.create_says, create_text = Style.create_text,
	VANILLA_MESSAGE = Style.VANILLA_MESSAGE, VARIABLE_MESSAGE = VARIABLE_MESSAGE, COUNTER_MESSAGE = COUNTER_MESSAGE, AMOUNT_TEXT = AMOUNT_TEXT, message_words = Style.message_words,
	STYLE = Style.STYLE, MESSAGE_COLOUR = Style.MESSAGE_COLOUR, PHASES = Style.PHASES, jokers = Style.jokers, create_entrance = Style.create_entrance, cadence = Style.cadence, destroy = Style.destroy,
	use_effect_animation = Style.use_effect_animation, DESTROY_OF_STEP = Style.DESTROY_OF_STEP, use_stamp = Style.use_stamp, use_message = Style.use_message, context_of_moment = Style.context_of_moment, REFUSAL = Style.REFUSAL,
	colour_of_tag = Style.colour_of_tag, leads_of_tag = Style.leads_of_tag, pays_of_tag = Style.pays_of_tag, nopes_of_tag = Style.nopes_of_tag,
	shop_time = Style.shop_time, after_shelf = Style.after_shelf,
	flow_of = flow_of,
	fill = fill,
	effect_animations = effect_animations,
	check_row = check_row,
	GAME_CALLS = ROW_KEYS,
	FIELDS = {
		cest_types = CEST_TYPES, cest_extra = CEST_EXTRA, hand_config = HAND_CONFIG,
		hand_vals = HAND_VALS, colour_targets = COLOUR_TARGETS, colours = COLOURS, backdrops = BACKDROPS,
		event_triggers = EVENT_TRIGGERS,
	},
}
