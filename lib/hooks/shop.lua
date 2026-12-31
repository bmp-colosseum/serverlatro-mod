-- Shop helpers: spotting stale shop rows, voicing the server's replies, the reroll price check, and a small sell fallback.
-- The shop screen itself is lib/render/shop.lua and its parts.
--
-- Technical notes:
-- After W3 the renderer (lib/render/shop.lua) owns the shop's native objects. This module keeps the shop row fingerprints, the reply
-- voicing (play_reply / voice_reply), relink_shop, revive_shop_buttons, the reroll price assert, and the reduced legacy sell_card add-on
-- the renderer hands down to (when the view is held, a reorder is in flight, or the card is unstamped / hidden).
-- Written as a function that receives (S, F, ctx) and returns its table; see lib/transport.lua.

return function(S, F, ctx) --@wrap
local log, ServerDriven, messages = ctx.log, ctx.ServerDriven, ctx.messages --@wrap
local edition_table, pack_center_key = messages.edition_table, messages.pack_center_key --@wrap
local M = {} --@wrap

-- Pure: the price the Reroll button must show = the server's view.rerollCost (Chaos the Clown folds its free rerolls into it live).
-- nil when the view has none (not a shop view / no number): native's own price stands then. Never reads native state.
local function reroll_price_of(view)
	if type(view) ~= "table" or view.phase ~= "SHOP" then return nil end
	local cost = tonumber(view.rerollCost)
	if cost == nil or cost < 0 then return nil end
	return cost
end
M.reroll_price_of = reroll_price_of

-- Render the server's reroll price into native's field (idempotent). Called by the calculate_reroll_cost add-on below (and the
-- renderer), so native's own recomputation (it never sees Chaos's free reroll) cannot win.
function F.assert_reroll_cost()
	if not (S.ONLINE and G and G.GAME and G.GAME.current_round) then return false end
	local cost = reroll_price_of(S.VIEW)
	if cost == nil then return false end
	G.GAME.current_round.reroll_cost = cost
	ServerDriven.hit("shop.reroll_cost")
	return true
end

-- Revive a shop card's one_press buttons after a SERVER rejection: the click already permanently
-- disabled the UIElement (engine/ui.lua one_press -> disable_button; only native's own failure path
-- clears it). Rebuild the price/buy UI fresh (native's create_shop_card_ui, deferred 0.43s) so the
-- card is buyable again instead of dead for the rest of the visit.
-- The shop buttons create_shop_card_ui makes on a card (UI_definitions.lua:863-871). Every caller that builds them again clears the
-- old ones first through this ONE function: building over them overwrote card.children.* and left the old boxes alive (the census
-- found a hidden buy_and_use box piling up per refused buy).
function F.clear_shop_buttons(card)
	if not (card and card.children) then return end
	for _, k in ipairs({ "buy_button", "buy_and_use_button", "price" }) do
		if card.children[k] then pcall(function() card.children[k]:remove() end); card.children[k] = nil end
	end
end

function F.revive_shop_buttons(card)
	pcall(function()
		if not card then return end
		F.clear_shop_buttons(card)
		if rawget(_G, "create_shop_card_ui") then create_shop_card_ui(card) end
	end)
end

-- OWNED VOUCHERS (full-state L6b): G.GAME.used_vouchers mirrors VIEW.ownedVouchers, the vouchers the server's run has
-- redeemed (deck-start vouchers included). Native reads that table for the Run Info vouchers tab (UI_definitions.lua:3426
-- -3437), the boss-reroll button's Retcon / Director's Cut check (button_callbacks.lua:2786) and the pool exclusion
-- (common_events.lua:1990); it was only ever filled by native's own redeem (card.lua:1822), so a voucher the server
-- granted any other way never showed. Keys go through messages.native_key (the server's v_overstock is native's
-- v_overstock_norm). Written on diff only; a key the server does not list is dropped (a rejected redeem).
function F.render_owned_vouchers(view)
	pcall(function()
		view = view or S.VIEW
		if not (S.ONLINE and view and type(view.ownedVouchers) == "table" and G and G.GAME and G.GAME.used_vouchers) then return end
		local want = {}
		for _, v in ipairs(view.ownedVouchers) do want[messages.native_key(v.key)] = true end
		local used = G.GAME.used_vouchers
		local stale = {}
		for k in pairs(used) do if not want[k] then stale[#stale + 1] = k end end
		for _, k in ipairs(stale) do used[k] = nil end
		for k in pairs(want) do if used[k] ~= true then used[k] = true end end
	end)
end

-- L6c fill from server actions.shop: the Next Round button follows the server's actions.canProceed. Next Round has no callback
-- (UI_definitions.lua:696), so apply_view writes that one element. The other shop buttons (reroll / buy / redeem / open /
-- sell) are the renderer's (lib/render/shop.lua); this module no longer add-ons them.
function F.render_actions_shop(view)
	local a = messages.actions_of(view)
	if not (a and G and G.shop) then return end
	-- While a pack is open the server's canProceed=false is real, but vanilla never greys Next Round: the shop just
	-- slides away and back, so greying the still-visible button flickers grey -> green. Leave native's button alone
	-- then (the server still refuses a proceed mid-pack). The pack is known server-side (view.openPack).
	if view.openPack ~= nil then return end
	for _, e in ipairs(F.find_buttons(G.shop, "toggle_shop")) do F.button_follow(e, a.canProceed) end
	ServerDriven.hit("actions.shop")
end

-- the lifecycle contexts (shop / run / match actions and pushes) play the server's stream through the event player.
-- F.play_reply(r, view, pre_view, opts)  `r` = an accepted reply (or a decoded push): its `steps` / `events` are the stream.
--     Takes in `view` (the reply's own, never native) as state, animation step lists the stream (pure) and emits it synchronously behind the native
--     events the caller already queued; the player's drain applies the view after them (no timer). `pre_view` is the view the action was sent against (captured before send_action).
--     opts.kind "action" (default) | "push"; opts.bought (the press moved a shelf card, free or not: its CREATED is dropped), opts.native_eased = "buy" | "sellJoker" | "sellConsumable" | "reroll" | "rerollBoss" |
--     "cashOut" (or true): the caller's native step already eases the price / sale value / reroll cost, so the money baseline is the
--     pre-view's money moved by it (F.native_money_delta, opts.native_index = the 0-based row), never a native-derived number;
--     opts.only_stream: a handler that never applied the view before plays only when there is a stream to voice; opts.deferred: a
--     stream-less reply still goes through the player so its drain applies the view after native (buy, sell). Otherwise a
--     stream-less reply applies the view NOW (the old immediate behaviour). Returns true when the player
--     voiced it; false when nothing was played or no player is loaded / the planner threw (the view then applies behind
--     native's queue, still without a timer; the caller keeps any native money render).
local function stream_of(r, kind)
	return { entries = (r and type(r.replay) == "table") and r.replay or {}, events = (r and type(r.events) == "table") and r.events or {}, kind = kind }
end
-- A stream is worth playing when it has steps entries or an event the cleanup / apply_view does NOT already render. Every
-- accepted reply and push carries the ViewDiff's net events (MONEY whenever money moved, CHANGED for a stamp),
-- and those are what the money cleanup and the view apply render: they alone are not a stream.
local APPLY_RENDERED = { MONEY = true, CHANGED = true }
local function stream_has(stream)
	if type(stream) ~= "table" then return false end
	if type(stream.entries) == "table" and #stream.entries > 0 then return true end
	for _, ev in ipairs(type(stream.events) == "table" and stream.events or {}) do
		if type(ev) == "table" and not APPLY_RENDERED[ev.kind] then return true end
	end
	return false
end
-- Take in the view after the events already queued (an immediate non-blocking event); inline when there is no event manager.
-- `view` is the view the stream being played belongs to (captured when it started): a newer view renders itself through its own stream.
local function apply_view_after(view)
	local function fire()
		if S.ONLINE and view ~= nil and S.VIEW == view then pcall(F.apply_view, view) end
		return true
	end
	if G and G.E_MANAGER and Event then
		F.bb_event(Event({ trigger = "immediate", blocking = false, func = function() return fire() end }))
	else
		fire()
	end
end
-- The Asteroid LAUNCH (ASTEROIDS -n, played by the opponent's held count on entering a PvP blind) belongs to the blind's first draw, not to
-- the moment its push lands: BMP plays it inside update_draw_to_hand, after the blind is set up and before vanilla's draw events
-- (MultiplayerPvP ui/game/game_state.lua:6-50). The push's launch ops are held out of the stream and emitted by one event that waits for
-- the draw state; it queues them ahead of the renderer's deal (the deal is queued from the state handler, a step after this event runs).
--   CLASS: a pushed effect animation plays when its message lands, not at the screen moment it belongs to.
local DRAW_STATES = { "DRAW_TO_HAND", "SELECTING_HAND" } -- a launch that missed the draw (the deal already ran) still plays, late, never lost
local function split_out_launch_steps(ops)
	local rest, launch = {}, {}
	for _, op in ipairs(ops) do
		if op.asteroid == "launch" then launch[#launch + 1] = op else rest[#rest + 1] = op end
	end
	return rest, launch
end
-- Level changes that a PUSH delivers while a launch of OUR OWN waits for its draw (the opponent's Asteroids delevelling our hands, pushed the
-- moment they launched) are parked and played by that launch's event, right behind the launch: the holder's launch readout is the earlier
-- effect animation, the level-down the later one (BMP: the Asteroid is used, then the levels drop). HOLD is the one record of a waiting launch
-- ({ levels = parked level ops }); the launch's event owns it: it emits the launch, then the parked levels, then clears it. There is no
-- counter: a reset (on_leave / on_reauth) drops HOLD and the event, which holds its own table, retires at its next run; the event is
-- no_delete so clear_queue never strands a parked level. The decision cannot come from the VIEW: ClientView carries no held-Asteroid count
-- (only the ASTEROIDS steps step of the push does), so "a launch waits" is known only from having received that push.
--   CLASS: a pushed level effect animation played on landing while an earlier effect animation of the same screen still waited for its moment (same as above).
local HOLD, EPOCH = nil, 0
local function wait_for_animation_reset() HOLD = nil; EPOCH = EPOCH + 1 end
if ctx.on_leave then ctx.on_leave(wait_for_animation_reset) end
if ctx.on_reauth then ctx.on_reauth(wait_for_animation_reset) end
-- The hands whose level effect animation is parked: render_hand_levels (apply_view) leaves their native level alone until the effect animation writes it.
function F.held_level_hand(row)
	if not HOLD then return false end
	for _, op in ipairs(HOLD.levels) do
		if op.name == row.display or op.hand == row.hand or op.hand == row.display then return true end
	end
	return false
end
-- True while the game is on a screen before the blind's first draw (select / shop / round eval; NEW_ROUND is the END of a round in vanilla, never a pre-draw screen).
-- Reads native G.STATE only to decide WHEN to animate, never what happened (the native-state rule).
local PRE_DRAW_STATES = { "BLIND_SELECT", "SHOP", "ROUND_EVAL" }
local function before_first_draw()
	if not (G and G.STATES and G.STATE ~= nil) then return false end
	for _, name in ipairs(PRE_DRAW_STATES) do if G.STATES[name] ~= nil and G.STATES[name] == G.STATE then return true end end
	return false
end
local function wait_for_animation_launch(launch, view, no_handoff)
	local Ev = rawget(_G, "Event")
	if not (Ev and G and G.E_MANAGER) then
		local pl0 = rawget(F, "player")
		if pl0 and pl0.emit and #launch > 0 then pl0.emit(launch, no_handoff and { no_handoff = true, no_apply = true } or { no_apply = true }) end
		return
	end
	local epoch = EPOCH
	HOLD = HOLD or { levels = {} }
	-- not a `slatro`-marked event: a waiting launch must not count as a mod event in flight (it waits for the blind to be drawn)
	G.E_MANAGER:add_event(Ev({ trigger = "immediate", blocking = false, blockable = false, no_delete = true, func = function()
		if EPOCH ~= epoch then return true end -- a reset retired this hold
		local pl = rawget(F, "player")
		local live = S.ONLINE and S.VIEW and S.VIEW.phase == "BLIND_ACTIVE" -- else the blind is gone: nothing to launch into
		if live then
			local st = G.STATE
			local drawing = false
			for _, name in ipairs(DRAW_STATES) do if G.STATES and G.STATES[name] == st then drawing = true end end
			if not drawing then return false end
			if pl and pl.emit and #launch > 0 then pcall(pl.emit, launch, { no_apply = true, no_handoff = true }) end
		end
		local parked = HOLD and HOLD.levels or {}
		HOLD = nil
		if S.ONLINE and #parked > 0 and pl and pl.emit then pcall(pl.emit, parked, { no_apply = true, no_handoff = true }) end
		return true
	end }))
end
-- Splits the level ops out of a pushed stream's ops; they are parked in the waiting launch's HOLD.
local function split_out_level_steps(ops)
	local rest, levels = {}, {}
	for _, op in ipairs(ops) do
		if op.p == "level" then levels[#levels + 1] = op else rest[#rest + 1] = op end
	end
	return rest, levels
end
local function play_stream(stream, view, pre_view, no_handoff)
	if not (S.ONLINE and view) then return false end
	F.view_take_update(view) -- (a stale view is refused here; the drain's F.apply_view refuses it too)
	local pl = rawget(F, "player") -- the event player (serverlatro.lua); rawget: it is defined by the loader, not by a module
	if pl and pl.animation_steps and pl.emit then
		local okp, ops = pcall(pl.animation_steps_carried or pl.animation_steps, stream, view, pre_view)
		if okp and type(ops) == "table" then
			-- a pushed stream can carry the Asteroid launch (ASTEROIDS -n on entering the PvP blind): same rows as the use effect animation
			if F.asteroid_ops then ops = F.asteroid_ops(ops, stream.entries) end
			if view.inPvpBlind == true and view.phase == "BLIND_ACTIVE" then
				local launch
				ops, launch = split_out_launch_steps(ops)
				-- The opponent's push (their launch's level-down) that lands before OUR blind's first draw waits for that draw too, launch of
				-- our own or not: otherwise it plays on the select screen, before we are in the PvP blind.
				if #launch > 0 or (stream.kind == "push" and not HOLD and before_first_draw()) then
					wait_for_animation_launch(launch, view, no_handoff)
				end
			end
			if HOLD and stream.kind == "push" then -- only a push's levels wait; our own planets and level-ups play in place
				local levels
				ops, levels = split_out_level_steps(ops)
				for _, op in ipairs(levels) do HOLD.levels[#HOLD.levels + 1] = op end
			end
			pl.emit(ops, no_handoff and { no_handoff = true } or nil)
			return true
		end
		log.warn("[PLAYER] animation steps failed, applying the view without effect_animations: " .. tostring(ops))
	end
	apply_view_after(view)
	return false
end
-- The money baseline for an action whose NATIVE step already eases the sale / price / reroll cost (buy, sell, reroll): the
-- player's ease_dollars is relative, so planning from the true pre-view money would ease that amount twice. Server-vs-server
-- arithmetic from the PRE-VIEW: money moved by what native's step eases (the pre-view row's cost / sell value, the pre-view
-- reroll cost), so only the stream's DOLLARS entries ease on top and the player's cleanup corrects any remainder to the view.
-- native_money_delta is pure: (kind, pre_view, index) -> a signed amount, or nil when the pre-view lacks the field.
function F.native_money_delta(kind, pre_view, index)
	if type(pre_view) ~= "table" then return nil end
	local i = tonumber(index)
	local function row_of(list) return i ~= nil and type(list) == "table" and type(list[i + 1]) == "table" and list[i + 1] or nil end
	if kind == "buy" then
		local row = row_of(pre_view.shop)
		return row and tonumber(row.cost) and -tonumber(row.cost) or nil
	elseif kind == "sellJoker" or kind == "sellConsumable" then
		local row = row_of(kind == "sellJoker" and pre_view.jokers or pre_view.consumables)
		return row and tonumber(row.sellValue) or nil
	elseif kind == "reroll" then
		return tonumber(pre_view.rerollCost) and -tonumber(pre_view.rerollCost) or nil
	elseif kind == "rerollBoss" then
		local a = messages.actions_of(pre_view)
		return a and tonumber(a.bossRerollCost) and -tonumber(a.bossRerollCost) or nil
	end
	return nil
end
-- The server's CREATED event for a card the player's own press already moved is the press itself (vanilla's buy_from_shop / use_card
-- moved the very card, native's step already did it), not a second card to create: the player would materialize it again (whoosh1,
-- crumple, a juice) after the move. The server gives the owned card the uid its offer was shown with (a shop buy: RunShop.addFromShop,
-- a pack take: RunShop.addFromPack), so ONE rule drops it, by uid: the shop buy and the pack take (render/packs.lua) both call this.
--   CLASS: one server fact voiced twice, as the press's own move and as a create effect animation; the server gave the card two identities, now one.
-- Pure: (events, moved) -> a new list (the input is never touched); `moved` is a set { [uid] = true } of the uids the press moved.
function F.without_moved(events, moved)
	if type(events) ~= "table" then return {} end
	if type(moved) ~= "table" or next(moved) == nil then return events end
	local out = {}
	for _, e in ipairs(events) do
		if not (type(e) == "table" and e.kind == "CREATED" and e.uid ~= nil and moved[e.uid]) then out[#out + 1] = e end
	end
	return out
end
-- The uid set a BUY moved: the pre-view's shelf row at `index` (server-vs-server, captured before the press), or an empty set.
-- Pure: (pre_view, index) -> { [uid] = true }.
function F.bought_uids(pre_view, index)
	local rows = type(pre_view) == "table" and pre_view.shop
	local i = tonumber(index)
	local row = i ~= nil and type(rows) == "table" and rows[i + 1] or nil
	local set = {}
	if type(row) == "table" and row.uid ~= nil then set[row.uid] = true end
	return set
end
-- Pure: a buy whose stream is (after without_moved) only the net MONEY / CHANGED events, and whose money baseline (the pre-view moved
-- by the price native eased) already IS the view's money, has nothing for the player to voice.
function F.buy_has_nothing_to_voice(stream, pre_view_eased, view)
	if stream_has(stream) or type(pre_view_eased) ~= "table" or type(view) ~= "table" then return false end
	local a, b = tonumber(pre_view_eased.money), tonumber(view.money)
	return a ~= nil and b ~= nil and a == b
end
local FELL_BACK = {}
local function pre_native_eased(pre_view, view, entries, kind, index)
	if type(pre_view) ~= "table" or type(view) ~= "table" or tonumber(view.money) == nil then return pre_view end
	local copy = {}
	for k, v in pairs(pre_view) do copy[k] = v end
	local delta = F.native_money_delta(kind, pre_view, index)
	if delta ~= nil and tonumber(pre_view.money) ~= nil then
		copy.money = tonumber(pre_view.money) + delta
		return copy
	end
	-- the pre-view lacks the price field (or the kind has no per-row price, a cash-out): fall back to the view's money less
	-- the stream's own DOLLARS entries, so only those entries ease and the cleanup has nothing left
	if type(kind) == "string" and kind ~= "cashOut" and not FELL_BACK[kind] then
		FELL_BACK[kind] = true
		log.warn("[PLAYER] no pre-view price for " .. kind .. ": the money baseline falls back to the view's money")
	end
	local sum = 0
	for _, e in ipairs(entries or {}) do if e.kind == "DOLLARS" then sum = sum + (tonumber(e.amount) or 0) end end
	copy.money = tonumber(view.money) - sum
	return copy
end
function F.play_reply(r, view, pre_view, opts)
	opts = opts or {}
	local stream = stream_of(r, opts.kind or "action")
	-- the card the press moved is the press's own whether or not it cost money: a free buy (Coupon tag) has no easing to key on
	-- CLASS: the dedupe of a moved card keyed on the money easing (two decisions on one flag): a $0 buy voiced the card a second time (whoosh1 + crumple)
	if opts.native_eased == "buy" or opts.bought == true then stream.events = F.without_moved(stream.events, F.bought_uids(pre_view, opts.native_index)) end
	-- `pays`: no press, cash-out or other hand moves this reply's money on screen, so the player does, even when it is all the reply carries
	--   CLASS: a reply that only moved money counted as nothing to show, and a caller with no money render of its own left the old number up.
	local pays = opts.pays == true and type(view) == "table" and type(pre_view) == "table" and view.money ~= pre_view.money
	if not stream_has(stream) and not opts.deferred and not pays then
		if not opts.only_stream then F.apply_view(view) end
		return false
	end
	if opts.native_eased then pre_view = pre_native_eased(pre_view, view, stream.entries, opts.native_eased, opts.native_index) end
	if opts.native_eased == "buy" and F.buy_has_nothing_to_voice(stream, pre_view, view) then
		-- vanilla's buy_from_shop already moved the card and eased the price: nothing is left for the player to voice or cleanup, and its
		-- blocking drain would put a pass of its own between vanilla's move and vanilla's coin (the caller's own event applies the view)
		if S.ONLINE and view then F.view_take_update(view) end
		return true
	end
	-- every server-made card of the stream (CREATE / COPY: Perkeo's copy) is held back from the row fixes the screen until its own effect_animation
	-- spawns it; the hold is let go behind the stream's last effect_animation, or at once when nothing voiced it
	local held = {}
	for _, e in ipairs(stream.entries) do
		if type(e) == "table" and (e.kind == "CREATE" or e.kind == "COPY") and e.targetUid ~= nil and e.targetKey ~= nil then held[#held + 1] = e.targetUid end
	end
	if #held > 0 and F.wait_for_animation_creates then F.wait_for_animation_creates(held) else held = {} end
	local played = play_stream(stream, view, pre_view, opts.no_handoff == true)
	if #held > 0 then
		local function release() pcall(F.release_creates, held) end
		if played and G and G.E_MANAGER and Event then
			F.bb_event(Event({ trigger = "immediate", blocking = false, func = function() release(); return true end }))
		else
			release()
		end
	end
	return played
end
-- The ONE entry the lifecycle handlers (shop, run, match) call. true = the player voiced the stream, so it is the ONE money
-- author for this reply (its cleanup eases the money to the view); false = nothing was voiced, and the caller keeps (or queues)
-- native's own money render, never both.
function F.voice_reply(r, view, pre_view, opts) return F.play_reply(r, view, pre_view, opts) end


-- RELINK INTO THE SHOP (crash-reconnect M1b). A relaunched game was taken in onto a server run that is in the SHOP, with or without a
-- pack open over it (Full screen fix.relink -> kind "shop", or the pack scene of a SHOP view). The view is taken in WHOLE, as the server
-- sent it: no copy of it is ever made (a pack naming view stays the view in force; the pack screen waits for the shop's entrance). Go online from the server view, then send native to its shop state: the renderer
-- (lib/render/shop.lua) builds the shop from S.VIEW.shop / vouchers / packs, apply_view fixes the screen jokers,
-- consumables, vouchers and the buttons, money is the view's. The decision was made from the view alone; G.STATE is only
-- WRITTEN here (the screen to show), never read to decide. Idempotent. Calls no native step (no select / deal / proceed).
function F.relink_shop(view, relink_info)
	if type(view) ~= "table" or view.phase ~= "SHOP" then return false end
	if not F.view_take_update(view) then return false end -- a stale view (older than the one held) relinks nothing
	F.relink_reset()
	local gg = G and G.GAME
	if gg and type(view.money) == "number" then gg.dollars = view.money end
	if gg and relink_info and relink_info.on_deck and relink_info.states then -- the select screen after Next Round
		local st = {}
		for k, v in pairs(relink_info.states) do st[k] = v end
		gg.blind_on_deck = relink_info.on_deck
		gg.round_resets = gg.round_resets or {}
		gg.round_resets.blind_states = st
	end
	if G and G.STATES and G.STATES.SHOP then
		G.STATE, G.STATE_COMPLETE = G.STATES.SHOP, false -- update_shop builds the shop on its next frame
	end
	pcall(F.apply_view, view)
	ServerDriven.hit("shop.relink")
	F.logln("[RELINK] server phase SHOP -> shop screen (" .. #(view.shop or {}) .. " items, " .. #(view.vouchers or {}) ..
		" vouchers, " .. #(view.packs or {}) .. " packs, $" .. tostring(view.money) .. ")")
	return true
end

-- The sell guard is the renderer planner's pure view-only guard (lib/render/shop_diff.lua M.sell_guard): one copy, loaded here.
local ShopDiff
local function sell_guard(...)
	ShopDiff = ShopDiff or (ctx.load_lib("lib/render/shop_diff.lua"))
	return ShopDiff.sell_guard(...)
end

-- a gated source is installed only when the lovely patch(es) it rides on matched (BBR_LOVELY markers set at chunk
-- load). Returns the ServerDriven install closure: it raises (the report shows [INSTALL FAILED]) when a marker is missing. Read at install only.
local needs_patch = ctx.load_lib("lib/lovely_check.lua").needs_patch

function M.install() --@wrap
	ServerDriven.register("shop.relink", { kind = "write_server_value", target = "G.STATE (SHOP); Game.update_shop",
		desc = "after a relaunch into a server SHOP the game is online and sent to its shop screen, fed from the view's shop/vouchers/packs/money/rows" })
	-- Chaos the Clown / any reroll price the server owns: native's calculate_reroll_cost (called on a reroll, a new round, a joker add) recomputes
	-- the price from its own free_rerolls counter, which the mod's jokers never fill from server. While online the server's rerollCost is put straight
	-- back after it. Passes through untouched outside a shop view.
	ServerDriven.register("shop.reroll_calc", { kind = "write_server_value", target = "calculate_reroll_cost",
		install = needs_patch("shop.calculate_reroll_cost"),
		desc = "native's reroll price recompute is followed by the server's view.rerollCost" })
	-- lovely-w3 (lovely/shop.toml): the shop natives are gated at their header; the decisions below are ADD-ONS the gate's BB.<site>
	-- handler runs while online (a add-on answering nothing replaces the native, BB.PASS falls through to it, native_run(...) runs it).
	BB.round_add_on("calculate_reroll_cost", function(native_run, ...)
		local r = native_run(...)
		pcall(F.assert_reroll_cost)
		return r
	end)
	ServerDriven.register("actions.shop", { kind = "write_server_value", target = "toggle_shop button (Next Round)",
		desc = "the Next Round button greys from the server's actions.canProceed" })
	-- ServerDriven "hand.debuff": the server's per-card debuff flags (view.hand[].debuffed) drive the native hand cards' debuff, between
	-- full hand fixes the screen. Native is only a render target: the flags come from the reply's view, native's own flag is read only to
	-- skip a card that already agrees. Queued behind the reply's stream so the lift lands after its effect animations.
	ServerDriven.register("hand.debuff", { kind = "write_server_value", target = "Card:set_debuff (hand cards)",
		desc = "hand card debuff flags follow the server view after an action that changes them without a restamp (sell Verdant Leaf)" })
	local function render_hand_debuffs(view)
		if not (S.ONLINE and G and G.hand and G.hand.cards and view and view.hand) then return end
		local cards = {}
		for i, c in ipairs(G.hand.cards) do cards[i] = { uid = c.slatro_uid, debuff = c.debuff, stamp = c.slatro_debuff } end
		for _, step in ipairs(messages.debuff_changes(cards, view.hand)) do
			local c = G.hand.cards[step.index]
			if c then
				if step.flip and c.set_debuff then pcall(function() c:set_debuff(step.want) end) end
				c.slatro_debuff = step.want -- the stamp records what the server wants (hand.lua stamped_row)
				ServerDriven.hit("hand.debuff")
			end
		end
	end
	local function render_hand_debuffs_after(view)
		if G and G.E_MANAGER and Event then
			F.bb_event(Event({ trigger = "immediate", func = function() pcall(render_hand_debuffs, view); return true end }))
		else
			pcall(render_hand_debuffs, view)
		end
	end

	-- 5f) sell_card: map the sold card to its server row index (orders stay aligned: jokers and consumables are
	-- appended on buy, both sides remove the same index on sell). A joker sells through sellJoker, a consumable through
	-- sellConsumable; the server decides (eternal, cannotSellNow), native only animates the accepted sale.
	local SELL_ACTION = { joker = "sellJoker", consumable = "sellConsumable" }
	BB.round_add_on("sell_card", function(native_run, e)
		if S.ONLINE and S.CONN and e and e.config and e.config.ref_table then
			local card = e.config.ref_table
			local kind, area
			if card.area == G.consumeables then kind, area = "consumable", G.consumeables
			elseif card.area == G.jokers and ((card.ability and card.ability.set == "Joker") or card.slatro_hidden) then
				-- a face-down Amber Acorn stand-in sells like a joker: the row is in the server's slot order, so its index is the slot
				kind, area = "joker", G.jokers
			end
			if kind then
				if kind == "joker" and F.joker_reorder_out and F.joker_reorder_out() then
					-- the index below would be read against an order the server has not agreed to yet (and may refuse): hold the
					-- click and let the player press again once the reorder is answered
					F.popup("SYNCING - TRY AGAIN", G.C.RED)
					if e then e.disable_button = nil end
					return
				end
				local idx
				for i, c in ipairs(area.cards) do if c == card then idx = i - 1; break end end
				if idx ~= nil then
					local pre_view0 = S.VIEW -- the view the sell was sent against; a queued press gets its dequeue view from opts.before
					-- every sell queues behind a held action, its guard reading the first reply's view.
					local rows0 = pre_view0 and (kind == "joker" and pre_view0.jokers or pre_view0.consumables)
					local row0 = rows0 and rows0[idx + 1]
					local want_uid, want_n = row0 and row0.uid, rows0 and #rows0
					local iopts = { e = e, label = SELL_ACTION[kind], still_valid = function() return card.area == area end,
						queue = true, before = function(view) return view end,
						guard = function(view) return sell_guard(view, kind, idx, want_uid, want_n) end }
					F.action(SELL_ACTION[kind], ',"index":' .. idx, function(r, _, pre)
						local pre_view = pre or pre_view0
						if not (r and r.accepted) then
							F.logln("sell REJECTED " .. kind .. " idx " .. idx .. ": " .. F.fail_log(r))
							F.popup("CAN'T SELL: " .. string.upper(F.fail_text(r)), G.C.RED)
							e.disable_button = nil
							return -- block native sell (e.g. eternal)
						end
						F.logln("sell -> server sold " .. kind .. " " .. idx)
						-- NATIVE FIRST: native's sell removes exactly the clicked card -- but it's event-deferred
						-- (juice 0.2s -> dissolve ~0.7s; the card stays in its row meanwhile). Applying the
						-- post-sell view before/during that made the screen fixer shift-restamp every remaining
						-- card and dissolve the LAST one, then re-materialize the "missing" one -- the sell
						-- "freak-out". So: sell natively (coin sound, dissolve, ease_dollars), sync VIEW, then the reply's
						-- stream (Luchador's Disabled!, an Invisible Joker's COPY, ...) plays behind native's events and the
						-- view applies at the player's drain, after the dissolve (no timer, no money snap: the cleanup covers it).
						-- The server accepted the sale: mark the card so the row screen fixers leave native's dissolve alone
						-- (render/rows.lua game_is_removing). A mod-set marker, never a native field (engineering.md).
						card.slatro_selling = true
						native_run(e)
						pcall(F.bb_sentinel) -- the dissolve's own events are native's: the marker runs behind them
						F.view_take_update(r.view)
						F.voice_reply(r, r.view, pre_view, { native_eased = SELL_ACTION[kind], native_index = idx, deferred = true })
						-- A sold Joker can lift a boss debuff (Verdant Leaf, BMP/vanilla bl_final_leaf): the sell reply carries only the
						-- MESSAGE effect animation, no restamp, and apply_view renders no hand rows, so the hand cards stayed debuffed until the render
						-- pass. Render the reply view's per-card debuff flags behind the stream (the same queue the player drains on).
						if kind == "joker" then render_hand_debuffs_after(r.view) end
					end, iopts)
					return
				end
			end
		end
		return BB.PASS
	end)
end --@wrap
return M --@wrap
end --@wrap
