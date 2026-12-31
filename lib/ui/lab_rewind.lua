-- The Lab match's UNDO / REDO / RESTART / SCENARIOS buttons: who sees them, what a press sends, how they look. Pure.
-- The wiring is lib/ui/lab_spawn_messages.lua (next to the LAB button it sits under).
--
-- Technical notes:
-- A shared Lab match (a Lab lobby, pvp-lab W2) lets its HOST rewind the match: labUndo / labRedo / labRestart, each a plain
-- {type, seq} match intent. The server rebuilds the match from its journal and sends BOTH seats a fresh baseline (matchResume,
-- then matchStart at a higher epoch); the mod takes that in through its one matchStart path (F.take_update_match). So a press
-- needs nothing from the reply on success: the ack only releases the held action. A refusal carries the server's English line,
-- shown through the LAB panel's own refusal_text (lib/ui/lab_spawn.lua). SCENARIOS opens the solo scenario picker; the host's
-- pick sends labScenario with the scenario, which the server routes in a Lab match as a restart from that scenario.
-- Who sees the buttons comes from the server only: the view's lab flag and the match's seat (S.MATCH.seat, the lobby role /
-- matchResume.role carried into the match at adoption). Nothing here reads a native table or touches G.

local M = {}

-- the presses: the G.FUNCS name (the button), the intent the server routes, the plain label, the G.C colour name
M.BUTTONS = {
	{ id = "undo", func = "slatro_lab_undo", intent = "labUndo", label = "UNDO", colour = "BLUE" },
	{ id = "redo", func = "slatro_lab_redo", intent = "labRedo", label = "REDO", colour = "BLUE" },
	{ id = "restart", func = "slatro_lab_restart", intent = "labRestart", label = "RESTART", colour = "RED" },
	-- SCENARIOS opens the solo Lab's scenario picker (lib/ui/lab_messages.lua); its pick, made by the host of a Lab match, loads the
	-- scenario into the match (M.scenario_target): no intent of its own on the press
	{ id = "scenarios", func = "slatro_lab_menu", label = "SCENARIOS", colour = "GREEN" },
}
local BY_ID = {}
for _, b in ipairs(M.BUTTONS) do BY_ID[b.id] = b end

-- Shown only in a Lab match (the server's view says lab) to the seat the server named host. A solo Lab run has no match, a
-- guest has seat "guest", a normal match has view.lab false: none of them sees the buttons.
function M.show(view, match)
	return type(view) == "table" and view.lab == true and type(match) == "table" and match.seat == "host"
end

-- Where a scenario picked in the picker goes: "match" when the picker is the Lab match host's (the server restarts BOTH seats
-- from it, then sends the new baseline like a RESTART), else "solo" (staged for the next solo newRun). The same rule as show.
function M.scenario_target(view, match)
	return M.show(view, match) and "match" or "solo"
end

-- The intent a press sends ("undo" -> "labUndo"); nil for anything else.
function M.intent(which)
	local b = BY_ID[which]
	return b and b.intent or nil
end

-- The HUD box: the native buttons in one row, the LAB button's size and text scale.
function M.hud_buttons(kit)
	local nodes = {}
	for _, b in ipairs(M.BUTTONS) do
		nodes[#nodes + 1] = kit.button({ id = b.func, label = { b.label }, button = b.func, colour = kit.C[b.colour],
			minw = 1.1, minh = 0.5, scale = 0.35, col = true })
	end
	return { n = kit.UIT.ROOT, config = { align = "cm", colour = kit.C.CLEAR }, nodes = {
		{ n = kit.UIT.R, config = { align = "cm", padding = 0.05 }, nodes = nodes },
	} }
end

return M
