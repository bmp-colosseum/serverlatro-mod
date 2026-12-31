-- The patch ids of lovely/counters.toml (pure data; concatenated by lib/lovely_check.lua).
-- The native writes of the run counters the server feeds, off while online; every marker sits inside a function body (RUNTIME_IDS).
local ids = { "counters.hand_plays", "counters.usage_open", "counters.usage_close", "counters.discards_used", "counters.round_hands",
	"counters.round_played", "counters.water_take", "counters.water_ease", "counters.needle_take", "counters.needle_ease",
	"counters.most_played_scan", "counters.most_played_write" }
local runtime_ids = {}
for i, id in ipairs(ids) do runtime_ids[i] = id end
return { ids = ids, runtime_ids = runtime_ids }
