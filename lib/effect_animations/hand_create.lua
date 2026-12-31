-- Animation recipe for a joker adding a playing card to your hand when the first hand is drawn.
-- Played by lib/calc.lua. The card and its seal come from the server's hand row. Plain data rows.
--
-- Technical notes:
-- A joker putting a playing card into the hand when the first hand is drawn (a CREATE step whose target is a hand row). lib/calc.lua
-- plays it through the row player inside vanilla's context walk; the card and its seal are the server's hand row. Pure data: nothing
-- runs at load except locals and the return.
--
-- Vanilla's lines (card.lua:2464-2479): in ONE event the card is made in the hand in the Enhanced colour (:2466-2468, create_playing_card:
-- built at the hand area's corner, emplaced, materialized, common_events.lua:2210), its seal is set (:2469-2474), the hand is sorted
-- (:2476), the joker shakes (:2477). The SMODS-patched reference sets the seal NOT silent (`set_seal(seal, nil, true)`), so the seal's own
-- sound and shake play, in the same frame as the emplace; this recipe does the same (the set_seal row), measured against the headless reference.
-- `ctx.made` is the anchor the hand_card row fills with the card it built; the later rows speak on it. The card is laid without its
-- seal (`unsealed`), at the hand's corner (`made_in`, so it glides to its seat the way vanilla's does whatever rank the roll gave it),
-- and its materialize is `at_once`: part of this same walk event, in vanilla's order (emplace, materialize, seal, shake, the hand's
-- order), never an event queued behind whatever else is waiting (that showed the card 1-4 frames late, part-way along its glide).
--

local rows = {
	-- `made_in = "hand"`: create_playing_card constructs the card at the hand area's corner (common_events.lua:2210), not at the pile
	{ game_call = "hand_card", row = "$ctx.row", into = "$ctx.made", unsealed = true, made_in = "hand", cite = "card.lua:2466-2468" },
	{ game_call = "event", trigger = "immediate", at_once = true, cite = "card.lua:2466-2468", rows = {
		{ game_call = "start_materialize", card = "$ctx.made", colour = "SECONDARY_SET.Enhanced", cite = "card.lua:2468" },
	} },
	{ game_call = "set_seal", card = "$ctx.made", cite = "card.lua:2470" },
	-- no card was built (the hand_card row made nothing): the joker does not shake and the hand is not re-ordered
	{ game_call = "juice_up", card = "$ctx.anchor", needs = "$ctx.made", cite = "card.lua:2477" },
	{ game_call = "cleanup_hand", needs = "$ctx.made", cite = "card.lua:2476" },
}

local function build(entry, ctx, fill)
	return fill(rows, entry, ctx)
end

return { rows = rows, build = build }
