-- The patch ids of lovely/render.toml (pure data; concatenated by lib/lovely_check.lua).
-- The sale's exit is vanilla's Card:sell_card; its two deciders are switched off in the event body (RUNTIME_IDS).
return {
	ids = { "render.sell_gate", "render.sell_game_call" },
	runtime_ids = { "render.sell_gate", "render.sell_game_call" },
}
