-- The patch ids of lovely/to_do.toml (pure data; concatenated by lib/lovely_check.lua).
return {
	ids = {
		-- to_do.set_ability: the chunk-scope marker ahead of Card:set_ability (card.lua:223), set at load
		"to_do.set_ability",
		-- to_do.hand: the To Do List roll gate behind card.lua:317; its marker sits in the body (set only when a To Do List card is built),
		-- so it is a runtime id: test/to_do_gate_spec.lua and test/to_do_live_spec.lua pin it
		"to_do.hand",
	},
	runtime_ids = { "to_do.hand" },
}
