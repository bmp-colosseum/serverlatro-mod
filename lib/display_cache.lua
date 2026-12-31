-- Downloads the display bundle (extra card text and info from the server) and keeps a copy on disk.
-- This file does the network and file work. Every yes or no decision is in lib/display_bundle_core.lua.
--
-- Technical notes:
-- The side-effect half: HTTP GET, cache files, deletes. Every decision is lib/display_bundle_core.lua's. Everything goes through one
-- hook_point table (M.hook_point), so the spec runs the whole flow on fakes. Every path to a bundle (a fetch or a cache read) goes
-- through core.accept, so nothing reaches the content store unchecked. Exports functions only; module-private state resets through
-- ctx.on_leave.
--   F.display_resolve(hash, cb)   cb(bundle) | cb(nil, code, detail); the bundle is also held in the content store (not activated)
--        1. a shipped ruleset's hash (generated/content.lua `display`): the boot copy, no I/O
--        2. the cache file <save>/srv-cache/display/<hash>.json, re-verified on every read (sha256, decode, validate); a corrupt file
--           is deleted and the bundle fetched again
--        3. GET login_url/content/display?h=<hash> (async; a 3xx is a failure, the body is capped, sha256 must match the hash the
--           server advertised on the game socket), then tmp write + rename into the cache
--   F.display_cleanup(offered)    at login: delete cached bundles whose hash is not offered, and orphaned <hash>.tmp files
-- sha256 and json decode are injected and pcall-wrapped here: the core assumes they are total, and a deeply nested `[[[[` body that
-- matches its hash overflows the decoder before the core's depth cap is ever reached.
-- Not wired into boot or activation (L9, L10): this file exports functions only.
--
return function(S, F, ctx)
	local Core = ctx.load_lib("lib/display_bundle_core.lua")
	local UpdaterCore = ctx.load_lib("lib/updater_core.lua") -- sha256, loaded once like Core
	local log = ctx.log
	local M = {}

	local DIR = "srv-cache/display/"

	-- the real effects (love.filesystem: the save folder, never the mod folder); the spec replaces M.hook_point with fakes
	M.hook_point = {
		read = function(path) return love.filesystem.read(path) end, -- nil when absent
		write = function(path, bytes) return love.filesystem.write(path, bytes) == true end,
		remove = function(path) return love.filesystem.remove(path) == true end,
		-- love.filesystem has no rename: copy then remove. Not atomic, which is fine: a torn file fails its re-verify on read.
		rename = function(from, to)
			local bytes = love.filesystem.read(from)
			if bytes == nil or love.filesystem.write(to, bytes) ~= true then return false end
			love.filesystem.remove(from)
			return true
		end,
		list = function(dir) return love.filesystem.getDirectoryItems(dir) or {} end,
		mkdir = function(dir) return love.filesystem.createDirectory(dir) == true end,
		-- one GET: cb(status, body); async through SMODS.https (a thread), so the game never freezes. The curl backend does not follow
		-- redirects (lib/updater.lua says the same); a 3xx reaches the core as a status and fails there.
		get = function(url, cb)
			local h = ctx.https
			if not (h and type(h.asyncRequest) == "function") then return cb(0, "https unavailable") end
			local ok, err = pcall(h.asyncRequest, url, { method = "GET" }, function(code, body) cb(code, body) end)
			if not ok then cb(0, tostring(err)) end
		end,
		sha256 = function(s) return UpdaterCore.sha256(s) end,
		decode = function(s) return ctx.json.decode(s) end,
		base_url = function()
			local addr = ctx.serveraddr
			return addr.login_url(addr.resolve(F.cfg()))
		end,
	}

	-- module-private (reset on leave): validated bundles handed to the store this session, and fetches in flight (hash -> callbacks)
	local ready, pending = {}, {}

	local function store() return ctx.content end

	-- Total wrappers over the injected functions: any error becomes "no answer", which the core reports as a plain rejection code.
	local function safe_sha(s)
		local ok, v = pcall(M.hook_point.sha256, s)
		return ok and v or nil
	end
	local function safe_decode(s)
		local ok, v = pcall(M.hook_point.decode, s)
		return ok and v or nil
	end

	local function accept(status, body, hash) return Core.accept(status, body, hash, safe_sha, safe_decode) end

	-- hash -> true for every shipped ruleset's display hash (the boot copy's `display` table)
	local function shipped(hash)
		local boot = store().boot()
		local d = type(boot) == "table" and boot.display or nil
		if type(d) ~= "table" then return false end
		for _, h in pairs(d) do
			if h == hash then return true end
		end
		return false
	end

	local function finish(hash, bundle, code, detail)
		local waiters = pending[hash] or {}
		pending[hash] = nil
		if bundle then ready[hash] = bundle; store().add(hash, bundle) end
		for _, cb in ipairs(waiters) do cb(bundle, code, detail) end
	end

	local function fetch(hash)
		local hook_point = M.hook_point
		local base_ok, base = pcall(hook_point.base_url)
		local url, why = nil, "bad_base"
		if base_ok then url, why = Core.url_for(base, hash) end
		if not url then return finish(hash, nil, why) end
		hook_point.get(url, function(status, body)
			local bundle, code, detail = accept(status, body, hash)
			if not bundle then
				log.info("[DISPLAY] fetch " .. hash:sub(1, 12) .. " rejected: " .. tostring(code) .. " " .. tostring(detail))
				return finish(hash, nil, code, detail)
			end
			-- tmp first, then rename: a crash in between leaves a *.tmp the next login sweeps, never a half-written <hash>.json
			hook_point.mkdir(DIR)
			local tmp, final = DIR .. Core.tmp_name(hash), DIR .. Core.cache_name(hash)
			if not (hook_point.write(tmp, body) and hook_point.rename(tmp, final)) then
				hook_point.remove(tmp)
				log.info("[DISPLAY] cache write failed for " .. hash:sub(1, 12) .. " (held in memory only)")
			end
			finish(hash, bundle)
		end)
	end

	function F.display_resolve(hash, cb)
		if not Core.is_hash(hash) then return cb(nil, "bad_hash") end
		if shipped(hash) then
			local boot = store().boot()
			store().add(hash, boot)
			return cb(boot)
		end
		if ready[hash] then return cb(ready[hash]) end
		if pending[hash] then
			pending[hash][#pending[hash] + 1] = cb
			return
		end
		pending[hash] = { cb }
		local path = DIR .. Core.cache_name(hash)
		local body = M.hook_point.read(path)
		if body ~= nil then
			local bundle = accept(200, body, hash)
			if bundle then return finish(hash, bundle) end
			log.info("[DISPLAY] cached " .. hash:sub(1, 12) .. " failed its re-verify: deleted, fetching again")
			M.hook_point.remove(path)
		end
		fetch(hash)
	end

	-- At login: the cached bundles the offers no longer name go, and so does every orphaned <hash>.tmp (a crash between write and rename)
	-- except the tmp of a fetch still in flight. Only names that are exactly <hash>.json / <name>.tmp (no path) are ever deleted.
	function F.display_cleanup(offered)
		local hook_point = M.hook_point
		local ok, names = pcall(hook_point.list, DIR)
		if not ok or type(names) ~= "table" then return end
		local cached, tmps = {}, {}
		for _, name in ipairs(names) do
			if type(name) == "string" then
				local h = name:match("^(%x+)%.json$")
				if h and Core.is_hash(h) then cached[#cached + 1] = h end
				local base = name:match("^(%x+)%.tmp$")
				if base and Core.is_hash(base) then tmps[#tmps + 1] = { name = name, hash = base } end
			end
		end
		for _, h in ipairs(Core.stale_hashes(cached, offered)) do
			hook_point.remove(DIR .. Core.cache_name(h))
			ready[h] = nil
		end
		for _, t in ipairs(tmps) do
			if not pending[t.hash] then hook_point.remove(DIR .. t.name) end
		end
	end

	ctx.on_leave(function()
		ready = {} -- pending stays: an in-flight fetch must still call its waiters back
	end)

	return M
end
