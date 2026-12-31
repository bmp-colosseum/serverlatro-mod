-- The patch ids of lovely/use.toml (pure data; concatenated by lib/lovely_check.lua).
-- The consumable use at the press; the markers sit in function bodies (RUNTIME_IDS).
local ids = {
	"use.usage",
	"use.body",
	"use.dissolve",
	"use.press",
	"use.redeem", -- the marker sits in use_card's Voucher branch (RUNTIME_IDS)
	-- the highlighted-card chain called by the player (RUNTIME_IDS)
	"use.show_branch", "use.show_change", "use.show_end", "use.all_level", "use.all_end", "use.seal_change", "use.seal_end",
}
local runtime_ids = {}
for i, id in ipairs(ids) do runtime_ids[i] = id end
return { ids = ids, runtime_ids = runtime_ids }
