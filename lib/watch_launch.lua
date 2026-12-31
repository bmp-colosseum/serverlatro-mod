-- The second window of a replay: what to launch (a pure plan), the thin Windows calls that do it, and the decisions of the window that
-- is launched. A plain chunk: nothing at chunk scope but locals and the return; the ffi is only touched inside functions.
--
-- Technical notes:
-- WHY A SECOND WINDOW IS ITS OWN PROCESS. Two Balatro windows cannot share one Lua state; the shared clock lives on the server (one WatchRoom,
-- both seats attach to it), so the second window only needs its own seat ticket and its own watch line.
--
-- THE TICKET travels in the child's ENVIRONMENT only (SRVLATRO_WATCH_TICKET): never on the command line (any process can read that),
-- never in a file, never in the log (M.describe() redacts it; the plan keeps it in one named field). The child reads it once at boot
-- (M.boot) and clears it (M.clear_env). The environment block of the child is built here, so the launching window's own environment is
-- never touched.
--
-- THE VIEWER'S FOLDERS (Windows plan, all under <the player's Roaming>/BalatroViewer, beside the real Balatro folder, never inside it):
--   Balatro/                 the viewer's own save folder (APPDATA points at its parent): COPIES of settings.jkr (made windowed) and of
--                            each profile's profile.jkr + meta.jkr, so it looks the same. The real ones are only READ. save.jkr (a saved
--                            run) is not copied. config/<mod id>.jkr (Steamodded reads config/<id>.jkr; the id is "serverlatro") is a short
--                            file written at every launch: the server address and nothing of a login.
--   Balatro/Mods/<mod>       one directory JUNCTION (no admin rights needed) per mod the viewer needs, and ONLY those: Steamodded, this mod and
--                            what this mod declares it depends on. Not every installed mod: which mods are disabled is kept in the REAL
--                            Mods/lovely/blacklist.txt, which the viewer does not share, so a linked disabled mod would load in the viewer, and
--                            a disabled mod this one conflicts with (BMP) makes Steamodded disable this mod and restart. A mod that is a zip or
--                            is not found refuses the launch in plain words. Links the plan no longer lists are removed (rmdir, never
--                            recursive); a link whose recorded target differs is made again; every link must open a known file of its mod.
--   Balatro/Mods/lovely      the viewer's OWN real folder. Why not --mod-dir of the real Mods: lovely rewrites its dump/ and log/ folders
--                            at every start, and the mod truncates its log files at load; two windows would fight over both.
--   logs/                    the viewer's own mod log (SLATRO_LOG_DIR through the boot seam).
--   links.txt                what each link points at (name TAB target), the record the relink decision reads.
-- Junctions are only ever removed with `rmdir` (never recursive), which removes the link and not the target. The paths given to cmd.exe are
-- always quoted and `%` / `"` anywhere in them refuses the launch (cmd.exe expands %NAME% inside quotes).
--
-- THE LIFETIME. The first window holds a Windows job object (kill on close) and the second window runs inside it: however the first window
-- ends (EXIT, a crash, a kill, an in-process restart, which closes the handle when its Lua state is finalised) the second one is ended by the
-- system. Jobs nest on Windows 8 and later, so this also works when the first window is already inside one (Steam's). Only when a job cannot be
-- made or joined does the launch fall back to telling the viewer its launcher's pid and creation time: the viewer then closes when that
-- process is gone ("no such process" counts as gone; a reused pid is not the launcher).
--
-- macOS (M.mac_system): the same plan with symlinks. LOVE's save folder follows $HOME there, so the viewer's HOME is its root; Steam's own folder is
-- linked into that home, because Balatro quits at once when Steam does not answer. Lovely is injected the way its run script does it
-- (DYLD_INSERT_LIBRARIES, exported inside a shell: the system strips it on the way into one). There are no job objects: the viewer closes when
-- its parent process is no longer the window that started it. A viewer that finds itself on any other save folder than the planned one quits at
-- once (v.wrong_save). Every other OS is hidden. M.os_supported is the one door.

local function build()
	local M = {}

	M.LINGER_S = 5 -- the viewer shows why it ended this long before it closes
	M.ATTACH_WAIT_S = 25 -- a viewer whose attach never answers gives up after this long
	M.MOD_ID = "serverlatro" -- this mod's id (serverlatro.json): Steamodded reads and writes config/<id>.jkr
	M.TICKET_VAR = "SRVLATRO_WATCH_TICKET"
	M.SEATS = { HOST = "GUEST", GUEST = "HOST" }

	-- ---- small helpers --------------------------------------------------------------------------------------------------------------------
	local function fwd(p) return (tostring(p):gsub("\\", "/"):gsub("/+$", "")) end
	local function winpath(p) return (tostring(p):gsub("/", "\\")) end
	local function join(...) return (table.concat({ ... }, "/"):gsub("//+", "/")) end
	local function dirname(p) return fwd(p):match("^(.*)/[^/]+$") end
	local function lower(s) return tostring(s):lower() end

	function M.os_supported(os_name)
		if os_name == "Windows" then return true end
		return os_name == "OS X"
	end

	function M.other_seat(seat) return M.SEATS[seat] end

	-- The ticket of the seat the second window watches: the other one of the first window's.
	function M.ticket_for_second(tickets, first_seat)
		local other = M.other_seat(first_seat)
		if not other or type(tickets) ~= "table" then return nil end
		local t = tickets[other]
		if type(t) == "string" and t ~= "" then return t, other end
		return nil
	end

	-- ---- plain words for what went wrong ----------------------------------------------------------------------------------------------------
	M.FAIL = {
		os = "A second window is not available on this system yet.",
		ticket = "The replay link has run out. Pick the game again.",
		exe = "The game's program file was not found, so no second window can start.",
		save = "The game's save folder was not found, so no second window can start.",
		mods = "The second window needs Steamodded and Serverlatro as plain folders.",
		path = "A folder on the way to the game's mods holds a percent sign or a quote, so the second window cannot be set up.",
		prepare = "The second window's folder could not be set up",
		link = "The second window could not link the installed mods",
		spawn = "The second window would not start",
		open = "The second window is already open.",
		nowatch = "Open a replay first.",
		ffi = "This game cannot start a second window (no system calls)",
	}
	function M.failure_text(reason, detail)
		local t = M.FAIL[reason] or "The second window could not be opened"
		if type(detail) == "string" and detail ~= "" then
			detail = detail:gsub("[^\32-\126]", "?")
			if #detail > 80 then detail = detail:sub(1, 80) end
			return t .. " (" .. detail .. ")."
		end
		if t:sub(-1) ~= "." then t = t .. "." end
		return t
	end

	-- ---- a table as Lua text (settings and the short config) --------------------------------------------------------------------------------
	local function lit(v)
		local t = type(v)
		if t == "number" then
			if v ~= v or v == math.huge or v == -math.huge then return nil end
			return string.format("%.17g", v)
		elseif t == "boolean" then return tostring(v)
		elseif t == "string" then return (string.format("%q", v):gsub("\\\n", "\\n")) end
		return nil
	end
	function M.serialize(v, depth)
		depth = depth or 0
		if type(v) ~= "table" then return lit(v) or "nil" end
		if depth > 12 then return "nil" end
		local keys = {}
		for k in pairs(v) do if type(k) == "string" or type(k) == "number" then keys[#keys + 1] = k end end
		table.sort(keys, function(a, b)
			if type(a) == type(b) then return a < b end
			return type(a) == "number"
		end)
		local out = {}
		for _, k in ipairs(keys) do
			local val = v[k]
			local s = type(val) == "table" and M.serialize(val, depth + 1) or lit(val)
			if s then out[#out + 1] = "[" .. lit(k) .. "]=" .. s end
		end
		return "{" .. table.concat(out, ",") .. "}"
	end

	-- The viewer's settings: the player's, made windowed. `text` is the settings file as the game reads it (plain Lua beginning with "return",
	-- after the caller has inflated it); anything unreadable gives the plain windowed defaults instead.
	M.FALLBACK_SETTINGS = { WINDOW = { screenmode = "Windowed", vsync = 1, selected_display = 1, display_names = { "[NONE]" },
		DISPLAYS = { { name = "[NONE]", screen_res = { w = 1000, h = 650 } } } } }
	function M.viewer_settings(text, loader)
		local t = nil
		if type(text) == "string" and text:sub(1, 6) == "return" then
			local load_fn = loader or loadstring or load
			local f = load_fn(text)
			if f then
				if setfenv then pcall(setfenv, f, {}) end
				local ok, v = pcall(f)
				if ok and type(v) == "table" then t = v end
			end
		end
		if not t then return "return " .. M.serialize(M.FALLBACK_SETTINGS) end
		if type(t.WINDOW) ~= "table" then t.WINDOW = M.FALLBACK_SETTINGS.WINDOW end
		t.WINDOW.screenmode = "Windowed"
		return "return " .. M.serialize(t)
	end

	-- The viewer's mod config: the server address (so the ticket meets the server it came from) and the switches a viewer needs off. No
	-- username, token, login name or resume marker is ever carried over.
	M.CONFIG_KEEP = { "host", "http_port", "tcp_port", "game_port", "https_port", "https", "tls", "tls_ca_file", "blind_col" }
	function M.viewer_config_text(conf)
		local out = {}
		if type(conf) == "table" then
			for _, k in ipairs(M.CONFIG_KEEP) do
				local v = conf[k]
				if type(v) == "string" or type(v) == "number" or type(v) == "boolean" then out[k] = v end
			end
		end
		out.auto_connect, out.auto_update, out.send_log, out.overlay_consent, out.show_problems = false, false, false, false, false
		out.username = ""
		return "return " .. M.serialize(out)
	end

	-- ---- where the second window opens --------------------------------------------------------------------------------------------------------
	-- Right of the first window when there is room on its screen, else shifted down and right by a title bar. win = { x, y, w, h }, desk = { w, h }.
	function M.window_pos(win, desk)
		if type(win) ~= "table" or type(desk) ~= "table" then return nil end
		local x, y, w, h, dw, dh = tonumber(win.x), tonumber(win.y), tonumber(win.w), tonumber(win.h), tonumber(desk.w), tonumber(desk.h)
		if not (x and y and w and h and dw and dh) then return nil end
		if x + w + w <= dw then return string.format("%d,%d", x + w, y) end
		local nx, ny = x + 40, y + 40
		if nx + w > dw then nx = math.max(0, dw - w) end
		if ny + h > dh then ny = math.max(0, dh - h) end
		return string.format("%d,%d", nx, ny)
	end

	-- ---- the command line ----------------------------------------------------------------------------------------------------------------------
	local function quote_arg(a)
		a = tostring(a)
		if a ~= "" and not a:find('[ \t"]') then return a end
		local s = a:gsub('(\\*)"', '%1%1\\"')
		s = s:gsub("(\\+)$", "%1%1")
		return '"' .. s .. '"'
	end
	function M.cmdline(exe, args)
		local parts = { quote_arg(exe) }
		for _, a in ipairs(args or {}) do parts[#parts + 1] = quote_arg(a) end
		return table.concat(parts, " ")
	end

	-- The viewer's folders for a given real save folder (the one LOVE reports for the launching window).
	function M.layout(save_dir, os_name)
		local save = fwd(save_dir or "")
		local parent = dirname(save)
		if not parent or parent == "" then return nil end
		local root = join(parent, "BalatroViewer")
		local vsave = os_name == "OS X" and join(root, "Library/Application Support/Balatro") or join(root, "Balatro")
		return { root = root, save = vsave, mods = join(vsave, "Mods"), logs = join(root, "logs") }
	end

	-- The mods the viewer needs, from Steamodded's table of loaded mods (id -> { path, name, main_file, dependencies, meta, lovely_only }):
	-- Steamodded, this mod, and each dependency this mod declares (either shape Steamodded keeps: a list of { id } or a list of alternatives
	-- lists). Lovely itself and meta entries are not mod folders. is_dir(path) says whether a path is a real folder (a zip is not).
	function M.needed_mods(mods, self_id, is_dir)
		mods = type(mods) == "table" and mods or {}
		local out, seen = {}, {}
		local function entry(role, id, check)
			local m = mods[id]
			local e = { role = role, id = type(m) == "table" and m.name or id, check = check }
			local p = type(m) == "table" and type(m.path) == "string" and fwd(m.path) or nil
			if p and p ~= "" then
				e.path = p
				if not is_dir(p) then e.zip = true end
			end
			out[#out + 1] = e
			seen[id] = true
		end
		entry("smods", "Steamodded", "manifest.json")
		local me = mods[self_id]
		entry("self", self_id, type(me) == "table" and me.main_file or nil)
		local deps = type(me) == "table" and type(me.dependencies) == "table" and me.dependencies or {}
		for _, d in ipairs(deps) do
			local id = nil
			if type(d) == "table" and type(d.id) == "string" then id = d.id
			elseif type(d) == "table" then
				for _, alt in ipairs(d) do
					if type(alt) == "table" and type(alt.id) == "string" and type(mods[alt.id]) == "table" then id = alt.id; break end
				end
			end
			local m = id and mods[id]
			if id and not seen[id] and type(m) == "table" and not m.meta and not m.lovely_only and type(m.path) == "string" then entry("dep", id, nil) end
		end
		-- every other mod this window runs, so both windows look and play alike. Never a reason to refuse: one that cannot be linked is left out.
		-- Its folder is the one directly under the mods folder (a mod may sit a level deeper; the loader and Lovely both start from there).
		local root = type(mods.Steamodded) == "table" and type(mods.Steamodded.path) == "string" and dirname(mods.Steamodded.path) or nil
		local ids = {}
		for id, m in pairs(mods) do
			if type(id) == "string" and not seen[id] and type(m) == "table" and type(m.path) == "string" and not m.meta and not m.disabled
				and (m.can_load ~= false or m.lovely) then ids[#ids + 1] = id end
		end
		table.sort(ids)
		for _, id in ipairs(ids) do
			local p = fwd(mods[id].path)
			local top = root and p:sub(1, #root + 1) == root .. "/" and p:sub(#root + 2):match("^[^/]+") or nil
			if top then p = root .. "/" .. top end
			out[#out + 1] = { role = "extra", id = id, path = p, zip = not is_dir(p) or nil }
		end
		return out
	end

	-- ---- the plan -----------------------------------------------------------------------------------------------------------------------------
	-- o = { os, exe, game_dir, save_dir (the first window's), mod_id (this mod's id: the config file is config/<mod_id>.jkr),
	--       needed = { { role = "smods" | "self" | "dep", id (for the words), path (the mod's folder), zip = bool, check (a file that must open
	--       through the link) }... }, viewer_entries = { name... } (what the viewer's Mods folder holds now), conf (the mod config table),
	--       ticket, seat, parent_pid + parent_start (only when no job object could be used: the viewer then watches its launcher),
	--       window = { x, y, w, h }, desktop = { w, h } }
	-- Returns the plan, or nil + a M.FAIL key + a detail. Pure: no file is touched here.
	-- Why `%` and `"` are refused in any path: the junctions are made by cmd.exe, which expands %NAME% even inside quotes and cannot quote a
	-- quote. Every other special character (& , ; = ^ ( ) !) is literal inside the quotes the link commands always put around a path.
	local function bad_path(p) return p:find('[%%"]') ~= nil or p:find("[%z\1-\31]") ~= nil end
	local function basename(p) return fwd(p):match("([^/]+)$") end
	function M.plan(o)
		o = o or {}
		if o.os ~= "Windows" and o.os ~= "OS X" then return nil, "os" end -- the plan knows two systems; M.os_supported (the button) decides which may be used
		if type(o.ticket) ~= "string" or o.ticket == "" or not M.SEATS[o.seat] then return nil, "ticket" end
		if type(o.exe) ~= "string" or o.exe == "" then return nil, "exe" end
		if type(o.save_dir) ~= "string" or o.save_dir == "" then return nil, "save" end
		if type(o.mod_id) ~= "string" or not o.mod_id:match("^[%w_%-]+$") then return nil, "prepare", "mod id" end
		local mac = o.os == "OS X"
		local game_dir = fwd(o.game_dir or (mac and fwd(o.exe):match("^(.*)/[^/]+%.app/Contents/MacOS/[^/]+$")) or dirname(o.exe) or "")
		local save = fwd(o.save_dir)
		local lay = M.layout(save, o.os)
		if not lay then return nil, "save" end
		if bad_path(save) then return nil, "path" end
		local root, vsave, vmods, logs = lay.root, lay.save, lay.mods, lay.logs
		local plan = { os = o.os, root = root, save_dir = vsave, mods_dir = vmods, logs_dir = logs, seat = o.seat, ticket = o.ticket,
			dirs = {}, links = {}, stale = {}, copies = {}, writes = {}, link_record = join(root, "links.txt") }
		for _, d in ipairs({ root, mac and join(root, "Library") or root, dirname(vsave), vsave, join(vsave, "config"), vmods, join(vmods, "lovely"), logs, join(vsave, "1"), join(vsave, "2"), join(vsave, "3") }) do
			plan.dirs[#plan.dirs + 1] = d
		end
		-- the mods the viewer loads: the ones this window runs (a mod the player disabled is disabled through the REAL lovely folder, which the
		-- viewer does not share, so it is not linked at all). Steamodded, this mod and what it needs must be there; the rest are extras.
		local keep, have, record = {}, {}, {}
		local extras, extra_ids = {}, {}
		for _, e in ipairs(o.needed or {}) do
			if e.role == "extra" then extras[#extras + 1] = e else
			local label = tostring(e.id or e.role or "a mod")
			local p = type(e.path) == "string" and fwd(e.path) or ""
			if p == "" then
				if e.role == "dep" then return nil, "mods", label .. " was not found" end
				return nil, "mods", label .. " was not found"
			end
			if e.zip == true or lower(p):find("%.zip$") then return nil, "mods", label .. " is a zip file, not a folder" end
			if bad_path(p) then return nil, "path" end
			local n = basename(p)
			if not n or lower(n) == "lovely" or n:sub(1, 1) == "." then return nil, "mods", label .. " has an unusable folder" end
			if keep[lower(n)] then return nil, "mods", label .. " shares a folder name with another mod" end
			keep[lower(n)] = true
			have[e.role or "dep"] = true
			local l = { link = join(vmods, n), target = p, name = n, check = type(e.check) == "string" and e.check or nil }
			plan.links[#plan.links + 1] = l
			record[#record + 1] = n .. "\t" .. p
			end
		end
		for _, e in ipairs(extras) do
			local p = type(e.path) == "string" and fwd(e.path) or ""
			local n = basename(p)
			if n and not e.zip and not bad_path(p) and lower(n) ~= "lovely" and n:sub(1, 1) ~= "." then
				if not keep[lower(n)] then
					keep[lower(n)] = true
					plan.links[#plan.links + 1] = { link = join(vmods, n), target = p, name = n, optional = true }
					record[#record + 1] = n .. "\t" .. p
				end
				if tostring(e.id):match("^[^/\\:]+$") then extra_ids[#extra_ids + 1] = e.id end
			end
		end
		if not have.smods then return nil, "mods", "Steamodded was not found" end
		if not have.self then return nil, "mods", "Serverlatro was not found" end
		plan.link_text = table.concat(record, "\n")
		for _, n in ipairs(o.viewer_entries or {}) do
			if type(n) == "string" and lower(n) ~= "lovely" and not keep[lower(n)] then plan.stale[#plan.stale + 1] = join(vmods, n) end
		end
		-- the player's own files, READ only: the copies the viewer starts from
		plan.copies[#plan.copies + 1] = { kind = "settings", from = join(save, "settings.jkr"), to = join(vsave, "settings.jkr") }
		for n = 1, 3 do
			for _, f in ipairs({ "profile.jkr", "meta.jkr" }) do
				plan.copies[#plan.copies + 1] = { kind = "raw", from = join(save, tostring(n), f), to = join(vsave, tostring(n), f) }
			end
		end
		for _, id in ipairs(extra_ids) do -- the other mods' own settings
			plan.copies[#plan.copies + 1] = { kind = "mod", from = join(save, "config", id .. ".jkr"), to = join(vsave, "config", id .. ".jkr") }
		end
		-- written at every launch (Steamodded reads config/<mod id>.jkr; a file written under any other name is never read)
		plan.writes[#plan.writes + 1] = { to = join(vsave, "config", o.mod_id .. ".jkr"), text = M.viewer_config_text(o.conf) }
		-- the program and its environment
		-- shown inside the first window (lib/watch_pane.lua): its own window opens off the screen and is hidden
		local pane = type(o.pane) == "string" and o.pane ~= "" and o.pane or nil
		local pos = pane and "20000,20000" or M.window_pos(o.window, o.desktop)
		local env = {
			{ "SRVLATRO_VIEWER", "1" },
			{ "SRVLATRO_VIEWER_LOG", mac and logs or winpath(logs) },
			{ "SRVLATRO_WATCH_SEAT", o.seat },
			{ M.TICKET_VAR, o.ticket },
			{ "SLATRO_LOG_LEVEL", "info" },
		}
		if type(o.parent_pid) == "number" then
			env[#env + 1] = { "SRVLATRO_VIEWER_PARENT", string.format("%d", o.parent_pid) }
			if type(o.parent_start) == "string" and o.parent_start:match("^%d+$") then env[#env + 1] = { "SRVLATRO_VIEWER_PARENT_START", o.parent_start } end
		end
		if pos then env[#env + 1] = { "SDL_VIDEO_WINDOW_POS", pos } end
		if pane then
			env[#env + 1] = { "SRVLATRO_VIEWER_PANE", pane }
			env[#env + 1] = { "SDL_MAC_BACKGROUND_APP", "1" } -- it never takes the keyboard from the first window
		end
		plan.unset_prefixes = { "SRVLATRO_AUTOPILOT" } -- the first window's capture autopilot must never drive the viewer
		if mac then
			plan.exe = fwd(o.exe)
			plan.cwd = game_dir
			plan.args = {} -- LOVELY_MOD_DIR says it
			-- the library this very game runs with, else the one beside the game (where the installer puts it)
			plan.inject = type(o.inject) == "string" and o.inject:sub(1, 1) == "/" and o.inject or join(game_dir, "liblovely.dylib")
			plan.links[#plan.links + 1] = { link = join(dirname(vsave), "Steam"), target = join(dirname(save), "Steam"), name = "Steam (its own folder)" }
			plan.link_text = plan.link_text .. "\nSteam (its own folder)\t" .. join(dirname(save), "Steam")
			env[#env + 1] = { "SRVLATRO_VIEWER_SAVE", vsave }
			env[#env + 1] = { "HOME", root }
			env[#env + 1] = { "LOVELY_MOD_DIR", vmods }
			plan.link_tool = "symlink"
		else
			plan.exe = winpath(o.exe)
			plan.cwd = winpath(game_dir)
			plan.args = { "--disable-console", "--mod-dir", winpath(vmods) }
			env[#env + 1] = { "APPDATA", winpath(root) }
			env[#env + 1] = { "LOVELY_MOD_DIR", winpath(vmods) }
			plan.link_tool = "junction"
		end
		plan.env = env
		plan.cmdline = M.cmdline(plan.exe, plan.args)
		-- the one hard rule: the ticket is in the environment and nowhere else
		if plan.cmdline:find(o.ticket, 1, true) then return nil, "ticket" end
		for _, a in ipairs(plan.args) do if a:find(o.ticket, 1, true) then return nil, "ticket" end end
		return plan
	end

	-- The same plan for macOS under its own name (the specs call it directly).
	function M.plan_mac(o)
		local c = {}
		for k, v in pairs(o or {}) do c[k] = v end
		c.os = "OS X"
		return M.plan(c)
	end

	-- A plan as log text: the ticket is replaced, the rest is plain. Safe to log.
	function M.describe(plan)
		local env = {}
		for _, kv in ipairs(plan.env or {}) do
			env[#env + 1] = kv[1] .. "=" .. (kv[1] == M.TICKET_VAR and "<ticket>" or kv[2])
		end
		return string.format("second window: %s | root %s | %d mod link(s), %d stale | env %s", plan.cmdline or "?", plan.root or "?", #plan.links, #plan.stale,
			table.concat(env, " "))
	end

	-- The command that links one mod folder (Windows: a directory junction, no admin rights; macOS: a symlink). The Windows paths are ALWAYS
	-- quoted here (argv.raw: run() must not quote them again), so & , ; = ^ ( ) in a user's folder name stay literal for cmd.exe.
	local function q(p) return '"' .. winpath(p) .. '"' end
	function M.link_command(plan, l)
		if plan.link_tool == "symlink" then return { "ln", "-s", l.target, l.link } end
		return { "cmd.exe", "/d", "/c", "mklink", "/J", q(l.link), q(l.target), raw = true }
	end
	function M.unlink_command(plan, path)
		if plan.link_tool == "symlink" then return { "rm", path } end -- a symlink: removes the link only
		return { "cmd.exe", "/d", "/c", "rmdir", q(path), raw = true } -- never /s: a junction goes, a real folder refuses
	end

	-- ---- preparing the folders (injected file system) -----------------------------------------------------------------------------------
	-- fs = { mkdir(path), read(path) -> string|nil, write(path, text) -> bool, is_dir(path) -> bool, run(argv) -> exit code | nil, why,
	--        inflate(bytes) -> text|nil }
	-- Returns true | false, reason key, detail. The player's own files are only read.
	-- The links: what each link pointed at is recorded in plan.link_record (a junction cannot be read back without more ffi than this is
	-- worth); a link whose recorded target differs from the plan's is removed and made again, and every link must open a known file of its
	-- mod before anything is started.
	function M.prepare(plan, fs)
		for _, d in ipairs(plan.dirs) do
			local ok, why = fs.mkdir(d)
			if ok == false then return false, "prepare", tostring(why or d) end
		end
		for _, c in ipairs(plan.copies) do
			local bytes = fs.read(c.from)
			if c.kind == "settings" then
				local text = nil
				if bytes then
					if bytes:sub(1, 6) == "return" then text = bytes
					elseif fs.inflate then text = fs.inflate(bytes) end
				end
				if not fs.write(c.to, M.viewer_settings(text)) then return false, "prepare", "settings" end
			elseif bytes then
				if not fs.write(c.to, bytes) then return false, "prepare", "profile" end
			end
		end
		for _, w in ipairs(plan.writes) do
			if not fs.write(w.to, w.text) then return false, "prepare", "config" end
		end
		local was = {}
		for line in (fs.read(plan.link_record) or ""):gmatch("[^\r\n]+") do
			local n, t = line:match("^(.-)\t(.+)$")
			if n then was[n] = t end
		end
		-- Nothing is known while the links are being changed: a launch that fails half way must not leave a record that is no longer true.
		if not fs.write(plan.link_record, "") then return false, "prepare", "link record" end
		for _, p in ipairs(plan.stale) do fs.run(M.unlink_command(plan, p)) end
		for _, l in ipairs(plan.links) do
			local exists = fs.is_dir(l.link)
			if exists and was[l.name] ~= l.target then -- it points somewhere else (or nobody knows where): take it away, make it again
				fs.run(M.unlink_command(plan, l.link))
				exists = fs.is_dir(l.link)
				if exists and not l.optional then return false, "link", tostring(l.name) .. ": an old link could not be removed" end
			end
			if not exists then
				local code, why = fs.run(M.link_command(plan, l))
				if code ~= 0 and not l.optional then return false, "link", tostring(l.name) .. (why and (": " .. tostring(why)) or "") end
			end
		end
		if not fs.write(plan.link_record, plan.link_text or "") then return false, "prepare", "link record" end
		for _, l in ipairs(plan.links) do
			local opens
			if l.check then opens = fs.read(join(l.link, l.check)) ~= nil else opens = fs.is_dir(l.link) end
			if not opens and not l.optional then return false, "link", tostring(l.name) .. " does not open through its link" end
		end
		return true
	end

	-- ---- the window that was launched ------------------------------------------------------------------------------------------------------
	-- Boot: what the environment says. getenv(name) -> string|nil. { on = false } for an ordinary start. A viewer start with no ticket is
	-- { on = true, bad = reason key }. parent_pid / parent_start only exist when the launcher could not use a job object.
	-- save_dir() = the save folder this process really has: a viewer planned for another one says wrong_save, and the caller quits at once.
	function M.boot(getenv, save_dir)
		if getenv("SRVLATRO_VIEWER") ~= "1" then return { on = false } end
		local t = getenv(M.TICKET_VAR)
		local seat = getenv("SRVLATRO_WATCH_SEAT")
		local v = { on = true, seat = M.SEATS[seat] and seat or nil, log_dir = getenv("SRVLATRO_VIEWER_LOG"), parent_pid = tonumber(getenv("SRVLATRO_VIEWER_PARENT")),
			parent_start = getenv("SRVLATRO_VIEWER_PARENT_START"), pane = getenv("SRVLATRO_VIEWER_PANE") }
		if v.pane == "" then v.pane = nil end
		if type(v.log_dir) ~= "string" or v.log_dir == "" then v.log_dir = nil end
		if type(v.parent_start) ~= "string" or not v.parent_start:match("^%d+$") then v.parent_start = nil end
		if type(t) == "string" and t ~= "" then v.ticket = t else v.bad = "ticket" end
		local planned = getenv("SRVLATRO_VIEWER_SAVE")
		if type(planned) == "string" and planned ~= "" and fwd(planned) ~= fwd(save_dir and save_dir() or "") then v.wrong_save = true end
		return v
	end
	-- The ticket, once: it is gone from the table after the first read.
	function M.take_ticket(v)
		if type(v) ~= "table" then return nil end
		local t = v.ticket
		v.ticket = nil
		return t
	end

	-- One frame of the viewer. st = { now, parent_alive, menu_ready, opened, open_at, attached, ended, ended_at, bad }.
	-- Returns "quit" | "plate" (show why it ended) | "end" (it cannot start: caller marks it ended) | "open" | "close" (attach never answered) | "wait".
	function M.viewer_next(st)
		if st.parent_alive == false then return "quit" end
		if st.ended then
			if st.now - (st.ended_at or st.now) >= M.LINGER_S then return "quit" end
			return "plate"
		end
		if st.bad then return "end" end
		if not st.opened then return st.menu_ready and "open" or "wait" end
		if not st.attached and st.now - (st.open_at or st.now) > M.ATTACH_WAIT_S then return "close" end
		return "wait"
	end

	-- ---- the thin Windows part (ffi, only inside functions) ---------------------------------------------------------------------------------------
	-- Every function is declared under a PRIVATE name (srvw_*) redirected to the real symbol with __asm__, so another mod that declares the same
	-- Windows function differently cannot collide with (or silently replace) these declarations.
	local DECLS = {
		{ "int", "MultiByteToWideChar", "unsigned int cp, unsigned long flags, const char *s, int n, wchar_t *out, int outn" },
		{ "int", "WideCharToMultiByte", "unsigned int cp, unsigned long flags, const wchar_t *s, int n, char *out, int outn, const char *def, int *used" },
		{ "int", "CloseHandle", "void *h" },
		{ "int", "CreateProcessW", "const wchar_t *app, wchar_t *cmd, void *pa, void *ta, int inherit, unsigned long flags, void *env, const wchar_t *cwd, void *si, void *pi" },
		{ "unsigned long", "ResumeThread", "void *h" },
		{ "int", "GetExitCodeProcess", "void *h, unsigned long *code" },
		{ "int", "TerminateProcess", "void *h, unsigned int code" },
		{ "unsigned long", "WaitForSingleObject", "void *h, unsigned long ms" },
		{ "void *", "OpenProcess", "unsigned long access, int inherit, unsigned long pid" },
		{ "void *", "GetCurrentProcess", "void" },
		{ "unsigned long", "GetCurrentProcessId", "void" },
		{ "int", "GetProcessTimes", "void *h, uint64_t *create, uint64_t *exit, uint64_t *kernel, uint64_t *user" },
		{ "unsigned long", "GetModuleFileNameW", "void *m, wchar_t *buf, unsigned long n" },
		{ "wchar_t *", "GetEnvironmentStringsW", "void" },
		{ "int", "FreeEnvironmentStringsW", "wchar_t *p" },
		{ "int", "SetEnvironmentVariableW", "const wchar_t *name, const wchar_t *value" },
		{ "int", "_putenv_s", "const char *name, const char *value" },
		{ "void *", "CreateJobObjectW", "void *attr, const wchar_t *name" },
		{ "int", "SetInformationJobObject", "void *job, int cls, void *info, unsigned long len" },
		{ "unsigned long", "GetLastError", "void" },
		{ "int", "AssignProcessToJobObject", "void *job, void *proc" },
	}
	local declared = false

	-- A system object for the Windows plan. Returns it, or nil + why (not Windows, no ffi).
	function M.windows_system()
		local okf, ffi = pcall(require, "ffi")
		if not okf then return nil, "no ffi" end
		if ffi.os ~= "Windows" or ffi.sizeof("void*") ~= 8 then return nil, "not 64-bit Windows" end
		if not declared then
			for _, d in ipairs(DECLS) do
				pcall(ffi.cdef, string.format('%s srvw_%s(%s) __asm__("%s");', d[1], d[2], d[3], d[2]))
			end
			declared = true
		end
		local C = ffi.C
		local S = {}
		local function w(s)
			local n = C.srvw_MultiByteToWideChar(65001, 0, s, #s, nil, 0)
			local b = ffi.new("wchar_t[?]", n + 1)
			C.srvw_MultiByteToWideChar(65001, 0, s, #s, b, n)
			b[n] = 0
			return b, n
		end
		local function u8(p, n)
			if n <= 0 then return "" end
			local m = C.srvw_WideCharToMultiByte(65001, 0, p, n, nil, 0, nil, nil)
			local o = ffi.new("char[?]", m)
			C.srvw_WideCharToMultiByte(65001, 0, p, n, o, m, nil, nil)
			return ffi.string(o, m)
		end
		function S.getpid() return tonumber(C.srvw_GetCurrentProcessId()) end
		function S.exe_path()
			local b = ffi.new("wchar_t[1024]")
			local n = C.srvw_GetModuleFileNameW(nil, b, 1024)
			if n == 0 then return nil end
			return u8(b, n)
		end
		-- The creation time of a process handle as decimal text (a 64-bit FILETIME does not fit a Lua number exactly): with the pid it names
		-- ONE process, so a pid that was reused later is not mistaken for the original.
		local function start_of(h)
			local t = ffi.new("uint64_t[4]")
			if C.srvw_GetProcessTimes(h, t, t + 1, t + 2, t + 3) == 0 then return nil end
			return (tostring(t[0]):gsub("[^%d]", ""))
		end
		function S.self_start() return start_of(C.srvw_GetCurrentProcess()) end

		-- The environment block of the new process: the caller's, minus every name in `pairs_` and every name with a prefix in `prefixes`, plus
		-- `pairs_`. Returns a wide buffer (kept alive by the caller).
		local function env_block(pairs_, prefixes)
			local blk = C.srvw_GetEnvironmentStringsW()
			if blk == nil then return nil end
			local n = 0
			while not (blk[n] == 0 and blk[n + 1] == 0) do n = n + 1 end
			local text = u8(blk, n)
			C.srvw_FreeEnvironmentStringsW(blk)
			local over = {}
			for _, kv in ipairs(pairs_) do over[kv[1]:upper()] = true end
			local entries = {}
			for e in (text .. "\0"):gmatch("([^%z]*)%z") do
				local name = e:match("^([^=]+)=") or e
				local up = name:upper()
				local drop = over[up]
				for _, pre in ipairs(prefixes or {}) do if up:sub(1, #pre) == pre:upper() then drop = true end end
				if e ~= "" and not drop then entries[#entries + 1] = e end
			end
			for _, kv in ipairs(pairs_) do entries[#entries + 1] = kv[1] .. "=" .. kv[2] end
			table.sort(entries, function(a, b) return a:upper() < b:upper() end)
			local joined = table.concat(entries, "\0") .. "\0\0"
			local buf = ffi.new("wchar_t[?]", #joined + 1)
			local k = C.srvw_MultiByteToWideChar(65001, 0, joined, #joined, buf, #joined)
			buf[k] = 0
			return buf
		end

		-- A job object that kills everything in it when its last handle closes. The handle is held by the first window (and finalised with
		-- its Lua state, so an in-process restart closes it too): however the first window ends (a crash, a kill, EXIT, a restart) the second
		-- one goes with it, with no process left to ask whether the first is still there. Returns { h } | nil + why.
		function S.job_new()
			local h = C.srvw_CreateJobObjectW(nil, nil)
			if h == nil then return nil, "CreateJobObject failed" end
			local info = ffi.new("char[144]") -- JOBOBJECT_EXTENDED_LIMIT_INFORMATION (x64)
			ffi.cast("unsigned long *", info + 16)[0] = 0x2000 -- BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
			if C.srvw_SetInformationJobObject(h, 9, info, 144) == 0 then
				C.srvw_CloseHandle(h)
				return nil, "SetInformationJobObject failed"
			end
			return { h = ffi.gc(h, C.srvw_CloseHandle) }
		end
		function S.job_assign(job, rec)
			if not job or not job.h or not rec or not rec.h then return false end
			return C.srvw_AssignProcessToJobObject(job.h, rec.h) ~= 0
		end
		-- Closing the handle ends every process still in the job.
		function S.job_close(job)
			if not job or not job.h or job.closed then return end
			job.closed = true
			ffi.gc(job.h, nil)
			C.srvw_CloseHandle(job.h)
		end
		-- The handle of this very process (for the specs: nest a job inside another).
		function S.self_record() return { h = C.srvw_GetCurrentProcess() } end

		-- Starts a process with no window of its own. With `job`, it starts suspended, joins the job and only then runs (nothing it starts
		-- can get out first); a refused join kills it again and answers nil + "job". Returns { h, pid } | nil + why.
		function S.spawn(cmdline, cwd, env_pairs, unset_prefixes, job)
			local ok, rec, why = pcall(function()
				local cmd = w(cmdline)
				local si = ffi.new("char[104]")
				ffi.cast("unsigned long *", si)[0] = 104
				local pi = ffi.new("char[24]")
				local blk = nil
				local flags = 0x08000000 -- CREATE_NO_WINDOW
				if job then flags = flags + 0x4 end -- CREATE_SUSPENDED
				if env_pairs then
					blk = env_block(env_pairs, unset_prefixes)
					if not blk then return nil, "environment" end
					flags = flags + 0x400 -- CREATE_UNICODE_ENVIRONMENT
				end
				local cwd_w = cwd and w(cwd) or nil
				local okc = C.srvw_CreateProcessW(nil, cmd, nil, nil, 0, flags, blk, cwd_w, si, pi)
				if okc == 0 then return nil, "CreateProcess failed" end
				local h = ffi.cast("void **", pi)[0]
				local th = ffi.cast("void **", pi + 8)[0]
				local pid = tonumber(ffi.cast("unsigned long *", pi + 16)[0])
				if job then
					if not S.job_assign(job, { h = h }) then
						C.srvw_TerminateProcess(h, 1)
						C.srvw_CloseHandle(th); C.srvw_CloseHandle(h)
						return nil, "job"
					end
					C.srvw_ResumeThread(th)
				end
				C.srvw_CloseHandle(th)
				return { h = h, pid = pid }
			end)
			if not ok then return nil, tostring(rec) end
			return rec, why
		end
		function S.alive(rec)
			if not rec or rec.closed then return false end
			local code = ffi.new("unsigned long[1]")
			if C.srvw_GetExitCodeProcess(rec.h, code) == 0 then return false end
			return code[0] == 259 -- STILL_ACTIVE
		end
		-- The exit code once it has ended (waits up to ms), else nil.
		function S.wait(rec, ms)
			if not rec or rec.closed then return nil end
			if C.srvw_WaitForSingleObject(rec.h, ms or 0) ~= 0 then return nil end
			local code = ffi.new("unsigned long[1]")
			C.srvw_GetExitCodeProcess(rec.h, code)
			return tonumber(code[0])
		end
		function S.kill(rec)
			if not rec or rec.closed then return false end
			rec.closed = true
			C.srvw_TerminateProcess(rec.h, 1)
			C.srvw_CloseHandle(rec.h)
			return true
		end
		function S.release(rec)
			if rec and not rec.closed then rec.closed = true; C.srvw_CloseHandle(rec.h) end
		end
		-- Runs a short command to its end (hidden); returns its exit code | nil + why. argv.raw = the parts are already quoted.
		function S.run(argv, ms)
			local line = argv.raw and table.concat(argv, " ") or M.cmdline(argv[1], { (table.unpack or unpack)(argv, 2) })
			local rec, why = S.spawn(line)
			if not rec then return nil, why end
			local code = S.wait(rec, ms or 8000)
			S.release(rec)
			if code == nil then return nil, "timed out" end
			return code
		end
		-- The launching window, watched from the viewer (only when no job object could be used). SYNCHRONIZE keeps the process object (and so the
		-- pid) alive while we hold it. { gone = true } = no such process (the pid is free) or a different process now owns the pid (its creation
		-- time is not the launcher's); nil = could not tell (never close on a guess).
		function S.parent_open(pid, start)
			if type(pid) ~= "number" then return nil end
			local h = C.srvw_OpenProcess(0x00101000, 0, pid) -- SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION
			if h == nil then
				if C.srvw_GetLastError() == 87 then return { gone = true } end -- ERROR_INVALID_PARAMETER: no such process
				return nil
			end
			local its_start = start and start_of(h) -- nil = could not be read: not a reason to close
			if its_start and its_start ~= start then
				C.srvw_CloseHandle(h)
				return { gone = true }
			end
			return { h = h }
		end
		function S.parent_alive(rec)
			if not rec then return true end
			if rec.gone then return false end
			return C.srvw_WaitForSingleObject(rec.h, 0) == 258 -- WAIT_TIMEOUT: still running
		end
		-- Sets (value text) or removes (nil) a variable of THIS process: the Windows copy and the C runtime's, so os.getenv agrees.
		function S.set_env(name, value)
			pcall(function() C.srvw_SetEnvironmentVariableW((w(name)), value and (w(value)) or nil) end)
			pcall(function() C.srvw__putenv_s(name, value or "") end)
		end
		-- Gone from the process environment (and the C runtime's copy where reachable).
		function S.clear_env(names)
			for _, n in ipairs(names) do S.set_env(n, nil) end
		end
		return S
	end

	-- ---- the thin macOS part ------------------------------------------------------------------------------------------------------------------
	-- The same calls as windows_system. No job object: job_new answers nil, so the viewer watches its parent.
	local MAC_DECLS = {
		{ "int", "posix_spawn", "int *pid, const char *path, void **actions, void **attr, char *const *argv, char *const *envp" },
		{ "int", "posix_spawn_file_actions_init", "void **a" },
		{ "int", "posix_spawn_file_actions_destroy", "void **a" },
		{ "int", "posix_spawn_file_actions_addopen", "void **a, int fd, const char *path, int flags, uint16_t mode" },
		{ "int", "posix_spawnattr_init", "void **a" },
		{ "int", "posix_spawnattr_destroy", "void **a" },
		{ "int", "posix_spawnattr_setflags", "void **a, short flags" },
		{ "int", "waitpid", "int pid, int *status, int options" },
		{ "int", "kill", "int pid, int sig" },
		{ "int", "getpid", "void" },
		{ "int", "getppid", "void" },
		{ "int", "symlink", "const char *target, const char *link" },
		{ "int", "unlink", "const char *path" },
		{ "int", "access", "const char *path, int mode" },
		{ "int", "setenv", "const char *name, const char *value, int over" },
		{ "int", "unsetenv", "const char *name" },
		{ "int", "_NSGetExecutablePath", "char *buf, uint32_t *size" },
		{ "char *", "realpath", "const char *path, char *out" },
		{ "char ***", "_NSGetEnviron", "void" },
	}
	local mac_declared = false

	-- The environment of the child: this one's, less what `pairs_` sets and the unset prefixes, plus `pairs_`. Pure.
	function M.child_env(current, pairs_, unset_prefixes)
		local set, out = {}, {}
		for _, kv in ipairs(pairs_ or {}) do set[kv[1]] = true end
		for _, line in ipairs(current) do
			local name = line:match("^([^=]+)=")
			local drop = name == nil or set[name]
			for _, p in ipairs(unset_prefixes or {}) do if name and name:sub(1, #p) == p then drop = true end end
			if not drop then out[#out + 1] = line end
		end
		for _, kv in ipairs(pairs_ or {}) do out[#out + 1] = kv[1] .. "=" .. kv[2] end
		return out
	end

	-- The shell keeps its own pid through both steps (exec), so the pid spawned IS the game's and its parent is this window. Every path is an
	-- argument, never shell text.
	function M.mac_argv(plan)
		local argv = { "/bin/sh", "-c", 'cd "$1" && export DYLD_INSERT_LIBRARIES="$2" && shift 2 && exec "$@"', "sh", plan.cwd, plan.inject, plan.exe }
		for _, a in ipairs(plan.args) do argv[#argv + 1] = a end
		return argv
	end

	function M.mac_system()
		local ok, ffi = pcall(require, "ffi")
		if not ok or ffi.os ~= "OSX" then return nil, "not macOS" end
		if not mac_declared then
			for _, d in ipairs(MAC_DECLS) do
				local okd, err = pcall(ffi.cdef, string.format('%s srvm_%s(%s) __asm__("%s");', d[1], d[2], d[3], d[2]))
				if not okd and not tostring(err):find("redefin") then return nil, tostring(err) end
			end
			mac_declared = true
		end
		local C = ffi.C
		local S = {}
		local function strings(list) -- a NULL-terminated char*[]; `list` must stay referenced while it is used
			local arr = ffi.new("const char *[?]", #list + 1)
			for i, s in ipairs(list) do arr[i - 1] = s end
			arr[#list] = nil
			return arr
		end
		function S.exe_path()
			local size = ffi.new("uint32_t[1]", 4096)
			local buf, full = ffi.new("char[4096]"), ffi.new("char[4096]") -- PATH_MAX is 1024
			if C.srvm__NSGetExecutablePath(buf, size) ~= 0 then return nil end
			if C.srvm_realpath(buf, full) == nil then return ffi.string(buf) end
			return ffi.string(full)
		end
		function S.inject_path() return os.getenv("DYLD_INSERT_LIBRARIES") end
		function S.getpid() return C.srvm_getpid() end
		function S.self_start() return nil end -- the parent check needs no creation time
		function S.job_new() return nil, "macOS has none" end
		function S.job_close() end
		-- These follow links, which LOVE's own file information does not.
		function S.is_dir(p) return C.srvm_access(p .. "/.", 0) == 0 end
		function S.exists(p) return C.srvm_access(p, 0) == 0 end
		-- The two commands of the plan, done directly. unlink refuses a real folder.
		function S.run(argv)
			if argv[1] == "ln" then
				C.srvm_unlink(argv[4]) -- a link whose target is gone does not count as a folder, but is still in the way
				if C.srvm_symlink(argv[3], argv[4]) == 0 then return 0 end
				return 1, "symlink error " .. tostring(ffi.errno())
			end
			if argv[1] == "rm" then return C.srvm_unlink(argv[2]) == 0 and 0 or 1 end
			return nil, "unknown command"
		end
		function S.spawn(_, _, env_pairs, unset_prefixes, _, plan)
			for _, p in ipairs({ plan.exe, plan.inject }) do if not S.exists(p) then return nil, "missing " .. (p:match("[^/]+$") or p) end end
			local ok2, rec, why = pcall(function()
				local now, list = C.srvm__NSGetEnviron()[0], {}
				local i = 0
				while now[i] ~= nil do list[#list + 1] = ffi.string(now[i]); i = i + 1 end
				local env = M.child_env(list, env_pairs, unset_prefixes)
				local argv = M.mac_argv(plan)
				local actions, attr, pid = ffi.new("void *[1]"), ffi.new("void *[1]"), ffi.new("int[1]")
				C.srvm_posix_spawn_file_actions_init(actions)
				C.srvm_posix_spawnattr_init(attr)
				-- nothing this window has open (its line to the server) goes along: only the three standard ones, on /dev/null
				C.srvm_posix_spawnattr_setflags(attr, 0x4000) -- POSIX_SPAWN_CLOEXEC_DEFAULT
				for fd = 0, 2 do C.srvm_posix_spawn_file_actions_addopen(actions, fd, "/dev/null", 2, 0) end -- O_RDWR
				local a, e = strings(argv), strings(env)
				local rc = C.srvm_posix_spawn(pid, argv[1], actions, attr, ffi.cast("char *const *", a), ffi.cast("char *const *", e))
				C.srvm_posix_spawn_file_actions_destroy(actions)
				C.srvm_posix_spawnattr_destroy(attr)
				if rc ~= 0 then return nil, "error " .. tostring(rc) end
				return { pid = tonumber(pid[0]) }
			end)
			if not ok2 then return nil, tostring(rec) end
			return rec, why
		end
		function S.alive(rec)
			if not rec or rec.closed then return false end
			if C.srvm_waitpid(rec.pid, nil, 1) == 0 then return true end -- WNOHANG: 0 = still running
			rec.closed = true -- collected: the pid may be somebody else's from here on
			return false
		end
		function S.kill(rec)
			if not S.alive(rec) then return false end
			rec.closed = true
			C.srvm_kill(rec.pid, 9)
			C.srvm_waitpid(rec.pid, nil, 0)
			return true
		end
		-- The launching window, watched from the viewer: the system hands a child of a dead process to another one, so the parent changes.
		function S.parent_open(pid) return type(pid) == "number" and { pid = pid } or nil end
		function S.parent_alive(rec) return not rec or C.srvm_getppid() == rec.pid end
		function S.set_env(name, value) if value then C.srvm_setenv(name, value, 1) else C.srvm_unsetenv(name) end end
		function S.clear_env(names) for _, n in ipairs(names) do S.set_env(n, nil) end end
		return S
	end

	function M.system(os_name)
		if os_name == "OS X" then return M.mac_system() end
		return M.windows_system()
	end

	return M
end

return build()
