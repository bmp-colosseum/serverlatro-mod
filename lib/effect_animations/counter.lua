-- Animation recipe for a joker changing your hands or discards at the start of a round.
-- Played by lib/calc.lua. The numbers are the server's. Plain data rows.
--
-- Technical notes:
-- This is the HANDS / DISCARDS step style: a joker changing the round's hands or discards at round start. lib/calc.lua plays it
-- through the row player inside vanilla's context walk; the numbers are the server's. Pure data: nothing runs at load except locals
-- and the return.
--
-- ONE event (card.lua:2523-2527): the discards ease (silent), the hands ease, the hands callout on the joker, in vanilla's order.
-- `ctx.discards` / `ctx.hands` are the summed amounts of the joker's entries (a kind with no entry has no row); `ctx.says` means there
-- is a card to speak on and words to say. The callout takes vanilla's own pitch: the site passes no percent (:2526), so ctx.percent is nil.
-- The last row is the mod's own: the reply view's counters are queued from inside the event, so they land behind the eases it queued.
--

local rows = {
	{ game_call = "event", trigger = "immediate", cite = "card.lua:2523-2527", rows = {
		{ game_call = "ease_discard", amount = "$ctx.discards", silent = true, only = "ctx.discards", cite = "card.lua:2524" },
		{ game_call = "ease_hands", amount = "$ctx.hands", only = "ctx.hands", cite = "card.lua:2525" },
		{ game_call = "cest", card = "$ctx.anchor", type = "extra", percent = "$ctx.percent", extra = { message = "$ctx.message" }, only = "ctx.says", cite = "card.lua:2526" },
		-- the mod's own row (no vanilla line): the cite is the event it rides in
		{ game_call = "queue_counters", cite = "card.lua:2523-2527" },
	} },
}

local function build(entry, ctx, fill)
	return fill(rows, entry, ctx)
end

return { rows = rows, build = build }
