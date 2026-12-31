-- Animation recipe for a joker being eaten (Turtle Bean style): tilt, shake, then it is removed.
-- Plain data rows.
--
-- Technical notes:
-- This is the DESTROY of a joker (design 2d, shaped like Turtle Bean's card.lua:2904-2916). Pure data: nothing runs at load except
-- locals and the return.
-- One immediate event (:2904-2916): tarot1 (:2907), T.r = -0.2 tilt (:2908), juice_up (:2909), drag + pinch (:2910-2911), then an inner
-- after-0.3 NON-blockable event that removes the joker (:2912-2915).

local rows = {
	{ game_call = "event", trigger = "immediate", cite = "card.lua:2904-2916", rows = {
		{ game_call = "play_sound", cue = "eaten", cite = "card.lua:2907" },
		{ game_call = "tilt", card = "$ctx.anchor", cite = "card.lua:2908" },
		{ game_call = "juice_up", card = "$ctx.anchor", scale = 0.3, rot_amount = 0.4, cite = "card.lua:2909" },
		{ game_call = "pinch", card = "$ctx.anchor", cite = "card.lua:2910-2911" },
		{ game_call = "event", trigger = "after", delay = 0.3, blockable = false, cite = "card.lua:2912-2915", rows = {
			{ game_call = "remove_card", card = "$ctx.anchor", cite = "card.lua:2913-2914" },
		} },
	} },
}

local function build(entry, ctx, fill)
	return fill(rows, entry, ctx)
end

return { rows = rows, build = build }
