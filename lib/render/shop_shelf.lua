-- Part of lib/render/shop.lua: keeps the card row, vouchers and packs equal to the server's data.
--
-- Technical notes:
-- Covers shop_diff's DESTROY / CREATE / MOVE / CHANGE per area, the slot count, and the held-tag claims. M.sync_shelf is the
-- "shop" row's render_fn; M.take_update lays out a view as it is taken in. Loaded by shop.lua (called with S, F, ctx, M, W); taking in a
-- view, the entrance effect animation and a reroll call it. Never decides from native state: the view's rows are the only input.
return function(S, F, ctx, M, W)
local ShopDiff, ScreenAreas, REROLL = W.ShopDiff, W.ScreenAreas, W.REROLL
local place, remove_card = W.place, W.remove_card
local main_parts, build_main, build_voucher, build_pack = W.main_parts, W.build_main, W.build_voucher, W.build_pack

local AREAS = {
	main = { area = function() return G.shop_jokers end, rows = function(v) return v.shop end, build = build_main, stamp = "slatro_shop_index" },
	vouchers = { area = function() return G.shop_vouchers end, rows = function(v) return v.vouchers end, build = build_voucher, stamp = "slatro_voucher_index" },
	packs = { area = function() return G.shop_booster end, rows = function(v) return v.packs end, build = build_pack, stamp = "slatro_pack_index" },
}
local ORDER = { "main", "vouchers", "packs" }


-- the slot count is the view's. Until messages.lua maps shopSlots (a messages-screen area game call), the count is the most
-- rows the SERVER has listed this visit (server-vs-server; native card_limit is never read): the row only ever grows to hold them.
local function size_main_row(view)
	local area = G.shop_jokers
	if not (area and area.config and area.T) then return end
	local slots = view.shopSlots
	if type(slots) == "number" then
		if G.GAME and G.GAME.shop then G.GAME.shop.joker_max = slots end
	else
		W.visit_slots = math.max(W.visit_slots, #(view.shop or {}))
		slots = W.visit_slots
	end
	local p = ShopDiff.shop_row_size_change(slots, area.config.card_limit, area.T.w, G.CARD_W)
	if not p or not (p.limit or p.width) then return end
	if p.limit then area.config.card_limit = slots; if area.set_ranks then area:set_ranks() end end
	area.T.w = p.want_w
	if G.shop and G.shop.recalculate then pcall(function() G.shop:recalculate() end) end
end

local function sync_area(name, view, opts)
	local A = AREAS[name]
	local area = A.area()
	if not (area and area.cards) then return end
	local rec = W.SHELF[name]
	local on, by_card = {}, {}
	for _, c in ipairs(area.cards) do on[c] = true end
	for id, b in pairs(rec) do
		if not on[b.card] then rec[id] = nil else by_card[b.card] = id end
	end
	local snapshot = {}
	for i, c in ipairs(area.cards) do snapshot[i] = c end
	for _, c in ipairs(snapshot) do
		if not by_card[c] and not c.slatro_buying and not c.removed then remove_card(area, c); M.stats.destroys = M.stats.destroys + 1 end
	end
	local shown = {}
	for _, c in ipairs(area.cards) do
		local id = by_card[c]
		if id and rec[id] then shown[#shown + 1] = rec[id].item end
	end
	local rows = A.rows(view) or {}
	-- the rows the server marked with a held tag (row.tag) are claimed once by an active tag of that key; a voucher row waits for the
	-- tag's pop to be built at all (tag.lua:313), a joker row is built held (build_main)
	local laid = {}
	for _, row in ipairs(rows) do
		if row.tag ~= nil and row.uid ~= nil and W.HELD[row.uid] == nil then W.HELD[row.uid] = F.claim_shop_tag(row.tag) or false end
		if row.editTag ~= nil and row.uid ~= nil and W.HELD_ED[row.uid] == nil then W.HELD_ED[row.uid] = F.claim_shop_tag(row.editTag) or false end
		local t = W.HELD[row.uid]
		if not (name == "vouchers" and t and F.shop_tag_pending(t)) then laid[#laid + 1] = row end
	end
	rows = laid
	local items = ShopDiff.items(rows)
	local row_of = {}
	for i, it in ipairs(items) do row_of[it.id] = rows[i] end
	for _, o in ipairs(ShopDiff.diff(shown, rows)) do
		if o.op == "DESTROY" then
			local b = rec[o.id]
			if b then remove_card(area, b.card) end
			rec[o.id] = nil
			M.stats.destroys = M.stats.destroys + 1
		elseif o.op == "CREATE" then
			local row = row_of[o.id]
			-- opts.defer (a reroll's create loop): the rows are only listed; vanilla's own loop builds and lays each one, through the
			-- create_card_for_shop add-on (install), in this order
			if opts and opts.defer and row and name == "main" and main_parts(row) then
				opts.defer[#opts.defer + 1] = { row = row, index = #opts.defer + 1, id = o.id, item = o.item }
				row = nil
			end
			local c = row and A.build(row, o.index, opts)
			if c then
				rec[o.id] = { card = c, item = o.item, key = row and (row.key or (name == "packs" and W.messages.pack_center_key(row) or nil)) }
				place(area, c, o.index)
				M.stats.creates = M.stats.creates + 1
			end
		elseif o.op == "MOVE" then
			if rec[o.id] then place(area, rec[o.id].card, o.index) end
		elseif o.op == "CHANGE" then
			local b = rec[o.id]
			if b then
				b.card.cost = o.cost
				b.item = { id = b.item.id, sig = b.item.sig, cost = o.cost }
			end
		end
	end
	-- the index stamps follow the server's order (the actions and the can_* gates read them)
	for i, c in ipairs(area.cards) do
		if by_card[c] or c.slatro_uid ~= nil then
			c[A.stamp] = i - 1
			if name == "packs" and c.ability then c.ability.booster_pos = i end
		end
	end
end

-- sync_shelf(view[, opts]) -> nothing; the claim's render_fn (once per taken in view) and every direct caller
function M.sync_shelf(view, opts)
	if not (S.ONLINE and view and G and G.shop and G.shop_jokers and Card and G.P_CENTERS) then return end
	-- a shop frame that is still sliding in has no shelf yet: vanilla creates every shelf card in ONE event once the frame is within
	-- reach (game.lua:3087-3159), so a view taken in before that event (the cash-out reply's) waits for it, and the event reads S.VIEW
	if W.opened == G.shop and W.arrived ~= G.shop then
		if opts and opts.juice == true then W.deferred_juice = true end
		F.logln("[RENDER] shop view deferred to the entrance effect animation" .. (opts and opts.juice == true and " (reroll)" or ""))
		return
	end
	-- a reroll between its click and its reply: the old cards are gone and the new ones are the reply's, so no view laid in between
	-- (a push, a stale take in) may refill the shelf; the reply's own sync clears the gap first (reroll, in this file)
	if REROLL.gap then return end
	M.stats.syncs = M.stats.syncs + 1
	size_main_row(view)
	-- opts.juice (a reroll): every NEW main-row card wiggles as it lands; the other shelves only ever arrive at the shop's open
	for _, name in ipairs(ORDER) do sync_area(name, view, { juice = opts and opts.juice == true and name == "main", created = opts and (opts.created == true or opts.juice == true) and name == "main", defer = name == "main" and opts and opts.defer or nil }) end
	local cr = G.GAME and G.GAME.current_round
	if cr and type(view.rerollCost) == "number" then cr.reroll_cost = view.rerollCost end
end

-- The screen-clean cleanup's shop screen area: the shelf's own ledger (W.SHELF: the cards this writer laid, by uid) against the view's rows, per area.
-- A ledger card whose uid the view no longer lists is removed through the shelf's own remove_card and reported once ({ area, uid, key, why }).
-- Ledger vs VIEW only. Spared first, even off the shelf: a card being bought, a row whose held-tag claim is still pending. A card on the
-- shelf with no ledger record is removed and reported too. An entry whose card is no longer on its shelf is dropped quietly (a reroll's old cards, a bought card). Outside the
-- shop, mid-entrance and mid-reroll nothing is decided; a view that carries no list for an area decides nothing for it.
--   CLASS: a shop card the server no longer lists stayed drawn; the shelf's ledger vs VIEW resolves it at a break point.
local CLEANUP_AREA = { main = "shop", vouchers = "vouchers", packs = "booster" }
function M.cleanup_full(view)
	local out = {}
	if not (S.ONLINE and type(view) == "table" and G and G.shop) then return out end
	if ScreenAreas.phase_screen_area(view) ~= "shop" then return out end
	if REROLL.gap or (W.opened == G.shop and W.arrived ~= G.shop) then return out end
	for _, name in ipairs(ORDER) do
		local A = AREAS[name]
		local area = A.area()
		local rows = A.rows(view)
		if area and area.cards and type(rows) == "table" then
			local want = {}
			for _, it in ipairs(ShopDiff.items(rows)) do want[it.id] = true end
			local on = {}
			for _, c in ipairs(area.cards) do on[c] = true end
			local rec = W.SHELF[name]
			local gone, recorded = {}, {}
			for _, b in pairs(rec) do recorded[b.card] = true end
			-- a card on the shelf with no ledger record (sync_area's own membership test): removed and reported
			local strays = {}
			for _, c in ipairs(area.cards) do
				if not recorded[c] and not c.slatro_buying and not c.removed then strays[#strays + 1] = c end
			end
			for id, b in pairs(rec) do
				local t = W.HELD[id]
				-- spares first (a refused buy / redeem restores from the entry; a held-tag claim still pending), kept even off the shelf
				if b.card.slatro_buying or (t and F.shop_tag_pending(t)) then
					-- spared
				elseif not on[b.card] then
					rec[id] = nil
				elseif not want[id] then
					gone[#gone + 1] = id
				end
			end
			for _, c in ipairs(strays) do
				remove_card(area, c)
				M.stats.destroys = M.stats.destroys + 1
				out[#out + 1] = { area = CLEANUP_AREA[name], uid = c.slatro_uid, key = nil, why = "on the shelf with no record" }
			end
			table.sort(gone, function(a, b) return tostring(a) < tostring(b) end)
			for _, id in ipairs(gone) do
				local b = rec[id]
				rec[id] = nil
				remove_card(area, b.card)
				M.stats.destroys = M.stats.destroys + 1
				out[#out + 1] = { area = CLEANUP_AREA[name], uid = id, key = b.key, why = "the shelf drew it and the view no longer lists it" }
			end
		end
	end
	return out
end

-- the view adoption (lib/sync.lua apply_server_writes): a view the shop owns is laid onto the shelves
function M.take_update(view)
	if ScreenAreas.phase_screen_area(view) == "shop" then M.sync_shelf(view) end
end

end
