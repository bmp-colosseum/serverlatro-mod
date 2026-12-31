-- A debugging aid. Once per round end it counts the live game objects (cards, events, UI pieces) and writes one log line.
-- It exists to find out what piles up and slows a long match down. It only reads the game; it changes nothing.
--
-- Technical notes:
-- This is the "lagleak" probe. A long match slowed from 119 to 57 fps and the round-end cost grew from about 250 ms to over 1300 ms,
-- resetting at the next run start: something piles up for the life of a run. At each round end this counts the tables vanilla's
-- Game:update walks every frame (G.MOVEABLES, G.I.*), the cards standing in each card area and the events waiting in each queue, so the
-- next long match shows WHICH one grows. Plain data in, plain string out: the caller passes G.

local M = {}

local function count(t)
	if type(t) ~= "table" then return 0 end
	local n = 0
	for _ in pairs(t) do n = n + 1 end
	return n
end
M.count = count

-- The game's per-frame registries, in the order the line prints them.
M.REGISTRIES = { "MOVEABLE", "NODE", "UIBOX", "CARD", "CARDAREA", "SPRITE", "ALERT", "POPUP" }
-- The card areas worth a number (a pile that never empties is the usual suspect).
M.AREAS = { "deck", "discard", "hand", "play", "jokers", "consumeables", "shop_jokers", "shop_vouchers", "shop_booster", "pack_cards" }

-- census(g) -> { moveables = n, registries = { MOVEABLE = n, ... }, areas = { deck = n, ... }, queues = { base = n, ... }, playing_cards = n }
function M.census(g)
	g = type(g) == "table" and g or {}
	local out = { moveables = count(g.MOVEABLES), registries = {}, areas = {}, queues = {}, playing_cards = count(g.playing_cards) }
	for _, name in ipairs(M.REGISTRIES) do out.registries[name] = count(type(g.I) == "table" and g.I[name] or nil) end
	for _, name in ipairs(M.AREAS) do
		local area = g[name]
		out.areas[name] = type(area) == "table" and count(area.cards) or 0
	end
	local queues = type(g.E_MANAGER) == "table" and g.E_MANAGER.queues
	if type(queues) == "table" then
		local names = {}
		for name in pairs(queues) do names[#names + 1] = tostring(name) end
		table.sort(names)
		for _, name in ipairs(names) do out.queues[name] = count(queues[name]) end
	end
	return out
end

local function joined(t, order)
	local parts = {}
	for _, k in ipairs(order) do parts[#parts + 1] = k .. "=" .. tostring(t[k] or 0) end
	return table.concat(parts, " ")
end

-- The log line. Queue names come from the census itself (they are the game's own).
function M.line(c)
	local qnames = {}
	for name in pairs(c.queues) do qnames[#qnames + 1] = name end
	table.sort(qnames)
	return string.format("[CENSUS] moveables=%d | %s | areas: %s | playing_cards=%d | queues: %s",
		c.moveables, joined(c.registries, M.REGISTRIES), joined(c.areas, M.AREAS), c.playing_cards, joined(c.queues, qnames))
end

-- What a UIBox is, as a short label: the first element id found walking its tree (breadth first, a few levels), else "anon"; "/orphan" when the
-- thing it is attached to has been removed, "/hidden" when it is not drawn. A pile that grows by one per round names itself here.
local function uibox_kind(box)
	local label = "anon"
	local queue, head, seen = { box.UIRoot }, 1, 0
	while queue[head] and seen < 400 do
		local el = queue[head]; head = head + 1; seen = seen + 1
		local id = type(el) == "table" and type(el.config) == "table" and el.config.id
		if id then label = tostring(id); break end
		if type(el) == "table" and type(el.children) == "table" then
			for _, child in pairs(el.children) do if type(child) == "table" then queue[#queue + 1] = child end end
		end
	end
	local major = type(box.role) == "table" and box.role.major or nil -- the live anchor (config.major is never updated)
	if type(major) == "table" and major ~= box and major.REMOVED then label = label .. "/orphan" end
	if type(box.states) == "table" and type(box.states.visible) == "boolean" and not box.states.visible then label = label .. "/hidden" end
	return label
end

-- uibox_kinds(g) -> { label = n, ... } over G.I.UIBOX
function M.uibox_kinds(g)
	local out = {}
	local boxes = type(g) == "table" and type(g.I) == "table" and g.I.UIBOX or nil
	if type(boxes) ~= "table" then return out end
	for _, box in pairs(boxes) do
		if type(box) == "table" then
			local label = uibox_kind(box)
			out[label] = (out[label] or 0) + 1
		end
	end
	return out
end

-- The second log line: "[CENSUS] uiboxes: label=n label=n" (labels sorted)
function M.uibox_line(kinds)
	local names = {}
	for name in pairs(kinds) do names[#names + 1] = name end
	table.sort(names)
	return "[CENSUS] uiboxes: " .. joined(kinds, names)
end

-- Every table-valued field of t holding at least `min` entries, as { name = "n" or "n/deep" } (deep = the entries one level further down).
-- Run over G and over the mod's own state table S, so a registry or log nobody listed in REGISTRIES still shows when it grows.
function M.table_sizes(t, min)
	local out = {}
	if type(t) ~= "table" then return out end
	for k, v in pairs(t) do
		if type(k) == "string" and type(v) == "table" then
			local n, deep = 0, 0
			for _, child in pairs(v) do
				n = n + 1
				if type(child) == "table" then deep = deep + count(child) end
			end
			if n >= (min or 20) or deep >= (min or 20) * 4 then out[k] = deep > n and (n .. "/" .. deep) or tostring(n) end
		end
	end
	return out
end

function M.sizes_line(label, sizes)
	local names = {}
	for name in pairs(sizes) do names[#names + 1] = name end
	table.sort(names)
	local parts = {}
	for _, k in ipairs(names) do parts[#parts + 1] = k .. "=" .. sizes[k] end
	return "[CENSUS] " .. tostring(label) .. ": " .. table.concat(parts, " ")
end

-- Where a queued event was made: "trigger/blocking/blockable @ file:line" of its func (events carry no name; the function's source is the
-- creation site). A queue that grows by the same label every round names the site that queues without ever finishing.
local function event_kind(ev)
	if type(ev) ~= "table" then return "?" end
	local where = "nofunc"
	if type(ev.func) == "function" and type(debug) == "table" and debug.getinfo then
		local info = debug.getinfo(ev.func, "S")
		if info then where = tostring(info.short_src):match("[^/\\]*$") .. ":" .. tostring(info.linedefined) end
	end
	return string.format("%s/%s/%s@%s", tostring(ev.trigger), ev.blocking == false and "nb" or "b", ev.blockable == false and "nbl" or "bl", where)
end

-- event_kinds(g, queue_name) -> { label = n, ... }
function M.event_kinds(g, queue_name)
	local out = {}
	local queues = type(g) == "table" and type(g.E_MANAGER) == "table" and g.E_MANAGER.queues or nil
	local q = type(queues) == "table" and queues[queue_name] or nil
	if type(q) ~= "table" then return out end
	for _, ev in pairs(q) do
		local label = event_kind(ev)
		out[label] = (out[label] or 0) + 1
	end
	return out
end

function M.event_line(kinds, queue_name)
	local names = {}
	for name in pairs(kinds) do names[#names + 1] = name end
	table.sort(names)
	local parts = {}
	for _, k in ipairs(names) do parts[#parts + 1] = k .. "=" .. kinds[k] end
	return "[CENSUS] " .. tostring(queue_name) .. " events: " .. table.concat(parts, " ")
end

-- ---- who grew (lib/census_core.lua does the grouping and the diff; this builds its plain records from G.I, once per call) --------------------------

local WALK_CAP = 50000

-- The nearest named class of obj: walk its metatable chain (an instance's metatable is its class; a class's is its parent) and return the name
-- of the first one `classes` ({ Name = class }) knows. "?" when none.
local function class_of(obj, by_class)
	local mt = getmetatable(obj)
	local hops = 0
	while type(mt) == "table" and hops < 12 do
		if by_class[mt] then return by_class[mt] end
		mt = getmetatable(mt)
		hops = hops + 1
	end
	return "?"
end

-- Everything a live UIBox draws or a CardArea holds, as a set: the objects that are NOT orphans.
local function reachable_set(g)
	local seen, n = {}, 0
	local function walk(root)
		local stack = { root }
		while #stack > 0 and n < WALK_CAP do
			local el = table.remove(stack)
			if type(el) == "table" and not seen[el] then
				seen[el] = true; n = n + 1
				if type(el.children) == "table" then
					for _, child in pairs(el.children) do if type(child) == "table" then stack[#stack + 1] = child end end
				end
				-- a UIT.O element holds its DynaText / Sprite / CardArea in config.object (engine/ui.lua), not in children
				local obj = type(el.config) == "table" and el.config.object
				if type(obj) == "table" then stack[#stack + 1] = obj end
			end
		end
	end
	local boxes = type(g.I) == "table" and g.I.UIBOX
	if type(boxes) == "table" then
		for _, box in pairs(boxes) do
			if type(box) == "table" and not box.REMOVED then seen[box] = true; walk(box.UIRoot) end
		end
	end
	local areas = type(g.I) == "table" and g.I.CARDAREA
	if type(areas) == "table" then
		for _, area in pairs(areas) do
			if type(area) == "table" and not area.REMOVED then
				seen[area] = true
				if type(area.cards) == "table" then for _, card in pairs(area.cards) do walk(card) end end
			end
		end
	end
	return seen
end


local function anchor_name(obj, by_class)
	local major = type(obj.role) == "table" and obj.role.major or nil
	if type(major) ~= "table" then return "none" end
	if major == obj then return "self" end
	if major.REMOVED then return "REMOVED" end
	return class_of(major, by_class)
end

local function parent_name(obj, by_class)
	local parent = type(obj.config) == "table" and obj.config.parent or nil
	if type(parent) ~= "table" then return nil end
	if parent.REMOVED then return "REMOVED" end
	return class_of(parent, by_class)
end

-- records(g, classes) -> { { class=, anchor=, parent=, orphan=, removed= }, ... } over G.I.MOVEABLE / SPRITE / NODE / UIBOX (an object in two
-- tables counts once). classes = { Card = Card, CardArea = CardArea, ... } (the caller reads the globals, this file never does).
function M.records(g, classes)
	local out = {}
	if type(g) ~= "table" or type(g.I) ~= "table" then return out end
	local by_class = {}
	for name, cls in pairs(classes or {}) do if type(cls) == "table" then by_class[cls] = name end end
	local reach = reachable_set(g)
	local done = {}
	for _, regname in ipairs({ "MOVEABLE", "SPRITE", "NODE", "UIBOX" }) do
		local reg = g.I[regname]
		if type(reg) == "table" then
			for _, obj in pairs(reg) do
				if type(obj) == "table" and not done[obj] then
					done[obj] = true
					local class = class_of(obj, by_class)
					local removed = obj.REMOVED == true
					out[#out + 1] = {
						class = class,
						anchor = anchor_name(obj, by_class),
						parent = parent_name(obj, by_class),
						removed = removed,
						orphan = not removed and not reach[obj],
					}
				end
			end
		end
	end
	return out
end

-- The round end's census lines, as { lines, counts }. The flat counts are one pass over a few registries (cheap, always). Everything else
-- walks the whole object graph (reachable_set up to WALK_CAP nodes, every Moveable, deep table sizes, a debug.getinfo per queued event):
-- tens to hundreds of ms in ONE frame. At the round end that frame sits right before vanilla builds the cash-out screen and slides it in; the
-- slide's easing reads the length of the last frame, so a long frame makes the screen jump into place.
--   CLASS: a diagnostic probe run on the critical path of an animation. The deep walk therefore only runs when `deep` is true (opt-in, set by
--   the shell from the BBR_CENSUS environment variable); the probe's job (finding the per-round leaks) is done.
-- g, s: the game and mod state tables; classes: { Card = Card, ... } (the caller reads the globals); prev: the last call's counts.
function M.round_end_lines(g, s, classes, prev, deep, grow)
	local lines = { M.line(M.census(g)) }
	if deep ~= true then return lines, prev end
	lines[#lines + 1] = M.uibox_line(M.uibox_kinds(g))
	lines[#lines + 1] = M.event_line(M.event_kinds(g, "base"), "base")
	lines[#lines + 1] = M.sizes_line("G tables", M.table_sizes(g, 20))
	lines[#lines + 1] = M.sizes_line("S tables", M.table_sizes(s, 10))
	local counts = prev
	if type(grow) == "function" then
		local line
		line, counts = grow(prev, M.records(g, classes))
		if line then lines[#lines + 1] = line end
	end
	return lines, counts
end

return M
