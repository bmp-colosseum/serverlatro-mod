-- Part of lib/render/packs.lua: the pack screen's life: open, close, reopen after a refused close, rebuild after a reconnect.
--
-- Technical notes:
-- Covers open (vanilla's Card:open fed from the view), close (vanilla's end_consumeable called), reopening after a refused close, and the
-- reconnect rebuild (scene) / tag-pack adoption. Owns the screen state's reset on leave (W.resets). Called from packs_press, packs_ops
-- and the gates in packs.lua. Exports on W. Never decides whether a pack closes or opens: the reply's steps and the view do.
return function(S, F, ctx, M, W)
local log = ctx.log
local Core = W.Core
local ev, renderer, phase_state, real_now, owned, state = W.ev, W.renderer, W.phase_state, W.real_now, W.owned, W.state
local arm_shown, fresh_pack_card = W.arm_shown, W.fresh_pack_card

W.resets[#W.resets + 1] = function() if W.HOLD then W.HOLD.state = "cancel" end; W.SCREEN = nil; W.LAST_OPENED = nil; W.CLOSING = nil; W.taken = { taken = false }; W.retiring = setmetatable({}, { __mode = "k" }) end

-- ---- the screen: open / close ------------------------------------------------------------------------------------------------------
-- OPEN the screen for `view.openPack`. `card` = the booster Card (a shelf pack the player pressed, or a card native is opening); nil =
-- a fresh one. `cost` = the price the open eases (Core.open_cost of the PRE view; nil / 0 = a free open). Idempotent for the same pack: a
-- second request for the screen already shown does nothing.
-- The open itself is vanilla's Card:open (card.lua), run through its gate with its inputs FED from the view: cost (the money effect animation:
-- juice_up + ease_dollars(-cost) at 0.2, or delay(0.2) when free), ability.extra (one create-loop slot per server item), and each slot's
-- card (slot_card). Native does stop_use, the opening / hover flags, booster_obj, SMODS.OPENED_BOOSTER, G.STATE, the explode at 0.4, the
-- create + start_materialize at 1.3 * sqrt(GAMESPEED) and the emplace. Its one decision, pack_choices, is overwritten from the view.
--   CLASS: a hand-typed copy of a vanilla presentation function (the open's state writes, explode, money effect animation): the function is called.
-- The price of an open whose native Card:open did not run to its money effect animation (it raised before card.lua's ease_dollars, or the screen
-- was never opened) is NOT eased here: native_open reports whether the charge line ran, and the press's reply is voiced from a baseline that holds
-- the price only when it did (packs_press press_open), so the reply's normal money voicing eases it exactly once, never twice, never missing.
--   CLASS: a second money author for the open (a mod ease beside native's effect animation).
-- The open's reply when its entries answer vanilla's open_booster walk (Hallucination): { steps, view, before, events }, taken at the reply and
-- active around the ONE native Card:open call, where card.lua :2134 raises the context. Native state is never asked: the reply says who answers.
--   CLASS: a joker's words on an open said by the player's own stream at the wrong effect animation (0.98 emplace, no text) instead of vanilla's walk.
-- W.OPEN_WALK (the walk above) and W.OPENING (the booster whose native Card:open this module is running, set only across that one
-- synchronous call: the card_open add-on lets exactly that call through) are the shared state, declared in packs.lua.
-- The wait of a shelf open's explode event (lovely packs.open_wait): Card:open runs in the PRESS frame (BB.pack_open), as vanilla's does, and
-- only what the player cannot know (the pack's contents, the open_booster joker answers) waits, in vanilla's own queue, for the openPack
-- reply. { card, state = "wait" | "go" (the reply built the screen) | "cancel" (refused / left) }, consumed by the event that sees it.
--   CLASS: an open held back for the reply as a whole (header, sounds, state change a frame late) instead of only its secret.
-- native Card:open, CALLED with the card_open add-on letting exactly this call through and the server's price and pick count registered for
-- it (F.with_charge: the patched lines of lovely/packs.toml ask for them; card.cost is never written). Returns pcall's ok, err and whether
-- native's charge line ran (the price was eased by native's own effect animation).
local function native_open(card, price, picks)
	W.OPENING = card
	local ok, err, paid = W.with_charge(card, price, picks, function() card:open() end)
	W.OPENING = nil
	if ok then -- the three patched lines ran in that call: a missing marker is a patch miss (deferred check, once)
		W.check_markers({ ["packs.charge_gate"] = true, ["packs.picks"] = true, ["packs.charge"] = (tonumber(price) or 0) > 0 or nil })
	end
	return ok, err, paid
end
-- open_screen(view, card, cost, on_paid) returns opened, paid: opened = the screen is (or, behind a close in flight, will be) up; paid = native's own
-- charge line ran for the price (so the reply's money voicing starts from the price already eased). A chained open that waits for a close answers
-- true, nil: whether it paid is not known yet, and `on_paid(paid)` is called ONCE when the waiter's open has run (with false when that open
-- stopped at one of the guards below or never reached native's charge line), so the caller voices the price exactly once on every path.
--   CLASS: a second copy of "did it pay" (a guess made before the open ran) outliving the call; the waiter reports the real result.
local open_screen
function open_screen(view, card, cost, on_paid, rebuild)
	local animation_steps = Core.animation_steps_open(view)
	if animation_steps == nil then return false, false end
	-- The pack this screen already opened and CLOSED (no screen up, same server identity): a view that still lists it is older than the close
	-- (the skip's reply is in flight; an earlier press's reply view was taken in after the skip press) and opens nothing, whoever asks: the
	-- view adoption, a pick's tail sync, a close waiter, a native open. Only a refused close and a relink take the fact back (reopen).
	--   CLASS: "the view lists a pack and no screen is up" (a level, against this module's own screen) answered as "open it" by each caller
	--   of open_screen; a view older than the player's own outstanding press then rebuilt what that press closed. The edge is the server's,
	--   by pack identity (Core.is_known_pack), and it is asked here once, for every caller.
	if W.SCREEN == nil and Core.is_known_pack(W.LAST_OPENED, view) then
		M.stats.stale_opens = (M.stats.stale_opens or 0) + 1
		return false, false
	end
	-- a pack chained behind a close (one reply closes A and opens B, by any path: the animation steps's open op, the view adoption, a native open
	-- the tag watcher asked for) opens when native's end_consumeable is over: it reads G.booster_pack and the fx globals at EVENT time,
	-- and writes G.STATE from PACK_INTERRUPT, so a B built meanwhile would be torn down and its state overwritten
	if W.CLOSING then
		local cl = W.CLOSING
		cl.waiters[#cl.waiters + 1] = function()
			local _, paid = open_screen(view, card, cost, on_paid, rebuild) -- the view this open was asked with, never a newer S.VIEW
			if paid ~= nil and on_paid then on_paid(paid == true) end -- paid == nil: it waited again behind another close, which calls on_paid itself
		end
		return true, nil
	end
	if W.SCREEN and W.SCREEN.animation_steps and W.SCREEN.animation_steps.key == animation_steps.key then
		local same = #W.SCREEN.animation_steps.items == #animation_steps.items
		for i, it in ipairs(animation_steps.items) do if not (W.SCREEN.animation_steps.items[i] and W.SCREEN.animation_steps.items[i].uid == it.uid) then same = false end end
		if same then return false, false end
	end
	local pack = card or fresh_pack_card(animation_steps)
	if not pack then log.warn("[PACKS] no booster card for " .. tostring(animation_steps.key)); return false, false end
	W.LAST_OPENED = animation_steps
	W.SCREEN = { animation_steps = animation_steps, pack = pack, cards = {}, built = false, view = view, optimistic = {}, cost = tonumber(cost) or 0 }
	W.own(W.SCREEN, pack, animation_steps.key, animation_steps.key)
	M.stats.opens = M.stats.opens + 1
	local now
	W.taken, now = Core.take(W.taken, true)
	if now then
		F.logln("[RENDER] phase owned: packs (" .. tostring(view.phase) .. ", " .. tostring(animation_steps.key) .. ", " .. #animation_steps.items
			.. " items, picks " .. tostring(animation_steps.picks) .. (animation_steps.deals_hand and ", deals hand" or "") .. ")")
	end
	F.logln("[PACK] open " .. tostring(animation_steps.key) .. " items=" .. #animation_steps.items .. " picks=" .. tostring(animation_steps.picks) .. " cost=" .. tostring(W.SCREEN.cost))
	-- what the open press's use_card would have written before Card:open (button_callbacks.lua use_card: PACK_INTERRUPT, the screens
	-- behind slid away); from the view, since the press is answered by the action and native's use_card never runs
	local gg = G.GAME
	if gg and gg.PACK_INTERRUPT == nil then gg.PACK_INTERRUPT = phase_state(view) end
	pcall(function()
		-- a screen behind the pack slides down out of view: its resting y is kept in offset.py (what the close restores), once
		local function slide_away(screen, drop)
			local off = screen and screen.alignment.offset
			if off and not off.py then off.py, off.y = off.y, G.ROOM.T.y + drop end
		end
		if G.booster_pack == nil then slide_away(G.blind_select, 39) end
		slide_away(G.shop, 29)
	end)
	-- the fills from server, then native's open. A shelf pack's native Card:open already ran at the press (BB.pack_open, HOLD): its explode event waits for
	-- this screen, so only the fills from server the contents need are written here, then the wait is released. Every other open (a tag pack, a
	-- reconnect, a chained pack: the view is known when it starts) runs Card:open here, once, with the same fills from server.
	local early = W.HOLD ~= nil and W.HOLD.card == pack and W.HOLD.state == "wait"
	if pack.ability then pack.ability.extra = Core.pack_extra(#animation_steps.items, gg and gg.modifiers and gg.modifiers.booster_size_mod) end
	local paid = false
	local walk, jc = W.OPEN_WALK, F.joker_calc
	W.OPEN_WALK = nil
	if walk and jc then jc.arm_native("open_booster", walk.replay, walk.view, walk.before, walk.events) end
	if early then
		-- the pack UI native built at the press sized its area from the center's count: the server's count is the area's
		pcall(function()
			local size = math.max(1, #animation_steps.items)
			if G.pack_cards and G.pack_cards.config then G.pack_cards.config.card_limit = size end
		end)
		W.HOLD.state = "go"
	else
		local ok, err, did_pay = native_open(pack, W.SCREEN.cost, Core.choices(animation_steps.picks))
		paid = did_pay == true
		-- the walk ends where vanilla's raise does (lovely calc.open_booster_done, inside Card:open's explode event, behind the pack cards' create)
		if not ok then
			log.warn("[PACKS] native Card:open failed for " .. tostring(animation_steps.key) .. ": " .. tostring(err))
			arm_shown(W.SCREEN) -- no create loop will run: the screen is ready with nothing, so Skip arms
		end
	end
	-- A pack card this module made itself (no card was handed in: a tag pack the view adoption or an open op opens) takes the entrance vanilla's
	-- tag body gives its pack right behind use_card, `card:start_materialize()` (tag.lua:218-219): the dissolve-in and its whoosh + crumple.
	-- The pop's own func opens the same pack through F.open_tag_pack_now WITH that line, so whichever opener reached the view first decided
	-- whether the pack was heard arriving. A scene rebuilt from the view (a reconnect, a refused close reopened) is not an arrival.
	--   CLASS: two builders of one tag pack, only one of which ran vanilla's entrance; the sound hung on which one got there first.
	if card == nil and not rebuild and not early then pcall(function() F.materialize(pack) end) end
	-- the pick count is native's own line (G.GAME.pack_choices in Card:open), answered by BB.pack_picks from the server's number
	return true, paid
end
M.open_screen = open_screen

-- CLOSE the screen by CALLING vanilla's G.FUNCS.end_consumeable (button_callbacks.lua:2610-2676, the close skip_booster and the last pick
-- both end in): the particles fade, the UI leaves, the pack hand returns to the deck (draw_from_hand_to_deck), the screen behind slides back
-- and G.STATE returns from PACK_INTERRUPT. The decisions around it stay the server's and are fed or gated, never retyped:
--   * WHETHER the pack closes is the reply's (Core.animation_steps_pick / animation_steps_skip put the close op in the ops); this module is the only caller.
--   * the state it returns to is PACK_INTERRUPT, written here from the VIEW's phase just before the call (never a G.STATE captured at open).
--   * its save_run is gated off while online (lovely/run.toml run.save_run), its tag effects by the fork's apply_to_run_tag, and its
--     ending_booster context reaches no native calculate (server jokers have none).
--   CLASS: a second source of truth for "which screen is behind the pack" (a G.STATE captured at open, then a STATE_COMPLETE reset that made
--   native rebuild the screen over the live one): the phase comes from the view and the completion flag is only cleared for a screen that
--   was never built behind the pack (a reconnect into a pack).
--   CLASS: a hand-typed copy of vanilla's close (the fade, the UI exit, the hand return, the state restore): the function is called.
-- A pack CHAINED in the same reply (one reply closes A and opens B) opens AFTER the native close is over (CLOSING.waiters): end_consumeable
-- reads G.booster_pack and the sparkle / star / meteor globals at EVENT time, so a B whose UI was already built would be removed by A's close.
-- A's close is a fraction of a second; the order is the one a player sees (A leaves, then B comes), and native's close runs unmodified.
--   CLASS: two screens' teardown and build sharing the G.booster_pack globals at once: they never overlap.
M.closing = function() return W.CLOSING ~= nil end
-- The pack screen still owns what it dealt (the Arcana / Spectral hand) from the moment it opens until native's close is over: while it is
-- showing OR closing, a hand card in G.hand is the pack's, on its way back to the deck, never a card the server dropped. The screen-clean
-- cleanup waits on this (a pick's reply is taken in, and its view already has an empty hand, BEFORE the close starts).
--   CLASS: two owners of the pack's hand cards: the cleanup judged them by the view alone in the gap between the reply and the close, and
--   removed cards that were about to fly back into the deck. One rule now: the pack screen owns its hand until its close is over.
M.holds_hand = function() return W.SCREEN ~= nil or W.CLOSING ~= nil end


-- ---- ownership: what the pack screen created, removed by what created it ---------------------------------------------------------------
-- W.OWNED = { { obj, uid, key, sc } ... }: the booster card (open_screen) and every item card (slot_card, packs_build.lua) this module made,
-- recorded when it made them. A card handed to another owner (taken to a row / the deck / used) is released (W.disown), so the ledger is only
-- ever "what this screen still owns". Teardown reads the ledger, never native state and never the view.
--   CLASS: the pack close did not tear down what it created, so render junk outlived the screen; the creator now removes by its own record.
local function own(sc, obj, uid, key)
	if obj == nil then return end
	for _, r in ipairs(W.OWNED) do if r.obj == obj then return end end -- idempotent: a card returned to the pack (a refused pick) is re-owned once
	do W.OWNED[#W.OWNED + 1] = { obj = obj, uid = uid, key = key, sc = sc } end
end
local function disown(obj)
	for i = #W.OWNED, 1, -1 do if W.OWNED[i].obj == obj then table.remove(W.OWNED, i) end end
end
-- remove every owned object of `sc` (nil = all); answers the entries that were still alive ({ area, uid, key, why }), and drops the records
local function teardown_owned(sc, why)
	local out = {}
	for i = #W.OWNED, 1, -1 do
		local r = W.OWNED[i]
		if sc == nil or r.sc == sc then
			table.remove(W.OWNED, i)
			if type(r.obj) == "table" and not (r.obj.removed or r.obj.REMOVED) then
				pcall(function() r.obj:remove() end)
				out[#out + 1] = { area = "packs", uid = r.uid, key = r.key, why = why }
			end
		end
	end
	return out
end
W.OWNED = {}
W.resets[#W.resets + 1] = function() W.OWNED = {}; W.RELINK = nil end
W.own, W.disown, W.teardown_owned = own, disown, teardown_owned

-- native's close is over (its last event cleared PACK_INTERRUPT): the writes native does not make, then whoever waited for it
local function finish_close(cl, sc)
	-- everything the screen created leaves with it: native's booster UI / fx still held (a close let go late), the pack area, and every card
	-- or booster this module recorded. An entry native's own close already removed is not alive and is not reported.
	for slot, obj in pairs(cl.held) do
		if type(obj) == "table" and not (obj.removed or obj.REMOVED) then pcall(function() obj:remove() end) end
		if G[slot] == obj then G[slot] = nil end
	end
	if cl.area ~= nil and not (cl.area.removed or cl.area.REMOVED) then pcall(function() cl.area:remove() end) end
	teardown_owned(sc, "pack close")
	-- native removes the pack UI with its card area but leaves the G.pack_cards global pointing at the removed area: the next pack builds its own
	if cl.area ~= nil and G.pack_cards == cl.area then G.pack_cards = nil end
	local view = cl.view -- the view the close was started with (CLASS: a deferred step reads the view its sequence animates, not the newest)
	-- only a screen that does not exist (a reconnect into a pack: nothing was ever built behind it) is left to native's build-once; the
	-- completion flag of a screen that IS behind the pack stays set, or native would rebuild it over the live one
	local behind = type(view) == "table" and ((view.phase == "SHOP" and G.shop) or (view.phase == "BLIND_SELECT" and G.blind_select))
	if not behind and phase_state(view) then G.STATE_COMPLETE = false end
	if SMODS then SMODS.OPENED_BOOSTER = nil end
	if W.CLOSING == cl then W.CLOSING = nil end
	-- the close is over: the pile's one writer runs against the taken in view (during the close it held the deck minus the cards still in the hand)
	do local rn = renderer(); if rn and rn.sync_pile then pcall(rn.sync_pile) end end
	for _, fn in ipairs(cl.waiters) do
		local ok, err = pcall(fn)
		if not ok then log.warn("[PACKS] a screen waiting for the close failed: " .. tostring(err)) end
	end
end

-- `call` replaces the end_consumeable call when the close is vanilla's own skip_booster (it raises skipping_booster, then calls end_consumeable)
-- `replied` = the server has answered the press this close belongs to (a pick's close always has: BB.pack_close parks it until then; a
-- skip closes at its press, the player's own act)
local function close_screen(delayfac, call, replied, view)
	local fac = delayfac or 1 -- end_consumeable's delayfac: 0.2 after a pick, 1 after a skip (button_callbacks.lua:2610)
	local sc = W.SCREEN
	W.SCREEN = nil
	local now
	W.taken, now = Core.take(W.taken, false)
	M.stats.closes = M.stats.closes + 1
	F.logln("[PACK] close " .. tostring(sc and sc.animation_steps and sc.animation_steps.key) .. " delayfac=" .. tostring(fac) .. " replied=" .. tostring(replied == true))
	-- the objects native's close will tear down, captured now: its removal events null each G.* slot only when they run (the booster UI at
	-- 0.2*fac, the fx at 1*fac, a separate non-blockable timer that starts at creation), so "over" means none of them is still held
	local cl = { view = view, waiters = {}, t0 = real_now(), area = G.pack_cards, polls = 0, held = {
		booster_pack = G.booster_pack, booster_pack_sparkles = G.booster_pack_sparkles,
		booster_pack_stars = G.booster_pack_stars, booster_pack_meteors = G.booster_pack_meteors } }
	W.CLOSING = cl
	pcall(function()
		-- the departing UI's Skip button is inert from now on (native's can_skip_booster would re-arm a fading button)
		if G.booster_pack then W.retiring[G.booster_pack] = true end
		-- what is left of the pack leaves WITH its area (end_consumeable: G.booster_pack:remove() takes G.pack_cards and its cards)
		for _, c in ipairs((G.pack_cards and G.pack_cards.cards) or {}) do c.slatro_retired = true end
	end)
	local gg = G.GAME
	local st = phase_state(view)
	if gg then
		if st then
			gg.PACK_INTERRUPT = st
		else
			-- the view has no screen behind the pack: the warn is the outcome. native's close still has to finish, so it is handed the state
			-- the game is already in (a return to itself: it writes no screen of its own choosing)
			log.warn("[PACKS] close: no screen behind the pack for phase " .. tostring(view and view.phase) .. "; G.STATE is left as it is")
			if gg.PACK_INTERRUPT == nil then gg.PACK_INTERRUPT = G.STATE end
		end
	end
	local end_consumeable = G.FUNCS and G.FUNCS.end_consumeable
	local ok, err = false, "no G.FUNCS.end_consumeable"
	if call then ok, err = pcall(call)
	elseif end_consumeable then ok, err = pcall(end_consumeable, nil, fac) end
	if not ok then
		log.warn("[PACKS] native " .. (call and "skip_booster" or "end_consumeable") .. " failed: " .. tostring(err))
		if gg then gg.PACK_INTERRUPT = nil end
	end
	-- native's close is over when its last state event has cleared PACK_INTERRUPT AND its own teardown has run: none of the captured booster /
	-- fx objects is still held by its G.* slot (readiness reads of the close's own completion, not decisions). A close that never finishes
	-- is let go after 6 s of the real clock, or after 720 polls when that clock is absent, so a chained pack still shows and the stall is logged
	ev("immediate", nil, function()
		cl.polls = cl.polls + 1
		local t = real_now()
		local late = (t ~= nil and cl.t0 ~= nil and t - cl.t0 > 6) or ((t == nil or cl.t0 == nil) and cl.polls > 720)
		local pending = gg ~= nil and gg.PACK_INTERRUPT ~= nil
		for slot, obj in pairs(cl.held) do if G[slot] == obj then pending = true end end
		if pending and not late then return false end
		if pending then log.warn("[PACKS] native's close did not finish in time; the chained screen opens anyway") end
		finish_close(cl, sc)
		return true
	end, { blocking = false, blockable = false })
end

-- the close the server REFUSED (or never answered): the pack is still open there, so the screen the press tore down is built again from
-- the view. The one place a pack this screen opened and closed opens a second time.
local function reopen(view)
	W.LAST_OPENED = nil
	return open_screen(view, nil, nil, nil, true)
end

-- ---- a pack over a built shop ---------------------------------------------------------------------------------------------------------
-- Opens the pack the view in force names, once the shop behind it is built and stocked. The wait ends and opens nothing when the player
-- leaves, when a newer wait took over (the token), or when the view no longer names a pack over a SHOP.
local function open_over_shop(rebuild)
	local token = {}
	W.RELINK = token
	ev("immediate", nil, function()
		if W.RELINK ~= token then return true end -- superseded (a newer scene) or left
		local now = S.VIEW
		if not (S.ONLINE and now and now.phase == "SHOP" and now.openPack ~= nil) then W.RELINK = nil; return true end
		if not (G.shop and G.STATE == state("SHOP") and G.STATE_COMPLETE and F.render.shop.entrance_laid()) then return false end
		W.RELINK = nil
		-- a shop that was built before it had stock (the Almanac's draft) gets its shelves first: the pack's view belongs to this screen,
		-- so the shop's own take-in never lays them while the pack is up. Laid already = nothing moves.
		if not rebuild then F.render.shop.sync_shelf(now) end
		open_screen(now, nil, nil, nil, rebuild)
		return true
	end, { blocking = false, blockable = false })
end

-- The server opened a pack in the shop that nobody bought from a shelf (a drafted deck's starting pack): open it here. A pack this screen
-- opened already, or one whose shelf press is running, is not opened again.
--   CLASS: a pack the server opened had a screen only at the blind select; in the shop it stayed open unseen and every press was refused.
function M.open_given(view)
	if type(view) ~= "table" or view.phase ~= "SHOP" or view.openPack == nil then return false end
	if W.SCREEN or W.open_pend ~= nil or M.opened_already(view) then return false end
	open_over_shop(false)
	return true
end

-- ---- reconnect: the pack screen from the view alone ----------------------------------------------------------------------------------
local function scene(view, animation_steps)
	if type(view) ~= "table" or view.openPack == nil then return false end
	F.relink_reset()
	if not F.view_take_update(view) then return false end -- a stale view opens no pack screen
	local gg = G and G.GAME
	if gg and type(view.money) == "number" then gg.dollars = view.money end
	if gg and animation_steps and animation_steps.on_deck and animation_steps.states then
		local st = {}
		for k, v in pairs(animation_steps.states) do st[k] = v end
		gg.blind_on_deck = animation_steps.on_deck
		gg.round_resets = gg.round_resets or {}
		gg.round_resets.blind_states = st
	end
	F.logln("[RELINK] server phase " .. tostring(view.phase) .. " -> pack scene " .. tostring(view.openPack.key))
	W.LAST_OPENED = nil -- a relink builds the scene from the view alone: whatever this screen opened before is not on the table any more
	if view.phase == "SHOP" then
		-- the shop behind the pack: the FULL view is taken in at once (relink_shop, no copy of it is made) and the shop module's own entrance
		-- builds the shop for it (M.open on the first frame, the 0.2 s shelf step with its jiggle and cardFan2, M.entrance_laid). This scene
		-- then opens the pack from the view in force at that moment (the order a player sees: shop, then the pack over it). The wait is
		-- bounded: it ends and opens nothing when the player leaves, when a newer relink scene took over (the token), or when the view in
		-- force no longer names a pack over a SHOP.
		--   CLASS: one screen has two builders (the shop's entrance built by native when the view already named the pack).
		pcall(F.relink_shop, view, animation_steps)
		open_over_shop(true)
		return true
	end
	pcall(F.apply_server_writes, view)
	return open_screen(view, nil, nil, nil, true)
end

-- the view adoption (lib/sync.lua apply_server_writes): a tag pack the server opened at the blind select opens from the view (the same path as
-- a shop open). The dealt pack hand (Arcana / Spectral) is the view's too: renderer.deal builds it fresh.
function M.take_update(view)
	if not owned(view, "update_pack") then return end
	if view.phase == "BLIND_SELECT" and view.openPack and not W.SCREEN then open_screen(view, nil) end
end

W.native_open,W.open_screen, W.close_screen, W.reopen, W.scene = native_open, open_screen, close_screen, reopen, scene
end
