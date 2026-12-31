-- Startup self-check: tells which of the mod's lovely patch files actually matched the game code.
-- A patch that matches nothing (after a game or mod update) is otherwise only a quiet warning. Pure.
--
-- Technical notes:
-- Pure (plain data in, plain data out; no G / SMODS access). Each payload sets `BBR_LOVELY["<patch id>"] = true` (a global table the
-- payload declares if missing), so the mod can tell at runtime which patches actually matched: a lovely patch whose pattern finds
-- nothing (a newer SMODS or Balatro moved the line) is only a warning in lovely's own log, and the game would run on silently. IDS is the
-- ONE list of ids the mod expects; test/lovely_patches_spec.lua pins it equal to the `name = "<id>"` of every patch in the toml files
-- and checks each payload sets its marker, so the list and the files cannot drift. serverlatro.lua F.lovely_selfcheck passes the live
-- BBR_LOVELY table to missing() and shows message() when anything is absent.
--

local M = {}

-- A lovely patch targets vanilla game code or (smods_*.toml) upstream Steamodded's own chunks. Add an id with each new patch, in the file of its toml:
-- lib/lovely_ids/<toml>.lua returns { ids = {...}, runtime_ids = {...} } (plus a few named groups, below). TOMLS is the fixed, sorted load
-- order; M.IDS / M.RUNTIME_IDS are the concatenation in that order (no consumer depends on the order beyond log text).
M.TOMLS = { "calc", "core", "counters", "deck", "evalplay", "hand", "handstep", "menu", "packs", "perf", "press", "profile", "render", "round",
	"roundend", "rows", "run", "shop", "shuffle", "smods_misc", "smods_overrides", "smods_utils", "to_do", "ui_text",
	"use" }

-- The loader of one id file. In-game (and spec_load) the chunk is called with ctx.load_lib, a function of a mod-relative path; under a
-- plain require / dofile / loadfile the sibling dir comes from this chunk's own source path.
local load_lib = ...
local function load_ids(name)
	local rel = "lib/lovely_ids/" .. name .. ".lua"
	if type(load_lib) == "function" then return load_lib(rel) end
	local src = debug.getinfo(1, "S").source or ""
	local dir = src:sub(1, 1) == "@" and src:sub(2):match("^(.*)[/\\][^/\\]*$") or nil
	local path = dir and (dir .. "/lovely_ids/" .. name .. ".lua") or rel
	return assert(loadfile(path))()
end

M.IDS, M.RUNTIME_IDS = {}, {}
local BY_TOML = {}
for _, name in ipairs(M.TOMLS) do
	local t = load_ids(name)
	BY_TOML[name] = t
	for _, id in ipairs(t.ids) do M.IDS[#M.IDS + 1] = id end
	for _, id in ipairs(t.runtime_ids) do M.RUNTIME_IDS[#M.RUNTIME_IDS + 1] = id end
end

-- run.start_*: the run start's native deciders (lib/lovely_ids/run.lua).
M.RUN_START_IDS = BY_TOML.run.run_start_ids
-- The ids EVERY taken-in run start has passed (lib/hooks/run.lua reports them seen): all but run.start_erratic, whose marker sits inside
-- Back:apply_to_run's `if self.effect.config.randomize_rank_suit` branch and is only reached by an Erratic deck (the static check covers it).
M.RUN_START_SEEN_IDS = {}
for _, id in ipairs(M.RUN_START_IDS) do
	if id ~= "run.start_erratic" then M.RUN_START_SEEN_IDS[#M.RUN_START_SEEN_IDS + 1] = id end
end
-- run.deck_build (run.toml) and menu.start_run_hold (menu.toml): the run start's deck is built from the press reply's count (the held
-- start_run event, the gate at the head of vanilla's deck build). Each is expected only on the start kind that reaches it (M.start_seen_ids):
-- the hold sits in the event G.FUNCS.start_run queues (a press, a continue, a taken in run), the build gate in Game:start_run's fresh-build
-- branch, which a continued save (args.savetext) never enters.
M.HOLD_SEEN_ID, M.BUILD_SEEN_ID = "menu.start_run_hold", "run.deck_build"
-- PURE. The markers a run start that has just been taken in must have passed: the ones every start passes, the hold's, and the build gate's
-- unless the start continued a saved run (`continued`).
function M.start_seen_ids(continued)
	local out = {}
	for _, id in ipairs(M.RUN_START_SEEN_IDS) do out[#out + 1] = id end
	out[#out + 1] = M.HOLD_SEEN_ID
	if not continued then out[#out + 1] = M.BUILD_SEEN_ID end
	return out
end

-- x106 no-profile-writes (lib/lovely_ids/profile.lua): PROFILE_HEADER_IDS are chunk-level markers; PROFILE_BODY_IDS are RUNTIME_IDS.
M.PROFILE_HEADER_IDS, M.PROFILE_BODY_IDS = BY_TOML.profile.header_ids, BY_TOML.profile.body_ids
-- roundend.er_* (lib/lovely_ids/roundend.lua): the ids a lost / a won / a won Boss round end must have passed.
M.ER_LOST, M.ER_WON, M.ER_BOSS = BY_TOML.roundend.er_lost, BY_TOML.roundend.er_won, BY_TOML.roundend.er_boss
-- evalplay.ep_* (lib/lovely_ids/evalplay.lua): the four callee gates, and the body gates a refused / a scored hand must have passed.
M.EP_HEADERS, M.EP_REFUSED, M.EP_SCORED = BY_TOML.evalplay.ep_headers, BY_TOML.evalplay.ep_refused, BY_TOML.evalplay.ep_scored

-- The DEFERRED check of RUNTIME_IDS (serverlatro.lua F.lovely_runtime_tick, on the frame hook). `seen` = { [id] = true } for each id whose
-- builder is known to have run by now (the main menu's tree exists; an Options overlay is on screen); `reported` = { [id] = true } for ids
-- already decided. Returns the RUNTIME_IDS in order whose builder ran yet whose marker is not exactly true: the patch did not apply.
function M.runtime_missing(markers, seen, reported)
	local out = {}
	for _, id in ipairs(M.RUNTIME_IDS) do
		if type(seen) == "table" and seen[id] and not (type(reported) == "table" and reported[id])
			and (type(markers) ~= "table" or markers[id] ~= true) then
			out[#out + 1] = id
		end
	end
	return out
end


-- True when the UIBox definition `def` holds a node whose config.button == `button` (bounded, cycle-safe). The Options overlay is spotted by
-- its buttons (create_UIBox_options always builds `settings` and `high_scores`); a diagnostic only, never a decision input.
function M.has_button(def, button)
	local seen, budget = {}, 5000
	local function walk(t)
		if type(t) ~= "table" or seen[t] or budget <= 0 then return false end
		seen[t] = true
		budget = budget - 1
		if type(t.config) == "table" and t.config.button == button then return true end
		for _, v in pairs(t) do
			if walk(v) then return true end
		end
		return false
	end
	return walk(def)
end

-- The frame tick's patch (lovely/core.toml). Its marker sits in the Game:update body, directly before the event manager call, so it is
-- set by the first frame after the patches load: a RUNTIME id, watched by tick_verdict below (the frame-200 selfcheck is driven by the
-- tick itself, so it cannot report the tick's own absence).
M.TICK_ID = "core.tick"
-- How many event-manager updates the watch allows before it calls the tick missing. The tick line runs directly before every frame's
-- update, so one is enough; the margin covers an update some code forces outside a frame (button_callbacks.lua:1377).
M.TICK_GRACE = 3

-- The chunk-level ids whose absence leaves the mod without its event tag. serverlatro.lua checks these at load.
M.CORE_IDS = { "core.event_tag" }

-- The CORE_IDS whose marker is not exactly true in `markers`; the load-time fail-closed check.
function M.missing_core(markers)
	local out = {}
	for _, id in ipairs(M.CORE_IDS) do
		if type(markers) ~= "table" or markers[id] ~= true then out[#out + 1] = id end
	end
	return out
end

-- The fail-closed verdict on the mod's foundation after `updates` event-manager updates since load: nil = too early to say (the
-- tick's marker is not set yet and the grace is not over), else the list of missing foundation ids (the tick first), empty = all there.
function M.tick_verdict(markers, updates)
	local ticked = type(markers) == "table" and markers[M.TICK_ID] == true
	if not ticked and (updates or 0) < M.TICK_GRACE then return nil end
	local out = {}
	if not ticked then out[1] = M.TICK_ID end
	for _, id in ipairs(M.missing_core(markers)) do out[#out + 1] = id end
	return out
end

-- The mod runs on UPSTREAM Steamodded (x106 L5): the SMODS code it must change is patched by lovely/smods_*.toml, whose targets are
-- SMODS's own chunks ('=[SMODS _ "src/<file>"]'). The Steamodded contract is therefore two facts, both checked before a session opens:
-- the loaded Steamodded is a tested release (SMODS_TESTED, its SMODS.version string), and every SMODS patch header actually applied
-- (SMODS_IDS: the chunk-level markers of the smods_* tomls, set the moment SMODS loads the patched file). Add a release here only after
-- test/smods_apply_spec.lua is green on it (every SMODS patch matches its `times` on that tag).
M.SMODS_TESTED = { "26.1002.0" }

-- The chunk-level (header) markers of the smods_* tomls: each toml's ids minus its runtime ids (a body marker is set only when its
-- function runs, so it is not checkable before a session opens). Order = TOMLS order, then each file's ids order.
M.SMODS_IDS = {}
for _, name in ipairs(M.TOMLS) do
	if name:sub(1, 6) == "smods_" then
		local t, runtime = BY_TOML[name], {}
		for _, id in ipairs(t.runtime_ids) do runtime[id] = true end
		for _, id in ipairs(t.ids) do
			if not runtime[id] then M.SMODS_IDS[#M.SMODS_IDS + 1] = id end
		end
	end
end

-- The plain reason the loaded Steamodded is not one the mod runs on, else nil. `smods` = the live SMODS table (nil = not loaded).
-- Our old fork (it set SMODS.srv_fork) is named first: its edits and our SMODS patches would both apply.
function M.smods_problem(smods)
	if type(smods) == "table" and smods.srv_fork ~= nil then return "Update Steamodded: rerun the Serverlatro installer" end
	local have = type(smods) == "table" and smods.version or nil
	for _, v in ipairs(M.SMODS_TESTED) do
		if have == v then return nil end
	end
	return "Serverlatro lobbies are tested on Steamodded " .. table.concat(M.SMODS_TESTED, " or ") .. "; you have "
		.. (type(have) == "string" and have or "an unknown version")
end

-- The SMODS_IDS whose marker is not exactly true in `markers` (BBR_LOVELY; nil = no patch applied). Order = SMODS_IDS order.
function M.smods_missing(markers)
	local out = {}
	for _, id in ipairs(M.SMODS_IDS) do
		if type(markers) ~= "table" or markers[id] ~= true then out[#out + 1] = id end
	end
	return out
end

-- The plain reason when an SMODS patch header did not apply (the ids go to the log, never into this text), else nil.
function M.smods_ids_problem(markers)
	if #M.smods_missing(markers) == 0 then return nil end
	return "Serverlatro could not patch Steamodded (another mod or a different Steamodded changed it); rerun the Serverlatro installer to play online."
end

-- The install-layout check. Lovely reads patches only from Mods/<folder>/lovely, ONE level down, so a mod folder that sits deeper
-- (Mods/serverlatro-mod/Serverlatro: a mod manager's "install from zip", or Explorer's Extract All) loads without any of its
-- patches. `mod_path` is the folder SMODS loaded this mod from, `mods_dir` the Mods folder (SMODS.MODS_DIR); either slash style, any case,
-- trailing slash or not. Returns how many folders too deep the mod sits: 0 = directly in Mods (right), nil = cannot tell.
-- BMP (mod id MultiplayerPvP, global PVP) can be loaded beside the mod, and its lobby / practice code patches the same natives
-- (end_round's inserts read PVP.LOBBY and its own game state). A server session never opens over a live BMP lobby or practice run:
-- the plain reason, or nil. `pvp` is BMP's mod table (absent = BMP is not installed).
function M.bmp_problem(pvp)
	if type(pvp) ~= "table" then return nil end
	local lobby = type(pvp.LOBBY) == "table" and pvp.LOBBY.code ~= nil
	local ok, practice = pcall(function() return pvp.is_practice_mode() end)
	if lobby or (ok and practice) then return "LEAVE THE MULTIPLAYER LOBBY (OR PRACTICE RUN) FIRST: it and a server run cannot share a game" end
	return nil
end

-- Mods that change scoring rules (big-number scores, a coroutine scorer, rewritten stakes): they load and play offline untouched, but a
-- server match never runs beside them (04-patch-collisions.md). `id` is matched case-insensitively against SMODS.Mods keys.
M.SCORING_MODS = {
	{ id = "cryptid", name = "Cryptid" },
	{ id = "talisman", name = "Talisman" },
	{ id = "amulet", name = "Amulet" },
}

-- The plain reason when a listed scoring-rule mod is loaded and enabled (`mods` = SMODS.Mods; absent = none), else nil.
function M.scoring_mod_problem(mods)
	if type(mods) ~= "table" then return nil end
	local found = {}
	for key, mod in pairs(mods) do
		if type(mod) == "table" and mod.can_load and not mod.disabled then
			local lk = tostring(key):lower()
			for _, want in ipairs(M.SCORING_MODS) do
				if lk == want.id then found[#found + 1] = want.name end
			end
		end
	end
	if #found == 0 then return nil end
	table.sort(found)
	local names = found[1]
	if #found > 1 then names = table.concat(found, ", ", 1, #found - 1) .. " and " .. found[#found] end
	return "Serverlatro matches can't run with " .. names .. " installed; disable " .. (#found > 1 and "them" or "it") .. " to play online."
end

-- The plain reason when static lovely markers are missing (another mod changed part of the game), else nil. `markers` = BBR_LOVELY,
-- `runtime_missing` = ids the deferred check already found missing (may be nil). The ids go to the log, never into this text.
function M.marker_problem(markers, runtime_missing)
	if #M.missing(markers) == 0 and not (type(runtime_missing) == "table" and #runtime_missing > 0) then return nil end
	return "Serverlatro matches can't run because another mod changed part of the game; disable your other mods to play online."
end

function M.nest_depth(mod_path, mods_dir)
	if type(mod_path) ~= "string" or mod_path == "" then return nil end
	local function norm(p) return (p:gsub("\\", "/"):gsub("/+", "/"):gsub("/$", "")) end
	local path = norm(mod_path)
	local rest
	if type(mods_dir) == "string" and mods_dir ~= "" then
		local root = norm(mods_dir) .. "/"
		if path:sub(1, #root):lower() == root:lower() then rest = path:sub(#root + 1) end
	end
	if not rest then
		-- no usable Mods folder given: the text after the LAST path segment named "Mods"
		local lower, at, from = path:lower(), nil, 1
		while true do
			local s, e = lower:find("/mods/", from, true)
			if not s then break end
			at, from = e, e -- the next search starts at this match's closing slash, so "Mods/Mods/x" finds both
		end
		if not at then return nil end
		rest = path:sub(at + 1)
	end
	if rest == "" then return nil end
	local segments = 0
	for _ in rest:gmatch("[^/]+") do segments = segments + 1 end
	return segments - 1
end

-- The plain message for a mod that sits too deep; nil when the layout is right or unknown. One text, shown on the main menu's plate.
function M.nested_problem(mod_path, mods_dir)
	local depth = M.nest_depth(mod_path, mods_dir)
	if not depth or depth < 1 then return nil end
	return "Serverlatro is installed one folder too deep: run install-windows.cmd or move Serverlatro into Mods"
end

-- The expected ids whose marker is not exactly true in `markers` (a table, or nil when no patch file loaded at all). Order = IDS order.
-- CORE_IDS are skipped: the load-time check already reported them (missing_core), so the frame-200 selfcheck never shows a second plate.
function M.missing(markers)
	local core = {}
	for _, id in ipairs(M.CORE_IDS) do core[id] = true end
	for _, id in ipairs(M.RUNTIME_IDS) do core[id] = true end -- set when the builder first runs: not checkable at frame 200
	local out = {}
	for _, id in ipairs(M.IDS) do
		if not core[id] and (type(markers) ~= "table" or markers[id] ~= true) then out[#out + 1] = id end
	end
	return out
end

-- The text for the log line and the on-screen plate; nil when nothing is missing.
-- A gated source installs only when the lovely patch(es) it rides on matched (the BBR_LOVELY markers, set at chunk load). Returns the
-- ServerDriven install closure: it raises (the report shows [INSTALL FAILED]) when a marker is missing. The marker table is read at install
-- only, never at chunk scope. The ONE copy: hooks/consumables.lua, hooks/run.lua, hooks/shop.lua and render/blind_select.lua use it.
function M.needs_patch(...)
	local ids = { ... }
	return function()
		local m = rawget(_G, "BBR_LOVELY")
		for _, id in ipairs(ids) do
			if type(m) ~= "table" or m[id] ~= true then error("lovely patch " .. id .. " not applied", 0) end
		end
	end
end

function M.message(missing)
	if type(missing) ~= "table" or #missing == 0 then return nil end
	return "LOVELY PATCH NOT APPLIED: " .. table.concat(missing, ", ") .. " (mod / SMODS / Balatro version mismatch?)"
end

return M
