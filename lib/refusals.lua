-- The short refusals the game shows when you press a button that stays live but is not allowed (for example No Space).
-- The server marks such rows; the game's own presentation shows the message.
--
-- Technical notes:
-- The server marks such rows with `pressRefusal`; the game's own presentation function shows the refusal (table: lib/present.lua REFUSAL).
--
-- Vanilla refuses an action in one of two ways:
--   * a greyed button (every G.FUNCS.can_* callback): the press can never be made. The mod keeps that greying from the view's own
--     flags (affordable / usable / sellable / the actions block), so nothing is ever sent.
--   * a LIVE button whose press is refused with a visible reaction and nothing spent. Two sites, both alert_no_space ('No Space!',
--     k_no_space_ex, misc_functions.lua:883-903): G.FUNCS.check_for_buy_space (button_callbacks.lua:2391-2402: a joker or a consumable
--     bought with its row full) and Card:check_use (card.lua:1581-1588: Ankh with a full joker row).
-- The second kind is this file's. The server marks the rows vanilla keeps live with `pressRefusal` (the reason the press will be refused
-- with); the press is sent with no visible start (nothing moves, nothing is paid), the server refuses, and the refusal is shown HERE by
-- vanilla's own presentation function. ONE table (lib/present.lua REFUSAL) maps a refusal reason to that call; the reply hook point
-- (lib/action.lua process) is its one caller. No text, sound or juice is written in this file: alert_no_space does all of it. The game's
-- G.* is only the thing drawn on here (the row the alert covers); the decision is the reply's reason key and nothing else.
--

return function(S, F, ctx)
	local M = {}

	-- reason key -> vanilla's presentation of that refusal: the style table's (lib/present.lua REFUSAL).
	local REFUSAL = ctx.load_lib("lib/present.lua").REFUSAL
	M.stats = { presented = 0 }

	-- pure: the presentation row of a refused reply, or nil (accepted, no reply, or a reason vanilla shows no alert for)
	function M.refusal_row(reply)
		if type(reply) ~= "table" or reply.accepted ~= false then return nil end
		local key = type(reply.reason) == "table" and reply.reason.key or nil
		if key == nil then return nil end
		return REFUSAL[key]
	end

	-- pure: a view row whose button stays live although the server will refuse the press (the row's own word, never native state)
	function F.press_refused_row(row)
		return type(row) == "table" and row.pressRefusal ~= nil
	end

	-- Show a refused reply the way the game shows that refusal, over `card` (the pressed card). -> true when vanilla's call was made
	-- (the caller then shows no toast of its own), false when this refusal has no vanilla reaction or there is no card to show it on.
	function F.present_refusal(reply, card)
		local p = M.refusal_row(reply)
		if p == nil or type(card) ~= "table" or card.removed then return false end
		local G = rawget(_G, "G")
		local call = rawget(_G, p.call)
		local area = type(G) == "table" and G[p.area] or nil
		if type(call) ~= "function" or type(area) ~= "table" then return false end
		call(card, area)
		M.stats.presented = M.stats.presented + 1
		F.logln("[REFUSAL] " .. tostring(reply.reason.key) .. ": " .. p.call .. " over " .. p.area)
		return true
	end

	return M
end
