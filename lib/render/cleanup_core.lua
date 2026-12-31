-- Decides when the screen tidy-up should run, by comparing two server views (for example packs to shop). Pure.
-- lib/render/cleanup.lua is the part that acts.
--
-- Technical notes:
-- Break points are server-vs-server: a change of the phase screen area (phase_screen_area in lib/render/screen_areas.lua) between two views
-- already taken in. The cleanup then waits for a quiet run of frames, and the shell asks each screen area to redraw itself from the view
-- (`full(view)`).
-- CLASS: leftover drawing junk had no single at-rest redraw point; one generic cleanup driven by the view replaces per-area ad-hoc cleanup.
-- A tick that arms nothing allocates nothing: the state table is changed in place and every verdict is a constant string.
local M = {}

M.IDLE_FRAMES = 10   -- quiet frames (complete, nothing in flight) before the cleanup fires
M.BUSY_CAP = 900     -- busy frames after which a pending cleanup is dropped (never forced)

-- prev screen area -> screen area -> break kind (the kind is the log label)
local BREAKS = {
	packs = { shop = "packs_shop", blind_select = "packs_select" },
	roundend = { shop = "roundend_shop" },
}
-- `*` -> blind_select: every other screen area (never from itself)
local TO_SELECT = "to_select"

-- break_kind(prev_screen_area, screen area) -> kind | nil. round -> roundend is never a break point (the round-end stream is still playing).
function M.break_kind(prev, screen_area)
	if prev == nil or screen_area == nil or prev == screen_area then return nil end
	local row = BREAKS[prev]
	local kind = row and row[screen_area]
	if kind then return kind end
	if screen_area == "blind_select" then return TO_SELECT end
	return nil
end

function M.new_state()
	return { screen_area = nil, pending = nil, rev = nil, idle = 0, busy = 0, skipped = 0, fired = 0, last_break = nil, last_rev = nil }
end

-- observe(st, screen area, rev): fill from server the taken in view's phase screen area. A change of screen area replaces any pending cleanup (the screen moved on);
-- a break point arms a new one. Returns true when a cleanup is now pending.
function M.observe(st, screen_area, rev)
	if screen_area ~= st.screen_area then
		local kind = M.break_kind(st.screen_area, screen_area)
		st.screen_area = screen_area
		st.pending, st.rev, st.idle, st.busy = kind, kind and rev or nil, 0, 0
	end
	return st.pending ~= nil
end

-- step(st, complete, inflight, pending_play, bridge_busy, pack_holds_hand, action_held, streaming) -> "fire" | "skip" | nil
-- complete = G.STATE_COMPLETE (the native state finished its own setup); inflight = count of uids the mod has out; pending_play,
-- bridge_busy, closing, action_held = booleans (a play whose reply is not yet shown is pending_play; bridge_busy = an event the mod queued is
-- still waiting, a use's blocking wait included; pack_holds_hand = a pack screen is showing or closing (it owns the hand it dealt); action_held = an action (buy, reroll, sell, select, skip, pick) is out).
function M.step(st, complete, inflight, pending_play, bridge_busy, pack_holds_hand, action_held, streaming)
	if st.pending == nil then return nil end
	if complete ~= true or inflight > 0 or pending_play or bridge_busy or pack_holds_hand or action_held or streaming == true then
		st.idle = 0
		st.busy = st.busy + 1
		if st.busy > M.BUSY_CAP then
			st.pending, st.rev, st.busy = nil, nil, 0
			st.skipped = st.skipped + 1
			return "skip"
		end
		return nil
	end
	st.idle = st.idle + 1
	if st.idle < M.IDLE_FRAMES then return nil end
	st.last_break, st.last_rev = st.pending, st.rev
	st.pending, st.rev, st.idle, st.busy = nil, nil, 0, 0
	st.fired = st.fired + 1
	return "fire"
end


-- merge(results) -> flat list of { area, uid, key, why }. `results` = { { area = "rows", list = {entry...} }, ... } in run order; an
-- entry's own area wins, else the screen area's. Non-table results / entries are ignored (an screen area that answers nothing answers nil).
function M.merge(results)
	local out = {}
	for _, r in ipairs(results) do
		if type(r) == "table" and type(r.list) == "table" then
			for _, e in ipairs(r.list) do
				if type(e) == "table" then
					out[#out + 1] = { area = e.area or r.area, uid = e.uid, key = e.key, why = e.why }
				end
			end
		end
	end
	return out
end

local function s(v) if v == nil then return "-" end return tostring(v) end

function M.format_cleaned(kind, rev, e)
	return "[SETTLE] cleaned break=" .. s(kind) .. " rev=" .. s(rev) .. " area=" .. s(e.area) .. " uid=" .. s(e.uid) .. " key=" .. s(e.key)
		.. " why=" .. s(e.why)
end

function M.format_skipped(skipped)
	return "[SETTLE] skipped=" .. s(skipped)
end

return M
