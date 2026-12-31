-- The single scoring function every server-made joker carries. It decides nothing itself.
-- It finds what the server said this joker did and hands it to the game's mod library in the shape it expects, so the normal popup and shake play.
-- Called by the mod library for every joker in every scoring step. No entry for a joker is normal.
--
-- Technical notes:
-- This is the one generic `calculate` that every mod-registered joker carries (serverlatro.lua: BB.calc_joker). It looks up the
-- server's entry for this joker in this context and hands it to SMODS in SMODS' return shape; SMODS and vanilla then play the popup and
-- the juice themselves. No entry for a joker is the normal case and answers nil. An entry that no joker took is reported as a divergence,
-- never skipped silently.
--
--   M.begin(steps, view, pre_view)   index the reply's entries of the owned contexts (by joker uid, or by slot for a face-down joker)
--   M.raise(name, context)           show the server's pre rows on the hands, run vanilla's walk with context[name] = true; a level-up in it is
--                                    answered with the server's numbers (M.walk_level_value), and nothing native is written or put back
--   M.finish()                       report every entry no joker consumed through the DIVERGENCE channel, drop the index
-- The entries the walk owns (lib/render/core.lua CONTEXT) are skipped by the steps player: one rule, by context.
-- Shape: `return function(S, F, ctx) ... return M end`; see lib/transport.lua for the conventions.
--

return function(S, F, ctx) --@wrap
local log = ctx.log --@wrap
local M = {} --@wrap

local Core = ctx.load_lib("lib/render/core.lua")
-- HOW an entry looks is lib/present.lua's ONE style per effect kind; nothing here or there is keyed by a joker.
-- WHAT a created card says ("+1 <set>") and its colour are the same table's (CREATE_SAYS).
local Present = ctx.load_lib("lib/present.lua")
local Voice = Present.jokers()
local BOSS_DISABLE, SLICE = ctx.load_lib("lib/effect_animations/boss_disable.lua"), ctx.load_lib("lib/effect_animations/slice.lua")
local HAND_CREATE, COPY, COUNTER = ctx.load_lib("lib/effect_animations/hand_create.lua"), ctx.load_lib("lib/effect_animations/copy.lua"), ctx.load_lib("lib/effect_animations/counter.lua")

-- WHAT a message says (vanilla's loc key per message, the variable keys, the amount-as-text set) is the style table's too (lib/present.lua).
local VANILLA_MESSAGE, VARIABLE_MESSAGE, COUNTER_MESSAGE, AMOUNT_TEXT = Present.VANILLA_MESSAGE, Present.VARIABLE_MESSAGE, Present.COUNTER_MESSAGE, Present.AMOUNT_TEXT
M.VANILLA_MESSAGE, M.VARIABLE_MESSAGE = VANILLA_MESSAGE, VARIABLE_MESSAGE
-- The press walk's waiter (vanilla's own queued event, run late) asks for its answer
local IN_QUEUED_EVENT = false -- true while the press walk's waiter (vanilla's own queued event, run late) asks for its answer

-- HOW a context's walk is raised (late, per card, per entry, the pinch, what it raises, the late release) is the context row's: lib/render/core.lua CONTEXT.
local ctx_row = Core.context
-- What a joker's non-scoring answer in the play's `individual` context says is an `extra` link in the presenter's colour (lib/present.lua: Wee Joker :3480 none, Lucky Cat
-- :3467 MULT, Hiker :3454 CHIPS; its MUTATE has no message of its own on the messages: a MUTATE of this context IS that 'Upgrade!').
-- Vanilla's play loop updates the totals readout before it voices a joker's effect on a scored card (state_events.lua evaluate_play, the
-- `jokers` branch of an individual effect: update_hand_text({delay = 0}, {chips = extras.hand_chips and hand_chips, ...}) ahead of
-- card_eval_status_text); with no chip/mult change the values are nil. `answer` makes it while the joker's calculate runs, i.e. before SMODS
-- queues the effect's juice and text, so the text sits behind the same blocking event as in vanilla (no second effect key, no second juice).
local function totals_poke()
	local f = rawget(_G, "update_hand_text")
	if f then f({ delay = 0 }, {}) end
end


-- How a joker's sliced target leaves (the dissolve time, the juice) is the slice style's rows: lib/effect_animations/slice.lua.


-- The colour of a plain MESSAGE is the grammar's (Voice.callout); none = the status text's own default.
-- What a joker DOES in the same calculate as it says a line is the step's own style, never the message key: BOSS_DISABLE = it disabled the boss with
-- the words (Luchador card.lua :2745-2750 says ph_boss_disabled, then G.GAME.blind:disable()). The mod redraws the boss rule from the server
-- flag (F.render_boss_hand_rule), never native Blind:disable. SMODS runs `message` before `func`, as vanilla says it first.


-- How a joker's own destroy inside the end_of_round calculate leaves: vanilla calls SMODS.destroy_cards(self, nil, nil, true) (the 4th
-- argument is the PINCH animation: the retired Steamodded fork utils.lua SMODS.pinch_and_remove) from the calculate itself, BEFORE it returns its
-- message (card.lua :3419-3424 Gros Michel / Cavendish). The walk owns a joker's destroy of itself (Core selective_owned); its look is the presenter's
-- pinch style, asked with the step's own messages style (a destroy that saves the run is the plain destroy_cards(self), card.lua:3054: it dissolves).


local IDX = nil -- the reply being rendered: { entries = {{ e, key, consumed }}, by_key, raised, view, pre_view, feeds }

-- ---- pure core --------------------------------------------------------------------------------------------------------------

local function entry_key(e)
	if e.sourceUid ~= nil then return "u:" .. tostring(e.sourceUid) end
	if e.slot ~= nil then return "s:" .. tostring(e.slot) end
	return nil
end

local function row_of(view, hand)
	for _, r in ipairs((type(view) == "table" and view.handLevelRows) or {}) do
		if r.hand == hand then return r end
	end
	return nil
end

-- What the walk's level-up must start from and land on, from the SERVER's rows: per hand the pre row (level / chips / mult), the levels
-- the entries raise in total, and the post row (level / chips / mult). The two rows only name the numbers in between when one hand is
-- levelled twice in a walk (M.level_answer, Core.level_value_at); the numbers themselves are handed to SMODS's level
-- function when it asks (M.walk_level_value), never written into the native hand. The arithmetic only re-expresses two server numbers; no
-- hand is picked and no amount is invented.
function M.server_level_values(entries, view, pre_view)
	local by_hand, order = {}, {}
	for _, e in ipairs(entries or {}) do
		if Core.context_owned(e) and e.kind == "LEVELUP" then
			local hand = e.targetKey or e.hand
			local f = by_hand[hand]
			if hand ~= nil and f == nil then
				local pre, post = row_of(pre_view, hand), row_of(view, hand)
				if pre and post and tonumber(pre.level) and tonumber(post.level) and post.display ~= nil then
					f = { hand = hand, display = post.display, level = tonumber(pre.level), chips = tonumber(pre.chips), mult = tonumber(pre.mult),
						post_level = tonumber(post.level), post_chips = tonumber(post.chips), post_mult = tonumber(post.mult) }
					by_hand[hand] = f; order[#order + 1] = f
				end
			end
		end
	end
	for _, f in ipairs(order) do
		-- `shown`: the rows say a hand that really changes level, with all four numbers (M.raise feeds the pre row to the walk's opening only then)
		f.shown = f.post_level ~= f.level and f.chips ~= nil and f.mult ~= nil and f.post_chips ~= nil and f.post_mult ~= nil
	end
	return order
end

-- The chips and mult the server says a hand shows at level `to` (pure): the post row's when `to` is the last level the walk reaches, else the
-- numbers between the pre row and the post row (Core.level_value_at: the one in-between rule, shared with the animation steps). nil when the
-- rows do not say.
function M.level_answer(f, to)
	if f == nil or to == nil then return nil end
	if f.post_level == to and f.post_chips ~= nil and f.post_mult ~= nil then return { chips = f.post_chips, mult = f.post_mult } end
	local chips = Core.level_value_at(f.level, f.chips, f.post_level, f.post_chips, to)
	local mult = Core.level_value_at(f.level, f.mult, f.post_level, f.post_mult, to)
	if chips == nil or mult == nil then return nil end
	return { chips = chips, mult = mult }
end

-- The level-up answers of the walk in flight, keyed by (hand, parameter), first in first out: the LEVELUP answer fills it, SMODS's level
-- function drains it through BB.level_value (the fork asks mult first, then chips, for each level-up). Cleared at the end of every walk.
local LEVEL_QUEUE = {}
local WALK_DEPTH = 0 -- M.raise calls in flight
M.level_misses = 0   -- counted: a level-up asked (inside a walk or not) that the server gave no number for

-- One entry per level-up: the server's chips, mult and level for it (false = the rows did not say, so the ask for it is a miss and the queue
-- keeps its place for the level-ups behind it).
local function level_push(hand, answer)
	local q = LEVEL_QUEUE[hand]
	if q == nil then q = {}; LEVEL_QUEUE[hand] = q end
	for _, parameter in ipairs({ "chips", "mult", "level" }) do
		q[parameter] = q[parameter] or {}
		local v = answer[parameter]
		if v == nil then v = false end
		table.insert(q[parameter], v)
	end
end

-- Hands already reported as having no server number: said once per hand while ONE walk or ONE animation call runs (the fork asks once per
-- parameter), and cleared when it ends. Outside both, every miss is its own level-up and is counted and said.
local LEVEL_MISSED = {}
local CALL_OPEN = false -- an animation level-up call (serverlatro.lua F.upgrade_hand) is in flight

local function level_queue_clear() LEVEL_QUEUE = {}; LEVEL_MISSED = {} end

local function inside_walk() return WALK_DEPTH > 0 or (IDX ~= nil and IDX.native == true) end

-- A level-up the server gave no number for (`parameter` is "chips", "mult" or "level"): counted and said as a DIVERGENCE, and answered with the
-- shown value `cur`, never nil (nil would let native's own formula decide: it must never run while a server run is live). The one place a miss
-- is counted; the animation feed (serverlatro.lua BB.level_value) and the walk's queue (M.walk_level_value) both end here.
function M.level_miss(hand, parameter, cur)
	local scoped = CALL_OPEN or inside_walk()
	if scoped and LEVEL_MISSED[hand] then return cur end
	if scoped then LEVEL_MISSED[hand] = true end
	M.level_misses = M.level_misses + 1
	log.warn("DIVERGENCE calc: a level-up of " .. tostring(hand) .. (inside_walk() and " inside a walk" or " outside a walk") .. " has no server number; it keeps the shown " .. tostring(parameter) .. " (" .. tostring(cur) .. ")")
	return cur
end

-- An animation level-up call opens (the glue's F.upgrade_hand runs ONE synchronous level_up_hand): its misses are said once per hand.
function M.level_call(open)
	CALL_OPEN = open == true
	if not inside_walk() then LEVEL_MISSED = {} end
end

-- What SMODS's level function asks (the fork's BB.level_value, asked BEFORE native's own func, only while a server run is live): the server's
-- number for this hand's parameter, in the order the walk's LEVELUP answers gave them. This is the feed's last stop: a level-up the animation
-- steps announce is answered before it gets here (serverlatro.lua F.upgrade_hand hands the call its own numbers). An EMPTY queue (or a place
-- the rows did not fill) is a miss: M.level_miss answers the CURRENT value, never nil.
function M.walk_level_value(hand, parameter, cur)
	local q = LEVEL_QUEUE[hand]
	local list = q and q[parameter]
	if list ~= nil and #list > 0 then
		local v = table.remove(list, 1)
		if v ~= false then return v end
	end
	return M.level_miss(hand, parameter, cur)
end

local function message_text(present, key) return (Present.message_words(present, key, rawget(_G, "localize"))) end

M.message_text = message_text

-- Index the reply's entries of the owned contexts. `localize_fn(key)` (the shell's) answers a loc key's text.
function M.begin(steps, view, pre_view, events)
	M.clear()
	local idx = { entries = {}, by_key = {}, raised = {}, view = view, pre_view = pre_view, level_now = {}, cards = {} }
	-- a card created straight into the deck has no view row: its identity is the CREATED event's `card` (the server's), by uid
	for _, ev in ipairs(type(events) == "table" and events or {}) do
		if type(ev) == "table" and ev.kind == "CREATED" and ev.zone == "DECK" and ev.uid ~= nil and type(ev.card) == "table" then
			idx.cards[ev.uid] = ev.card
		end
	end
	for _, e in ipairs(type(steps) == "table" and steps or {}) do
		if type(e) == "table" and Core.context_claimed(e) then
			local rec = { e = e, key = entry_key(e), consumed = false, order = #idx.entries + 1 }
			idx.entries[#idx.entries + 1] = rec
			if rec.key ~= nil and Core.context_owned(e) then
				local k = tostring(e.context) .. "|" .. rec.key
				idx.by_key[k] = idx.by_key[k] or {}
				table.insert(idx.by_key[k], rec)
			end
		end
	end
	-- an entry the server left unbound (the joker's own DESTROY) rides with the NEXT entry of the same joker that is bound to
	-- a card: vanilla destroys the joker on the card where it says "Eaten!"; no later bound entry = the first card that asks
	local next_card = {}
	for i = #idx.entries, 1, -1 do
		local rec = idx.entries[i]
		if rec.key ~= nil then
			if rec.e.cardId ~= nil then next_card[rec.key] = rec.e.cardId end
			rec.card = rec.e.cardId or next_card[rec.key]
		end
	end
	idx.level_writes = M.server_level_values(steps, view, pre_view)
	IDX = idx
	return #idx.entries
end

function M.clear() IDX = nil; CALL_OPEN = false; level_queue_clear() end

-- Does the open walk own an entry of this context and message (until the walk ends)? The view-driven renders leave its effect animation to the walk.
function M.pending(context, message)
	if IDX == nil then return false end
	for _, rec in ipairs(IDX.entries) do
		if tostring(rec.e.context) == context and rec.e.message == message and Core.context_owned(rec.e) then return true end
	end
	return false
end

-- The uids of the owned CREATE entries a walk will voice (held back from the row fixes the screen until the walk spawns them).
function M.owned_creates(steps)
	local out = {}
	for _, e in ipairs(type(steps) == "table" and steps or {}) do
		if Core.context_owned(e) and (e.kind == "CREATE" or e.kind == "COPY") and e.targetUid ~= nil then out[#out + 1] = e.targetUid end
	end
	return out
end

-- first_hand_drawn is raised by SMODS behind the opening deal's state flip, which the mod's own deal replaces (lib/render/renderer.lua): the
-- reply's entries of that context are NOT voiced by the player at the select. They are taken out of the stream here (with the net view events of the
-- cards they create) and handed to the renderer, which arms and raises the walk at the flip. Returns the stream without them and the taken part
-- ({ steps, events, uids }, nil when the reply has none).
function M.split_first_hand(r)
	local steps, events, taken, uids, by_uid = {}, {}, {}, {}, {}
	for _, e in ipairs(type(r.replay) == "table" and r.replay or {}) do
		if e.context == "first_hand_drawn" and e.origin == "JOKER" and e.kind == "CREATE" and e.targetUid ~= nil then
			taken[#taken + 1] = e; uids[#uids + 1] = e.targetUid; by_uid[e.targetUid] = true
		else
			steps[#steps + 1] = e
		end
	end
	if #taken == 0 then return r, nil end
	local tev = {}
	for _, ev in ipairs(type(r.events) == "table" and r.events or {}) do
		if type(ev) == "table" and ev.uid ~= nil and by_uid[ev.uid] then tev[#tev + 1] = ev else events[#events + 1] = ev end
	end
	return { replay = steps, events = events }, { replay = taken, events = tev, uids = uids }
end

-- The walk itself, at the flip: arm (index, hold the creates), SMODS' own raise, report and release.
function M.first_hand_walk(taken, view, pre_view)
	if type(taken) ~= "table" then return 0 end
	local n = M.arm_native("first_hand_drawn", taken.replay, view, pre_view, taken.events)
	if n == 0 then return 0 end
	M.raise("first_hand_drawn", {}, F.smods_calculate_context)
	M.walk_done("first_hand_drawn")
	return n
end

-- The reply's entries the context walk does NOT own: what the event player voices (the owned ones are answered by the jokers).
-- The net view-diff events of the cards an owned CREATE makes are the walk's too (the player would materialize them from the diff otherwise).
function M.without_owned(r)
	local steps, events, owned = {}, {}, {}
	for _, e in ipairs(type(r.replay) == "table" and r.replay or {}) do
		if Core.context_owned(e) then
			if (e.kind == "CREATE" or e.kind == "COPY" or e.kind == "DESTROY") and e.targetUid ~= nil then owned[e.targetUid] = true end
		else
			steps[#steps + 1] = e
		end
	end
	for _, ev in ipairs(type(r.events) == "table" and r.events or {}) do
		if not (type(ev) == "table" and ev.uid ~= nil and owned[ev.uid]) then events[#events + 1] = ev end
	end
	return { replay = steps, events = events }
end

-- A walk vanilla raises ITSELF (state_events.lua new_round: setting_blind): index the reply, hold the creates the walk will make, and mark the
-- context raised so the joker calculate answers while native runs it. Returns the number of entries indexed. M.walk_done is the end of the walk.
-- The uids the walk `name` will make, claimed at the reply: the entries are stamped (so the player leaves them to the jokers' calculate) and
-- the caller holds the cards back until the walk runs, which may be a moment later (the open waits behind vanilla's use_card).
function M.claim(name, steps)
	if ctx_row(name).raises then Core.stamp_raised(steps, ctx_row(name).raises) end
	return M.owned_creates(steps)
end

-- `name` is one walk's name, or a list of the names ONE flow raises (a sale raises selling_self inside Card:sell_card and selling_card right after it).
function M.arm_native(name, steps, view, pre_view, events)
	local names = type(name) == "table" and name or { name }
	-- the contexts a native walk raises from inside a joker's own calculate (Marble Joker's playing_card_joker_effects, card.lua :2996)
	for _, n in ipairs(names) do
		if ctx_row(n).raises then Core.stamp_raised(steps, ctx_row(n).raises) end
	end
	local n = M.begin(steps, view, pre_view, events)
	if n == 0 then M.clear(); return 0 end
	IDX.native = true -- a walk vanilla raises itself: a level-up asked from here on is the walk's (M.walk_level_value)
	for _, w in ipairs(names) do
		IDX.raised[w] = true
		if w == "setting_blind" then M.setting_blind_active = true end -- evidence for the lovely runtime check (F.lovely_runtime_tick)
	end
	IDX.marks = M.mark_targets(steps)
	IDX.held = M.owned_creates(steps)
	if #IDX.held > 0 then F.wait_for_animation_creates(IDX.held) end
	return n
end

-- A SALE's walks (vanilla: Card:sell_card's eval_card{selling_self} and G.FUNCS.sell_card's calculate_context{selling_card}, button_callbacks.lua
-- pinned dump :2365-2369), active for EVERY sale from the reply, never for the sales a guess calls reacting. The server's TAG_GRANTED entry
-- carries no speaker (ReplayEntry.tagStep: origin and context null): the one card that can speak in a sale's own eval is the sold card, so it is
-- named here, before the stamp. A Double Tag's extra copy ("double") is the held Double's own, not the sold card's.
-- `sold` = { uid = the sold card's server uid | nil, slot = its 0-based row index }. `self_walk` = Card:sell_card has NOT run yet, so its selling_self
-- eval will run inside the active window (a sale that started at the press ran it before the reply: its selling_self entries stay the player's).
-- Returns the number of entries the walks answer.
function M.arm_sale(steps, view, pre_view, events, sold, self_walk)
	if self_walk then
		for _, e in ipairs(type(steps) == "table" and steps or {}) do
			if type(e) == "table" and e.kind == "TAG_GRANTED" and e.origin == nil and e.context == nil and e.source ~= "double" then
				e.origin, e.context = "JOKER", "selling_self"
				if sold.uid ~= nil then e.sourceUid = sold.uid else e.slot = sold.slot end
			end
		end
	end
	return M.arm_native(self_walk and { "selling_self", "selling_card" } or { "selling_card" }, steps, view, pre_view, events)
end

-- G.FUNCS.sell_card's own raise (button_callbacks.lua pinned dump :2368), through SMODS' walk, right behind the sale's queued events
function M.raise_selling_card(card)
	return M.raise("selling_card", { card = card }, F.smods_calculate_context)
end

-- Does the reply carry counter entries the walk eases (Burglar)? Then the select's counter assert waits for the walk's own event.
function M.owns_counters(steps)
	for _, e in ipairs(type(steps) == "table" and steps or {}) do
		if Core.context_owned(e) and (e.kind == "HANDS" or e.kind == "DISCARDS") then return true end
	end
	return false
end

-- The joker a DESTROY entry names: by uid, by slot only when the uid is absent (a face-down joker).
local function target_of(e)
	local cards = G and G.jokers and G.jokers.cards
	if type(cards) ~= "table" then return nil end
	if e.targetUid ~= nil then
		for _, c in ipairs(cards) do if c.slatro_uid == e.targetUid then return c end end
		return nil
	end
	if e.targetSlot ~= nil then return cards[e.targetSlot + 1] end
	return nil
end

-- The targets of the owned DESTROY entries are marked the way the player marks a dissolve at EMIT (slatro_dissolving): the row fixes the screen
-- the reply's view runs leave a card that is on its way out alone, so the walk's slice event is the ONE removal. Returns the marked cards.
function M.mark_targets(steps)
	local marks = {}
	for _, e in ipairs(type(steps) == "table" and steps or {}) do
		if Core.context_owned(e) and e.kind == "DESTROY" then
			local v = target_of(e)
			if v ~= nil and not v.slatro_dissolving then v.slatro_dissolving = true; marks[#marks + 1] = v end
		end
	end
	return marks
end

-- The native walk is over (lovely calc.setting_blind_done): report what no joker voiced, let go of the creates not made.
function M.walk_done(name)
	if IDX == nil or not IDX.raised[name] then return 0 end
	local held, marks = IDX.held, IDX.marks
	local n = M.finish()
	-- a target no joker sliced (the walk never asked its slicer) is the repair's again
	for _, v in ipairs(marks or {}) do if not v.getting_sliced then v.slatro_dissolving = nil end end
	if held and #held > 0 then
		if ctx_row(name).late_release then
			-- vanilla's create is its own event behind the blocking events the open queued (card.lua :2702): the hold lasts until it has run
			G.E_MANAGER:add_event(Event({ func = function() pcall(F.release_creates, held); return true end }))
		else
			pcall(F.release_creates, held)
		end
	end
	return n
end

-- The words and the colour ({ key, colour }, lib/present.lua CREATE_SAYS with the step's own style) of a CREATE entry's message and whether the created card is a joker / consumable the rows spawn (`area`);
-- `set_of(key)` answers a catalog key's set (the shell's), nil for a playing card.
function M.create_entrance(e, set_of)
	local set = e.targetKey ~= nil and set_of(e.targetKey) or nil
	if set ~= nil then return Present.create_says(set, nil, e.style), set end
	-- a playing card's key carries its enhancement ("8h[STONE]"): the entry's own field, no joker named
	local enh = e.enhancement or (type(e.targetKey) == "string" and e.targetKey:match("%[(%u+)%]")) or nil
	return Present.create_says(nil, enh, e.style), nil
end

-- The SMODS return-table of one entry (plain data in, plain data out); nil when the Kind has no 1:1 key.
local function colour_of(path)
	local c = G and G.C
	for part in tostring(path):gmatch("[^.]+") do c = type(c) == "table" and c[part] or nil end
	return c
end

-- (a steps entry's targetKey is already the NATIVE key: messages.native_line, where the line is decoded)
local function set_of(key)
	local center = G and G.P_CENTERS and G.P_CENTERS[key]
	return center and center.set or nil
end

-- A CREATE: the held card is made on its own event (the ONE create path: F.spawn_created, from the server's row) and the "+1 <set>" status
-- text follows it on the joker, as vanilla queues them (card.lua:2530-2543). `state.said` keeps the text to one per joker and context.
-- A card the server created into the DECK (Marble Joker, card.lua:2980-2995): vanilla builds it in G.play (invisible), materializes and
-- emplaces it there on an event, and draw_card()s the top of G.play to the deck after the status text. Built from the server's row by the
-- rows renderer's builder; the materialize, emplace and the draw are vanilla's own functions.
local function deck_make(m)
	local rr = F.render.renderer
	if not (rr and rr.build_card and G and G.play and G.deck) then return false end
	local row = {}
	for k, v in pairs(m.row) do row[k] = v end
	row.uid = m.uid
	local card = rr.build_card(row)
	if not card then return false end
	local x, y = G.play.T.x + G.play.T.w / 2, G.play.T.y
	if card.T then card.T.x, card.T.y = x, y end
	if card.VT then card.VT.x, card.VT.y = x, y end
	card.states.visible = nil
	card:start_materialize({ G.C.SECONDARY_SET.Enhanced })
	card:add_to_deck()
	G.play:emplace(card)
	-- the reply's view already counts this card: the pile keeps its place free until the draw lands it (one writer of the count, sync_pile)
	if rr.deck_arriving then rr.deck_arriving(m.uid, m.view) end
	return true
end

-- The server's hand row of a uid in the reply's view (the card a joker made into the hand), and whether a hand card can be built at all.
local function hand_row(uid)
	local rr = F.render.renderer
	if not (rr and rr.build_card and G and G.hand and G.deck) then return nil end
	for _, r in ipairs((IDX.view and IDX.view.hand) or {}) do
		if r.uid == uid then return r end
	end
	return nil
end

-- A joker makes a card INTO THE HAND inside first_hand_drawn: the hand_create style's rows (lib/effect_animations/hand_create.lua), played by the row
-- player. The card and its seal are the SERVER's hand row for the entry's uid, never a roll.
local function hand_create_effect(rec, state)
	local row = hand_row(rec.e.targetUid)
	if row == nil then return nil end
	local rows = HAND_CREATE.build(nil, { row = row, made = {}, anchor = { native = state.card } }, Present.fill)
	return { func = function() F.player.play_flow(rows) end }
end

-- A made card through the ONE create op (lib/player.lua create_card): its entrance and materialize / emplace order are the presenter's
-- (lib/present.lua create_entrance: one entrance style per area). No event player (a bare spec) = F.spawn_created's own order.
local function create_made(m)
	local pl = F.player
	if pl and pl.create_card then return pl.create_card(m.uid, m.key, m) end
	return F.spawn_created(m.uid, m.key, nil, m.from)
end

local function create_effect(rec, name, loc, state)
	local e = rec.e
	if name == "first_hand_drawn" and e.kind == "CREATE" and e.targetUid ~= nil and (e.targetKey == nil or set_of(e.targetKey) == nil) then
		return hand_create_effect(rec, state)
	end
	local msg, set = M.create_entrance(e, set_of)
	local eff = {}
	local drow = set == nil and e.targetUid ~= nil and IDX.cards[e.targetUid] or nil
	-- every card the joker makes in this walk is made in ONE event (vanilla's loop, card.lua:2532-2538): the first CREATE carries the func
	if (set ~= nil and e.targetUid ~= nil) or drow then
		local made = state.made
		if made == nil then
			made = {}
			state.made = made
			local function spawn_all()
				for _, m in ipairs(made) do
					if m.row then deck_make(m) else create_made(m) end
				end
				return true
			end
			eff.func = function()
				G.E_MANAGER:add_event(Event({ func = function()
					return spawn_all()
				end }))
			end
		end
		made[#made + 1] = { uid = e.targetUid, key = e.targetKey, row = drow, view = IDX.view, origin = e.origin, source = e.source, context = name, area = set == "Joker" and "jokers" or "consumeables" }
		if drow then
			state.draws = (state.draws or 0) + 1
			state.draw_uids = state.draw_uids or {}
			state.draw_uids[#state.draw_uids + 1] = e.targetUid
		end
	end
	if msg ~= nil and not state.said[rec.key] then
		state.said[rec.key] = true
		local text = loc(msg.key)
		if text ~= nil then state.message = { message = text, colour = msg.colour and colour_of(msg.colour) or nil } end
	end
	if eff.func == nil then return state.made ~= nil and {} or nil end
	return eff
end

-- Words said from an event queued behind everything queued by then. Asked from the press walk's waiter, which IS vanilla's queued event, the
-- words are said by it (a second queued event would sit a whole close behind vanilla's).
local function queued_words(card, text, colour, hold)
	local function say() card_eval_status_text(card, "extra", nil, nil, nil, { message = text, colour = colour, card = card, delay = hold }) end
	if IN_QUEUED_EVENT then return { func = say } end
	return { func = function() G.E_MANAGER:add_event(Event({ func = function() say(); return true end })) end }
end

-- A joker destroys another joker at the round start: the target is marked getting_sliced AT the call (later asks of the walk skip it), then
-- the slice style's rows (lib/effect_animations/slice.lua: ONE event juices the destroyer and dissolves the target).
local function slice_effect(rec, state, name)
	local e = rec.e
	local target, slicer = target_of(e), state.card
	if target == nil or slicer == nil then return nil end
	target.getting_sliced = true
	target.slatro_dissolving = true
	local rows = SLICE.build(nil, { slicer = { native = slicer }, target = { native = target }, style = e.style }, Present.fill)
	return { func = function() F.player.play_flow(rows) end }
end

-- A joker copies a card: the copy style's rows (lib/effect_animations/copy.lua), played by the row player. WHERE the copy goes is the copied card's
-- set (a joker at once, a consumable on its own event, a playing card into the hand); WHAT it is comes from the server's row, the native
-- copy_card never decides. The words ("Duplicated!", "Copied!") are the walk's message entries, around this func.
local function copy_effect(rec, name)
	local e = rec.e
	local set = e.targetKey ~= nil and set_of(e.targetKey) or nil
	local c
	if set == "Joker" or set == "Tarot" or set == "Planet" or set == "Spectral" then
		if e.targetUid == nil or not F.spawn_created then return nil end
		local area = set == "Joker" and "jokers" or "consumeables"
		c = { uid = e.targetUid, key = e.targetKey, joker = set == "Joker", consumable = set ~= "Joker",
			info = { uid = e.targetUid, key = e.targetKey, origin = e.origin, source = e.source, context = name, area = area, from = e.cardId } }
	else
		local row = hand_row(e.targetUid)
		if row == nil then return nil end
		c = { playing = true, row = row, made = {} }
	end
	local rows = COPY.build(nil, c, Present.fill)
	return { func = function() F.player.play_flow(rows) end }
end

-- Counter entries of one joker in one walk are ONE event: the counter style's rows (lib/effect_animations/counter.lua), built when the answer's func
-- runs (every entry of the joker is summed by then) and played by the row player.
local function counter_effect(rec, state)
	local e = rec.e
	local first = state.counters == nil
	local c = state.counters or {}
	state.counters = c
	local n = tonumber(e.amount) or 0
	if e.kind == "HANDS" then c.hands = (c.hands or 0) + n else c.discards = (c.discards or 0) + n end
	if not first then return {} end
	local card = state.card
	-- the reply's view, taken NOW: the event below runs later and its counters row writes THIS view's counters, never a newer S.VIEW
	local view = (IDX and IDX.view) or S.VIEW
	return { func = function()
		local text = c.hands ~= nil and M.loc_var(COUNTER_MESSAGE.HANDS, { c.hands }) or nil
		local built = COUNTER.build(nil, { discards = c.discards, hands = c.hands, anchor = { native = card }, message = text,
			says = text ~= nil and card ~= nil }, Present.fill)
		local function stamp(rows) -- the mod's own queue_counters row carries the view its stream started with
			for _, row in ipairs(rows or {}) do
				if row.game_call == "queue_counters" then row.view = view end
				if row.rows then stamp(row.rows) end
			end
		end
		stamp(built)
		F.player.play_flow(built)
	end }
end

-- The joker's own end_of_round destroy: the call vanilla's calculate makes (SMODS.destroy_cards with the pinch), on the same event shape
-- (it queues its own 'immediate' event). The target is marked at the call (getting_sliced is set by destroy_cards itself).
local function pinch_effect(rec, state)
	local target = target_of(rec.e)
	-- a DESTROY naming no target is the asking joker's own (Ramen destroys `self`)
	if target == nil and rec.e.targetUid == nil and rec.e.targetSlot == nil then target = state.card end
	if target == nil then return nil end
	target.slatro_dissolving = true
	return { func = function()
		local rr = F.render.renderer
		if rr and rr.active and rr.active() and rr.retire then pcall(rr.retire, target) end
		F.smods_destroy_cards(target, Voice.pinch(rec.e.style))
	end }
end

-- A joker's create in the play's per-card step (8 Ball, card.lua pinned dump :3498-3515): ONE `extra` link carrying the status text AND the create
-- func, the text on the focused joker (SMODS puts it on the scored card), the func queueing the create as a 'before' event with no delay.
-- The text is the created SET's, the card the server's row (the ONE create path F.spawn_created); no set the table knows = nothing to voice.
local function individual_create(rec, loc, state, name)
	local e = rec.e
	local msg, set = M.create_entrance(e, set_of)
	if set == nil or msg == nil or e.targetUid == nil or not F.spawn_created then return nil end
	local uid, key = e.targetUid, e.targetKey
	local card = state.card
	-- vanilla's 8 Ball returns `card = self` on the outer table (card.lua:3515): SMODS's own pre-juice shakes it (utils.lua:1561), the create is
	-- queued, then the status text in the colour the step names (Present.create_says); no juice_card of ours
	-- the create func rides INSIDE `extra`, as vanilla's (card.lua:3500-3512): SMODS runs an extra link's message first and its func after, so the
	-- create is queued behind the text. At the top level it ran ahead of the message (the crumple before the "+1 Tarot").
	return { card = card, extra = { focus = card, message = loc(msg.key), colour = msg.colour and colour_of(msg.colour) or nil, func = function()
		G.E_MANAGER:add_event(Event({ trigger = "before", delay = 0.0, func = function()
			create_made({ uid = uid, key = key, origin = e.origin, source = e.source, context = name, area = set == "Joker" and "jokers" or "consumeables" })
			return true
		end }))
	end } }
end

-- A tag the sold card grants (Diet Cola, card.lua pinned dump :2731-2738): ONE event queued by the return's func, whose body adds the tag and plays
-- generic1 + holo1. The event IS vanilla's own: its lines are moved out of the Diet Cola branch into Card.bb_tag_grant_event (lovely
-- calc.tag_grant_call / calc.tag_grant_event) and called here, never re-typed. The one thing the event decided natively (the fixed 'tag_double'
-- through the gated add_tag) is the adder passed in: the tag is the entry's own (the server's key) and joins the row through the REAL add_tag
-- (F.native_add_tag: the global is switched off while online), so the held-tag row already shows it when the view's repair asks.
-- No helper (the patch did not apply) = no effect_animation here: the view's held-tag repair still adds the tag, and the miss is said.
local function tag_grant_effect(rec)
	local key = rec.e.targetKey
	if key == nil or not (G and G.P_TAGS and G.P_TAGS[key] and Tag) then return nil end
	-- the reply's view, taken NOW: IDX is cleared (M.clear) before the queued event runs, and the Orbital list of THIS reply is the one the
	-- granted tag's entry is in (S.VIEW can still be the view before it while the stream is voiced)
	local view = (IDX and IDX.view) or S.VIEW
	return { func = function()
		local event = type(Card) == "table" and Card.bb_tag_grant_event
		if not event then
			log.warn("[CALC] no Card.bb_tag_grant_event (lovely calc.tag_grant_event): the granted tag " .. tostring(key) .. " joins the row with no effect animation")
			return
		end
		event(function()
			-- through the one tag builder (lib/hooks/tags.lua), the same one the held row uses: an Orbital granted here takes its entry
			-- of the reply's list, never native's roll; the builder records it in the module's ledger
			local add = F.native_add_tag or rawget(_G, "add_tag")
			if add then add((F.build_tag(key, { view = view }))) end
		end)
	end }
end

local function effect_of(rec, name, loc, state)
	local e = rec.e
	-- a joker's scaling message carries the joker's numbers AFTER the step: written at the effect animation, through the row writer (generic, no key read)
	if e.kind == "MESSAGE" and e.jokerValues ~= nil and state and state.card ~= nil then F.rows_write_values(state.card, e.jokerValues) end
	if e.kind == "TAG_GRANTED" then return tag_grant_effect(rec) end
	if e.kind == "CREATE" and ctx_row(name).card_bound then return individual_create(rec, loc, state, name) end
	if e.kind == "CREATE" then return create_effect(rec, name, loc, state) end
	if e.kind == "COPY" then return copy_effect(rec, name) end
	if e.kind == "DESTROY" then
		if ctx_row(name).pinch then
			return pinch_effect(rec, state)
		end
		return slice_effect(rec, state, name)
	end
	if e.kind == "HANDS" or e.kind == "DISCARDS" then return counter_effect(rec, state) end
	if e.kind == "LEVELUP" then
		local hand = e.targetKey or e.hand
		local post = row_of(IDX.view, hand)
		local from = IDX.level_now[hand]
		if from == nil then
			local pre = row_of(IDX.pre_view, hand)
			from = pre and tonumber(pre.level) or nil
		end
		local to = tonumber(e.toLevel)
		if from == nil and to ~= nil then from = to - (tonumber(e.amount) or 0) end
		if post == nil or post.display == nil or from == nil or to == nil then return nil end
		IDX.level_now[hand] = to
		-- the server's chips / mult for this level wait in the queue until SMODS's level function asks for them (M.walk_level_value)
		local f
		for _, w in ipairs(IDX.level_writes or {}) do if w.hand == hand then f = w; break end end
		local answer = M.level_answer(f, to)
		-- the level is the entry's own toLevel; chips / mult come from the rows (false in the queue when they do not say)
		level_push(post.display, { chips = answer and answer.chips, mult = answer and answer.mult, level = to })
		return { message = loc(Voice.levelup_words(e.source, name)), level_up = to - from, level_up_hand = post.display }
	elseif e.kind == "MUTATE" and ctx_row(e.context).card_bound then
		-- the card's new permanent bonuses (any perma upgrade, never one joker's) land with the effect animation, through the row writer the sync uses
		local rr = F.render.renderer
		if (e.permaChips ~= nil or e.permaMult ~= nil) and type(state.other) == "table" and rr and rr.write_perma_row then
			rr.write_perma_row(state.other, { permaChips = e.permaChips, permaMult = e.permaMult })
		end
		local text = message_text(ctx.present, "UPGRADE")
		if text == nil then return nil end
		local c = colour_of(Voice.callout(e.source, e.context, "grows:card").colour) -- the card grows, not the joker: the style of a card's growth
		-- the outer `card` names the joker SMODS's own pre-juice shakes (utils.lua:1561 juice_up(0.1), juice_card = individual.card); the
		-- `extra` link carries no `card` (utils.lua:1359 would juice_card it a second time, juice_up(0.7): the reference shows one 0.1 pre-juice only)
		return { extra = { message = text, colour = c }, colour = c, card = state.card }
	elseif e.kind == "MESSAGE" and ctx_row(e.context).card_bound then
		local text = message_text(ctx.present, e.message)
		if text == nil then return nil end
		local vk = VANILLA_MESSAGE[e.message]
		local st = vk and Voice.callout(e.source, e.context, "key:" .. vk, e.style) or {}
		return { extra = { focus = state.card, message = text, colour = st.colour and colour_of(st.colour) or nil }, card = state.card }
	elseif e.kind == "MESSAGE" then
			local vm = VARIABLE_MESSAGE[e.message]
		if vm ~= nil and tonumber(e.amount) ~= nil then
			local vtext = M.loc_var(vm.key, { tonumber(e.amount) })
			local style = Voice.callout(e.source, name, "var:" .. vm.key, e.style)
			if vtext == nil then return nil end
			-- the colour is the message's, or the callee's default (common_events.lua:958 G.C.FILTER)
			local colour = colour_of(style.colour or "FILTER")
			-- a context the walk itself raises late: the text is made when that event runs
			-- or words whose step style is SAYS_QUEUED (every remove_playing_cards callout, by its context): they land behind everything queued by
			-- then. The plain-message path below honours the same two step styles (SAYS_QUEUED, SAYS_STILL).
			if ctx_row(name).late or e.style == "SAYS_QUEUED" then return queued_words(state.card, vtext, colour, style.hold) end
			-- the callout is its own link of the `extra` chain: SMODS runs `message` BEFORE `func`, vanilla queues it AFTER the slice event
			-- `delay` is the hold of the pace the step names (the style table's; nil = the status text's own effect_animation)
			return { extra = { message = vtext, colour = colour, delay = style.hold, no_juice = style.no_juice or nil } }
		end
		local text
		if AMOUNT_TEXT[e.message] and tonumber(e.amount) ~= nil then text = string.format("%d", tonumber(e.amount)) else text = message_text(ctx.present, e.message) end
		if text == nil then return nil end
		local vk = VANILLA_MESSAGE[e.message]
		local style = Voice.callout(e.source, name, vk and ("key:" .. vk) or "plain", e.style) -- the step's style is honoured on this path too
		if e.style == "SAYS_QUEUED" then return queued_words(state.card, text, colour_of(style.colour or "FILTER"), nil) end
		-- a boss disable at the round start is the boss_disable style's walk rows (lib/effect_animations/boss_disable.lua), played by the row player. The
		-- context carries the difference from a disable on a sale (words, then the wiggle).
		if e.style == "BOSS_DISABLE" and name == "setting_blind" and state.card ~= nil then
			local rows = BOSS_DISABLE.build(nil, { walk = true, anchor = { native = state.card }, message = text,
				colour = style.colour and colour_of(style.colour) or nil }, Present.fill)
			return { func = function() F.player.play_flow(rows) end }
		end
		local disables = e.style == "BOSS_DISABLE" and F.render_boss_hand_rule ~= nil
		return { message = text, colour = style.colour and colour_of(style.colour) or nil, no_juice = style.no_juice or nil,
			func = disables and function() pcall(F.render_boss_hand_rule, nil, true, true) end or nil }
	end
	return nil
end

-- Fold effects into ONE return table; a key already taken chains through `extra` (SMODS runs the chain in order).
local function fold(effects)
	local head, tail
	for _, eff in ipairs(effects) do
		while tail and tail.extra do tail = tail.extra end
		local into = tail or head
		local clash = false
		if into then
			for k in pairs(eff) do if into[k] ~= nil then clash = true end end
			if eff.message ~= nil and into.func ~= nil then clash = true end
		end
		if into == nil then head, tail = eff, eff
		elseif clash then tail.extra = eff; tail = eff
		else for k, v in pairs(eff) do into[k] = v end end
	end
	return head
end

-- calculate(card, context) of every registered joker. `identity` = { uid, slot } of the asking joker (the shell reads them off the card).
function M.answer(identity, context, card)
	if IDX == nil or type(context) ~= "table" then return nil end
	local name
	for n in pairs(IDX.raised) do if context[n] then name = n; break end end
	if name == nil then return nil end
	local recs = {}
	local asked = (ctx_row(name).per_card or ctx_row(name).card_bound) and type(context.other_card) == "table" and context.other_card.slatro_uid or nil
	for _, key in ipairs({ identity.uid ~= nil and ("u:" .. tostring(identity.uid)) or false, identity.slot ~= nil and ("s:" .. tostring(identity.slot)) or false }) do
		if key then
			for _, rec in ipairs(IDX.by_key[name .. "|" .. key] or {}) do
				-- a per-card context answers an entry only for the card it is bound to
				if not (ctx_row(name).per_card and rec.card ~= nil and rec.card ~= asked)
					and not (ctx_row(name).card_bound and (rec.e ~= context.slatro_entry or rec.e.cardId ~= asked)) then recs[#recs + 1] = rec end
			end
		end
	end
	local loc = M.loc
	local effects = {}
	local state = { said = {}, card = card, other = context.other_card }
	table.sort(recs, function(a, b)
		local ad, bd = a.e.kind == "DESTROY", b.e.kind == "DESTROY"
		if ad ~= bd then return ad end
		return a.order < b.order
	end)
	for _, rec in ipairs(recs) do
		if not rec.consumed then
			local eff = effect_of(rec, name, loc, state)
			if eff ~= nil then
				rec.consumed = true; effects[#effects + 1] = eff
				if ctx_row(name).card_bound then totals_poke() end
			end
			-- a CREATE that spawns nothing (a playing card made in the deck) still voices its text: consumed with the message only
			if eff == nil and rec.e.kind == "CREATE" and state.message ~= nil then rec.consumed = true end
		end
	end
	local head = fold(effects)
	-- the status text is its own link of the `extra` chain, never merged into the table of the func: it queues AFTER the create event (vanilla: card.lua:2532-2543)
	if state.message ~= nil then
		if head == nil then return state.message end
		local tail = head
		while tail.extra do tail = tail.extra end
		tail.extra = state.message
	end
	-- a deck create: vanilla's draw_card(G.play, G.deck, 90, 'up') follows the status text (card.lua:2992); it takes the top of G.play
	-- when its own event runs, behind the emplace event
	if head ~= nil and (state.draws or 0) > 0 then
		local tail = head
		while tail.extra do tail = tail.extra end
		tail.extra = { func = function()
			-- vanilla queues the deck's card_limit write as its own blocking event between the status text and the draw (card.lua:2593); the write
			-- is the server's (renderer.lua sync_pile sets card_limit from the view), the event keeps its place and its frame in the base queue
			G.E_MANAGER:add_event(Event({ func = function() return true end }))
			for _ = 1, state.draws do draw_card(G.play, G.deck, 90, "up", nil) end
			-- vanilla's playing_card_joker_effects({card}) follows each draw (card.lua :2996): the context's `cards` are the made records
			-- (the cards are built on the spawn event; the generic calculate reads no card)
			for _, m in ipairs(state.made or {}) do
				if m.row then M.raise("playing_card_added", { cards = { m } }, F.smods_calculate_context) end
			end
			-- behind the draws: the cards are on the pile, their places are taken
			local rr, uids = F.render.renderer, state.draw_uids or {}
			if rr and rr.deck_arrived then
				G.E_MANAGER:add_event(Event({ blocking = false, func = function()
					for _, u in ipairs(uids) do rr.deck_arrived(u) end
					return true
				end }))
			end
		end }
	end
	return head
end

-- The unconsumed entries of the index as plain rows: { context, kind, source, why }.
function M.unconsumed()
	local out = {}
	if IDX == nil then return out end
	for i, rec in ipairs(IDX.entries) do
		if not rec.consumed then
			local e = rec.e
			local why = (not Core.context_owned(e)) and "no return key for this Kind" or (rec.key == nil and "names no joker" or "no joker consumed it")
			out[#out + 1] = { index = i, context = e.context, kind = e.kind, source = e.source, why = why }
		end
	end
	return out
end

-- ---- shell: the only part that touches the game ----------------------------------------------------------------------------

-- the localized text of a loc key (vanilla's own localize); nil when unavailable
function M.loc(key)
	local fn = rawget(_G, "localize")
	if type(fn) ~= "function" then return nil end
	local ok, text = pcall(fn, key)
	if ok and type(text) == "string" and text ~= "ERROR" then return text end
	return nil
end

-- vanilla's variable text (localize{type='variable'}): "X1.5 Mult", "+3 Hands"; nil when unavailable
function M.loc_var(key, vars)
	local fn = rawget(_G, "localize")
	if type(fn) ~= "function" then return nil end
	local ok, text = pcall(fn, { type = "variable", key = key, vars = vars })
	if ok and type(text) == "string" and text ~= "ERROR" then return text end
	return nil
end

-- the asking joker's identity: its stamped uid, and its 0-based slot in the joker area (a face-down joker has a slot and no uid)
local function identity_of(card)
	local slot
	local area = G and G.jokers and G.jokers.cards
	if type(area) == "table" then
		for i, c in ipairs(area) do if c == card then slot = i - 1; break end end
	end
	return { uid = card and card.slatro_uid, slot = slot }
end

-- the calculate attached to every registered joker (serverlatro.lua: BB.calc_joker)
function M.calculate(card, context)
	local pending = M.press_pending_effect and M.press_pending_effect(card, context)
	if pending ~= nil then return pending end
	if IDX == nil then return nil end
	return M.answer(identity_of(card), context, card)
end

-- Raise vanilla's context `name` through SMODS' own walk. The hand rows the walk will level are SHOWN at the SERVER's pre values (a display
-- feed: SMODS's opening reads them); the level-up's new chips and mult are the server's, handed to SMODS's level function when it asks
-- (M.walk_level_value). Nothing is planted in the native per-level fields, so there is nothing to put back; the queue ends with the walk.
function M.raise(name, context, run)
	if IDX == nil then return false end
	IDX.raised[name] = true
	local view = IDX.view
	local hands = G and G.GAME and G.GAME.hands
	local fed = 0
	for _, f in ipairs(IDX.level_writes) do
		local h = hands and hands[f.display]
		if type(h) == "table" and f.shown then
			h.level, h.chips, h.mult = f.level, f.chips, f.mult
			fed = fed + 1
		end
	end
	context = context or {}
	context[name] = true
	-- which cards a joker answers for is the server's word: a debuffed card must not silence the walk (vanilla's own discard raise says the same,
	-- state_events.lua pinned dump :432). Without it SMODS drops the whole context of a debuffed other_card (a card The Pillar debuffs).
	--   CLASS: the game's own debuff check deciding which of the server's entries are shown.
	context.ignore_other_debuff = true
	WALK_DEPTH = WALK_DEPTH + 1
	local ok, err = pcall(run or F.smods_calculate_context, context)
	WALK_DEPTH = math.max(0, WALK_DEPTH - 1) -- a leave inside a walk resets it to 0: never below
	if WALK_DEPTH == 0 then level_queue_clear() end -- a nested raise (a deck-create's playing_card_added) is inside the outer walk: its queue lives on
	if fed > 0 and F.render_hand_levels then F.render_hand_levels(view) end
	if not ok then log.warn("DIVERGENCE calc: the " .. name .. " walk raised an error: " .. tostring(err)) end
	return ok
end

-- vanilla's per-card step of the play for ONE entry (SMODS.score_card, utils.lua:2247-2255): `individual` on the play area with the scored card,
-- run through the jokers' pass with main_scoring so a joker's effect juices the joker and speaks on the scored card (utils.lua:1825-1828).
-- Only the entry `e` is answered (the row's card_bound): the stream's order of the jokers' answers is the walk's order of raises.
function M.raise_card(name, card, e)
	local play = G and G.play
	return M.raise(name, { other_card = card, cardarea = play, full_hand = play and play.cards or {}, scoring_hand = play and play.cards or {},
		slatro_entry = e }, F.smods_score_jokers)
end

-- vanilla's once-per-play contexts (`before`: state_events.lua:686, `after`: :938) raised through SMODS' own walk with the play's cards. The jokers'
-- generic calculate answers every owned entry of the context from this one raise, in joker order (the row's walk = "once").
function M.raise_context(name)
	local play = G and G.play
	local cards = play and play.cards or {}
	return M.raise(name, { full_hand = cards, scoring_hand = cards }, F.smods_calculate_context)
end

-- A boss-disabling joker that ARRIVES mid-boss: the arrival rows of the boss_disable style (lib/effect_animations/boss_disable.lua), all in the
-- create's own event. The player raises it (BASIC ANIMATION.walk, Core.is_arrival); the press's view render leaves the effect animation to it while one is expected.
local ARRIVALS = 0
function M.arrival_expect() ARRIVALS = ARRIVALS + 1 end
function M.arrival_pending() return ARRIVALS > 0 end
function M.arrive(card)
	local text = M.loc(VANILLA_MESSAGE.DISABLED)
	-- the effect animation runs while the arrival still counts as pending: the view render leaves the wiggle to it
	F.player.play_flow(BOSS_DISABLE.build(nil, { anchor = { native = card }, message = text, says = card ~= nil and text ~= nil }, Present.fill))
	if ARRIVALS > 0 then ARRIVALS = ARRIVALS - 1 end
end

-- The flow that raised contexts is over: every entry of an owned context no joker consumed is reported (the player skipped it, so
-- nothing else would voice it), then the index is dropped. Returns the number reported.
function M.finish()
	local rows = M.unconsumed()
	for _, r in ipairs(rows) do
		log.warn("DIVERGENCE calc: entry #" .. tostring(r.index) .. " (" .. tostring(r.context) .. " " .. tostring(r.kind) .. " from "
			.. tostring(r.source) .. ") was not voiced by the context walk: " .. r.why)
	end
	M.clear()
	return #rows
end

-- ---- a walk vanilla raises AT THE PRESS, answered when the reply lands ----------------------------------------------------------------------
-- Vanilla raises skip_blind (button_callbacks.lua pinned dump G.FUNCS.skip_blind, inside the event the press queues) and skipping_booster (G.FUNCS.
-- skip_booster, synchronously) at the PRESS: the player already knows they skipped, so the walk is raised there and nothing of it waits for the
-- reply but the ANSWER (what a reacting joker says, which is the server's). The jokers' calculate asked while the reply is out returns ONE effect:
-- a func that queues an event at the place vanilla would have queued the joker's own words. That event retries until the reply has landed
-- (it blocks nothing: the close behind the raise runs on vanilla's own clock), then speaks the joker's entry through SMODS' own
-- trigger_effects (vanilla's card_eval_status_text path, vanilla's own delays): the words queue at the tail, where vanilla's own sit.
-- A joker with no entry says nothing. A refused reply releases every waiter quietly.
--   CLASS: a joker's reaction to a press raised from the reply (a count-up behind the reply's own latency, or a close that waited for it)
--   instead of at the press with only the answer waiting: the raise is the press's, the answer is the reply's.
local PRESS = nil -- { name, landed, refused, waiting, closed }

function M.press_open(name)
	PRESS = { name = name, landed = false, refused = false, waiting = 0, closed = false }
	return PRESS
end

function M.press_pending(name) return PRESS ~= nil and PRESS.name == name end

local function press_finish()
	local p = PRESS
	if p and p.landed and p.closed and p.waiting == 0 then
		PRESS = nil
		M.walk_done(p.name)
	end
end

-- vanilla's raise of the context is over (the end of the native call, or lovely calc.skip_blind_done inside the event)
function M.press_closed(name)
	if PRESS and PRESS.name == name then PRESS.closed = true; press_finish() end
end

-- the accepted reply: index it for the waiters. Returns the number of entries the walk answers.
function M.press_landed(name, steps, view, pre_view, events)
	local p = PRESS
	if not (p and p.name == name) then return 0 end
	local n = M.arm_native(name, steps, view, pre_view, events)
	p.landed = true
	press_finish()
	return n
end

-- the refusal (or no reply): the waiters are released and say nothing
-- `held_event_exists` = false: the press unwound its chain BEFORE the held event was queued (the events that would queue it were switched off), so
-- nothing will ever ask press_hold and the record dies with the press, never to be answered to a later chain. Any other value leaves the
-- cancel for the held event that is already live (press_hold consumes it).
--   CLASS: a verdict keyed by the chain's name outlived the press that made it and was answered to the next, unrelated chain: a stale
--   "cancel" made the PvP blind's own deal a no-op.
function M.press_refused(name, held_event_exists)
	local p = PRESS
	if not (p and p.name == name) then return end
	p.landed, p.refused = true, true
	M.clear()
	press_finish()
	if held_event_exists == false and PRESS == p then PRESS = nil end
end

-- A press whose native start runs AT the press but whose first event that needs a hidden fact waits in vanilla's queue (select blind: the
-- new_round event that raises setting_blind and deals). The reply that only releases the wait (the walk, if any, is active by the caller) ...
function M.press_release(name)
	local p = PRESS
	if not (p and p.name == name) then return end
	p.landed = true
end

-- ... and the wait itself, asked by the lovely gate in that event each time it is polled: false = the reply is not in (poll again), true =
-- go, "cancel" = the press was refused (the event does nothing). A go or a cancel consumes the press; no press open = go (an unheld run).
function M.press_hold(name)
	local p = PRESS
	if not (p and p.name == name) then return true end
	if not p.landed then return false end
	PRESS = nil
	return p.refused and "cancel" or true
end

local function press_wait(p, card, context)
	p.waiting = p.waiting + 1
	local identity = identity_of(card)
	-- blocks nothing (the close behind the raise runs on its own clock) and is held by what blocks, exactly like vanilla's own event at this place
	-- (Throwback's words sit behind skip_blind's delay(0.3), Red Card's ahead of the close's events)
	local me = Event({ trigger = "immediate", blocking = false, func = function()
		if not p.landed then return false end
			if not p.refused then
			IN_QUEUED_EVENT = true
			local aok, eff = pcall(M.answer, identity, context, card)
			IN_QUEUED_EVENT = false
			if not aok then log.warn("DIVERGENCE calc: the " .. p.name .. " answer raised an error: " .. tostring(eff)); eff = nil end
			if eff ~= nil then
				local ok, err = pcall(ctx.trigger_effects, { { jokers = eff } }, card)
				if not ok then log.warn("DIVERGENCE calc: the " .. p.name .. " answer raised an error: " .. tostring(err)) end
			end
			level_queue_clear() -- the late answer is this walk's end too
		end
		p.waiting = p.waiting - 1
		press_finish()
		return true
	end })
	G.E_MANAGER:add_event(me)
end

-- the answer of a walk raised at the press (landed or not: the reply may already be in when vanilla's raise runs): one effect whose func queues the waiter in vanilla's own place
function M.press_pending_effect(card, context)
	local p = PRESS
	if not (p and not p.closed and type(context) == "table" and context[p.name]) then return nil end
	return { func = function() press_wait(p, card, context) end }
end

-- the lovely markers' call (calc.open_booster_done, calc.skip_blind_done): vanilla's raise is over. A walk raised at the press closes (the answer may
-- still wait); any other walk ends.
function M.raise_over(name)
	local result
	if PRESS and PRESS.name == name then result = M.press_closed(name) else result = M.walk_done(name) end
	level_queue_clear() -- vanilla's raise is over: no level answer outlives it
	return result
end

ctx.on_leave(function() M.clear(); PRESS = nil; WALK_DEPTH = 0 end)
F.joker_calc = M

return M --@wrap
end --@wrap
