-- Builds one stable text key for the set of cards you have selected, such as 1,3,4. Pure.
-- Used by the joker badges, the match HUD and the Play button check.
--
-- Technical notes:
-- The key is the server indices of the picked cards, ascending: "1,3,4". The callers (the joker badges, the match HUD, the Play button's
-- verdict) read G.hand.highlighted as INPUT and hand the uids here. Sorted by server index, never by screen position, so two orders of
-- the same pick give the same key.
--   M.of(uids, idx_of)   uids = { uid ... } in click order; idx_of(uid) -> 0-based server index | nil. "" = nothing to ask
--                        (an empty pick, or a card the server does not know: what is selected is not the server's hand).
local M = {}

function M.of(uids, idx_of)
	local idx = {}
	for _, uid in ipairs(uids or {}) do
		local ix = uid ~= nil and idx_of(uid) or nil
		if ix == nil then return "" end
		idx[#idx + 1] = ix
	end
	table.sort(idx)
	for i, ix in ipairs(idx) do idx[i] = tostring(ix) end
	return table.concat(idx, ",")
end

return M
