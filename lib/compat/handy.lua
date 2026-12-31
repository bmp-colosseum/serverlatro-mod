-- Makes the Handy mod (SleepyG11, v2.0.x) treat a Serverlatro match like a BMP lobby. Inert unless Handy is loaded.
--
-- Technical notes:
-- Fair play: in a timed match a faster client (Handy's speed multiplier, animation skip, scoring hold) gains clock time, and the save /
-- restart keys let a player undo a hand. Handy switches those off by itself in a BMP lobby, because it asks its multiplayer adapter
-- (Handy.MP.current.is_in_lobby, src/mp_extension/index.lua) and BMP's lobby answers yes. Ours answers no, so this module teaches Handy
-- two things, both only while a server run is on screen (S.ONLINE, the same gate as BB.online()):
--   1. Handy.get_module_override (src/core/config/module_overrides.lua:8, looked up fresh on every read, cache emptied every frame) answers
--      {enabled = false} for the speed, animation-skip, scoring-hold, dangerous-actions and quick-restart / save / reload modules.
--      The README's other two hooks (Handy.is_mod_active, Handy.is_dangerous_actions_active) are dead in 2.0.8: the buffered closures in
--      src/core/flags.lua:18-48 keep the originals. So only this one is used.
--   2. The adapter Handy picked at game start says "in a lobby" with no extension active, so Handy's own gates apply too: the "disabled in
--      multiplayer" labels, minimum speed 1, no x64 cash-out, no dangerous remove, the no_mp keys. It is wrapped in place (a field at a time,
--      chaining to the original while offline). The base adapter Handy installs when no multiplayer mod is present is wrapped the same way.
-- It never creates the MPAPI, MP or PVP globals: BMP and every MPAPI-dependent mod probe them and call into them.
-- Handy.cc is replaced whenever the config loads or a preset applies, so each module is matched by name against the CURRENT Handy.cc.
-- Nothing here decides anything about the run: it only tells a third-party mod what the server already decided (this is a match).
-- Spec: test/handy_compat_spec.lua.

return function(S, F, ctx)
	local M = {}

	-- Handy.cc keys (src/core/config/default_config.lua) switched off in a match. Handy reads cc.dangerous_actions.enabled directly
	-- (src/core/flags.lua:24, controls/dangerous_actions/index.lua:215), so an override of the parent dangerous_actions module would do
	-- nothing and is not listed. What switches the actions off is each ITEM's own module (the eight dangerous_actions_* keys, the six
	-- sell / remove ones in definitions/controls/dangerous_actions/mass_sell.lua and crash / stack_overflow in other.lua), plus the adapter's
	-- no_mp gate below.
	local OFF_MODULES = {
		"speed_multiplier", "animation_skip", "scoring_hold",
		"dangerous_actions_sell_one", "dangerous_actions_remove_one", "dangerous_actions_sell_all_same",
		"dangerous_actions_remove_all_same", "dangerous_actions_sell_all", "dangerous_actions_remove_all",
		"dangerous_actions_crash", "dangerous_actions_stack_overflow",
		"regular_keybinds_quick_restart", "regular_keybinds_save_run", "regular_keybinds_reload_run",
	}

	-- pure: is `module` (a table Handy passed in) one of the current config's switched-off modules?
	function M.is_match_off(cc, module)
		if type(cc) ~= "table" or module == nil then return false end
		for _, key in ipairs(OFF_MODULES) do
			if cc[key] == module then return true end
		end
		return false
	end

	-- the stand-in lobby Handy's gates need to see (a non-nil lobby and config); only a code is read
	-- (module-level constants: get_current runs every frame, so nothing is allocated per call; Handy only reads them)
	local STUB_LOBBY, STUB_CONFIG, STUB_STATE = { code = "srv" }, {}, {}

	local function wrap_module_override(handy)
		local prev = handy.get_module_override
		handy.get_module_override = function(module, ...)
			if S.ONLINE and M.is_match_off(handy.cc, module) then return { enabled = false } end
			return prev(module, ...)
		end
	end

	-- wraps one adapter field when the adapter has it as a function
	local function wrap_field(adapter, name, make)
		local orig = adapter[name]
		if type(orig) == "function" then adapter[name] = make(orig) end
	end

	local function wrap_adapter(adapter)
		wrap_field(adapter, "is_in_lobby", function(orig)
			return function(...) if S.ONLINE then return true end return orig(...) end
		end)
		wrap_field(adapter, "get_lobby", function(orig)
			return function(...) if S.ONLINE then return orig(...) or STUB_LOBBY end return orig(...) end
		end)
		wrap_field(adapter, "get_current", function(orig)
			return function(...)
				if not S.ONLINE then return orig(...) end
				local lobby, config, state = orig(...)
				if lobby and config then return lobby, config, state end
				return STUB_LOBBY, STUB_CONFIG, STUB_STATE
			end
		end)
		-- the legacy BMP extension could lift Handy's caps for a lobby; a match here never does
		wrap_field(adapter, "is_extension_active", function(orig)
			return function(...) if S.ONLINE then return false end return orig(...) end
		end)
	end

	local installed = false
	-- Called once from install_hooks (frame 200), after Handy's game_start chose its adapter. Does nothing when Handy is absent.
	function M.install()
		if installed then return end -- one wrap per native, whatever calls install again
		local handy = rawget(_G, "Handy")
		if type(handy) ~= "table" then return end
		installed = true
		local wrapped = {}
		if type(handy.get_module_override) == "function" then
			wrap_module_override(handy)
			wrapped[#wrapped + 1] = "module_override"
		end
		local adapter = type(handy.MP) == "table" and handy.MP.current or nil
		if type(adapter) == "table" and type(adapter.is_in_lobby) == "function" then
			wrap_adapter(adapter)
			wrapped[#wrapped + 1] = "mp_adapter"
		end
		if F.logln then F.logln("compat: handy wraps=" .. table.concat(wrapped, ",")) end
	end

	return M
end
