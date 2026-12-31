-- The bootstrap's on-screen helpers (moved out of serverlatro.lua, cleanup-b): F.materialize, F.popup, F.wait_cue, F.wait_cue_remove.
-- The bootstrap calls this chunk ONCE at mod load with F; G and attention_text are read per call, never at load.
return function(F)
	-- The ONE way the mod starts a card's materialize. Card:start_materialize assigns children.particles, so a second call
	-- on one card orphans the first emitter at its numeric children key: both cleanup events go through children.particles, the first
	-- emitter keeps max=huge and Card:draw draws it forever (the stuck purple particles, card.lua:2183-2240). Two guards: a card that is
	-- already materializing (dissolve > 0 with an emitter: create_card ran start_materialize this effect animation) is NOT materialized again, and a
	-- stale emitter on a finished card is removed before the new start. Returns true when it started one. Extra args pass through.
	function F.materialize(card, ...)
		if not (card and card.start_materialize) then return false end
		local kids = card.children
		local old = kids and kids.particles
		if old ~= nil then
			if (tonumber(card.dissolve) or 0) > 0 then return false end
			if old.remove then pcall(function() old:remove() end) end
			kids.particles = nil
		end
		card:start_materialize(...)
		return true
	end

	-- Every on-screen cue is placed by ONE helper: aligned 'cm' to the room (G.ROOM_ATTACH) and lifted dy above centre. A bare
	-- `pos` with no major is the box's top-left in room units, which lands a cue over the blind name in the top-left HUD.
	local POPUP_DY = -1.9
	local function cue_args(text, colour, hold, dy)
		return {
			text = text, scale = math.min(1.05, 1.05 * 44 / math.max(1, #tostring(text))), hold = hold or 1.8,
			colour = colour, align = "cm",
			major = G.ROOM_ATTACH, offset = { x = 0, y = dy },
			pos = { x = (G.ROOM and G.ROOM.T.w or 20) / 2, y = (G.ROOM and G.ROOM.T.h or 11) / 2 + dy },
		}
	end
	function F.popup(text, colour, hold)
		pcall(function() attention_text(cue_args(text, colour or G.C.GREEN, hold, POPUP_DY)) end)
	end

	-- The "WAITING FOR SERVER..." / "RECONNECTING..." cue (lib/action.lua). attention_text builds its UIBox in a later event and
	-- keeps it on the args table it was given (args.AT), so the returned table is the handle. Placement: aligned 'cm' to the room
	-- (G.ROOM_ATTACH, the full-screen anchor vanilla's own screenwipe uses) and lifted WAIT_CUE_DY above centre (negative = up): about
	-- 40% of the screen height, in the band between the joker row (top) and the pack cards / shop booster+voucher row / hand (from about
	-- 55% down), and clear of the blind name (top-left HUD) and the SHOP sign (top-centre). A bare `pos` (the old placement) is the
	-- box's top-left in room units with no major, which is what put the cue over the HUD. UNVERIFIED on screen.
	local WAIT_CUE_DY = -1.2
	function F.wait_cue(text, colour, hold)
		local args = cue_args(text, colour or G.C.ORANGE, hold, WAIT_CUE_DY)
		pcall(attention_text, args)
		return args
	end

	-- Take a wait cue off the screen now. true = gone; false = its UIBox does not exist yet (the caller retries next frame).
	function F.wait_cue_remove(h)
		if not h then return true end
		if not h.AT then h.cancel = true; return false end
		pcall(function() h.AT:remove() end)
		-- attention_text's own later event still fires: hand it inert stand-ins and an already-started fade so it just finishes
		h.AT = { remove = function() end }
		h.text = { pop_out = function() end }
		h.start_time = h.start_time or 0
		return true
	end
end
