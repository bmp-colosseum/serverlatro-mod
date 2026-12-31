-- The one place that stores the server's current view (S.VIEW). Every new view goes through F.view_take_update.
-- A late reply never overwrites a newer push. A test fails if any other file assigns S.VIEW.
--
-- Technical notes:
-- The one owner of S.VIEW. Every adoption of a server view goes through F.view_take_update. No other file assigns S.VIEW
-- (test/view_store_spec.lua scans lib/ and fails on one).
--
--   * THE RULE. A late reply never overwrites a newer push. Every view-carrying server message takes the next number of the run's
--     monotonic viewSeq (replies, pushes and reconnect snapshots share the counter; messages.view_of reads it as view.rev).
--     F.view_take_update replaces S.VIEW only with a view whose revision is not lower than the one S.VIEW holds
--     (messages.view_adoptable). A refusal logs "[VIEW] stale view rev a < b refused" and returns false: the caller then decides from
--     S.VIEW (the newer view), never from the view it holds. The revision lives IN the view, so there is no second copy that can drift.
--   * No revision (an older server, a synthetic view) and a baseline (the first view of a run) are always taken in, so rolling the server
--     first is safe.
--   * A VIEW THAT HAS BEEN TAKEN IN IS IMMUTABLE. A change is a NEW view table through F.view_take_update / F.view_set; nothing edits a
--     view (or a row inside it) in place, and nobody sorts or inserts into one. Consumers detect "a view applied" by the IDENTITY of S.VIEW
--     (the joker badge sync, lib/ui/stickers.lua), which is only sound under this rule. test/view_store_spec.lua scans lib/ for writes
--     through S.VIEW (bracket paths, local aliases, table.insert / remove / sort) and fails on one.
--   * F.view_set is the unconditional write for a view the mod builds itself (the test hook point, the joker badge rows); F.view_clear
--     drops the view when a run ends or is left. Neither is an adoption of a server view.
--
-- No timed wait, no repair, no switching off of native code: the decision is the server's number.
-- Shape: `return function(S, F, ctx) ... return M end`.
--

return function(S, F, ctx) --@wrap
local log, messages = ctx.log, ctx.messages --@wrap
local M = {} --@wrap

-- When the view in force ARRIVED, on the link clock: a server view is a snapshot as of the moment it was built, and anything it says
-- is counted from here (the match clocks, lib/hooks/match_clock.lua). Keyed by the view's identity; a view the mod set itself has none.
local ARRIVED = nil

-- F.view_arrival(view) -> link-clock seconds the view was taken in at, or nil (not the view in force, or not a server view).
function F.view_arrival(view)
	if ARRIVED ~= nil and ARRIVED.view == view and S.VIEW == view then return ARRIVED.link end
	return nil
end

-- The ONE refusal log line (once per refusal).
local function refused(cur, rev)
	if cur then log.info(string.format("[VIEW] stale view rev %s < %s refused", tostring(rev), tostring(cur))) end
end
-- F.view_take_update(view) -> taken in, in_force. taken in false = nothing was written (not a table, or a stale revision); in_force is
-- always the view S.VIEW holds afterwards (the argument when taken in, the newer one when refused): a caller that goes on to
-- render or decide from "the reply's view" uses in_force, never its own local.
function F.view_take_update(view)
	local ok, cur, rev = messages.view_adoptable(S.VIEW, view)
	if ok then
		S.VIEW = view
		ARRIVED = { view = view, link = F.link_clock and F.link_clock() or 0 }
		return true, view
	end
	refused(cur, rev)
	return false, S.VIEW
end

-- F.view_stale(view) -> true when `view` is an older revision than the one S.VIEW holds (logged); writes nothing. For a PUSH
-- that would voice and render the view itself: it asks first, and a stale push does neither.
function F.view_stale(view)
	local ok, cur, rev = messages.view_adoptable(S.VIEW, view)
	if ok then return false end
	refused(cur, rev)
	return true
end

-- F.view_set(view): the unconditional write (a view the mod built, the test hook point). nil = clear.
function F.view_set(view)
	S.VIEW = view
	ARRIVED = nil
end

-- F.view_clear(): the run is over or left; the next view is the first of a new run.
function F.view_clear()
	S.VIEW = nil
	ARRIVED = nil
	S.NATIVE_LINKED = false -- the next run starts unlinked: its own Select press or reconnect scene links the game's screens to it
end

-- F.relink_reset(): the state a scene entered from a view alone (a relink, a reconnect scene) starts from, ONE copy:
-- the mod online, the run live. Called next to F.view_take_update by F.relink_shop (hooks/shop.lua) and the scene entries of
-- lib/render/packs.lua, roundend.lua and shop.lua. It never touches the view.
function F.relink_reset()
	S.ONLINE, S.RUN_LIVE = true, true
	-- a scene builds the game's screens from the view: they follow the run from here. A scene that then fails or declines is
	-- unlinked again by F.relink_begin (it sets the flag from the scene's own answer, after the scene returns).
	-- Caveat: this raises the flag BEFORE the scene's own F.view_take_update, so a scene entered other than through relink_begin that then
	-- returns false on a stale view (roundend M.enter from pvp_wait / match_push) stays "linked"; those runs are already linked, so no change.
	S.NATIVE_LINKED = true
end

return M --@wrap
end --@wrap
