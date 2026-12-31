-- The patch ids of lovely/smods_misc.toml (pure data; concatenated by lib/lovely_check.lua). The Steamodded fork's ui / card_draw /
-- game_object / run_select edits as patches on upstream Steamodded (L5-3); test/smods_misc_spec.lua pins them.
return {
	ids = {
		-- chunk-scope markers ahead of each patched function, set when Steamodded loads the file
		"smods_misc.collides_header",
		"smods_misc.overflow_header",
		"smods_misc.badge_header",
		"smods_misc.drawstep_header",
		"smods_misc.drawstep_stock",
		"smods_misc.booster_header",
		"smods_misc.streak_header",
		-- body gates: set only when their online branch runs
		"smods_misc.collides_fast",
		"smods_misc.overflow_fast",
		"smods_misc.badge",
		"smods_misc.drawstep_fast",
		"smods_misc.render_invisible",
		"smods_misc.render_holo",
		"smods_misc.render_holo_restore",
		"smods_misc.update_pack",
		"smods_misc.deal",
		"smods_misc.streak",
	},
	runtime_ids = {
		"smods_misc.collides_fast",
		"smods_misc.overflow_fast",
		"smods_misc.badge",
		"smods_misc.drawstep_fast",
		"smods_misc.render_invisible",
		"smods_misc.render_holo",
		"smods_misc.render_holo_restore",
		"smods_misc.update_pack",
		"smods_misc.deal",
		"smods_misc.streak",
	},
}
