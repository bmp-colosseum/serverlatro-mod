-- The patch ids of lovely/calc.toml (pure data; concatenated by lib/lovely_check.lua).
return {
	ids = {
		"calc.setting_blind_done", -- the marker sits in the new_round event body (RUNTIME_IDS)
		"calc.skip_blind_done", -- the marker sits in skip_blind's immediate event body (RUNTIME_IDS)
		"calc.open_booster_done", -- the marker sits in Card:open's explode event body (RUNTIME_IDS)
		"calc.sticker_rental", -- chunk-level marker; the native rental charge is the server's (switched off at its header)
		"calc.sticker_perishable", -- same, the perishable countdown
		-- calc.tag_grant_*: the sold card's tag grant event, MOVED out of Card:calculate_joker's Diet Cola branch into
		-- Card.bb_tag_grant_event. _event is a chunk-level marker (the helper's definition); _call sits in the Diet Cola branch body (RUNTIME_IDS), a branch
		-- the mod's jokers never run, so no builder ever reports it seen.
		"calc.tag_grant_call",
		"calc.tag_grant_event",
		-- calc.vanilla_body_off: Card:calculate_joker returns right after SMODS's calculate hook for a j_srv_ center while online, so
		-- vanilla's by-name branches and generic x_mult / t_mult / t_chips tail never run for the mod's jokers. The marker sits in the function body (RUNTIME_IDS).
		"calc.vanilla_body_off",
		-- calc.booster_create_off / calc.booster_modify_off: a server run does not raise SMODS's create_booster_card / modify_booster_card
		-- walks; the markers sit in Card:open's create event body (RUNTIME_IDS)
		"calc.booster_create_off",
		"calc.booster_modify_off",
	},
	runtime_ids = {
		"calc.setting_blind_done",
		"calc.open_booster_done",
		"calc.skip_blind_done",
		"calc.tag_grant_call",
		"calc.vanilla_body_off",
		"calc.booster_create_off",
		"calc.booster_modify_off",
	},
}
