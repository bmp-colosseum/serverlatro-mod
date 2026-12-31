-- The patch ids of lovely/packs.toml (pure data; concatenated by lib/lovely_check.lua).
-- packs.*: the pack / consumable natives consumables.lua's add-ons (and the renderer's use_card) answer.
return {
	ids = {
		"packs.use_card", "packs.can_skip_booster", "packs.can_select_card", "packs.can_use_consumeable", "packs.create_card", "packs.card_open",
		"packs.skip_booster", "packs.set_seal", "packs.card_update",
		-- the body gates of vanilla use_card for a mod-called pack pick / shelf open (RUNTIME_IDS)
		"packs.use_check", "packs.use_add_to_deck", "packs.use_playing_card_id", "packs.use_playing_cards", "packs.use_consumeable", "packs.use_open",
		"packs.use_choices", "packs.use_tail", "packs.use_stay", "packs.use_close",
		-- packs.pack_card: the per-slot card gate inside Card:open's create loop; its marker sits in that
		-- event body, so it is set when the first pack opens (the renderer's open runs native Card:open). Never required at frame 200; the spec
		-- pins its match and the headless packs_* scenarios run it.
		"packs.pack_card",
		-- packs.open_wait: the gate on Card:open's explode event; its marker sits in that event body (RUNTIME_IDS)
		"packs.open_wait",
		-- the server's price and pick count asked at the native lines (packs.charge_gate / packs.charge / packs.picks, ns-money): all sit
		-- inside Card:open bodies (RUNTIME_IDS)
		"packs.charge_gate", "packs.charge", "packs.picks",
		-- packs.tag_pack_key_*: the booster key a pack tag rolls, inside the tag's yep func; runtime ids
		"packs.tag_pack_key_charm",
		"packs.tag_pack_key_meteor",
		"packs.tag_pack_key_ethereal",
		"packs.tag_pack_key_standard",
		"packs.tag_pack_key_buffoon",
	},
	runtime_ids = {
		"packs.pack_card", "packs.open_wait", "packs.tag_pack_key_charm", "packs.tag_pack_key_meteor", "packs.tag_pack_key_ethereal",
		"packs.tag_pack_key_standard", "packs.tag_pack_key_buffoon",
		"packs.use_check", "packs.use_playing_card_id", "packs.use_playing_cards", "packs.use_consumeable", "packs.use_open", "packs.use_choices",
		"packs.use_tail", "packs.use_stay", "packs.use_close",
		"packs.charge_gate", "packs.charge", "packs.picks",
	},
}
