-- Removes UI boxes that were attached to something when that thing is removed (a tooltip that follows a card, for example).
-- Hooked into the game's remove step by a lovely patch. Which boxes follow is decided in lib/ui_anchors_core.lua.
--
-- Technical notes:
-- The ONE owner of "a box goes with the thing it is anchored to". The core.remove_anchored lovely patch (lovely/core.toml) calls
-- BB.remove_anchored(self) at the head of the game's Moveable:remove, which every removal of a Card, a UIBox or a UIElement ends in
-- (UIBox:remove, Card:remove and UIElement:remove all finish with Moveable.remove(self)). The decision (which boxes follow an object) is
-- lib/ui_anchors_core.lua; this is the effect: remove them. No wrap, no tick, no per-item check: it knows no card, screen or box kind.
-- Cost: one scan of G.I.UIBOX (a few dozen boxes) per removed Moveable, including each UIElement and Sprite; nothing runs per frame.

return function(S, F, ctx)
	local M = { stats = { removed = 0, threw = 0 } }
	local Core = ctx.load_lib("lib/ui_anchors_core.lua")
	local busy = {} -- the objects being removed by a pass in progress: a nested removal of one of them finds its anchored boxes already planned

	-- A box built while vanilla's G.STAGE_OBJECT_INTERRUPT is set is NOT in G.STAGE_OBJECTS[G.STAGE] (engine/node.lua:84): vanilla built it to
	-- survive the stage change (the screen wipe, button_callbacks.lua:3065/3105; delete_run removes the stage's objects, game.lua:1144, and its
	-- ROOM_ATTACH is what the wipe box follows). Taking it with its anchor killed the wipe mid-fade: the wipe's particle froze at 0.6 of its life
	-- and the screen stayed a flat curtain until wipe_off's timer ripped it away.
	--   CLASS: a removal rule wider than vanilla's lifetime contract (a box vanilla built outside the stage registry is not the stage's to remove).
	local function outlives_stage(box)
		local objs = type(G) == "table" and type(G.STAGE_OBJECTS) == "table" and G.STAGE_OBJECTS[G.STAGE] or nil
		if type(objs) ~= "table" then return false end
		for _, o in pairs(objs) do
			if o == box then return false end
		end
		return true
	end

	-- Removes every box anchored (directly or through other boxes) to `target`. Returns how many it removed.
	function F.remove_anchored(target)
		if type(target) ~= "table" or busy[target] then return 0 end
		local boxes = type(G) == "table" and type(G.I) == "table" and G.I.UIBOX or nil
		if type(boxes) ~= "table" or #boxes == 0 then return 0 end
		local plan = Core.closure(boxes, target, outlives_stage)
		if #plan == 0 then return 0 end
		busy[target] = true
		for _, box in ipairs(plan) do busy[box] = true end
		local removed = 0
		for _, box in ipairs(plan) do
			local ok, err = pcall(box.remove, box)
			if ok then
				removed = removed + 1
			else
				M.stats.threw = M.stats.threw + 1
				ctx.log.warn("remove_anchored: " .. tostring(err))
			end
		end
		busy[target] = nil
		for _, box in ipairs(plan) do busy[box] = nil end
		M.stats.removed = M.stats.removed + removed
		return removed
	end

	return M
end
