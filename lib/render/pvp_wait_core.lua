-- PvP wait screen, calculation half: decides from the server's views whether the blind has ended. Pure.
--
-- Technical notes:
-- "Did the blind end?" is answered server-vs-server and nothing else: the phase of the view held BEFORE the push / reply (`prev`, a view
-- table or just its phase string) against the phase owner of the view the server sent. EVERY on_push decision lives in decide(); the
-- shell (pvp_wait.lua) only acts on its answer.
--   * A STOOD blind (prev PVP_PENDING) is always answered here, never left to the legacy end-of-blind body: "round_end" (into a round end /
--     run end) or "held" (a decided match, whose close-out is the queued result screen of the matchResult handler, or an owner that is no
--     round end: nothing to enter).
--   * A LIVE blind (prev BLIND_ACTIVE) is taken only into a round end / run end, and only when no play of its own is in flight
--     (`in_flight`, an explicit input: that play's reply and count-up carry the end through the play path). Every other case stays with
--     the legacy code.
-- A play still counting up when the result lands changes WHEN the screen turns (the caller keeps the game's label until the stream's own
-- hand-off), never WHETHER the server's word is accepted for a stood blind.

local M = {}

-- the phases a blind is live in (the server's own words for "a blind is being played / waited out")
local IN_BLIND = { BLIND_ACTIVE = true, PVP_PENDING = true }
-- the owners a blind's end hands the screen to
local END_SCREEN_AREAS = { roundend = true, run_end = true }

function M.phase_of(v)
	if type(v) == "string" then return v end
	if type(v) == "table" then return v.phase end
	return nil
end

-- decide(prev, view, owner, in_flight) -> "round_end" | "held" | nil
--   nil        = not this module's (a view that is not a table, a prev that is no blind, a live blind's non-end transition or in-flight play):
--                the legacy end-of-blind code decides
--   "round_end"= the blind the server was in is now a round-end / run-end screen: enter roundend
--   "held"     = a stood blind's push that is not a round end: answered, nothing entered, the legacy body never runs
function M.decide(prev, view, screen_area, in_flight)
	local p = M.phase_of(prev)
	if not IN_BLIND[p] or type(view) ~= "table" then return nil end
	if p == "PVP_PENDING" then
		if view.matchOver ~= true and END_SCREEN_AREAS[screen_area] then return "round_end" end
		return "held"
	end
	if in_flight == true or view.matchOver == true then return nil end
	if END_SCREEN_AREAS[screen_area] then return "round_end" end
	return nil
end

-- the stream the push carries for the round end, or nil (an empty list is no stream)
function M.entries_of(steps)
	if type(steps) == "table" and #steps > 0 then return steps end
	return nil
end

return M
