-- The full-screen "Reconnecting" screen: it dims everything, takes every click, and says what is going on.
--
-- Technical notes:
-- Plain file (loaded with ctx.load_lib, no S/F/ctx). ONE screen for both ways a player is cut off: the line dropped in a match
-- (lib/ui/link_banner.lua) and the game was restarted (lib/resume.lua through ui_comp_match_hud). It is a POPUP box (game.lua draws
-- G.I.POPUP over the overlay menu, controller.lua hands a click to the last thing drawn), so nothing below it can be pressed, and the
-- event queue keeps running: pausing the game would also hold the events that rebuild the match.
-- model = { text, sub (or nil), button = { label, func } or nil }

local M = {}

function M.same(a, b)
	if not (a and b) then return a == b end
	local x, y = a.button or {}, b.button or {}
	return a.text == b.text and a.sub == b.sub and x.label == y.label and x.func == y.func
end

function M.definition(model)
	local function line(text, scale, colour)
		return { n = G.UIT.R, config = { align = "cm", padding = 0.08 }, nodes = {
			{ n = G.UIT.T, config = { text = text, scale = scale, colour = colour, shadow = true } } } }
	end
	local rows = { line(model.text, 0.6, G.C.WHITE) }
	if model.sub then rows[#rows + 1] = line(model.sub, 0.36, G.C.UI.TEXT_LIGHT) end
	if model.button then
		rows[#rows + 1] = { n = G.UIT.R, config = { align = "cm", padding = 0.1 }, nodes = {
			{ n = G.UIT.R, config = { align = "cm", padding = 0.12, minw = 2.6, r = 0.1, hover = true, shadow = true,
				colour = G.C.RED, button = model.button.func }, nodes = {
				{ n = G.UIT.T, config = { text = model.button.label, scale = 0.4, colour = G.C.UI.TEXT_LIGHT, shadow = true } } } } } }
	end
	return { n = G.UIT.ROOT, config = { align = "cm", colour = { 0, 0, 0, 0.8 }, minw = G.ROOM.T.w * 5, minh = G.ROOM.T.h * 5, can_collide = true }, nodes = {
		{ n = G.UIT.C, config = { align = "cm", padding = 0.25, r = 0.1, minw = 6, colour = G.C.BLACK, emboss = 0.05 }, nodes = rows } } }
end

-- Not a stage object: starting the match's run clears the main menu's objects, and the screen has to stay up through that.
function M.make(model)
	local before = G.STAGE_OBJECT_INTERRUPT
	G.STAGE_OBJECT_INTERRUPT = true
	local ok, box = pcall(function()
		return UIBox({ definition = M.definition(model),
			config = { align = "cm", offset = { x = 0, y = 0 }, major = G.ROOM_ATTACH, bond = "Strong", instance_type = "POPUP" } })
	end)
	G.STAGE_OBJECT_INTERRUPT = before
	if not ok then error(box, 0) end
	return box
end

-- A screen that is rebuilt only when what it says changes. make = the one effect (a spec hands in a fake).
function M.new(make)
	make = make or M.make
	local screen = { handle = nil, shown = nil }
	function screen.hide()
		if screen.handle then pcall(function() screen.handle:remove() end) end
		screen.handle, screen.shown = nil, nil
	end
	function screen.show(model)
		if screen.handle and not screen.handle.REMOVED and M.same(screen.shown, model) then return end
		screen.hide()
		local ok, h = pcall(make, model)
		if ok and h then screen.handle, screen.shown = h, model end
	end
	return screen
end

return M
