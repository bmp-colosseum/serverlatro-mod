-- Shop screen, calculation half: compares what a shelf shows with the server's rows and plans destroy, create, move and change steps. Pure.
--
-- Technical notes:
-- No G, no Card, no clock. Loaded through ctx.load_lib in the game, loadfile in a bare spec (test/shop_diff_spec.lua).
--   * diff(shown, rows): what ONE shelf area (main row, vouchers, packs) draws now against the server's rows, as ordered
--     DESTROY / CREATE / MOVE / CHANGE steps keyed by the S2 offer uid. A server that mints no uid (an old one) falls back to the identity
--     tuple (key, edition, occurrence), so the SAME card is still found again after a reroll that kept it. A row change is DESTROY + CREATE.
--   * apply(shown, steps) simulates the steps on a list (the spec's round-trip property: apply(a, diff(a, b)) == b and
--     diff(a, a) == {}).
--   * shelf_width: the ONE shelf-width rule (vanilla change_shop_size, common_events.lua:1097-1118, T.w = slots * 1.02 * CARD_W). The legacy
--     code had two (sync.lua used 1.01, shop.lua 1.02); both callers now ask here.
--   * the press guards that only read the view moved here from lib/hooks/shop.lua (buy_guard, sell_guard, reroll_predictable), with the
--     press identity by uid when the row has one.

local M = {}

M.SHELF_W = 1.02

-- width of the main shelf for `slots` cards of width `card_w`; nil when either is not a number
function M.shelf_width(slots, card_w)
	if type(slots) ~= "number" or slots < 0 or type(card_w) ~= "number" then return nil end
	return slots * M.SHELF_W * card_w
end

-- what the shop's main row must change to hold the server's slot count. `limit` / `width` are what the area shows now.
-- nil when the view has no slot count, else { limit = bool, width = bool, want_w = n }
function M.shop_row_size_change(slots, limit, width, card_w)
	local want_w = M.shelf_width(slots, card_w)
	if want_w == nil then return nil end
	return { limit = limit ~= slots, width = type(width) ~= "number" or math.abs(width - want_w) > 1e-6, want_w = want_w }
end

-- ---- identity ----------------------------------------------------------------------------------------------------------------------

local function sig_of(r)
	-- everything a built card cannot change in place; the price is not part of it (CHANGE restamps it)
	return table.concat({ tostring(r.kind), tostring(r.key), tostring(r.size), tostring(r.edition),
		tostring(r.eternal == true), tostring(r.perishable == true), tostring(r.rental == true) }, "|")
end

-- ordered items of one shelf's rows: { id, sig, cost }. A row with no uid takes the identity tuple + its occurrence number.
function M.items(rows)
	local out, seen = {}, {}
	for _, r in ipairs(type(rows) == "table" and rows or {}) do
		if type(r) == "table" then
			local id = r.uid
			if id == nil then
				local base = "~" .. tostring(r.key) .. "|" .. tostring(r.size) .. "|" .. tostring(r.edition)
				seen[base] = (seen[base] or 0) + 1
				id = base .. "#" .. seen[base]
			end
			out[#out + 1] = { id = id, sig = sig_of(r), cost = r.cost }
		end
	end
	return out
end

-- ---- what a shelf buy shows and where the card goes --------------------------------------------------------------------------------

-- where a bought shelf row goes: "joker" | "consumable" | "deck" (a playing card); "play" for Buy and Use (the use exit's table)
function M.buy_destination(row, use)
	if use then return "play" end
	local k = type(row) == "table" and row.kind or nil
	if k == "JOKER" then return "joker" end
	if k == "PLAYING_CARD" then return "deck" end
	return "consumable"
end

-- a view the shop may START a visible move against at the press: the server's own row flag already says it will accept
function M.buy_start_predictable(view, idx, use)
	if type(view) ~= "table" or view.phase ~= "SHOP" or view.openPack ~= nil then return false end
	local row = view.shop and view.shop[idx + 1]
	if type(row) ~= "table" or type(row.cost) ~= "number" then return false end
	if use then return row.canBuyAndUse == true end
	return row.affordable == true
end

function M.redeem_start_predictable(view, row)
	if type(view) ~= "table" or view.phase ~= "SHOP" or view.openPack ~= nil then return false end
	return type(row) == "table" and row.affordable == true and type(row.cost) == "number"
end

-- the view the player's money cleanup is measured from once the press already eased `delta` dollars on screen (the player's ease is
-- relative: planning from the true pre-view money would ease the price twice). Server-vs-server arithmetic; nil in -> nil out.
function M.pre_eased(view, delta)
	if type(view) ~= "table" then return view end
	local d, m = tonumber(delta), tonumber(view.money)
	if d == nil or m == nil or d == 0 then return view end
	local copy = {}
	for k, v in pairs(view) do copy[k] = v end
	copy.money = m + d
	return copy
end

-- The scope vanilla's Card:apply_to_run runs in for a voucher redeem (lovely/shop.toml shop.apply_to_run). The body is the redeem's
-- PRESENTATION (copy_card + the voucher area's emplace, and the HUD cue of ease_ante) mixed with its
-- DECIDERS (every G.GAME.* number, the queued G.GAME events, G.hand:change_size, the profile unlock): the numbers are the server's view's, so
-- the deciders are switched off at the source, in the body's own scope, by shadowing what they write through:
--   G.GAME.round_resets    a scratch table that reads through (the writes land nowhere), every other G.GAME write is dropped
--   G.E_MANAGER:add_event  every event the body queues is a decider (each sets a G.GAME number or a card limit); dropped
--   G.hand:change_size     dropped (the hand size is the view's: renderer.take_update)
--   check_for_unlock       dropped (a server run writes nothing to the profile)
--   ease_hands_played / ease_discard / ease_ante   native's RELATIVE eases, by an amount native decided: replaced by `cues` (the caller's
--                          view-fed cue, called with no amount: the number is the server's. The counters' are lib/render/core.lua
--                          counter_ticks; the ante's is shop_support.lua counter_cues, which eases the view's change with vanilla's own
--                          ease_ante), or dropped when no cue is given. A counter is never moved by native's amount.
-- The presentation functions are global and untouched: they run on the real G. One scope for every voucher call shape: no branch per voucher.
-- Pure: `G` comes in, a scope comes out. nil in -> nil out.
function M.render_scope(G, cues)
	if type(G) ~= "table" then return nil end
	cues = type(cues) == "table" and cues or {}
	local function off() end
	local game = type(G.GAME) == "table" and G.GAME or {}
	local resets = setmetatable({}, { __index = game.round_resets })
	local scoped_game = setmetatable({ round_resets = resets }, { __index = game, __newindex = function() end })
	local scoped = setmetatable({
		GAME = scoped_game,
		E_MANAGER = setmetatable({ add_event = off }, { __index = G.E_MANAGER }),
		hand = setmetatable({ change_size = off }, { __index = G.hand }),
	}, { __index = G })
	return { G = scoped, check_for_unlock = off,
		ease_hands_played = cues.hands and function() cues.hands() end or off,
		ease_discard = cues.discards and function() cues.discards() end or off,
		ease_ante = cues.ante and function() cues.ante() end or off }
end

-- The ante a press moved, server-vs-server: the view the press was sent from against the reply's. -> { from, by } or nil (no change, or
-- either view sends no ante). Pure; native's amount is never read.
function M.ante_step(before, view)
	local a, b = type(before) == "table" and before.ante, type(view) == "table" and view.ante
	if type(a) ~= "number" or type(b) ~= "number" or a == b then return nil end
	return { from = a, by = b - a }
end

-- the price the reroll press eases at once (vanilla reroll_shop: ease_dollars(-cost) when cost > 0), from the view the press saw; 0 = free
function M.reroll_price(view)
	local c = type(view) == "table" and tonumber(view.rerollCost) or nil
	return (c ~= nil and c > 0) and c or 0
end

-- ---- the animation steps ----------------------------------------------------------------------------------------------------------------------

-- shown: ordered items { id, sig, cost } this writer drew; rows: the server's rows. -> ops (each op names an id and, for CREATE,
-- carries the item; index is 1-based, in the list as it stands after the earlier ops)
function M.diff(shown, rows)
	local want = M.items(rows)
	local want_by = {}
	for i, it in ipairs(want) do want_by[it.id] = { it = it, i = i } end
	local ops, cur = {}, {}
	for _, s in ipairs(shown or {}) do
		local w = want_by[s.id]
		if w and w.it.sig == s.sig then
			cur[#cur + 1] = s
		else
			ops[#ops + 1] = { op = "DESTROY", id = s.id }
		end
	end
	for i, w in ipairs(want) do
		local c = cur[i]
		if c and c.id == w.id then
			if c.cost ~= w.cost then ops[#ops + 1] = { op = "CHANGE", id = w.id, cost = w.cost }; cur[i] = { id = c.id, sig = c.sig, cost = w.cost } end
		else
			local at
			for j = i + 1, #cur do if cur[j].id == w.id then at = j; break end end
			if at then
				local moved = table.remove(cur, at)
				table.insert(cur, i, moved)
				ops[#ops + 1] = { op = "MOVE", id = w.id, index = i }
				if moved.cost ~= w.cost then ops[#ops + 1] = { op = "CHANGE", id = w.id, cost = w.cost }; cur[i] = { id = moved.id, sig = moved.sig, cost = w.cost } end
			else
				table.insert(cur, i, { id = w.id, sig = w.sig, cost = w.cost })
				ops[#ops + 1] = { op = "CREATE", id = w.id, index = i, item = { id = w.id, sig = w.sig, cost = w.cost } }
			end
		end
	end
	return ops
end

-- ops applied to a copy of `shown` -> the new ordered items
function M.apply(shown, ops)
	local cur = {}
	for i, s in ipairs(shown or {}) do cur[i] = { id = s.id, sig = s.sig, cost = s.cost } end
	local function find(id) for i, s in ipairs(cur) do if s.id == id then return i end end end
	for _, o in ipairs(ops or {}) do
		if o.op == "DESTROY" then
			local i = find(o.id); if i then table.remove(cur, i) end
		elseif o.op == "CREATE" then
			table.insert(cur, math.min(o.index, #cur + 1), { id = o.item.id, sig = o.item.sig, cost = o.item.cost })
		elseif o.op == "MOVE" then
			local i = find(o.id)
			if i then local it = table.remove(cur, i); table.insert(cur, math.min(o.index, #cur + 1), it) end
		elseif o.op == "CHANGE" then
			local i = find(o.id); if i then cur[i].cost = o.cost end
		end
	end
	return cur
end

-- ---- the view-only press guards (moved from lib/hooks/shop.lua) ---------------------------------------------------------------------

-- may the reroll's visible half start at the press? Only when the view already says the server will accept it.
function M.reroll_predictable(view)
	if type(view) ~= "table" or view.phase ~= "SHOP" or view.openPack ~= nil then return false end
	local a = view.actions
	if not (type(a) == "table" and a.canReroll == true) then return false end
	if not (type(view.shop) == "table" and #view.shop > 0) then return false end
	local cost = tonumber(view.rerollCost)
	if cost == nil or cost < 0 then return false end
	return cost == 0 or (type(view.money) == "number" and view.money >= cost)
end

-- A buy is vouched for by the server's own row flag. The press's identity is its row uid when the row has one, else the shelf PREFIX
-- it saw (keys of slots 1..idx+1). -> true | false, text
-- `use` = the press is Buy and Use: its verdict is the row's canBuyAndUse (a full consumable row refuses Buy, never Buy and Use)
-- A press with a uid is judged on the row that carries that uid in THIS view, wherever it stands: a press queued behind another buy is
-- guarded against the reply's shelf, where the bought slot is gone and every row to its right moved one left. `idx` (the press-time
-- slot) is the identity only of a press without a uid.
function M.buy_row(view, idx, want_uid)
	local rows = view and view.shop
	if type(rows) ~= "table" then return nil end
	if want_uid == nil then return rows[idx + 1], idx end
	for i, r in ipairs(rows) do
		if type(r) == "table" and r.uid == want_uid then return r, i - 1 end
	end
	return nil
end

function M.buy_guard(view, idx, want_prefix, want_uid, use)
	local rows = view and view.shop
	if rows == nil then return true end -- a view that lists no shop cannot contradict the press: the server decides
	local row = M.buy_row(view, idx, want_uid)
	if not row then return false, "SHOP CHANGED" end
	if want_uid ~= nil then
		-- (the row was found by its uid)
	elseif want_prefix ~= nil then
		for i = 1, idx + 1 do
			if rows[i] == nil or rows[i].key ~= want_prefix[i] then return false, "SHOP CHANGED" end
		end
	end
	if use then
		if row.canBuyAndUse == true then return true end
		return false, "CAN'T USE"
	end
	-- a row vanilla keeps live and refuses at the press (check_for_buy_space): the press goes to the server, which refuses it
	if row.pressRefusal ~= nil then return true end
	if row.affordable == false then return false, "CAN'T BUY" end
	if row.affordable == nil and not (type(view.money) == "number" and type(row.cost) == "number" and view.money >= row.cost) then
		return false, "CAN'T BUY"
	end
	return true
end

-- `uid` / `want_n` are the press's identity (a face-down joker has no uid: the row count stands in)
function M.sell_guard(view, kind, idx, uid, want_n)
	local rows = view and (kind == "joker" and view.jokers or view.consumables)
	if rows == nil then return true end
	local row = rows[idx + 1]
	if not row then return false, "NOTHING TO SELL" end
	if uid ~= nil then
		if row.uid ~= uid then return false, "ROWS CHANGED" end
	elseif row.uid ~= nil or (want_n ~= nil and #rows ~= want_n) then
		return false, "ROWS CHANGED"
	end
	if row.sellable == false then return false, "CAN'T SELL" end
	return true
end

-- One line naming a shop: the ante and every card / voucher / pack key with its cost (the action log's "what was on the shelf").
local function keys_of(rows)
	local out = {}
	for i, r in ipairs(type(rows) == "table" and rows or {}) do
		out[i] = tostring(type(r) == "table" and (r.key or r.name or r.kind) or r) .. " $" .. tostring(type(r) == "table" and r.cost or "?")
	end
	return #out > 0 and table.concat(out, ", ") or "-"
end
function M.shop_line(view)
	if type(view) ~= "table" then return "no view" end
	return "ante " .. tostring(view.ante) .. " | cards: " .. keys_of(view.shop) .. " | vouchers: " .. keys_of(view.vouchers)
		.. " | packs: " .. keys_of(view.packs) .. " | reroll $" .. tostring(view.rerollCost)
end

return M
