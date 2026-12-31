-- The patch ids of lovely/shop.toml (pure data; concatenated by lib/lovely_check.lua).
-- shop.*: gates the native shop functions shop.lua's add-ons answer.
return {
	ids = {
		"shop.calculate_reroll_cost", "shop.can_buy_and_use", "shop.can_reroll", "shop.can_buy", "shop.can_redeem", "shop.can_open",
		"shop.can_sell_card", "shop.update_shop", "shop.create_card_for_shop", "shop.buy_from_shop", "shop.reroll_shop",
		"shop.toggle_shop", "shop.sell_card", "shop.apply_to_run", "shop.redeem", "shop.redeem_used_vouchers",
		-- the body gates of vanilla buy_from_shop (RUNTIME_IDS: their markers sit in the function body)
		"shop.buy_space", "shop.buy_add_to_deck", "shop.buy_deciders_done", "shop.buy_card_added", "shop.buy_playing_card_id",
		"shop.buy_playing_cards", "shop.buy_jokers_purchased", "shop.buy_inflation",
		-- the body gates of vanilla reroll_shop (RUNTIME_IDS)
		"shop.reroll_lock_take", "shop.reroll_free", "shop.reroll_times", "shop.reroll_create", "shop.reroll_sound", "shop.reroll_lock_lift",
		"shop.leave_lift", "shop.arrive", "shop.frame_slide", "shop.frame_land",
		"shop.sell_card_call", -- the head of Card:sell_card, a chunk-level marker
		"shop.redeem_charge_gate", -- the $0 gate in front of Card:redeem's charge (ns-money); the marker sits in the body (RUNTIME_IDS)
	},
	runtime_ids = {
		"shop.redeem_used_vouchers", "shop.buy_space", "shop.buy_add_to_deck", "shop.buy_deciders_done", "shop.buy_card_added",
		"shop.buy_playing_card_id", "shop.buy_playing_cards", "shop.buy_jokers_purchased", "shop.buy_inflation",
		"shop.reroll_lock_take", "shop.reroll_free", "shop.reroll_times", "shop.reroll_create", "shop.reroll_sound", "shop.reroll_lock_lift",
		"shop.leave_lift", "shop.arrive", "shop.frame_slide", "shop.frame_land",
		"shop.redeem_charge_gate",
	},
}
