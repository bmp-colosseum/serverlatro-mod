-- Builds the shortened Esc menu used during a match (Settings, Mods, Collection, Return to lobby, Forfeit, Back). Pure.
--
-- Technical notes:
-- The in-match Esc menu, pure side. Mid-match the native Options list is cut to what a player needs: Settings, Mods, Collection, NEW SEED
-- (only when allowed), RETURN TO LOBBY, FORFEIT (two-player only), then BACK. The list of entries comes from the match shape and the server's
-- allowances (match_hud cancel_offered); the shell (hooks/match_end.lua BB.options_menu) edits the native tree. Plain chunk: no G, no
-- SMODS, nothing runs at load except locals.
local M = {}

-- Native buttons that make no sense while a match runs: New Run, Main Menu (Return to Lobby / Forfeit replace it), Stats, Customize Deck.
-- Mods stays: BMP's in-match menu keeps it.
M.HIDE = { "setup_run", "go_to_menu", "high_scores", "customize_deck" }

-- solo: a one-seat game; cancel_offered: a two-player cancel / new seed may be asked now (lib/ui/match_hud cancel_offered).
-- Returns { entries = { {label, button, colour}... } (top first, inserted after Collection), hide = { button names } }.
function M.plan(solo, cancel_offered)
	local entries = {}
	if solo or cancel_offered then entries[#entries + 1] = { label = "New Seed", button = "slatro_new_seed", colour = "GREEN" } end
	if solo then
		-- solo goes back at once (returnToLobby); nothing to forfeit
		entries[#entries + 1] = { label = "Return to Lobby", button = "slatro_return_lobby", colour = "ORANGE" }
	else
		-- two-player: the agreed cancel (both come back when the opponent accepts), then the confirmed forfeit
		if cancel_offered then entries[#entries + 1] = { label = "Return to Lobby", button = "slatro_cancel_match", colour = "ORANGE" } end
		entries[#entries + 1] = { label = "Forfeit", button = "slatro_forfeit", colour = "RED" }
	end
	return { entries = entries, hide = M.HIDE }
end

local function holds_button(n, name)
	if type(n) ~= "table" then return false end
	if type(n.config) == "table" and n.config.button == name then return true end
	if type(n.nodes) == "table" then
		for i = 1, table.maxn(n.nodes) do if holds_button(n.nodes[i], name) then return true end end
	end
	return false
end

-- Removes the entry that holds `name` from the DEEPEST list with several entries (a UIBox_button wrapper is a list of one, so the whole
-- button row goes, never half of it). Native lists can hold nil gaps, so the shift is by hand. true when something was removed.
function M.remove_button(nodes, name)
	if type(nodes) ~= "table" then return false end
	local top = table.maxn(nodes)
	for i = 1, top do
		local n = nodes[i]
		if n ~= nil and holds_button(n, name) then
			if type(n.nodes) == "table" and M.remove_button(n.nodes, name) then return true end
			local present = 0
			for j = 1, top do if nodes[j] ~= nil then present = present + 1 end end
			if present < 2 then return false end
			for j = i, top - 1 do nodes[j] = nodes[j + 1] end
			nodes[top] = nil
			return true
		end
	end
	return false
end

return M
