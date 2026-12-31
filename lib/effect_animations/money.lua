-- Animation recipe for money gained or lost during play, while held, or from a joker.
-- One row that plays the mod library's own dollars effect with the server's amount. Plain data.
--
-- Technical notes:
-- DOLLARS entries (play / held / joker; design 2d). Pure data: nothing runs at load except locals and the return.
-- ONE row: SMODS's own `dollars` key (utils.lua:1309-1335) played with the SERVER's amount. The ease (U:1314), the popup on the card
-- (U:1321) and their order are that function's; nothing of the chain is written here. The key's money_altered context is switched off
-- while the mod presents (fork revision 11, BB.presenting). `extra.instant` is a boss rule's own take (The Ox, blind.lua:565:
-- ease_dollars(-G.GAME.dollars, true)). The player's cleanup checks that the eases add up to view.money - pre_view.money.

local rows = {
	{ game_call = "effect", key = "dollars", amount = "$entry.amount", card = "$ctx.anchor", percent = "$ctx.percent", extra = { instant = "$ctx.instant" },
		cite = "U:1309-1335" },
}

local function build(entry, ctx, fill)
	return fill(rows, entry, ctx)
end

return { rows = rows, build = build }
