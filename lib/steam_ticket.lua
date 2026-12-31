-- Gets the Steam login ticket through the Steam library the game already loaded. Ported from the Balatro Multiplayer API.
-- Licensed GPL-3.0; the notice is just below.
--
-- Technical notes:
-- Ported from the Balatro Multiplayer API (BMP) networking/steam.lua:311-370. Gets the ticket through FFI on the steam_api64 dll the game
-- already loaded. The GPL-3.0 notice is just below.
--
-- Copyright (C) the Balatro Multiplayer API authors. This file is derived from their work and, like it, is
-- licensed under the GNU General Public License v3.0 (GPL-3.0): https://www.gnu.org/licenses/gpl-3.0.html
--
-- M.get()            -> hex, handle   |  nil, reason     reason is "no steam" | "no user" | "no ticket"
-- M.cancel(handle)   -> nothing; always safe (nil, 0, no Steam, a failing call)
--
-- Rules: the ticket is never logged (only its hex length). The FFI symbols are looked up at call time, never at load, because the game
-- can run without Steam (G.STEAM is nil; Steamodded pcall-wraps luasteam) and nothing may touch G at chunk scope. This file only reads
-- G.STEAM to learn whether Steam is up; the dll answers everything else.
--

return function(S, F, ctx)
	local M = {}

	local MAX_TICKET = 1024 -- BMP's buffer size
	-- the accessor names, newest first (the bundled dll has only v022; see knowledge/lobby-backend/07-steam-spike.md)
	local ACCESSORS = { "SteamAPI_SteamUser_v023", "SteamAPI_SteamUser_v022", "SteamAPI_SteamUser_v021", "SteamAPI_SteamUser_v020" }

	local function log_info(msg) if ctx and ctx.log and ctx.log.info then ctx.log.info(msg) end end
	local function log_warn(msg) if ctx and ctx.log and ctx.log.warn then ctx.log.warn(msg) end end

	-- ctx.ffi is the test seam; production gets LuaJIT's ffi (nil when it is missing)
	local function get_ffi()
		if ctx and ctx.ffi then return ctx.ffi end
		local ok, f = pcall(require, "ffi")
		if ok then return f end
		return nil
	end

	local declared = {} -- ffi tables whose C types this module already declared (a repeat cdef would error)
	local function declare(ffi)
		if declared[ffi] then return end
		declared[ffi] = true
		local win = ffi.os == "Windows"
		pcall(ffi.cdef, win and "void* GetModuleHandleA(const char* lpModuleName); void* GetProcAddress(void* hModule, const char* lpProcName);"
			or "void* dlopen(const char* filename, int flag); void* dlsym(void* handle, const char* symbol);")
		pcall(ffi.cdef, [[
			typedef struct bb_ISteamUser bb_ISteamUser;
			typedef bb_ISteamUser* (*bb_SteamUserAccessor_t)();
			typedef uint32_t (*bb_GetAuthSessionTicket_t)(bb_ISteamUser* self, void* pTicket, int cbMaxTicket, uint32_t* pcbTicket, void* pIdentity);
			typedef void (*bb_CancelAuthTicket_t)(bb_ISteamUser* self, uint32_t hAuthTicket);
		]])
	end

	-- the loaded Steam library: returns handle, or nil
	-- RTLD_NOLOAD | RTLD_LAZY: find a library the game already loaded, never load one or add a reference (Linux 4|1, macOS 0x10|1)
	local RTLD_NOLOAD_LAZY = { OSX = 0x11 }
	local modules = {} -- ffi -> the found library handle (a miss is never cached: Steam can come up later)
	local function steam_module(ffi)
		if modules[ffi] ~= nil then return modules[ffi] end
		local names
		if ffi.os == "Windows" then names = { "steam_api64.dll", "steam_api64", "steam_api.dll" }
		elseif ffi.os == "OSX" then names = { "libsteam_api.dylib", "libsteam_api" }
		else names = { "libsteam_api.so", "libsteam_api" } end
		for _, name in ipairs(names) do
			local ok, h
			if ffi.os == "Windows" then ok, h = pcall(function() return ffi.C.GetModuleHandleA(name) end)
			else ok, h = pcall(function() return ffi.C.dlopen(name, RTLD_NOLOAD_LAZY[ffi.os] or 5) end) end
			if ok and h ~= nil then modules[ffi] = h; return h end
		end
		return nil
	end

	local function get_proc(ffi, handle, name)
		local ok, p
		if ffi.os == "Windows" then ok, p = pcall(function() return ffi.C.GetProcAddress(handle, name) end)
		else ok, p = pcall(function() return ffi.C.dlsym(handle, name) end) end
		if ok and p ~= nil then return p end
		return nil
	end

	-- ISteamUser* from the first accessor that answers non-NULL; nil when there is none (Steam not running / not logged in)
	local function steam_user(ffi, handle)
		for _, name in ipairs(ACCESSORS) do
			local proc = get_proc(ffi, handle, name)
			if proc then
				local ok, ptr = pcall(function() return ffi.cast("bb_SteamUserAccessor_t", proc)() end)
				if ok and ptr ~= nil then return ptr end
			end
		end
		return nil
	end

	-- G.STEAM is the "is Steam up" signal; reading it here is not a decision about the run (native-state rule not in play)
	local function steam_up()
		return G ~= nil and G.STEAM ~= nil
	end

	function M.get()
		if not steam_up() then return nil, "no steam" end
		local ffi = get_ffi()
		if not ffi then return nil, "no steam" end
		declare(ffi)
		local handle = steam_module(ffi)
		if handle == nil then return nil, "no steam" end
		local user = steam_user(ffi, handle)
		if user == nil then return nil, "no user" end
		local proc = get_proc(ffi, handle, "SteamAPI_ISteamUser_GetAuthSessionTicket")
		if not proc then return nil, "no ticket" end

		local buf = ffi.new("uint8_t[?]", MAX_TICKET)
		local len = ffi.new("uint32_t[1]")
		local ok, ticket_handle = pcall(function()
			return ffi.cast("bb_GetAuthSessionTicket_t", proc)(user, buf, MAX_TICKET, len, nil)
		end)
		ticket_handle = ok and tonumber(ticket_handle) or nil
		local n = tonumber(len[0]) or 0
		if not ticket_handle or ticket_handle == 0 or n <= 0 or n > MAX_TICKET then
			if ticket_handle and ticket_handle ~= 0 then M.cancel(ticket_handle) end
			log_warn("steam ticket: none issued")
			return nil, "no ticket"
		end
		local parts = {}
		for i = 0, n - 1 do parts[#parts + 1] = string.format("%02x", buf[i]) end
		local hex = table.concat(parts)
		log_info("steam ticket: issued, hex length " .. #hex) -- the length only, never the ticket
		return hex, ticket_handle
	end

	-- always safe: nil / 0 / no Steam / a failing call all end quietly
	function M.cancel(handle)
		pcall(function()
			if type(handle) ~= "number" or handle == 0 then return end
			local ffi = get_ffi()
			if not ffi then return end
			declare(ffi)
			local lib = steam_module(ffi)
			if lib == nil then return end
			local user = steam_user(ffi, lib)
			local proc = get_proc(ffi, lib, "SteamAPI_ISteamUser_CancelAuthTicket")
			if user == nil or not proc then return end
			ffi.cast("bb_CancelAuthTicket_t", proc)(user, handle)
		end)
	end

	return M
end
