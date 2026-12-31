-- Animation recipe for a joker switching the boss blind off.
-- Played by lib/calc.lua. Plain data rows; the server's step names which recipe to use.
--
-- Technical notes:
-- This is the BOSS_DISABLE step style. lib/calc.lua plays it through the row player inside vanilla's own context walk; the server's
-- step names the style. Pure data: nothing runs at load except locals and the return.
--
-- `ctx.walk` (the round-start walk, card.lua:2494-2501): an outer event queues the nested disable event (the blind's effect animation,
-- timpani, delay 0.4) and then says the words at once, so the disable lands behind the blind's own events.
-- The words take vanilla's own pitch: neither site passes a percent (card.lua:599, :2500), so ctx.percent is nil here.
-- Otherwise (the joker ARRIVES mid-boss, card.lua:596-599): the effect animation, the timpani and the words all happen at once in the
-- create's own event. `ctx.says` means there is a card to speak on and words to say.
--

local rows = {
	{ game_call = "event", trigger = "immediate", only = "ctx.walk", cite = "card.lua:2494-2501", rows = {
		{ game_call = "event", trigger = "immediate", cite = "card.lua:2495-2499", rows = {
			{ game_call = "boss_disable", cite = "card.lua:2496" },
			{ game_call = "play_sound", cue = "boss_disable", cite = "card.lua:2497" },
			{ game_call = "delay", 0.4, cite = "card.lua:2498" },
		} },
		{ game_call = "cest", card = "$ctx.anchor", type = "extra", percent = "$ctx.percent", extra = { message = "$ctx.message", colour = "$ctx.colour" }, cite = "card.lua:2500" },
	} },
	{ game_call = "boss_disable", unless = "ctx.walk", cite = "card.lua:597" },
	{ game_call = "play_sound", cue = "boss_disable", unless = "ctx.walk", cite = "card.lua:598" },
	{ game_call = "cest", card = "$ctx.anchor", type = "extra", percent = "$ctx.percent", extra = { message = "$ctx.message" }, unless = "ctx.walk", only = "ctx.says", cite = "card.lua:599" },
}

local function build(entry, ctx, fill)
	return fill(rows, entry, ctx)
end

return { rows = rows, build = build }
