-- Debugging aid, calculation half: groups the counted objects by kind and reports which groups grew since last time.
-- Pure data in, data out. lib/census.lua gathers the numbers and calls this.
--
-- Technical notes:
-- The "lagleak" probe, pure half. No G access. The input is plain records { class=, anchor=, parent=, orphan=, removed= } and the previous
-- counts table; the output is the list of groups that grew and the new counts. lib/census.lua builds the records from G.I once per
-- round end.

local M = {}

M.CAP = 8

-- The group key of one record. A removed-but-still-listed object is its own group per class: that is a leak by definition.
function M.key(rec)
	local class = tostring(rec.class or "?")
	if rec.removed then return "REMOVED:" .. class end
	local key = class .. "<" .. tostring(rec.anchor or "none")
	if rec.parent ~= nil and rec.parent ~= rec.anchor then key = key .. "/" .. tostring(rec.parent) end
	if rec.orphan then key = key .. " ORPHAN" end
	return key
end

-- count_groups(records) -> { key = n }
function M.count_groups(records)
	local out = {}
	for _, rec in ipairs(records or {}) do
		local k = M.key(rec)
		out[k] = (out[k] or 0) + 1
	end
	return out
end

-- diff(prev, counts, cap) -> { { key=, count=, delta= }, ... } the groups whose count went UP, biggest delta first (ties by key), at most cap.
-- prev == nil (the first census of a run) has nothing to compare with and lists nothing.
function M.diff(prev, counts, cap)
	local out = {}
	if type(prev) ~= "table" then return out end
	for key, n in pairs(counts or {}) do
		local before = prev[key] or 0
		if n > before then out[#out + 1] = { key = key, count = n, delta = n - before } end
	end
	table.sort(out, function(a, b)
		if a.delta ~= b.delta then return a.delta > b.delta end
		return a.key < b.key
	end)
	for i = #out, (cap or M.CAP) + 1, -1 do out[i] = nil end
	return out
end

-- grow(prev, records, cap) -> grow_list, new_counts
function M.grow(prev, records, cap)
	local counts = M.count_groups(records)
	return M.diff(prev, counts, cap), counts
end

-- The log line, or nil when nothing grew.
function M.line(grow)
	if type(grow) ~= "table" or #grow == 0 then return nil end
	local parts = {}
	for _, g in ipairs(grow) do parts[#parts + 1] = string.format("%s=%d(+%d)", g.key, g.count, g.delta) end
	return "[CENSUS-GROW] " .. table.concat(parts, " ")
end

return M
