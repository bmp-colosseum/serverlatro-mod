-- Part of lib/render/shop.lua: helpers the other shop parts share (event helper, reply handling, price easing, counters). Loaded first.
--
-- Technical notes:
-- Covers the event track of a vanilla call, the [SHOP] log trail, reply adoption and voicing, row lookup, the price ease / refund / claim
-- cleanup, the Buy and Use exit state, counter cues, and the lovely marker checks. Loaded first by shop.lua (called with S, F, ctx, M, W);
-- exports its helpers on W. Mod bookkeeping only: never decides a game fact.
return function(S, F, ctx, M, W)
local log = ctx.log
local ShopDiff, ev, renderer = W.ShopDiff, W.ev, W.renderer

-- ---- native shows: the events a vanilla call queued ------------------------------------------------------------------------------------
-- A press that CALLS a vanilla function for its show (Card:redeem, G.FUNCS.buy_from_shop) gets that function's events in the manager's
-- queues, unmarked. When the server then refuses, the show must stop at once (not play out ~4 s before the card goes back), so the
-- events the call queued are claimed in a TRACK (the ones queued by the call, and the ones those queue when they run: each claimed
-- event's func is wrapped to claim what it queues) and exactly those are dropped on a refusal. Never a wholesale clear_queue. Events
-- native flags no_delete (stop_use's G.GAME.STOP_USE countdown) are housekeeping the game needs to finish, so they are never dropped.
-- Mod-side bookkeeping only: nothing here decides a game fact.
local function event_set()
	local set, queues = {}, G and G.E_MANAGER and G.E_MANAGER.queues
	for _, q in pairs(queues or {}) do
		for _, e in ipairs(q) do set[e] = true end
	end
	return set
end
local function new_track() return { events = {}, seen = {} } end
-- every claimed event that has a turn (an ease has none) has run; a dropped chain never gets there
local function all_ran(track)
	for _, e in ipairs(track.events) do
		if e.trigger ~= "ease" and type(e.func) == "function" and not e.bbr_ran then return false end
	end
	return true
end
local function claim(track, before)
	local queues = G and G.E_MANAGER and G.E_MANAGER.queues
	for _, q in pairs(queues or {}) do
		for _, e in ipairs(q) do
			if not before[e] and not track.seen[e] then
				track.seen[e] = true
				track.events[#track.events + 1] = e
				if e.trigger ~= "ease" and type(e.func) == "function" then
					local f = e.func
					e.func = function(...)
						local pre = event_set()
						local r = f(...)
						claim(track, pre)
						if r then
							e.bbr_ran = true
							-- the LAST of the chain ran (what it queued is claimed just above): every patched line of the call has had its turn
							if track.done and all_ran(track) then
								local done = track.done
								track.done = nil
								done()
							end
						end
						return r
					end
				end
			end
		end
	end
end
-- remove every claimed event that has not run yet (and never a no_delete one, nor `track.keep`: the tail of a use_card call, which
-- releases the controller lock and puts the game state back) from the queues; -> how many were dropped
local function drop(track)
	local n, queues = 0, G and G.E_MANAGER and G.E_MANAGER.queues
	for _, e in ipairs(track.events) do
		if not e.bbr_ran and not e.no_delete and e ~= track.keep then
			e.func = function() return true end
			for _, q in pairs(queues or {}) do
				for i = #q, 1, -1 do
					if q[i] == e then table.remove(q, i); n = n + 1 end
				end
			end
		end
	end
	return n
end
-- the call's own first event has run (its effect animation landed): what a refusal after it must undo
local function first_ran(track) return track.events[1] ~= nil and track.events[1].bbr_ran == true end

-- The shop's info trail (the action log): one line per shop shown, one per animation step of a buy / redeem / reroll.
local function step(flow, text) F.logln("[SHOP] " .. flow .. ": " .. text) end
local function shown(why, view)
	if type(view) == "table" then F.logln("[SHOP] " .. why .. ": " .. ShopDiff.shop_line(view)) end
end

local function refuse(e, text, r)
	M.stats.refusals = M.stats.refusals + 1
	local R = renderer()
	if R and R.refuse then return R.refuse(e, text, r) end
	if not (type(r) == "table" and r.presented) then F.popup("CAN'T: " .. string.upper(tostring(text)), G.C.RED) end
	if e then e.disable_button = nil end
end

local function take_update(view)
	local R = renderer()
	if R and R.take_update then R.take_update(view) elseif type(view) == "table" then F.view_take_update(view) end
end

-- The view's ante written as the round's ante (the server's value, whatever native added). A mod event, so it runs behind the events
-- already queued. -> true when the view carries an ante
function M.pin_ante(view)
	local b = type(view) == "table" and view.ante
	if type(b) ~= "number" then return false end
	F.bb_event(Event({ trigger = "immediate", func = function()
		local rr = G and G.GAME and G.GAME.round_resets
		if rr then rr.ante = b; rr.blind_ante = b end
		return true
	end }))
	return true
end

-- A buy / reroll reply that moved the ante: server-vs-server (the view before the action against the reply's), drawn with vanilla's
-- ease_ante popup (common_events.lua:191-219, its event adds the delta) and then written from the view, so the value shown is the server's
-- whatever native added. A voucher redeem does NOT come here: its popup is the redeem scope's ease_ante cue (counter_cues below).
function M.ante_follow(before, view)
	local step = ShopDiff.ante_step(before, view)
	if not step then return false end
	if rawget(_G, "ease_ante") then pcall(ease_ante, step.by) end
	-- same queue as vanilla's ease event, so it runs right behind it; a mod event (also the completion marker of ease_ante's own)
	return M.pin_ante(view)
end

-- vanilla's own ease_ante event body for `by` (common_events.lua:191-222: adds the change, updates the HUD, the popup and its two sounds):
-- the event the real global queues is captured (add_event swapped for the one call, restored after) and its func handed back, so the cue
-- plays vanilla's presentation by running vanilla's code, never a copy of it. nil when there is no global or it queued nothing.
local function vanilla_ease_body(by)
	local fn, mgr = rawget(_G, "ease_ante"), G and G.E_MANAGER
	if not (fn and mgr) then return nil end
	local got
	local own = rawget(mgr, "add_event")
	mgr.add_event = function(_, e) got = got or e; return e end
	local ok = pcall(fn, by)
	mgr.add_event = own -- nil puts the inherited method back
	return ok and got and got.func or nil
end

-- the reply's stream plays through the event player (the ONE money author); then the view lands (claim-aware apply_view)
-- `eased` = { native_eased = kind, native_index = i } when the press already eased the price on screen: F.play_reply then measures the
-- money cleanup from the PRE view's money moved by that price (F.native_money_delta), never from a press-time copy of it
-- `press` (a voucher redeem: the press record the ante cue marks, counter_cues): the ante's popup is that cue's, so this only writes the view's
-- ante when the cue did not play (use_card stopped before apply_to_run, or native has no ease_ante line for a server ante move). No press
-- (a buy, a reroll): the server-vs-server ante follow.
local function voice_then_apply(r, view, before, eased, unblocked, no_handoff, press)
	local vopts = { deferred = true, no_handoff = no_handoff }
	if eased then vopts.native_eased, vopts.native_index, vopts.bought = eased.native_eased, eased.native_index, eased.bought end
	local voiced = F.voice_reply ~= nil and F.voice_reply(r, view, before, vopts)
	-- blockable: a press's visible move (a blocking 'after' effect animation queued BEFORE this) lands before the view is laid onto the rows, so
	-- the card the press moved is in its row when rows.lua looks for it by uid. Effect animations a caller queues AFTER this call (a redeem's
	-- use exit) never hold the apply back. `unblocked` (a redeem): the effect animations queued before it are Card:redeem's whole show, and the
	-- voucher's effect lands without waiting for them.
	ev("immediate", nil, function()
		if S.VIEW == view then pcall(F.apply_view, view) end -- a newer view renders itself through its own stream
		return true
	end, false, not unblocked)
	if press == nil then M.ante_follow(before, view)
	elseif not press.ante_done then M.pin_ante(view) end
	-- the player is the ONE money author: a reply it declines is surfaced, never cleaned up here (no second author, no native-stage read)
	if not voiced and type(before) == "table" and type(view) == "table" and before.money ~= view.money then
		log.warn("[SHOP] the player did not voice a reply that moved money (" .. tostring(before.money) .. " -> " .. tostring(view.money) .. ")")
	end
	return voiced
end

local function row_by_uid(rows, uid)
	if uid == nil then return nil end
	for i, r in ipairs(type(rows) == "table" and rows or {}) do
		if r.uid == uid then return r, i - 1 end
	end
	return nil
end
-- the row a shelf card stands for: by uid; a server that mints no uid (an old one) falls back to the stamped index + the key
-- the card was built from (shop_diff's identity-tuple rule). -> row, 0-based index | nil
local function locate(rows, card, stamp, key)
	if card.slatro_uid ~= nil then return row_by_uid(rows, card.slatro_uid) end
	local idx = card[stamp]
	local row = type(idx) == "number" and type(rows) == "table" and rows[idx + 1] or nil
	if row and row.uid == nil and row.key == key then return row, idx end
	return nil
end

local function center_key(card) return card.config and card.config.center and card.config.center.key end

-- keys of the native shelf's slots 1..idx+1 as the press saw them (Animation steps.buy_guard's identity when there is no uid)
local function shelf_prefix_of_cards(idx)
	local keys = {}
	for i = 1, idx + 1 do
		local c = G.shop_jokers and G.shop_jokers.cards[i]
		keys[i] = c and c.slatro_shop_key or false
	end
	return keys
end

local function uid_extra(idx, uid)
	return ',"index":' .. idx .. (uid ~= nil and (',"uid":"' .. tostring(uid) .. '"') or "")
end

-- the price a press pays on screen: vanilla's ease_dollars(-cost) (buy_from_shop :2472, reroll_shop :2860, Card:redeem :1845).
-- The player's cleanup is relative to the view before the press, so a press that eased hands it Animation steps.pre_eased (never a second ease).
local function eases(cost) return type(cost) == "number" and cost > 0 and rawget(_G, "ease_dollars") ~= nil end
local function pay(cost) if eases(cost) then pcall(ease_dollars, -cost) end end

local function why_text(r, why)
	local t
	if r then local ok, x = pcall(F.fail_text, r); if ok then t = x end end
	return tostring(t or why or "refused")
end

-- a press that paid on screen and was then refused (or never answered): the server's money is the view's, eased back
local function refund(st, view)
	if st.paid then F.queue_money_render(view) end
end

-- A bought joker / consumable lands on a row rows.lua owns (G.jokers / G.consumeables) inside vanilla's effect animation, AHEAD of the reply. The
-- press CLAIMS it there first (rows.claim, keyed by the offer uid: the server keeps that uid on the owned card, RunShop.addFromShop
-- keepingUid), so no apply removes it or builds its uid a second time; the action's end cleanups the claim: accepted = the view that lists
-- the uid owns this same Lua card (rows' own adoption writes every row stamp), refused = the card is handed back for its move home.
--   CLASS: a card on a server-owned row before its reply with no owner record; an apply of the pre-press view in that window removed it
--   as a stray and the reply rebuilt it (glide, vanish, pop-in). The same record a pack pick takes (lib/render/packs.lua).
local function cleanup_claim(st, accepted)
	local uid = st.claimed
	if uid == nil then return nil end
	st.claimed = nil
	local R = F.render.rows
	if not (R and R.cleanup) then return nil end
	return R.cleanup(uid, accepted)
end

-- A Buy and Use consumable and a redeemed voucher are vanilla's own G.FUNCS.use_card, CALLED at the press (the call a pack pick and a held
-- consumable's use make, lovely/packs.toml + lovely/use.toml): the shop slides away, the card is drawn to the play area, delay(0.2), the use,
-- then the tail (dissolve, state restore, the shop slides back) are vanilla's, in vanilla's order. For a Buy and Use that call is made by
-- vanilla's own buy_from_shop (button_callbacks.lua:2472-2474) inside its effect animation. The server-owned deciders are switched off at the source
-- (career stats / SMODS contexts by the use_card header, Card:redeem's by lovely/shop.toml, use_consumeable's effect body by use.body) and
-- the call carries `e.config.slatro_pack_exit`, the plain-data exit state built by `use_exit` below. The exit state is the only thing the
-- two sides share: the reply writes `accepted` / `refused` / `landed` / `voice`, vanilla's call reads them through BB.shop_use_*.
--
-- queue_behind: the events `fn` queues (through the mod's queue) sit right BEHIND `anchor`, the event that is running. The reply's voice
-- belongs between vanilla's use and the tail vanilla queued at the press, and the reply is only in when the wait completes.
local function queue_behind(anchor, fn)
	local q = G and G.E_MANAGER and G.E_MANAGER.queues and G.E_MANAGER.queues.base
	if not q then return fn() end
	local n0 = #q
	local r = fn()
	local moved = {}
	for i = n0 + 1, #q do moved[#moved + 1] = q[i] end
	for i = #q, n0 + 1, -1 do table.remove(q, i) end
	local at = #q
	for i = 1, #q do if q[i] == anchor then at = i; break end end
	for k, e2 in ipairs(moved) do table.insert(q, at + k, e2) end
	return r
end

-- the exit state vanilla's call carries. `cancelled` keeps the pack-tail gate off it (it is no pack pick); `on_tail` is asked from the
-- tail's own restore event (lovely packs.use_tail); `refused` switches the tail's dissolve off (lovely use.dissolve)
local function use_exit(kind)
	return { cancelled = true, refused = false, landed = false, accepted = false, shop_use = kind == "consumable" or nil, shop_redeem = kind == "voucher" or nil }
end

-- The ONE wait of a use: a blocking event queued where vanilla's use would start its effect (a consumable: BB.shop_use_press; a voucher:
-- BB.shop_use_wait right behind Card:redeem's show), ahead of the tail. It completes once the reply has landed; an accepted reply's voice
-- is queued behind it (ahead of the tail), a refused one plays nothing. no_delete: a refusal never drops it, it must run for the tail to.
local function queue_use_wait(ux)
	if ux.wait_queued or not Event then return end
	ux.wait_queued = true
	local p
	-- blocking only while the reply is out: a wait the reply has already beaten completes inside one pass, as vanilla's have no wait at all
	p = Event({ trigger = "immediate", blocking = not ux.landed, no_delete = true, func = function()
		if not ux.landed then return false end
		if ux.accepted and ux.voice then queue_behind(p, ux.voice) end
		return true
	end })
	ux.wait_ev = p
	F.bb_event(p)
end
local land_use = ctx.load_lib("lib/render/use_wait.lua") -- the one release (shared with use_action and packs_press)


-- the counter cues of a press's card (card.slatro_press = the press's { before, view, refused }): the renderer's view-fed ticks, by kind,
-- and the ante's. The ante cue stands where vanilla's own ease_ante line stands in Card:apply_to_run (the scope's ease_ante, BB.redeem_scope):
-- queued AT THAT CALL, one mod event with vanilla's own ease event's flags (immediate, blocking, blockable: common_events.lua:192), so it
-- sits right behind the "Redeemed!" event exactly where vanilla's would. It waits for the reply's view; then runs vanilla's own ease body
-- (vanilla_ease_body) with the SERVER's change (the two views of the press) and pins the view's value. A refused press (press.refused, set
-- by R.counter_cancel) and a left run show nothing. `press.ante_done` = the cue has finished (played or ended), see voice_then_apply.
local function counter_cues(card)
	local R, press = renderer(), type(card) == "table" and card.slatro_press or nil
	if type(press) ~= "table" then return nil end
	local cues = { ante = function()
		if not Event then return end
		press.ante_queued = true
		F.bb_event(Event({ trigger = "immediate", func = function()
			if press.refused or not S.ONLINE then return true end
			if type(press.view) ~= "table" then return false end -- the reply is not in yet
			local step = ShopDiff.ante_step(press.before, press.view)
			local body = step and vanilla_ease_body(step.by)
			if body then pcall(body) end
			M.pin_ante(press.view)
			press.ante_done = true
			return true
		end }))
	end }
	if R and R.counter_tick then
		cues.hands = function() R.counter_tick("hands", press) end
		cues.discards = function() R.counter_tick("discards", press) end
	end
	return cues
end
-- The six shop.buy_* markers sit inside buy_from_shop's body (lib/lovely_check.lua RUNTIME_IDS), so an in-game patch miss is only visible
-- once a buy's effect animation has run: the ids that card's branch passes through are checked then (space + add_to_deck + inflation on every buy, the
-- playing-card pair for a playing card, the jokers_purchased tally for a joker) and a miss goes out through the frame-200 check's line / plate.
local function check_markers(seen)
	local chk = ctx.load_lib and ctx.load_lib("lib/lovely_check.lua")
	if not (chk and type(F.lovely_rt_done) == "table") then return end
	local missing = chk.runtime_missing(rawget(_G, "BBR_LOVELY"), seen, F.lovely_rt_done)
	for id in pairs(seen) do F.lovely_rt_done[id] = true end
	local msg = chk.message(missing)
	if msg then
		F.logln(msg)
		F.popup(msg, G.C.RED, 12)
	end
end

-- the cost of row `idx` (0-based) of `view`[list]: the PRE view's price, never a later one (nil when the view has no such row)
local function row_cost(view, list, idx)
	local rows = type(view) == "table" and view[list]
	local r = type(rows) == "table" and rows[idx + 1] or nil
	return type(r) == "table" and tonumber(r.cost) or nil
end

W.event_set, W.new_track, W.claim, W.drop, W.first_ran = event_set, new_track, claim, drop, first_ran
W.step, W.shown, W.refuse, W.take_update, W.voice_then_apply, W.row_by_uid = step, shown, refuse, take_update, voice_then_apply, row_by_uid
W.locate, W.center_key, W.shelf_prefix_of_cards, W.uid_extra = locate, center_key, shelf_prefix_of_cards, uid_extra
W.eases, W.pay, W.why_text, W.refund, W.cleanup_claim = eases, pay, why_text, refund, cleanup_claim
W.use_exit, W.queue_use_wait, W.land_use, W.counter_cues = use_exit, queue_use_wait, land_use, counter_cues
W.check_markers, W.row_cost = check_markers, row_cost
end
