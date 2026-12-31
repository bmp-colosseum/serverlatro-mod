-- What shows when the server line drops: a small banner while it is only quiet, the full-screen freeze while it is being re-made.
--
-- Technical notes:
-- The small RECONNECTING indicator for a dropped server line.
-- Plain file (loaded with ctx.load_lib, no S/F/ctx): the decision of WHAT to show is Link.indicator (pure, lib/link.lua);
-- this file only mirrors that onto a UIBox. A line that is down freezes the whole screen (lib/ui/freeze_screen.lua, the screen a
-- restarted game shows too); after a while that screen carries a LEAVE button that runs the
-- existing leave path (G.FUNCS.slatro_leave_match -> F.leave_competitive, lib/hooks/match.lua).
-- M.new(ui) takes the one effect (ui.make(model) -> handle with :remove(); defaults to a UIBox) so the spec drives it with a fake.

local load_lib = ...
local M = {}

M.LEAVE_BUTTON = "slatro_leave_match" -- the existing leave func: leave_competitive + back to the main menu

-- model(ind) -> nil | { text, leave, freeze }: what the box says (ind is Link.indicator's result).
function M.model(ind)
	if type(ind) ~= "table" then return nil end
	return { text = tostring(ind.text or "RECONNECTING..."), leave = ind.leave == true, freeze = ind.freeze == true }
end

-- The freeze screen's model for a dropped line.
function M.freeze_model(model)
	return { text = "Reconnecting...", sub = "Your match is kept. Hold on.", button = model.leave and { label = "LEAVE", func = M.LEAVE_BUTTON } or nil }
end

-- The UIBox definition for a model (needs G at call time only).
local function definition(model)
	local rows = { { n = G.UIT.R, config = { align = "cm", padding = 0.1, r = 0.1, colour = G.C.BLACK }, nodes = {
		{ n = G.UIT.T, config = { text = model.text, scale = 0.36, colour = G.C.WHITE, shadow = true } },
	} } }
	return { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {
		{ n = G.UIT.R, config = { align = "cm", padding = 0.12, r = 0.1, colour = G.C.L_BLACK, emboss = 0.05 }, nodes = rows },
	} }
end

local function default_make(model)
	if model.freeze then return load_lib("lib/ui/freeze_screen.lua").make(M.freeze_model(model)) end
	return UIBox({ definition = definition(model),
		config = { align = "bm", offset = { x = 0, y = -0.6 }, major = G.ROOM_ATTACH } })
end

function M.new(ui)
	ui = ui or { make = default_make }
	local B = { handle = nil, shown = nil }

	function B.hide()
		if B.handle then pcall(function() B.handle:remove() end) end
		B.handle, B.shown = nil, nil
	end

	-- update(ind): idempotent per frame. The box is rebuilt only when what it shows changes (banner to freeze, the LEAVE button appearing).
	function B.update(ind)
		local m = M.model(ind)
		if not m then B.hide(); return end
		if B.handle and not B.handle.REMOVED and B.shown and B.shown.freeze == m.freeze and B.shown.text == m.text and B.shown.leave == m.leave then return end
		if B.handle then pcall(function() B.handle:remove() end); B.handle = nil end
		local ok, h = pcall(ui.make, m)
		if ok and h then B.handle, B.shown = h, m else B.shown = nil end
	end

	return B
end

return M
