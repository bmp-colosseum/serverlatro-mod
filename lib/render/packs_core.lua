-- Pack screen, calculation half: plain views in, plain steps out (what to build, what a pick or skip does). Pure.
-- lib/render/packs.lua runs the steps.
--
-- Technical notes:
-- Plain views in, plain steps out (no G, no Card, no Event, no F, no clock). lib/render/packs.lua is the shell that runs the steps.
--   animation_steps_open(view)               the screen to BUILD from view.openPack (key, picks, dealt hand, one build row per PackItem), or nil
--   animation_steps_pick(before, after, uid) ordered steps for one accepted pick: take the item (to its row / used / the deck), then either
--                                            the pack stays open (picks counter), closes, or closes and the NEXT pack opens (a chained tag pack)
--   animation_steps_skip(before, after)      steps for an accepted skip: close, and open the next pack when the reply carries one
--   shown(view) / apply(shown, steps)        the screen's bookkeeping, for the idempotence / round-trip laws the spec pins
-- Server truth only: "did the pack close / which item was taken" compares the view before with the view after, never native state.

local M = {}

local function nonempty(t) return type(t) == "table" and next(t) ~= nil end

local TAKE_TO = { JOKER = "jokers", CARD = "deck" }

-- the build row of one PackItem: plain data, absent maps are nil
local function item_row(it)
	return {
		uid = it.uid, slot = it.slot, type = it.type, key = it.key, name = it.name,
		rank = it.rank, suit = it.suit,
		enhancement = (it.enhancement ~= nil and it.enhancement ~= "NONE") and it.enhancement or nil,
		seal = (it.seal ~= nil and it.seal ~= "NONE") and it.seal or nil,
		edition = (it.edition ~= nil and it.edition ~= "NONE") and it.edition or nil,
		stickers = it.stickers,
		pickable = it.pickable ~= false, needs_reply = it.pickNeedsReply ~= false,
	}
end

local function items_of(op)
	local out = {}
	for _, it in ipairs(type(op) == "table" and op.items or {}) do
		if type(it) == "table" and it.uid ~= nil then out[#out + 1] = item_row(it) end
	end
	table.sort(out, function(a, b) return (tonumber(a.slot) or 0) < (tonumber(b.slot) or 0) end)
	return out
end

function M.animation_steps_open(view)
	local op = type(view) == "table" and view.openPack or nil
	if not nonempty(op) then return nil end
	return {
		key = op.key,
		picks = tonumber(op.picksLeft) or 1,
		deals_hand = op.dealsHand == true,
		items = items_of(op),
	}
end

-- Does a pick of the item `uid` move at the press (an optimistic take)? Read from the CURRENT view (server vs server), never from the row
-- the card was built with: a Mega pack's second item is judged by the view after the first pick (the row may have filled), and the server
-- owns the hold flag (pickNeedsReply = false is its promise that the whole visible result is on the messages). Only a joker or a playing card
-- is taken at the press; a consumable's pick is the player's own act and takes the `pressed` path. Missing item / flag = held (true).
function M.takes_at_press(view, uid, item_type)
	if item_type ~= "CARD" and item_type ~= "JOKER" then return false end
	local op = type(view) == "table" and view.openPack or nil
	for _, it in ipairs(type(op) == "table" and type(op.items) == "table" and op.items or {}) do
		if type(it) == "table" and it.uid == uid then return it.pickNeedsReply == false end
	end
	return false
end

local function uid_set(items)
	local s = {}
	for _, it in ipairs(items or {}) do s[it.uid] = it end
	return s
end

local function same_pack(a, b)
	if a == nil or b == nil or a.key ~= b.key then return false end
	local before = uid_set(a.items)
	for _, it in ipairs(b.items) do if not before[it.uid] then return false end end
	return true
end

-- Is the view's open pack one the screen already opened (`last` = the animation steps it was opened from)? The pack's identity is the server's: its key
-- and its items' uids, a pick only shrinks the set. A view that still carries a pack this screen opened and closed (a skip's reply is still
-- in flight, so the view is stale) is that pack, never a new one to open.
--   CLASS: "the view has a pack and native shows none" read as "open one" (a level, answered from native state) instead of "the server
--   opened a pack that is not the one this screen already had" (an edge, server vs server by pack identity).
function M.is_known_pack(last, view)
	local p = M.animation_steps_open(view)
	return p ~= nil and last ~= nil and same_pack(last, p)
end

local function row_has(rows, uid)
	for _, r in ipairs(type(rows) == "table" and rows or {}) do if type(r) == "table" and r.uid == uid then return true end end
	return false
end

-- where a picked item went, read from the AFTER view (server vs server): a joker lands in the joker row, a playing card in the deck, a
-- consumable is USED in its pack (or kept: it is in the consumable row)
local function destination(it, after)
	if it.type == "CONSUMABLE" then return row_has(after and after.consumables, it.uid) and "consumables" or "use" end
	return TAKE_TO[it.type] or "use"
end

local function sole_taken(b, a)
	local after = uid_set(a and a.items)
	local gone = {}
	for _, it in ipairs(b.items) do if not after[it.uid] then gone[#gone + 1] = it end end
	return gone
end

function M.animation_steps_pick(before, after, uid)
	local b, a = M.animation_steps_open(before), M.animation_steps_open(after)
	local ops = {}
	if b == nil then
		if a ~= nil then ops[#ops + 1] = { op = "open", animation_steps = a } end
		return ops
	end
	local gone
	if a ~= nil and same_pack(b, a) then gone = sole_taken(b, a) else gone = {} end
	if uid ~= nil then
		gone = {}
		for _, it in ipairs(b.items) do if it.uid == uid then gone[1] = it end end
	end
	local after_view = type(after) == "table" and after or {}
	for _, it in ipairs(gone) do
		ops[#ops + 1] = { op = "take", uid = it.uid, to = destination(it, after_view), item = it }
	end
	if a ~= nil and same_pack(b, a) then
		if a.picks ~= b.picks or #gone > 0 then ops[#ops + 1] = { op = "picks", left = a.picks } end
	else
		ops[#ops + 1] = { op = "close" }
		if a ~= nil then ops[#ops + 1] = { op = "open", animation_steps = a } end
	end
	return ops
end

function M.animation_steps_skip(before, after)
	local b, a = M.animation_steps_open(before), M.animation_steps_open(after)
	local ops = {}
	if b ~= nil and not (a ~= nil and same_pack(b, a)) then ops[#ops + 1] = { op = "close" } end
	if a ~= nil and not (b ~= nil and same_pack(b, a)) then ops[#ops + 1] = { op = "open", animation_steps = a } end
	return ops
end

-- end_consumeable's delayfac for one reply's ops (button_callbacks.lua:2161 default 1, :2232 joker and :2239 playing card set 0.2): a
-- pick that took a joker or a playing card closes fast, a consumable used or kept and a skip close at 1. Plain ops in, number out.
function M.delay_fac(ops)
	for _, o in ipairs(ops or {}) do
		if o.op == "take" and (o.to == "deck" or o.to == "jokers") then return 0.2 end
	end
	return 1
end

-- Which side of the gate a frame is on: the one-line log is written once per take of the screen. state = { taken = bool }
function M.take(state, owned)
	local taken = state and state.taken == true
	if owned and not taken then return { taken = true }, true end
	if not owned and taken then return { taken = false }, false end
	return state or { taken = false }, false
end

-- Does a pick made now close the pack? The pack's last pick does (the pre view's picksLeft is 1 or less): known at the press from the view, so
-- an optimistic take queues its exit chain with the close decided; the reply only confirms it.
function M.closes_with_pick(view)
	local p = M.animation_steps_open(view)
	return p ~= nil and p.picks <= 1
end

-- the pick-count text the pack screen shows ("Choose N"), never below zero
function M.choices(left) return math.max(0, tonumber(left) or 0) end

-- ---- bookkeeping: what the screen shows, as plain data ----------------------------------------------------------------------
function M.shown(view)
	local p = M.animation_steps_open(view)
	if p == nil then return nil end
	local uids = {}
	for _, it in ipairs(p.items) do uids[#uids + 1] = it.uid end
	table.sort(uids, function(x, y) return tostring(x) < tostring(y) end)
	return { key = p.key, picks = p.picks, uids = uids }
end

function M.apply(shown, ops)
	local cur = shown
	for _, o in ipairs(ops or {}) do
		if o.op == "take" and cur then
			local keep = {}
			for _, u in ipairs(cur.uids) do if u ~= o.uid then keep[#keep + 1] = u end end
			cur = { key = cur.key, picks = cur.picks, uids = keep }
		elseif o.op == "picks" and cur then
			cur = { key = cur.key, picks = o.left, uids = cur.uids }
		elseif o.op == "close" then
			cur = nil
		elseif o.op == "open" then
			local uids = {}
			for _, it in ipairs(o.animation_steps.items) do uids[#uids + 1] = it.uid end
			table.sort(uids, function(x, y) return tostring(x) < tostring(y) end)
			cur = { key = o.animation_steps.key, picks = o.animation_steps.picks, uids = uids }
		end
	end
	return cur
end

-- ---- the fills from server of native Card:open -----------------------------------------------------------------------------
-- The open runs vanilla's Card:open; these are the plain numbers it is fed, all from server views.

-- the price native's open eases (card.lua Card:open: `if self.cost > 0 then ... ease_dollars(-self.cost)`): the PRE view's shelf row of
-- the pressed pack (0-based index). No such row (a tag pack, a reconnect, a chained pack) = 0: native takes its free branch (delay(0.2)).
function M.open_cost(pre_view, index)
	local rows = type(pre_view) == "table" and pre_view.packs or nil
	local row = type(rows) == "table" and type(index) == "number" and rows[index + 1] or nil
	local c = type(row) == "table" and tonumber(row.cost) or nil
	if c == nil or c <= 0 then return 0 end
	return c
end

-- ability.extra for a pack of `count` server items: native sizes its create loop as max(1, extra + booster_size_mod), so the fill from server is
-- count - mod and the loop runs once per server item
function M.pack_extra(count, size_mod)
	return (tonumber(count) or 0) - (tonumber(size_mod) or 0)
end

-- The grid a big pack's cards are laid in. SMODS sizes the pack area math.min(size, 5) cards wide and native's consumeable layout spreads
-- every card across it in ONE row, so past ~10 cards the cards are slivers nobody can read or pick. A pack of more than PACK_ROW cards
-- is laid in rows of PACK_ROW instead, the rows stacked upward and overlapping vertically so every card keeps its rank and suit corner
-- visible; a pack of PACK_ROW or fewer is nil (native's layout, unchanged). Only the card COUNT decides, never a deck or a pack key.
--   n          cards in the pack (the pack's size, not the cards that have arrived: the grid must not move as the cards come in)
--   card_w/h   one card's size; left/right  the x span the grid may use; budget_h  the height the rows may use in total
-- Answers { cols, rows, step_x, step_y, x0 } (x0 = the first column's left edge) or nil.
M.PACK_ROW = 10
function M.pack_grid(n, card_w, card_h, left, right, budget_h)
	n = tonumber(n) or 0
	if n <= M.PACK_ROW then return nil end
	local rows = math.ceil(n / M.PACK_ROW)
	local cols = M.PACK_ROW
	local span = math.max(card_w, right - left)
	local step_x = math.min(card_w * 1.05, (span - card_w) / (cols - 1))
	local width = card_w + step_x * (cols - 1)
	local step_y = math.min(card_h * 0.6, (math.max(card_h, budget_h) - card_h) / (rows - 1))
	return { cols = cols, rows = rows, step_x = step_x, step_y = step_y, x0 = left + (span - width) / 2 }
end

-- Where card number k (1-based, arrival order) sits in the grid: the column's left edge and how many rows up from the bottom row.
-- The first cards fill the TOP row, so the newest card is always the lowest and on top of the draw order.
function M.pack_slot(grid, k)
	local i = k - 1
	local row, col = math.floor(i / grid.cols), i % grid.cols
	return grid.x0 + col * grid.step_x, (grid.rows - 1 - row) * grid.step_y
end

return M
