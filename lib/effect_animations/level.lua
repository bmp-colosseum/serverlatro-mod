-- Animation recipe for a joker's in-play Level Up message.
-- The level-up itself is done by the game's own code with the server's numbers. Plain data.
--
-- Technical notes:
-- A joker's in-play 'Level Up!' message. Every hand level-up is the game's own: lib/basic_animations.lua BASIC ANIMATION.level calls
-- SMODS.upgrade_poker_hands (F.upgrade_hand) with the server's chips / mult, and the all-hands step CALLS vanilla's own block of
-- Card:use_consumeable (card.lua:1153-1176, lovely use.all_*), so no level-up animation is written out here. Pure data.

-- A joker's in-play level-up voices its own 'Level Up!' message before the level-up animation (card.lua:3423-3424; state_events.lua:629-633).
local function message_rows(op)
	return { { game_call = "cest", card = op.anchor, type = "jokers", percent = op.pct, extra = { message = op.message }, cite = "SE:629-633" } }
end

return { message_rows = message_rows }
