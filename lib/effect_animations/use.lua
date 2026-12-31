-- Animation recipe for using a consumable (tarot, planet, spectral): one timed event, played by lib/basic_animations.lua.
-- Plain data rows.
--
-- Technical notes:
-- Using a consumable (vanilla's timing, card.lua:1102-1105): one event row, played by lib/basic_animations.lua. Pure data: nothing
-- runs at load except locals and the return.
--
-- ONE event row (hand-port ledger row 12): vanilla's `after 0.4` event (card.lua:1102) with tarot1 (:1103) and the used card's juice
-- (:1104) inside it; the event's trigger and delay are this row's, never numbers in a caller. `ctx.hold` adds the delay(0.6) a use that
-- does nothing else closes on (card.lua:1413).
-- Players: the destroy batch of a use (lib/basic_animations.lua dissolve_batch) and the stream-less use (lib/hooks/consumables.lua
-- F.render_use, with the hold).
--

local rows = {
	{ game_call = "event", trigger = "after", delay = 0.4, cite = "card.lua:1102", rows = {
		{ game_call = "play_sound", cue = "use", cite = "card.lua:1103" },
		{ game_call = "juice_up", card = "$ctx.anchor", scale = 0.3, rot_amount = 0.5, cite = "card.lua:1104" },
	} },
	{ game_call = "delay", 0.6, only = "ctx.hold", cite = "card.lua:1413" },
}

local function build(entry, ctx, fill)
	return fill(rows, entry, ctx)
end

return { rows = rows, build = build }
