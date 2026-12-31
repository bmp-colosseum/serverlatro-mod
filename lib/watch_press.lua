-- The performers of a watched game: one function per recorded action type that presses what a player would press.
--
-- Technical notes:
-- lib/watch.lua calls a performer once per frame while the game can take a press: performer(P, item). It answers
--   "wait"           not yet (a card is still arriving, a button is not armed, the highlight beat is running); P.s.why says what for
--   "clicked"        the real click went out
--   nil, why         it cannot be done (the card is not there, there is no such button): the caller passes the item over
-- P.frames counts frames since the press started; P.s is the performer's own scratch table.
-- Cards are found by the uid the recording names (the item's targets, or its args.uid / args.targets), shop and pack items by slot when
-- the uid is not on a card yet. Cards are highlighted with the game's own add_to_highlighted and clicked with Card:click, buttons are
-- clicked with UIElement:click, exactly what the controller calls for a real press; the server path is never called from here, and no
-- native state is written (the one exception is a reorder: it moves cards inside their area and lets the mod's own drag hook send
-- the new order, as a real drag does). Nothing here asks what an item IS: no key or name checks, only where it sits and its uid.

return function(S, F, ctx)
	local M = {}
	M.BEAT = 18 -- frames a highlighted selection stays on show before the button is pressed
	-- ...at up to 2x; a faster replay shows it for less
	function M.beat_frames(speed) return math.max(2, math.floor(M.BEAT * 2 / math.max(2, tonumber(speed) or 1))) end
	M.CLICK_TRIES = 12 -- frames a click may be retried when the element did not take it

	-- ---- finders ---------------------------------------------------------------------------------------------------------------------------
	local function walk_find(root, pred)
		local found
		local function walk(n)
			if found or type(n) ~= "table" then return end
			if n.config and pred(n) then found = n; return end
			for _, c in ipairs(n.children or {}) do walk(c) end
			if n.UIRoot then walk(n.UIRoot) end
			if n.config and n.config.object then walk(n.config.object) end
		end
		walk(root)
		return found
	end
	M.walk_find = walk_find

	-- the first armed button with this name in any box on screen
	function M.find_button(name)
		for _, box in ipairs(G.I.UIBOX or {}) do
			local b = walk_find(box, function(n) return n.config.button == name end)
			if b then return b end
		end
	end

	-- the first armed button under card.children[child] (named `name` when given)
	function M.card_button(card, child, name)
		local box = card and card.children and card.children[child]
		if not box then return nil end
		return walk_find(box, function(n) return n.config.button and (name == nil or n.config.button == name) end)
	end

	local function uid_of(c) return c.slatro_uid or (c.slatro_pack_item and c.slatro_pack_item.uid) end

	-- the card with this uid in an area (nil when the area or the card is not there)
	function M.find_by_uid(area, uid)
		if uid == nil then return nil end
		for _, c in ipairs(area and area.cards or {}) do
			if uid_of(c) == uid then return c end
		end
	end

	-- by uid first; else by slot (0-based `index`) when the area has exactly that many places filled
	function M.find_card(area, uid, index)
		local c = M.find_by_uid(area, uid)
		if c then return c end
		if uid == nil and type(index) == "number" and area and area.cards then return area.cards[index + 1] end
	end

	local function areas_of(names)
		local out = {}
		for _, n in ipairs(names) do if G[n] then out[#out + 1] = G[n] end end
		return out
	end

	local function find_in(names, uid, index)
		for _, a in ipairs(areas_of(names)) do
			local c = M.find_by_uid(a, uid)
			if c then return c, a end
		end
		-- by slot: only the first listed area, only when the recording named no uid (an older recording)
		local a = areas_of(names)[1]
		if a and uid == nil then return M.find_card(a, nil, index), a end
	end

	-- ---- clicking ------------------------------------------------------------------------------------------------------------------------
	-- Click a button element once; "clicked" when it took the click, "wait" to try again next frame (up to CLICK_TRIES).
	local function click_element(P, uie)
		if not uie then return "wait" end
		local before = uie.last_clicked
		uie:click()
		if uie.last_clicked ~= before then return "clicked" end
		P.s.tries = (P.s.tries or 0) + 1
		if P.s.tries > M.CLICK_TRIES then return nil, "the game refused the click on " .. tostring(uie.config.button) end
		return "wait"
	end

	local function beat(P)
		if P.s.beat_until == nil then P.s.beat_until = P.frames + M.beat_frames(F.watch_link.state().speed) end
		return P.frames >= P.s.beat_until
	end

	-- ---- shared shapes -----------------------------------------------------------------------------------------------------------------
	-- press a named button that stands on screen (play, discard, select blind, cash out, ...)
	local function plain(name)
		return function(P)
			local b = M.find_button(name)
			if not b then P.s.why = "the " .. name .. " button is not armed"; return "wait" end
			return click_element(P, b)
		end
	end

	-- the hand cards named by uid list `uids` stand highlighted, and no others. "wait" once set and while the beat runs.
	local function select_hand(P, uids)
		if not (G.hand and G.hand.cards) then return nil, "there is no hand" end
		local want = {}
		for _, u in ipairs(uids or {}) do
			local c = M.find_by_uid(G.hand, u)
			if not c then
				P.s.missing = (P.s.missing or 0) + 1
				if P.s.missing > 60 then return nil, "a card of the selection is not in the hand" end
				P.s.why = "a card of the selection is not in the hand yet"
				return "wait"
			end
			want[#want + 1] = c
		end
		local keep = {}
		for _, c in ipairs(want) do keep[c] = true end
		for _, c in ipairs({ unpack(G.hand.highlighted or {}) }) do
			if not keep[c] then G.hand:remove_from_highlighted(c) end
		end
		for _, c in ipairs(want) do
			if not c.highlighted then G.hand:add_to_highlighted(c) end
		end
		if #(G.hand.highlighted or {}) ~= #want then return nil, "the hand would not take the selection" end
		if #want > 0 and not beat(P) then return "wait" end
		return "done"
	end

	local function perform_cards(name)
		local press = plain(name)
		return function(P, item)
			local r, why = select_hand(P, (item.targets or {}).cards)
			if r ~= "done" then return r, why end
			return press(P)
		end
	end

	-- click a card (it highlights and shows its buttons), wait out the beat, then press the armed button under `child`.
	local function card_press(find, child, name, hand_uids)
		return function(P, item)
			local card, why = find(item)
			if not card then
				P.s.absent = (P.s.absent or 0) + 1
				if P.s.absent > 90 then return nil, why or "the card is not on screen" end
				P.s.why = why or "the card is not on screen yet"
				return "wait"
			end
			if hand_uids then
				local r, w = select_hand(P, hand_uids(item))
				if r ~= "done" then return r, w end
			end
			if not card.highlighted then
				if P.s.clicked_card then return nil, "the card would not stay selected" end
				P.s.clicked_card = true
				card:click()
				return "wait"
			end
			if not beat(P) then return "wait" end
			local b = M.card_button(card, child, name)
			if not b then P.s.why = "the card's button is not armed"; return "wait" end
			return click_element(P, b)
		end
	end

	-- ---- reorder -------------------------------------------------------------------------------------------------------------------------
	-- Rearrange the cards of a row into the recorded uid order, then let the card be released as a drag ends: the mod's own release hook
	-- sends the new order. Cards the order does not name keep their relative place at the end.
	local function reorder(area_name)
		return function(P, item)
			local area = G[area_name]
			if not (area and area.cards) then return nil, "there is no " .. area_name .. " row" end
			local order = (item.args or {}).order
			if type(order) ~= "table" then return nil, "the recording names no order" end
			local rank = {}
			for i, u in ipairs(order) do rank[u] = i end
			local cards = area.cards
			local last
			-- table.sort is not stable: cards the order does not name tie on rank, so the place they hold now breaks the tie
			local sorted = {}
			for i, c in ipairs(cards) do sorted[i] = { card = c, rank = rank[uid_of(c)] or 1e9, at = i } end
			table.sort(sorted, function(a, b)
				if a.rank ~= b.rank then return a.rank < b.rank end
				return a.at < b.at
			end)
			for i, e in ipairs(sorted) do cards[i] = e.card; last = e.card end
			if area.set_ranks then area:set_ranks() end
			if last and last.stop_drag then last:stop_drag() end
			return "clicked"
		end
	end

	-- ---- the performers ------------------------------------------------------------------------------------------------------------------
	local P_ = {}

	P_.playHand = perform_cards("play_cards_from_highlighted")
	P_.discard = perform_cards("discard_cards_from_highlighted")
	P_.bufferHand = function(P, item)
		local r, why = select_hand(P, (item.args or {}).cardUids)
		if r ~= "done" then return r, why end
		local b = M.find_button("slatro_buffer_press")
		if not b then
			-- the button's node shows and arms itself on the game's next UI update after the cards are selected
			P.s.buffer_waits = (P.s.buffer_waits or 0) + 1
			if P.s.buffer_waits > 120 then
				return nil, "the Buffer button did not show for the selected cards"
			end
			P.s.why = "the Buffer button is not armed"
			return "wait"
		end
		return click_element(P, b)
	end

	P_.selectBlind = plain("select_blind")
	P_.skipBlind = plain("skip_blind")
	P_.cashOut = plain("cash_out")
	P_.proceed = plain("toggle_shop")
	P_.reroll = plain("reroll_shop")
	P_.rerollBoss = plain("reroll_boss")
	P_.skipPack = plain("skip_booster")
	P_.endPvp = plain("slatro_end_pvp")
	P_.continueEndless = plain("exit_overlay_menu")
	P_.endRun = plain("start_setup_run")
	P_.sortHand = function(P, item)
		local mode = (item.args or {}).mode
		return plain(mode == "suit" and "sort_hand_suit" or "sort_hand_value")(P)
	end

	local function shop_find(names)
		return function(item)
			local a = item.args or {}
			local card = find_in(names, (item.targets or {}).item or (item.targets or {}).voucher or (item.targets or {}).pack or a.uid, a.index)
			return card, "the shop card is not on the shelf"
		end
	end
	P_.buyShopItem = card_press(shop_find({ "shop_jokers" }), "buy_button")
	P_.buyAndUse = card_press(shop_find({ "shop_jokers" }), "buy_and_use_button", "buy_from_shop")
	P_.buyVoucher = card_press(shop_find({ "shop_vouchers" }), "buy_button")
	P_.openPack = card_press(shop_find({ "shop_booster" }), "buy_button")

	local function owned_find(names, key)
		return function(item)
			local a = item.args or {}
			local card = find_in(names, (item.targets or {})[key] or a.uid, a.index)
			return card, "the owned card is not in its row"
		end
	end
	P_.sellJoker = card_press(owned_find({ "jokers" }, "joker"), "use_button", "sell_card")
	P_.sellConsumable = card_press(owned_find({ "consumeables" }, "consumable"), "use_button", "sell_card")
	P_.useConsumable = card_press(owned_find({ "consumeables" }, "consumable"), "use_button", "use_card",
		function(item) return (item.args or {}).targets end)
	local function pack_find(item)
		local a = item.args or {}
		local card = find_in({ "pack_cards" }, (item.targets or {}).item or a.uid, a.index)
		return card, "the pack card is not on screen"
	end
	-- pickPackBySlot names the item by its own slot (the `slot` the view gives each item: it stays put when an earlier pick of a Mega pack
	-- leaves), not by its place in the list; the recording's targets.item is the list place, so the slot decides here.
	local function pack_slot_find(item)
		local a = item.args or {}
		if type(a.index) == "number" and G.pack_cards then
			for _, c in ipairs(G.pack_cards.cards or {}) do
				if c.slatro_pack_item and c.slatro_pack_item.slot == a.index then return c end
			end
			return nil, "the pack card of slot " .. tostring(a.index) .. " is not on screen"
		end
		return pack_find(item)
	end
	local function pack_targets(item) return (item.args or {}).targets end
	P_.pickPackBySlot = card_press(pack_slot_find, "use_button", nil, pack_targets)
	P_.pickPackItem = card_press(pack_find, "use_button", nil, pack_targets)

	P_.reorderHand = reorder("hand")
	P_.reorderJokers = reorder("jokers")

	-- the Almanac draft: pick the named deck in the picker, then confirm (no key = the pass button)
	P_.almanacPick = function(P, item)
		local key = (item.args or {}).key
		if key == nil then return plain("slatro_almanac_pass")(P) end
		if not P.s.picked then
			local pick
			for _, box in ipairs(G.I.UIBOX or {}) do
				pick = pick or walk_find(box, function(n) return n.config.button == "slatro_almanac_pick" and (n.config.ref_table or {}).key == key end)
			end
			if not pick then P.s.why = "the deck is not offered yet"; return "wait" end
			local r, why = click_element(P, pick)
			if r == "clicked" then P.s.picked = true; P.s.tries = 0; return "wait" end
			return r, why
		end
		return plain("slatro_almanac_confirm")(P)
	end

	M.performers = P_
	F.watch_press = M
	return M
end
