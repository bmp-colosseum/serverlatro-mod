-- Writes the log files: one open file per log, lines collected in memory and written out every so often.
-- This avoids a file write on every line, which can hitch a frame on a busy machine.
--
-- Technical notes:
-- The log files' writer: one open handle per file, lines buffered and written out on a cadence. Pure of the game: open / clock / exists
-- are injected (defaults io.open, os.clock, M.exists), so the spec drives every branch with a fake file system.
--
-- Why: opening, writing and closing the file for EVERY line on the game's thread costs three system calls a line, each one a point where
-- a busy machine takes the CPU away mid-frame. Now a line is a copy into the handle's buffer; the buffer goes to the file at most once
-- every FLUSH_S, and at once for a line the caller forces (a warning, an error, leaving). A file that was deleted under the handle (a
-- tool clearing the log dir) is noticed at most PROBE_S later and reopened.
--

local M = {}

M.FLUSH_S = 0.25 -- at most this long between a line and the file (a hard kill loses no more)
M.PROBE_S = 2    -- how often a flush checks that the files still exist
M.BUFFER = 16384

-- Is the file still there? On Windows by its attributes, never by opening it: opening and closing a file that was just
-- written costs 17-29 ms there (measured; the virus scanner reads it on close), which would be a dropped frame every probe.
-- Elsewhere an open for reading is cheap and is the portable test.
local win_attrs
function M.exists(path, open)
	if win_attrs == nil then
		win_attrs = false
		pcall(function()
			local ffi = require("ffi")
			if ffi.os ~= "Windows" then return end
			pcall(ffi.cdef, "uint32_t GetFileAttributesA(const char *path);")
			local C = ffi.C
			win_attrs = function(p) return C.GetFileAttributesA(p) ~= 0xFFFFFFFF end
		end)
	end
	if win_attrs then
		local ok, there = pcall(win_attrs, path)
		if ok then return there end
	end
	local f = (open or io.open)(path, "r")
	if f then f:close() end
	return f ~= nil
end

-- o: open (fn(path, mode) -> handle|nil), clock (fn() -> seconds), exists (fn(path) -> bool), flush_s, probe_s.
-- flush_s = 0 writes every line through at once (the specs and the headless harness read the file right after a call).
function M.new(o)
	o = o or {}
	local open = o.open or function(path, mode) return io.open(path, mode) end -- io.open looked up per call, as the old writer did
	local clock = o.clock or os.clock
	local flush_s = o.flush_s or M.FLUSH_S
	local probe_s = o.probe_s or M.PROBE_S
	local exists = o.exists or M.exists
	local files, dirty = {}, false
	local last_flush, last_probe = clock(), clock()
	local W = {}

	local function handle(path)
		local f = files[path]
		if f then return f end
		f = open(path, "a")
		if not f then return nil end
		pcall(function() f:setvbuf("full", M.BUFFER) end)
		files[path] = f
		return f
	end

	local function drop(path)
		local f = files[path]
		files[path] = nil
		if f then pcall(function() f:close() end) end
	end

	-- Write what is buffered. Without `force` only when FLUSH_S has passed since the last write-out.
	function W.flush(force)
		if not dirty then return false end
		local now = clock()
		if not force and now - last_flush < flush_s then return false end
		for path, f in pairs(files) do
			if not pcall(function() f:flush() end) then drop(path) end
		end
		dirty, last_flush = false, now
		if now - last_probe >= probe_s then
			last_probe = now
			for path in pairs(files) do
				if not exists(path) then drop(path) end -- gone: the next line opens it anew
			end
		end
		return true
	end

	-- One line (the newline is added). `force` writes it out at once.
	function W.append(path, s, force)
		if not path then return end
		local f = handle(path)
		if not f then return end
		if not pcall(function() f:write(s, "\n") end) then
			drop(path)
			return
		end
		dirty = true
		W.flush(force or flush_s <= 0)
	end

	function W.close()
		W.flush(true)
		for path in pairs(files) do drop(path) end
	end

	function W.open_count()
		local n = 0
		for _ in pairs(files) do n = n + 1 end
		return n
	end

	return W
end

return M
