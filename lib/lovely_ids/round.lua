-- The patch ids of lovely/round.toml (pure data; concatenated by lib/lovely_check.lua).
-- round.*: gates the native round functions the mod's hooks answer; absence is reported, not fail-closed.
return {
	ids = {
		"round.update_draw_to_hand", "round.parse_highlighted", "round.shuffle", "round.play_sound",
		"round.discard_cards", "round.play_cards", "round.evaluate_play", "round.update_selecting_hand", "round.update_hand_played",
		"round.draw_from_deck_to_hand", "round.check_for_unlock", "round.can_play", "round.can_discard",
		"round.ease_round",
		-- round.flip_roll_*: the flipped_cards roll gates inside draw_card / draw_card_from; the markers sit
		-- in those bodies. draw_card's runs on the renderer's first dealt card (a live blind with a dealt hand marks it seen); draw_card_from's
		-- runs only on a NATIVE draw, which the renderer never starts, so it is never seen and never reported (the spec pins its match).
		"round.flip_roll_draw_card",
		"round.flip_roll_draw_card_from",
		-- round.blind_target / panel_target / orbital_panel / orbital_tag (x106 ns-blind-target): the server's chip goal, panel score and
		-- Orbital hands asked before the native lines. All markers sit inside set_blind / create_UIBox_blind_choice / Tag:set_ability
		-- bodies, so they are RUNTIME_IDS too.
		"round.blind_target", "round.panel_target", "round.panel_reward", "round.panel_reward_amount", "round.panel_text_hand",
		"round.orbital_panel", "round.orbital_tag",
		"round.hook_target", -- the marker sits in Blind:press_play's body (RUNTIME_IDS)
		"round.tooth_dollars", -- the marker sits in Blind:press_play's Tooth event (RUNTIME_IDS)
		"round.blind_select_build", -- the one build of the select screen; the marker sits in Game:update_blind_select's build event (RUNTIME_IDS)
	},
	runtime_ids = {
		"round.blind_select_build", "round.hook_target", "round.tooth_dollars", "round.flip_roll_draw_card", "round.flip_roll_draw_card_from",
		"round.blind_target", "round.panel_target", "round.panel_reward", "round.panel_reward_amount", "round.panel_text_hand",
		"round.orbital_panel", "round.orbital_tag",
	},
}
