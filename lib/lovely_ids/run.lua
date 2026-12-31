-- The patch ids of lovely/run.toml (pure data; concatenated by lib/lovely_check.lua).
-- run.start_*: the run start's native deciders (boss, shop voucher key, skip tags, Erratic flag, start shuffle, the four
-- round targets), off in a competitive run. The markers sit in Game:start_run / Back:apply_to_run bodies, which only run at a run start
-- (RUNTIME_IDS). lib/lovely_check.lua exposes the list as RUN_START_IDS.
local run_start_ids = { "run.start_boss", "run.start_shop_voucher", "run.start_tag_small", "run.start_tag_big", "run.start_erratic",
	"run.start_shuffle", "run.start_target_idol", "run.start_target_mail", "run.start_target_ancient_clear", "run.start_target_ancient",
	"run.start_target_castle" }

local ids = {
	-- the run / blind-select natives run.lua's add-ons answer
	"run.reroll_boss_button", "run.create_UIBox_blind_choice", "run.select_blind", "run.skip_blind", "run.win_game",
	"run.create_UIBox_win", "run.create_UIBox_game_over",
	"run.exit_overlay_menu", "run.notify_then_setup_run", "run.update_blind_select", "run.get_blind_amount", "run.reroll_boss", "run.run_info_wait",
	-- phase 6 (REG-M): gates pre-landed with no add-on yet (the render modules register them)
	"run.update_game_over", "run.set_blind", "run.drawn_to_hand",
	-- run.deck_start_consumables: the gate on Back:apply_to_run's start-consumables block; the marker sits in that body (RUNTIME_IDS)
	"run.deck_start_consumables", "run.start_voucher", "run.start_vouchers",
	-- run.reroll_price (ns-money): the server's boss reroll price asked at the native line; the marker sits in reroll_boss's body (RUNTIME_IDS)
	"run.reroll_price",
	-- run.save_run: the online no-op of vanilla save_run (a server run is saved by the server); a
	-- chunk-level marker, required at frame 200 like the header gates.
	"run.save_run",
}
for _, id in ipairs(run_start_ids) do ids[#ids + 1] = id end
local tail = {
	-- run.deck_build: the run start's deck is built from the press reply's count, the gate at the head of vanilla's deck build in
	-- Game:start_run's fresh-build branch, which a continued save (args.savetext) never enters (RUNTIME_IDS; lovely_check BUILD_SEEN_ID)
	"run.deck_build",
	"run.bell_forced", -- the marker sits in Blind:drawn_to_hand's Cerulean Bell branch (RUNTIME_IDS)
	"run.crimson_heart", -- the marker sits in Blind:drawn_to_hand's Crimson Heart branch (RUNTIME_IDS)
	"run.skip_blind_effect_animation", -- the marker sits in skip_blind's body (RUNTIME_IDS)
	"run.new_round_wait", -- the marker sits in new_round's inner event body (RUNTIME_IDS)
	"run.view_add_to_deck", -- marker inside Card:add_to_deck body (RUNTIME_IDS)
	"run.view_remove_from_deck", -- marker inside Card:remove_from_deck body (RUNTIME_IDS)
	-- the four statements of update_game_over the server owns (remove_save, the career / deck-loss / joker-loss writes); markers sit in its body
	"run.game_over_save",
	"run.gamespeed", -- the per-frame game speed clamp (BMP 1.0.8); the marker sits in Game:update's body (RUNTIME_IDS)
}
for _, id in ipairs(tail) do ids[#ids + 1] = id end

local runtime_ids = { "run.deck_build", "run.gamespeed", "run.game_over_save", "run.new_round_wait", "run.view_add_to_deck",
	"run.view_remove_from_deck", "run.bell_forced", "run.crimson_heart", "run.skip_blind_effect_animation", "run.deck_start_consumables",
	"run.start_voucher", "run.start_vouchers", "run.reroll_price" }
for _, id in ipairs(run_start_ids) do runtime_ids[#runtime_ids + 1] = id end
return { ids = ids, runtime_ids = runtime_ids, run_start_ids = run_start_ids }
