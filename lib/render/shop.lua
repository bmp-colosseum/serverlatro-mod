-- Draws the shop from the server's data. The game's own buy, reroll and sell code never runs.
-- Parts: shop_build, shop_buy, shop_reroll, shop_shelf, shop_support, shop_visit; calculation in shop_diff.
--
-- Technical notes:
-- Owns the shop while the view says SHOP with no cleanup / cash-out pending and no pack open (phase_screen_area == "shop" in
-- lib/render/screen_areas.lua). The shelf is built from the view; the game's buy / reroll / sell bodies never run.
--   * update_shop    M.open: vanilla's own Game:update_shop is CALLED (the frame, the slide, the shelf effect animation) with its roll
--                    turned off at the source (lovely shop.arrive). The shelf is synced from the view on that effect animation,
--                    card_limit = view.shopSlots.
--   * the shelf      lib/render/shop_diff.lua (pure) makes DESTROY / CREATE / MOVE / CHANGE step lists per area, keyed by the S2
--                    offer uid; this file runs them. Every row change is remove + a FRESH build (Card(...) with the center, front and
--                    edition in the constructor or set before the card is in any area): no set_ability / set_base / set_edition on a live card.
--   * the gates      create_card_for_shop is a tripwire; the can_* gates answer from the row flags and the actions; calculate_reroll_cost
--                    answers with view.rerollCost; buy / reroll / sell / redeem / Next Round are actions, and the reply's view is taken in.
--   * a bought joker, consumable or playing card is vanilla's G.FUNCS.buy_from_shop, CALLED (its deciders turned off by lovely/shop.toml).
--                    A joker or consumable going to its slot is CLAIMED in rows.lua (R0, the ONE writer of those rows) at the press, under
--                    its offer uid, which the server keeps on the owned card: the view that lists it owns the same card (cleanup_claim).
--                    Buy and Use keeps its own effect animation and use_card exit.
--   * the press     buy / reroll / redeem start their visible effect animation in the press frame (F.action opts.start), using vanilla's
--                    effect animations and delays, when the view's own row flag says the server will accept. A refusal's repair after the
--                    reply stops the show at once (drops the effect animations the call queued), puts the card back, and eases the price back.
--   * money         ONE author, F.player (F.voice_reply). The press eases the price on screen (vanilla's ease_dollars), and a buy / reroll
--                    reply passes opts.native_eased ("buy" / "reroll") so F.native_money_delta measures the cleanup from the view before the
--                    reply. Redeem (no such kind) hands over Animation steps.pre_eased(before, -price). Either way the cleanup never eases
--                    that price a second time.
--   * Buy and Use and redeem exit through vanilla's use_card presentation (shop slides away, draw_card to G.play, dissolve, slide back).
-- Claims the rows "shop" (render_fn = sync_shelf) and "money" (no render_fn: it gates the legacy snaps) while it owns the phase.
-- A chunk run as chunk(S, F, ctx): `local S, F, ctx = ...` ... `return M`; it defines no F.* function.
-- Parts (lib/render/shop_*.lua, loaded below in this order; each is `return function(S, F, ctx, M, W)`): shop_support (what the shelf and the
-- presses share), shop_build (one card from one row), shop_shelf (the shelves kept equal to the view), shop_visit (open / arrive / scene /
-- leave), shop_buy (buy, redeem, sell), shop_reroll. This file keeps the shared state, the shelf primitives, and installs every native add-on.

local S, F, ctx = ...
local log = ctx.log
local ShopDiff = ctx.load_lib("lib/render/shop_diff.lua")
local ScreenAreas = ctx.load_lib("lib/render/screen_areas.lua")
local Core = ctx.load_lib("lib/render/core.lua")
local messages = ctx.messages or ctx.load_lib("lib/messages.lua")

local M = { stats = { opens = 0, syncs = 0, creates = 0, destroys = 0, buys = 0, rerolls = 0, redeems = 0, refusals = 0, tripwire = 0 } }

-- The state the parts share. The parts are loaded in order below, take their collaborators from W and add their helpers to it; the
-- fields here are the only shared mutable ones (a part reads W.<field> at the point of use, never a copy).
local W = {
	ShopDiff = ShopDiff, ScreenAreas = ScreenAreas, Core = Core, messages = messages,
	-- W.SHELF[area][id] = { card = <the card this writer built>, item = <its shop_diff item>, key = <the row's key, for the cleanup's report> }
	SHELF = { main = {}, vouchers = {}, packs = {} },
	opened = nil, -- the G.shop this visit's open ran for (logged once per visit)
	deferred_juice = false, -- a reroll's sync that arrived before the entrance effect animation: the effect animation lays that shop with the reroll's wiggle
	arrived = nil, -- the G.shop whose entrance effect animation (vanilla's one cardFan2 event, M.arrive) has run: the shelves are laid in it, never before
	laid = nil, -- the G.shop whose entrance shelf step has RUN its lay from the view (set after the lay, never before: M.entrance_laid reads it)
	-- W.HELD[row uid] = the pending shop tag the server marked that row MADE by (row.tag); the row waits for the tag's pop
	HELD = {},
	-- W.HELD_ED[row uid] = the pending edition tag the server marked that row CHANGED by (row.editTag): plain until its pop
	HELD_ED = {},
	visit_slots = 0, -- the most shelf rows the server listed this visit (the messages-gap stand-in for view.shopSlots, see size_main_row)
	OPENING = false, -- M.open's own call of vanilla's update_shop is running
}

-- the reroll between click and reply (see `reroll` in shop_reroll.lua); held = the FIFO of presses made while it runs; reply = the view of THIS press's reply
-- once it landed (vanilla's first reroll event waits for it); pass = that event has run once (its sounds are not replayed); queue = the rows
-- vanilla's create loop is building, in order
local REROLL = { gap = false, held = {}, locked = false, fire = false, reply = nil, pass = false, queue = nil }
-- Next Round STARTS at the press (see M.leave_start in shop_visit.lua). LEAVE.open = a started leave waits for its verdict; accepted = the reply said yes.
local LEAVE = { open = false, accepted = false, track = nil, shop_y = nil, sign_y = nil }
W.REROLL, W.LEAVE = REROLL, LEAVE

ctx.on_leave(function()
	W.SHELF = { main = {}, vouchers = {}, packs = {} }; W.opened = nil; W.laid = nil; W.visit_slots = 0; W.HELD = {}; W.HELD_ED = {}
	REROLL.gap, REROLL.held, REROLL.locked, REROLL.fire, REROLL.active, REROLL.reply, REROLL.pass, REROLL.queue = false, {}, false, false, false, nil, false, nil
	if G and G.CONTROLLER and G.CONTROLLER.locks then G.CONTROLLER.locks.shop_reroll = nil end
end)


-- The cash-out gap: vanilla's own cash_out chain ran at the press and flipped to SHOP (lib/render/roundend.lua), the reply has not landed, so the
-- taken in view is still the round end's. The shop frame opens from it with an empty shelf (the shelf is hidden information: the reply's view
-- fills it, M.take_update), and every shop site answers here: nothing native rolls a shop card, buys or leaves from the pre-view.
local function gap()
	local RE = F.render and F.render.roundend
	return S.ONLINE == true and RE ~= nil and RE.cashing_out ~= nil and RE.cashing_out() == true
end
local function owned(site, subject)
	if S.ONLINE ~= true or S.VIEW == nil then return false end
	if site ~= "use_card" and ScreenAreas.MODULE_SITES.shop[site] and gap() then return true end
	return ScreenAreas.screen_area(site, S.VIEW, S.ONLINE, subject) == "shop"
end
local function shop_phase() return S.ONLINE == true and S.VIEW ~= nil and ScreenAreas.phase_screen_area(S.VIEW) == "shop" end
-- The shop's ENTRANCE (its open and its 0.2 s shelf step) belongs to this module for every view whose server phase is SHOP and that is not the round
-- end's: with a pack open over the shop or without one. The shop's PRESS sites keep owned(): while the view names a pack they are the packs screen's.
--   CLASS: one screen has two builders (a view naming the pack made the entrance native's, which built an empty shop).
local function entrance_phase(view)
	if type(view) ~= "table" or view.phase ~= "SHOP" then return false end
	return view.openPack ~= nil or ScreenAreas.phase_screen_area(view) == "shop"
end
-- a pack is open over the shop the view stands at (the entrance still the shop's, the frame and the presses the packs screen's)
local function pack_over_shop() return S.ONLINE == true and S.VIEW ~= nil and S.VIEW.openPack ~= nil and entrance_phase(S.VIEW) end

-- blocking = true: a vanilla-shaped effect animation (blocks the queue for its own delay, waits its turn). blockable defaults to blocking; pass
-- (false, true) for an event that must wait behind the blocking effect animations before it but blocks nothing itself (the view apply).
local function ev(trigger, delay, func, blocking, blockable)
	if not Event then func(); return end
	local waits = blocking == true
	if blockable ~= nil then waits = blockable == true end
	F.bb_event(Event({ trigger = trigger, delay = delay, blocking = blocking == true, blockable = waits, func = func }))
end

local function renderer() return F.render and F.render.renderer end
-- the ONE place the renderer lays a card into a shelf: the entrance effect animation, a re-taken in view and put_back (vanilla's own callers emplace what
-- they create: game.lua:3256 update_shop at the entrance; a reroll's new cards are laid by vanilla's own loop, button_callbacks.lua:2939-2943)
local function lay(area, card) area:emplace(card) end

-- put `c` at 1-based slot `index` of the area's cards
local function place(area, c, index)
	local cards = area.cards
	for i, x in ipairs(cards) do if x == c then table.remove(cards, i); break end end
	table.insert(cards, math.max(1, math.min(index, #cards + 1)), c)
	if area.set_ranks then area:set_ranks() end
end

local function remove_card(area, c)
	-- vanilla's Card:remove takes the card out of its own area first (card.lua:5137 self.area:remove_card(self)): one call, no second copy of that line
	pcall(function() if c.remove then c:remove() end end)
end

-- a card the server did not accept goes back to its shelf slot: out of whatever area it is in, back into `area` at its slot with its price
-- and its buy button
local function put_back(card, area, idx, kind)
	card.slatro_buying, card.slatro_view_owned = nil, nil
	card.from_quantum, card.added_to_deck = nil, nil
	pcall(function() if card.area then card.area:remove_card(card) end end)
	if not area then return end
	pcall(lay, area, card)
	place(area, card, idx + 1)
	if type(F.clear_shop_buttons) == "function" then F.clear_shop_buttons(card) end -- the old buttons go before new ones are built
	if create_shop_card_ui then pcall(create_shop_card_ui, card, kind, area) end
end

-- The shelf primitives every part uses (the ONE lay, the slot placer, the removal, the put-back of a refused card).
W.ev, W.renderer, W.shop_phase, W.entrance_phase = ev, renderer, shop_phase, entrance_phase

-- The parts, in dependency order.
W.lay, W.place, W.remove_card, W.put_back = lay, place, remove_card, put_back
ctx.load_lib("lib/render/shop_support.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/shop_build.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/shop_shelf.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/shop_visit.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/shop_buy.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/shop_reroll.lua")(S, F, ctx, M, W)

local make_main, queue_use_wait = W.make_main, W.queue_use_wait
local buy, reroll, redeem, sell = W.buy, W.reroll, W.redeem, W.sell
local locate, center_key, row_by_uid, counter_cues = W.locate, W.center_key, W.row_by_uid, W.counter_cues

-- ---- install ------------------------------------------------------------------------------------------------------------------------

function M.install()
	if M.did then return end
	M.did = true
	local cleanup = F.render and F.render.cleanup
	if cleanup and cleanup.register then cleanup.register("shop", M.cleanup_full) end
	if not (BB and BB.round_add_on) then log.warn("[SHOP] no BB.round_add_on: not installed"); return end

	BB.round_add_on("update_shop", function(native, self, dt)
		if W.OPENING then return BB.PASS end -- M.open's own call of the native function: the body runs
		local mine = owned("update_shop")
		local under_pack = not mine and pack_over_shop()
		if not (mine or under_pack) then return BB.PASS end
		if not G.STATE_COMPLETE then M.open(S.VIEW, native, self, dt)
		elseif under_pack then return BB.PASS end -- a built shop with a pack over it: vanilla's own frame, as every pack visit
		M.frame()
		if self and self.buttons then self.buttons:remove(); self.buttons = nil end
	end)
	-- the tripwire: nothing rolls a shop card in an owned shop. The one caller that does is vanilla's own reroll loop (button_callbacks.lua:2939,
	-- inside its first event, M.reroll_create_begin): each call is answered with the next listed row built as a Card from the row
	-- (make_main, no native roll); the loop emplaces and juices it as vanilla does
	BB.round_add_on("create_card_for_shop", function()
		local q = REROLL.queue
		if q and #q > 0 and S.ONLINE then
			local en = table.remove(q, 1)
			if #q == 0 then REROLL.queue = nil end
			local card, made = make_main(en.row, en.index, { created = true })
			if card then
				W.SHELF.main[en.id] = { card = card, item = en.item, key = en.row and en.row.key }
				M.stats.creates = M.stats.creates + 1
				if made then card.states.visible = false end -- Rare / Uncommon: materializes at the pop
			end
			return card
		end
		if not owned("create_card_for_shop") then return BB.PASS end
		M.stats.tripwire = M.stats.tripwire + 1
		log.warn("[SHOP] create_card_for_shop reached while the renderer owns the shop (tripwire)")
	end)
	BB.round_add_on("calculate_reroll_cost", function()
		if not owned("calculate_reroll_cost") then return BB.PASS end
		local cr = G.GAME and G.GAME.current_round
		if cr and type(S.VIEW.rerollCost) == "number" then cr.reroll_cost = S.VIEW.rerollCost end
		return nil -- an explicit REPLACE: native's cost line never runs while the renderer owns the shop (the hook add-on inside this one only checks native's own result)
	end)

	local function card_of(e) return e and e.config and e.config.ref_table end
	local function grey(e) F.button_grey(e) end
	local function flag_row(list, c) return row_by_uid(S.VIEW and S.VIEW[list], c and c.slatro_uid) end
	BB.round_add_on("can_buy", function(_n, e)
		if not owned("can_buy") then return BB.PASS end
		local r = flag_row("shop", card_of(e))
		-- live when the server will take the buy, and when vanilla shows the refusal at the press instead of greying (pressRefusal)
		if r and (r.affordable == true or r.pressRefusal ~= nil) then e.config.colour, e.config.button = G.C.ORANGE, "buy_from_shop" else grey(e) end
	end)
	BB.round_add_on("can_buy_and_use", function(_n, e)
		if not owned("can_buy_and_use") then return BB.PASS end
		local c = card_of(e)
		local r = flag_row("shop", c)
		if r and r.canBuyAndUse == true then
			if c.highlighted and e.UIBox then e.UIBox.states.visible = true end
			e.config.colour, e.config.button = G.C.SECONDARY_SET.Voucher, "buy_from_shop"
		else
			if e.UIBox then e.UIBox.states.visible = false end
			grey(e)
		end
	end)
	BB.round_add_on("can_reroll", function(_n, e)
		if not owned("can_reroll") then return BB.PASS end
		local a = S.VIEW.actions
		if type(a) == "table" and a.canReroll == true then e.config.colour, e.config.button = G.C.GREEN, "reroll_shop" else grey(e) end
	end)
	BB.round_add_on("can_redeem", function(_n, e)
		if not owned("can_redeem") then return BB.PASS end
		local r = flag_row("vouchers", card_of(e))
		if r and r.affordable == true then e.config.colour, e.config.button = G.C.GREEN, "use_card" else grey(e) end
	end)
	BB.round_add_on("can_open", function(_n, e)
		if not owned("can_open") then return BB.PASS end
		local r = flag_row("packs", card_of(e))
		if r and r.affordable == true then e.config.colour, e.config.button = G.C.GREEN, "use_card" else grey(e) end
	end)
	BB.round_add_on("can_sell_card", function(_n, e)
		-- every phase a sale is the renderer's (screen_areas.lua `sell`): the verdict is the view row's `sellable`, so native's is_eternal
		-- (card.lua:1997 -> SMODS.calculate_context{check_eternal} over every joker) never runs for a button colour
		if not (S.ONLINE == true and S.VIEW ~= nil and ScreenAreas.screen_area("can_sell_card", S.VIEW, S.ONLINE) == "sell") then return BB.PASS end
		local c = card_of(e)
		local r = flag_row("jokers", c) or flag_row("consumables", c)
		if not r and c and c.slatro_hidden then
			local slot = F.render.rows.hidden_slot_of(c, S.VIEW) -- a face-down stand-in: the row at its server slot
			r = slot ~= nil and S.VIEW.jokers and S.VIEW.jokers[slot + 1] or nil
		end
		if r and r.sellable ~= false then e.config.colour, e.config.button = G.C.GREEN, "sell_card" else grey(e) end
	end)

	BB.round_add_on("buy_from_shop", function(n, e)
		-- the renderer's own call of the native function (native_buy): the gate re-enters here, and the native body runs
		if M.in_native_buy then return BB.PASS end
		if not owned("buy_from_shop") then return BB.PASS end
		return buy(e, n)
	end)
	-- the shop's use_card calls (lovely/use.toml): vanilla's use_consumeable at the press with its effect body switched off (use.body), whose
	-- place the wait takes; a voucher's wait is queued right behind Card:redeem's show (use.redeem)
	BB.shop_use_press = function(card, ux, area)
		card.slatro_shop_use = ux
		local ok, err = pcall(card.use_consumeable, card, area)
		card.slatro_shop_use = nil
		if not ok then log.warn("[SHOP] use_consumeable (buy and use) failed: " .. tostring(err)) end
		queue_use_wait(ux)
	end
	BB.shop_use_body = function(card) queue_use_wait(card.slatro_shop_use) end
	BB.shop_use_wait = queue_use_wait
	BB.reroll_lift = M.reroll_lift
	BB.reroll_pass, BB.reroll_create_begin = M.reroll_pass, M.reroll_create_begin
	BB.leave_lift = M.leave_lift
	BB.shop_arrive = M.arrive
	BB.QUIET_MPAPI = { broadcast_opponent_context = BB.OFF } -- one table: the toggle_shop header (lovely shop.toggle_shop) must not allocate per call
	BB.round_add_on("reroll_shop", function(n, e)
		-- the renderer's own call of the native function (native_reroll): the gate re-enters here, and the native body runs
		if M.in_native_reroll then return BB.PASS end
		if not owned("reroll_shop") then return BB.PASS end
		return reroll(e, n)
	end)
	BB.round_add_on("sell_card", function(_n, e)
		if not owned("sell_card") then return BB.PASS end
		return sell(e)
	end)
	BB.round_add_on("toggle_shop", function(n, e)
		if not owned("toggle_shop") then return BB.PASS end
		-- the gate sends proceed as a held action and answers; vanilla's own toggle_shop starts at the press, the reply lifts its removal
		if LEAVE.open then return nil end
		local go = {
			still_valid_started = function() return S.ONLINE == true end, moved_on = function(r, rec) return F.moved_on_take_update(r, rec) end,
			undo_press = function() M.leave_undo() end,
		}
		if Core.leave_reacts(S.VIEW) then
			go.on_reply = function(r) return M.leave_walk(n, e, r) end
		else
			go.start = function() M.leave_start(n, e) end
		end
		F.fix_screen_all_gate_async("leave_shop", e, function(ok) if ok then M.close(n, e) end end, go)
	end)
	-- a voucher press is the shop's; a pack press (and every held / pack-item use) keeps its own path
	BB.round_add_on("use_card", function(_n, e)
		local card = card_of(e)
		if not (card and owned("use_card", card.slatro_uid)) then return BB.PASS end
		-- redeem or pass is the VIEW's: a voucher row stands for this card (never the native area)
		if locate(S.VIEW and S.VIEW.vouchers, card, "slatro_voucher_index", center_key(card)) then return redeem(e, card) end
		return BB.PASS
	end)
	-- The redeem press's own call (card.slatro_buying, set by redeem() before it CALLS use_card) runs vanilla's body: its presentation (the
	-- voucher area's copy, the view-fed ante / hands / discards cues) at vanilla's effect animation, its deciders off in BB.redeem_scope's scope
	-- (lovely/shop.toml shop.apply_to_run). Any other apply_to_run in the shop is swallowed: the view is the only writer of the run's numbers.
	BB.round_add_on("apply_to_run", function(_n, card)
		if shop_phase() then
			if type(card) == "table" and card.slatro_buying then return BB.PASS end
			return nil
		end
		return BB.PASS
	end)
	BB.redeem_scope = function(card)
		if not (type(card) == "table" and card.slatro_buying and shop_phase()) then return nil end
		return ShopDiff.render_scope(G, counter_cues(card))
	end
	-- lovely shop.buy_add_to_deck: a bought card's add_to_deck skips vanilla's deciders (among them ease_discard(d_size)); the counters a
	-- purchase moves are shown here, at that place, from the buy's two server views (no difference = no cue)
	BB.buy_counters = function(card)
		local cues = shop_phase() and counter_cues(card) or nil
		if cues and cues.hands then cues.hands(); cues.discards() end
	end

	-- the redeem's charge line asks the mod for the server's price (F.with_charge); a call whose line never asked is a counted miss
	if ctx.ServerDriven then
		ctx.ServerDriven.register("shop.redeem_charge", { kind = "write_server_value", target = "Card:redeem (the charge line)",
			desc = "the price Card:redeem eases is the server's, asked through F.with_charge" })
	end
	F.render_scene = F.render_scene or {}
	F.render_scene.shop = M.scene
	F.logln("[SHOP] installed")
end

M.test_exports = { shelf = function() return W.SHELF end, held = function() return W.HELD end, reroll = function() return REROLL end, w = function() return W end, shop_card_parts = W.shop_card_parts }

return M
