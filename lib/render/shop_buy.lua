-- Part of lib/render/shop.lua: the buy, redeem and sell presses. The server's reply accepts or refuses; a refusal puts the card back.
--
-- Technical notes:
-- Covers vanilla's buy_from_shop and use_card CALLED at the click, the action behind them, the repair after a refusal's reply, and the
-- claim of a bought card on its row. Sell hands the view row to the renderer's press_sell. Loaded by shop.lua (called with S, F, ctx, M, W);
-- the buy_from_shop / use_card / sell_card add-ons in M.install call it. Never decides acceptance: the reply does, and a refusal stops the
-- show and puts the card back.
return function(S, F, ctx, M, W)
local log = ctx.log
local ShopDiff, ev, renderer, put_back = W.ShopDiff, W.ev, W.renderer, W.put_back
local new_track, event_set, claim, drop, first_ran, step = W.new_track, W.event_set, W.claim, W.drop, W.first_ran, W.step
local refuse, take_update, voice_then_apply, row_by_uid = W.refuse, W.take_update, W.voice_then_apply, W.row_by_uid
local locate, center_key, shelf_prefix_of_cards, uid_extra = W.locate, W.center_key, W.shelf_prefix_of_cards, W.uid_extra
local eases, why_text, refund, cleanup_claim = W.eases, W.why_text, W.refund, W.cleanup_claim
local use_exit, land_use, check_markers, row_cost = W.use_exit, W.land_use, W.check_markers, W.row_cost

local function check_buy_markers(card, bau)
	local set = card and card.ability and card.ability.set
	local seen = { ["shop.buy_inflation"] = true }
	-- (vanilla skips the space check for a Buy and Use: its marker sits inside that branch)
	if not bau then seen["shop.buy_space"] = true end
	if set == "Default" or set == "Enhanced" then
		-- (Card:add_to_deck returns before the marker for a playing card: the marker is checked on the other sets)
		seen["shop.buy_playing_card_id"], seen["shop.buy_playing_cards"] = true, true
	else
		seen["shop.buy_add_to_deck"], seen["shop.buy_deciders_done"], seen["shop.buy_card_added"] = true, true, true
		if set == "Joker" then seen["shop.buy_jokers_purchased"] = true end
	end
	check_markers(seen)
end

-- A joker / consumable / playing-card buy IS vanilla's G.FUNCS.buy_from_shop (button_callbacks.lua:2447, the post-SMODS text): the card
-- leaves the shelf, lands in its row (G.jokers / G.consumeables / the deck pile), card1 plays and the price eases, all in vanilla's own
-- 'after' 0.1 effect animation. lovely/shop.toml gates its deciders while the mod is online: the header shadows inc_career_stat / eval_card /
-- playing_card_joker_effects and SMODS' calculate_context / trigger_effects (stats, the buying_self joker pass and the buying_card
-- context: the server resolved every joker), and shop.buy_space / buy_playing_card_id / buy_playing_cards / buy_jokers_purchased / buy_inflation switch
-- off the space check (the view's guard and the reply decide), the playing-card id and G.playing_cards, the jokers_purchased tally
-- and the inflation counter. The price it eases is c1.cost: the PRE view's cost is written onto the card first. The server's reply still
-- decides acceptance and what the card is (rows.lua takes in the claimed card by its uid). `native` is the running native function the gate passed;
-- calling it re-enters the gate, which this add-on answers BB.PASS for while M.in_native_buy is set (the body then runs).
-- A Buy and Use (st.ux) is the same call: its effect animation ends in vanilla's own use_card (:2472-2474), which the button's config carries the exit
-- state `st.ux` into (lovely/use.toml); the card stays "being bought" for the whole use.
local function native_buy(native, e, card, price, st)
	if st.cancelled or st.native then return end
	-- vanilla's effect animation starts with c1.area:remove_card(c1): a card that is on no shelf (a stale press) has nothing to buy, so the native
	-- call is never made (its effect animation would raise inside the event manager); the reply refuses the press as it always did
	if not card.area then step("buy", "no shelf under " .. tostring(center_key(card)) .. ": nothing to start"); return end
	st.native = true
	step("buy", "G.FUNCS.buy_from_shop " .. tostring(center_key(card)) .. " $" .. tostring(price))
	st.cost0, card.cost = card.cost, price
	card.slatro_buying = true
	card.slatro_press = st.press -- the press's two server views, for the counter ticks of its add_to_deck (BB.buy_counters)
	if st.ux then e.config.slatro_pack_call, e.config.slatro_pack_exit = true, st.ux end
	-- the row's record of this card, taken BEFORE the vanilla call that moves it there (st.row: a joker / consumable to its slot)
	local R = F.render.rows
	if st.row and st.uid ~= nil and R and R.claim and R.claim(st.row, st.uid, card, "shop") then st.claimed = st.uid end
	local before = event_set()
	M.in_native_buy = true
	local ok, err = pcall(native, e)
	M.in_native_buy = false
	if not ok then
		log.warn("[SHOP] buy_from_shop failed: " .. tostring(err))
		cleanup_claim(st, false) -- no effect animation will move the card: the row is built from the view, as for any card nothing moved
	end
	-- the call's effect animation (and what it queues when it runs) is claimed BEFORE the mod's own marker, so a refusal can drop it
	claim(st.track, before)
	st.paid = eases(price)
	-- the card has landed once vanilla's effect animation ran: it is no longer being bought (the shelf sync leaves a buying card alone)
	ev("immediate", nil, function()
		if not st.ux then card.slatro_buying = nil end
		card.slatro_press = nil -- the buy's ticks are queued (they keep the record itself); a later leaving is another press's
		-- a bought joker is now added_to_deck: it joins the joker rows' class (rows.lua build_joker), so its later remove_from_deck (sale,
		-- destroy) and a debuff's remove/add_to_deck (Crimson Heart, Perishable) go through the view-owned shim (lovely run.view_*_from_deck)
		-- and never run native's deciders (h_size, d_size, center callbacks) over the view's numbers
		if not st.ux and card.area == G.jokers then card.slatro_view_owned = true end
		-- a Buy and Use card is retired only now that vanilla's effect animation has run its add_to_deck: retired earlier it carried from_quantum into
		-- that call and vanilla's in-blind set_blind event (a frame of the effect animation) was never queued
		st.effect_animation_ran = true
		if st.retire_pending then local R = renderer(); if R and R.retire then R.retire(card) end end
		if st.track.events[1] and st.track.events[1].bbr_ran then check_buy_markers(card, st.ux ~= nil) end
		return true
	end, false, true)
end

-- a refused / unanswered / moved-on buy: an effect_animation that never ran left everything where it was (dropped below); a Buy and Use whose effect animation ran is
-- inside vanilla's use_card, which runs out (the reply never voices it, lovely use.dissolve keeps the card) and whose tail puts the card
-- back (st.ux.on_tail, from buy()); a plain buy that ran has landed in its row: back to its shelf slot with its price and buy button
local function buy_restore(card, idx, st)
	if not st.native then return end
	local ran = first_ran(st.track)
	if st.ux and ran then
		step("buy", "refused after the use began: vanilla's use runs out, its tail puts " .. tostring(center_key(card)) .. " back")
		st.ux.refused = true
		land_use(st.ux)
		return
	end
	-- the native call's queued effect animations that have not run are dropped at once (an effect_animation that ran has moved the card: restored below)
	step("buy", "show stopped: " .. drop(st.track) .. " queued effect animations dropped")
	st.paid = st.paid and ran -- the price eases inside the first effect_animation: no effect animation, no payment, no refund
	card.slatro_buying = nil
	card.cost = st.cost0
	-- the action ended refused: the row's claim is dropped and the card it held goes home below
	local back = cleanup_claim(st, false) or card
	if not ran then return end
	step("buy", "restore " .. tostring(center_key(card)) .. " to shelf slot " .. tostring(idx + 1))
	put_back(back, G.shop_jokers, idx)
	pcall(play_sound, "cancel")
end

local function buy(e, native)
	local card = e and e.config and e.config.ref_table
	local v = S.VIEW
	local function rearm() if e then e.disable_button = nil end end
	if not (card and type(v) == "table") then return rearm() end
	local row, idx = locate(v.shop, card, "slatro_shop_index", card.slatro_shop_key)
	if not row then F.popup("SHOP SYNCING - TRY AGAIN", G.C.RED); return rearm() end
	local bau = e.config.id == "buy_and_use"
	local verb = bau and "buyAndUse" or "buyShopItem"
	local uid = card.slatro_uid
	local prefix = uid == nil and shelf_prefix_of_cards(idx) or nil
	local okg, why = ShopDiff.buy_guard(v, idx, prefix, uid, bau)
	if not okg then F.popup(tostring(why), G.C.RED); return rearm() end
	M.stats.buys = M.stats.buys + 1
	local dest = ShopDiff.buy_destination(row, bau)
	local st = { cancelled = false, queued = false, paid = false, native = false, track = new_track(), press = {} }
	-- the server-owned row the card lands on, and the uid its claim is keyed by (a playing card and a Buy and Use land on no such row)
	st.row = dest == "joker" and "jokers" or dest == "consumable" and "consumables" or nil
	st.uid = uid
	if type(native) ~= "function" then F.popup("SHOP SYNCING - TRY AGAIN", G.C.RED); return rearm() end
	if bau then
		-- vanilla's own use_card ends the effect animation: the exit state it carries, and what its tail does for a refused use (the card back on its
		-- shelf with its price; the shop slides back by vanilla's own tail, never here)
		local ux = use_exit("consumable")
		ux.on_tail = function()
			if not ux.refused then return end
			step("buy", "tail: restore " .. tostring(center_key(card)) .. " to shelf slot " .. tostring(idx + 1))
			st.cost0 = st.cost0 or card.cost
			card.cost = st.cost0
			put_back(card, G.shop_jokers, idx)
			pcall(play_sound, "cancel")
		end
		st.ux = ux
	end
	-- the price comes from the PRE view of the action (the press's own view when it started, the previous reply's when it was queued)
	local function queue_move(price)
		if st.queued then return end
		st.queued = true
		step("buy", "press " .. verb .. " " .. tostring(center_key(card)) .. " -> " .. tostring(dest) .. " $" .. tostring(price))
		native_buy(native, e, card, price, st)
	end
	F.action(verb, uid_extra(idx, uid), function(r, _, pre)
		if not (r and r.accepted) then return refuse(e, "buy " .. why_text(r), r) end
		local before = pre or v
		local view = r.view or S.VIEW
		-- the row in the PRE view of this action: a press queued behind another buy finds its row by uid, one slot left of where it was pressed
		local brow, bidx = ShopDiff.buy_row(before, idx, uid)
		bidx = bidx or idx
		local price = (type(brow) == "table" and tonumber(brow.cost)) or tonumber(row.cost) or 0
		take_update(view)
		if uid ~= nil then W.SHELF.main[uid] = nil end
		if e.config then e.config.button = nil end
		-- a press that never started (queued behind another) moves now; a started one is already on its way
		queue_move(price)
		st.press.before, st.press.view = before, view
		step("buy", "accepted " .. tostring(center_key(card)) .. ": apply" .. (dest == "play" and ", vanilla's use" or ""))
		local function finish()
			-- Buy and Use: the use's tail sits straight behind the effect body in vanilla, so the stream's drain is no hand-off frame
			-- (the round-end / held-use shape); a plain buy keeps the drain's frame
			-- the bought row is dropped from the stream whether or not the price eased (a free buy: a Coupon tag, a $0 Foil) -- `bought`, not the money, says what the press moved
			voice_then_apply(r, view, before, { native_eased = eases(price) and "buy" or nil, native_index = bidx, bought = true }, nil, st.ux ~= nil)
			-- the action ended accepted: behind the move effect animation and the view apply queued above, the claim becomes the row's ownership
			if st.claimed ~= nil then ev("immediate", nil, function() cleanup_claim(st, true); return true end, false, true) end
		end
		if st.ux and st.native then
			-- Buy and Use: vanilla's use_card is running (or queued); the reply's voice goes between its use and its tail, from the wait
			st.retire_pending = true
			if st.effect_animation_ran then local R = renderer(); if R and R.retire then R.retire(card) end end
			st.ux.voice, st.ux.accepted = finish, true
			land_use(st.ux)
		else
			finish()
		end
	end, { e = e, card = card, label = verb, still_valid = function() return S.ONLINE == true end, queue = true,
		before = function(view) return view end,
		guard = function(view) return ShopDiff.buy_guard(view, idx, prefix, uid, bau) end,
		-- the visible move starts at the press: the server's own row flag already says it will accept
		start = function() if ShopDiff.buy_start_predictable(S.VIEW, idx, bau) then queue_move(row_cost(S.VIEW, "shop", idx) or tonumber(row.cost) or 0) end end,
		still_valid_started = function() return S.ONLINE == true end, moved_on = function(r, rec) return F.moved_on_take_update(r, rec) end,
		-- the ONE release of a Buy and Use's wait on every way the record ends (action.lua cleanup; see use_action.lua)
		-- (cleaned_up(accepted, reply): the REPLY's outcome. An accepted reply whose k never ran or was cut finishes as accepted: no voice, the
		-- card is retired and the use's tail dissolves it, S.VIEW is the reply's. No reply (drop, leave): the refused look, ux.on_tail.)
		cleaned_up = function(accepted, r)
			local x = st.ux
			if not x then return end
			if not x.accepted then
				if accepted then
					x.accepted, x.cut = true, true
					local R = renderer(); if R and R.retire then R.retire(card) end
					if type(r) == "table" and r.view then pcall(F.view_take_update, r.view) end
				else
					x.refused = true
				end
			end
			land_use(x)
		end,
		undo_press = function(r, why)
			st.cancelled = true
			step("buy", "refused " .. tostring(center_key(card)))
			do local R = renderer(); if R and R.counter_cancel then R.counter_cancel(st.press) end end
			buy_restore(card, idx, st)
			refuse(e, "buy " .. why_text(r, why), r)
			refund(st, type(r) == "table" and r.view or nil)
		end })
end

-- A voucher redeem IS vanilla's G.FUNCS.use_card, CALLED at the press (see the block above buy): its Voucher branch slides the shop away, draws
-- the voucher to the play area and runs Card:redeem (card.lua:1813-1878: the name and "Redeemed!" pop in over the voucher, the price eases,
-- the hold, the pop-out and the removal), then the tail dissolves the card and slides the shop back. lovely/shop.toml gates Card:redeem's
-- deciders while the mod is online: shop.redeem (the profile writes and the joker context), shop.redeem_used_vouchers (the owned-voucher
-- table is the view's, F.render_owned_vouchers) and shop.apply_to_run (the voucher's effect is the view's). The price it eases is the
-- server's, ASKED: the PRE view's cost is registered for the one use_card call (F.with_charge) and the body's gate and ease lines ask for it
-- (shop.redeem_charge_gate, packs.charge); card.cost is never written. `shop_voucher` / `from_tag` are native's restock bookkeeping (SMODS indexes
-- current_round.voucher.spawn with them) and are cleared for the call.
local function redeem(e, card)
	local v = S.VIEW
	local function rearm() if e then e.disable_button = nil end end
	local row, idx = locate(v and v.vouchers, card, "slatro_voucher_index", center_key(card))
	if not row then F.popup("SHOP SYNCING - TRY AGAIN", G.C.RED); return rearm() end
	local uid = card.slatro_uid
	local cost = tonumber(row.cost) or 0
	local st = { cancelled = false, begun = false, paid = false, cost = 0, track = new_track(), press = {} }
	local ux = use_exit("voucher")
	M.stats.redeems = M.stats.redeems + 1
	-- the tail's restore for a refused redeem: Card:redeem's name / "Redeemed!" UI, if its 0.4 effect animation ran, is removed and the voucher goes back
	-- to its shelf slot with its price. The shop slides back by vanilla's own tail, never here.
	ux.on_tail = function()
		if not ux.refused then return end
		step("redeem", "tail: restore " .. tostring(center_key(card)) .. " to shelf slot " .. tostring(idx + 1))
		for _, k in ipairs({ "top_disp", "bot_disp" }) do
			if card.children and card.children[k] then pcall(function() card.children[k]:remove() end); card.children[k] = nil end
		end
		pcall(function() card.states.hover.can = true end)
		card.shop_voucher, card.from_tag = st.shop_voucher, st.from_tag
		put_back(card, G.shop_vouchers, idx, "Voucher")
	end
	-- the press effect animation: vanilla's use_card at the click. `price` is the PRE view's cost (see buy / reroll).
	local function begin(price)
		if st.begun then return end
		st.begun = true
		st.cost = price
		card.slatro_buying = true
		card.slatro_press = st.press -- the press's two server views, for the counter ticks its apply_to_run queues (BB.redeem_scope)
		step("redeem", "G.FUNCS.use_card (Voucher) " .. tostring(center_key(card)) .. " $" .. tostring(price))
		st.shop_voucher, st.from_tag = card.shop_voucher, card.from_tag
		card.shop_voucher, card.from_tag = nil, nil
		local before = event_set()
		local pe = { config = { ref_table = card, button = "use_card", slatro_pack_call = true, slatro_pack_exit = ux } }
		-- the price is ASKED, never planted: Card:redeem's two cost lines (the $0 gate shop.redeem_charge_gate, the ease packs.charge) ask the
		-- mod (BB.pack_price / BB.charge) for the card registered here for this one synchronous call; card.cost is never written
		local ok, err, paid = F.with_charge(card, price, nil, function() G.FUNCS.use_card(pe) end)
		if not ok then log.warn("[SHOP] use_card (voucher) failed: " .. tostring(err)) end
		-- what the press paid on screen is what native's charge line REALLY asked for (with_charge's third return), never a prediction: the
		-- money cleanup is measured from it. A call that paid differently from what the press expects is said once and counted.
		st.paid = paid == true
		if st.paid == eases(price) then
			if ctx.ServerDriven then ctx.ServerDriven.hit("shop.redeem_charge") end
		else
			if ctx.ServerDriven then ctx.ServerDriven.miss("shop.redeem_charge") end
			F.logln("[SHOP] DIVERGENCE redeem " .. tostring(center_key(card)) .. ": native " .. (st.paid and "charged" or "did not charge")
				.. " on screen, the press expected " .. (eases(price) and "a charge" or "none") .. " (price " .. tostring(price) .. ")")
		end
		-- the markers of the lines the call passed through (a patch miss shows here, once, through the frame-200 check's line / plate)
		check_markers({ ["shop.redeem_charge_gate"] = true, ["shop.redeem_used_vouchers"] = true, ["packs.charge"] = eases(price) or nil })
		-- everything the call queued is claimed BEFORE the marker, so a refusal can drop it; the tail (the LAST event it queued) is kept
		-- by a refusal: it releases the controller lock and puts the game state back
		claim(st.track, before)
		st.track.keep = st.track.events[#st.track.events]
		-- the events vanilla queued are unmarked: the mod's marker right behind them (F.bridge_events_pending)
		pcall(F.bb_sentinel)
	end
	F.action("buyVoucher", uid_extra(idx, uid), function(r, _, pre)
		if not (r and r.accepted) then return refuse(e, "redeem " .. why_text(r), r) end
		local before = pre or v
		local view = r.view or S.VIEW
		local rb = locate(before and before.vouchers, card, "slatro_voucher_index", center_key(card))
		local price = rb and tonumber(rb.cost) or cost
		take_update(view)
		if uid ~= nil then W.SHELF.vouchers[uid] = nil end
		if e and e.config then e.config.button = nil end
		begin(price)
		st.press.before, st.press.view = before, view
		local R = renderer()
		if R and R.retire then R.retire(card) end
		step("redeem", "accepted " .. tostring(center_key(card)) .. ": apply behind vanilla's redeem, before its tail")
		-- native_money_delta has no redeem kind (lib/hooks/shop.lua is another game call's): the baseline is the pre view's money less the
		-- price the press eased
		ux.voice = function() voice_then_apply(r, view, ShopDiff.pre_eased(before, st.paid and -st.cost or 0), nil, true, nil, st.press) end
		ux.accepted = true
		land_use(ux)
	end, { e = e, label = "buyVoucher", still_valid = function() return S.ONLINE == true end, queue = true,
		before = function(view) return view end,
		guard = function(view)
			local rw = locate(view and view.vouchers, card, "slatro_voucher_index", center_key(card))
			if not rw then return false, "SHOP CHANGED" end
			if rw.affordable == false then return false, "CAN'T BUY" end
			return true
		end,
		start = function() if ShopDiff.redeem_start_predictable(S.VIEW, row) then begin(row_cost(S.VIEW, "vouchers", idx) or cost) end end,
		still_valid_started = function() return S.ONLINE == true end, moved_on = function(r, rec) return F.moved_on_take_update(r, rec) end,
		-- the ONE release of the redeem's wait on every way the record ends (action.lua cleanup; see use_action.lua)
		cleaned_up = function(accepted, r)
			if not st.begun then return end -- the press effect animation never ran: no wait was queued, nothing to release
			if not ux.accepted then
				local R = renderer()
				local function end_press() if R and R.counter_cancel then R.counter_cancel(st.press) else st.press.refused = true end end
				if accepted then
					ux.accepted, ux.cut = true, true
					if R and R.retire then R.retire(card) end
					if type(r) == "table" and r.view then
						pcall(F.view_take_update, r.view)
						-- the two views the press's cues wait for: the ante popup (queued at the call) finishes on them and plays the server's
						-- change. A reply with no view ends the press like a refused one, so no mod event waits for it forever.
						st.press.before, st.press.view = v, r.view
						if not st.press.ante_queued then M.pin_ante(r.view) end -- native never reached its ease_ante line: the view's ante still lands
					else
						end_press()
					end
				else
					ux.refused = true
					end_press()
				end
			end
			land_use(ux)
		end,
		undo_press = function(r, why)
			st.cancelled = true
			step("redeem", "refused " .. tostring(center_key(card)) .. (st.begun and ": back to the shelf" or ""))
			if st.begun then
				-- the show stops at once: the events the call queued that have not run are dropped (never a wholesale clear), except the
				-- tail, which restores the state and puts the voucher back (ux.on_tail); the money is eased back below
				step("redeem", "show stopped: " .. drop(st.track) .. " queued effect animations dropped")
				card.slatro_buying = nil
				local R = renderer()
				if R and R.counter_cancel then R.counter_cancel(st.press) end
				ux.refused = true
				land_use(ux)
			end
			refuse(e, "redeem " .. why_text(r, why), r)
			refund(st, type(r) == "table" and r.view or nil)
			-- nothing to undo for the ante: native's relative ease is shadowed (BB.redeem_scope) and the ante cue shows the server's change only
			-- once the reply is in and accepted (press.refused, set by the counter_cancel above, silences it)
		end })
end

local function sell(e)
	local card = e and e.config and e.config.ref_table
	local v = S.VIEW
	local R = renderer()
	local function rearm() if e then e.disable_button = nil end end
	if not (card and R and R.press_sell and type(v) == "table") then return rearm() end
	local kind, idx
	local r1, i1 = row_by_uid(v.jokers, card.slatro_uid)
	if r1 then kind, idx = "joker", i1 else
		local r2, i2 = row_by_uid(v.consumables, card.slatro_uid)
		if r2 then kind, idx = "consumable", i2 end
	end
	if not kind then F.popup("SYNCING - TRY AGAIN", G.C.RED); return rearm() end
	return R.press_sell(e, card, kind, idx)
end

W.buy, W.redeem, W.sell = buy, redeem, sell
end
