-- The self-updater: once per game start at the main menu it checks for a newer release, downloads and verifies it, swaps it in and restarts.
-- With auto_update off (the default) it downloads nothing and only says that a newer release is out. The decisions are in
-- lib/updater_core.lua. A developer install never asks.
--
-- Technical notes:
-- The self-updater's shell. Once per game start, at the main menu with no server connection, it asks the release for latest.json; a newer
-- release build is downloaded, checked against the manifest's size and sha256, staged next to every file it replaces, swapped in, and the
-- game restarts into it (ctx.mod_env.restart). Every decision is lib/updater_core.lua's; this file only does the effects, all of them
-- through one hook point table (M.hook_point) so the spec runs the whole flow on fakes. Switch: config auto_update (default false; mod managers update). A dev
-- install (the repo junction, a .git / DEV marker, a json without a "+build"), a test run and a non-ASCII path never ask. Nothing is
-- written before the zip is verified; a failed stage removes what it staged; a failed swap puts back what it moved.
return function(S, F, ctx)
	local Core = ctx.load_lib("lib/updater_core.lua")
	local log = ctx.log
	local M = { state = "idle", why = nil }

	local env = ctx.mod_env or {} -- the bootstrap hands over the mod folder, nativefs and the restart
	local function mod_path()
		local p = env.path and env.path()
		if type(p) ~= "string" then return nil end
		p = p:gsub("\\", "/")
		return (p:sub(-1) == "/") and p or (p .. "/")
	end

	local function nfs() return env.nfs and env.nfs() end

	-- the real effects; the spec replaces M.hook_point with fakes
	local function walk(fs, dir, rel, out)
		for _, name in ipairs(fs.getDirectoryItems(dir) or {}) do
			local path, r = dir .. "/" .. name, (rel == "" and name or (rel .. "/" .. name))
			local info = fs.getInfo(path)
			if info and info.type == "directory" then walk(fs, path, r, out)
			elseif info and info.type == "file" then out[#out + 1] = r end
		end
		return out
	end
	M.hook_point = {
		test_mode = function() return rawget(_G, "SLATRO_TEST") ~= nil end,
		enabled = function() local ok, c = pcall(F.cfg); return ok and type(c) == "table" and c.auto_update == true end, -- off unless the config turns it on
		mod_path = mod_path,
		exists = function(path) -- a folder (.git) needs nativefs; a file is also seen without it (os.rename never overwrites on Windows)
			local fs = nfs()
			if fs and fs.getInfo(path) ~= nil then return true end
			local fh = io.open(path, "rb"); if fh then fh:close(); return true end
			return false
		end,
		read = function(path) local fh = io.open(path, "rb"); if not fh then return nil end; local s = fh:read("*a"); fh:close(); return s end,
		write = function(path, bytes)
			local fh = io.open(path, "wb"); if not fh then return false end
			local ok = fh:write(bytes); fh:close(); return ok ~= nil
		end,
		mkdir = function(path) local fs = nfs(); return fs ~= nil and fs.createDirectory(path) end,
		rename = function(a, b) return os.rename(a, b) == true end,
		remove = function(path) return os.remove(path) == true end,
		list = function(dir) local fs = nfs(); if not fs then return {} end; return walk(fs, dir:gsub("/$", ""), "", {}) end,
		-- the verified zip's files below Serverlatro/, as { [rel] = bytes }: written to the save folder and mounted (LOVE reads zips)
		unzip = function(bytes)
			local name, at = "srv-update.zip", "srv_update"
			if not love.filesystem.write(name, bytes) then return nil, "cannot write the zip to the save folder" end
			if not love.filesystem.mount(name, at) then love.filesystem.remove(name); return nil, "cannot open the zip" end
			local files, bad = {}, nil
			local function rec(dir, entry)
				for _, n in ipairs(love.filesystem.getDirectoryItems(dir)) do
					local p, e = dir .. "/" .. n, entry .. n
					local info = love.filesystem.getInfo(p)
					if info and info.type == "directory" then rec(p, e .. "/")
					elseif info then
						local rel = Core.rel_path(e)
						if rel then files[rel] = love.filesystem.read(p) else bad = e end
					end
				end
			end
			rec(at .. "/Serverlatro", Core.ROOT)
			love.filesystem.unmount(name); love.filesystem.remove(name)
			if bad then return nil, "unsafe path in the zip: " .. bad end
			if next(files) == nil then return nil, "the zip has no Serverlatro folder" end
			return files
		end,
		-- one GET: cb(status, body, headers); async through SMODS.https (a thread), so the menu never freezes
		get = function(url, cb)
			local h = ctx.https
			if not (h and type(h.asyncRequest) == "function") then return cb(0, "https unavailable", {}) end
			local ok, err = pcall(h.asyncRequest, url, { method = "GET" }, function(code, body, headers) cb(code, body, headers or {}) end)
			if not ok then cb(0, tostring(err), {}) end
		end,
		at_menu = function() return G and G.STATES and G.STATE == G.STATES.MENU and S.CONN == nil end,
		restart = function() if env.restart then env.restart() end end,
		now = function() return love.timer.getTime() end,
	}

	-- What the player sees: one live line under the top-right "Serverlatro" badge (lib/ui_comp_install.lua reads BB.update_notice.text
	-- through a ref_table text node, so a change here shows on the next frame). Empty = nothing to say.
	M.notice = { text = "" }
	if rawget(_G, "BB") then BB.update_notice = M.notice end
	local RESTART_DELAY = 2.5 -- seconds the "Updated to ..., restarting" line stays up before the restart
	local MARKER = "just_updated.txt" -- written next to the files on install; read (and removed) by the next start
	local function set_state(state, version)
		M.state = state
		M.notice.text = Core.status_text(state, version) or (M.just_updated and Core.status_text("updated", M.just_updated)) or ""
	end

	local function finish(state, why, version)
		set_state(state, version)
		M.why = why
		log.info("[UPDATE] " .. state .. ": " .. tostring(why))
	end

	-- GET with redirects followed by hand (the curl backend does not follow them); every hop must be an allowed https host
	local function fetch(url, cb, hops)
		hops = hops or 0
		if not Core.url_ok(url) then return cb(nil, "refused url " .. tostring(url)) end
		M.hook_point.get(url, function(status, body, headers)
			local nxt = Core.redirect(status, headers)
			if nxt then
				if hops >= 4 then return cb(nil, "too many redirects") end
				return fetch(nxt, cb, hops + 1)
			end
			if status ~= 200 then return cb(nil, "HTTP " .. tostring(status) .. " " .. tostring(url)) end
			cb(body)
		end)
	end

	local function dirname(rel) return rel:match("^(.*)/[^/]+$") end

	-- stage every write as <file>.bbnew, then swap: <file> -> <file>.bbold, <file>.bbnew -> <file>; a failure undoes what it did
	local function install(root, files, install_plan)
		local hook_point, staged = M.hook_point, {}
		local function unstage() for _, rel in ipairs(staged) do hook_point.remove(root .. rel .. ".bbnew") end end
		for _, rel in ipairs(install_plan.writes) do
			local d = dirname(rel)
			if d then hook_point.mkdir(root .. d) end
			if not hook_point.write(root .. rel .. ".bbnew", files[rel]) or hook_point.read(root .. rel .. ".bbnew") ~= files[rel] then
				staged[#staged + 1] = rel; unstage(); return false, "cannot stage " .. rel
			end
			staged[#staged + 1] = rel
		end
		local done = {} -- { rel, had_old }
		local function undo()
			for i = #done, 1, -1 do
				local rel, had = done[i][1], done[i][2]
				if had then hook_point.remove(root .. rel); hook_point.rename(root .. rel .. ".bbold", root .. rel) else hook_point.remove(root .. rel) end
			end
			unstage()
		end
		for _, rel in ipairs(install_plan.writes) do
			local path, had = root .. rel, hook_point.exists(root .. rel)
			if had then
				hook_point.remove(path .. ".bbold")
				if not hook_point.rename(path, path .. ".bbold") then undo(); return false, "cannot move aside " .. rel end
			end
			if not hook_point.rename(path .. ".bbnew", path) then
				if had then hook_point.rename(path .. ".bbold", path) end
				undo(); return false, "cannot swap in " .. rel
			end
			done[#done + 1] = { rel, had }
		end
		for _, rel in ipairs(install_plan.removes) do
			hook_point.remove(root .. rel .. ".bbold"); hook_point.rename(root .. rel, root .. rel .. ".bbold")
		end
		return true
	end

	-- the leftovers of the last update (.bbold: the replaced files; .bbnew: a stage that never swapped)
	local function sweep(root)
		for _, rel in ipairs(M.hook_point.list(root)) do
			if rel:match("%.bbold$") or rel:match("%.bbnew$") then M.hook_point.remove(root .. rel) end
		end
	end

	local function installed_version(root)
		local s = M.hook_point.read(root .. "serverlatro.json")
		return s and s:match('"version"%s*:%s*"([^"]*)"') or nil
	end

	function M.start()
		local hook_point = M.hook_point
		local root = hook_point.mod_path()
		local o = { enabled = hook_point.enabled(), test_mode = hook_point.test_mode(), mod_path = root }
		if root then
			o.dev_marker = hook_point.exists(root .. ".git") or hook_point.exists(root .. "DEV")
			o.installed = installed_version(root)
		end
		if root and hook_point.exists(root .. MARKER) then -- the previous start installed an update: say so for this session
			local v = hook_point.read(root .. MARKER)
			hook_point.remove(root .. MARKER)
			M.just_updated = v
			M.notice.text = Core.status_text("updated", v)
		end
		local why = Core.ineligible(o)
		if why then return finish("skip", why) end
		pcall(sweep, root)
		set_state(o.enabled and "checking" or "looking") -- "looking" only ends in a line of text, so the login does not wait for it
		fetch(Core.MANIFEST_URL, function(body, err)
			if not body then return finish("error", err) end
			local man, merr = Core.parse_manifest(body)
			if not man then return finish("error", merr) end
			o.manifest = man
			local verdict, v = Core.decide(o)
			if verdict == "tell" then return finish("outdated", "auto_update is off; the newest release is " .. v, v) end
			if verdict ~= "update" then return finish("skip", v) end
			set_state("downloading", man.version)
			log.info("[UPDATE] " .. tostring(o.installed) .. " -> " .. man.version .. ": downloading")
			fetch(Core.ZIP_URL, function(zip, zerr)
				if not zip then return finish("error", zerr) end
				if #zip ~= man.size then return finish("error", "zip size " .. #zip .. ", manifest " .. man.size) end
				if Core.sha256(zip) ~= man.sha256 then return finish("error", "zip sha256 does not match the manifest") end
				local files, uerr = hook_point.unzip(zip)
				if not files then return finish("error", uerr) end
				if Core.zip_version(files) ~= man.version then return finish("error", "the zip is " .. tostring(Core.zip_version(files)) .. ", the manifest " .. man.version) end
				local old = {}
				for _, rel in ipairs(hook_point.list(root)) do old[rel] = hook_point.read(root .. rel) end
				local install_plan = Core.install_plan(files, old)
				local ok, ierr = install(root, files, install_plan)
				if not ok then return finish("error", ierr) end
				hook_point.write(root .. MARKER, man.version)
				finish("installed", man.version .. " (" .. #install_plan.writes .. " files written, " .. #install_plan.removes .. " removed)", man.version)
				-- the new files run from the next start; restart into them (after the notice has been up a moment) only while nothing is in progress
				if hook_point.at_menu() then
					set_state("restarting", man.version)
					M.restart_at = hook_point.now() + RESTART_DELAY
				end
			end)
		end)
	end

	-- The check has not cleaned up yet (it has not run, or it is asking / downloading / about to restart). lib/resume.lua's login-only
	-- connect waits on this: the restart above only happens while no line is open.
	local PENDING = { idle = true, starting = true, checking = true, downloading = true, restarting = true }
	function F.update_pending() return PENDING[M.state] == true end

	-- the frame hook: once per game start, when the main menu is up and no server connection is open
	function M.tick(done)
		if M.state == "restarting" and M.restart_at and M.hook_point.now() >= M.restart_at then
			M.restart_at = nil
			if M.hook_point.at_menu() then M.hook_point.restart()
			else M.state = "installed"; M.notice.text = Core.status_text("installed") end -- a run started meanwhile: the new files wait for the next start
			return
		end
		if M.state ~= "idle" or not done then return end
		if not M.hook_point.at_menu() then return end
		M.state = "starting"
		local ok, err = pcall(M.start)
		if not ok then finish("error", err) end
	end

	return M
end
