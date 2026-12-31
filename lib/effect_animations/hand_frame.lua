-- Animation recipe for the hand-name frame a Tag shows while it levels up a hand.
-- Played inside the level-up animation in lib/basic_animations.lua. Plain data rows.
--
-- Technical notes:
-- The hand-text frame a TAG puts around the level-up it leads its pop with (the TAG_LEVELS step style). lib/basic_animations.lua
-- BASIC ANIMATION.level plays it around the game's own level-up (level_up_hand, tag.lua:197) when the op is framed; the tag is never
-- asked: the server's step names the style and the hook names the stream. Pure data: nothing runs at load except locals and the return.
-- `ctx.open`: the readout opens on the hand's OLD values, held 0.3 s (tag.lua:192-196), ahead of the level-up animation.
-- Otherwise: the readout is blanked behind the level-up animation (tag.lua:198), ahead of the tag's pop (tag.lua:199).

local rows = {
	{ game_call = "hand_text", config = { cue = "readout_open", delay = 0.3 }, only = "ctx.open",
		vals = { handname = "$ctx.name", chips = "$ctx.chips", mult = "$ctx.mult", level = "$ctx.level" }, cite = "tag.lua:192-196" },
	{ game_call = "hand_text", config = { cue = "readout_close", delay = 0 }, unless = "ctx.open",
		vals = { mult = 0, chips = 0, handname = "", level = "" }, cite = "tag.lua:198" },
}

local function build(entry, ctx, fill)
	return fill(rows, entry, ctx)
end

return { rows = rows, build = build }
