-- The patch ids of lovely/rows.toml (pure data; concatenated by lib/lovely_check.lua).
return {
	ids = {
		-- rows.acorn_flip: the Amber Acorn flip + shuffle gate inside Blind:set_blind; its marker sits in
		-- that body (set only when an Amber Acorn blind with jokers is set, not on reset), so it is a runtime id: F.lovely_runtime_tick marks it
		-- seen on a live Acorn blind with jokers; the spec and the headless rows_acorn scenario pin it too.
		"rows.acorn_flip",
		-- rows.acorn_flip_close: the close of the Amber Acorn gate rows.acorn_flip opens (a short anchor; marker in the body, RUNTIME_IDS)
		"rows.acorn_flip_close",
	},
	runtime_ids = { "rows.acorn_flip", "rows.acorn_flip_close" },
}
