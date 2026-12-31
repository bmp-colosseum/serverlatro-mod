-- Animation recipe for a joker copying a card (a COPY step).
-- Played by lib/calc.lua. The server says what is copied; the copy's type says where it lands. Plain data rows.
--
-- Technical notes:
-- This is the COPY step. lib/calc.lua plays it through the row player inside vanilla's context walk; the server's row says WHAT is
-- copied, and the copy's set says WHERE it goes. Pure data: nothing runs at load except locals and the return.
--
-- One shape, three areas (the caller sets exactly one of ctx.joker / ctx.consumable / ctx.playing):
--   a joker (card.lua:2384-2387): the copy is made at once, inside the calculate, right behind the words.
--   a consumable (card.lua:2415-2422): the copy is made on its own queued event.
--   a playing card (card.lua:3504-3516): the copy is laid in the hand hidden at once (:3504-3509), and materializes on its own queued
--   event in the default colours (:3511-3516). `ctx.made` is the anchor the hand_card row fills with the card it built.
-- The joker / consumable copy goes through the ONE create op (`ctx.info` = its site); its entrance comes from the create style.
--

local rows = {
	{ game_call = "create_card", uid = "$ctx.uid", key = "$ctx.key", info = "$ctx.info", only = "ctx.joker", cite = "card.lua:2384-2387" },
	{ game_call = "event", trigger = "immediate", only = "ctx.consumable", cite = "card.lua:2415-2422", rows = {
		{ game_call = "create_card", uid = "$ctx.uid", key = "$ctx.key", info = "$ctx.info", cite = "card.lua:2417-2420" },
	} },
	{ game_call = "hand_card", row = "$ctx.row", into = "$ctx.made", only = "ctx.playing", cite = "card.lua:3504-3509" },
	{ game_call = "event", trigger = "immediate", only = "ctx.playing", cite = "card.lua:3511-3516", rows = {
		{ game_call = "start_materialize", card = "$ctx.made", cite = "card.lua:3513" },
	} },
}

local function build(entry, ctx, fill)
	return fill(rows, entry, ctx)
end

return { rows = rows, build = build }
