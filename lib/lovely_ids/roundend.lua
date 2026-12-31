-- The patch ids of lovely/roundend.toml (pure data; concatenated by lib/lovely_check.lua).
-- roundend.er_*: the deciders inside the game's own end_round, answered from the active round end's facts. Markers sit in its event
-- bodies (RUNTIME_IDS). er_lost / er_won are the ids a lost / a won round end must have passed: the round-end hooks ask runtime_missing
-- about them once that path has run (a miss means native decided a line the server owns). lib/lovely_check.lua exposes them as ER_LOST /
-- ER_WON / ER_BOSS.
local er_lost = { "roundend.er_chips", "roundend.er_walk", "roundend.er_won", "roundend.er_lost" }
local er_won = { "roundend.er_chips", "roundend.er_walk", "roundend.er_won", "roundend.er_lost", "roundend.er_stats_open", "roundend.er_stats_close",
	"roundend.er_held", "roundend.er_states", "roundend.er_tail" }
local er_boss = { "roundend.er_boss", "roundend.er_ante" } -- a won Boss round passes these two as well

local ids = {
	-- the round-end natives run.lua / scoring.lua / consumables.lua add-ons answer
	"roundend.cash_out", "roundend.update_new_round", "roundend.evaluate_round", "roundend.add_round_eval_row",
	"roundend.draw_from_hand_to_discard", "roundend.end_round", "roundend.get_end_of_round_effect",
	-- phase 6 (REG-M): pre-landed with no add-on yet (the render modules register it)
	"roundend.update_round_eval",
	-- roundend.cash_*: the deciders of vanilla's cash_out chain, markers inside function / event bodies (RUNTIME_IDS)
	"roundend.cash_hands",
	"roundend.cash_discards",
	"roundend.cash_money",
	"roundend.cash_blind_text",
	"roundend.cash_tag_small",
	"roundend.cash_tag_big",
	"roundend.cash_reset_blinds",
	-- roundend.eval_grant_*: the deck eval grant's two deciders in Back:trigger_effect, markers inside the function / event body (RUNTIME_IDS)
	"roundend.eval_grant_gate", "roundend.eval_grant_add",
}
local runtime_ids = { "roundend.cash_hands", "roundend.cash_discards", "roundend.cash_money", "roundend.cash_blind_text",
	"roundend.cash_tag_small", "roundend.cash_tag_big", "roundend.cash_reset_blinds", "roundend.eval_grant_gate", "roundend.eval_grant_add" }
for _, list in ipairs({ er_won, er_boss }) do
	for _, id in ipairs(list) do
		ids[#ids + 1] = id
		runtime_ids[#runtime_ids + 1] = id
	end
end
return { ids = ids, runtime_ids = runtime_ids, er_lost = er_lost, er_won = er_won, er_boss = er_boss }
