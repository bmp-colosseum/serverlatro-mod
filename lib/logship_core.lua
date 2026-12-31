-- The batching rule for log shipping: given the collected lines and the time, when to send a batch.
-- Pure. Used by lib/logship.lua.
--
-- Technical notes:
-- A state table and a clock in, a batch out. No socket, no config, no game table. Loaded through ctx.load_lib; test/logship_spec.lua
-- drives it with a virtual clock.
local FLUSH_LINES = 40 -- a batch leaves as soon as this many lines are queued...
local FLUSH_AFTER = 2 -- ...or this many seconds after the first queued line
local QUEUE_CAP = 2000 -- beyond this the OLDEST line is dropped and counted
local LINE_CAP = 700 -- one shipped line is cut here (40 x 700 stays well under the server's 64 KB line bound)
local SHIPPED = { INFO = true, WARN = true, ERROR = true } -- DEBUG and the raw messages never leave

local function new()
	return { q = {}, n = 0, head = 1, first_at = nil, dropped = 0, header = nil }
end

-- one line: control characters become spaces, then it is cut
local function clean(text)
	local s = tostring(text):gsub("[%z\1-\31\127]", " ")
	if #s > LINE_CAP then s = s:sub(1, LINE_CAP) end
	return s
end

local function push(st, now, text)
	st.q[st.head + st.n] = text
	st.n = st.n + 1
	if st.n > QUEUE_CAP then
		st.q[st.head] = nil
		st.head = st.head + 1
		st.n = st.n - 1
		st.dropped = st.dropped + 1
	end
	if not st.first_at then st.first_at = now end
end

-- A log line at `level`. Nothing is queued when shipping is off or the level is not shipped.
local function on_line(st, now, level, text, enabled)
	if not enabled or not SHIPPED[level] then return end
	push(st, now, clean("[" .. level .. "] " .. tostring(text)))
end

-- A fresh authed connection: the next batch starts with `header`.
local function on_auth(st, now, header, enabled)
	if not enabled then return end
	st.header = clean(header)
	if not st.first_at then st.first_at = now end
end

-- Does a batch leave now? (queued lines at the threshold, or the oldest waited long enough)
local function due(st, now)
	local queued = st.n + (st.header and 1 or 0)
	if queued == 0 then return false end
	if queued >= FLUSH_LINES then return true end
	return st.first_at ~= nil and now - st.first_at >= FLUSH_AFTER
end

-- The next batch: { type = "clientLog", lines = {...} } or nil when there is nothing. force = leave now (a leave flush)
-- regardless of thresholds. Takes at most FLUSH_LINES lines; the rest wait for the next call.
local function flush(st, now, force)
	local pending = st.n > 0 or st.header ~= nil or st.dropped > 0
	if not ((force and pending) or due(st, now)) then return nil end
	local lines = {}
	if st.header then lines[#lines + 1] = st.header; st.header = nil end
	if st.dropped > 0 then lines[#lines + 1] = "(" .. st.dropped .. " log lines dropped)"; st.dropped = 0 end
	while st.n > 0 and #lines < FLUSH_LINES do
		lines[#lines + 1] = st.q[st.head]
		st.q[st.head] = nil
		st.head = st.head + 1
		st.n = st.n - 1
	end
	if st.n == 0 then st.q, st.head, st.first_at = {}, 1, nil else st.first_at = now end
	if #lines == 0 then return nil end
	return { type = "clientLog", lines = lines }
end

-- The connection went away: a header not yet sent belonged to its auth (the next auth queues its own); queued lines survive.
local function on_down(st)
	st.header = nil
end

return {
	FLUSH_LINES = FLUSH_LINES, FLUSH_AFTER = FLUSH_AFTER, QUEUE_CAP = QUEUE_CAP, LINE_CAP = LINE_CAP,
	new = new, on_line = on_line, on_auth = on_auth, due = due, flush = flush, on_down = on_down,
}
