-- Part 1 of the animation player: turns the server's list of what happened into an ordered list of things to show.
-- Plain data in, plain data out; it never touches the game. lib/player.lua loads it. Part 2 (lib/basic_animations.lua) plays the list.
--
-- Technical notes:
-- Looks up each step's style in the generated PRESENT table. Loaded by lib/player.lua through ctx.load_lib; not a module of its own
-- (listed under `parts` in test/support/bridge_files.lua).
--
--   M.animation_steps(stream, view, pre_view[, present]) -> ops, meta   Reads only the PRESENT table (generated wire_types.present,
--       handed in through ctx.present or the 4th argument).
-- The presentation holds no conditions: a step's Kind names a primitive row in PRESENT. The planner only resolves anchors (the copier if
-- there is one, else the source; card-phase entries anchor on cardId) and does bookkeeping (claimed uids, running dollars). The game's G
-- is a place to draw into, never an input to a decision.
-- P (out): the presentation libraries and constants that lib/basic_animations.lua plays with (ONE instance of each: ctx.load_lib has no
-- cache), plus P.present() (the PRESENT table in force), P.clear_carry() and P.effect_key_rows (pure). P (in, read when an animation
-- step runs): P.op_rows.
--

return function(S, F, ctx, M, P) --@wrap
local log = ctx.log --@wrap

-- The closed primitive set (a1). `residual` is the log-only pseudo-op a mismatch animation step lists (never a native call).
local PRIMITIVES = {
	text = true, juice = true, totals = true, walk = true, ease = true, materialize = true, dissolve = true, discard = true,
	restamp = true, level = true, none = true, residual = true,
}
M.PRIMITIVES = PRIMITIVES

-- ---- the presentation data + effect animations ----------------------------------------------------------------------------------
-- lib/present.lua (pure) owns the Kind-to-flow dispatch, the DECLARED cue table (CUES) and the totals data (TOTALS_KIND / TOTALS_ONLY);
-- lib/effect_animations/entry.lua builds the game call rows of an entry. test/cue_coverage_spec.lua still pins the table through M.CUES.
-- Pure files load through ctx.load_lib (SMODS.load_file in the game); a bare spec ctx gets it from test/support/spec_load.lua.
local Present = ctx.load_lib("lib/present.lua")
local Core = ctx.load_lib("lib/render/core.lua")
local FLOWS = { entry = ctx.load_lib("lib/effect_animations/entry.lua"), money = ctx.load_lib("lib/effect_animations/money.lua"), level = ctx.load_lib("lib/effect_animations/level.lua"),
	create = ctx.load_lib("lib/effect_animations/create.lua"), conversion = ctx.load_lib("lib/effect_animations/conversion.lua"), eaten = ctx.load_lib("lib/effect_animations/eaten.lua"),
	use = ctx.load_lib("lib/effect_animations/use.lua"), hand_frame = ctx.load_lib("lib/effect_animations/hand_frame.lua") }
local CUES, TOTALS_KIND, TOTALS_ONLY = Present.CUES, Present.TOTALS_KIND, Present.TOTALS_ONLY
M.CUES = CUES
local migrated, kind_style = Present.migrated, Present.kind_style
-- The MUTATE entry's identity fields, in the order they are restamped.
local MUTATE_FIELDS = { "rank", "suit", "enhancement", "edition", "seal", "permaChips", "permaMult" }
-- HOW a consumable's own step is shown is the step's `style` (the server names it where it makes the step, from the effect that made it):
-- FLIP = the highlighted-card chain (card.lua:1101-1152), FLIP_HAND = every card in hand, converts with no effect animation and no trailing
-- `after 0.2` (card.lua:1222-1263), SEAL = the seal stamp, USE_DESTROY = the use's own destroys, USE_CREATE = the playing cards made
-- behind them. The look of each is lib/present.lua's one style; nothing here knows which consumable it was.
local CV = Present
-- A consumable's own DOLLARS entry (kind + origin, no message) is vanilla's use effect animation (card.lua:1385-1400, :1340-1365, :1454-1465): an
-- `after 0.4` event that plays a sound, juices the used card and eases the money instantly, then a blocking delay(hold).
local USE_EFFECT_ANIMATION = CV.use_effect_animation()
M.USE_EFFECT_ANIMATION = USE_EFFECT_ANIMATION
-- A use's USE_DESTROY steps (card.lua:1269-1365): every destroyed card leaves together in ONE event after the use effect animation (`after 0.4`:
-- tarot1 + juice the used card), never one event per card. `delay` is that event's `after`; `silent` says which iterated card dissolves
-- without the sound (start_dissolve's 2nd arg); `tail` is the delay(0.3) every remove_card use ends on (card.lua:1366), which holds the
-- queue ahead of the used card's own dissolve. USE_DESTROY_CREATE is the same look with the lead of the cards made behind the destroy
-- (the reply also carries USE_CREATE steps). Two shared tables: the emitter batches a use's destroys by the table's identity.
-- One look per (the step's messages style, what the same use carries behind its destroys): the cards the use picks or the ones the player
-- highlighted, alone, with cards made behind them, or with money behind them (lib/present.lua STYLE.use.destroy*).
-- CLASS: a use's step shown with one fixed effect_animation per step KIND, whatever the use's other steps are (vanilla has one effect_animation per use shape).
local USE_DESTROYS = {}
for style in pairs(CV.DESTROY_OF_STEP) do
	USE_DESTROYS[style] = { plain = CV.destroy(style), creates = CV.destroy(style, "creates"), money = CV.destroy(style, "money") }
end
local USE_DESTROY, USE_DESTROY_CREATE = USE_DESTROYS.USE_DESTROY.plain, USE_DESTROYS.USE_DESTROY.creates
M.USE_DESTROY, M.USE_DESTROY_CREATE, M.USE_DESTROYS = USE_DESTROY, USE_DESTROY_CREATE, USE_DESTROYS
-- A use's USE_COPY step (card.lua:1753-1770): `clear` is the shared look of the jokers the same use destroys ahead of the copy (one
-- `before` event), and the wait the copy keeps when there are none.
local USE_COPY = CV.STYLE.use.copy
M.USE_COPY = USE_COPY
-- A consumable's create into its own area or the joker area (Fool / Emperor / High Priestess, Judgement / Soul / Wraith) is vanilla's blocking
-- `after 0.4` use effect animation (pinned dump card.lua:1691-1741: Fool, Emperor / High Priestess, Judgement / Soul; Wraith :1454-1465), ahead of delay(0.6). A playing card made
-- into the hand has its own events (create_lead / one_event below).
local function use_create_effect_animation(o)
	if o.origin ~= "CONSUMABLE" or o.style == "USE_COPY" then return false end -- a copy is its own event (effect animations.create ctx.copy)
	local zone = tostring(o.zone):upper()
	return zone == "CONSUMABLE" or zone == "JOKER"
end
-- The running score-popup percent (SMODS state_events.lua:607-608, utils.lua:1574-1575): starts at 0.3, +0.08 per voiced popup.
local PERCENT_START, PERCENT_STEP = 0.3, 0.08
M.PERCENT_START, M.PERCENT_STEP = PERCENT_START, PERCENT_STEP
-- The percent is ONE native global (SMODS's `percent`): only a play resets it (state_events.lua:650); a discard, a use or a sell
-- continues whatever the last stream left, and before any play it is nil, so the popup draws vanilla's random 0.9-1.1
-- (common_events.lua:1118; the mod takes the midpoint, NIL_PERCENT) and the next one starts from 0 ((percent or 0) + 0.08,
-- utils.lua:1575). A round end leaves it near 1 (utils.lua:2307, the last held card's (i-0.999)/(n-0.998)).
local NIL_PERCENT, ROUND_END_PERCENT = 1.0, 1.0
M.NIL_PERCENT = NIL_PERCENT
local CARRY -- the percent the last planned stream left behind (nil = native's nil)
-- animation_steps_carried(stream, view, pre_view) -> ops, meta: animation_steps() on the carried percent, then carry what the stream leaves
function M.animation_steps_carried(stream, view, pre_view)
	if type(stream) == "table" then stream.percent, stream.carried = CARRY, true end
	local ops, meta = M.animation_steps(stream, view, pre_view)
	CARRY = meta.percent
	return ops, meta
end
function M.round_ended() CARRY = ROUND_END_PERCENT end

local PRESENT = ctx.present -- generated wire_types.present, or nil until the server side generates it (every Kind then animation step lists as unknown)
function M.set_present(t) PRESENT = t end

local function num(x)
	local n = tonumber(x)
	if n == nil then return x end
	return n
end

local function lower(s) return type(s) == "string" and s:lower() or s end

-- ---- the planner (PURE) --------------------------------------------------------------------------------------------

-- Where an entry's effect animation lands: the copier if present, else the source; a card-phase entry (PLAYED / HELD with a cardId) lands
-- on the card. A face-down joker has a slot and no uid. Returns a plain { uid, slot } table (fields may be nil).
local function anchor_of(e)
	-- A RETRIGGER follows vanilla: a JOKER repeating a card (Mime on a held card; Blueprint / Brainstorm copying it) voices "Again!" on
	-- the joker, the copier when one copies it (card.lua:2879-2884, :2315/:2329); a SEAL (Red Seal) voices it on the card itself
	-- (card.lua:2242-2250). The card-phase rule below would put a joker's Again! on the held card.
	if e.kind == "RETRIGGER" then
		if e.origin == "SEAL" and e.cardId ~= nil then return { uid = e.cardId } end
		if e.origin == "JOKER" then
			if e.copierUid ~= nil or e.copierSlot ~= nil then return { uid = e.copierUid, slot = e.copierSlot } end
			if e.sourceUid ~= nil or e.slot ~= nil then return { uid = e.sourceUid, slot = e.slot } end
		end
	end
	if (e.phase == "PLAYED" or e.phase == "HELD" or e.kind == "HOOK_DISCARD") and e.cardId ~= nil then
		return { uid = e.cardId }
	end
	if e.copierUid ~= nil or e.copierSlot ~= nil then return { uid = e.copierUid, slot = e.copierSlot } end
	if e.sourceUid ~= nil or e.slot ~= nil then return { uid = e.sourceUid, slot = e.slot } end
	if e.cardId ~= nil then return { uid = e.cardId } end
	return {}
end

-- The effect-key rows (PURE): what SMODS.calculate_effect queues for ONE key of a joker's effect on a scored card that is not the joker. A blocking
-- immediate event juices effect.juice_card and the scored card at 0.1 (utils.lua:1559-1565); when the effect names its `card` (a per-card
-- joker step: eval_card's reply carries card = the joker) the key's own juice_card(effect.card) follows (the 0.7 pop: utils.lua:1310 / :1357,
-- game_object.lua:4046; common_events.lua:1364-1369). A per-card joker step has one key and names its card: two events. A reaction to another
-- joker (Baseball Card: Xmult_mod + message, card.lua:3793-3804) has two keys and names NO card (state_events.lua:745 sets juice_card only):
-- one event a key, both jokers in it. `scored` nil = a played / held card, whose own popup juices it in the same frame.
local function effect_key_rows(card, scored)
	local sub = { { game_call = "juice_up", card = card, scale = 0.1, cite = "utils.lua:1560" } }
	if scored ~= nil then
		sub[2] = { game_call = "juice_up", card = scored, scale = 0.1, cite = "utils.lua:1562" }
		return { { game_call = "event", trigger = "immediate", rows = sub, cite = "utils.lua:1560" } }
	end
	return { { game_call = "event", trigger = "immediate", rows = sub, cite = "utils.lua:1560" }, { game_call = "juice_card", card = card, cite = "SE:705" } }
end
P.effect_key_rows = effect_key_rows -- shared with lib/basic_animations.lua (op_rows)

-- The primitive a WireEvent animation step lists as (PRESENT.event): a string, or a table by cause (Destroyed), or { primitive = ... }.
local function op_rows(op, p) return P.op_rows(op, p) end -- the op's own rows (lib/basic_animations.lua; read when a animation steps runs, for a queued reply)
local function event_primitive(present, ev)
	local t = present and present.event
	if type(t) ~= "table" then return nil end
	local r = t[ev.kind]
	if r == nil and ev.cause ~= nil then r = t[tostring(ev.kind) .. "_" .. tostring(ev.cause)] end
	if type(r) == "table" then
		if ev.cause ~= nil and r[ev.cause] ~= nil then r = r[ev.cause] elseif r.primitive ~= nil then r = r.primitive end
		if type(r) == "table" then r = r.primitive end
	end
	return r
end

-- Returns the resolved text and whether the message row asks for a signed amount.
local function NAME_OF_KEY(key) return ctx.content and ctx.content.name_of(key) or nil end -- the content store's display name (the table in force)
-- The active shake's START: vanilla starts a joker's juice_card_until loop in one context (DNA / Trading Card first_hand_drawn,
-- Loyalty Card joker_main, Invisible Joker end_of_round). M.animation_steps emits the start at that context's effect animation; lib/active.lua answers WHICH jokers arm
-- (server view) and in which context each rule's loop starts.
local Active = ctx.load_lib("lib/active.lua")
local QUEUED_PAY_HOLD = 0.45 -- the effect animation a queued payout's words hold (card.lua:2866 delay = 0.45)
local ACTIVE_PLAY_SYNC = 0.73 -- state_events.lua:566-568: hands_played moves this long after the play press (measured on play-dna)
-- The rows of a use style's own effect_animation (lib/present.lua STYLE.use.stamp / .miss): the used card's shake, and for a style with words
-- the silent text on the used card and its sounds (a sound with `after` rings from its own non-blocking event).
local USE_STYLE_CITE = "card.lua:1789-1836"
local function use_juice_row(style)
	return { game_call = "juice_up", card = { used = true }, scale = style.juice.scale, rot_amount = style.juice.rot_amount, cite = USE_STYLE_CITE }
end
local function use_say_rows(style, words)
	local t, rows = style.text, {}
	rows[#rows + 1] = { game_call = "attention_text", text = words, plain = true, scale = t.scale, hold = t.hold, major = "used", backdrop = t.backdrop,
		align = t.align, offset = t.offset, in_pack = t.in_pack, silent = true, cite = USE_STYLE_CITE }
	local now = {}
	for _, snd in ipairs(style.sounds or {}) do
		local row = { game_call = "play_sound", cue = snd.cue, cite = USE_STYLE_CITE }
		if snd.after then
			rows[#rows + 1] = { game_call = "event", trigger = "after", delay = snd.after, real = true, blockable = false, blocking = false, rows = { row }, cite = USE_STYLE_CITE }
		else
			now[#now + 1] = row
		end
	end
	for _, row in ipairs(now) do rows[#rows + 1] = row end
	rows[#rows + 1] = use_juice_row(style)
	return { { game_call = "event", trigger = "after", delay = style.delay, rows = rows, cite = USE_STYLE_CITE } }
end
M.use_say_rows = use_say_rows

-- The words of a MESSAGE the steps player voices itself: the style table's ONE answer (Present.message_words), the same text the walk
-- (lib/calc.lua) says for the same message. `P.localize` is the shell's (lib/player.lua); absent (a bare animation steps) -> the generated row.
local function message_text(present, key) return Present.message_words(present, key, P.localize) end
M.message_text = message_text

-- `#1#` in a loc string is the entry's amount; signed rows render "+1" / "-1" (the PLAYER substitutes, never the table).
local function subst(text, amount, signed)
	if type(text) ~= "string" or not text:find("#1#", 1, true) then return text end
	local n = tonumber(amount)
	local s = ""
	if n ~= nil then
		if n == math.floor(n) then s = signed and string.format("%+d", n) or string.format("%d", n)
		else s = (signed and n >= 0) and ("+" .. tostring(n)) or tostring(n) end
	end
	return (text:gsub("#1#", (s:gsub("%%", "%%%%"))))
end

-- The effect animation rows of one migrated entry (PURE): present.effect_animations picks the flow and builds, check_row vets every row.
local function effect_animation_rows(e, bctx)
	return Present.effect_animations(e, bctx, FLOWS)
end

-- Split a built row list into the HUD rows (hand_text, a card-less effect key) and the popup rows, keeping each list's order.
local function split_rows(rows)
	local totals, popups = {}, {}
	for _, r in ipairs(rows) do
		if r.game_call == "hand_text" or (r.game_call == "effect" and r.card == nil) then totals[#totals + 1] = r else popups[#popups + 1] = r end
	end
	return totals, popups
end

-- a level-up voiced by a consumable (entry origin CONSUMABLE) ends with vanilla's hand-text reset
-- A Chicot that ARRIVES while a boss is live (card.lua pinned dump :783-786 add_to_deck: Blind:disable, timpani, ph_boss_disabled) is the adding
-- action's reply: CREATE, then a MESSAGE DISABLED of origin JOKER carrying NO context (the round-start say has setting_blind, Luchador's
-- selling_self). No joker calculate answers it (vanilla runs it from add_to_deck, not a context), so the create effect animation that makes the card runs it
-- (BASIC ANIMATION.materialize -> calc.arrive), never a generic text. An arrival with no create of its stream to ride keeps the entry's own voice.
local function is_arrival(e)
	return type(e) == "table" and e.kind == "MESSAGE" and e.message == "DISABLED" and e.origin == "JOKER" and e.context == nil and e.sourceUid ~= nil
end
-- the materialize op (already planned) of the joker the arrival names: the effect animation that runs add_to_deck
local function arrival_ride(ops, e)
	for k = #ops, 1, -1 do
		if ops[k].p == "materialize" and ops[k].uid == e.sourceUid then return ops[k] end
	end
	return nil
end

function M.animation_steps(stream, view, pre_view, present)
	present = present or PRESENT
	local ops, meta = {}, { kind = stream and stream.kind, residuals = 0 }
	local entries = (type(stream) == "table" and stream.entries) or {}
	local events = (type(stream) == "table" and stream.events) or {}
	local function add(op) ops[#ops + 1] = op; return op end
	-- A card created INTO THE HAND by the blind's own entry (the view-to-view step BLIND_SELECT -> BLIND_ACTIVE; the hand was empty until the
	-- deal) exists only after the opening deal: vanilla's first_hand_drawn runs behind it (game.lua:3227-3230). Server-vs-server, no native read.
	local function enters_hand_after_deal(zone)
		return zone == "HAND" and type(pre_view) == "table" and pre_view.phase == "BLIND_SELECT"
			and type(view) == "table" and view.phase == "BLIND_ACTIVE" or nil
	end
	local function residual(row, detail, expected, got, tag)
		meta.residuals = meta.residuals + 1
		local op = { p = "residual", row = row, detail = detail, expected = expected, got = got }
		for k, v in pairs(tag or {}) do op[k] = v end
		return add(op)
	end

	-- do this reply's USE_DESTROY steps have cards made behind them (USE_CREATE steps)? Then the destroy carries their lead.
	-- The same question for the use's own money (a DOLLARS step of the consumable) and for a copy (USE_COPY) behind its joker destroys.
	local use_creates, use_money, use_copies = false, false, false
	for _, e in ipairs(entries) do
		if type(e) == "table" then
			if e.style == "USE_CREATE" then use_creates = true end
			if e.style == "USE_COPY" then use_copies = true end
			if e.kind == "DOLLARS" and e.origin == "CONSUMABLE" and e.message == nil then use_money = true end
		end
	end
	local use_with = use_creates and "creates" or (use_money and "money") or "plain"
	local money_destroy, copy_cleared = nil, false -- the destroy look this reply's money sits behind; did a destroy batch keep the copy's wait

	-- bookkeeping (a2 rules 2, 3): which uid a lifecycle primitive already rendered; the value each (uid, field) shows now (the
	-- pre-view's card rows, then whatever a planned restamp set), so a restamp is planned only for a field that really changes
	local rendered = { materialize = {}, dissolve = {}, discard = {} }
	local shown = {}
	local function claim(basic_animation, uid)
		if uid == nil then return true end
		local set = rendered[basic_animation]
		if set[uid] then return false end
		set[uid] = true
		return true
	end
	local function norm(v) return v ~= nil and lower(tostring(v)) or nil end
	for _, c in ipairs((pre_view and pre_view.hand) or {}) do
		if type(c) == "table" and c.uid ~= nil then
			for _, f in ipairs(MUTATE_FIELDS) do if c[f] ~= nil then shown[tostring(c.uid) .. "|" .. f] = norm(c[f]) end end
		end
	end
	-- true (and recorded) when the field's shown value differs from `to`
	local function changes(uid, field, to)
		local key = tostring(uid) .. "|" .. field
		local n = norm(to)
		if shown[key] == n then return false end
		-- the server encodes a cleared field as NONE in a view row and null in an entry: a field never shown is already NONE
		if shown[key] == nil and n == "none" then return false end
		shown[key] = n
		return true
	end

	-- LEVELUP names its hand in targetKey (enum name); levels chain per hand, from the pre-view's handLevelRows. The net Level
	-- events of a hand some entry already voiced are claimed (one net event can cover several entries).
	local level_now = {} -- hand -> level after the last planned LEVELUP of it
	local level_claimed = {} -- hand -> true once an entry voiced it
	local level_vals = {} -- hand -> { level, chips, mult } the last planned level-up of it ended at: a second level-up of the hand opens on these
	local function hand_row(v, hand)
		for _, r in ipairs((type(v) == "table" and v.handLevelRows) or {}) do if r.hand == hand then return r end end
		return nil
	end
	-- the level effect animation carries the server's name / chips / mult (the reply view's row) when that row is at `to`; never native tables
	-- The cadence opens on the OLD values: from_chips / from_mult are the pre-view row's, only when that row is at `from`.
	-- A level effect animation is vanilla's level_up_hand in one of two settings. STANDALONE (a Planet / Black Hole use card.lua:1264-1267, Burnt
	-- Joker's pre_discard card.lua:2748-2753: no play is on screen): the hand text opens on the old values and is reset to blank after.
	-- IN A PLAY (Space Joker's before-context state_events.lua:623-636: the stream has an INFO entry, the hand-name effect animation already shows
	-- the hand): level_up_hand alone, no opening and no reset, the text simply moves to the new mult / chips / level.
	local in_play = false
	for _, e in ipairs(entries) do if type(e) == "table" and e.kind == "INFO" then in_play = true; break end end
	-- The server's chips / mult for `hand` at level `to` (these are what the game's level function is HANDED, F.upgrade_hand): the reply view's
	-- row when it is at `to`; for a hand the reply levels more than once, the numbers BETWEEN the pre row and the reply's row, one server step per
	-- level (Core.level_value_at, the one in-between rule the joker walk's queue shares, lib/calc.lua M.level_answer). nil when the rows do not
	-- say: the op then carries no number, so F.upgrade_hand's call asks for it, finds none, and BB.level_value counts the miss (calc M.level_miss)
	-- and keeps the shown number. Pure: nothing here reads a native table.
	local function numbers_at(hand, to)
		local r, pr, t = hand_row(view, hand), hand_row(pre_view, hand), tonumber(to)
		if r == nil or t == nil then return nil, nil end
		if tonumber(r.level) == t then return num(r.chips), num(r.mult) end
		local l0, l1 = pr and tonumber(pr.level), tonumber(r.level)
		return Core.level_value_at(l0, pr and tonumber(pr.chips), l1, tonumber(r.chips), t),
			Core.level_value_at(l0, pr and tonumber(pr.mult), l1, tonumber(r.mult), t)
	end
	local function level_op(hand, from, to, anchor, consumable, joker_pct)
		local standalone = consumable == true or not in_play
		-- a Planet's level-up with no source on the entry juices the card being used (level_up_hand's `card`, common_events.lua:480-485); the
		-- player resolves { used = true } to the consumable in G.play when the effect animation plays, so a buy-and-use / pack pick names its card too
		if consumable == true and (anchor == nil or (anchor.uid == nil and anchor.slot == nil)) then anchor = { used = true } end
		local op = { p = "level", hand = hand, from = from, to = to, name = hand, anchor = anchor,
			reset = standalone, inplay = (not standalone) or nil,
			frame = meta.kind == "tag" or nil } -- a tag's own stream: the level-up sits inside the tag's hand-text frame (lib/effect_animations/hand_frame.lua)
		-- a joker's in-play level-up voices its own 'Level Up!' message first (card.lua:3423-3424 -> state_events.lua:629-633), on the running percent
		if not standalone and joker_pct ~= nil then op.message, op.pct = { key = "k_level_up_ex", plain = true }, joker_pct end
		local r = hand_row(view, hand)
		if r then op.name = r.display or hand end
		op.chips, op.mult = numbers_at(hand, to)
		local pr = hand_row(pre_view, hand)
		local prev = level_vals[hand]
		if prev and tonumber(prev.level) == tonumber(from) and prev.chips ~= nil and prev.mult ~= nil then
			op.from_chips, op.from_mult = prev.chips, prev.mult -- chained, as level_now chains the level
		elseif pr and tonumber(pr.level) == tonumber(from) then op.from_chips, op.from_mult = num(pr.chips), num(pr.mult) end
		level_vals[hand] = { level = to, chips = op.chips, mult = op.mult }
		return op
	end
	-- the absolute round score the count-up ends at: the reply view's, else the pre-view's plus the hand's final score
	local function score_target(final)
		local v = view and tonumber(view.roundScore)
		if v ~= nil then return v end
		local p, f = pre_view and tonumber(pre_view.roundScore), tonumber(final)
		if p ~= nil and f ~= nil then return p + f end
		return nil
	end

	local card_of_uid = {} -- uid -> the CREATED event's identity
	for _, ev in ipairs(events) do
		if ev.kind == "CREATED" and ev.uid ~= nil and type(ev.card) == "table" then card_of_uid[ev.uid] = ev.card end
	end

	local base = pre_view and tonumber(pre_view.money) or nil
	if base == nil then
		for _, ev in ipairs(events) do if ev.kind == "MONEY" and tonumber(ev.from) then base = tonumber(ev.from); break end end
	end
	local running = base
	local any_dollars = false
	-- An ease carries the PLANNED delta (native eases apply in a tail event, so reading the live counter would be stale):
	-- dollars also track the running total the cleanup is measured against.
	local function ease_op(counter, amount)
		if counter == "dollars" then
			any_dollars = true
			if running ~= nil then running = running + amount end
			return { p = "ease", counter = "dollars", by = amount, to = running }
		end
		return { p = "ease", counter = counter, by = amount }
	end

	-- the running popup percent of this stream: a play starts it at 0.3; a carried stream (animation_steps_carried) continues stream.percent
	-- (nil = native's nil); the round end and cash-out streams set their own percents per row and keep the 0.3 start
	local carried = type(stream) == "table" and stream.carried == true
	local percent = (meta.kind == "play" or not carried) and PERCENT_START or tonumber(stream.percent)
	local context_walked = {} -- the once-per-play contexts (the context row's walk = "once") already raised by a walk op of this stream
	local convert_order, convert_cadence, convert_entry, convert_zone = {}, {}, {}, {} -- uid -> cadence / entry / zone (the entry's own) of a conversion consumable's targets
	-- A joker's MESSAGE that answers destroyed playing cards names them (`batch`, Core.batch_uids): vanilla raises remove_playing_cards ONCE for the
	-- pass, from the play's destroying_cards step (state_events.lua:832, before the shatter / dissolve events are queued: the FIRST DESTROY of the
	-- batch) or from the discard loop (:457, after the last card was dissolved: the LAST one). The walk op sits there; the messages are `none`.
	local batch_walk_before, batch_walk_after
	if meta.kind == "play" or meta.kind == "discard" then
		local want, own_at, any = {}, nil, false
		for i, e in ipairs(entries) do
			local b = Core.context_owned(e) and Core.batch_uids(e) or nil
			if b ~= nil then
				any, own_at = true, own_at or i
				for _, u in ipairs(b) do want[u] = true end
			end
		end
		if any then
			local first, last
			for i, e in ipairs(entries) do
				if type(e) == "table" and e.kind == "DESTROY" and e.targetUid ~= nil and want[e.targetUid] then first = first or i; last = i end
			end
			local uids = {}
			for u in pairs(want) do uids[#uids + 1] = u end
			table.sort(uids)
			local at = (meta.kind == "discard" and last or first) or own_at -- no DESTROY of the batch on the reply: the message's own place
			if meta.kind == "discard" and first ~= nil then batch_walk_after = { at = at, uids = uids } else batch_walk_before = { at = at, uids = uids } end
		end
	end
	local function batch_walk(w, i)
		ops[#ops + 1] = { p = "walk", context = "remove_playing_cards", removed = w.uids, entry = i, pct = percent, pct_set = true }
	end
	-- The active shake (lib/active.lua): `active_sync` = this stream's reply view becomes the view the loops' eval reads, at the stream's first effect_animation
	-- (vanilla's hands_played / discards_used / loyalty counters move inside the action, not when the reply lands); `active_at[i]` = the joker
	-- uids whose loop STARTS at entry i (the generated juice_card_until site's context: Loyalty's joker_main -> the hand's final step, Invisible's
	-- end_of_round -> its own entry). Both read the server's views only.
	local active_sync, active_at = false, {}
	local skind = stream and stream.kind
	if (skind == "play" or skind == "discard" or skind == "round_end") and #entries > 0 and (Active.any_can_arm(view) or Active.any_can_arm(pre_view)) then
		active_sync = true
		local actx = Core.active_context(skind)
		for _, uid in ipairs((actx and pre_view ~= nil) and Active.starts(view, pre_view, actx) or {}) do
			local at = skind == "play" and #entries or 1
			for j, e in ipairs(entries) do
				if type(e) == "table" and ((skind == "play" and e.kind == "FINAL_SCORE") or (skind ~= "play" and e.sourceUid == uid)) then at = j; break end
			end
			active_at[at] = active_at[at] or {}
			table.insert(active_at[at], uid)
		end
	end
	local group_key -- the (phase, card) group of the entry before: its incidental events are planned once, ahead of its first entry
	for i, e in ipairs(entries) do
		if batch_walk_after and batch_walk_after.at < i and not batch_walk_after.done then batch_walk_after.done = true; batch_walk(batch_walk_after, i - 1) end
		if batch_walk_before and batch_walk_before.at == i then batch_walk(batch_walk_before, i) end
		local tag = { entry = i }
		local voiced = false
		local reacted -- the joker this entry reacted to (context.other_joker), when the entry is such a reaction
		local function node(op) op.entry = i; return add(op) end
		-- One rule for every per-card message chain: vanilla runs ALL the jokers' calculate_joker for a card BEFORE that card's popups
		-- (state_events.lua:690-735), and a joker body that hands out dollars queues one blocking event of its own first (the dollar_buffer
		-- reset: card.lua:3152-3153 Golden Ticket, :3178-3179 Business Card, :3226-3227 Rough Gem, :3312-3313 Reserved Parking). The generic
		-- calculate has no body, so each such entry owns one immediate event (one frame, event.lua EventManager:update) ahead of its card's
		-- first popup; a reaction to another joker (context.other_joker, card.lua:3398-3404 Baseball Card) queues its juice event the same way.
		local function incidental(n, anchor_of_juice, cite)
			for _ = 1, n do
				local sub = {}
				if anchor_of_juice ~= nil then sub[1] = { game_call = "juice_card", card = anchor_of_juice, scale = 0.5, rot_amount = 0.5, cite = cite } end
				node({ p = "juice", incidental = true, rows = { { game_call = "event", trigger = "immediate", rows = sub, cite = cite } } })
			end
		end
		if active_sync and i == 1 then
			-- vanilla's counters move at fixed points of the action: discards_used at the press (state_events.lua:469, synchronous), hands_played
			-- 0.73 s into the play (:566-568, a play's loops tick once more before it), the round end's at its first beat.
			-- The joker ability counters (Loyalty's loyalty_remaining, Invisible's invis_rounds) ride the same active view: between a
			-- Loyalty joker_main and this sync point the badge shows the pre-play number, a window of under a second that vanilla's own
			-- tooltip does not have (it counts down inside the scoring pass); the nit is accepted, not fed earlier.
			local sync = { game_call = "active_view", view = view, cite = "state_events.lua:469" }
			local rows = { sync }
			if skind == "play" then
				sync.cite = "state_events.lua:566-568"
				rows = { { game_call = "event", trigger = "after", delay = ACTIVE_PLAY_SYNC, blocking = false, blockable = false, rows = { sync }, cite = "state_events.lua:566-568" } }
			end
			node({ p = "juice", incidental = true, active = "sync", rows = rows })
		end
		for _, uid in ipairs(active_at[i] or {}) do
			node({ p = "juice", incidental = true, active = "start", rows = { { game_call = "juice_until", card = { uid = uid }, view = view, cite = "card.lua:juice_card_until" } } })
		end
		if type(e) == "table" and (e.phase == "PLAYED" or e.phase == "HELD") and e.cardId ~= nil
			and (stream == nil or stream.kind ~= "discard") then
			local key = tostring(e.phase) .. ":" .. tostring(e.cardId)
			if key ~= group_key then
				group_key = key
				local n = 0
				for j = i, #entries do
					local o = entries[j]
					if type(o) ~= "table" or o.phase ~= e.phase or o.cardId ~= e.cardId then break end
					if o.kind == "DOLLARS" and o.origin == "JOKER" then n = n + 1 end
				end
				incidental(n, nil, "card.lua:3152-3153")
			end
		elseif type(e) == "table" and e.phase == "OTHER_JOKER" and e.origin == "JOKER" and meta.kind == "play" and (e.targetUid ~= nil or e.targetSlot ~= nil) then
			group_key = nil
			reacted = { uid = e.targetUid, slot = e.targetSlot }
			incidental(1, reacted, "card.lua:3398-3404")
			-- the reply's card (the reacting joker) is not the scored card (the joker it reacted to), so each of its two effect keys (the
			-- scoring key, then the message) owns one effect-key event: this one ahead of the readout, the message's ahead of the popup below
			node({ p = "juice", incidental = true, rows = effect_key_rows(anchor_of(e), reacted) })
		end
		local row = present and present.kind and present.kind[e.kind]
		local row_sound = CV.sound_of_kind(e.kind) -- the STYLE.sound key of this kind's own popup (nil = none)
		local first = #ops + 1
		local anchor = anchor_of(e)
		local sound_native = false -- the popup carries the row's sound itself (extra.sound / volume / pitch, CV.STYLE.sound)
		-- vanilla juices the JOKER before an effect it has on a played / held card (juice_card at state_events.lua:705-752 played,
		-- :810-838 and :211-216 held; juice_card itself is defined at common_events.lua:1120-1125). Used only for the restamp
		-- (Hiker) case, which the kind row's `juiced` does not cover; the text kinds are juiced by the play effect animations (lib/effect_animations/play.lua effect animations.play). Only when the
		-- joker is named.
		local function joker_juice()
			if e.origin ~= "JOKER" or (e.phase ~= "PLAYED" and e.phase ~= "HELD") then return end
			if e.kind == "RETRIGGER" then return end -- already anchored on the joker, whose own text pops it
			if e.copierUid == nil and e.copierSlot == nil and e.sourceUid == nil and e.slot == nil then return end
			if e.copierUid ~= nil or e.copierSlot ~= nil then
				node({ p = "juice", anchor = { uid = e.copierUid, slot = e.copierSlot } })
			else
				node({ p = "juice", anchor = { uid = e.sourceUid, slot = e.slot } })
			end
		end
		local ride = is_arrival(e) and arrival_ride(ops, e) or nil
		if ride ~= nil then
			-- a Chicot arriving mid-boss: vanilla's add_to_deck branch runs INSIDE the create's own event (card.lua :783-786), so the create effect animation of the
			-- card the entry names carries it (op.arrival, run by BASIC ANIMATION.materialize at the end of that effect_animation). No text of the player's own.
			ride.arrival = true
			node({ p = "none", reason = "arrival" })
			row = false
		elseif Core.context_owned(e) then
			-- an entry of a context the renderer raises through vanilla's own walk (lib/calc.lua) is voiced there, once; its net Level event is claimed too
			-- a per-card context (the context row's walk = "card") is raised at THIS place of the stream, for the card the entry names (BASIC ANIMATION.walk)
			if Core.context(e.context).walk == "card" and e.cardId ~= nil then
				node({ p = "walk", context = e.context, uid = e.cardId, ref = e, pct = percent, pct_set = true })
			elseif Core.context(e.context).walk == "once" and not context_walked[e.context] then
				-- a once-per-play context (before / after): one raise at its first owned entry answers all of them
				context_walked[e.context] = true
				node({ p = "walk", context = e.context, pct = percent, pct_set = true })
			else
				node({ p = "none", reason = "context_walk" })
			end
			local owned_hand = e.kind == "LEVELUP" and (e.targetKey or e.hand) or nil
			if owned_hand ~= nil then level_claimed[owned_hand] = true; level_now[owned_hand] = tonumber(e.toLevel) end
			row = false
		end
		if type(row) == "table" and (kind_style(e.kind).silent_origin or kind_style(nil))[e.origin] ~= nil then
			node({ p = "none", reason = "silent_origin" })
			row = false
		end
		if type(row) == "table" and e.opponent == true then
			-- the Nemesis's side (an Asteroid on the viewer): the kind's `opponent` sub-row, anchored on the consumable that did it;
			-- absent sub-row -> nothing to voice, and no residual
			row = type(row.opponent) == "table" and row.opponent or nil
			if row ~= nil and e.sourceUid ~= nil then anchor = { uid = e.sourceUid } end
			if row == nil then
				node({ p = "none", reason = "opponent" })
				row = false
			end
		end
		if row == false then
			-- opponent entry with no sub-row: already planned as none
		elseif type(row) ~= "table" then
			node({ p = "none", reason = "unknown_kind" })
			residual("unknown_kind", tostring(e.kind), nil, nil, tag)
		else
			local basic_animation = row.primitive
			if not PRIMITIVES[basic_animation] or basic_animation == "residual" then
				node({ p = "none", reason = "unknown_primitive" })
				residual("unknown_primitive", tostring(basic_animation), nil, nil, tag)
			elseif basic_animation == "text" then
				local msg, signed
				if e.kind == "MESSAGE" then
					msg, signed = message_text(present, e.message)
					if msg == nil then
						node({ p = "none", reason = "unknown_message" })
						residual("unknown_message", tostring(e.message), nil, nil, tag)
					end
				elseif row.msg ~= nil then
					msg, signed = message_text(present, row.msg)
					if msg == nil then msg = (present.loc and present.loc[row.msg]) or row.msg end
				end
				-- `#1#` is the entry's amount; signed ("+1" / "-1") when the row (or its message row) says so
				if msg ~= nil then msg = subst(msg, e.amount, row.signed == true or signed == true) end
				-- a consumable's own MESSAGE whose kind has a use style (the miss, CV.use_message): one `after delay` event says the words on
				-- the used card, sounds and shakes it, then the hold. The style is the message kind's, never the consumable's.
				local use_say = e.kind == "MESSAGE" and msg ~= nil and e.origin == "CONSUMABLE" and CV.use_message(e.message) or nil
				if use_say then
					first = #ops + 1
					node({ p = "text", anchor = { used = true }, msg = msg, use = true, rows = use_say_rows(use_say, msg) })
					if use_say.hold then node({ p = "none", reason = "hold", hold = use_say.hold }) end
				elseif e.kind ~= "MESSAGE" or msg ~= nil then
					-- card_eval_status_text juices its card already: no separate juice effect animation. The JOKER's own pop before a per-card
					-- effect (CHIPS / MULT / XMULT / XCHIPS / DOLLARS / MESSAGE) is owned by the play effect animations (lib/effect_animations/play.lua effect animations.play)
					-- (joker_juice_anchor); planning it here too popped the joker twice (state_events.lua:705 juices once).
					-- SMODS queues the totals update BEFORE the popup for the same entry (GO:3975 modify -> :4010-4014, then card_eval_status_text
					-- :3984), so the totals node precedes the text node. An optional messages `colour` (Red Card's red "+3 Mult") wins over the row's.
					local want_totals = row.totals == true or (row.totals == nil and TOTALS_KIND[e.kind] == true)
					local colour = (type(e.colour) == "string" and e.colour ~= "") and e.colour or row.colour
					-- every voiced popup (numeric or message) takes the stream's running percent, which then rises 0.08 (SMODS percent,
					-- state_events.lua:607-608, utils.lua:1359, :1574-1575); a money consumable's use effect animation has no popup and takes none
					local use_dollars = e.kind == "DOLLARS" and msg == nil and e.origin == "CONSUMABLE"
					local pct = 0
					if not use_dollars then
						if kind_style(e.kind).unpitched then
							pct = NIL_PERCENT
						else
							pct = percent or NIL_PERCENT
							percent = (percent or 0) + PERCENT_STEP
						end
						voiced = true
					end
					if migrated(e.kind) then
						-- A popup with words on a card takes the row's sound from vanilla's own popup: the style's flag (mult_mod / Xmult_mod) makes
						-- card_eval_status_text play it with its own pitch and volume and not add generic1 (CE:854); the player then adds nothing.
						local sstyle = row_sound ~= nil and CV.sound_of(row_sound) or nil
						local sextra
						if sstyle and msg ~= nil and (anchor.uid ~= nil or anchor.slot ~= nil) then
							sound_native = true
							sextra = { sound = sstyle.name, volume = sstyle.volume, pitch = sstyle.pitch and (sstyle.pitch - 0.8) / 0.2 or nil }
						end
						-- the effect animations (joker / edition / card-edition / message / debuff popups) come from present.effect_animations; this op keeps the
						-- shape the scoring.lua post-passes key on (p = "totals" then p = "text"), with the rows to play
						local trows, prows = split_rows(effect_animation_rows(e, { anchor = anchor, percent = pct, message = msg, colour = colour,
							text_type = row.textType, totals = want_totals, sound = row_sound ~= nil, sound_extra = sextra }))
						if e.kind == "MESSAGE" and Core.context(e.context).in_event ~= nil and #prows > 0 then
							prows = { { game_call = "event", trigger = "immediate", rows = prows, cite = Core.context(e.context).in_event } }
						end
						if reacted ~= nil and #prows > 0 then
							local keyed = effect_key_rows(anchor, reacted) -- the message key's event (see the reaction above)
							for _, r in ipairs(prows) do keyed[#keyed + 1] = r end
							prows = keyed
						end
						if #trows > 0 then
							node({ p = "totals", chips = num(e.runningChips), mult = num(e.runningMult), only = TOTALS_ONLY[e.kind], rows = trows })
						end
						-- the row's sound stays on the text op (a card-less text is silent exactly when its op carries a sound)
						first = #ops + 1
						node({ p = "text", anchor = anchor, type = row.textType, amt = row.textType ~= "debuff" and num(e.amount) or nil, pct = pct, msg = msg, colour = colour, rows = prows })
					else
						if want_totals then
							node({ p = "totals", chips = num(e.runningChips), mult = num(e.runningMult), only = TOTALS_ONLY[e.kind] })
						end
						first = #ops + 1
						if use_dollars then
							-- vanilla's use effect animation (USE_EFFECT_ANIMATION): sound + juice of the used card + instant ease inside one `after 0.4` event, then
							-- the hold. No card-less popup: vanilla shows only the HUD change ease_dollars makes.
							local ub = USE_EFFECT_ANIMATION
							local amt = tonumber(e.amount) or 0
							-- the joker the same use made on a use effect animation of its own: the money is eased inside THAT event (card.lua:1772-1784)
							local made
							if CV.STYLE.use.create_money.rides then
								for k = #ops, 1, -1 do
									if ops[k].p == "materialize" and ops[k].source == e.source and use_create_effect_animation(ops[k]) then made = ops[k]; break end
								end
							end
							if made then
								made.rider = made.rider or {}
								made.rider[#made.rider + 1] = { game_call = "ease_dollars", amount = amt, instant = true, cite = "card.lua:1781" }
								local eo = ease_op("dollars", amt)
								eo.carried = true -- played by the create's event
								node(eo)
							elseif money_destroy then
								-- behind the use's destroys: delay(lead), a plain ease, then the destroy's closing delay (card.lua:1682-1687)
								node({ p = "none", reason = "hold", hold = money_destroy.lead })
								local eo = ease_op("dollars", amt)
								eo.use = true
								eo.rows = { { game_call = "ease_dollars", amount = amt, cite = "card.lua:1683" } }
								node(eo)
								if money_destroy.tail then node({ p = "none", reason = "hold", hold = money_destroy.tail }) end
							else
							local urows = {}
							if ub.cue then urows[#urows + 1] = { game_call = "play_sound", cue = ub.cue, cite = "card.lua:1385-1400" } end
							urows[#urows + 1] = { game_call = "juice_up", card = { used = true }, scale = 0.3, rot_amount = 0.5, cite = "card.lua:1385-1400" }
							urows[#urows + 1] = { game_call = "ease_dollars", amount = amt, instant = true, cite = "card.lua:1385-1400" } -- ease_dollars(0, true) still pops "+$0" and plays coin1 (card.lua:1393-1399): zero is shown
							local eo = ease_op("dollars", amt)
							eo.use = true
							eo.rows = { { game_call = "event", trigger = "after", delay = 0.4,
								rows = urows, cite = "card.lua:1385-1400" } }
							node(eo)
							if ub.hold then node({ p = "none", reason = "hold", hold = ub.hold }) end
							end
						elseif e.kind == "DOLLARS" and msg == nil and e.origin == "JOKER" and stream and stream.kind == "discard" then
							-- A joker's discard reply (Trading Card card.lua:2802-2812, Mail-In Rebate :2825-2833, Faceless Joker :2858-2870):
							-- the money is eased FIRST (inside calculate_joker, or Faceless's own event), then the message popup follows, so
							-- the ease never waits behind the popup's blocking effect animation; the popup is a message type, not the 'dollars' type (coin3).
							local amt = tonumber(e.amount) or 0
							local eo = ease_op("dollars", amt)
							local text = { p = "text", anchor = anchor, type = "jokers", pct = pct, colour = "MONEY",
								msg = (amt < 0 and "-$" or "$") .. tostring(math.abs(amt)) }
							if e.style == "SAYS_QUEUED" then
								-- the step's style: the payout is one event of the joker's own (card.lua:2862-2868), whose ease and
								-- popup queue their events from INSIDE it -- behind the loop's trips and the counter tick, one juice
								eo.rows = { { game_call = "event", trigger = "immediate", cite = "card.lua:2862",
									rows = { { game_call = "ease_dollars", amount = amt, cite = "card.lua:2864" } } } }
								node(eo)
								text.type, text.delay = "extra", QUEUED_PAY_HOLD -- card_eval_status_text(self, 'extra', ..., delay = 0.45) card.lua:2866
								text.rows = { { game_call = "event", trigger = "immediate", cite = "card.lua:2862", rows = op_rows(text, "text") } }
								node(text)
							else
								eo.rows = { { game_call = "ease_dollars", amount = amt, cite = "card.lua:2802" } }
								node(eo)
								-- the joker's returned message is voiced through SMODS.calculate_effect, which juices the joker with an immediate
								-- event of its own (utils.lua:1560 effect.juice_card:juice_up(0.1)) AHEAD of the message's own juice + popup
								-- (the pair op_rows p=juice plays); the discard reply is one entry, so the pair is this op's rows
								local pop = op_rows(text, "text")
								text.rows = { { game_call = "event", trigger = "immediate", cite = "utils.lua:1560",
									rows = { { game_call = "juice_up", card = anchor, scale = 0.1, cite = "utils.lua:1560" } } } }
								for _, r in ipairs(pop) do text.rows[#text.rows + 1] = r end
								node(text)
							end
						elseif e.kind == "DOLLARS" and msg == nil then
							-- money.lua's row is SMODS's dollars key (the ease, then the popup): it rides the text op. The ease op keeps the
							-- running total and its place for the post-passes; `carried` = the text op's key already eased this amount.
							node({ p = "text", anchor = anchor, type = row.textType, amt = num(e.amount), pct = pct, msg = msg, colour = colour,
								rows = effect_animation_rows(e, { anchor = anchor, percent = pct, instant = e.origin == "BOSS" }) })
							local eo = ease_op("dollars", tonumber(e.amount) or 0)
							eo.carried = true
							node(eo)
						else
							node({ p = "text", anchor = anchor, type = row.textType, amt = num(e.amount), pct = pct, msg = msg, colour = colour })
							if e.kind == "DOLLARS" then
								-- a messaged DOLLARS entry still eases through the game call (U:1314), never a native call from an effect_animation
								local eo = ease_op("dollars", tonumber(e.amount) or 0)
								eo.rows = { { game_call = "ease_dollars", amount = tonumber(e.amount) or 0, cite = "U:1314" } }
								node(eo)
							end
						end
					end
				end
			elseif basic_animation == "totals" then
				local trows
				-- BOSS_MODIFY too: its totals row is vanilla's own update_hand_text({sound='chips2', modded=true}) (state_events.lua:646), from effect animations.entry
				if migrated(e.kind) or e.kind == "BOSS_MODIFY" then trows = split_rows(effect_animation_rows(e, { anchor = anchor, percent = 0, totals = true, quiet = true })) end
				node({ p = "totals", chips = num(e.runningChips), mult = num(e.runningMult), only = TOTALS_ONLY[e.kind], rows = trows and #trows > 0 and trows or nil })
				if row.counter ~= nil then
					-- the round score eases TO the reply view's value, never the hand's own score; `gain` is the hand's score (vanilla
					-- plays chips2 only when it is above 0, state_events.lua:1037-1041)
					local to = score_target(e.finalScore)
					if to ~= nil then
						node({ p = "ease", counter = row.counter, to = to, gain = tonumber(e.finalScore) })
					else
						residual("round_score", "no roundScore in the view", nil, nil, tag)
					end
				end
				if e.kind == "FINAL_SCORE" then meta.final_index = meta.final_index or i; meta.final_score = e.finalScore end
			elseif basic_animation == "ease" then
				if row.counter == "chips" then
					local to = score_target(e.finalScore)
					if to ~= nil then node({ p = "ease", counter = "chips", to = to, gain = tonumber(e.finalScore) }) else residual("round_score", "no roundScore in the view", nil, nil, tag) end
				else
					node(ease_op(row.counter, tonumber(e.amount) or 0))
				end
				if e.kind == "FINAL_SCORE" then meta.final_index = meta.final_index or i; meta.final_score = e.finalScore end
			elseif basic_animation == "juice" then
				node({ p = "juice", anchor = anchor })
			elseif basic_animation == "materialize" then
				local uid = e.targetUid
				if uid == nil then
					node({ p = "none", reason = "no_uid" })
				elseif claim("materialize", uid) then
					local zone = e.zone -- said by the entry: the server knows where the card it makes goes
					-- a copy with no joker cleared ahead of it still waits out that event (card.lua:1753-1761)
					if e.style == "USE_COPY" and not copy_cleared then node({ p = "none", reason = "hold", hold = USE_COPY.clear.delay }) end
					node({ p = "materialize", zone = zone, uid = uid, key = e.targetKey, slot = e.targetSlot, anchor = anchor, style = e.style, card = card_of_uid[uid],
						origin = e.origin, source = e.source, context = e.context, copy = e.kind == "COPY" or nil, after_deal = enters_hand_after_deal(zone) })
				else
					node({ p = "none", reason = "dup_uid" })
				end
			elseif basic_animation == "dissolve" then
				-- the target is the entry's targetUid (a face-down joker, whose uid is hidden: its targetSlot); the actor's slot / sourceUid / the
				-- bound cardId never name it (Trading Card dissolved the joker on screen). A DESTROY with no target is the server's bug: loud, no guess.
				local uid = e.targetUid
				local slot = (uid == nil) and e.targetSlot or nil
				if uid == nil and slot == nil then
					log.warn("PLAYER_DESTROY_NO_TARGET: a DESTROY entry names no target (source=" .. tostring(e.source) .. ")")
					node({ p = "none", reason = "no_target" })
				elseif e.origin == "CONSUMABLE" and uid ~= nil and CV.cadence(e.style) == "sigil" and claim("dissolve", uid) then
					-- a card the use's hand-wide flip takes with it (the MP Ouija's three victims, ouija.lua:46-61): it flips with the hand and
					-- leaves between the flips, so it joins the cadence as a `gone` card instead of dissolving on a beat of its own
					local first_op = #ops + 1
					node({ p = "restamp", zone = "HAND", uid = uid, noop = true, gone = true })
					local cad = CV.cadence(e.style)
					for k = first_op, #ops do ops[k].tarot = true; ops[k].cadence = cad end
					if convert_cadence[uid] == nil then convert_order[#convert_order + 1] = uid; convert_entry[uid] = i; convert_zone[uid] = "HAND" end
					convert_cadence[uid] = cad
				elseif claim("dissolve", uid) then
					local looks = USE_DESTROYS[e.style]
					local look = (looks and uid ~= nil) and looks[use_with] or nil
					if look and look.with == "money" then money_destroy = look end
					-- the jokers a use clears ahead of its copy leave together in the copy's `before` event
					if look == nil and use_copies and e.origin == "CONSUMABLE" and e.style == nil then look = USE_COPY.clear; copy_cleared = true end
					node({ p = "dissolve", uid = uid, slot = slot,
						use_destroy = look,
						sync = (meta.kind == "discard" and e.origin == "JOKER" and uid ~= nil and not (e.sourceUid ~= nil and uid == e.sourceUid)) or nil, -- a card a joker destroys in the discard loop: start_dissolve runs in that function, not in a queued event (state_events.lua:411-416)
						eaten = (e.origin == "JOKER" and e.sourceUid ~= nil and uid == e.sourceUid) or nil }) -- a joker destroying ITSELF (Turtle Bean, Ramen, Popcorn, Gros Michel, Cavendish, Ice Cream, Seltzer: card.lua:2757, :2945, :3019, :3571, :3600)
				else
					node({ p = "none", reason = "dup_uid" })
				end
			elseif basic_animation == "discard" then
				local uid = e.cardId or e.targetUid
				if uid == nil then
					node({ p = "none", reason = "no_uid" })
				elseif claim("discard", uid) then
					node({ p = "discard", uid = uid })
				else
					node({ p = "none", reason = "dup_uid" })
				end
			elseif basic_animation == "restamp" then
				local uid = e.targetUid or e.cardId
				local n = 0
				-- a joker's change to a played card in the `individual` context (Hiker's "Upgrade!") is the walk's (Core.CONTEXT.individual):
				-- it never reaches this branch
				if e.kind == "MUTATE" and e.origin == "JOKER" and (e.phase == "PLAYED" or e.phase == "HELD") and uid ~= nil then joker_juice() end
				local first_op = #ops + 1
				for _, f in ipairs(MUTATE_FIELDS) do
					-- A joker's MUTATE entry states the card's identity AFTER the change (ScoringEngine.applyCardMods -> emit, rank / suit
					-- always set), so a null enhancement / edition / seal on it is NONE: Vampire's strip (card.lua:3862-3875) is exactly that.
					local to = e[f]
					if to == nil and e.origin == "JOKER" and e.rank ~= nil and f ~= "rank" and f ~= "suit" and f ~= "permaChips" and f ~= "permaMult" then to = "NONE" end
					if uid ~= nil and to ~= nil and changes(uid, f, to) then
						n = n + 1
						node({ p = "restamp", zone = e.zone, uid = uid, field = f, to = to,
							-- a before-phase joker's change (Midas Mask card.lua:3856-3866, Vampire :3862-3875) sets the card at once and QUEUES the
							-- card's juice_up as an event, so it lands with the joker's message, not with the restamp
							queue_juice = (e.origin == "JOKER" and e.phase == "BEFORE") or nil })
					end
				end
				-- A conversion consumable's every target flips (vanilla flips each highlighted / held card whether or not it changes:
				-- card.lua:1106-1109, :1227-1230), so its entry joins the cadence even with nothing to restamp (a no-op effect animation). The
				-- cadence is the step's style: the highlighted-card chain (card.lua:1101-1152), the whole hand's (:1222-1263) or the seal
				-- stamp. A step with no style (an edition) is a plain restamp.
				local cadence
				if e.origin == "CONSUMABLE" and uid ~= nil then cadence = CV.cadence(e.style) end
				-- A consumable's own change with no flip cadence takes the use style of the FIELD it changes (CV.use_stamp: an edition): the
				-- restamp runs INSIDE one `after delay` event with the used card's shake (op.effect_animation), then the hold. Never keyed by the consumable.
				local stamped
				if e.kind == "MUTATE" and e.origin == "CONSUMABLE" and cadence == nil then
					for k = first_op, #ops do
						local st = CV.use_stamp(ops[k].field, e.zone)
						if st then
							ops[k].effect_animation = { trigger = "after", delay = st.delay, rows = { use_juice_row(st) }, cite = USE_STYLE_CITE }
							stamped = st
						end
					end
				end
				if stamped and stamped.hold then node({ p = "none", reason = "hold", hold = stamped.hold }) end
				if cadence ~= nil then
					if n == 0 then node({ p = "restamp", zone = e.zone, uid = uid, noop = true }) end
					for k = first_op, #ops do ops[k].tarot = true; ops[k].cadence = cadence end
					if convert_cadence[uid] == nil then convert_order[#convert_order + 1] = uid; convert_entry[uid] = i; convert_zone[uid] = e.zone end
					convert_cadence[uid] = cadence
				elseif n == 0 then
					node({ p = "none", reason = "no_change" })
				end
			elseif basic_animation == "level" then
				local hand = e.targetKey or e.hand
				if hand == nil then
					node({ p = "none", reason = "no_hand" })
					residual("level_hand", "LEVELUP names no hand", nil, nil, tag)
				else
					local amount = tonumber(e.amount) or 0
					local from = level_now[hand]
					if from == nil then
						local r = hand_row(pre_view, hand)
						from = r and tonumber(r.level) or nil
					end
					local to = tonumber(e.toLevel)
					if from == nil and to ~= nil then from = to - amount end
					if to == nil and from ~= nil then to = from + amount end
					level_now[hand] = to
					level_claimed[hand] = true
					node(level_op(hand, from, to, anchor, e.origin == "CONSUMABLE", e.origin == "JOKER" and (percent or NIL_PERCENT) or nil))
				end
			else -- "none"
				node({ p = "none", reason = tostring(row.reason or e.kind) })
			end
			-- a row naming a sound has it played by the player on its first op, whatever the primitive
			if row_sound ~= nil and ops[first] ~= nil and ops[first].p ~= "residual" and ops[first].p ~= "none" then ops[first].sound = row_sound; ops[first].sound_native = sound_native or nil end -- (sound_native: the popup plays it, the player adds nothing)
		end
		-- a retrigger and a before-phase joker effect raise the running percent 0.08 even when nothing was voiced (utils.lua:2240, :293-295)
		if not voiced and (e.kind == "RETRIGGER" or (e.phase == "BEFORE" and e.origin == "JOKER")) then percent = (percent or 0) + PERCENT_STEP end
	end
	if batch_walk_after and not batch_walk_after.done then batch_walk_after.done = true; batch_walk(batch_walk_after, #entries) end

	-- A before-phase joker mutates its card INSIDE calculate_joker (card.lua:3862-3875 Vampire, :3856-3866 Midas Mask: the card changes and its
	-- juice_up is queued as an event) and only then returns the message the caller voices, so the card's effect animation is queued AHEAD of that joker's own
	-- message whichever order the reply lists them in.
	for i = 2, #entries do
		local e, prev = entries[i], entries[i - 1]
		if type(e) == "table" and type(prev) == "table" and e.kind == "MUTATE" and e.origin == "JOKER" and e.phase == "BEFORE"
			and prev.kind == "MESSAGE" and prev.origin == "JOKER" and prev.phase == "BEFORE"
			and prev.sourceUid == e.sourceUid and prev.slot == e.slot then
			local moved, rest, at = {}, {}, nil
			for k, o in ipairs(ops) do
				if o.entry == i and o.p == "restamp" then moved[#moved + 1] = o
				else
					if o.entry == i - 1 and at == nil then at = #rest + 1 end
					rest[#rest + 1] = o
				end
			end
			if #moved > 0 and at ~= nil then
				local out = {}
				for k = 1, #rest do
					if k == at then for _, m in ipairs(moved) do out[#out + 1] = m end end
					out[#out + 1] = rest[k]
				end
				ops = out
			end
		end
	end

	-- A conversion consumable's targets take the SERVER's final identity on the cadence's own restamp effect animation, never on a second untagged
	-- one: every identity field of the reply view's hand row that still differs from what is shown is restamped inside the cadence (a
	-- field the entry sends as null for NONE included), and the full row rides the ops so the effect animation stamps debuffed / forced / facing too.
	local converted = {}
	for _, uid in ipairs(convert_order) do
		converted[uid] = true
		local vrow
		for _, r in ipairs((type(view) == "table" and view.hand) or {}) do
			if type(r) == "table" and r.uid == uid then vrow = r; break end
		end
		if vrow ~= nil then
			for _, f in ipairs(MUTATE_FIELDS) do
				if vrow[f] ~= nil and changes(uid, f, vrow[f]) then
					add({ p = "restamp", zone = convert_zone[uid], uid = uid, field = f, to = vrow[f], tarot = true, cadence = convert_cadence[uid],
						entry = convert_entry[uid] })
				end
			end
			local full = {}
			for k, v in pairs(vrow) do full[k] = v end
			for _, o in ipairs(ops) do
				if o.p == "restamp" and o.tarot and o.uid == uid then o.row = full end
			end
		end
	end

	-- vanilla ends a consumable's creation loop with delay(0.6) (card.lua:1413): the last such effect animation holds the queue
	for k = #ops, 1, -1 do
		local o = ops[k]
		if o.p == "materialize" and use_create_effect_animation(o) then o.last = true; break end
	end
	-- A use's USE_CREATE steps make their playing cards in ONE `after 0.7` event queued after the destroy and ahead of the closing
	-- delay(0.3) (card.lua:1311-1366): the first create carries the lead, the last one the tail
	for k = 1, #ops do
		local o = ops[k]
		if o.p == "materialize" and o.style == "USE_CREATE" then
			o.create_lead = o.create_lead or USE_DESTROY_CREATE.creates
			for j = #ops, k, -1 do
				local l = ops[j]
				if l.p == "materialize" and l.style == "USE_CREATE" then l.create_tail = USE_DESTROY_CREATE.tail; break end
			end
			break
		end
	end

	-- a2 rule 3: the WireEvents no entry claimed become net ops after the steps, in event order
	local money_event
	for i, ev in ipairs(events) do
		local tag = { event = i }
		local function node(op) op.event = i; return add(op) end
		if ev.kind == "MONEY" then
			money_event = ev
		elseif ev.kind == "LEVEL" then
			if not level_claimed[ev.hand] then node(level_op(ev.hand, ev.from, ev.to)) end
		else
			local basic_animation = event_primitive(present, ev)
			if basic_animation == nil or not PRIMITIVES[basic_animation] then
				node({ p = "none", reason = "unknown_event" })
				residual("unknown_event", tostring(ev.kind), nil, nil, tag)
			elseif basic_animation == "none" then
				node({ p = "none", reason = "event_" .. tostring(ev.cause or ev.kind) })
			elseif basic_animation == "materialize" then
				if claim("materialize", ev.uid) then
					-- a card created INTO THE HAND by the blind's own entry (the view-to-view step BLIND_SELECT -> BLIND_ACTIVE: the hand was
					-- empty until the deal) exists only after the opening deal: vanilla's first_hand_drawn runs behind it (game.lua:3227-3230)
					node({ p = "materialize", zone = ev.zone, uid = ev.uid, key = ev.key, slot = ev.slot, card = ev.card, after_deal = enters_hand_after_deal(ev.zone) })
				end
			elseif basic_animation == "dissolve" then
				if claim("dissolve", ev.uid) then node({ p = "dissolve", zone = ev.zone, uid = ev.uid }) end
			elseif basic_animation == "restamp" then
				local f = lower(ev.field)
				-- a conversion's target restamps inside the cadence (above); a view-diff CHANGED event for it is the same change
				if not converted[ev.uid] and changes(ev.uid, tostring(f), ev.to) then
					node({ p = "restamp", zone = ev.zone, uid = ev.uid, field = f, to = ev.to, from = ev.from })
				end
			else
				node({ p = "none", reason = "event_" .. tostring(basic_animation) })
			end
		end
	end

	-- a2 rule 4: the money cleanup is LAST. Running dollars = baseline + the DOLLARS entries; skipped when it already equals the
	-- view (ease_dollars(0) would pop "+$0"). A mismatch cleanups by its own planned remainder to the server's number. It is
	-- "explained" (no residual) only when NO DOLLARS entry was planned and a MONEY WireEvent states the net change (a shop buy
	-- has no DOLLARS entry: the event is the explanation); a miss after DOLLARS entries is always a residual.
	local target = view and tonumber(view.money) or nil
	if target ~= nil and running ~= nil and running ~= target then
		local explained = (not any_dollars) and money_event ~= nil and tonumber(money_event.to) == target
		if not explained then residual("money", "running dollars differ from the view", target, running) end
		add({ p = "ease", counter = "dollars", by = target - running, to = target, cleanup = true, explained = explained })
	end
	-- a DISCARD stream's created card (Purple Seal, card.lua:2264-2267) has vanilla's "+1 <set>" popup on its source card, queued before the
	-- card's own create event is queued first and the text second (measured vanilla: create 0.07, attention "+1 Tarot" 0.08): the popup
	-- op FOLLOWS each materialize, as lib/effect_animations/play.lua's text_after does in a play
	if stream and stream.kind == "discard" then
		local shaped = {}
		for _, o in ipairs(ops) do
			shaped[#shaped + 1] = o
			if o.p == "materialize" then shaped[#shaped + 1] = { p = "create_text", key = o.key, style = o.style, anchor = o.anchor, entry = o.entry } end
		end
		ops = shaped
	end
	meta.percent = percent
	return ops, meta
end

-- ---- what the other parts read (P) ---------------------------------------------------------------------------------------
P.Present, P.Core, P.FLOWS, P.CV, P.NAME_OF_KEY = Present, Core, FLOWS, CV, NAME_OF_KEY -- (the player reads P.CV.sound_of for a step's sound)
P.use_create_effect_animation, P.PERCENT_STEP = use_create_effect_animation, PERCENT_STEP
function P.present() return PRESENT end -- a getter: M.set_present replaces the table
function P.clear_carry() CARRY = nil end
end --@wrap
