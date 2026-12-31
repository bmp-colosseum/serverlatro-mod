-- Animation recipe for one joker destroying another at the start of a round (Ceremonial Dagger style).
-- Played by lib/calc.lua. Plain data rows.
--
-- Technical notes:
-- One joker destroying another at the start of a round (a DESTROY step of the setting_blind walk). lib/calc.lua plays it through the
-- row player inside vanilla's context walk; the server's step names the style. Pure data: nothing runs at load except locals and the
-- return.
--
-- ONE event (card.lua:2513-2516, :2570-2576): the destroyer shakes (0.8, 0.8), the target dissolves over 1.6 in the default colours.
-- The walk marks the target as being cut (vanilla's own flag) at the call, before the event (card.lua:2512). A destroyer that TAKES the
-- target's value (the step's style DESTROY_TAKES, named by the effect kind) adds the cut's own sound behind the dissolve (card.lua:2575);
-- the pitch is fixed: the mod rolls nothing.
--

local rows = {
	{ game_call = "event", trigger = "immediate", cite = "card.lua:2513-2516", rows = {
		{ game_call = "juice_up", card = "$ctx.slicer", scale = 0.8, rot_amount = 0.8, cite = "card.lua:2514" },
		{ game_call = "dissolve", card = "$ctx.target", time = 1.6, cite = "card.lua:2515" },
		{ game_call = "play_sound", cue = "slice", only = "ctx.takes", cite = "card.lua:2575" },
	} },
}

local TAKES = { DESTROY_TAKES = true }

local function build(entry, ctx, fill)
	local c = {}
	for k, v in pairs(ctx or {}) do c[k] = v end
	c.takes = TAKES[c.style or false] or nil -- the step's style names the kind
	return fill(rows, entry, c)
end

return { rows = rows, build = build }
