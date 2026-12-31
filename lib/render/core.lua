-- Calculation half of the in-round screen: plain data in, plain data out, every decision about drawing the hand and round.
-- lib/render/renderer.lua and its parts read the game and hand values to this file.

local M = {}

-- ---- the round ----------------------------------------------------------------------------------------------------------

-- (Is the renderer's round online right now? That is lib/render/screen_areas.lua's one decision: renderer.lua M.active(site) asks
-- Screen areas.screen_area; this file keeps no second copy of it.)

-- Where the state machine goes after a played hand, from the server's word only. `screen area` is the phase screen area of the reply's view
-- (lib/render/screen_areas.lua phase_screen_area): the blind goes on while the round owns it (DRAW_TO_HAND); the round-end renderer takes a won or
-- lost blind (ROUND_END, a marker: the renderer hands the screen to roundend, the native label NEW_ROUND only starts its gate); a PvP wait
-- is the wait module's (PVP_WAIT), falling back to today's SELECTING_HAND when `opts.pvp_wait` says no such module is loaded. An screen area
-- the renderer does not know (nil) ends the blind natively (NEW_ROUND).
function M.after_play_state(screen_area, opts)
	if screen_area == "round" then return "DRAW_TO_HAND" end
	if screen_area == "pvp_wait" then
		if type(opts) == "table" and opts.pvp_wait then return "PVP_WAIT" end
		return "SELECTING_HAND"
	end
	if screen_area == "roundend" or screen_area == "run_end" then return "ROUND_END" end
	return "NEW_ROUND"
end

-- ---- the context walk ---------------------------------------------------------------------------------------------------

-- ONE row per vanilla context the renderer raises itself (SMODS.calculate_context at vanilla's own point, lib/calc.lua): WHO voices an entry of
-- that context (the calculate walk or the steps player) and HOW the walk is raised. An owned entry is voiced by the walk and NEVER by the
-- steps player: one rule decided by the entry's own fields (context, origin, Kind, message), never a per-joker list. Columns:
--   blanket      every entry of a Kind in `kinds` is the walk's (a joker's calculate returns them 1:1 in SMODS' return-table shape); the other
--                rows are SELECTIVE: the stream also carries entries the player voices, so the walk owns only what a JOKER's calculate returns
--   kinds        the Kinds the walk owns          messages  the MESSAGE keys whose vanilla return is the plain localized text (the
--                amount-bearing callouts stay the player's until they have a row)
--   phase        the entry's phase must be this one
--   self_destroy the joker's destroy of ITSELF is the walk's: vanilla makes it inside the calculate (SMODS.destroy_cards(self, ...)). A destroy
--                of another card (Trading Card's discarded card) names that card and stays the player's
--   stamped      the stream carries the context from flows that raise it elsewhere, so the flow that raises it in the renderer STAMPS the
--                entries it will answer (M.stamp_raised) and only a stamped entry is owned         batched   or one that carries a `batch`
--   card_bound   raised once per ENTRY of a card: the entry's own cardId + rep name the walk's card and pass (a retriggered card is a pass of
--                its own); the raise names the entry (context.slatro_entry) and only that entry, bound to the raised card, is answered
--   per_card     raised once per CARD with context.other_card (the discard loop, state_events.lua:399-428): an entry bound to a card
--                (ReplayEntry.cardId) is answered only for that card
--   walk         where the player raises the walk for an owned entry: "card" = a `walk` op at the entry's own stream position, per card;
--                "once" = at the context's FIRST owned entry (the jokers answer every owned entry from that one raise, in joker order)
--   pinch        a joker's own destroy in this context leaves by the pinch (SMODS.destroy_cards(self, nil, nil, true))
--   late         the native walk is itself raised LATE, behind everything its caller queued: the text is made when that event runs
--   raises       the contexts the native walk of this NAME raises from its jokers: the flow stamps their entries
--   late_release the walk's creates are made by an event queued BEHIND the walk, so the hold is let go of behind it too
--   in_event     vanilla raises the context from INSIDE an event of the action itself (card.lua:1657: playing_card_joker_effects closes the
--                `after 0.7` event that creates Familiar's / Grim's / Incantation's cards), so a joker's callout is queued when that event RUNS and
--                lands behind everything already queued; the value is the cite. remove_playing_cards (state_events.lua:830-832, :455-457) and
--                using_consumeable (button_callbacks.lua:2264) are NOT: SMODS raises them synchronously at the call site. The server
--                gives every remove_playing_cards callout the one queued style (ReplayEntry.style SAYS_QUEUED, read where the answer is made)
--   arms         the stream kind in which this context's juice_card_until site starts a joker's active shake (Loyalty Card joker_main,
--                Invisible Joker end_of_round); M.active_context(stream kind) reads it
M.CONTEXT = {
	pre_discard = { blanket = true, kinds = { LEVELUP = true, MESSAGE = true, CREATE = true } },
	-- the blind-select walk also eases the counters and slices a joker INSIDE the calculate call (card.lua:2870-2979); Marble Joker's
	-- playing_card_joker_effects is raised from inside it (:2996)
	setting_blind = { blanket = true, kinds = { LEVELUP = true, MESSAGE = true, CREATE = true, DESTROY = true, HANDS = true, DISCARDS = true },
		raises = { playing_card_added = true } },
	-- end_of_round: the stream also carries held-card entries (a Blue Seal's CREATE, a gold card's DOLLARS) and the stickers' steps, the
	-- round-end player's. card.lua (post-SMODS dump): RESET :3298 Campfire, :3368 To Do List, :3409 Hit the Road; EXTINCT / SAFE and the
	-- pinch :3419-3430 Gros Michel / Cavendish
	end_of_round = { messages = { RESET = true, EXTINCT = true, SAFE = true, SAVED = true }, self_destroy = true, pinch = true, arms = "round_end" },
	joker_main = { arms = "play" }, -- not raised by the renderer (the play's count-up is the player's): the row only says where a loop arms
	-- discard: the stream also carries Trading Card / Mail-In / Faceless DOLLARS and a Purple Seal's CREATE (the player's).
	--   XMULT_UP   Yorick :3184-3194 / Hit the Road :3235-3246 (scale_card a_xmult)    UPGRADE  Castle :3215-3222 (scale_card, k_upgrade_ex)
	--   XMULT_MINUS Ramen :3170-3181 (a_xmult_minus)   MULT_MINUS Green Joker :3248-3262 (a_mult_minus)   EATEN Ramen :3167-3170 (k_eaten_ex)
	--   the one DESTROY vanilla makes inside it is Ramen's pinch (:3166 SMODS.destroy_cards(self, nil, nil, true))
	discard = { messages = { XMULT_UP = true, XMULT_MINUS = true, MULT_MINUS = true, UPGRADE = true, EATEN = true }, self_destroy = true,
		pinch = true, per_card = true },
	-- using_consumeable: raised after the use's stream, where vanilla raises it (button_callbacks.lua:2264, ahead of the use's tail). The used
	-- consumable's own LEVELUP / CREATE / DESTROY entries are the use stream's (card.lua pinned dump :3111-3142):
	--   XMULT_UP  Glass Joker :3112-3124 (a_xmult after The Hanged Man's glass) / Constellation :3132-3139 (scale_card a_xmult)
	--   MULT_UP   Fortune Teller :3126-3131 (a_mult, the run's Tarot total)
	using_consumeable = { messages = { XMULT_UP = true, MULT_UP = true } },
	-- remove_playing_cards: raised from several flows (a consumable's own destroy: use_consumeable, card.lua pinned dump :1688, ahead of
	-- using_consumeable :2264).   XMULT_UP  Canio :3070-3081 / Glass Joker :3091-3108 (scale_card a_xmult)
	-- The messages NOW says which: a joker's MESSAGE that answers destroyed playing cards carries `batch` = the targetUids of the DESTROY entries
	-- it answers (Effects.say). A MESSAGE with a batch is owned by that tie alone, from whatever flow raises the context (the play's
	-- state_events.lua:832, the discard's :457: the player animation step lists the walk, M.batch_uids); one without a batch keeps the stamp.
	remove_playing_cards = { messages = { XMULT_UP = true }, stamped = true, batched = true },
	-- playing_card_added: raised by the walk that makes the card, where vanilla's own `playing_card_joker_effects` sits (Marble Joker :2996,
	-- right after its draw_card); DNA's copy, Certificate's card, a Tarot / pack card raise it elsewhere.
	--   XMULT_UP  Hologram :2832-2842 (scale_card a_xmult, scalar_factor = #context.cards)
	playing_card_added = { messages = { XMULT_UP = true }, stamped = true, in_event = "playing_card_joker_effects" },
	-- skip_blind: raised by vanilla's own skip (button_callbacks.lua pinned dump :2815, inside the event the Skip press queues, ahead of its
	-- delay(0.3)), so a joker's words queue BEHIND that wait.   XMULT_UP  Throwback card.lua :2810 (scale_card a_xmult on skip_blind)
	skip_blind = { messages = { XMULT_UP = true }, stamped = true, raises = { skip_blind = true } },
	-- skipping_booster: raised by vanilla's own G.FUNCS.skip_booster at the press, ahead of end_consumeable (button_callbacks.lua :2604), itself
	-- an event of the skip's queue.   MULT_UP   Red Card card.lua :2819-2829 (scale_card a_mult, G.C.RED, message_delay 0.45)
	skipping_booster = { messages = { MULT_UP = true }, stamped = true, late = true, raises = { skipping_booster = true } },
	-- open_booster: raised by vanilla's own Card:open (card.lua pinned dump :2134, after the create-loop events it queues).
	--   CREATE  Hallucination :2698-2713 (a Tarot made in a 'before' event, then k_plus_tarot through card_eval_status_text)
	open_booster = { kinds = { CREATE = true }, stamped = true, raises = { open_booster = true }, late_release = true },
	-- first_hand_drawn: raised by SMODS right after the opening deal's state flip to SELECTING_HAND (the retired Steamodded fork lovely/better_calc.toml
	-- :1175-1190). The mod deals itself, so lib/render/renderer.lua raises it at that same place.
	--   CREATE  Certificate card.lua :2844-2855 (a sealed card made into the hand: the seal's sound, then the joker's own juice)
	first_hand_drawn = { kinds = { CREATE = true }, stamped = true, raises = { first_hand_drawn = true } },
	-- reroll_shop: raised by vanilla's own reroll at its lock lift (button_callbacks.lua pinned dump G.FUNCS.reroll_shop, the nested event of
	-- the after-0.3 effect animation, behind the lock release; lib/render/shop.lua).   MULT_UP  Flash Card card.lua :2783-2793 (scale_card a_mult)
	reroll_shop = { messages = { MULT_UP = true }, stamped = true, late = true, raises = { reroll_shop = true } },
	-- selling_self: raised by vanilla's own Card:sell_card (card.lua pinned dump :1599, eval_card{selling_self}) ahead of the coin / money /
	-- dissolve events it queues (every sale arms the walk, lib/calc.lua M.arm_sale):
	--   DISABLED         Luchador :2745-2752 (ph_boss_disabled, then G.GAME.blind:disable())
	--   DUPLICATED       Invisible Joker :2763-2771 (k_duplicated_ex) with its COPY (copy_card + add_to_deck + emplace, in the same call)
	--   NO_ROOM / NO_OTHER_JOKERS   Invisible Joker's refusals :2773-2778
	--   TAG_GRANTED      Diet Cola :2731-2738 (an event adding the tag, then generic1 + holo1); the server's entry carries no speaker, the sale
	--                    flow names the sold card (lib/calc.lua M.arm_sale) before it stamps
	selling_self = { messages = { DISABLED = true, DUPLICATED = true, NO_ROOM = true, NO_OTHER_JOKERS = true },
		kinds = { COPY = true, TAG_GRANTED = true }, stamped = true, raises = { selling_self = true } },
	-- selling_card: raised by vanilla's own G.FUNCS.sell_card right after Card:sell_card (button_callbacks.lua pinned dump :2365-2369).
	--   UPGRADE          Campfire :2766-2774 (scale_card x_mult: the 'Upgrade!' words behind the sale's own queued events)
	selling_card = { messages = { UPGRADE = true }, stamped = true, raises = { selling_card = true } },
	-- ending_shop: raised by vanilla's own toggle_shop (button_callbacks.lua pinned dump :2531) BEFORE the shop slides out or leaves.
	--   COPY + DUPLICATED  Perkeo :2788-2800 (an event copying a consumable with the Negative edition, then k_duplicated_ex; card.lua :2702)
	ending_shop = { messages = { DUPLICATED = true }, kinds = { COPY = true }, stamped = true, raises = { ending_shop = true }, late_release = true },
	-- individual (a PLAYED card's per-card step of the play, state_events.lua evaluate_play -> SMODS.score_card utils.lua:2247-2255): the card's
	-- own CHIPS / MULT / DOLLARS and the jokers' scoring Kinds stay the player's count-up. The walk owns what a joker's calculate answers that
	-- does NOT score, raised at the card's own place (the play frame's `walk` op, lib/calc.lua M.raise_card):
	--   MESSAGE UPGRADE  Wee Joker / Lucky Cat card.lua (pinned dump) :3460-3483 (scale_card no_message, extra = { message = k_upgrade_ex })
	--   MUTATE           Hiker :3451-3458 (perma_bonus on other_card, extra = { message = k_upgrade_ex }): the messages says it with a MUTATE and no MESSAGE
	--   CREATE           8 Ball :3498-3515 (extra = { focus = self, message = k_plus_tarot, func = the create event }): the messages names the scored
	--                    card (phase PLAYED, context individual, cardId + rep) and carries no MESSAGE: the text is derived from the CREATE
	individual = { phase = "PLAYED", card_bound = true, walk = "card", messages = { UPGRADE = true }, kinds = { MUTATE = true, CREATE = true } },
	-- before (the play's pre-scoring pass, state_events.lua:686, after the hand-name text and ahead of the first scored card). NOT owned: a
	-- joker's MUTATE of a played card (Vampire's strip, Midas Mask's gold: the player's restamp effect animation). card.lua pinned dump:
	--   UPGRADE   Spare Trousers :3808 / Square Joker :3824 / Runner :3832 (scale_card, k_upgrade_ex)
	--   MULT_UP   Green Joker :3975 (scale_card a_mult)       XMULT_UP  Vampire :3862 (scale_card a_xmult)
	--   RESET     Ride the Bus :3924 (reset_card, k_reset)
	--   COPY      DNA :3900-3913 (copy_card, add_to_deck, hand emplace, start_materialize) and its COPIED :3914-3919 (k_copied_ex, G.C.CHIPS)
	--   GOLD      Midas Mask :3856-3860 (the returned message k_gold, G.C.MONEY)
	before = { phase = "BEFORE", walk = "once", messages = { UPGRADE = true, MULT_UP = true, XMULT_UP = true, RESET = true, COPIED = true, GOLD = true },
		kinds = { COPY = true } },
	-- after (state_events.lua:938, behind the round score's ease): Ice Cream :3985 (a_chips_minus through scale_card; its melt says
	-- k_melted_ex, :3988) and Seltzer :4003 (the countdown as plain text, k_drank_ex, :4004). A joker that destroys ITSELF inside `after`
	-- does so with the pinch BEFORE it returns its message.
	after = { phase = "AFTER", walk = "once", messages = { CHIPS_MINUS = true, MELTED = true, DRANK = true, COUNT = true }, self_destroy = true,
		pinch = true },
}
local NO_CONTEXT, NONE = {}, {}
-- The row of a context (the shared empty row for a context the renderer does not raise): every column answers nil for it.
function M.context(name) return M.CONTEXT[name] or NO_CONTEXT end
function M.active_context(stream_kind)
	for name, row in pairs(M.CONTEXT) do if row.arms ~= nil and row.arms == stream_kind then return name end end
end
-- Does a sale of this row react (its def carries a SELL_SELF rule: Luchador, Diet Cola, Invisible Joker)? Decided at the PRESS from the
-- view's own rule data. A reacting sale starts at the reply (the callout's words come from it); any other sale
-- plays vanilla's exit at the press (nothing the player did not already know).
M.SELL_RULE_WHEN = "SELL_SELF"
function M.sell_reacts(row)
	local rules = type(row) == "table" and type(row.def) == "table" and row.def.rules or nil
	for _, rule in ipairs(type(rules) == "table" and rules or {}) do
		if type(rule) == "table" and rule.when == M.SELL_RULE_WHEN then return true end
	end
	return false
end
-- Does leaving the shop react (a joker whose def carries a SHOP_EXIT rule: Perkeo)? Decided at the PRESS from the view's own rule data, like
-- sell_reacts: a reacting leave starts at the reply (the copy's identity is the server's), any other leave plays vanilla's slide-out at the press.
M.LEAVE_RULE_WHEN = "SHOP_EXIT"
function M.leave_reacts(view)
	for _, row in ipairs(type(view) == "table" and type(view.jokers) == "table" and view.jokers or {}) do
		local rules = type(row) == "table" and type(row.def) == "table" and row.def.rules or nil
		for _, rule in ipairs(type(rules) == "table" and rules or {}) do
			if type(rule) == "table" and rule.when == M.LEAVE_RULE_WHEN then return true end
		end
	end
	return false
end
-- Stamp the entries of `steps` a flow raises the stamped contexts for: after this, Core.context_owned says yes for them (and only them).
-- `contexts` = the set of contexts the calling flow raises ({ remove_playing_cards = true }). Returns how many it stamped.
function M.stamp_raised(server_steps, contexts)
	local n = 0
	for _, e in ipairs(type(server_steps) == "table" and server_steps or {}) do
		local o = type(e) == "table" and contexts[e.context] and M.CONTEXT[e.context] or nil
		if o ~= nil and o.stamped and e.walkRaised ~= true and e.origin == "JOKER"
			and ((e.kind == "MESSAGE" and (o.messages or NONE)[e.message] == true) or (o.kinds or NONE)[e.kind] == true) then
			e.walkRaised = true
			n = n + 1
		end
	end
	return n
end
-- The uids a batched message (owned by its own `batch`) answers; nil for any other entry.
function M.batch_uids(entry)
	if type(entry) ~= "table" or entry.kind ~= "MESSAGE" or entry.context ~= "remove_playing_cards" or type(entry.batch) ~= "table" or #entry.batch == 0 then return nil end
	return entry.batch
end
local function selective_owned(o, entry)
	if o.stamped and entry.walkRaised ~= true and not (o.batched and M.batch_uids(entry) ~= nil) then return false end
	if entry.origin ~= "JOKER" then return false end
	if o.phase ~= nil and entry.phase ~= o.phase then return false end
	if o.card_bound and entry.cardId == nil then return false end
	if (o.kinds or NONE)[entry.kind] == true then return true end
	if entry.kind == "MESSAGE" then return (o.messages or NONE)[entry.message] == true end
	if entry.kind == "DESTROY" then
		if o.self_destroy ~= true then return false end
		return (entry.targetUid == nil and entry.targetSlot == nil) or entry.targetUid == entry.sourceUid
	end
	return false
end
function M.context_owned(entry)
	if type(entry) ~= "table" then return false end
	local o = M.CONTEXT[entry.context]
	if o == nil then return false end
	if o.blanket then return o.kinds[entry.kind] == true end
	return selective_owned(o, entry)
end
-- Is the entry one the walk's index must hold (a blanket context, or an entry the walk answers)? Entries of the other kinds of a blanket
-- context are reported by the walk when unvoiced; a selective context's others are the player's and never reported.
function M.context_claimed(entry)
	return type(entry) == "table" and (M.context(entry.context).blanket == true or M.context_owned(entry))
end

-- ---- uids ---------------------------------------------------------------------------------------------------------------

local function uid_list(rows)
	local out = {}
	for _, r in ipairs(rows or {}) do if r and r.uid ~= nil then out[#out + 1] = r.uid end end
	return out
end
M.uid_list = uid_list

-- The play/discard action from the SERVER's hand only. `view_hand` is S.VIEW.hand (rows with .uid), `uids` the highlighted cards'
-- uids already in the order to send (left to right on screen). Returns the 0-based indices into the server hand, and the uids the
-- server hand does not hold (a refusal: the client never invents an index).
function M.action_indices(view_hand, uids)
	local at = {}
	for i, row in ipairs(view_hand or {}) do if row.uid ~= nil then at[row.uid] = i - 1 end end
	local idx, missing, seen = {}, {}, {}
	for _, u in ipairs(uids or {}) do
		local ix = at[u]
		if ix == nil then missing[#missing + 1] = u
		elseif not seen[u] then seen[u] = true; idx[#idx + 1] = ix end
	end
	return idx, missing
end

-- Does a discard's cards leave for the pile at the PRESS (the redraw alone waits for the reply)? Decided from the SERVER's hand rows:
-- true when every sent uid has a row and none is a card the SERVER holds (the view's actions.heldDiscardCards: a Purple Seal's Tarot
-- is anchored on the discarded card's own effect_animation, so that discard keeps the whole-action hold; the mod holds no seal rule). A uid with
-- no row is not predicted: held. `sent_uids` = a uid list. `held_cards` = that uid list. `held_sizes` = the view's
-- actions.heldDiscardSizes: the selection sizes whose discard a joker's rule reshapes (the SERVER's fact, derived from the rule, e.g.
-- Trading Card's first single-card discard; the cards stay in the hand until the reply so the destroyed one dissolves from there).
-- `held_cards` also names every card whose own discard a joker answers (the server asks the jokers' own ON_DISCARD pass: Hit the Road's Jacks,
-- Castle's suit, Green Joker's every card ...): vanilla asks each card's jokers BEFORE its trip to the pile (state_events.lua:399-428), and the
-- callout blocks the next card's trip, so such a card cannot leave at the press. The mod reads no joker rule; the server's list decides.
function M.discard_press_early(view_hand, sent_uids, held_sizes, held_cards)
	for _, n in ipairs(held_sizes or {}) do
		if n == #(sent_uids or {}) then return false end
	end
	local held = {}
	for _, u in ipairs(held_cards or {}) do held[u] = true end
	local row_of = {}
	for _, row in ipairs(view_hand or {}) do if row.uid ~= nil then row_of[row.uid] = row end end
	for _, u in ipairs(sent_uids or {}) do
		if row_of[u] == nil or held[u] then return false end
	end
	return #(sent_uids or {}) > 0
end

-- Sort highlighted cards left to right by their x (ties keep click order). Input rows { uid, x }, output the uid order.
function M.send_order(rows)
	local list = {}
	for i, r in ipairs(rows or {}) do list[i] = { uid = r.uid, x = tonumber(r.x) or 0, i = i } end
	table.sort(list, function(a, b) if a.x ~= b.x then return a.x < b.x end return a.i < b.i end)
	local out = {}
	for _, r in ipairs(list) do out[#out + 1] = r.uid end
	return out
end

-- How the rows of ONE draw are queued: vanilla's loop (state_events.lua draw_from_deck_to_hand) queues every draw of a deal up front, one
-- draw_card(G.deck, G.hand, i*100/hand_space, 'up', true) per card, with draw_card's own delay (common_events.lua:388) after one lead. Plain
-- data in (how many cards), plain data out (one step per card, in draw order): the shell queues exactly these, no second scheduler.
--   CLASS: a draw scheduled by a row-by-row chain (a second scheduler beside vanilla's event queue) drifts from vanilla's origin, spacing
--   and re-sort for every draw; the rows of a draw are all queued at once from the pile.
function M.draw_schedule(n)
	local out = {}
	for i = 1, (tonumber(n) or 0) do
		out[i] = { i = i, pct = i * 100 / n, dir = "up", sort = true }
	end
	return out
end

-- What the deal does: the server rows the native hand has no card for (in server order), and the native uids the server no
-- longer holds. `native_uids` are the native hand's stamped uids (a card with no uid is reported as `unstamped`); `inflight` is the
-- uid set of cards on their way out (played/discarded: not "missing" from the server's side, not a deal either).
function M.deal_diff(view_hand, native_uids, inflight)
	inflight = inflight or {}
	local have, want = {}, {}
	local unstamped = 0
	for _, u in ipairs(native_uids or {}) do
		if u == false then unstamped = unstamped + 1 else have[u] = true end
	end
	local add, drop = {}, {}
	local added = {}
	for _, row in ipairs(view_hand or {}) do
		if row.uid ~= nil then
			want[row.uid] = true
			if not have[row.uid] and not inflight[row.uid] and not added[row.uid] then
				added[row.uid] = true
				add[#add + 1] = row
			end
		end
	end
	-- The cards arrive in the order the draw took them from the pile (row.dealtAt, 0 = first; vanilla draws one card per event,
	-- state_events.lua draw_from_deck_to_hand), not in the hand's sorted order. A row with no dealtAt keeps its view position after the dealt ones.
	local at = {}
	for i, row in ipairs(add) do at[row] = i end
	table.sort(add, function(a, b)
		local da, db = tonumber(a.dealtAt), tonumber(b.dealtAt)
		if da and db and da ~= db then return da < db end
		if (da ~= nil) ~= (db ~= nil) then return da ~= nil end
		return at[a] < at[b]
	end)
	-- a uid the native hand holds twice: the extra copies are dropped too (one native card per uid), as are uids the server lost
	local seen = {}
	for _, u in ipairs(native_uids or {}) do
		if u ~= false and not inflight[u] then
			if not want[u] then
				drop[#drop + 1] = u
			elseif seen[u] then
				drop[#drop + 1] = u
			end
			seen[u] = true
		end
	end
	return { add = add, drop = drop, unstamped = unstamped }
end

-- MULTISET equality of the native hand's uids and the server hand's uids (order-free, duplicates count): the invariant the spec
-- asserts after every reply. A hand holding one uid twice is not the server's hand.
function M.same_uids(native_uids, view_hand)
	local count, n = {}, 0
	for _, u in ipairs(native_uids or {}) do
		if u == false then return false end
		count[u] = (count[u] or 0) + 1
		n = n + 1
	end
	for _, row in ipairs(view_hand or {}) do
		if row.uid ~= nil then
			local c = count[row.uid]
			if not c or c == 0 then return false end
			count[row.uid] = c - 1
			n = n - 1
		end
	end
	return n == 0
end

-- The screen-clean cleanup's hand decision (pure). `view_hand`: the view's hand rows (a view with no list decides nothing). `cards`: one
-- plain entry per RECORDED card the native hand / play area holds, { area = "hand" | "play", uid, leaving, dragged }, in area order.
-- Returns the INDEXES of `cards` that are leftovers (the renderer's record holds the card, the view's hand no longer lists its uid), hand
-- before play, then by uid, then by index: removal is by uid, never by position. Spares are checked first and never cleaned: a card with
-- no stamped uid, one leaving natively, a dragged one. A reordered hand (the same uids) has no leftover.
function M.hand_leftovers(view_hand, cards)
	local out = {}
	if type(view_hand) ~= "table" or type(cards) ~= "table" then return out end
	local want = {}
	for _, row in ipairs(view_hand) do if type(row) == "table" and row.uid ~= nil then want[row.uid] = true end end
	for i, c in ipairs(cards) do
		local spared = c.uid == nil or c.leaving == true or c.dragged == true
		if not spared and not want[c.uid] then out[#out + 1] = i end
	end
	table.sort(out, function(a, b)
		local ca, cb = cards[a], cards[b]
		if ca.area ~= cb.area then return ca.area == "hand" end
		if tostring(ca.uid) ~= tostring(cb.uid) then return tostring(ca.uid) < tostring(cb.uid) end
		return a < b
	end)
	return out
end

-- Which held cards need a FRESH rebuild: the native card's stamped identity (rank/suit/enhancement/edition/seal) differs from the
-- view row's. `native_rows` are { uid, rank, suit, enhancement, edition, seal } (the stamps, as stamp_fields gives them); a card with
-- no uid, an in-flight one, or one the view does not list is not a rebuild (the deal/drop handles it). A face-down row carries no
-- identity: never a rebuild. Returns the view rows to rebuild, in view order, one per uid.
function M.rebuild_rows(view_hand, native_rows, inflight)
	inflight = inflight or {}
	local stamped = {}
	for _, n in ipairs(native_rows or {}) do
		if n.uid ~= nil and stamped[n.uid] == nil then stamped[n.uid] = n end
	end
	local out = {}
	for _, row in ipairs(view_hand or {}) do
		local n = row.uid ~= nil and stamped[row.uid] or nil
		if n and not inflight[row.uid] and row.faceDown ~= true then
			local f = M.stamp_fields(row)
			local function nn(v) if v == "NONE" then return nil end return v end
			if n.rank ~= f.rank or n.suit ~= f.suit or nn(n.enhancement) ~= f.enhancement or nn(n.edition) ~= f.edition or nn(n.seal) ~= f.seal then
				out[#out + 1] = row
			end
		end
	end
	return out
end

-- The view row a rebuild is built from, given the (possibly partial) row a restamp op carries and the card's own stamp: the op's fields win,
-- the debuff / forced / face-down state the op does not mention is the card's. Plain data in, plain data out.
function M.rebuild_row(sc, stamp)
	local row = {}
	for k, v in pairs(sc or {}) do row[k] = v end
	if row.debuffed == nil then row.debuffed = stamp and stamp.debuffed == true end
	if row.forcedSelected == nil then row.forcedSelected = stamp and stamp.forced == true end
	-- a face-down card stays face-down (its identity is hidden: a delta over it never invents one, stamp_fields keeps the placeholder front)
	if row.faceDown == nil then row.faceDown = stamp ~= nil and stamp.faceDown == true end
	-- the permanent bonuses the op does not mention are the card's own (a fresh card built from the row must not lose them)
	if row.permaChips == nil and stamp then row.permaChips = stamp.permaChips end
	if row.permaMult == nil and stamp then row.permaMult = stamp.permaMult end
	return row
end

-- Which vanilla mutators a conversion on a LIVE card needs: plain data in, plain data out. `stamp` is the card's own
-- stamped identity ({ rank, suit, enhancement, edition, seal, stamped }), `f` the server row's fields (stamp_fields). A field that does not
-- change calls no mutator (a change in one field never re-announces the others); a never-stamped card takes every field; a face-down row
-- carries no identity, so nothing is written.
function M.conversion_changes(stamp, f)
	local none = { base = false, ability = false, seal = false, edition = false }
	if f == nil or f.face_down then return none end
	local function norm(v) if v == nil or v == "NONE" then return nil end return v end
	stamp = stamp or {}
	local fresh = not stamp.stamped
	return {
		base = fresh or stamp.rank ~= f.rank or stamp.suit ~= f.suit,
		ability = fresh or norm(stamp.enhancement) ~= norm(f.enhancement),
		seal = fresh or norm(stamp.seal) ~= norm(f.seal),
		edition = fresh or norm(stamp.edition) ~= norm(f.edition),
	}
end

-- The fields a fresh native card is built from, taken from one server hand row: plain data in, plain data out. A face-down row has
-- no identity (rank/suit/enhancement/edition/seal all nil).
function M.stamp_fields(row)
	local fd = row.faceDown == true
	return {
		uid = row.uid,
		rank = (not fd) and row.rank or nil,
		suit = (not fd) and row.suit or nil,
		enhancement = (not fd and row.enhancement ~= "NONE") and row.enhancement or nil,
		edition = (not fd and row.edition ~= "NONE") and row.edition or nil,
		seal = (not fd and row.seal ~= "NONE") and row.seal or nil,
		face_down = fd,
		forced = row.forcedSelected == true,
		debuffed = row.debuffed == true,
		-- the card's permanent bonuses (Hiker's chips, Hologram-style mult): numbers the server owns, nil when the row does not state them
		-- (a restamp delta, a face-down row) so a writer never clobbers a value it was not told
		perma_chips = (not fd and type(row.permaChips) == "number") and row.permaChips or nil,
		perma_mult = (not fd and type(row.permaMult) == "number") and row.permaMult or nil,
	}
end

-- The native ability fields the permanent bonuses render from (the "+N extra chips" tooltip line reads ability.perma_bonus, the mult line
-- ability.perma_mult): plain data in ({ perma_chips, perma_mult }, as stamp_fields gives them), the { field = value } writes out. A bonus the
-- row does not state is no write. Generic for every card: never keyed by the joker or consumable that granted it.
function M.perma_writes(f)
	local out = {}
	if f and f.perma_chips ~= nil then out.perma_bonus = f.perma_chips end
	if f and f.perma_mult ~= nil then out.perma_mult = f.perma_mult end
	return out
end

-- The render modules' event helper, ONE copy (renderer.lua, packs.lua): ev(trigger, delay, func, extra) builds the event config
-- { trigger, func, delay (when given), every key of extra } and hands it to `queue` (the shell's late-bound
-- function(e) return F.bb_event(Event(e)) end), returning what queue returns. roundend.lua and shop.lua keep their own ev: theirs
-- take blocking flags and run func inline with no event queue.
function M.ev_by(queue)
	return function(trigger, delay, func, extra)
		local e = { trigger = trigger, func = func }
		if delay then e.delay = delay end
		for k, v in pairs(extra or {}) do e[k] = v end
		return queue(e)
	end
end

-- THE VIEW-FED COUNTER TICK: the one way a shop press moves the hands / discards HUD counter.
--   CLASS: a HUD counter with two unordered writers. Vanilla's body eased it RELATIVELY by an amount native decided (Card:apply_to_run's
--   ease_hands_played(extra) / ease_discard(extra), Card:remove_from_deck's ease_discard(-d_size)) while the reply's view wrote the same
--   counter ABSOLUTELY (hands), or nothing wrote it at all (a bought joker's discards). Live: a Grabber redeem showed 6 hands for the
--   server's 5 until the next blind. Mechanism removed: native's eases are shadowed in the body's scope (lovely shop.apply_to_run) and
--   this tick stands at their queue position. It decides nothing: from the two views of the press (server-vs-server) it shows the pre
--   view's number, then calls vanilla's own ease ONCE, instantly, with the server's difference, so the counter lands on the reply's
--   number by construction, with vanilla's popup and sound. No difference = no cue. Native's amount is never read.
-- `press` is the press's plain record, filled by its screen area: { before = <the view it was sent from>, view = <the reply's view>,
-- refused = true when the server said no }. The tick waits (non-blocking) for `view`.
M.COUNTERS = {
	hands = { field = "handsLeft", key = "hands_left", ease = "ease_hands_played" },
	discards = { field = "discardsLeft", key = "discards_left", ease = "ease_discard" },
}
-- counter_step(kind, before, view) -> { from, by } (the server's number before the press and the server's difference), or nil when the
-- server did not move the counter (or sends no such number). Pure.
function M.counter_step(kind, before, view)
	local c = M.COUNTERS[kind]
	if not c or type(before) ~= "table" or type(view) ~= "table" then return nil end
	local a, b = before[c.field], view[c.field]
	if type(a) ~= "number" or type(b) ~= "number" or a == b then return nil end
	return { from = a, by = b - a }
end
-- counter_ticks(deps) -> { tick, cancel, held, reset }. deps (the shell's effects):
--   queue(func)     queue `func` as a non-blocking event at the END of the game's queue (vanilla's ease event sits there)
--   counters()      the table the HUD counters live in (G.GAME.current_round), a render target
--   ease(name)      vanilla's ease function by name (called (by, true): instant, inside the tick's own event)
--   latest()        the newest server view held
-- held(kind) is true while a tick of that kind has not run: the view's own absolute write of that counter waits for it (the tick writes
-- the number), so the number never shows ahead of its cue.
function M.counter_ticks(deps)
	local holds = {} -- [tick] = kind, for every tick queued and not yet run
	local T = {}
	function T.held(kind)
		for _, k in pairs(holds) do if k == kind then return true end end
		return false
	end
	function T.reset() holds = {} end
	-- a refused press: its ticks never show anything (the events may already be gone from the queue)
	function T.cancel(press)
		if type(press) ~= "table" then return end
		press.refused = true
		for tick, _ in pairs(holds) do if tick.press == press then holds[tick] = nil end end
	end
	function T.tick(kind, press)
		local c = M.COUNTERS[kind]
		if not c or type(press) ~= "table" then return nil end
		local tick = { press = press }
		holds[tick] = kind
		deps.queue(function()
			if holds[tick] == nil then return true end -- cancelled, or the run was left
			if press.refused then holds[tick] = nil; return true end
			if type(press.view) ~= "table" then return false end -- the reply is not in yet
			holds[tick] = nil
			local cr = deps.counters()
			if type(cr) ~= "table" then return true end
			local step = M.counter_step(kind, press.before, press.view)
			if step then
				cr[c.key] = step.from
				local fn = deps.ease(c.ease)
				if not (fn and pcall(fn, step.by, true)) then cr[c.key] = step.from + step.by end
			end
			-- a newer view than the press's is the server's current word; its own tick (when one is queued) shows it
			local v = deps.latest()
			if v ~= press.view and type(v) == "table" and type(v[c.field]) == "number" and not T.held(kind) then cr[c.key] = v[c.field] end
			return true
		end)
		return tick
	end
	return T
end

-- ---- a hand's numbers between two server rows --------------------------------------------------------------------------

-- The server's value of one hand number (chips or mult) at level `t`, between the server's pre row (level l0, value v0) and the reply's row
-- (level l1, value v1). THE one rule for an in-between level (the animation steps and the joker walk's queue both call it): the server's own
-- rows are linear in level and unclamped (baseChips + (level - 1) * lChips, the same for mult), so a level between the two
-- rows is the straight line through them, written in step form (`v0 + step * (t - l0)`, exact for any whole number of levels; the
-- `(v1 - v0) * part` form is not: l=9, n=11, k=6 gives 60.999999999999993). nil when the rows do not say: a number missing, no
-- level between the rows (l0 == l1: a hand the reply levels down and up again has no in-between), or `t` outside the l0 .. l1 range.
function M.level_value_at(l0, v0, l1, v1, t)
	if l0 == nil or v0 == nil or l1 == nil or v1 == nil or t == nil or l0 == l1 then return nil end
	if (t - l0) * (t - l1) > 0 then return nil end
	return v0 + ((v1 - v0) / (l1 - l0)) * (t - l0)
end

return M
