-- The patch ids of lovely/smods_overrides.toml (pure data; concatenated by lib/lovely_check.lua).
-- Steamodded's src/overrides.lua, gated on BB.online(): the function-header markers are set when the chunk loads; the HUD_blind_debuff and
-- deck_preview body patches set theirs when that body first runs (RUNTIME_IDS).
return {
	ids = {
		"smods_overrides.HUD_blind_debuff", "smods_overrides.hud_debuff_sig", "smods_overrides.hud_debuff_dirty", "smods_overrides.hud_debuff_lines", "smods_overrides.hud_debuff_recalc",
		"smods_overrides.deck_preview", "smods_overrides.deck_peek", "smods_overrides.view_deck", "smods_overrides.set_edition", "smods_overrides.press_play", "smods_overrides.stay_flipped",
		"smods_overrides.ease_ante", "smods_overrides.calculate_seal", "smods_overrides.add_tag", "smods_overrides.blind_chip_UI_scale", "smods_overrides.get_new_boss",
	},
	runtime_ids = { "smods_overrides.hud_debuff_sig", "smods_overrides.hud_debuff_dirty", "smods_overrides.hud_debuff_lines", "smods_overrides.hud_debuff_recalc", "smods_overrides.deck_peek" },
}
