-- Tidies leftover pieces on screen at calm moments (after packs, after the round ends, and so on).
-- Runs every frame from lib/sync.lua; the decision of when is lib/render/cleanup_core.lua.
--
-- Technical notes:
-- Loaded by serverlatro.lua (F.RENDER_MODULES); ticked every frame from M.tick in lib/sync.lua.
-- It runs at a break point and again after a quiet run of frames. Break points are decided in lib/render/cleanup_core.lua
-- (packs -> shop|blind_select, roundend -> shop, * -> blind_select), from the screen area of two views already taken in, never from native
-- state. A quiet run of frames means STATE_COMPLETE, idle frames, and nothing in flight. Each screen area that registered a `full(view)`
-- redraws itself from the view and returns the list of what it had to clean ({ area, uid, key, why } entries). Each entry is logged at WARN
-- as `[SETTLE] cleaned ...`. A non-empty answer means some writer has a bug, and the headless gate turns red on it: the cleanup protects the
-- player, it does not hide the bug.
-- This file knows no area and no item: areas register themselves (M.register(area, full_fn)) and run in registration order. Native G.* is
-- never read to decide anything (STATE_COMPLETE is only the timing gate the architect named, not a state comparison).
-- CLASS: leftover drawing junk had no single at-rest redraw point; one generic cleanup driven by the view replaces per-area ad-hoc cleanup.

local S, F, ctx = ...
local log = ctx.log
local Core = ctx.load_lib("lib/render/cleanup_core.lua")
local ScreenAreas = ctx.load_lib("lib/render/screen_areas.lua")

local M = { stats = { cleaned = 0, cleanups = 0, skipped = 0, threw = 0 } }

local st = Core.new_state()
local screen_areas = {} -- registry, in run order: { area = "...", full = fn }

-- register(area, full_fn): full_fn(view) -> list of { area?, uid, key, why } entries it cleaned (nil / {} when the screen was clean)
function M.register(area, full_fn)
	if type(area) ~= "string" or type(full_fn) ~= "function" then return false end
	for _, o in ipairs(screen_areas) do
		if o.area == area then o.full = full_fn; return true end
	end
	screen_areas[#screen_areas + 1] = { area = area, full = full_fn }
	return true
end

local function count_inflight()
	local n = 0
	local t = S.INFLIGHT_UIDS
	if type(t) == "table" then for _ in pairs(t) do n = n + 1 end end
	return n
end

-- the pack screen is showing or closing: the cards it dealt into the hand are its own until its close has sent them back to the deck
local function pack_holds_hand()
	local P = F.render.packs
	return P ~= nil and type(P.holds_hand) == "function" and P.holds_hand() == true
end

-- the cleanup itself: run each screen area's full(view), merge, log
local function run(view)
	M.stats.cleanups = M.stats.cleanups + 1
	local results = {}
	for _, o in ipairs(screen_areas) do
		local okf, list = pcall(o.full, view)
		if okf then results[#results + 1] = { area = o.area, list = list }
		else M.stats.threw = M.stats.threw + 1; log.warn("[SETTLE] " .. o.area .. ".full threw: " .. tostring(list)) end
	end
	local cleaned = Core.merge(results)
	M.stats.cleaned = M.stats.cleaned + #cleaned
	for _, e in ipairs(cleaned) do log.warn(Core.format_cleaned(st.last_break, st.last_rev, e)) end
end

function M.tick()
	-- A matchStart taken in (a New Seed, a rematch) raises ONLINE and the new game's view at once, but native's own run start (its wipe, then
	-- Game:start_run) runs later: until it has, G.hand is still the DEAD game's, full of cards the new view never lists. The break waits
	-- (nothing is observed) and arms when the native run exists, against the fresh run.
	--   CLASS: the cleanup judged a native run that was being replaced against the next game's view (a mid-hand New Seed: 8 "leftovers").
	if S.TAKE_UPDATE_RUN then return end
	local view = S.ONLINE and S.VIEW or nil
	if Core.observe(st, view and ScreenAreas.phase_screen_area(view) or nil, view and view.rev or nil) == false then return end
	local complete = G ~= nil and G.STATE_COMPLETE == true
	local verdict = Core.step(st, complete, count_inflight(), S.PENDING_PLAY ~= nil, F.bridge_events_pending() == true, pack_holds_hand(), F.action_held ~= nil and F.action_held() == true, F.stream_showing ~= nil and F.stream_showing() == true)
	if verdict == "fire" then run(view)
	elseif verdict == "skip" then
		M.stats.skipped = st.skipped
		log.warn(Core.format_skipped(st.skipped))
	end
end

ctx.on_leave(function()
	st = Core.new_state()
end)

return M
