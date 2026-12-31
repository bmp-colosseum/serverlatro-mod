-- Part of lib/render/shop.lua: arriving in the shop, leaving it, and rebuilding it after a reconnect.
--
-- Technical notes:
-- Covers the entrance (vanilla's own update_shop, called), the shelf effect animation's arrival, the reconnect scene, and the leave
-- (vanilla's toggle_shop, started at the press and lifted by the reply). Loaded by shop.lua (called with S, F, ctx, M, W); the update_shop /
-- toggle_shop add-ons in M.install and the full screen repair call it. Never types the entrance (vanilla's lines run) and never leaves on
-- its own: the reply decides.
return function(S, F, ctx, M, W)
local log = ctx.log
local LEAVE = W.LEAVE
local ev, entrance_phase = W.ev, W.entrance_phase
local new_track, event_set, claim, drop, step, shown = W.new_track, W.event_set, W.claim, W.drop, W.step, W.shown

-- what a shop tag pop may ask of the shelf (run.lua F.pop_shop_tags): the Voucher Tag's pop is the moment its voucher is built
local pop_hooks = { sync = function() if S.ONLINE == true and S.VIEW and entrance_phase(S.VIEW) then M.sync_shelf(S.VIEW) end end }
-- ---- opening and closing ------------------------------------------------------------------------------------------------------------

-- M.open(view, native, game, dt): a shop visit's entrance is vanilla's own Game:update_shop, CALLED (`native` is the running native the
-- gate passed; calling it re-enters the gate, which answers BB.PASS, so the body runs): stop_use, the background, the frame, the slide, the
-- 0.2 shelf effect animation with its jiggle and cardFan2, the controller snap and STATE_COMPLETE are vanilla's lines. What rolls is off at the source:
-- lovely shop.arrive asks M.arrive in place of the shelf build, the starting_shop context and the save; the shop_start tag pass is the
-- fork's gate (lib/hooks/tags.lua).
function M.open(view, native, game, dt)
	view = view or S.VIEW
	if not (view and G and G.GAME and type(native) == "function") then return false end
	M.stats.opens = M.stats.opens + 1
	G.GAME.shop = G.GAME.shop or {}
	if type(view.shopSlots) == "number" then G.GAME.shop.joker_max = view.shopSlots end
	if G.GAME.current_round and type(view.rerollCost) == "number" then G.GAME.current_round.reroll_cost = view.rerollCost end
	W.OPENING = true
	local ok, err = pcall(native, game, dt)
	W.OPENING = false
	if not ok then log.warn("[SHOP] update_shop failed: " .. tostring(err)); return false end
	if G.shop and W.opened ~= G.shop then
		W.opened = G.shop
		W.visit_slots = 0
		W.deferred_juice = false
		F.logln("[RENDER] phase owned: shop (SHOP, ante " .. tostring(view.ante) .. ", " .. #(view.shop or {}) .. " cards, "
			.. #(view.vouchers or {}) .. " vouchers, " .. #(view.packs or {}) .. " packs)")
		shown("shop shown", view)
	end
	return true
end

-- vanilla's shelf effect animation reached its build (lovely shop.arrive): BB.PASS only offline (vanilla builds); online a shop this module did not open is a counted miss (below), else the shelves
-- are laid from the view here. Vanilla runs its shop-start tag passes around the build (game.lua:3277-3279, :3345-3350); the server applied
-- the shop-time tags, so the mod only plays the pops run.lua active: the effect animation's own BEFORE the shelf (a Rare / Uncommon pop looks its
-- marked card up when the pop's effect runs, after the shelf has built it), then the ones vanilla queues behind the shelf creation
-- (voucher_add / shop_final_pass / store_joker_modify).
-- The shelf build of a shop this module did NOT open, reached online (the patch asks only while online): update_shop was not the renderer's
-- (the view was missing, or it was at a pack's phase) so the entrance was native's own. Native's shelf build
-- (create_card_for_shop rolls, the voucher and pack rolls) must not run for a server run; the answer is always the registered `false` = the
-- shelves stay empty here, and the view's own shop frame (M.sync_shelf, the shop row claim) lays them. With the view at the shop that is the
-- view's own deferral (counted as neither a hit nor a miss); with no view or another phase it is a miss (counted, one DIVERGENCE line).
-- A reconnect into a shop with a pack open never reaches this branch: the entrance is this module's for every SHOP-phase view, with or without a
-- pack (update_shop add-on), so M.open runs and the shelves are laid here with vanilla's jiggle and cardFan2; the pack screen's scene then waits
-- on M.entrance_laid and opens the pack from the view in force.
-- Offline (S.ONLINE false) vanilla builds.
--   CLASS: native rolls a server-owned shop shelf and the mod overwrites it (a shop frame native opened handed its build to native).
if ctx.ServerDriven then
	ctx.ServerDriven.register("shop.arrive", { kind = "generator", target = "Game:update_shop shelf build (lovely shop.arrive)",
		desc = "the shelves of a shop the renderer did not open stay empty online (the view lays them); native's shelf build never runs for a server run",
		miss_value = false })
end
function M.arrive(shop)
	if not S.ONLINE then return BB.PASS end
	if not (shop and W.opened == shop) then
		-- The view IS at the shop but this module did not open this frame: the server's rows exist and the shop row claim
		-- (render_fn = sync_shelf) lays them from the view. That is a deferral to the view, not a miss and not yet a hit (no shelf is laid
		-- here): counted as neither, no DIVERGENCE line. Any other view (none, or another phase) is the miss.
		local view = S.VIEW
		if view and view.phase == "SHOP" then return false end
		local answer = ctx.ServerDriven and ctx.ServerDriven.miss_answer("shop.arrive", shop)
		if answer == nil then answer = false end -- no registry (a bare rig): still never native's build
		return answer
	end
	W.arrived = shop -- before the lay: sync_shelf defers while a shop this module opened has not arrived
	pcall(F.pop_shop_tags, false, pop_hooks)
	-- the shelves are laid from the view in force NOW: a shop's own view, or one that also names a pack over it. This module's record (W.laid,
	-- set after the lay) says whether this shop was laid; no native table is asked.
	if W.laid ~= shop and S.VIEW and entrance_phase(S.VIEW) then
		local jt = W.deferred_juice
		W.deferred_juice = false
		M.sync_shelf(S.VIEW, { juice = jt or nil, created = true })
		W.laid = shop
	end
	pcall(F.pop_shop_tags, true, pop_hooks)
end

-- Has the entrance of the shop on screen laid its shelves? This module's own record (never a native read): M.open opened this G.shop and
-- M.arrive (vanilla's 0.2 s shelf step) has run its lay from the view for it (W.laid, set after the lay). The pack screen's reconnect scene
-- waits on it before it opens the pack over the shop.
function M.entrance_laid()
	return G ~= nil and G.shop ~= nil and W.opened == G.shop and W.laid == G.shop
end

-- the reconnect scene (F.render_scene.shop): the same open, from the view alone; the legacy relink entry sets the state the same way
function M.scene(view)
	if type(view) ~= "table" then return false end
	F.relink_reset()
	if not F.view_take_update(view) then return false end -- a stale view draws no scene
	local gg = G and G.GAME
	if gg and type(view.money) == "number" then gg.dollars = view.money end
	-- the scene is drawn from the view alone: the ante too (a run entered in the shop never passed a round end or a blind select)
	local rr = gg and gg.round_resets
	if rr and type(view.ante) == "number" then rr.ante = view.ante; rr.blind_ante = view.ante end
	if G and G.STATES and G.STATES.SHOP then G.STATE, G.STATE_COMPLETE = G.STATES.SHOP, false end
	pcall(F.apply_server_writes, view)
	return true
end

-- leave the shop: vanilla's own G.FUNCS.toggle_shop, CALLED once the reply has accepted the proceed (`native` is the running native the
-- gate passed; calling it re-enters the gate, which answers BB.PASS, so the body runs). lovely/shop.toml shadows SMODS (the ending_shop
-- joker context: the server resolved every joker) and MPAPI (the lobby broadcast of the shop spend) in its header, so what is left is
-- vanilla's own slide-out, its 0.5 s removal effect animation and the state change: no typed event, no typed delay.
-- Next Round STARTS at the press, as vanilla's does: the slide-out and the 0.5 s removal timer run from the click, and the removal effect animation
-- (lovely shop.leave_lift, before G.shop:remove()) asks M.leave_lift whether the reply has accepted the proceed; until it has, the event
-- returns false and the manager retries it every frame. So the shop leaves at max(vanilla's 0.5 s, the reply), and a refusal drops the
-- removal and slides the shop back. LEAVE.open = a started leave waits for its verdict; accepted = the reply said yes.

local function leave_native(native, e)
	if type(native) ~= "function" then log.warn("[SHOP] toggle_shop: no native to call"); return false end
	local ok, err = pcall(native, e)
	if not ok then log.warn("[SHOP] toggle_shop failed: " .. tostring(err)) end
	return ok
end

M.leave_lift = function()
	if not LEAVE.open then return true end
	if not LEAVE.accepted then return false end
	LEAVE.open = false
	return true
end

function M.leave_start(native, e)
	if LEAVE.open then return end
	LEAVE.open, LEAVE.accepted = true, false
	LEAVE.shop_y = G.shop and G.shop.alignment and G.shop.alignment.offset and G.shop.alignment.offset.y
	LEAVE.sign_y = G.SHOP_SIGN and G.SHOP_SIGN.alignment and G.SHOP_SIGN.alignment.offset and G.SHOP_SIGN.alignment.offset.y
	LEAVE.track = new_track()
	step("leave", "G.FUNCS.toggle_shop at the press")
	local before = event_set()
	local ok = leave_native(native, e)
	claim(LEAVE.track, before)
	if not ok then LEAVE.open = false end
end

-- A leave that REACTS (a Perkeo on the table: Core.leave_reacts) starts at the reply, as a reacting sale does: vanilla's toggle_shop raises
-- ending_shop BEFORE the shop slides out (button_callbacks.lua :2531) and the joker's words come from the reply. The generic calculate answers the
-- walk (the copy by its identity, then k_duplicated_ex); the slide-out and the removal effect animation queue behind its text, as in vanilla. Returns the
-- reply the player voices (without the walk's entries), or nil when nothing was active.
function M.leave_walk(native, e, r)
	local jc = F.joker_calc
	local active = jc and G.shop and r and jc.arm_native("ending_shop", r.replay, r.view, S.VIEW, r.events) or 0
	if active > 0 then
		pcall(SMODS.calculate_context, { ending_shop = true })
		pcall(jc.walk_done, "ending_shop")
	end
	M.leave_start(native, e)
	LEAVE.accepted = LEAVE.open
	if active == 0 then return nil end
	local rest = jc.without_owned(r)
	return setmetatable({ replay = rest.replay, events = rest.events }, { __index = r })
end

-- the proceed was refused (or never answered): the removal effect animation is dropped and the shop slides back
function M.leave_undo()
	if not LEAVE.open then return end
	LEAVE.open = false
	local dropped = drop(LEAVE.track)
	step("leave", "refused: " .. dropped .. " queued effect animations dropped, the shop slides back")
	if G.shop and G.shop.alignment and G.shop.alignment.offset and LEAVE.shop_y ~= nil then G.shop.alignment.offset.y = LEAVE.shop_y end
	if G.SHOP_SIGN and G.SHOP_SIGN.alignment and G.SHOP_SIGN.alignment.offset and LEAVE.sign_y ~= nil then G.SHOP_SIGN.alignment.offset.y = LEAVE.sign_y end
	if G.CONTROLLER then G.CONTROLLER.locks.toggle_shop = nil end
end

function M.close(native, e)
	if e and e.config then e.config.button = nil end
	W.SHELF = { main = {}, vouchers = {}, packs = {} }
	W.opened = nil
	if LEAVE.open then LEAVE.accepted = true; return end -- the press already started vanilla's leave: the reply only lifts its removal
	leave_native(native, e)
end

end
