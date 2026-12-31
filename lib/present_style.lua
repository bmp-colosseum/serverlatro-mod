-- The style table: how things look (popup text, colours, destroy and use styles, refusal wording), kept as data.
-- Split out of lib/present.lua; that file re-exports every name so callers use one table. Pure.
--
-- Technical notes:
-- The STYLE TABLE: HOW things look, as data, split out of lib/present.lua so each file stays under its size cap. Pure like
-- lib/present.lua (test/modules_spec.lua block A0b pins that: no G, no SMODS, nothing at chunk scope but locals and the return). Holds the
-- callout / says / enter / destroy / use / tag styles and colours, the vanilla message words and the refusal rows, with their small
-- accessors (J.callout etc. through jokers()). lib/present.lua loads this file and re-exports every name, so callers still read ONE
-- Present table; the Kind-to-flow dispatch, the cue table and the row allowlist stay in lib/present.lua.

-- ---- what a created card says (DECLARED, one owner) ------------------------------------------------------------------------------
-- The "+1 <set>" words of a CREATE step: keyed by the created card's set, or a playing card's enhancement; never by who made it. Their
-- backdrop (a G.C path) is the STEP's: the server names it per vanilla call site as the step's style (ReplayEntry.Style.ofCreate), because
-- one set has more than one (D:/BalatroMod/Balatro card.lua, Tarot: G.C.PURPLE :2266, :2349, :2557; SECONDARY_SET.Tarot :3781; none named
-- :3110, :3757). SAYS_SET = the row's own `set` colour (Planet :1061, Spectral :2617 / :3801, Stone :2591); SAYS_PLAIN or no style = none
-- named, the status text's default (orange). THE one colour rule: every site asks here with the step's style, none keeps a copy.
local CREATE_SAYS = {
	Joker = { key = "k_plus_joker" }, Tarot = { key = "k_plus_tarot", set = "SECONDARY_SET.Tarot" },
	Planet = { key = "k_plus_planet", set = "SECONDARY_SET.Planet" }, Spectral = { key = "k_plus_spectral", set = "SECONDARY_SET.Spectral" },
}
local CREATE_SAYS_PLAYING = { STONE = { key = "k_plus_stone", set = "SECONDARY_SET.Enhanced" } }
local CREATE_SAYS_COLOUR = { SAYS_PURPLE = "PURPLE", SAYS_BLUE = "BLUE" }
local function create_says(set, enh, style)
	local says = CREATE_SAYS[set] or (set == nil and CREATE_SAYS_PLAYING[enh]) or nil
	if not says then return nil end
	return { key = says.key, colour = style == "SAYS_SET" and says.set or CREATE_SAYS_COLOUR[style] or nil }
end
local function create_text(set, localize_fn, style)
	local says = create_says(set, nil, style)
	if not says then return nil end
	local ok, text = pcall(localize_fn or error, says.key)
	return (ok and text) or says.key, says.colour
end

-- ---- what a message says (DECLARED, one owner) ---------------------------------------------------------------------------------------
-- The words vanilla itself speaks for a message, by the entry's `message` key (DATA with its citation, never a branch): the server's
-- catalog text is its own wording ("Reset!"), the screen says vanilla's: localize(k) at card.lua :3298 Campfire, :3368 To Do List,
-- :3375 / :3409 Hit the Road (k_reset = "Reset", en-us.lua:3636), :3424 k_extinct_ex, :3428 k_safe_ex (Gros Michel / Cavendish).
-- :3168 k_eaten_ex (Ramen, discard), :3215-3222 k_upgrade_ex (Castle: scale_card with no message_key)
-- The play's before / after: :3893-3921 k_copied_ex (DNA), :3994 k_melted_ex (Ice Cream), :4006-4010 k_drank_ex (Seltzer), k_reset (Ride the Bus :3905).
local VANILLA_MESSAGE = { RESET = "k_reset", EXTINCT = "k_extinct_ex", SAFE = "k_safe_ex", EATEN = "k_eaten_ex", UPGRADE = "k_upgrade_ex",
	COPIED = "k_copied_ex", MELTED = "k_melted_ex", DRANK = "k_drank_ex",
	-- the selling_self / ending_shop words (card.lua pinned dump): DISABLED = Luchador's ph_boss_disabled 'Boss Disabled!' :2725,
	-- DUPLICATED = k_duplicated_ex :2752 Invisible Joker / :2799 Perkeo, NO_ROOM :2760, NO_OTHER_JOKERS :2763 (Invisible Joker's sale with nothing to copy)
	DISABLED = "ph_boss_disabled", DUPLICATED = "k_duplicated_ex", NO_ROOM = "k_no_room_ex", NO_OTHER_JOKERS = "k_no_other_jokers",
	-- the plain-text words of the remaining Java MessageKeys (sender -> vanilla site, card.lua pinned dump):
	--   FILED  Taxes (BMP taxes.lua:47 k_filed_ex)           OOPS   Let's Go Gambling (BMP lets_go_gambling.lua:68 k_oops_ex)
	--   DEBUFFED  the held-card readers :3668-3725 k_debuffed  VALUE_UP  Gift Card :3384 / Egg :3405 k_val_up
	--   NOPE   The Wheel of Fortune :1822 k_nope_ex (an attention_text on the used Tarot)   ACTIVE  Invisible Joker :3345 k_active_ex
	--   SAVED  Mr. Bones :3443 k_saved_ex (roundend.lua voices it on its own row)
	FILED = "k_filed_ex", OOPS = "k_oops_ex", DEBUFFED = "k_debuffed", VALUE_UP = "k_val_up", NOPE = "k_nope_ex", ACTIVE = "k_active_ex",
	SAVED = "k_saved_ex",
	-- Midas Mask's returned message (card.lua pinned dump :3856-3860, before)
	GOLD = "k_gold" }
-- text, signed | nil: the words of message `key`. Vanilla's own (VANILLA_MESSAGE through `localize_fn`, the shell's) when it has them, else the
-- generated row of `present` (present.message[key] -> present.loc); `signed` is the generated row's. ONE answer, whoever asks
-- (the walk, lib/calc.lua; the steps player, lib/animation_steps.lua).
local function message_words(present, key, localize_fn)
	local row = present and present.message and present.message[key]
	local signed = type(row) == "table" and row.signed == true
	if VANILLA_MESSAGE[key] then
		local ok, text = pcall(localize_fn, VANILLA_MESSAGE[key])
		if ok and type(text) == "string" and text ~= "ERROR" then return text, signed end
	end
	if type(row) == "table" then row = row.loc or row.key or row.text end
	if type(row) ~= "string" then return nil end
	local loc = present.loc
	return (type(loc) == "table" and loc[row]) or row, signed
end

-- ---- the styles: HOW each effect kind looks (DECLARED, one owner; was lib/present.lua) ------------------------------------------
-- The server's entry says WHAT happened (kind, origin, source, context, message, amount). HOW that looks is one STYLE per effect kind,
-- the same for every joker, consumable, tag, seal and blind, played by the callers through vanilla's own functions (card_eval_status_text,
-- SMODS.calculate_effect, juice_up, start_dissolve, SMODS.destroy_cards, ease_dollars, play_sound). Nothing here is keyed by an item:
-- there is no exception list. Where vanilla gives one item its own colour, hold or order, the mod shows the style of its kind instead
-- (outcomes are the server's and exact; the animation is uniform). A look that no style covers is a new STYLE, never an item row.
--   CLASS: per-item presentation data mirrored vanilla's per-item quirks (three generators, three generated tables, 6,600 lines) instead
--   of one table of styles over effect kinds.
-- File:line citations are the pinned SMODS dump of the game source (build/headless/dump-pinned/<file>).

local function copy(t)
	if type(t) ~= "table" then return t end
	local out = {}
	for k, v in pairs(t) do out[k] = copy(v) end
	return out
end

local STYLE = {
	-- PVP RESULT: the effect_animation between the last published scores and the round end. BMP has none (action_end_pvp, networking/action_handlers.lua:470-492,
	-- sets end_pvp and game_state.lua:224-228 flips to NEW_ROUND the same frame; the enemy score only ever changes live through enemyInfo), so the
	-- length is ours: `dwell` seconds the play screen stays up with BOTH final scores on the HUD, long enough to read two numbers.
	pvp_result = { dwell = 1.8 },
	-- OPPONENT SCORE COUNT-UP: the HUD's enemy score runs from the number shown to the opponent's new total in `seconds`, the time vanilla's
	-- own chip count-up takes (ease_value's default 0.3 s, functions/common_events.lua:56 ease_chips, :270 ease_value). One style for every hand; never longer for a bigger score.
	opp_score = { seconds = 0.3 },
	-- CALLOUT: a card SAYS something. card_eval_status_text on the card, said at the call with the callee's own shake and hold; the backdrop is the colour of the WORDS (MESSAGE_COLOUR), else the callee's default (G.C.FILTER, common_events.lua:958)
	-- `hold`: how long the words block what is queued behind them, by the pace the server's step names (ReplayEntry.style); none = the callee's own 0.75 (common_events.lua:1039). The discard pass names ONE pace for every joker's scale words (vanilla's hold 0.2 for Ramen and Yorick, card.lua:3179 / :3194; the style holds it for all, since the words can come once per card)
	callout = { queued = false, no_juice = false, hold = { SAYS_ON_DISCARD = 0.2 }, still = { SAYS_STILL = true }, says = { SAYS_RED = "RED", SAYS_MONEY = "MONEY" } }, -- says: the words' colour a step style names; still: words with no shake of the card (the step's style)
	levelup = { says = "k_level_up_ex", says_in = { pre_discard = "k_upgrade_ex" } }, -- LEVEL-UP: the words beside SMODS's level_up
	-- CREATE: the "+1 <set>" callout, the card made one queued event deep; it ENTERS its area the way create_card does it: a consumable
	-- materializes then emplaces, a joker is emplaced with no entrance (common_events.lua:2131)
	create = { nested = false },
	enter = { consumeables = { entrance = true, order = { "materialize", "emplace" } }, jokers = { entrance = false }, copied = { entrance = false }, copy = { entrance = true, order = { "materialize", "emplace" } }, made = { entrance = true, order = { "emplace", "materialize" } } }, -- copy: a use's USE_COPY joker (card.lua:1763-1769); copied: a bare copy_card, which has no entrance in any area (card.lua:2417-2420); made: a joker a JOKER makes, not a copy (card.lua:2535-2538)
	-- DESTROY of itself: SMODS.destroy_cards(self, nil, nil, true), the pinch; a step whose style says it leaves saving the run dissolves (no pinch)
	pinch = true, dissolves = { DESTROY_SAVES = true },
	-- a consumable's USE, by what the use does (USE_KIND):
	use = {
		convert = { cadence = "tarot" }, -- FLIP: the highlighted cards flip, convert, flip back
		convert_hand = { cadence = "sigil" }, -- FLIP over every hand card
		seal = { cadence = "seal" }, -- set_seal on the one highlighted card
		destroy = { delay = 0.1, silent = "first", tail = 0.3 }, -- DESTROY of cards the use picks: one `after 0.1` event, one card silent; delay(0.3) (card.lua:1675-1687)
		destroy_selected = { delay = 0.2, silent = "first", tail = 0.3 }, -- of the cards the player highlighted: an `after 0.2` event (card.lua:1596-1609)
		destroy_create = { silent = "rest", creates = 0.7, with = "creates" }, -- with cards made behind it: only the first sounds, an `after 0.7` event makes them (card.lua:1627-1658)
		destroy_money = { lead = 0.5, tail = 0.3, with = "money" }, -- with money behind it: delay(0.5), a plain ease, the delay(0.3) BEHIND the money (card.lua:1682-1687)
		create_money = { rides = true }, -- money in a use that makes a joker is eased inside the create's event: no effect animation, no hold (card.lua:1772-1784)
		copy = { clear = { trigger = "before", delay = 0.75, silent = "rest", effect_animation = false } }, -- COPY of a joker: a `before 0.75` event clears the others (card.lua:1753-1761)
		money = { cue = "use_money", hold = 0.6 }, -- MONEY EASE alone: an `after 0.4` event sounds, shakes and eases; delay(0.6)
		stamp = { delay = 0.4, juice = { scale = 0.3, rot_amount = 0.5 }, hold = 0.6 }, -- EDITION STAMP: an `after 0.4` event sets it and shakes the used card; delay(0.6) behind a joker's (card.lua:1789-1839), none behind a playing card's (:1513-1521)
		stamp_card = { delay = 0.4, juice = { scale = 0.3, rot_amount = 0.5 } },
		-- MISS: an `after 0.4` event says the words ON the used card (silent text, the set's backdrop), sounds twice and shakes the
		-- used card; delay(0.6) (card.lua:1819-1836, :1839). `in_pack` is where the words sit while a pack is open.
		miss = { delay = 0.4, juice = { scale = 0.3, rot_amount = 0.5 }, hold = 0.6,
			sounds = { { cue = "miss_high" }, { cue = "miss_low", after = 0.06 } },
			text = { scale = 1.3, hold = 1.4, backdrop = "SECONDARY_SET.Tarot", align = "cm", offset = { x = 0, y = 0 },
				in_pack = { align = "tm", offset = { x = 0, y = -0.2 } } } },
	},
	-- a TAG firing (Tag:yep), by what the tag does
	tag = { pays = "MONEY", edition = "DARK_EDITION", pack = "SECONDARY_SET.Spectral", levels = "MONEY", rare = "RED", other = "GREEN" },
	-- SOUND: how the sound a step's row names is HEARD, by the sound's code (never by item). The player plays it inside the event of the
	-- visual it belongs to (lib/player.lua), at most once per step, never as an event of its own behind the visual.
	--   name        the play_sound code           pitch / volume   passed through (nil = the game default)
	--   popup_pitch the pitch of a popup's own sound, 0.8 + percent * 0.2 (common_events.lua:892), when `pitch` is nil
	--   moment      "with" = the visual's own event (the only moment)
	--   A popup with words on a card hands name / volume / pitch to card_eval_status_text as extra.sound / extra.volume / extra.pitch (SMODS's
	--   own knob, better_calc.toml:1482-1484; extra.pitch is the popup's PERCENT, pitch = 0.8 + percent * 0.2), so vanilla plays it itself
	--   and adds no generic1; the player adds nothing then.
	--   CLASS: a sound played by different code, in a different event, from the visual it belongs to (it came late, bare and twice).
	--   ONE TABLE: every sound the mod adds is an entry here (the CUES documentation table is built from it, lib/present.lua). A recipe row or a
	--   step names its entry by KEY (`cue = <key>` on a play_sound row / a hand_text config, `row_sound[<kind>]` for a kind's own popup); no row
	--   carries a play_sound code. A pitch the row computes at play time (a count, a flip's percent) overrides the entry's own `pitch`.
	--   `cite` is the vanilla line the sound comes from.
	sound = {
		multhit2 = { name = "multhit2", volume = 0.7, popup_pitch = true, moment = "with", cite = "common_events.lua:854-858" }, -- the x Mult popup's sound
		gong = { name = "gong", pitch = 0.94, volume = 0.3, moment = "with", cite = "back.lua Plasma, pinned dump" }, -- the balance gong
		readout_open = { name = "button", pitch = 0.8, volume = 0.7, moment = "with", cite = "tag.lua:192-196, A:44-47, GS:19-23" }, -- the hand-text readout opens
		readout_close = { name = "button", pitch = 1.1, volume = 0.7, moment = "with", cite = "tag.lua:198, A:61-64, GS:48-51" }, -- the readout blanks out
		boss_modify = { name = "chips2", moment = "with", cite = "SE:646" }, -- the boss's rewrite of chips / mult
		asteroid = { name = "tarot1", volume = 1, moment = "with", cite = "A:52, GS:30" }, -- an Asteroid's hit (pitch from the count, per row)
		boss_disable = { name = "timpani", moment = "with", cite = "card.lua:2497, :598" }, -- a boss blind is disabled
		convert_start = { name = "tarot1", moment = "with", cite = "card.lua:1103" }, -- a Tarot's conversion begins
		convert_flip = { name = "card1", moment = "with", cite = "card.lua:1108" }, -- a card flips (pitch from the flip's percent, per row)
		convert_back = { name = "tarot2", volume = 0.6, moment = "with", cite = "card.lua:1148" }, -- a card flips back (pitch from percent, per row)
		create = { name = "timpani", moment = "with", cite = "card.lua:1693" }, -- a card made by a use
		eaten = { name = "tarot1", moment = "with", cite = "card.lua:2907" }, -- a joker is eaten
		slice = { name = "slice1", pitch = 1, moment = "with", cite = "card.lua:2575" }, -- a joker is sliced
		use = { name = "tarot1", moment = "with", cite = "card.lua:1103" }, -- a consumable is used
		use_money = { name = "timpani", moment = "with", cite = "card.lua:1385-1400" }, -- a use's money ease alone
		miss_high = { name = "tarot2", pitch = 1, volume = 0.4, moment = "with", cite = "card.lua:1819-1836" }, -- a use's MISS words, first sound
		miss_low = { name = "tarot2", pitch = 0.76, volume = 0.4, moment = "with", cite = "card.lua:1819-1836" }, -- and the second, 0.06 s after
		-- The opponent's cues (BMP lib/opponent_signals.lua play_life_lost; objects/blinds/nemesis.lua:109-113); named by STYLE.opp_cue below. ONE gong
		-- is shared by both cues.
		-- The Hook's discard of a card the press did not pick (the step's own sound; the picked ones are voiced by vanilla's press_play), and
		-- the Skip press itself (button_callbacks.lua:2763 plays it only inside `if _tag`; in a server run the owner voices every press at the press, BB.voice, and native's is off).
		hook_discard = { name = "card1", pitch = 1, moment = "with", cite = "blind.lua:479" },
		skip_press = { name = "generic1", moment = "with", cite = "button_callbacks.lua:2763" },
		opp_holo = { name = "holo1", pitch = 0.865, volume = 0.9, moment = "with", cite = "BMP opponent_signals.lua play_life_lost" },
		opp_negative = { name = "negative", pitch = 0.865, volume = 0.4, moment = "with", cite = "BMP nemesis.lua:109-113" },
		opp_gong = { name = "gong", pitch = 0.765, volume = 0.4, moment = "with", cite = "BMP opponent_signals.lua play_life_lost, nemesis.lua:109-113" },
	},
	-- OPP_CUE: what each opponentCue kind the server sends (net/push/MatchPush.OpponentCue) looks and sounds like (BMP lib/opponent_signals.lua
	-- play_life_lost; objects/blinds/nemesis.lua:109-113). sounds = the STYLE.sound keys played in order;
	-- juice = the HUD's score / hands row jiggle goes with it; after_hand = it waits while my own hand's count-up is on screen. The HUD
	-- reads these fields and never the kind.
	opp_cue = {
		lifeLost = { sounds = { "opp_holo", "opp_gong" }, juice = true, after_hand = true },
		skipped = { sounds = { "opp_negative", "opp_gong" }, juice = false, after_hand = false },
	},
	-- UI_SOUND: the menu / HUD sounds that stay where they are (a press, a countdown, a refusal has no step and no visual of the game's own to
	-- ride). They are LISTED here so the one table answers "which sound, from which source"; the call stays in `where`, which the guard
	-- (test/sound_owner_guard_spec.lua) requires to be on its allowlist. NO pitch or volume is copied here (a second copy drifts): codes =
	-- the play_sound codes the sound can use (alternatives included), `source` = the file that holds the literals (default `where`), and the
	-- guard checks every code appears in that file.
	ui_sound = {
		countdown = { where = "lib/hooks/match_clock.lua", source = "lib/ui/match_hud.lua", codes = { "tarot2" }, cite = "BMP match countdown (COUNTDOWN)" },
		timer_start = { where = "lib/hooks/match_push.lua", source = "lib/ui/match_hud.lua", codes = { "timpani", "generic1" }, cite = "BMP action_start_ante_timer (TIMER_START)" },
		lives_change = { where = "lib/hooks/match_hud.lua", source = "lib/ui/match_hud.lua", codes = { "highlight2", "generic1" }, cite = "BMP ease_lives" },
		shop_refusal = { where = "lib/render/shop_buy.lua", codes = { "cancel" }, cite = "button_callbacks.lua buy refusal" },
		lab_confirm = { where = "lib/ui/lab_spawn_messages.lua", codes = { "generic1" }, cite = "the Lab's spawn confirmation" },
		cocktail_press = { where = "lib/ui_comp_cocktail.lua", codes = { "cardSlide1", "cardSlide2" }, cite = "BMP ZZ_cocktail.lua :548-571 (cocktail_sounds, select slide only)" },
	},
	-- the sound a KIND's own popup is heard with (an effect kind, never an item): the generated present row used to carry it (`sound`)
	row_sound = { POWMULT = "multhit2", BALANCE = "gong" },
}

-- sound_of(key) -> { name, pitch, volume, popup_pitch, moment, cite } | nil : the STYLE.sound entry a step / row names; nil for a key no entry has
local function sound_of(key)
	local s = key ~= nil and STYLE.sound[key] or nil
	return s and copy(s) or nil
end

-- sound_of_kind(kind) -> the STYLE.sound key a kind's own popup is heard with, or nil (a kind with no sound of its own)
local function sound_of_kind(kind) return STYLE.row_sound[kind] end

-- sound_names() -> { [play_sound code] = true } : every code some style plays (what a built play_sound row may name)
local function sound_names()
	local out = {}
	for _, s in pairs(STYLE.sound) do out[s.name] = true end
	return out
end

-- cue_args(row) -> code, pitch, volume : the arguments a row's `cue` is played with: the entry's, a pitch / volume the row computes winning.
-- Returns nil when the row names no (known) cue.
local function cue_args(cue, pitch, volume)
	local s = cue ~= nil and STYLE.sound[cue] or nil
	if not s then return nil end
	if pitch == nil then pitch = s.pitch end
	if volume == nil then volume = s.volume end
	return s.name, pitch, volume
end

-- resolve_row(row) -> a COPY of the row with its cue resolved: a play_sound row gains code / pitch / volume, a hand_text row's config gains
-- sound / pitch / volume (the row's own pitch / volume winning). The `cue` stays on the row. The ONE resolver: Present.fill (every built
-- flow) and the row player (a stream's rows) both call it, so no executor ever sees a cue it cannot play. A row naming no known cue comes back unchanged.
local function resolve_row(row)
	local out = {}
	for k, v in pairs(row) do out[k] = v end
	if row.game_call == "play_sound" and row.cue ~= nil and STYLE.sound[row.cue] ~= nil then
		out.code, out.pitch, out.volume = cue_args(row.cue, row.pitch, row.volume)
	elseif row.game_call == "hand_text" and type(row.config) == "table" and row.config.cue ~= nil and STYLE.sound[row.config.cue] ~= nil then
		local config = {}
		for k, v in pairs(row.config) do config[k] = v end
		config.sound, config.pitch, config.volume = cue_args(config.cue, config.pitch, config.volume)
		out.config = config
	end
	return out
end

-- The colour of a callout is the colour of its WORDS: one colour per message kind (a G.C path; absent = the callee's default).
-- chips blue, mult and X mult red, money gold; every other message is the generic default (a counter's "-N" chips too: vanilla returns it G.C.CHIPS, card.lua:3596-3597, but SMODS replaces that return with a scale_card call with no message_colour, Steamodded lovely/scaling.toml:244-262, so G.C.FILTER shows). A created card's "+1 <set>" is CREATE_SAYS above. grows:card = the words of a scored card's own growth (the MUTATE a joker makes of the card it scores: the card's chips).
local MESSAGE_COLOUR = {
	["key:k_copied_ex"] = "CHIPS", ["key:k_melted_ex"] = "CHIPS",
	["key:k_debuffed"] = "RED", ["key:k_saved_ex"] = "RED",
	["key:k_gold"] = "MONEY", ["key:k_val_up"] = "MONEY", ["money"] = "MONEY",
	["var:a_mult"] = "RED", ["var:a_mult_minus"] = "RED",
	["var:a_xmult"] = "RED", ["var:a_xmult_minus"] = "RED",
	["var:a_chips"] = "CHIPS", ["grows:card"] = "CHIPS",
}

-- ---- cards that say and do things ------------------------------------------------------------------------------------------------------
-- jokers() -> J: the styles as the callers ask for them. Every answer depends on the effect kind and the message alone.
local function jokers()
	local J = {}
	-- J.callout(_, _, msg, pace) -> { colour, no_juice, queued, hold }: how `msg` ("key:k_reset" / "var:a_xmult" / "money") is said; `pace` is
	-- the step's messages style (nil for most), `hold` the status text's delay for it (nil = the callee's own)
	function J.callout(_, _, msg, pace)
		local s = STYLE.callout
		return { colour = (pace ~= nil and s.says[pace]) or MESSAGE_COLOUR[msg], no_juice = s.no_juice or (pace ~= nil and s.still[pace]) or false, queued = s.queued, hold = pace ~= nil and s.hold[pace] or nil }
	end
	-- J.levelup_words(_, context) -> the loc key said beside a level-up: the context's (a pre-discard level-up is card.lua:3157's Upgrade!), else Level Up!
	function J.levelup_words(_, context) return STYLE.levelup.says_in[context] or STYLE.levelup.says end
	-- J.create() -> { nested }
	function J.create() return { nested = STYLE.create.nested } end
	-- J.pinch(style) -> true | false: the DESTROY step's own messages style
	function J.pinch(style) return STYLE.pinch and not STYLE.dissolves[style or false] end
	return J
end

-- ---- a created card's entrance -------------------------------------------------------------------------------------------------------
-- create_entrance(info) -> { entrance, order } | nil. info = { origin, area, from = the copied card }: create_card's own entrance for a card a joker, a consumable or a tag makes; nil = any other maker.
local ENTER_ORIGIN, ENTER_OF_STEP = { JOKER = true, CONSUMABLE = true, TAG = true }, { USE_COPY = "copy" }
local function create_entrance(info)
	if type(info) ~= "table" or info.area == nil or not ENTER_ORIGIN[info.origin or "JOKER"] then return nil end
	local made = info.origin == "JOKER" and info.area == "jokers" and info.from == nil and not info.copy and "made" or nil
	return copy(STYLE.enter[ENTER_OF_STEP[info.style] or made or ((info.from ~= nil or info.copy) and "copied") or info.area]) -- the step's own style names the entrance, else the maker's, else a bare copy's, else the area's
end

-- ---- consumables -----------------------------------------------------------------------------------------------------------------------
-- HOW a consumable's own step is shown is the STYLE the server's step names (ReplayEntry.style, set where the server makes the step from
-- the effect that made it). Nothing here is keyed by a consumable: the messages style picks one of STYLE.use.
local USE_OF_STEP = { FLIP = "convert", FLIP_HAND = "convert_hand", SEAL = "seal" }
-- "tarot" | "sigil" | "seal" | nil: the flip cadence of a MUTATE step with that messages style
local function cadence(style)
	local u = USE_OF_STEP[style] and STYLE.use[USE_OF_STEP[style]]
	return u and u.cadence or nil
end
-- { delay, silent, tail, creates, lead, with } | nil: a use's destroy step, by its messages style and by what the SAME reply carries behind it (`with` = "creates" | "money" | nil)
local DESTROY_OF_STEP, DESTROY_WITH = { USE_DESTROY = "destroy", USE_DESTROY_SELECTED = "destroy_selected" }, { creates = "destroy_create", money = "destroy_money" }
local function destroy(style, with)
	local out = copy(STYLE.use[DESTROY_OF_STEP[style] or false])
	for k, v in pairs(out and STYLE.use[DESTROY_WITH[with] or false] or {}) do out[k] = v end
	return out
end
-- { sound, hold }: a consumable's own DOLLARS step alone (kind + origin say it; no popup of its own)
local function use_effect_animation() return copy(STYLE.use.money) end
-- { delay, juice, hold } | nil: a consumable's own MUTATE step with no flip cadence, by the FIELD it changes and the ZONE of the changed card
local USE_OF_FIELD = { edition = { JOKER = "stamp", other = "stamp_card" } }
local function use_stamp(field, zone) local by = USE_OF_FIELD[field]; return copy(by and STYLE.use[by[tostring(zone):upper()] or by.other] or nil) end
-- The style of a consumable's own MESSAGE step, by the message kind (ReplayEntry.message): NOPE is the miss.
local USE_OF_MESSAGE = { NOPE = "miss" }
-- { delay, juice, hold, sounds, text } | nil
local function use_message(message) return copy(USE_OF_MESSAGE[message] and STYLE.use[USE_OF_MESSAGE[message]] or nil) end

-- ---- tags ------------------------------------------------------------------------------------------------------------------------------
-- WHAT a tag did is the server's TAG_CONSUMED step: `style` picks the colour of its Tag:yep (STYLE.tag), `message` is the moment it answered. No tag key is known here.
local TAG_OF_STEP = { TAG_PAYS = "pays", TAG_EDITION = "edition", TAG_PACK = "pack", TAG_LEVELS = "levels", TAG_RARE = "rare", TAG_OTHER = "other" }
local function tag_colour(style) return TAG_OF_STEP[style] and STYLE.tag[TAG_OF_STEP[style]] or nil end
-- a paying step shows its money, $0 included (ease_dollars(0) still pops "+$0", tag.lua:181-187)
local function tag_pays(style) return style == "TAG_PAYS" end
local function tag_leads(style) return style == "TAG_LEVELS" end -- the tag's work shows BEFORE its pop (a level-up, tag.lua:192-199); every other tag's sits in or behind it
-- a spent tag that gives nothing is Tag:nope (tag.lua:24-60), never the yep pop
local function tag_nopes(style) return style == "TAG_NOPE" end
-- The moments are the CALLER's contract with the tag: the shop build raises these while it stocks the shelf.
--   shop         STORE_JOKER_CREATE UI_definitions.lua:815, STORE_JOKER_MODIFY :818/:854 and game.lua:3290, SHOP_START game.lua:3278,
--                VOUCHER_ADD game.lua:3348, SHOP_FINAL_PASS game.lua:3351
--   after_shelf  the three that run BEHIND the shelf's creation (UI_definitions.lua:849-856, game.lua:3348, :3351)
local PHASES = {
	shop = { STORE_JOKER_CREATE = true, STORE_JOKER_MODIFY = true, SHOP_START = true, VOUCHER_ADD = true, SHOP_FINAL_PASS = true },
	after_shelf = { STORE_JOKER_MODIFY = true, VOUCHER_ADD = true, SHOP_FINAL_PASS = true },
}
local function shop_time(moment) return moment ~= nil and PHASES.shop[moment] == true end
local function after_shelf(moment) return moment ~= nil and PHASES.after_shelf[moment] == true end
-- The vanilla context a skip-time pop answers (the `type` native's own apply_to_run pass carries at that moment); nil = its skip pass never raises it.
local MOMENT_CONTEXT = { TAG_IMMEDIATE = "immediate", NEW_BLIND_CHOICE = "new_blind_choice" }
local function context_of_moment(moment) return MOMENT_CONTEXT[moment] end
-- ---- refusals: reason key (Reason.ReasonKey's messages name) -> vanilla's alert for a press it refuses visibly: call(card, G[area]) shows `text` -----
--   area  the G row vanilla passes (check_for_buy_space: the row the card would join; check_use: G.jokers); text is pinned by test/refusals_spec.lua
local REFUSAL = {
	jokerSlotsFull = { call = "alert_no_space", area = "jokers", text = "k_no_space_ex" },
	noConsumableSlots = { call = "alert_no_space", area = "consumeables", text = "k_no_space_ex" },
}

-- ---- the clock juice: ONE style for "the server moved my clock" (time added by the opponent's skip, time taken by a timeout) -----------
--   scale   the node's juice_up amount (BMP calls juice_up() bare, timer.lua:438-456: the engine default 0.4; the rotation stays the engine's
--           own random +-0.6*scale, moveable.lua:260, so no rot key)
local CLOCK_JUICE = { scale = 0.4 }

return {
	CLOCK_JUICE = CLOCK_JUICE, sound_of = sound_of, sound_of_kind = sound_of_kind, sound_names = sound_names, cue_args = cue_args, resolve_row = resolve_row,
	CREATE_SAYS = CREATE_SAYS, CREATE_SAYS_PLAYING = CREATE_SAYS_PLAYING, CREATE_SAYS_COLOUR = CREATE_SAYS_COLOUR, create_says = create_says, create_text = create_text,
	VANILLA_MESSAGE = VANILLA_MESSAGE, message_words = message_words,
	STYLE = STYLE, MESSAGE_COLOUR = MESSAGE_COLOUR, PHASES = PHASES, jokers = jokers, create_entrance = create_entrance, cadence = cadence, destroy = destroy,
	use_effect_animation = use_effect_animation, DESTROY_OF_STEP = DESTROY_OF_STEP, use_stamp = use_stamp, use_message = use_message, context_of_moment = context_of_moment, REFUSAL = REFUSAL,
	colour_of_tag = tag_colour, leads_of_tag = tag_leads, pays_of_tag = tag_pays, nopes_of_tag = tag_nopes,
	shop_time = shop_time, after_shelf = after_shelf,
}
