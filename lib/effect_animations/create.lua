-- Animation recipe for a CREATE or COPY step: a new card appearing, plus the short pauses after it.
-- Played by lib/basic_animations.lua. Plain data rows.
--
-- Technical notes:
-- One event row plus the holds behind it, played by lib/basic_animations.lua (materialize). Pure data: nothing runs at load except
-- locals and the return. (Vanilla: card.lua:1418-1422.)
--
-- The effect animation is ONE event row and the holds behind it (hand-port ledger row 10: the event's trigger and delay are rows here,
-- never numbers in the player):
--   a consumable's own creation (`ctx.vanilla`): vanilla's `after 0.4` event (card.lua:1403-1412), then delay(0.6) after the LAST
--     create of the use (:1413, `ctx.last`);
--   a use's copy of a joker (`ctx.copy`): vanilla's `before 0.4` event with nothing but the card (pinned dump card.lua:1762-1769);
--   any other create: vanilla's 'before' 0 event (card.lua:2256-2258). `ctx.own_event` = one of the two above.
-- Inside the event: the creation sound FIRST (a consumable's own creation: timpani, card.lua:1693 / :1722 / :1734 of the pinned dump), the
-- card enters its area and starts materializing (card.lua:1418-1420), the used consumable juices (:1422).
-- The player plays the event row's nested rows from its own event func (it also keeps the create's bookkeeping there) and reads the
-- trigger / delay off the row; the playing cards a consumable makes into the hand share ONE lead event (lib/present_style.lua STYLE.use.destroy_create).
-- Whether a created card has an entrance at all (Judgement / Soul / Wraith make their joker with none, create_card materializes a consumable only,
-- common_events.lua:2131; Ankh's copy calls start_materialize, card.lua:1764) is lib/present_style.lua create_entrance (STYLE.enter).
--

local effect_animation = {
	{ game_call = "play_sound", cue = "create", only = "ctx.vanilla", cite = "card.lua:1693" },
	{ game_call = "materialize", card = "$ctx.card", area = "$ctx.area", cite = "card.lua:1418-1420" },
	{ game_call = "juice_up", card = "$ctx.anchor", scale = 0.3, rot_amount = 0.5, only = "ctx.vanilla", cite = "card.lua:1422" },
}

local rows = {
	{ game_call = "event", trigger = "after", delay = 0.4, only = "ctx.vanilla", cite = "card.lua:1403-1412", rows = effect_animation },
	{ game_call = "event", trigger = "before", delay = 0.4, only = "ctx.copy", cite = "card.lua:1762-1769", rows = effect_animation },
	{ game_call = "event", trigger = "before", delay = 0, unless = "ctx.own_event", cite = "card.lua:2256-2258", rows = effect_animation },
	{ game_call = "delay", 0.6, only = "ctx.last", cite = "card.lua:1413" },
}

local function build(entry, ctx, fill)
	local c = {}
	for k, v in pairs(ctx or {}) do c[k] = v end
	c.own_event = c.vanilla or c.copy or nil -- the two creates that are an event of their own
	return fill(rows, entry, c)
end

return { rows = rows, build = build }
