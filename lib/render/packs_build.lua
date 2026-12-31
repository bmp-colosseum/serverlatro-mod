-- Part of lib/render/packs.lua: builds one pack card from one server item, and fills the pack area one card per slot.
--
-- Technical notes:
-- Called from packs_screen (opening the screen) and the pack_card gate in packs.lua (slot_card). Exports on W. Never rolls a card, never
-- re-dresses one after it is in an area, never reads a card's pickable flag (identity only).
return function(S, F, ctx, M, W)
local log, messages, Core = ctx.log, W.messages, W.Core
local ev = W.ev

-- ---- fresh, dressed builds ------------------------------------------------------------------------------------------------------

local function has_sticker(it, name)
	for _, s in ipairs(type(it.stickers) == "table" and it.stickers or {}) do
		if type(s) == "string" and s:lower() == name then return true end
	end
	return false
end

-- Deliberately not renderer.build_card: that one inserts the card into G.playing_cards and dresses a hand card (a deck member); a pack
-- card is in no card list until it is taken (the "take" op registers a picked playing card), and it is a CREATED card (messages.dress).
local function build_item(it, area)
	local made
	local ok, err = pcall(function()
		local x, y = area.T.x + area.T.w / 2, area.T.y
		if it.type == "CARD" then
			local key = messages.card_key({ rank = it.rank, suit = it.suit })
			local front = G.P_CARDS[key] or G.P_CARDS.S_A
			local center = G.P_CENTERS[messages.enhancement_center(it.enhancement)] or G.P_CENTERS.c_base
			made = Card(x, y, G.CARD_W, G.CARD_H, front, center, F.card_params())
		else
			local center = G.P_CENTERS[it.key]
			if not center then error("no native center for " .. tostring(it.key)) end
			made = Card(x, y, G.CARD_W, G.CARD_H, G.P_CARDS.empty, center, F.card_params({ bypass_discovery_center = true, bypass_discovery_ui = true }))
			if it.type == "JOKER" then
				if has_sticker(it, "eternal") and made.set_eternal then made:set_eternal(true) end
				if has_sticker(it, "perishable") and made.set_perishable then made:set_perishable(true) end
				if has_sticker(it, "rental") and made.set_rental then made:set_rental(true) end
			end
		end
		-- a pack card is CREATED: vanilla's bare setters, the edition's sound and the seal's pulse included (Card:open card.lua:1762 / :1768, a
		-- Buffoon joker's create_card common_events.lua:2150). Dressed BEFORE native's next lines show it (start_materialize): the seal and
		-- edition dissolve in with the card, the setters only pulse it afterwards (renderer.lua card_dressed)
		messages.dress(made, "created", it.type == "CARD" and messages.seal_name(it.seal) or nil, messages.edition_table(it.edition))
		F.card_dressed(made)
		made.slatro_uid = it.uid
		made.slatro_pack_slot = it.slot
		-- identity only (uid, slot, type, key): what the pack card IS. Whether it can be picked NOW is the current view's (live_item),
		-- never a field of this build-time table.
		--   CLASS: a second copy of server truth taken at build (the item's `pickable`) read after the view moved on: a pack card stayed
		--   dead after a sale / a held use freed the room. The copy no longer carries the flag, so no reader can take it stale.
		made.slatro_pack_item = { uid = it.uid, slot = it.slot, type = it.type, key = it.key }
	end)
	if not ok then log.warn("[PACKS] build of " .. tostring(it.uid) .. " failed: " .. tostring(err)); return nil end
	M.stats.builds = M.stats.builds + 1
	return made
end

-- The card of slot `i` of the pack `booster` is opening, asked by native Card:open's own create loop (lovely packs.pack_card). The card is
-- built from the server's PackItem; native's next lines place it at the pack, run start_materialize and (in its following event) emplace
-- it into G.pack_cards. `false` = no card and no native roll (the patch leaves the loop): a booster that is not this screen's pack (a
-- stale create event of a screen that was replaced) or a failed build. While online native never rolls a pack card.
--   CLASS: a hand-typed copy of Card:open's create step (place at the pack, materialize, emplace, on a private timer): the step is
--   native's, fed one card per slot.
-- The create loop is over for screen `sc` (its last slot was answered, or a slot had no card and the patch left the loop): the Skip
-- button arms once the LAST CARD ACTUALLY CREATED is in the pack area (native's emplace event, which waits for the pack UI), or at once
-- when no card was created at all. A render readiness read (is that card in its area yet), never a game decision. Once per screen.
--   CLASS: readiness keyed to a slot NUMBER (the last planned slot) instead of to what was created: a slot that failed to build left
--   the screen never ready, so Skip never active and the player was stuck in the pack.
local function arm_shown(sc)
	if sc.active then return end
	sc.active = true
	local last, n = sc.last, sc.made or 0
	local function shown()
		sc.built = true
		F.logln("[PACK] shown " .. tostring(sc.animation_steps.key) .. " (" .. n .. "/" .. #sc.animation_steps.items .. " cards)")
	end
	if last == nil then return shown() end
	ev("immediate", nil, function()
		if W.SCREEN ~= sc then return true end
		if last.area ~= nil and last.area == G.pack_cards then shown(); return true end
		return false
	end, { blocking = false, blockable = false })
end

-- A pack of more than Core.PACK_ROW cards is laid in rows (Core.pack_grid), by the pack's card count alone: this replaces the area's
-- align_cards (an instance field shadows CardArea's method, which Moveable:move calls every frame) with the same positioning native's
-- consumeable branch makes (cardarea.lua:530-542: highlight lift, bob, shadow parallax) but in rows. The area itself is the box the UI
-- built; the rows stack UP from its row, over the empty blind-select space above the pack's title panel, never below it (that is the
-- Skip button). Once per area; a pack of 10 or fewer is left to native untouched.
local function layout_area(area, n)
	if not area or area.slatro_grid ~= nil then return end
	local card_w, card_h = G.CARD_W, G.CARD_H
	local room, hud = G.ROOM and G.ROOM.T, G.HUD and G.HUD.T
	local left = (hud and (tonumber(hud.x) or 0) + (tonumber(hud.w) or 0) or 0) + 0.3
	local right = room and tonumber(room.x) and tonumber(room.w) and room.x + room.w - 0.3 or left + 20
	local pile = G.deck and G.deck.T and tonumber(G.deck.T.x) -- the draw pile sits at the bottom right and is drawn over the cards: the rows end before it
	if pile and pile > left + card_w then right = math.min(right, pile - 0.2) end
	local grid = Core.pack_grid(n, card_w, card_h, left, right, card_h * 2.3)
	area.slatro_grid = grid or false
	if not grid then return end
	area.align_cards = function(self)
		for k, card in ipairs(self.cards) do
			if not card.states.drag.is then
				local x, up = Core.pack_slot(grid, k)
				local lift = card.highlighted and G.HIGHLIGHT_H or 0
				local bob = (not card.highlighted and not (G.SETTINGS and G.SETTINGS.reduced_motion)) and 0.05 * math.sin(2 * 1.666 * G.TIMERS.REAL + k) or 0
				card.T.r = 0
				card.T.x = x + 0.5 * (card_w - card.T.w) + card.shadow_parrallax.x / 30
				card.T.y = self.T.y + self.T.h / 2 - card.T.h / 2 - up - lift + bob
			end
		end
		for k, card in ipairs(self.cards) do card.rank = k end
		if self.children.view_deck then self.children.view_deck:set_role({ major = self.cards[1] or self }) end
	end
end

-- Native's create loop asks for slot i; the answer is the NEXT pack item that builds (a cursor over the view's items), so the cards
-- native collects are a dense run 1..k and every one of them is placed. false = no item left: the loop ends.
--   CLASS: the answer was keyed to the slot NUMBER, so one item that failed to build ended the loop and hid every card after it
--   (and a hole in native's pack_cards list would stop its ipairs emplace anyway). A slot is now only "the next card", never an index.
local function slot_card(booster, i)
	local sc = W.SCREEN
	if not (sc and sc.pack == booster) then
		log.warn("[PACKS] pack_card for a booster that is not the open screen's (slot " .. tostring(i) .. "): nothing is created")
		return false
	end
	local items = sc.animation_steps.items
	local at = sc.cursor or 0
	while at < #items do
		at = at + 1
		local it = items[at]
		layout_area(G.pack_cards, #items) -- once per area (a flag): the area exists by the first card, before it is emplaced
		local c = build_item(it, G.pack_cards or G.play)
		if c then
			sc.cursor = at
			sc.cards[it.uid] = c
			W.own(sc, c, it.uid, it.key or (tostring(it.rank) .. " of " .. tostring(it.suit)))
			sc.last, sc.made = c, (sc.made or 0) + 1
			F.logln("[PACK] show " .. tostring(at) .. "/" .. #items .. " " .. tostring(it.key or (tostring(it.rank) .. " of " .. tostring(it.suit))) .. " uid=" .. tostring(it.uid))
			if at == #items then arm_shown(sc) end
			return c
		end
		log.warn("[PACKS] pack item " .. tostring(at) .. " of " .. tostring(sc.animation_steps.key) .. " (uid " .. tostring(it and it.uid) .. ") could not be built: it is left out, the cards after it are still shown")
	end
	sc.cursor = at
	arm_shown(sc) -- no item left: the screen is ready with the cards it has, so Skip still arms
	return false
end

local function fresh_pack_card(animation_steps)
	local center = G.P_CENTERS[animation_steps.key]
	if not (center and Card and G.play) then return nil end
	local c
	pcall(function()
		c = Card(G.play.T.x + G.play.T.w / 2 - G.CARD_W * 1.27 / 2, G.play.T.y + G.play.T.h / 2 - G.CARD_H * 1.27 / 2,
			G.CARD_W * 1.27, G.CARD_H * 1.27, G.P_CARDS.empty, center, F.card_params({ bypass_discovery_center = true, bypass_discovery_ui = true }))
		c.from_tag = true
	end)
	return c
end

W.arm_shown, W.slot_card, W.fresh_pack_card, W.layout_area = arm_shown, slot_card, fresh_pack_card, layout_area
F.pack_layout_area = layout_area -- the menushots demo of a big pack applies the same grid to a natively opened one
end
