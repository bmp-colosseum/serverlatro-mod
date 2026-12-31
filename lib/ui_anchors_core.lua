-- Decides which UI boxes are attached to a removed object, so they can be removed with it. Pure.
--
-- Technical notes:
-- Pure (plain tables in, plain list out; no G, no game call). A box that points at a removed object stays alive; this finds those so they
-- can be removed together.
--
-- A UIBox is a Moveable bound to a "major": the thing it follows (role.major). Vanilla's remove (UIBox:remove, engine/ui.lua:270;
-- Moveable:remove, engine/moveable.lua:503) removes an object's own CHILDREN, never the boxes that merely point at it, so a box anchored
-- to a removed object stays in G.I.UIBOX and is updated every frame for the rest of the run.
--   CLASS: a box anchored to another object, with no removal paired to the anchor's removal (found by the lagleak census, 2026-12-07:
--   the round-end Cash Out button, the shop's Buy and Use box).
-- The one rule that closes the class (lib/ui_anchors.lua, called from the core.remove_anchored lovely patch): when any Moveable is
-- removed, every box anchored to it is removed too. This file is only its decision.
--
-- Two facts about vanilla the decision rests on:
--   * ONLY role.major is the live anchor. config.major is written once, at UIBox:init, and never updated; vanilla re-anchors a box with
--     set_role, which changes role.major alone (the held-tag HUD re-anchors the next tag icon before it removes the used one,
--     UI_definitions.lua:1255-1262, tag.lua:578-590). Reading config.major would follow a stale chain.
--   * A box with a live config.parent other than the target is OWNED by that parent, which removes it itself (view_deck follows
--     G.deck.cards[1] but is G.deck's child, cardarea.lua:388-405): the card going away must not take it.
--

local M = {}

local function role_major(box)
	return type(box.role) == "table" and box.role.major or nil
end

-- true when `box` follows `target` and is not owned by a live object other than `target`
function M.is_anchored(box, target)
	if type(box) ~= "table" or box == target then return false end
	if role_major(box) ~= target then return false end
	local parent = type(box.config) == "table" and box.config.parent or nil
	if type(parent) == "table" and parent ~= target and not parent.REMOVED then return false end
	return true
end

-- closure(boxes, target) -> the boxes anchored to `target`, then the boxes anchored to those, and so on: every one once, nearest anchor
-- first, never `target` itself. `boxes` is the live registry (G.I.UIBOX), read here and never kept. A cycle (A follows B, B follows A)
-- ends: a box is taken once, and the walk never revisits an object it has already placed.
-- `exempt(box)` (optional) names boxes that outlive their anchor and are never taken (nor walked through): see lib/ui_anchors.lua.
function M.closure(boxes, target, exempt)
	local out = {}
	if type(boxes) ~= "table" or target == nil then return out end
	local seen = { [target] = true }
	local queue, head = { target }, 1
	while queue[head] do
		local anchor = queue[head]
		head = head + 1
		for _, box in ipairs(boxes) do
			if not seen[box] and M.is_anchored(box, anchor) and not (exempt and exempt(box)) then
				seen[box] = true
				out[#out + 1] = box
				queue[#queue + 1] = box
			end
		end
	end
	return out
end

return M
