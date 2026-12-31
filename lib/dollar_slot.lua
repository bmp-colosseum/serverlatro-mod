-- The one rule for WHERE a joker's flat dollar number lives in a native ability. Pure (no game access, no dependencies), so both writers
-- of it (lib/render/rows_core.lua write_counters, lib/compat/jokerdisplay.lua layout_plan) load the same function.
--
-- Technical notes:
-- The slot is found by the SHAPE of what the card already holds, never by key: ability.extra when that is a bare number (Golden Joker,
-- Mail-In, Trading Card), else ability.extra.dollars when the seeded extra is a table that has one (Rocket, Faceless Joker).
--   CLASS: two writers each rebuilt the same "extra if a number, else extra.dollars" slot rule, so one could drift from the other.
local M = {}

-- table_slot(ability, amount, write) -> (ref_table, ref_value) of the extra.dollars slot, or nil when extra is no table holding one.
-- With `write` the amount lands there.
function M.table_slot(ab, amount, write)
	if type(ab) ~= "table" or type(ab.extra) ~= "table" or ab.extra.dollars == nil then return nil end
	if write then ab.extra.dollars = amount end
	return "card.ability.extra", "dollars"
end

-- dollar_slot(ability, amount, write) -> (ref_table, ref_value) of the slot the ability keeps its flat dollars in, or nil when it has none.
-- With `write` the amount lands there.
function M.dollar_slot(ab, amount, write)
	if type(ab) == "table" and type(ab.extra) == "number" then
		if write then ab.extra = amount end
		return "card.ability", "extra"
	end
	return M.table_slot(ab, amount, write)
end

return M
