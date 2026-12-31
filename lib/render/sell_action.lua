-- Part of lib/render/renderer.lua: selling a joker or consumable. The server's reply allows the sale.
--
-- Technical notes:
-- Covers press_sell, vanilla's Card:sell_card exit, and the sale gate. Loaded by renderer.lua (called with S, F, ctx, M, W) after
-- use_action.lua, whose lock and row helpers it reads from W. Never decides a sale: the server's verdict gates vanilla's exit event.
return function(S, F, ctx, M, W)
local log = ctx.log
local Core, ScreenAreas, ev = W.Core, W.ScreenAreas, W.ev
local held_uid, view_has_hand, wait_for_animation_exit_lock, release_exit_lock = W.held_uid, W.view_has_hand, W.wait_for_animation_exit_lock, W.release_exit_lock
local row_index_by_uid = M.row_index_by_uid
local take_update = M.take_update

-- A joker or consumable sold mid-blind. The renderer owns it like play / discard / use: the action goes out, the reply is taken in, the
-- card plays vanilla's own Card:sell_card (sell_by_vanilla below: its deciders are lovely-patched off, the server's verdict gates its
-- immediate event), and every reaction of the sale (selling_self, selling_card, remove_from_deck's ease) is vanilla's own walk answered from
-- the reply's entries; the stream voices the rest and the hand follows the view (a lifted boss debuff is the row's flag, written by
-- sync_hand as data). `idx` is the 0-based server row index.
local SELL_ACTION = { joker = "sellJoker", consumable = "sellConsumable" }
-- a refused sell: the reply's view was taken in by the action funnel (lib/action.lua process); a play in flight is untouched
local function sell_refuse(e, text, reply)
	F.logln("renderer: sell " .. text)
	if not (type(reply) == "table" and reply.presented) then F.popup("CAN'T SELL: " .. string.upper(text), G.C.RED) end
	if e then e.disable_button = nil end
end
-- The VIEW-only precondition of a sell, by the pressed card's own uid: the view still lists that row and does not say it is
-- unsellable. Asked at the press and again at the dequeue of a press queued behind a held action (its index may have moved: the uid
-- is the identity, the server resolves by it). Returns true, or false + the toast text.
local function sell_uid_guard(view, kind, uid)
	local rows = view and (kind == "joker" and view.jokers or view.consumables)
	if rows == nil then return true end -- a view that lists no rows cannot contradict the press: the server decides
	local at = row_index_by_uid(rows, uid)
	if at == nil then return false, "ROWS CHANGED" end
	if rows[at + 1].sellable == false then return false, "CAN'T SELL" end
	return true
end
M.sell_uid_guard = sell_uid_guard

-- The exit of a sale is vanilla's own Card:sell_card (card.lua:1912-1975 of the pinned dump), CALLED for every sale: the buttons go, 'after 0.2'
-- coin2 + juice (:1928-1932), the 0.2 s effect animation, then ONE immediate event for what cannot be taken back (the money ease and the dissolve, :1943-1945).
-- A sale that does not react (no SELL_SELF rule) starts it AT THE PRESS and that event waits for the reply's verdict; a reacting one starts it at
-- the reply, behind its selling_self walk. Both decide nothing: lovely/render.toml render.sell_gate holds the event (BB.sell_gate: it returns
-- false, and the manager retries it every frame, until the verdict is in; a refusal ends it with the card kept, the locks let go), eases the
-- SERVER's sell value when the row carries one, and render.sell_game_call switches off the Verdant Leaf disable that event would make (the server's
-- boss status is the only truth, run.lua). So the card leaves at max(vanilla's own effect_animation, the reply). card.slatro_sale = { verdict = nil | "yes" |
-- "no", value = the row's sellValue } per press.
local IN_EXIT = nil -- the card whose own exit sell_by_vanilla is running: the only direct Card:sell_card call that reaches the native body
local QUEUED = setmetatable({}, { __mode = "k" }) -- card -> sale of a press not yet answered (it may sit in the action queue, nothing on the card yet)
local function sell_by_vanilla(card, sale)
	card.slatro_sale = sale
	local saved = IN_EXIT
	IN_EXIT = card
	local ok, err = pcall(function() card:sell_card() end)
	IN_EXIT = saved
	if not ok then
		-- vanilla's exit threw: no dissolve is coming, so the card must not be marked as leaving (the row screen fixer removes it, the
		-- server having sold it) and the sale holds nothing
		sale.failed = true
		card.slatro_sale = nil -- no gate event is coming to clear it: a refusal that follows must leave the card sellable
		log.warn("[RENDERER] sell: vanilla's Card:sell_card failed: " .. tostring(err))
		local c = G and G.CONTROLLER
		if c and c.locks then c.locks.selling_card = nil end
	end
end

-- Is the screen too busy for a sale? Vanilla's Card:can_sell_card (card.lua:1640-1645) refuses while G.play holds cards or the
-- controller is locked or STOP_USE is up. Our steps playback runs on the mod's own event player, so the same refusal is asked of the
-- player's own state (F.player.active: a stream is being voiced) and of G.play. The controller lock and STOP_USE are NOT asked: our own
-- first sale holds them for its effect animation, and a second sell pressed meanwhile queues behind it (action.lua) instead of being refused. Pure.
function M.sell_blocked(facts)
	return type(facts) == "table" and (facts.player_active == true or (tonumber(facts.play_cards) or 0) > 0)
end
local function sell_facts()
	local pl = F.player
	return { player_active = pl ~= nil and pl.active ~= nil and pl.active() == true,
		play_cards = G and G.play and G.play.cards and #G.play.cards or 0 }
end
function M.sell_busy() return S.ONLINE == true and M.sell_blocked(sell_facts()) end
-- BB.sell_gate (the answer of render.sell_gate): nil = the sale is accepted, vanilla's event goes on; false = hold it a frame; true = refused, it ends.
function M.sell_gate(card, area)
	local sale = card.slatro_sale
	if type(sale) ~= "table" then return nil end
	if sale.verdict == nil then
		-- a record dropped without a verdict (the run left, the connection ended): nothing is held for the reply any more
		if F.action_held() and card.area == area then return false end
		sale.verdict = "no"
	end
	if sale.verdict == "yes" then return nil end
	card.slatro_sale = nil
	local c = G and G.CONTROLLER
	if c then -- vanilla's last event (card.lua:1951-1957) is skipped with the rest of the body: its locks go here
		if c.locks then c.locks.selling_card = nil end
		if c.recall_cardarea_focus then c:recall_cardarea_focus(area == G.jokers and "jokers" or "consumeables") end
	end
	return true
end


-- The server's sell value of the pressed row in the view the sale was sent against: by the card's own uid (an index only when the
-- caller has none), the row's `sellValue`; nil when the view does not list it. Pure.
function M.sale_value(view, kind, uid, idx)
	local rows = type(view) == "table" and (kind == "joker" and view.jokers or view.consumables) or nil
	if type(rows) ~= "table" then return nil end
	local at = uid ~= nil and row_index_by_uid(rows, uid) or idx
	local row = at ~= nil and rows[at + 1] or nil
	return type(row) == "table" and tonumber(row.sellValue) or nil
end

-- The request's extra fields of a sale. A sale that names its card by uid sends the row index of THAT uid in the view it is sent against
-- (a function(view): a press queued behind another sale is sent against the first reply's view, never against the index read at the
-- press); the server resolves by the uid. Without a uid the caller's slot goes out alone (an unstamped legacy card). Pure.
function M.sell_extra(kind, uid, idx)
	if uid == nil then return ',"index":' .. idx end
	return function(view)
		local rows = type(view) == "table" and (kind == "joker" and view.jokers or view.consumables) or nil
		local at = row_index_by_uid(rows, uid)
		return ',"index":' .. (at or idx) .. ',"uid":"' .. tostring(uid) .. '"'
	end
end

-- `uid` is the PRESSED CARD's own server uid (the add-on refuses a card the view does not list); `idx` is the row index of that uid.
-- A caller with no uid (an unstamped legacy card) sends the index alone: the renderer never names a row it did not find by uid.
function M.press_sell(e, card, kind, idx, uid)
	if F.action_held() and uid == nil then -- a uid press queues behind the held action (below); a bare one waits
		F.wait_notice()
		if e then e.disable_button = nil end
		return
	end
	if not S.CONN then log.warn("[RENDERER] no connection to the server: the sell is not sent"); return sell_refuse(e, "no connection to the server") end
	-- the same refusal vanilla's can_sell_card gives while a hand scores or a steps plays: nothing is sent, the card stays untouched
	if M.sell_busy() then return sell_refuse(e, "busy") end
	local area = card.area
	local pre_view0 = S.VIEW
	local sale = { verdict = nil, started = false }
	QUEUED[card] = sale -- marked at the press: a second press of this card while its sale waits in the queue is a no-op (sell_add_on), not a toast
	-- a reacting sale (the view's row carries a SELL_SELF rule) starts at the reply; any other plays vanilla's exit at the press
	local reacts = false
	if kind == "joker" and type(pre_view0) == "table" and type(pre_view0.jokers) == "table" then
		local at = uid ~= nil and row_index_by_uid(pre_view0.jokers, uid) or idx
		reacts = at ~= nil and Core.sell_reacts(pre_view0.jokers[at + 1])
	end
	local extra = M.sell_extra(kind, uid, idx)
	local function refused(r, why2)
		sale.verdict = "no"
		QUEUED[card] = nil
		card.slatro_selling = nil
		release_exit_lock()
		if sale.started and card.area == area and area and area.remove_from_highlighted then pcall(function() area:remove_from_highlighted(card) end) end
		sell_refuse(e, F.fail_text(r) or tostring(why2), r)
	end
	local began, why = F.action(SELL_ACTION[kind], extra, function(r, why2, pre)
		QUEUED[card] = nil
		if not (r and r.accepted) then return refused(r, why2) end -- (a queued press: its record is not `started`, so its refusal lands here)
		M.stats.sells = (M.stats.sells or 0) + 1
		local before = pre or pre_view0
		take_update(r.view)
		wait_for_animation_exit_lock() -- released by the last event below, after the stream and the exit
		F.logln("renderer: sell -> server sold " .. kind .. " " .. idx)
		card.slatro_selling = true -- the row screen fixers leave the exit alone (render/rows.lua game_is_removing)
		M.retire(card)
		if card.children then
			if card.children.use_button then pcall(function() card.children.use_button:remove() end); card.children.use_button = nil end
			if card.children.sell_button then pcall(function() card.children.sell_button:remove() end); card.children.sell_button = nil end
		end
		if not reacts then sale.value = M.sale_value(before, kind, uid, idx); sale.silent = sale.value == nil end -- a reacting sale's ease is vanilla's own sell_card
		if not reacts and not sale.started then sell_by_vanilla(card, sale) end -- a press queued behind another action starts here, at its dequeue
		sale.verdict = "yes"
		if sale.failed then card.slatro_selling = nil end -- vanilla's exit threw (sell_by_vanilla): the screen fixers take the card out
		local eased_at = (reacts or sale.value ~= nil) and SELL_ACTION[kind] or nil -- the sale's ease is already queued by vanilla's order: the player's baseline moves by it
		local before_rows = type(before) == "table" and (kind == "joker" and before.jokers or before.consumables) or nil
		local eased_idx = eased_at and (uid ~= nil and row_index_by_uid(before_rows, uid) or idx) or nil
		local rep = r
		do
			-- vanilla's own sale walk for EVERY sale (not only the ones guessed to react): Card:sell_card (card.lua:1912-1975) at the reply
			-- when it has not started (its selling_self calculate FIRST, then the coin / money / dissolve events behind that text), then
			-- G.FUNCS.sell_card's own selling_card raise (button_callbacks.lua pinned dump :2365-2369). The jokers' generic calculate answers
			-- from the active walks; what the walks own the event player does not voice twice.
			local jc = F.joker_calc
			card.slatro_press = { before = before, view = r.view } -- the sale's two server views: what its leaving shows (M.view_remove_from_deck)
			local active = jc and jc.arm_sale(r.replay, r.view, before, r.events, { uid = uid, slot = idx }, reacts) or 0
			if active > 0 then
				local rest = jc.without_owned(r)
				rep = setmetatable({ replay = rest.replay, events = rest.events }, { __index = r })
			end
			if reacts then sell_by_vanilla(card, sale); if sale.failed then card.slatro_selling = nil end end
			if jc then
				pcall(jc.raise_selling_card, card)
				if active > 0 then pcall(jc.walk_done, "selling_self"); pcall(jc.walk_done, "selling_card") end
			end
		end
		-- The sale's money event is queued at RUN time by the last event of vanilla's chain (card.lua:1944: the reacting sell_card queued
		-- above, or the gate's own event for any other sale), so it lands straight behind whatever the mod queued here. The mod's
		-- own bookkeeping (the stream's drain, the view apply, the lock release) is therefore non-blocking: a blocking event is a pass
		-- vanilla's chain does not have, and each one delays vanilla's own "+$N" (the same rule as a consumable use's tail, no_handoff).
		local voiced = F.voice_reply ~= nil and F.voice_reply(rep, r.view, before, { deferred = true, no_handoff = true, native_eased = eased_at, native_index = eased_idx })
		ev("immediate", nil, function()
			-- the sale's own reply view: a newer view renders itself through its own stream
			if S.VIEW == r.view then
				if view_has_hand(r.view) then M.sync_hand(r.view.hand) end
				pcall(F.apply_view, r.view)
			end
			return true
		end, { blocking = false })
		if not voiced and not eased_at then F.queue_money_render(r.view) end
		if reacts then
			-- vanilla's own chain is still queued behind us and a blocking effect_animation here would hold its money event: the lock lets go when vanilla's
			-- sell_card lets go of its own (locks.selling_card, its last event), on a retry that blocks nothing
			ev("immediate", nil, function()
				local c = G and G.CONTROLLER
				if c and c.locks and c.locks.selling_card then return false end
				release_exit_lock()
				return true
			end, { blocking = false, blockable = false })
		else
			ev("after", 0.1, function() release_exit_lock(); return true end, { blocking = false }) -- the LAST event, queued behind the stream (voice_reply emits synchronously)
		end
	end, { e = e, label = SELL_ACTION[kind], before = function(v) return v end,
		-- the press starts vanilla's sale: the buttons go and the exit is queued at once, its gate waits for the verdict
		start = function()
			sale.started = true
			wait_for_animation_exit_lock()
			if card.children then
				if card.children.use_button then pcall(function() card.children.use_button:remove() end); card.children.use_button = nil end
				if card.children.sell_button then pcall(function() card.children.sell_button:remove() end); card.children.sell_button = nil end
			end
			if not reacts then sell_by_vanilla(card, sale) end
		end,
		still_valid = function() return card.area == area end,
		-- ONLINE only (where the card sits is animation, never the verdict; a sale the server accepted lands as accepted)
		still_valid_started = function() return S.ONLINE == true end,
		moved_on = function(r, rec) QUEUED[card] = nil; return F.moved_on_take_update(r, rec) end,
		-- a refusal (or no reply, or a card that moved): the gate passes without the dissolve, the card stays; the reply's view is taken in
		undo_press = refused,
		-- two quick sells: the second queues behind the first (FIFO, depth 2) and goes out against the first reply's view if its uid is
		-- still listed there (the legacy shop path did the same, hooks/shop.lua sell_guard)
		queue = uid ~= nil or nil,
		guard = uid ~= nil and function(view) return sell_uid_guard(view, kind, uid) end or nil })
	if began == false then QUEUED[card] = nil end
	if began == false and why == "guard" then log.warn("[RENDERER] sell refused by its guard: the view no longer lists the card") end
end

-- sell_card: screen_areas.lua names `sell` (online, an owned phase but the run-end overlay). The subject is the pressed card's OWN uid:
-- a card the view does not list is refused (SYNCING, press again), never sold by its native slot. A face-down stand-in has no uid on
-- the messages: its subject is the server slot of the view row it was drawn for (rows.lua hidden_slot_of). An unstamped card is not ours.
function M.sell_add_on(e)
	local card = e and e.config and e.config.ref_table
	if not (card and S.CONN and ScreenAreas.screen_area("sell_card", S.VIEW, S.ONLINE) == "sell") then return BB.PASS end
	if F.joker_reorder_out and F.joker_reorder_out() then return BB.PASS end
	if card.slatro_sale ~= nil or card.slatro_selling or (QUEUED[card] ~= nil and F.action_held()) then return nil end -- this card's sale is already out or queued (a second press of one card)
	if card.area == G.jokers and card.slatro_hidden then
		-- a face-down Amber Acorn stand-in has no uid on the messages: it sells by the server slot its row holds in the view
		local slot = F.render.rows.hidden_slot_of(card, S.VIEW)
		if slot == nil then
			F.logln("renderer: sell refused: the view lists no face-down row for this stand-in")
			F.popup("SYNCING - TRY AGAIN", G.C.RED)
			if e then e.disable_button = nil end
			return nil
		end
		return M.press_sell(e, card, "joker", slot, nil)
	end
	local kind, rows
	if card.area == G.consumeables then kind, rows = "consumable", S.VIEW.consumables
	elseif card.area == G.jokers and card.ability and card.ability.set == "Joker" then kind, rows = "joker", S.VIEW.jokers end
	if not kind then return BB.PASS end
	local uid = held_uid(card)
	if uid == nil then return BB.PASS end
	local idx = row_index_by_uid(rows, uid)
	if idx == nil then
		F.logln("renderer: sell refused: the view does not list card " .. tostring(uid))
		F.popup("SYNCING - TRY AGAIN", G.C.RED)
		if e then e.disable_button = nil end
		return nil
	end
	return M.press_sell(e, card, kind, idx, uid)
end

-- THE ONE DOOR. The native sell function is Card:sell_card; G.FUNCS.sell_card is only the button's way to it. Another mod that sells
-- a card by calling Card:sell_card directly lands in the same add-on chain as the button (BB.sell_card, the dispatcher of the
-- G.FUNCS.sell_card patch) with a synthesized e, so every add-on (the row-order flush, the legacy shop add-on, this renderer) answers it.
-- true = the call was taken (sent, queued, refused, or a no-op) and the native body must not run; false = the native body runs, only
-- for (1) this renderer's own exit (IN_EXIT) or (2) a add-on's native_run (the dispatcher is inside the sell_card native). While online
-- a add-on chain that PASSes is never a fall-through to a local sale. Any other call on a card already selling is a no-op.
function M.sell_call(card)
	if type(card) ~= "table" or IN_EXIT == card then return false end
	local bbt = rawget(_G, "BB")
	if type(bbt) ~= "table" then return false end
	if bbt.in_native and bbt.in_native("sell_card") then return false end
	if card.slatro_sale ~= nil or card.slatro_selling then return true end
	if type(bbt.sell_card) == "function" then
		local native = bbt.NATIVE and bbt.NATIVE.sell_card or function(ee) return G.FUNCS.sell_card(ee) end
		bbt.sell_card(native, { config = { ref_table = card } })
	end
	return true
end

-- the answers of lovely/shop.toml (shop.sell_card_call, shop.can_sell_card)
local bb = rawget(_G, "BB")
if type(bb) == "table" then bb.sell_call, bb.sell_busy = M.sell_call, M.sell_busy end
end
