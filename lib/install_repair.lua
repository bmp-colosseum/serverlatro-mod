-- Install-layout repair. Lovely reads patches only from Mods/<folder>/lovely, one level down, so a mod folder that sits deeper
-- (Mods/serverlatro-mod-local/Serverlatro: a mod manager wraps the zip's top folder in its own) loads without any patch.
-- CLASS: the install layout depended on how a player or a mod manager unpacked the zip; the mod had no way to put itself in the
-- one layout lovely reads. Now the mod copies itself there once, at load.
--
--   M.plan(facts)  PURE: facts in (plain values), the decision out (nothing to do / copy to here / only say this).
--   M.run(deps, mod_path, mods_dir, depth)  the thin shell: gathers the facts through `deps`, calls plan, performs the copy.
--
-- Copy, never move: the running copy has a loaded DLL in bin/, so a rename of it fails on Windows. The copy goes into
-- Mods/Serverlatro.tmp-<n> first and is renamed to Serverlatro, so a half copy is never picked up by lovely or SMODS.
-- The nested copy is disabled with an empty `.lovelyignore` in the WRAPPER folder (the top folder under Mods): SMODS reads that
-- marker only at Mods/<top folder>/.lovelyignore (upstream Steamodded src/preflight/loader.lua:338, :413, :543), never inside a deeper
-- mod folder, and lovely also only looks at the top folder. A wrapper that holds anything besides our folder is left alone (it would
-- disable the player's other mods); then only the message is shown. No file of the player's is ever deleted.
local M = {}

M.TARGET_NAME = "Serverlatro" -- the zip's top folder (updater_core M.ROOT)
M.IGNORE_NAME = ".lovelyignore"

M.MSG_FIXED = "Serverlatro was one folder too deep (a mod manager wrapped it). It has been moved into Mods; restart Balatro."
M.MSG_FAILED = "Serverlatro is installed one folder too deep and could not move itself: move the Serverlatro folder into Mods and restart."
function M.msg_twice(nested, target)
	return "Serverlatro is installed twice (" .. nested .. " and " .. target .. "): delete the one in " .. nested .. " and restart Balatro."
end

local function norm(p) return (tostring(p):gsub("\\", "/"):gsub("/+", "/"):gsub("/$", "")) end
M.norm = norm

-- facts = { depth = number|nil (folders too deep, lovely_check.nest_depth), mod_path, mods_dir, target_exists = bool,
--           wrapper_count = number|nil (entries inside the wrapper folder), nonce = any (names the temp folder) }
-- -> { action = "none" } | { action = "message", msg, reason } | { action = "repair", src, tmp, target, wrapper, ignore, msg_ok }
function M.plan(facts)
	local depth = facts.depth
	if type(depth) ~= "number" or depth < 1 then return { action = "none" } end
	local nested = norm(facts.mod_path)
	local root = (type(facts.mods_dir) == "string" and facts.mods_dir ~= "") and norm(facts.mods_dir) or nil
	if not root or nested:sub(1, #root + 1):lower() ~= (root .. "/"):lower() then
		return { action = "message", msg = M.MSG_FAILED, reason = "the Mods folder is not known" }
	end
	local target = root .. "/" .. M.TARGET_NAME
	if facts.target_exists then
		return { action = "message", msg = M.msg_twice(nested, target), reason = "Mods/" .. M.TARGET_NAME .. " already exists" }
	end
	local wrapper = nested:sub(#root + 2):match("^([^/]+)")
	if depth ~= 1 or not wrapper then
		return { action = "message", msg = M.MSG_FAILED, reason = depth .. " folders too deep: only one wrapper level is repaired" }
	end
	if facts.wrapper_count ~= 1 then
		return { action = "message", msg = M.MSG_FAILED, reason = "the wrapper folder " .. wrapper .. " holds other files" }
	end
	return {
		action = "repair", src = nested, target = target, wrapper = root .. "/" .. wrapper,
		tmp = target .. ".tmp-" .. tostring(facts.nonce), ignore = root .. "/" .. wrapper .. "/" .. M.IGNORE_NAME, msg_ok = M.MSG_FIXED,
	}
end

-- ---- the shell. deps = { list(dir) -> names, kind(path) -> "directory"|"file"|nil, mkdir(path) -> bool, read(path) -> bytes|nil,
--      write(path, bytes) -> bool, rename(a, b) -> bool, remove(path) -> bool (a file or an EMPTY folder), nonce(), log(text) } ----
local function remove_tree(deps, path)
	if deps.kind(path) == "directory" then
		for _, n in ipairs(deps.list(path) or {}) do remove_tree(deps, path .. "/" .. n) end
	end
	deps.remove(path)
end

-- copies every file below src into dst (made first); false + the reason on the first failure
local function copy_tree(deps, src, dst)
	if not deps.mkdir(dst) then return false, "cannot create " .. dst end
	for _, n in ipairs(deps.list(src) or {}) do
		local s, d = src .. "/" .. n, dst .. "/" .. n
		local kind = deps.kind(s)
		if kind == "directory" then
			local ok, why = copy_tree(deps, s, d)
			if not ok then return false, why end
		elseif kind == "file" then
			local bytes = deps.read(s)
			if bytes == nil then return false, "cannot read " .. s end
			if not deps.write(d, bytes) then return false, "cannot write " .. d end
		end
	end
	return true
end

-- Returns { ok = bool, msg = text|nil, reason = text|nil }; msg nil = the layout is fine / unknown (say nothing).
function M.run(deps, mod_path, mods_dir, depth)
	if type(depth) ~= "number" or depth < 1 or type(mod_path) ~= "string" then return { ok = true } end
	local nested = norm(mod_path)
	local root = (type(mods_dir) == "string" and mods_dir ~= "") and norm(mods_dir) or nil
	local wrapper = root and nested:sub(#root + 2):match("^([^/]+)")
	local facts = {
		depth = depth, mod_path = mod_path, mods_dir = mods_dir, nonce = deps.nonce(),
		target_exists = root ~= nil and deps.kind(root .. "/" .. M.TARGET_NAME) ~= nil,
		wrapper_count = wrapper and #(deps.list(root .. "/" .. wrapper) or {}) or nil,
	}
	local p = M.plan(facts)
	if p.action == "none" then return { ok = true } end
	if p.action == "message" then deps.log("install layout: " .. p.reason); return { ok = false, msg = p.msg, reason = p.reason } end
	local function fail(why)
		deps.log("install layout: could not copy into Mods: " .. why)
		return { ok = false, msg = M.MSG_FAILED, reason = why }
	end
	local ok, why = copy_tree(deps, p.src, p.tmp)
	if not ok then remove_tree(deps, p.tmp); return fail(why) end
	if not deps.rename(p.tmp, p.target) then remove_tree(deps, p.tmp); return fail("cannot rename " .. p.tmp .. " to " .. p.target) end
	if not deps.write(p.ignore, "") then remove_tree(deps, p.target); return fail("cannot write " .. p.ignore) end
	deps.log("install layout: copied " .. p.src .. " to " .. p.target .. ", disabled the old copy with " .. p.ignore)
	return { ok = true, msg = p.msg_ok, repaired = true }
end

-- The real effects: nativefs (SMODS.NFS, the updater's file API) for folders, plain io for bytes. `nfs` may be nil -> everything fails closed.
function M.real_deps(nfs, log)
	local n = 0
	return {
		list = function(dir) return nfs and nfs.getDirectoryItems(dir) or {} end,
		kind = function(path) local i = nfs and nfs.getInfo(path); return i and i.type or nil end,
		mkdir = function(path) return nfs ~= nil and nfs.createDirectory(path) == true end,
		read = function(path) local fh = io.open(path, "rb"); if not fh then return nil end; local s = fh:read("*a"); fh:close(); return s end,
		write = function(path, bytes)
			local fh = io.open(path, "wb"); if not fh then return false end
			local ok = fh:write(bytes); fh:close(); return ok ~= nil
		end,
		rename = function(a, b) return os.rename(a, b) == true end,
		remove = function(path) return os.remove(path) == true end,
		nonce = function() n = n + 1; return tostring(os.time()) .. "-" .. n end,
		log = log or function() end,
	}
end

return M
