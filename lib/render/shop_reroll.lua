-- Part of lib/render/shop.lua: the reroll press, held until the server's reply, plus a queue for presses made meanwhile.
--
-- Technical notes:
-- Covers vanilla's reroll_shop CALLED at the click with its first event held until the reply lands, the first-in-first-out queue of presses
-- made meanwhile, the controller lock, and the BB.reroll_* answers the lovely shop.reroll_* patches ask. Loaded by shop.lua (called with S,
-- F, ctx, M, W); the reroll_shop add-on in M.install and the per-frame step call it. Never builds a reroll's shelf before the reply:
-- vanilla's own create loop does, fed the reply's rows.
return function(S, F, ctx, M, W)
local log = ctx.log
local ShopDiff, ev, shop_phase, REROLL = W.ShopDiff, W.ev, W.shop_phase, W.REROLL
local new_track, event_set, claim, drop, first_ran, step, shown = W.new_track, W.event_set, W.claim, W.drop, W.first_ran, W.step, W.shown
local refuse, take_update, voice_then_apply = W.refuse, W.take_update, W.voice_then_apply
local eases, pay, why_text, refund, check_markers = W.eases, W.pay, W.why_text, W.refund, W.check_markers

-- A reroll is vanilla's G.FUNCS.reroll_shop, CALLED at the click (lovely/shop.toml gates its deciders while online): stop_use, the price
-- ease and, in its first event, the old cards leaving with coin2 / other1, all in vanilla's own events. What is the server's waits for the
-- reply, INSIDE that first event: shop.reroll_create returns false (the manager re-runs a blocking event next frame) until this press's reply
-- has landed, then vanilla's own create loop builds the new cards, fed the rows, in the same pass, with vanilla's deal juice. The controller
-- lock (shop.reroll_lock_*) is the renderer's. Vanilla's own lock-lift event (E3, after its 0.3 s) is queued behind all of it, so the lock
-- lifts at max(vanilla's window, the reply). A press while a reroll runs (click to lift) is HELD in
-- REROLL.held, a FIFO: ONE held press goes out per shown shop, never dropped, never sent past a shop the player has not seen.
-- gap = a reroll is between its click and its reply (the shelf is mid-swap: no sync lays it).

-- A patch is asked about only once its patched line has had its turn. Vanilla's first reroll event holds the take / free / times / create
-- lines; its lock lift sits in an event that one queues (button_callbacks.lua reroll_shop, the nested after-0.3 event), so it is asked
-- about when the whole chain has run (track.done), never at the first event.
local function check_reroll_markers()
	check_markers({ ["shop.reroll_lock_take"] = true, ["shop.reroll_free"] = true, ["shop.reroll_times"] = true,
		["shop.reroll_create"] = true })
end
local function check_reroll_lift_marker()
	check_markers({ ["shop.reroll_lock_lift"] = true })
end

local function native_reroll(native, e, st)
	if st.native or not native then return end
	st.native = true
	step("reroll", "G.FUNCS.reroll_shop $" .. tostring(st.cost))
	local before = event_set()
	M.in_native_reroll = true
	local ok, err = pcall(native, e)
	M.in_native_reroll = false
	if not ok then log.warn("[SHOP] reroll_shop failed: " .. tostring(err)) end
	st.e3 = ok -- vanilla's lock-lift event is queued only when the call got through
	claim(st.track, before)
	if ok then st.track.done = check_reroll_lift_marker end
	st.paid = eases(st.cost)
	ev("immediate", nil, function()
		if first_ran(st.track) then check_reroll_markers() end
		return true
	end, false, true)
end

local reroll

-- ONE held press goes out per shown shop: the next one starts only when the previous reroll's lock is lifted
local function reroll_fire_held()
	if not shop_phase() then REROLL.held = {}; return end
	while #REROLL.held > 0 and not REROLL.locked do
		local p = table.remove(REROLL.held, 1)
		reroll(p.e, p.native) -- locks again when it starts; a press that cannot reroll says so and the loop goes on
	end
end

-- the reroll is over (the new shop is shown and vanilla's window has passed, or it was refused): lift the lock, release the next held press
local function reroll_release()
	if not REROLL.locked then return end
	REROLL.locked = false
	local c = G and G.CONTROLLER
	if c and c.locks then c.locks.shop_reroll = false end
	-- the held press goes out as a press does: from the controller, on a frame step (M.frame, the update_shop add-on), not as an event
	-- appended inside this lift's handle (EventManager:update steps past what a handle appends, engine/event.lua:184-188). Its own first
	-- vanilla event is queued behind everything the reply queued, so it never removes the new cards
	if #REROLL.held > 0 then REROLL.fire = true end
end

-- the per-frame step of the shop: the held press of a lifted reroll goes out
function M.frame()
	if REROLL.fire then REROLL.fire = false; reroll_fire_held() end
end

-- vanilla's first reroll event (lovely shop.reroll_sound): false on its first run, true on every re-run, so a re-run plays no second coin2 / other1
M.reroll_pass = function()
	local rerun = REROLL.pass
	REROLL.pass = true
	return rerun
end

-- vanilla's first reroll event reached its create loop (lovely shop.reroll_create): false = THIS press's reply has not landed (the new shop is
-- hidden information; the event is re-run next frame), else the number of cards its loop creates. The shelf animation steps only LISTS the rows
-- (opts.defer); vanilla's loop builds and lays each one (the create_card_for_shop add-on, install). REROLL.reply is only a flag (this
-- press's reply has landed); the shelf is built from S.VIEW as it is NOW, never from a stored copy of the reply's view. The reply was
-- taken into S.VIEW before the flag was raised, and S.VIEW only ever moves forward (lib/view_store.lua), so it holds this press's shop or
-- a newer one. No second reroll can land in between: a press made meanwhile is held until this one's lock lifts (one click = one shop).
M.reroll_create_begin = function()
	if REROLL.reply ~= true then return false end
	local view = S.VIEW
	REROLL.reply, REROLL.pass, REROLL.gap = nil, false, false
	if type(view) ~= "table" then return 0 end
	local queue = {}
	REROLL.queue = queue
	M.sync_shelf(view, { juice = true, defer = queue })
	if #queue == 0 then REROLL.queue = nil end
	return #queue
end

-- vanilla's lock-lift event (E3, lovely shop.reroll_lock_lift): vanilla queues it from its own after-0.3 effect animation, behind the first event (which waited
-- for the reply and queued the new cards' effect animations) and every effect_animation of them, so it needs no wait of its own
M.reroll_lift = function()
	reroll_release()
	-- vanilla raises reroll_shop right behind the lock release (button_callbacks.lua reroll_shop): the jokers answer from the reply
	if REROLL.active then
		REROLL.active = false
		pcall(F.joker_calc.raise, "reroll_shop", { cost = 0 }, F.smods_calculate_context)
		pcall(F.joker_calc.walk_done, "reroll_shop")
	end
	return true
end

reroll = function(e, native)
	local v = S.VIEW
	local function rearm() if e then e.disable_button = nil end end
	-- a press while a reroll runs: held (FIFO), one goes out per shown shop
	if REROLL.gap or REROLL.locked then REROLL.held[#REROLL.held + 1] = { e = e, native = native }; return rearm() end
	local a = type(v) == "table" and v.actions
	if not (type(a) == "table" and a.canReroll == true) then F.popup("CAN'T REROLL", G.C.RED); return rearm() end
	M.stats.rerolls = M.stats.rerolls + 1
	-- the lock is taken at the press (a second press parks in REROLL.held: one reroll per shown shop) and given back by every end of
	-- this press: its reply (accepted or refused), a press that never began (busy line, guard), a queued press that was dropped
	REROLL.locked = true
	local st = { paid = false, cost = 0, track = new_track() }
	local function failed(r, why)
		REROLL.gap, REROLL.reply, REROLL.pass, REROLL.queue = false, nil, false, nil
		local dropped = drop(st.track)
		step("reroll", "refused" .. (st.native and (": " .. dropped .. " queued effect animations dropped, old shelf back") or ""))
		refuse(e, "reroll " .. why_text(r, why), r)
		-- the old cards left at the click when vanilla's first event ran: the shelf is laid again from the view the refusal left
		if st.native and S.VIEW then M.sync_shelf(S.VIEW) end
		-- the dropped window event carried vanilla's focus restore (reroll_shop :2897-2899): done here
		local c = G and G.CONTROLLER
		if st.native and c then
			if c.interrupt then c.interrupt.focus = false end
			if c.recall_cardarea_focus then pcall(c.recall_cardarea_focus, c, "shop_jokers") end
		end
		refund(st, type(r) == "table" and r.view or nil)
		reroll_release() -- the effect animations that would lift the lock were dropped: nothing is coming
	end
	local began = F.action("reroll", "", function(r, why, pre)
		if not (r and r.accepted) then return failed(r, why) end
		local before = pre or v
		local view = r.view or S.VIEW
		take_update(view)
		step("reroll", "accepted: new shelf, apply")
		shown("shop rerolled", view)
		-- vanilla removes the whole row and fills it in the SAME first event (button_callbacks.lua reroll_shop): that event WAITS for this
		-- reply (lovely shop.reroll_create -> M.reroll_create_begin returns false until it has landed, and the manager re-runs a blocking
		-- event next frame), then vanilla's own create loop builds every new card, fed the rows (the create_card_for_shop add-on), inside
		-- the event, so the materialize chain and the price-tag events are queued in the same pass as vanilla's. Nothing lays a reroll's
		-- shelf at reply time. A reroll whose vanilla call never queued that event (none, or it threw) has no event to fill from server: lay now.
		if st.e3 then
			REROLL.reply = true -- landed: M.reroll_create_begin builds from S.VIEW, which take_update just brought up to this reply or newer
		else
			REROLL.gap = false
			M.sync_shelf(view, { juice = true })
		end
		-- Flash Card's words: vanilla's reroll_shop walk, raised at the lock lift (M.reroll_lift) and answered by the generic calculate
		local rep = r
		if st.e3 and F.joker_calc then
			local active = F.joker_calc.arm_native("reroll_shop", r.replay, view, before, r.events)
			if active and active > 0 then
				REROLL.active = true
				local rest = F.joker_calc.without_owned(r)
				rep = setmetatable({ replay = rest.replay, events = rest.events }, { __index = r })
			end
		end
		-- the cleanup is measured from the pre view's money less its reroll cost (F.native_money_delta): ONE ease for one reroll
		voice_then_apply(rep, view, before, eases(st.cost) and { native_eased = "reroll" } or nil, nil, st.e3 ~= nil)
		if st.e3 then
			-- vanilla's lock-lift event (E3) is queued and lifts the lock itself once it has run its window: the controller waits with it
			local c = G and G.CONTROLLER
			if c and c.locks then c.locks.shop_reroll = true end
		else
			reroll_release() -- no vanilla call got through (none, or it threw): no E3 is coming, the reply is the end of the reroll
		end
	end, { e = e, label = "reroll", still_valid = function() return S.ONLINE == true end, queue = true, optimistic = true,
		-- the press's own start: vanilla's reroll_shop at the click, with the price the view showed (the PRE view's cost, never a later one)
		before = function(view)
			REROLL.gap, REROLL.reply, REROLL.pass, REROLL.queue = true, nil, false, nil
			st.cost = ShopDiff.reroll_price(view)
			if native then native_reroll(native, e, st) else step("reroll", "pay $" .. tostring(st.cost)); pay(st.cost); st.paid = eases(st.cost) end
			return view
		end,
		guard = function(view) return ShopDiff.reroll_predictable(view) or (view and view.actions and view.actions.canReroll == true), "CAN'T REROLL" end,
		dropped = function() reroll_release() end })
	if began == false then reroll_release() end
end

W.reroll = reroll
end
