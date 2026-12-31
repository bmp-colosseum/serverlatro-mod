-- Small stateless helpers shared by the run-family hook files (run, blind, tags, win).
-- A plain library file, not a module.
--
-- Technical notes:
-- The stateless helpers the run-family hook modules share (lib/hooks/run.lua, blind.lua, tags.lua, win.lua; split out of the one
-- hooks/run.lua). A plain lib file (ctx.load_lib), not a module: `.new(F, messages)` answers the helpers bound to the mod's function
-- table and messages reader (it lives outside lib/hooks, whose every file is a module). It holds no state, so each module's own copy is
-- the same thing.

local M = {}

function M.new(F, messages)
local C = {}

-- ---- async plumbing (async-actions L3) ------------------------------------------------------------------------------
-- Every action here goes through F.action (lib/action.lua): the hook sends and RETURNS, and the native step (select,
-- skip, reroll) runs later from the continuation, once, only on an accepted reply. A refusal never reaches native:
-- reason popup, button re-activated. G.STATE is read only to ask "can native still take this step?" (the runner's
-- still_valid), never to decide what the run is.
function C.at_state(name)
	if not (G and G.STATES and G.STATES[name]) then return true end
	return G.STATE == G.STATES[name]
end

-- A second press while the line is busy, or before the run exists: nothing is sent, the button is active again.
function C.waiting(e)
	F.wait_notice()
	if e then e.disable_button = nil end
end

-- The two answers of the run open (F.start_run_async, lib/hooks/run.lua) that are not a reply: the screen the open was asked on is gone,
-- or the line is taken.
C.STALE = "moved on"
C.BUSY = "busy" -- another action is held / a connect is already running: nothing began, nothing is wrong with the line

-- LATENCY L5. PURE. The server's verdict for an action on the view (the actions block), or nil when the server does not advertise it.
function C.verdict(view, name)
	if type(view) ~= "table" then return nil end
	local a = messages.actions_of(view)
	if type(a) == "table" and type(a[name]) == "boolean" then return a[name] end
	return nil
end

return C
end

return M
