-- The list of mods that cannot be used in competitive play, and the notice shown when one is loaded.
-- The only place in the mod that names another mod.
--
-- Technical notes:
-- Plain file (loaded with load_lib, no S/F/ctx). M.INCOMPATIBLE is DATA and the only place in the mod that names another mod: no
-- behaviour branches on a mod anywhere else. While a listed mod is loaded the competitive menu says so in one line (M.attach) and a
-- lobby is neither created nor joined (M.notice is the refusal text; lib/hooks/match.lua asks before it sends). A listed mod may break
-- a run in ways the mod cannot see, so the player is told up front instead of the run misbehaving silently.
-- The pure parts take the mod table as an argument (SMODS.Mods' shape: id -> { can_load, lovely, disabled }); only M.notice()
-- called with no argument reads SMODS, at call time.
--

local M = {}

-- id = the mod's id in its metadata (SMODS.Mods' key); name = what the player is told.
M.INCOMPATIBLE = {
	{ id = "Saturn", name = "Saturn" },
}

-- pure: is this SMODS.Mods entry in effect? The mod's Lua loaded, or its lovely patches are applied although its Lua did not load
-- (the same test the SMODS crash screen uses to list active mods, src/crash_handler.lua:561).
function M.in_effect(mod)
	if type(mod) ~= "table" then return false end
	if mod.can_load then return true end
	return (mod.lovely and not mod.disabled) and true or false
end

-- pure: the names of the listed mods in effect, in list order.
function M.loaded_names(mods, list)
	local out = {}
	if type(mods) ~= "table" then return out end
	for _, row in ipairs(list or M.INCOMPATIBLE) do
		if M.in_effect(mods[row.id]) then out[#out + 1] = row.name end
	end
	return out
end

-- pure: the one line for those names; nil for none.
function M.text(names)
	local n = #names
	if n == 0 then return nil end
	if n == 1 then return names[1] .. " is not compatible with competitive play" end
	return table.concat(names, ", ", 1, n - 1) .. " and " .. names[n] .. " are not compatible with competitive play"
end

-- The line to show / refuse with, or nil when no listed mod is in effect. `mods` defaults to the live SMODS.Mods.
function M.notice(mods)
	if mods == nil then
		local smods = rawget(_G, "SMODS")
		mods = type(smods) == "table" and smods.Mods or nil
	end
	return M.text(M.loaded_names(mods))
end

-- The competitive menu's page definition with the line on top of it (the page root is one column of rows, lib/ui/menus.lua page_root).
-- Returns `def` unchanged when there is nothing to say or the definition is not that shape.
function M.attach(def, mods)
	local text = M.notice(mods)
	local col = type(def) == "table" and type(def.nodes) == "table" and def.nodes[1] or nil
	if not text or type(col) ~= "table" or type(col.nodes) ~= "table" then return def end
	table.insert(col.nodes, 1, { n = G.UIT.R, config = { align = "cm", padding = 0.06, id = "slatro_compat_notice" }, nodes = {
		{ n = G.UIT.R, config = { align = "cm", padding = 0.1, r = 0.1, colour = G.C.RED, emboss = 0.05 }, nodes = {
			{ n = G.UIT.T, config = { text = text, scale = 0.4, colour = G.C.WHITE, shadow = true } },
		} },
	} })
	return def
end

return M
