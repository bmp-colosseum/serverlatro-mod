-- Joker and consumable rows, calculation half: compares the server's rows with what is drawn and plans destroy, create, move, change and slot steps. Pure.
--
-- Technical notes:
-- Plain tables in, plain steps out (DESTROY / CREATE / MOVE / CHANGE / SLOTS), so a table of cases and a few properties pin it without
-- the game.
-- A row is a list of ITEMS (M.items): { id, sig, vals, sell }.
--   id    the server uid. A face-down joker (Amber Acorn, key nil) has no uid, so the k-th hidden slot is "?k" (stand-ins are
--         interchangeable, which is why the server's order never reaches the client).
--   sig   everything baked into a fresh card: key, edition, stickers ("hidden" for a stand-in). A changed sig is a DIFFERENT card:
--         DESTROY + CREATE at the same slot, never a setter on a live card.
--   vals  the live-values stamp (canonical text); sell = the server's sell value. Both change in place (CHANGE); they are re-stamped
--         numbers, not identity.
-- SHOWN = { jokers = items, consumables = items, slots = { jokers=, consumables=, shop= } } is what the writer last drew.
-- animation_steps(shown, view_jokers, view_consumables, slots) returns the ordered steps:
--   DESTROY{row,id} (gone from the view, or its sig changed), then per row in view order CREATE{row,index,item} / MOVE{row,id,index},
--   then CHANGE{row,id,vals,sell}, then one SLOTS{jokers,consumables,shop} naming only the limits that differ.
-- Laws (test/rows_core_spec.lua): animation_steps(a, view_of(a)) == {} (idempotence); apply(shown, animation_steps(shown, v)) == items_of(v).
-- ORDER has one owner per row (M.ORDER_SCREEN_AREA):
--   jokers       "server": the order decides outcomes (Blueprint, the copy order), so the view's order is drawn and the player's drag
--                reaches the server as reorderJokers (lib/hooks/consumables.lua).
--   consumables  "player": the order decides nothing (vanilla picks among them by sort_id, never by place) and no action carries it, so
--                where a card sits is the player's choice. A card the view keeps stays where it is (no MOVE, ever), a rebuilt card takes
--                its own place, and a new card joins at the right end as vanilla's emplace does. The second law there: the same SET as the
--                view, with the kept cards in the order they were shown.
-- CLASS: positional matching instead of uid. The view's list order was drawn onto a row whose order the server never receives, so every view
-- taken in put a card the player had dragged back at its list place.

-- ctx.load_lib hands itself in as `...`, but a part that loads this file with its own loader (lib/ui_competitive.lua) passes nothing: with no
-- loader given, the game reads the file through SMODS.load_file (mod-relative) and only a pure spec falls back to the path.
-- CLASS: a pure file whose one dependency arrives only as a load argument some callers never pass (headless pvp_forfeit/pvp_reconnect: cannot open lib/dollar_slot.lua).
local load_lib = ...
local DollarSlot = load_lib and load_lib("lib/dollar_slot.lua")
	or (rawget(_G, "SMODS") and SMODS.load_file and assert(SMODS.load_file("lib/dollar_slot.lua", "serverlatro"))())
	or assert(loadfile("lib/dollar_slot.lua"))()

local M = {}

local function lv_text(rows)
	if type(rows) ~= "table" then return nil end
	local parts = {}
	for _, lv in ipairs(rows) do
		if type(lv) == "table" and lv.kind ~= nil and type(lv.amount) == "number" then
			parts[#parts + 1] = tostring(lv.kind) .. "=" .. tostring(lv.amount)
		end
	end
	if #parts == 0 then return nil end
	table.sort(parts)
	return table.concat(parts, ",")
end

-- hidden_slot(rows, id) -> the 0-based server slot of the stand-in item `id` ("?k" = the k-th face-down row of the view), nil when
-- the view has no such row. Pure: the slot comes from the view's own row order, never from where a native card sits.
function M.hidden_slot(rows, id)
	local k = type(id) == "string" and tonumber(id:match("^%?(%d+)$")) or nil
	if not k then return nil end
	local seen = 0
	for i, r in ipairs(type(rows) == "table" and rows or {}) do
		if type(r) == "table" and r.key == nil and r.faceDown == true then
			seen = seen + 1
			if seen == k then return i - 1 end
		end
	end
	return nil
end

-- perish_tally(row) -> the rounds the server says a Perishable joker has left (the row's state bag), nil for a joker without the sticker.
-- Server truth only: native's own countdown is switched off (lovely/calc.toml calc.sticker_perishable).
--   CLASS: the sticker text read a native counter nothing ever counted down, a second copy of server truth that never moved.
function M.perish_tally(r)
	if type(r) ~= "table" or r.perishable ~= true or type(r.state) ~= "table" then return nil end
	local t = r.state.perishTally
	return type(t) == "number" and t or nil
end

-- ability_counters(row) -> { [native ability field] = number } the server says the joker's native counters read (row.abilityCounters:
-- Loyalty Card's loyalty_remaining, Invisible Joker's invis_rounds), nil when the row carries none. Server truth only: the native code
-- that moved them is switched off while online, and the tooltip / JokerDisplay still read the fields.
--   CLASS: a native counter the screen reads that nothing fills from server (the same class as the Perishable tally above).
function M.ability_counters(r)
	if type(r) ~= "table" or type(r.abilityCounters) ~= "table" then return nil end
	local out, any = {}, false
	for k, v in pairs(r.abilityCounters) do
		if type(k) == "string" and type(v) == "number" then out[k] = v; any = true end
	end
	return any and out or nil
end

-- write_counters(ability, counters): THE writer of a row's abilityCounters into a card's ability (render target; every writer calls it).
-- Each counter lands under its own name. `payout_dollars` (the flat dollars the joker's own rule pays, from the server's def) also lands
-- in the slot native keeps that number in: ability.extra when that is a bare number (Mail-In, Trading Card), ability.extra.dollars when
-- the seeded extra is a table that has one (Faceless Joker). The slot is found by the SHAPE of what the card already holds, never by key.
--   CLASS: JokerDisplay / the tooltip read the payout from the vanilla center's config, a second copy of a number the server's def owns.
function M.write_counters(ability, counters)
	if type(ability) ~= "table" or type(counters) ~= "table" then return end
	for name, n in pairs(counters) do
		if type(name) == "string" and type(n) == "number" then
			ability[name] = n
			if name == "payout_dollars" then DollarSlot.dollar_slot(ability, n, true) end
		end
	end
end

-- the counters as canonical text (sorted), for the live-values stamp: a counter the server moved is a CHANGE, not a rebuild
local function counters_text(c)
	if c == nil then return nil end
	local parts = {}
	for k, v in pairs(c) do parts[#parts + 1] = k .. "=" .. tostring(v) end
	table.sort(parts)
	return table.concat(parts, ",")
end

-- debuffed(row) -> true when the server's row state says the joker is switched off (a perished Perishable one, RunRoundEnd), else nil.
-- A true stamp only: the server's word is written onto the card as data (card_update_add_on), never through native set_debuff.
function M.debuffed(r)
	if type(r) ~= "table" or type(r.state) ~= "table" or r.state.debuffed ~= true then return nil end
	return true
end

-- The numbers native has an ability slot for (mult / xmult / chips); the other kinds have none and are not invented.
local LIVE_SLOT = { mult = "mult", xmult = "x_mult", chips = "chips" }
-- live_vals(row) -> { mult =, x_mult =, chips = } from the row's liveValues, nil when it has none.
function M.live_vals(r)
	local rows = r and r.liveValues
	if type(rows) ~= "table" then return nil end
	local out
	for _, lv in ipairs(rows) do
		local slot = LIVE_SLOT[lv.kind]
		if slot and type(lv.amount) == "number" then out = out or {}; out[slot] = lv.amount end
	end
	return out
end

-- stamp_values(card, row): the server row's live numbers, perish tally, counters and debuff word, written onto the card as the
-- slatro_* stamps apply_values reads. ONE helper for every card built from an OwnedJoker row (the jokers row writer and the match
-- end screen); the stamps are data, never a decision.
function M.stamp_values(card, r)
	card.slatro_vals = M.live_vals(r)
	card.slatro_perish = M.perish_tally(r)
	card.slatro_counters = M.ability_counters(r)
	card.slatro_debuff = M.debuffed(r)
end

-- apply_values(card): write the stamps onto the card's ability (the render target native's tooltip and JokerDisplay read). Writes ONLY
-- fields the card already has; t_chips needs a typed joker (native indexes the hand by ability.type).
function M.apply_values(card)
	local v, a = card.slatro_vals, card.ability
	-- the native counters the tooltip / JokerDisplay read (loyalty_remaining, invis_rounds ..): the server's numbers, written as the fill from server;
	-- the field names come from the row, never from a joker key
	if card.slatro_counters and a then M.write_counters(a, card.slatro_counters) end
	-- the sticker's "(N remaining)" reads ability.perish_tally: the server's count, written as the fill from server (native never counts it down)
	if card.slatro_perish and a then a.perish_tally = card.slatro_perish end
	-- a perished joker wears the server's debuff look: a render-target write of its word (no set_debuff: it runs remove_from_deck on its own timing)
	if card.slatro_debuff == true and card.debuff ~= true then card.debuff = true end
	if v and a then
		if v.mult and a.mult ~= nil then a.mult = v.mult end
		if v.x_mult and a.x_mult ~= nil then a.x_mult = v.x_mult end
		if v.chips and a.t_chips ~= nil and a.type ~= nil and a.type ~= "" then a.t_chips = v.chips end
		local x = a.extra
		if type(x) == "table" then
			if v.mult and x.mult ~= nil then x.mult = v.mult end
			if v.x_mult and x.Xmult ~= nil then x.Xmult = v.x_mult end
			if v.x_mult and x.x_mult ~= nil then x.x_mult = v.x_mult end
			if v.chips and x.chips ~= nil then x.chips = v.chips end
		end
	end
end

-- items(rows) -> the ordered items a view row list asks for. A row with neither a key nor faceDown is skipped.
function M.items(rows)
	local out, hidden = {}, 0
	for _, r in ipairs(type(rows) == "table" and rows or {}) do
		if type(r) == "table" then
			if r.key == nil and r.faceDown == true then
				hidden = hidden + 1
				out[#out + 1] = { id = "?" .. hidden, sig = "hidden", vals = nil, sell = nil }
			elseif r.key ~= nil and r.uid ~= nil then
				local sig = tostring(r.key) .. "|" .. tostring(r.edition or "NONE")
					.. (r.eternal and "|eternal" or "") .. (r.perishable and "|perishable" or "") .. (r.rental and "|rental" or "")
				-- the Perishable rounds left ride the live-values stamp, so a tally the server counted down is a CHANGE, not a rebuild
				local tally = M.perish_tally(r)
				local vals = lv_text(r.liveValues)
				if tally ~= nil then vals = (vals or "") .. "|perish=" .. tostring(tally) end
				local ctext = counters_text(M.ability_counters(r))
				if ctext ~= nil then vals = (vals or "") .. "|ctr=" .. ctext end
				if M.debuffed(r) then vals = (vals or "") .. "|debuffed" end
				out[#out + 1] = { id = r.uid, sig = sig, vals = vals, sell = r.sellValue }
			end
		end
	end
	return out
end

local function index_of(list)
	local by = {}
	for i, it in ipairs(list) do by[it.id] = { it = it, i = i } end
	return by
end

M.ORDER_SCREEN_AREA = { jokers = "server", consumables = "player" }

-- target(row, shown, want) -> the order the row is drawn in. A server-ordered row: the view's. A player-ordered row: every shown
-- item the view still lists, where it is shown (a rebuilt one at its own place), then the view's new items in the view's order.
function M.target(row, shown, want)
	if M.ORDER_SCREEN_AREA[row] ~= "player" then return want end
	local want_by, placed, out = index_of(want), {}, {}
	for _, it in ipairs(shown) do
		local w = want_by[it.id]
		if w and not placed[it.id] then placed[it.id] = true; out[#out + 1] = w.it end
	end
	for _, w in ipairs(want) do
		if not placed[w.id] then placed[w.id] = true; out[#out + 1] = w end
	end
	return out
end

local function diff_row(row, shown, want, ops)
	local want_by = index_of(want)
	local survivors = {}
	for _, it in ipairs(shown) do
		local w = want_by[it.id]
		if w and w.it.sig == it.sig then
			survivors[#survivors + 1] = it
		else
			ops[#ops + 1] = { op = "DESTROY", row = row, id = it.id }
		end
	end
	want = M.target(row, shown, want)
	-- walk the target order against a simulated list: an item present at the wrong place MOVEs, an absent one CREATEs
	local list = survivors
	for i, w in ipairs(want) do
		local at
		for p, it in ipairs(list) do if it.id == w.id then at = p; break end end
		if at == nil then
			ops[#ops + 1] = { op = "CREATE", row = row, id = w.id, index = i, item = w }
			table.insert(list, i, w)
		elseif at ~= i then
			ops[#ops + 1] = { op = "MOVE", row = row, id = w.id, index = i }
			table.insert(list, i, table.remove(list, at))
		end
	end
end

local function diff_changes(row, shown, want, ops)
	local shown_by = index_of(shown)
	for _, w in ipairs(want) do
		local s = shown_by[w.id]
		if s and s.it.sig == w.sig and (s.it.vals ~= w.vals or s.it.sell ~= w.sell) then
			ops[#ops + 1] = { op = "CHANGE", row = row, id = w.id, vals = w.vals, sell = w.sell }
		end
	end
end

function M.animation_steps(shown, view_jokers, view_consumables, slots)
	shown = shown or {}
	local sj, sc = shown.jokers or {}, shown.consumables or {}
	local wj, wc = M.items(view_jokers), M.items(view_consumables)
	local ops = {}
	diff_changes("jokers", sj, wj, ops) -- computed against the pre-animation steps row; emitted after the structural ops below
	diff_changes("consumables", sc, wc, ops)
	local changes = ops
	ops = {}
	diff_row("jokers", sj, wj, ops)
	diff_row("consumables", sc, wc, ops)
	for _, c in ipairs(changes) do ops[#ops + 1] = c end
	local have, want, diff = shown.slots or {}, slots or {}, false
	local s = { op = "SLOTS" }
	for _, k in ipairs({ "jokers", "consumables", "shop" }) do
		if type(want[k]) == "number" and want[k] ~= have[k] then s[k] = want[k]; diff = true end
	end
	if diff then ops[#ops + 1] = s end
	return ops
end

-- apply(shown, ops) -> the new SHOWN (pure; the model the writer's real card ops must agree with).
function M.apply(shown, ops)
	local out = { jokers = {}, consumables = {}, slots = {} }
	for _, row in ipairs({ "jokers", "consumables" }) do
		for i, it in ipairs((shown and shown[row]) or {}) do out[row][i] = it end
	end
	for k, v in pairs((shown and shown.slots) or {}) do out.slots[k] = v end
	for _, o in ipairs(ops or {}) do
		if o.op == "SLOTS" then
			for _, k in ipairs({ "jokers", "consumables", "shop" }) do if o[k] ~= nil then out.slots[k] = o[k] end end
		else
			local list = out[o.row]
			local at
			for p, it in ipairs(list) do if it.id == o.id then at = p; break end end
			if o.op == "DESTROY" then
				if at then table.remove(list, at) end
			elseif o.op == "CREATE" then
				table.insert(list, math.min(o.index, #list + 1), o.item)
			elseif o.op == "MOVE" then
				if at then table.insert(list, math.min(o.index, #list + 1), table.remove(list, at)) end
			elseif o.op == "CHANGE" and at then
				local it = list[at]
				list[at] = { id = it.id, sig = it.sig, vals = o.vals, sell = o.sell }
			end
		end
	end
	return out
end

return M
