-- Helpers shared by the two Lab wiring files (lab_messages and lab_spawn_messages). Not a module.
--
-- Technical notes:
-- What the two Lab wiring modules (lib/ui/lab_messages.lua, lib/ui/lab_spawn_messages.lua) both need, defined once. A plain lib file
-- (ctx.load_lib), not a module: `.new(S, F, ctx)` answers the helpers bound to the mod's tables. It owns no state of the Lab: the
-- one thing it keeps is the loaded view file. G is read inside the helpers only (never at load time), S on every call.

local M = {}

function M.new(S, F, ctx)
	local W = {}

	-- The kit of native constructors a pure Lab view builds its nodes with.
	function W.kit() return { UIT = G.UIT, C = G.C, button = UIBox_button } end

	-- A Lab run is what the server's view says it is (ClientView.lab), never a native table.
	function W.lab_run() return type(S.VIEW) == "table" and S.VIEW.lab == true end

	-- The plain popup: green for tone "good", orange otherwise.
	function W.popup(text, tone)
		if F.popup then
			pcall(F.popup, text, tone == "good" and G and G.C and G.C.GREEN or (G and G.C and G.C.ORANGE) or nil)
		end
	end

	-- A HUD box counts as shown only while it is alive on the room in force: not removed, and attached to the current
	-- G.ROOM_ATTACH. Starting a run removes every stage object and builds a new room, so a handle kept from before (the
	-- match view arrives in the frame that queues the run's start) points at a dead box.
	function W.box_alive(box)
		if type(box) ~= "table" or box.REMOVED then return false end
		local major = type(box.config) == "table" and box.config.major or nil
		return major == nil or major == (G and G.ROOM_ATTACH)
	end

	local said = {}
	local function say_once(line)
		if said[line] then return end
		said[line] = true
		if F.logln then pcall(F.logln, line) end
	end

	-- The one rule both Lab HUD pieces follow: keep `cur` while it is alive, otherwise drop it and build it again with
	-- `build` on the current room. A failed build is logged once per error text, never swallowed silently.
	function W.room_box(what, cur, build)
		if W.box_alive(cur) then return cur end
		if cur ~= nil then
			local removed = type(cur) == "table" and cur.REMOVED == true
			say_once("lab hud: " .. what .. " box gone (removed=" .. tostring(removed) .. ", room_changed=" .. tostring(not removed)
				.. ", view.lab=" .. tostring(type(S.VIEW) == "table" and S.VIEW.lab) .. ") -> building it again")
			if type(cur) == "table" and not cur.REMOVED and cur.remove then pcall(cur.remove, cur) end
		end
		if not (G and G.ROOM_ATTACH) then return nil end
		local ok, box = pcall(build)
		if ok then return box end
		say_once("lab hud: " .. what .. " could not be built: " .. tostring(box) .. " (view.lab="
			.. tostring(type(S.VIEW) == "table" and S.VIEW.lab) .. ")")
		return nil
	end

	-- A getter for the pure view file at `path`, loaded on first use.
	function W.view_lib(path)
		local cache = nil
		return function()
			if not cache then cache = ctx.load_lib(path) end
			return cache
		end
	end

	return W
end

return M
