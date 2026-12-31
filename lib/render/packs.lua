-- Draws the booster pack screen from the server's open pack.
-- Decisions are in lib/render/packs_core.lua; this file opens the screen through the game and runs the steps. Parts: packs_build, packs_ops, packs_press, packs_screen, packs_support.
--
-- Technical notes:
-- Decisions are lib/render/packs_core.lua's (pure): animation_steps_open (what to build) and animation_steps_pick / animation_steps_skip
-- (the ordered steps of one accepted reply). This file reads the view, opens the screen through vanilla's Card:open (inputs fed, its roll
-- turned off) and runs the steps. Every pack card is built FRESH from its PackItem and dressed while it is built (key, rank, suit,
-- enhancement, seal, edition and stickers go in through setters on a card that is in no area yet); nothing is rolled by create_card and
-- re-dressed afterwards.
-- CLASS: the game rolls the pack and the mod re-dresses it (enforce_standard_pack_dress in consumables.lua, the create_card fill from the
-- server). The roll is turned off at its source and the cards are made from the view, so there is no second copy of the pack to drift.
-- Owned while Screen areas.screen_area(site, S.VIEW, S.ONLINE) == "packs" (view.openPack ~= nil, in SHOP or BLIND_SELECT).
-- Claims the rows `tag_pack` (a tag pack at blind select opens from the view: the one open path), `hand` (the dealt pack hand: renderer.deal)
-- and `money` (repaired only after the reply gate: money plays through lib/player.lua, the one money author). Registers
-- F.render_scene.pack (a reconnect rebuilds the screen from the view alone). The one F.* function is F.with_charge (the server's price / pick count for one native Card:open or Card:redeem call; there for the wave-2 redeem leaf, ns-voucher-redeem, and has no redeem caller today); the module is F.render.packs.
-- Gates answered here (all through BB.round_add_on, outermost): use_card (a pack card's pick; the shelf pack's open press is the shop's),
-- card_open (a pack card the game opens, such as the legacy tag-pack watcher, is built from the view, never rolled), update_pack (the
-- display-only build of the pack UI), skip_booster, can_skip_booster, can_select_card, can_use_consumeable (a pack card; from the item
-- flags), and the tripwires create_card / set_seal / set_edition.
-- Parts (lib/render/packs_*.lua, loaded below in this order; each is `return function(S, F, ctx, M, W)`): packs_support (shared helpers),
-- packs_build (one card from one item, the create loop's slot answer), packs_screen (open / close / reopen / reconnect scene), packs_ops
-- (an accepted reply's steps and voicing), packs_press (pick / skip / shelf open). This file keeps the shared state and installs every
-- gate (the BB.pack_* answers of lovely/packs.toml and every BB.round_add_on).
-- The file body is a chunk that F.load_render_modules calls with (S, F, ctx); it returns the module table (M.install registers).

local S, F, ctx = ...
local log = ctx.log
local Core = ctx.load_lib("lib/render/packs_core.lua")
local ShopDiff = ctx.load_lib("lib/render/shop_diff.lua") -- pre_eased: the one cleanup-baseline helper, shared with the shop's presses
local ScreenAreas = ctx.load_lib("lib/render/screen_areas.lua")
local RCore = ctx.load_lib("lib/render/core.lua") -- ev_by: the one event-queue helper, shared with the renderer
local messages = ctx.messages or ctx.load_lib("lib/messages.lua")

local M = { core = Core, stats = { opens = 0, picks = 0, skips = 0, closes = 0, builds = 0, refused = 0, trips = 0, optimistic = 0, reverts = 0, unvoiced = 0 } }

-- The state the parts share (a part reads W.<field> at the point of use, never a copy). Each part registers its own resets in W.resets;
-- the one on_leave below runs them.
local W = {
	Core = Core, ShopDiff = ShopDiff, ScreenAreas = ScreenAreas, RCore = RCore, messages = messages,
	SCREEN = nil, -- { animation steps, pack = <the booster Card>, cards = { uid -> Card }, built = bool, optimistic = { uid -> to } }
	HOLD = nil, -- the explode wait of a shelf open (see native_open)
	CLOSING = nil, -- { waiters = { fn... }, t0 }: the native end_consumeable close in flight (a chained pack opens after it)
	LAST_OPENED = nil, -- the animation steps of the pack screen most recently opened (open or closed since): the pack's identity, see Core.is_known_pack
	taken = { taken = false }, -- Core.take state: the one log line per take of the screen
	-- the pack UIBoxes this module is tearing down: their Skip button is answered here (inert) until the box is gone, so native's
	-- can_skip_booster never re-arms a fading button (the mechanism of the late-Skip press). Module state, never a native read.
	retiring = setmetatable({}, { __mode = "k" }),
	OPEN_WALK = nil, -- the open's reply when its entries answer vanilla's open_booster walk (see packs_screen open_screen)
	OPENING = nil, -- the booster whose native Card:open this module is running (set only across that one synchronous call)
	open_pend = nil, -- { card, cost?, picks?, run?, opened?, paid? }: a shelf open between its press and the screen (see BB.pack_open)
	resets = {},
}

local function run_resets() for _, fn in ipairs(W.resets) do fn() end end
ctx.on_leave(run_resets)

-- The server's numbers for the lines of vanilla's Card:open / Card:redeem that decide them (lovely/packs.toml packs.charge_gate, packs.charge,
-- packs.picks): the price and the pick count. A table keyed by the card OBJECT, set for the one synchronous native call and gone after it, also
-- when the call raises. The native lines ask BB.pack_price / BB.charge / BB.pack_picks below; nothing is planted in card.cost or written over
-- G.GAME.pack_choices afterwards, and a card nobody registered gets native's own number.
--   CLASS: native charges or counts and the mod overwrites it (a value planted in a native field so native's own line finds it).
local CHARGES = setmetatable({}, { __mode = "k" })
-- Runs fn() with `card` registered (price: dollars or nil = native's own; picks: count or nil = native's own). Returns pcall's ok, err and
-- whether native's charge line ran (it asked for the price to ease).
local function with_charge(card, price, picks, fn)
	local rec = { price = tonumber(price), picks = tonumber(picks), paid = false }
	CHARGES[card] = rec
	local ok, err = pcall(fn)
	CHARGES[card] = nil
	return ok, err, rec.paid
end
W.with_charge = with_charge
F.with_charge = with_charge -- register the server's price / pick count for one native Card:open / Card:redeem call; for the wave-2 redeem leaf (ns-voucher-redeem, site 9), no redeem caller today

-- The parts, in dependency order.
ctx.load_lib("lib/render/packs_support.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/packs_build.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/packs_screen.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/packs_ops.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/packs_press.lua")(S, F, ctx, M, W)

local ev, renderer, owned, in_pack_phase, live_item = W.ev, W.renderer, W.owned, W.in_pack_phase, W.live_item
local check_markers, sync_view, follow_view, real_now = W.check_markers, W.sync_view, W.follow_view, W.real_now
local slot_card, open_screen, close_screen, native_open, scene = W.slot_card, W.open_screen, W.close_screen, W.native_open, W.scene
local press_pick, press_skip, press_open, vanilla_use = W.press_pick, W.press_skip, W.press_open, W.vanilla_use

-- ---- install ------------------------------------------------------------------------------------------------------------------------
function M.install()
	if M.did then return end
	M.did = true
	F.render_scene = F.render_scene or {}
	F.render_scene.pack = scene
	-- a new run (New Run from Options, a rematch) started mid-pack leaves no screen behind: M.holds_hand would otherwise stay true for good
	if F.player and F.player.on_run_start then F.player.on_run_start(run_resets) end
	-- the screen-clean cleanup's packs screen area: the view says no pack is open and this module has no screen / close in flight, so whatever it
	-- created and still holds (its own ledger, W.OWNED) is removed and reported. Never a scan of G, never a per-item check.
	local cleanup = F.render and F.render.cleanup
	if cleanup and cleanup.register then
		cleanup.register("packs", function(view)
			if type(view) ~= "table" or view.openPack ~= nil or M.holds_hand() then return {} end
			return W.teardown_owned(nil, "pack-screen object alive with no pack open")
		end)
	end
	if not (BB and BB.round_add_on) then return end

	-- the answers of lovely/packs.toml's packs.charge_gate / packs.charge / packs.picks: the server's number for a registered card while
	-- online, else nil (native's own expression runs). BB.charge is asked by the line that eases the price, so it records that native paid.
	-- Online, a BOOSTER whose Card:open was not started by this module (no registration, or a registration without that number) is a miss: the
	-- answer is the registry's, never native's own expression (counted, one DIVERGENCE line). Every healthy open is registered
	-- (native_open: the shelf press, a tag pack, a reconnect, a chained pack), so only an open nobody sent through the mod can miss. The
	-- registered miss_value is render-safe: the price is ALWAYS 0 (never card.cost: on a tag pack that is native's own Card:set_cost result, so
	-- answering it would charge natively and the reply would charge again; the server's reply owns every real charge), the pick count is 1
	-- (the server validates every pick; the screen's own count follows the view's picksLeft). A non-booster (Card:redeem asks the same charge line) keeps
	-- native's own expression until a redeem caller registers a price (F.with_charge, ns-voucher-redeem).
	--   CLASS: native charges or counts on a server-owned path and the mod overwrites it (an unregistered open handed the price / picks to native).
	local SD = ctx.ServerDriven
	if SD then SD.register("pack.open_number", { kind = "generator", target = "Card:open price / charge / pick count lines (lovely packs.charge_gate, packs.charge, packs.picks)",
		desc = "a booster opened online with no server price / pick count registered answers a price of 0 / one pick, counted; native's expression never decides",
		miss_value = function(_card, what)
			if what == "picks" then return 1 end
			return 0
		end })
	end
	local function is_booster(card) return card ~= nil and card.ability ~= nil and card.ability.set == "Booster" end
	local function answer(card, what)
		if not S.ONLINE then return nil end
		local c = CHARGES[card]
		if c and c[what] ~= nil then return c[what], c end
		if SD and is_booster(card) then return (SD.miss_answer("pack.open_number", card, what)), c end
		return nil, c
	end
	BB.pack_price = function(card) return (answer(card, "price")) end
	BB.charge = function(card)
		local v, c = answer(card, "price")
		if c then c.paid = true end
		return v
	end
	BB.pack_picks = function(card) return (answer(card, "picks")) end

	-- the answers of lovely/packs.toml's packs.use_* gates (a mod-called vanilla use_card; the exit state is plain data, new_exit)
	BB.pack_use = function(card, st)
		check_markers({ ["packs.use_consumeable"] = true })
		if st and st.r then pcall(F.render_use, card, st.r, st.before) end
	end
	-- the use_open gate: vanilla's Card:open runs HERE (inside its delayed event). The reply is in = the screen opens now, in vanilla's order;
	-- else the reply handler opens it the moment it lands.
	BB.pack_open = function(card)
		check_markers({ ["packs.use_open"] = true })
		local p = W.open_pend
		if not (p and p.card == card) then return end
		if p.run then W.open_pend = nil; p.run(); return end -- a pack the view already shows (a tag's): the screen is built here, whole
		-- a shelf pack: vanilla's Card:open runs NOW, in the press frame; its explode event waits on the reply (BB.open_wait)
		W.HOLD = { card = card, state = "wait" }
		local ok, err, paid = native_open(card, p.cost or 0, p.picks)
		p.paid = paid == true -- native's charge line ran (also when the open raised after it): the reply must not ease the price a second time
		if ok then p.opened = true
		else
			W.HOLD = nil
			log.warn("[PACKS] native Card:open failed at the press: " .. tostring(err))
		end
	end
	-- the packs.open_wait gate on Card:open's explode event: true = go, false = poll again, "cancel" = the open was refused (nothing explodes)
	BB.open_wait = function(card)
		local h = W.HOLD
		if h and h.card == card and h.state == "wait" then return false end
		check_markers({ ["packs.open_wait"] = true })
		if not (h and h.card == card) then return true end
		W.HOLD = nil
		return h.state == "cancel" and "cancel" or true
	end
	BB.pack_tail = function(card, st)
		-- a held use rides the same vanilla call (the renderer's press): its exit state answers the restore line itself
		if st and type(st.on_tail) == "function" then return st.on_tail(card) end
		if not st or st.cancelled then return end
		st.ran = true
		check_markers({ ["packs.use_tail"] = true })
		F.logln("[PACK] tail uid=" .. tostring(st.uid) .. " replied=" .. tostring(st.replied == true))
		-- the count is only taken where the pack stays open, and its line sits BELOW this call in the same vanilla event: it is asked about
		-- behind that event, once the line has had its turn
		if st.close == nil then
			ev("immediate", nil, function() check_markers({ ["packs.use_choices"] = true }); return true end, { blocking = false, blockable = false })
		end
		-- the pack that stays syncs its hand / fills from server now; a closing one syncs behind its close (BB.pack_close), so the events the sync queues
		-- never sit ahead of vanilla's own end_consumeable chain. Pack-screen work only: this is a native timer, and for a take it can run
		-- AHEAD of the reply, so the rows are never applied from here (the reply applies them, press_pick). A USED consumable's tail is the
		-- one that follows the view: vanilla's use wait holds it behind the accepted reply (st.used is written by that reply's ops), and
		-- what the effect created is drawn by then.
		if st.close == nil then
			sync_view(false, st.view)
			if st.used then follow_view(st.view) end
		end
	end
	BB.pack_close = function(st, fac)
		if not st or st.cancelled then return end
		check_markers({ ["packs.use_stay"] = true, ["packs.use_close"] = true })
		if not st.replied then
			-- a pack screen does not close on a pick the server has not answered: the flight played at the press, the close waits. The
			-- reply's own close op runs it (exit_close: the chain has run and is not closed); a refusal finds the pack still open and puts
			-- the card back into it.
			--   CLASS: the client moved on (tore the pack down) without the reply.
			st.parked = { fac = fac, t = real_now() }
			F.logln("[PACK] close parked uid=" .. tostring(st.uid) .. " delayfac=" .. tostring(fac) .. " replied=false")
			return
		end
		st.closed = true
		local view = st.view
		close_screen(fac, nil, true, view)
		sync_view(true, view)
		if st.used then follow_view(view) end
		-- a pack chained behind the close opens behind it (open_screen waits for CLOSING)
		if st.open then ev("immediate", nil, function() open_screen(view, nil); return true end) end
	end

	BB.round_add_on("use_card", function(native_run, e, mute, nosave)
		local card = e and e.config and e.config.ref_table
		if not (card and S.ONLINE and S.VIEW) then return BB.PASS end
		-- a shelf pack's open press (screen area shop): the action must precede native's Card:open, which
		-- would otherwise roll the pack before the server's reply exists
		if card.ability and card.ability.set == "Booster" and G.shop_booster ~= nil and card.area == G.shop_booster
			and card.slatro_pack_index ~= nil and S.VIEW.phase == "SHOP" and S.VIEW.openPack == nil then
			return press_open(e, card)
		end
		-- an screen area answers its sites (animation steps s2): every subject the table gives to packs is answered here, by uid in the view. A pack item
		-- is a pick; anything else is swallowed, native's use_card never runs (it would move the card and rewrite the state). A shelf
		-- pack's open press has no pack open yet (screen area shop / roundend): not this module's, it passes.
		if not owned(S.VIEW, "use_card", card.slatro_uid) then return BB.PASS end
		if ScreenAreas.use_subject(S.VIEW, card.slatro_uid) == "pack_item" then return press_pick(e, card) end
		-- the booster the legacy tag watcher (run.lua, deleted in W3) asks native to open for the pack the server ALREADY opened: the
		-- screen is built from the view, with that card as its pack card when no screen is up; with a screen up the call is dropped
		-- A pack a TAG opens (the tag's pack card is made and use_card is called on it, tag.lua:210-220): vanilla's use_card
		-- body runs for it (the draw to play, the state change, the open effect animation) through the same call a shelf pack's open makes, and the
		-- screen is built from the view where its Card:open would run (BB.pack_open). Online, the tag's own effects are switched off (the fork's
		-- Tag:apply_to_run gate); the pack is opened by F.open_tag_pack_now from the server's kind and size.
		--   CLASS: a hand-typed copy of vanilla's tag pack open (the card, the draw, the state, the materialize): the tag's own function runs.
		if not W.SCREEN and card.ability and card.ability.set == "Booster" and S.VIEW.openPack then
			if card.from_tag and W.open_pend == nil then
				-- a pack chained behind a close (the Double Tag's second, a held tag's next) runs vanilla's use_card when native's close is
				-- over, like open_screen's own chained open: use_card writes PACK_INTERRUPT from G.STATE, which a close in flight still owns
				--   CLASS: a second writer of PACK_INTERRUPT while a close is in flight; the close's waiters are the one queue for a chained open.
				local view = S.VIEW -- captured at the use_card press; a close waiter runs later, against this view, never a newer S.VIEW
				local function run_tag_open()
					if W.SCREEN or W.open_pend ~= nil or M.opened_already(view) then
						-- another open got there first: the booster vanilla's tag body made is in no area, so it is removed, not left
						-- drawn over the play area (Game:draw draws every parentless card)
						pcall(function() if card.remove then card:remove() end end)
						return
					end
					W.open_pend = { card = card, run = function() open_screen(view, card, 0) end }
					if vanilla_use(card, nil) then
						if W.open_pend and W.open_pend.card == card then W.open_pend = nil end
						pcall(F.fix_screen_tag_pack) -- a Double Tag's second pack waits for this one's close
						return
					end
					W.open_pend = nil
					open_screen(view, card)
				end
				if W.CLOSING then
					W.CLOSING.waiters[#W.CLOSING.waiters + 1] = run_tag_open
				else
					run_tag_open()
				end
				return nil
			end
			open_screen(S.VIEW, card)
		end
		return nil
	end)

	BB.round_add_on("card_open", function(native_run, self)
		-- this module's own open (open_screen): vanilla's Card:open runs, fed from the view (cost, size, each slot's card)
		if W.OPENING ~= nil and W.OPENING == self then native_run(self); return nil end
		local view = S.VIEW
		if not (S.ONLINE and view and view.openPack and owned(view, "card_open")) then return BB.PASS end
		-- anything else opening a booster: the server already opened THIS pack, the screen opens from the view with that card (which
		-- re-enters here as this module's own open); with the screen already up the call is dropped
		open_screen(view, self)
		return nil
	end)

	-- SMODS.Booster's update_pack default (the fork's one definition every booster reuses) is CALLED as written: buttons off, the shop slides
	-- away, the UIBox, particles, jiggle, background colour, focus recall. Two online gates and nothing else (fork revision 6):
	--   * the top gate (no stage): native runs (PASS).
	--   * the "deal" stage, at the pack hand's draw line: the hand is dealt FROM THE VIEW (renderer.deal), never by native's deck draw.
	--   CLASS: a hand-typed copy of SMODS's pack build (the only difference from native was the deal line): the function is called.
	BB.round_add_on("update_pack", function(_, center, dt, stage)
		if stage == "deal" then
			local rn = renderer()
			local function deal() if W.SCREEN and W.SCREEN.animation_steps and W.SCREEN.animation_steps.deals_hand and rn and rn.deal then rn.deal(W.SCREEN.view, { eager = true }) end end
			local h = W.HOLD
			if W.SCREEN or not (h and h.state == "wait") then deal(); return nil end
			-- a shelf open's native Card:open ran at the press: the build is vanilla's, but the pack hand is the view's, which the reply has
			-- not brought yet. The deal waits in vanilla's queue behind it (released quietly by a refusal), then deals from the view.
			ev("immediate", nil, function()
				if h.state == "wait" then return false end
				if h.state == "go" then deal() end
				return true
			end, { blocking = false, blockable = false })
			return nil
		end
		return BB.PASS -- native's build, whoever's screen it is (it was this module's own copy of it before fork revision 6)
	end)

	-- the per-slot card of native Card:open's create loop (lovely packs.pack_card): online, the answer is always this module's (a card
	-- from the view, or false = nothing), so native never rolls. The gate (lovely packs.pack_card) asks only while online and never
	-- continues into native's roll for a `false`; this add-on never answers BB.PASS. A booster that is not the open screen's has no items to
	-- build: that is a miss (counted, one DIVERGENCE line), answered with the registered `false` = nothing is created.
	--   CLASS: native rolls a server-owned pack card and the mod overwrites it (a booster with no screen handed the slot to native).
	if SD then SD.register("pack_card", { kind = "generator", target = "Card:open create loop slot (lovely packs.pack_card)",
		desc = "a pack slot's card is built from the view's items; a booster with no open screen creates nothing (false), never native's roll",
		miss_value = false })
	end
	BB.round_add_on("pack_card", function(_, booster, i)
		local sc = W.SCREEN
		if not (sc and sc.pack == booster) then
			if SD then return (SD.miss_answer("pack_card", booster, i)) end
			return false
		end
		if SD then SD.hit("pack_card") end
		return slot_card(booster, i)
	end)

	-- the booster key a pack tag's body uses (lovely packs.tag_pack_key_*, inside tag.lua's yep func). Online, vanilla's tag body is switched
	-- off before this line (the fork's Tag:apply_to_run gate plus the tags.lua add-on) and the normal tag pack opens through
	-- F.open_tag_pack_now, so these lines are reached online only with SLATRO_SWITCH_OFF_TAGS=false: the safety net that keeps even then
	-- anything from rolling. The answer is the server's openPack key, or on a miss the call's `safe_key` (a key of the tag's own kind)
	-- through the registry (counted, one DIVERGENCE line), never BB.PASS.
	--   CLASS: native deciding which pack the server opened (a tag body's own key roll): the roll is off at its source, nothing swaps it after.
	do
		-- the one registry (serverlatro.lua hands it in ctx); a bare spec rig without it registers no add-on (the line then keeps its safe key)
		local ServerDriven = ctx.ServerDriven
		if ServerDriven then ServerDriven.register("tag_pack_key", { kind = "generator", target = "tag.lua pack tag key line (lovely packs.tag_pack_key_*)",
			desc = "a pack tag's booster key is the server's openPack key; a miss answers the tag's own safe key",
			miss_value = function(safe_key) return safe_key end })
		BB.round_add_on("tag_pack_key", function(_, safe_key)
			local op = S.VIEW and S.VIEW.openPack
			if type(op) == "table" and type(op.key) == "string" and G.P_CENTERS and G.P_CENTERS[op.key] then
				ServerDriven.hit("tag_pack_key")
				if op.key ~= safe_key then F.logln("[PACK] tag pack key " .. tostring(safe_key) .. " -> the server's " .. op.key) end
				return op.key
			end
			return ServerDriven.miss_answer("tag_pack_key", safe_key)
		end)
		end
	end

	BB.round_add_on("skip_booster", function(native_run, e)
		-- a Skip on a box this module is tearing down (the pick closed the pack, the button is still fading out): nothing to skip, and
		-- native's end_consumeable never runs on its own (it would restore a state the render-only close already restored)
		if e and W.retiring[e.UIBox] then return nil end
		-- the server has no pack open (a press that raced the close reply): nothing to skip, and native's skip_booster would write
		-- G.STATE from the PACK_INTERRUPT this module already cleared
		if S.ONLINE and S.VIEW and S.VIEW.openPack == nil then return nil end
		if not (S.VIEW and owned(S.VIEW, "skip_booster")) then return BB.PASS end
		return press_skip(e, native_run)
	end)

	BB.round_add_on("can_skip_booster", function(_, e)
		-- the torn-down box's button never re-arms: answered from module state, so the late press has no source
		if e and W.retiring[e.UIBox] then
			e.config.colour, e.config.button = G.C.UI.BACKGROUND_INACTIVE, nil
			return nil
		end
		if not (S.VIEW and owned(S.VIEW, "can_skip_booster")) then return BB.PASS end
		local a = S.VIEW.actions
		local ok = W.SCREEN ~= nil and W.SCREEN.built and not (a and a.canSkipPack == false)
			and not (G.GAME and G.GAME.STOP_USE and G.GAME.STOP_USE > 0)
		if ok then e.config.colour, e.config.button = G.C.GREY, "skip_booster"
		else e.config.colour, e.config.button = G.C.UI.BACKGROUND_INACTIVE, nil end
		return nil
	end)

	local function flag_gate(site, colour)
		BB.round_add_on(site, function(_, e)
			local card = e and e.config and e.config.ref_table
			if not (card and card.slatro_pack_item and card.area == G.pack_cards and S.VIEW and in_pack_phase(S.VIEW)) then return BB.PASS end
			local it = live_item(card) -- the CURRENT view's item for this card (by uid): room freed while the pack is open re-arms it
			local left = tonumber(S.VIEW.openPack and S.VIEW.openPack.picksLeft) or 0
			-- live when the server will take the pick, and when vanilla shows the refusal at the press instead of greying (pressRefusal)
			local live = it and (it.pickable or (F.press_refused_row ~= nil and F.press_refused_row(it)))
			if live and left > 0 then e.config.colour, e.config.button = colour, "use_card"
			else e.config.colour, e.config.button = G.C.UI.BACKGROUND_INACTIVE, nil end
			return nil
		end)
	end
	flag_gate("can_select_card", G.C.GREEN)
	flag_gate("can_use_consumeable", G.C.RED)

	-- tripwires: a native roll or a native dress of a card IN the pack area during the pack phase is a bug of this module's class.
	-- Counted and logged only; every call passes (a tripwire never changes the outcome of a call).
	BB.round_add_on("create_card", function(_, _type, area)
		if G.pack_cards and area == G.pack_cards and S.VIEW and in_pack_phase(S.VIEW) then
			M.stats.trips = M.stats.trips + 1
			log.warn("[PACKS] TRIPWIRE create_card into the pack area")
		end
		return BB.PASS
	end)
	local function dress_tripwire(site, self, silent)
		if not silent and G.pack_cards and self and self.area == G.pack_cards and self.slatro_uid == nil
			and S.VIEW and in_pack_phase(S.VIEW) then
			M.stats.trips = M.stats.trips + 1
			log.warn("[PACKS] TRIPWIRE " .. site .. " on an unbuilt pack card")
		end
		return BB.PASS
	end
	BB.round_add_on("set_seal", function(_, self, seal, silent) return dress_tripwire("set_seal", self, silent) end)
	BB.round_add_on("set_edition", function(_, self, edition, immediate, silent) return dress_tripwire("set_edition", self, silent) end)
end

M.test_exports = { screen = function() return W.SCREEN end, scene = scene,
	set_screen = function(sc) W.SCREEN = sc end,
	own = function(sc, obj, uid, key) return W.own(sc, obj, uid, key) end, owned_count = function() return #W.OWNED end,
	close_screen = function(...) return close_screen(...) end,
	run_ops = function(...) return W.run_ops(...) end, vanilla_use = function(...) return W.vanilla_use(...) end, new_exit = function(...) return W.new_exit(...) end } -- a spec's pack screen (test/refusals_spec.lua: a press with no open animation to run first)
return M
