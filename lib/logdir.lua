-- Works out which folder the log files go in, including when the mod is installed through a Windows folder link.
-- The decision is pure; the Windows lookup is passed in so tests can fake it.
--
-- Technical notes:
-- Where the messages and action logs go. A pure decision (resolve), one FFI call (win_real_path) and a file-exists probe, all injectable
-- so the spec drives every branch.
--
-- Why not just "<mod path>/../../build": the dev install is a directory JUNCTION (%APPDATA%/Balatro/Mods/Serverlatro ->
-- <repo>/tools/serverlatro). Win32 collapses ".." LEXICALLY before it follows the junction, so "<junction>/../../build" lands in
-- %APPDATA%/Balatro/build, not the repo. The junction's real target is resolved with GetFinalPathNameByHandleW instead.
--
-- Order (first that is writable wins):
--   1. rawget(_G, "SLATRO_LOG_DIR") -- specs and the headless harness point this at a scratch dir so they never clobber the real-game
--      logs. A test-mode load (SLATRO_TEST: the specs and the headless harness) WITHOUT an override gets no file logging at all: the
--      harness mounts the mod at the same path as a real junction install, so deriving a dir there would truncate the real-game logs.
--   2. <repo>/build, when the mod dir really is <repo>/tools/serverlatro (the junction install).
--   3. the mod dir itself (a plain copy install, or a worktree without a build/ dir).
--   4. nil -> no file logging (console print only).
--

local logdir = {}

local function norm(p)
	p = tostring(p):gsub("\\", "/")
	p = p:gsub("^//%?/UNC/", "//"):gsub("^//%?/", "")
	return (p:gsub("/+$", ""))
end
logdir.norm = norm

-- <repo>/tools/serverlatro -> <repo>/build ; any other layout -> nil. Pure string work.
function logdir.repo_build_dir(mod_dir)
	if not mod_dir then return nil end
	local repo = norm(mod_dir):match("^(.*)/[Tt][Oo][Oo][Ll][Ss]/[Ss][Ee][Rr][Vv][Ee][Rr][Ll][Aa][Tt][Rr][Oo]$")
	if not repo or repo == "" then return nil end
	return repo .. "/build"
end

-- opts: override (string|nil), test_mode (bool|nil), mod_path (string|nil),
--       real_path (fn(path)->string|nil), can_write (fn(dir)->bool).
-- Returns a directory (no trailing slash) | nil, and what it is: "override", "repo" (a repo's build/ dir: the dev junction
-- install and the sandboxed captures) or "mod" (the mod folder itself: a plain copy, which is what a player has).
function logdir.resolve(opts)
	if type(opts.override) == "string" and opts.override ~= "" then return norm(opts.override), "override" end
	if opts.test_mode or not opts.mod_path then return nil end
	local lexical = norm(opts.mod_path)
	local real = opts.real_path and opts.real_path(opts.mod_path)
	real = real and norm(real) or nil
	local candidates = {}
	local function add(d, kind) if d then candidates[#candidates + 1] = { d, kind } end end
	add(logdir.repo_build_dir(real), "repo")
	add(logdir.repo_build_dir(lexical), "repo")
	add(real, "mod")
	add(lexical, "mod")
	for _, c in ipairs(candidates) do
		if opts.can_write(c[1]) then return c[1], c[2] end
	end
	return nil
end

-- Real filesystem path of an existing directory, junctions and symlinks resolved (Windows only;
-- nil elsewhere or on any failure). Declarations are individually pcall'd: another mod may already
-- have declared one of these, and a conflicting redeclare must only cost us this lookup.
local DECLS = {
	"int MultiByteToWideChar(unsigned int cp, unsigned long flags, const char *s, int n, wchar_t *out, int outn);",
	"int WideCharToMultiByte(unsigned int cp, unsigned long flags, const wchar_t *s, int n, char *out, int outn, const char *def, int *used);",
	"void *CreateFileW(const wchar_t *name, unsigned long access, unsigned long share, void *sec, unsigned long disp, unsigned long flags, void *tmpl);",
	"unsigned long GetFinalPathNameByHandleW(void *h, wchar_t *buf, unsigned long n, unsigned long flags);",
	"int CloseHandle(void *h);",
}
local declared = false
function logdir.win_real_path(path)
	local ok, res = pcall(function()
		local ffi = require("ffi")
		if ffi.os ~= "Windows" then return nil end
		if not declared then
			for _, d in ipairs(DECLS) do pcall(ffi.cdef, d) end
			declared = true
		end
		local C = ffi.C
		local CP_UTF8 = 65001
		local wn = C.MultiByteToWideChar(CP_UTF8, 0, path, -1, nil, 0)
		if wn <= 0 then return nil end
		local wpath = ffi.new("wchar_t[?]", wn)
		C.MultiByteToWideChar(CP_UTF8, 0, path, -1, wpath, wn)
		-- access 0 (metadata only), share all, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS (opens directories)
		local h = C.CreateFileW(wpath, 0, 7, nil, 3, 0x02000000, nil)
		if tonumber(ffi.cast("intptr_t", h)) == -1 then return nil end
		local out
		local n = C.GetFinalPathNameByHandleW(h, nil, 0, 0)
		if n > 0 then
			local buf = ffi.new("wchar_t[?]", n + 1)
			if C.GetFinalPathNameByHandleW(h, buf, n + 1, 0) > 0 then
				local bn = C.WideCharToMultiByte(CP_UTF8, 0, buf, -1, nil, 0, nil, nil)
				if bn > 0 then
					local b = ffi.new("char[?]", bn)
					C.WideCharToMultiByte(CP_UTF8, 0, buf, -1, b, bn, nil, nil)
					out = ffi.string(b)
				end
			end
		end
		C.CloseHandle(h)
		return out
	end)
	return ok and res or nil
end

-- True when a log file can be opened for append in `dir` (the dir must already exist).
function logdir.can_write(dir)
	local f = io.open(dir .. "/serverlatro.info.log", "a")
	if f then f:close(); return true end
	return false
end

return logdir
