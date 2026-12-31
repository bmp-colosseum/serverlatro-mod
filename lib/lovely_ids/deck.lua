-- The patch ids of lovely/deck.toml (pure data; concatenated by lib/lovely_check.lua).
-- Vanilla's per-frame write of the deck counter's total is off while online; the marker sits in CardArea:update's body (RUNTIME_IDS).
return {
	ids = { "deck.total_writer", "deck.total_follow" },
	runtime_ids = { "deck.total_writer", "deck.total_follow" },
}
