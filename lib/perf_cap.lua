-- The frame cap while a Serverlatro session is online (was revision 10 of our old Steamodded fork's src/utils.lua).
-- With vsync on the cap stays vanilla's 500 (the display paces the frames); with vsync off it is the monitor's refresh
-- rate, so a toaster does not draw frames nobody can see. Offline the cap this module set is dropped and vanilla's own
-- `G.FPS_CAP = G.FPS_CAP or 500` gives 500 again; a cap someone else set is never touched.
--
-- Technical notes:
-- The love.run and apply_window_changes patches (srv_perf) call SMODS.srv_fps_cap_sync / read SMODS.srv_fps_cap_set, each
-- behind `if SMODS and SMODS.srv_fps_cap_sync`, so the names stay on SMODS. G, SMODS and love are read only inside the
-- functions, never at chunk scope. The frame cap is a client setting, not server state: no run decision is made here.

return function(S, F, ctx)
	local M = {}

	-- pure: vsync / refreshrate as love.window.getMode's flags report them; returns the frames-per-second cap
	function M.fps_cap(vsync, refreshrate)
		if vsync ~= 0 and vsync ~= false then return 500 end -- vsync on (1), adaptive (-1) or unknown: vanilla's own cap (main.lua:81)
		if type(refreshrate) == "number" and refreshrate >= 1 then return math.min(500, math.floor(refreshrate + 0.5)) end
		return 60 -- vsync off and the driver reports no refresh rate (LOVE gives 0)
	end

	-- pure: what the sync step does this frame. online: is a session live; set: the cap this module gave last (nil: none);
	-- current: G.FPS_CAP now. Returns the action: "ask" (read the window mode and set the cap), "drop" (clear G.FPS_CAP and forget
	-- the cap), "forget" (forget only; someone else holds G.FPS_CAP) or nil (nothing to do).
	function M.sync_action(online, set, current)
		if online then
			if set == nil and (current == nil or current == 500) then return "ask" end -- unset, or vanilla's 500 from the offline frames; a cap another mod set (the mod's 60/30) is kept
			return nil
		end
		if set == nil then return nil end
		if current == set then return "drop" end
		return "forget"
	end

	-- shell: reads the window mode and remembers the cap it gave (apply_window_changes drops only that one)
	local function window_fps_cap()
		local ok, _, _, flags = pcall(love.window.getMode)
		if not ok or type(flags) ~= "table" then return 500 end -- no window mode to read: vanilla's cap, nothing remembered
		SMODS.srv_fps_cap_set = M.fps_cap(flags.vsync, flags.refreshrate)
		return SMODS.srv_fps_cap_set
	end

	-- shell: runs from love.run before vanilla's `G.FPS_CAP = G.FPS_CAP or 500`
	local function sync()
		local action = M.sync_action(S.ONLINE and true or false, SMODS.srv_fps_cap_set, G.FPS_CAP)
		if action == "ask" then
			G.FPS_CAP = window_fps_cap()
		elseif action == "drop" then
			G.FPS_CAP = nil -- vanilla's line gives 500
			SMODS.srv_fps_cap_set = nil
		elseif action == "forget" then
			SMODS.srv_fps_cap_set = nil
		end
	end

	function M.install()
		if not SMODS then return end
		SMODS.srv_fps_cap = M.fps_cap
		SMODS.srv_window_fps_cap = window_fps_cap
		SMODS.srv_fps_cap_sync = sync
	end

	return M
end
