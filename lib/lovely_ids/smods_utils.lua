-- Lovely ids for lovely/smods_utils.toml (pure data; concatenated by lib/lovely_check.lua).
-- smods_utils.*: the edits our old Steamodded fork made to src/utils.lua, now patches on upstream
-- Steamodded. Every payload asks BB.online() first, so offline play runs upstream code unchanged.
-- The header re-emits (one per wrapped SMODS function) set their marker at chunk scope when utils.lua loads;
-- the body inserts set theirs only when the function runs, so they are RUNTIME_IDS too.
return {
	ids = {
		-- header re-emits: the online gate in front of each SMODS function the server answers
		"smods_utils.smeared_check", "smods_utils.four_fingers", "smods_utils.shortcut",
		"smods_utils.pseudorandom_probability", "smods_utils.start_run", "smods_utils.apply_to_run_tag",
		"smods_utils.handle_card_limit", "smods_utils.upgrade_poker_hands", "smods_utils.resolve_ui_shaders",
		-- body inserts
		"smods_utils.money_altered_open", "smods_utils.money_altered_close",
		"smods_utils.level_param_order", "smods_utils.level_opening_open", "smods_utils.level_opening_close",
		"smods_utils.level_value", "smods_utils.level_number_open", "smods_utils.level_number_close",
		"smods_utils.level_pulse_end", "smods_utils.pulse_event_open", "smods_utils.pulse_event_close",
		"smods_utils.no_shaders_shared",
	},
	runtime_ids = {
		"smods_utils.money_altered_open", "smods_utils.money_altered_close",
		"smods_utils.level_param_order", "smods_utils.level_opening_open", "smods_utils.level_opening_close",
		"smods_utils.level_value", "smods_utils.level_number_open", "smods_utils.level_number_close",
		"smods_utils.level_pulse_end", "smods_utils.pulse_event_open", "smods_utils.pulse_event_close",
		"smods_utils.no_shaders_shared",
	},
}
