-- The patch ids of lovely/menu.toml (pure data; concatenated by lib/lovely_check.lua).
-- The menu / run-setup natives match.lua, player.lua and ui_competitive.lua's add-ons answer.
return {
	ids = {
		"menu.start_setup_run", "menu.can_start_run", "menu.funcs_start_run", "menu.go_to_menu", "menu.back_init", "menu.back_change_to",
		"menu.back_get_name", "menu.back_generate_UI", "menu.options_menu", "menu.main_menu_buttons", "menu.run_setup",
		-- menu.start_run_hold: the run start's deck is built from the press reply's count (the held start_run event); the marker sits in the
		-- event G.FUNCS.start_run queues (a press, a continue, a taken in run), so it is a RUNTIME id (lovely_check HOLD_SEEN_ID)
		"menu.start_run_hold",
		-- menu.wipe_hold: the curtain of the held run start's screen wipe stands still; the marker sits inside Particles:move's gate (set the first frame a wipe is up)
		"menu.wipe_hold",
		"menu.no_wipe", -- a jump in a watched game brings up no screen wipe
		-- menu.wipe_off_*: a second wipe_off over a wipe that is already gone does nothing; the markers sit in the steps wipe_off queues
		"menu.wipe_off_fade", "menu.wipe_off_text", "menu.wipe_off_remove",
	},
	-- The ids whose marker sits INSIDE a patched function body (an `after` body patch), so it is set when that builder first RUNS, not when the
	-- chunk loads: the frame-200 selfcheck cannot require them (the Options menu may not have been built yet). The headless `menu` scenario
	-- and test/lovely_patches_spec.lua pin them instead.
	runtime_ids = { "menu.start_run_hold", "menu.wipe_hold", "menu.wipe_off_fade", "menu.wipe_off_text", "menu.wipe_off_remove", "menu.options_menu", "menu.main_menu_buttons" },
}
