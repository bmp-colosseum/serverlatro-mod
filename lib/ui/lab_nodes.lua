-- Small building blocks (row, column, text) shared by the Lab menu and the Lab spawn panel. Pure.
--
-- Technical notes:
-- The Lab views' node primitives (pure): ONE definition of row / col / text for lib/ui/lab.lua (the menu) and lib/ui/lab_spawn.lua
-- (the spawn panel). Each takes the kit of native constructors the wiring hands the view; nothing here touches a native table.
--
-- The two views differ only in the padding a row or column gets when the caller names none (0.06 in the menu, 0.04 in the panel), so a
-- view asks for its primitives with that number: `local row, col, text = Nodes.with(0.06)`.

local M = {}

local function box(kind, default_padding)
	return function(kit, nodes, padding, config)
		local c = { align = "cm", padding = padding or default_padding }
		for k, v in pairs(config or {}) do c[k] = v end
		return { n = kit.UIT[kind], config = c, nodes = nodes }
	end
end

function M.text(kit, s, scale, colour)
	return { n = kit.UIT.T, config = { text = s, scale = scale, colour = colour or kit.C.UI.TEXT_LIGHT } }
end

-- row, col, text with `default_padding` as the padding of a row / column whose caller passes none.
function M.with(default_padding)
	return box("R", default_padding), box("C", default_padding), M.text
end

return M
