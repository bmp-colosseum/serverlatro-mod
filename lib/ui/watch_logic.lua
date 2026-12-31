-- The pure part of the watch screens (replays list, play bar, hotkey panels): plain data in, plain data out. No G, no S, no F.
--
-- Technical notes:
-- Loaded through ctx.load_lib by lib/ui/watch_ui.lua (the wiring) and read by lib/ui/watch_nodes.lua (the node trees). Nothing here
-- decides from a native table: the panels are text made from the server's view (S.VIEW fields) and the stats the watch link reports;
-- the bar's numbers come from F.watch_link.info()/state(). The key router is a pure function of the key and three flags.

local M = {}

-- ---- the pasted link or id --------------------------------------------------------------------------------------------------------
-- The id is 26 lowercase base32 characters (the server's HistoryRoutes.ID). A pasted link ends with it, maybe after a slash, a query or a
-- fragment. Anything else answers nil.
function M.parse_link(text)
	if type(text) ~= "string" then return nil end
	local s = text:gsub("^%s+", ""):gsub("%s+$", "")
	s = s:gsub("[?#].*$", ""):gsub("/+$", "")
	local last = s:match("([^/]+)$")
	if not last then return nil end
	last = last:lower()
	if #last == 26 and last:match("^[a-z2-7]+$") then return last end
	return nil
end

-- ---- list rows --------------------------------------------------------------------------------------------------------------------
-- A length: minutes up to 90, then hours and minutes ("2 h 5 min"); nothing for an absurd one (above 14,400 minutes).
function M.minutes_text(m)
	local n = tonumber(m)
	if not n or n <= 0 or n > 14400 then return nil end
	n = math.max(1, math.floor(n + 0.5))
	if n <= 90 then return string.format("%d min", n) end
	local h, r = math.floor(n / 60), n % 60
	if r == 0 then return string.format("%d h", h) end
	return string.format("%d h %d min", h, r)
end

-- "just now", "5 min ago", "3 h ago", "2 days ago", then the plain date. `when_ms` and `now_ms` are epoch milliseconds.
function M.when_text(when_ms, now_ms)
	local w, n = tonumber(when_ms), tonumber(now_ms)
	if not w then return "" end
	if not n or n < w then return os.date("!%Y-%m-%d", math.floor(w / 1000)) end
	local sec = (n - w) / 1000
	if sec < 90 then return "just now" end
	if sec < 3600 then return string.format("%d min ago", math.floor(sec / 60)) end
	if sec < 86400 then return string.format("%d h ago", math.floor(sec / 3600)) end
	if sec < 86400 * 14 then
		local d = math.floor(sec / 86400)
		return d == 1 and "1 day ago" or (d .. " days ago")
	end
	return os.date("!%Y-%m-%d", math.floor(w / 1000))
end

local function clean(s)
	if type(s) ~= "string" then return nil end
	s = s:gsub("[^\32-\126]", "")
	if s == "" then return nil end
	return s
end

-- One row per game: who played, when, deck / stake / length. NEVER who won (the list never carries it; this never reads one).
function M.rows(games, now_ms)
	local out = {}
	if type(games) ~= "table" then return out end
	for _, g in ipairs(games) do
		if type(g) == "table" and type(g.id) == "string" then
			local names = type(g.names) == "table" and g.names or {}
			local a, b = clean(names[1]) or "Player 1", clean(names[2])
			local detail = {}
			for _, v in ipairs({ clean(g.deck) or false, clean(g.stake) or false, M.minutes_text(g.minutes) or false }) do if v then detail[#detail + 1] = v end end
			out[#out + 1] = {
				id = g.id,
				names = { a, b or "Player 2" },
				who = b and (a .. " vs " .. b) or a,
				when = M.when_text(g.when, now_ms),
				detail = table.concat(detail, " - "),
			}
		end
	end
	return out
end

-- The rows of page `page` (1-based, clamped). Answers rows, the page used and the page count (at least 1).
function M.page(rows, page, per)
	per = math.max(1, tonumber(per) or 5)
	local n = type(rows) == "table" and #rows or 0
	local pages = math.max(1, math.ceil(n / per))
	local p = math.min(pages, math.max(1, math.floor(tonumber(page) or 1)))
	local out = {}
	for i = (p - 1) * per + 1, math.min(n, p * per) do out[#out + 1] = rows[i] end
	return out, p, pages
end

-- ---- plain words for a refusal ----------------------------------------------------------------------------------------------------
-- `reply` is the parsed server reply (or nil), `why` the transport's reason when no reply came.
function M.refusal_text(reply, why)
	if type(reply) == "table" then
		local t = clean(reply.rejection) or clean(reply.message) or clean(type(reply.reason) == "string" and reply.reason or nil)
		if t then return t end
	end
	if why == "watching" or why == "watch_seek" then return "Not possible while watching." end
	return "The server could not be reached. Try again in a moment."
end

-- A row for the side choice from the title of a watchOpened ({ seats, deck, stake, minutes }): the real names of the two seats.
function M.row_from_title(id, title, now_ms)
	title = type(title) == "table" and title or {}
	local seats = type(title.seats) == "table" and title.seats or {}
	return M.rows({ { id = id, names = { seats[1], seats[2] }, deck = title.deck, stake = title.stake, minutes = title.minutes, when = title.when } }, now_ms)[1]
end

-- Why a watch ended, in plain words, for the menu it lands on; nil for the viewer's own exit.
function M.close_text(reason, why)
	if reason == "viewer" or reason == "left the replay" then return nil end
	local t = clean(type(why) == "string" and why or nil) or clean(type(reason) == "string" and (reason:gsub("_", " ")) or nil)
	if not t then return "The replay was closed." end
	return "The replay closed: " .. t
end

-- ---- time -------------------------------------------------------------------------------------------------------------------------
function M.clock_text(ms)
	local s = math.max(0, math.floor((tonumber(ms) or 0) / 1000))
	local h, m = math.floor(s / 3600), math.floor(s / 60) % 60
	if h > 0 then return string.format("%d:%02d:%02d", h, m, s % 60) end
	return string.format("%d:%02d", m, s % 60)
end

-- "1:23 of about 25 min": the server reports a length in whole minutes only (title.minutes), so the total is an estimate.
function M.time_line(pos_ms, minutes)
	local line = M.clock_text(pos_ms)
	local mt = M.minutes_text(minutes)
	if mt then line = line .. " of about " .. mt end
	return line
end

-- ---- chapters ---------------------------------------------------------------------------------------------------------------------
-- chapters = [{t (ms), ante, blind (text), pvp (bool)}], oldest first.
function M.chapter_index(chapters, pos_ms)
	if type(chapters) ~= "table" or #chapters == 0 then return nil end
	local pos, idx = tonumber(pos_ms) or 0, 1
	for i, c in ipairs(chapters) do
		if (tonumber(c.t) or 0) <= pos then idx = i else break end
	end
	return idx
end

M.RESTART_MS = 3000 -- "previous blind" within this of a chapter's start goes to the chapter before it

-- Where a blind jump goes: dir 1 = the next chapter's start (nil at the last one), dir -1 = this chapter's start, or the one before
-- when already within RESTART_MS of it (a second press steps back again). Answers a time in ms.
function M.jump_target(chapters, pos_ms, dir)
	local idx = M.chapter_index(chapters, pos_ms)
	if not idx then return nil end
	local pos = tonumber(pos_ms) or 0
	if dir > 0 then
		local nxt = chapters[idx + 1]
		if nxt and (tonumber(nxt.t) or 0) > pos then return tonumber(nxt.t) end
		return nil
	end
	local cur = tonumber(chapters[idx].t) or 0
	if pos - cur > M.RESTART_MS then return cur end
	local prev = chapters[idx - 1]
	return prev and (tonumber(prev.t) or 0) or 0
end

function M.chapter_label(c)
	if type(c) ~= "table" then return "" end
	local blind = clean(c.blind) or ""
	local text = "Ante " .. tostring(tonumber(c.ante) or "?")
	if blind ~= "" then text = text .. " - " .. blind end
	if c.pvp == true then text = text .. " (PvP)" end
	return text
end

-- ---- the line under the bar -------------------------------------------------------------------------------------------------------
local HOLD = {
	BEHIND = "Letting the animations finish...",
	MARK = "Waiting for the other viewers.",
	PAUSED_WINDOW = "Paused: a viewer is in Options.",
}
-- holding = the room's holding word (or nil), problem = the performer's problem text (or nil), stalled = the link's waiting flag.
function M.status_line(holding, problem, stalled)
	if type(problem) == "string" and problem ~= "" then return "Problem: " .. (clean(problem) or "the game could not be shown"), true end
	if holding and HOLD[holding] then return HOLD[holding], false end
	if stalled then return "Loading the next part of the game...", false end
	return nil, false
end

-- ---- keys -------------------------------------------------------------------------------------------------------------------------
M.SEEK_STEP_MS = 10000 -- Left / Right

-- st = { typing = a text field has the keys, overlay = an overlay (menu, options) is up, shift = shift is held }.
-- Answers action, consumed. A key we do not own answers nil, false (it passes through). R is swallowed (a restart is not for a viewer).
local KEYS = { ["1"] = "panel_deck", ["2"] = "panel_levels", ["3"] = "panel_owned", ["4"] = "panel_stats", ["5"] = "opponent",
	h = "hide_all", b = "bar", space = "toggle_play", left = "back", right = "forward", up = "prev_blind", down = "next_blind", r = "swallow" }
function M.route_key(key, st)
	st = st or {}
	if st.typing then return nil, false end
	local a = KEYS[key]
	if not a then return nil, false end
	if st.overlay and a ~= "swallow" then return nil, false end -- under an overlay the keys pass, but a restart is never the viewer's
	if st.shift then
		if a == "back" then a = "prev_blind" elseif a == "forward" then a = "next_blind" end
	end
	return a, true
end

-- A seek target from a Left / Right press, never before the start.
function M.seek_target(pos_ms, dir)
	return math.max(0, (tonumber(pos_ms) or 0) + dir * M.SEEK_STEP_MS)
end

-- Where on the timeline the cursor stands, as a time: x from the track's left edge, w its width. Never outside the game.
function M.scrub_time(x, w, length_ms)
	if not (tonumber(w) and w > 0) then return 0 end
	return math.floor(math.max(0, math.min(1, (tonumber(x) or 0) / w)) * (tonumber(length_ms) or 0) + 0.5)
end
-- ...and back: how wide the played part of the track is.
function M.played_width(pos_ms, w, length_ms)
	local len = tonumber(length_ms) or 0
	if len <= 0 then return 0 end
	return w * math.max(0, math.min(1, (tonumber(pos_ms) or 0) / len))
end

-- ---- panels -----------------------------------------------------------------------------------------------------------------------
M.PANELS = { "deck", "levels", "owned", "stats" }
M.PANEL_TITLE = { deck = "DECK LEFT", levels = "HAND LEVELS", owned = "VOUCHERS AND TAGS", stats = "SO FAR" }

local function n_text(v)
	local n = tonumber(v)
	if not n then return nil end
	if n ~= n then return nil end
	if n == math.huge then return "very large" end
	if n >= 1e15 then return (string.format("%.3e", n):gsub("e%+?0*(%d)", "e%1")) end
	local s = string.format("%d", math.floor(n + 0.5))
	while true do
		local k
		s, k = s:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
		if k == 0 then break end
	end
	return s
end
M.number_text = n_text

local function words(key)
	local s = tostring(key or ""):gsub("^tag_", ""):gsub("^v_", ""):gsub("_", " ")
	return (s:gsub("(%a)([%w]*)", function(a, b) return a:upper() .. b end))
end
M.words = words

-- Deck: how many cards are left and how they split by suit. Rows are the view's deckCards ({suit, inDeck}); a count of cards
-- the deck shows face down is a number only.
local function deck_lines(view)
	local lines = {}
	local left = tonumber(view.remaining)
	-- the whole deck as it is NOW (deckCards lists every card, drawn ones with inDeck = false): the starting size is wrong once cards were
	-- added or destroyed
	local total = type(view.deckCards) == "table" and #view.deckCards or 0
	if left and total < left then total = nil end
	if left then lines[#lines + 1] = (total and (left .. " of " .. total) or tostring(left)) .. " cards left" end
	local by, order = {}, {}
	if type(view.deckCards) == "table" then
		for _, c in ipairs(view.deckCards) do
			if type(c) == "table" and c.inDeck ~= false then
				local s = clean(tostring(c.suit or "")) or "?"
				if not by[s] then by[s] = 0; order[#order + 1] = s end
				by[s] = by[s] + 1
			end
		end
	end
	table.sort(order)
	for _, s in ipairs(order) do lines[#lines + 1] = s .. ": " .. by[s] end
	local hidden = tonumber(view.deckHidden)
	if hidden and hidden > 0 then lines[#lines + 1] = hidden .. " face down" end
	return lines
end

local function level_lines(view)
	local lines = {}
	if type(view.handLevelRows) == "table" then
		for _, r in ipairs(view.handLevelRows) do
			if type(r) == "table" then
				local name = clean(r.display) or clean(r.hand) or "?"
				lines[#lines + 1] = string.format("%s  lvl %s  %s x %s", name, n_text(r.level) or "?", n_text(r.chips) or "?", n_text(r.mult) or "?")
			end
		end
	end
	return lines
end

local function owned_lines(view)
	local lines = {}
	if type(view.ownedVouchers) == "table" then
		for _, v in ipairs(view.ownedVouchers) do
			if type(v) == "table" then lines[#lines + 1] = clean(v.name) or words(v.key) end
		end
	end
	if #lines == 0 then lines[1] = "No vouchers yet" end
	local tags = {}
	if type(view.heldTags) == "table" then
		for _, t in ipairs(view.heldTags) do tags[#tags + 1] = words(type(t) == "table" and (t.key or t.name) or t) end
	end
	lines[#lines + 1] = #tags > 0 and ("Tags: " .. table.concat(tags, ", ")) or "No tags held"
	return lines
end

local function stats_lines(stats)
	local lines = {}
	if type(stats) ~= "table" then return lines end
	local function add(label, v) if v ~= nil and v ~= "" then lines[#lines + 1] = label .. ": " .. v end end
	if tonumber(stats.ante) then add("Ante", tostring(math.floor(stats.ante))) end
	if tonumber(stats.round) then add("Round", tostring(math.floor(stats.round))) end
	local bh = clean(stats.bestHand)
	if bh then add("Best hand", bh .. (n_text(stats.bestHandScore) and (" (" .. n_text(stats.bestHandScore) .. ")") or "")) end
	local mp = clean(stats.mostPlayedHand)
	if mp then add("Most played", mp .. (tonumber(stats.mostPlayedHandCount) and (" (" .. math.floor(stats.mostPlayedHandCount) .. ")") or "")) end
	add("Cards bought", tonumber(stats.cardsPurchased) and tostring(math.floor(stats.cardsPurchased)) or nil)
	add("Rerolls", tonumber(stats.rerolls) and tostring(math.floor(stats.rerolls)) or nil)
	add("Top PvP score", n_text(stats.highestPvpScore))
	return lines
end

-- One panel's title and lines from what is true now. An empty list is shown by the node builder as "Nothing yet".
function M.panel_lines(kind, view, stats)
	view = type(view) == "table" and view or {}
	local lines
	if kind == "deck" then lines = deck_lines(view)
	elseif kind == "levels" then lines = level_lines(view)
	elseif kind == "owned" then lines = owned_lines(view)
	elseif kind == "stats" then lines = stats_lines(stats)
	else lines = {} end
	return M.PANEL_TITLE[kind] or "", lines
end

-- ---- where the panels stand ---------------------------------------------------------------------------------------------------------
-- The right gutter of the room has the consumables tray above and the deck pile below; the panels stand in the free band between them,
-- stacked in a column against the right edge. A panel that does not fit under the ones already in the column goes to the first column
-- that has room, and a new column opens to the LEFT of the last one. All numbers are room units (the UIBox T units).
M.PANEL_W = 3.0       -- one column's width
M.PANEL_ROW = 0.31    -- one text row (the title counts as a row); measured from the boxes drawn in the game
M.PANEL_BASE = 0.34   -- a box's padding and edge
M.PANEL_GAP = 0.12    -- between boxes and columns

-- The rows a panel needs (its title plus its lines, "Nothing yet" for none) and the height they make.
function M.panel_rows(lines) return 1 + math.max(1, #lines) end
function M.panel_height(rows) return M.PANEL_BASE + M.PANEL_ROW * rows end

-- The most lines a panel may show in a band `avail` units tall; longer lists are cut and end in "and N more".
function M.fit_lines(lines, avail)
	local max_rows = math.max(2, math.floor((avail - M.PANEL_BASE) / M.PANEL_ROW))
	local room = max_rows - 1
	if #lines <= room then return lines end
	local out = {}
	for i = 1, room - 1 do out[i] = lines[i] end
	out[room] = "and " .. (#lines - (room - 1)) .. " more"
	return out
end

-- The lines each panel of the open set may show. One or two panels share ONE column (the first takes what it needs, the next what is left,
-- each cut with "and N more"), so they never spill into a second column over the shop's shelf; three or more are cut to the band each.
function M.fit_set(lists, avail)
	local out = {}
	if #lists > 2 then
		for i, l in ipairs(lists) do out[i] = M.fit_lines(l, avail) end
		return out
	end
	local left, min_h = avail, M.panel_height(2) + M.PANEL_GAP
	for i, l in ipairs(lists) do
		out[i] = M.fit_lines(l, left - (#lists - i) * min_h)
		left = left - M.panel_height(M.panel_rows(out[i])) - M.PANEL_GAP
	end
	return out
end

-- sizes = { { h }, ... } in panel order; band = { right, top, bottom, left } (right = the column's right edge, top / bottom = the free band,
-- left = the smallest x a column may start at). Answers { { x, y, w, h, panel = index, col = n } ... } in the same order, or nil for a panel
-- that does not fit anywhere (the caller leaves it out rather than cover the tray or the deck).
function M.place_panels(sizes, band)
	local cols, out = {}, {}
	for i, s in ipairs(sizes) do
		local placed
		for c = 1, 64 do
			local col = cols[c]
			if col == nil then
				local x = band.right - c * M.PANEL_W - (c - 1) * M.PANEL_GAP
				if x < band.left then break end
				col = { x = x, y = band.top }
				cols[c] = col
			end
			if col.y + s.h <= band.bottom then
				placed = { x = col.x, y = col.y, w = M.PANEL_W, h = s.h, panel = i, col = c }
				col.y = col.y + s.h + M.PANEL_GAP
				break
			end
		end
		out[i] = placed or false
	end
	return out
end

-- ---- the panel set ----------------------------------------------------------------------------------------------------------------
function M.new_prefs() return { open = { deck = false, levels = false, owned = false, stats = false }, hide_all = false, hide_opponent = false,
	menu = false, bar_hidden = false } end -- menu = the bar's row of show/hide buttons is open

-- Apply an action from route_key to the prefs (a table made by new_prefs); answers true when the prefs changed.
function M.apply_panel_action(prefs, action)
	local kind = action and action:match("^panel_(%a+)$")
	if kind and prefs.open[kind] ~= nil then
		prefs.open[kind] = not prefs.open[kind]
		prefs.hide_all = false -- asking for a panel shows panels again
		return true
	end
	if action == "opponent" then prefs.hide_opponent = not prefs.hide_opponent; return true end
	if action == "menu" then prefs.menu = not prefs.menu; return true end
	if action == "bar" then prefs.bar_hidden = not prefs.bar_hidden; return true end
	if action == "hide_all" then prefs.hide_all = not prefs.hide_all; return true end
	return false
end

-- Is what this action switches on screen now? (the tint of the show/hide buttons)
function M.is_shown(prefs, action)
	local kind = action and action:match("^panel_(%a+)$")
	if kind then return prefs.open[kind] == true and not prefs.hide_all end
	if action == "opponent" then return not prefs.hide_opponent and not prefs.hide_all end
	if action == "hide_all" then return prefs.hide_all end
	if action == "menu" then return prefs.menu end
	return false
end

-- The panels to draw now, in order.
function M.visible_panels(prefs)
	local out = {}
	if prefs.hide_all then return out end
	for _, k in ipairs(M.PANELS) do if prefs.open[k] then out[#out + 1] = k end end
	return out
end

return M
