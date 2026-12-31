-- The live Standings panel of a Royale match (three or more seats): what it says and how it is laid out. Pure.
--
-- Technical notes:
-- n-seat spec section 2.6 / 7 (B2). The server sends the whole board (the `standings` push, kept as received in S.MATCH.standings): rows
-- already in the order to draw them, each with its own rank, the danger line (`cutAfter`) and the players left. This file ranks nothing,
-- sorts nothing and computes no cut: it turns that push into plain text rows (M.model) and into UI nodes (M.definition). A score or a
-- hands count the server hides is nil on the wire and shows "?".
-- The only counting done here is the line's label, "bottom N lose a life": N = the rows below the line that are not out (brief D1).
-- The panel never covers a native area (joker / consumable / hand / deck rectangles, spec in test/standings_panel_spec.lua): it is narrow
-- and its height is capped, so a board longer than M.MAX_ROWS draws a WINDOW of the push's rows. The window is a choice of which received
-- rows to draw, in push order: the leader, your row, the target's and the rows either side of the line always, then the rows nearest to those; the rest
-- is one "+N more" line per gap. Nothing is reordered, ranked or cut here.
-- Pure: no G, no globals. The native constructors arrive in `kit` (UIT, C, button); the shell is lib/ui_comp_match_hud.lua.

local M = {}

M.UNKNOWN = "?"
-- the wire's status words (lower case, MatchPushStandingsStatus) as the panel says them; the wire word itself stays on the row as `key`
M.STATUS_WORD = { playing = "playing", done = "done", eliminated = "out", reconnecting = "away" } -- "away" is the word the opponent-away plate already uses
M.NAME_MAX = 7       -- a row's name is cut to the column (the column never squeezes the letters)
M.NAME_MAX_REST = 14 -- ...and to the wider one between PvP blinds, when the score and hands columns are gone
M.HEAD_NAME_MAX = 10 -- the header's room for the target's name
M.MAX_ROWS = 12      -- table rows drawn at most; a longer board shows a window of them
M.LABEL_BEAT, M.LABEL_LEADING = "Beat:", "Leading:" -- BMP's k_royale_beat / k_royale_leading (localization/en-us.lua:1582)

-- Is there a board to draw: a Royale match that has received a standings push.
function M.applies(match)
	return type(match) == "table" and match.mode == "royale" and type(match.standings) == "table" and type(match.standings.rows) == "table"
end

-- "Beat:" while the recipient is in the losing half, "Leading:" while safe (BMP blind_hud.lua:20-27); nil outside a Royale match or when
-- there is neither a target nor a safe flag to say. A target named with no safe flag yet reads "Beat:". Pure.
function M.target_label(match)
	if type(match) ~= "table" or match.mode ~= "royale" then return nil end
	if match.target_safe == true then return M.LABEL_LEADING end
	if match.target ~= nil then return M.LABEL_BEAT end
	return nil
end

-- the first `max` bytes of a name, never cutting a multi-byte letter in half
local function short_name(name, max)
	if #name <= max then return name end
	local cut = max
	while cut > 0 do
		local b = name:byte(cut + 1)
		if b == nil or b < 0x80 or b >= 0xC0 then break end
		cut = cut - 1
	end
	return name:sub(1, cut)
end

local function count_text(n)
	if type(n) ~= "number" then return M.UNKNOWN end
	return string.format("%d", n)
end

-- Which of the n pushed rows are drawn when only `cap` fit: the `required` indexes first, then the rows nearest to them (the lower index
-- on a tie) until the cap. Returns a set { [index] = true }. Pure presentation: the rows keep their push order.
local function pick_window(n, required, cap)
	local chosen, count = {}, 0
	for _, i in ipairs(required) do
		if i >= 1 and i <= n and not chosen[i] then chosen[i] = true; count = count + 1 end
	end
	if n <= cap then
		for i = 1, n do chosen[i] = true end
		return chosen
	end
	local rest = {}
	for i = 1, n do
		if not chosen[i] then
			local d = n
			for _, r in ipairs(required) do d = math.min(d, math.abs(i - r)) end
			rest[#rest + 1] = { i = i, d = d }
		end
	end
	table.sort(rest, function(a, b) if a.d ~= b.d then return a.d < b.d end return a.i < b.i end)
	for _, c in ipairs(rest) do
		if count >= cap then break end
		chosen[c.i] = true; count = count + 1
	end
	return chosen
end

-- The panel as plain data. opts = { collapsed = bool, score_text = fn(score) -> string (the shell passes messages.score_text),
-- target = the target seat's roster row (messages.match_opponent), nil = none, max_rows = M.MAX_ROWS, pvp = the viewer is playing the PvP
-- blind }. nil when there is no board. `scores` = the SCORE and HANDS columns are drawn: only during a PvP blind (the viewer's own, or one
-- some row already has points in: a player who is out still watches it). Outside one the server's 0 and full hand count say nothing.
--   { collapsed, scores, header (nil = none), left ("Players left 5/8"), short ("5/8 left, you: #3"), toggle ("HIDE" | "SHOW"),
--     rows = { { id, index, name, rank, lives, score, hands, status, key, you, target, out }, ... } the whole push, in push order,
--     shown = { { row = <a row> } | { more = <n rows not drawn> }, ... } what the expanded panel draws, in push order,
--     line = { after = <rows above it>, text = "bottom 3 lose a life" } | nil }
function M.model(match, opts)
	if not M.applies(match) then return nil end
	opts = opts or {}
	local score_text = opts.score_text or tostring
	local st = match.standings
	local scores = opts.pvp == true
	for _, r in ipairs(st.rows) do if type(r.pvpScore) == "number" and r.pvpScore ~= 0 then scores = true end end
	local rows, you_rank, you_i, target_i, target_row = {}, nil, nil, nil, nil
	for i, r in ipairs(st.rows) do
		local key = type(r.status) == "string" and r.status:lower() or nil
		rows[i] = { id = r.playerId, index = i, name = short_name(tostring(r.name or M.UNKNOWN), scores and M.NAME_MAX or M.NAME_MAX_REST), full_name = tostring(r.name or M.UNKNOWN),
			rank = type(r.rank) == "number" and r.rank or nil,
			lives = count_text(r.lives), score = r.pvpScore ~= nil and score_text(r.pvpScore) or M.UNKNOWN,
			hands = r.handsLeft ~= nil and count_text(r.handsLeft) or M.UNKNOWN,
			status = key ~= nil and (M.STATUS_WORD[key] or key) or M.UNKNOWN, key = key,
			you = r.you == true, target = r.target == true, out = key == "eliminated" }
		if r.you == true then you_rank, you_i = rows[i].rank, you_i or i end
		if match.target ~= nil and r.playerId == match.target then target_row, target_i = rows[i], i end
	end
	-- the danger line sits between row `cutAfter` and the next; -1 = none. It is labelled with the rows below it that can still lose a life.
	local line
	local cut = tonumber(st.cutAfter)
	if cut ~= nil and cut >= 0 and cut < #rows then
		local n = 0
		for i = cut + 1, #rows do if not rows[i].out then n = n + 1 end end
		if n > 0 then line = { after = cut, text = n == 1 and "bottom 1 loses a life" or ("bottom " .. n .. " lose a life") } end
	end
	-- the rows drawn: all of them when they fit, else the window around you, the target and the line
	local required = { 1, you_i or 0, target_i or 0 } -- the leader, you, the target
	if line ~= nil then required[#required + 1] = math.max(line.after, 1); required[#required + 1] = line.after + 1 end
	local chosen = pick_window(#rows, required, tonumber(opts.max_rows) or M.MAX_ROWS)
	local shown, gap = {}, 0
	for i = 1, #rows do
		if chosen[i] then
			if gap > 0 then shown[#shown + 1] = { more = gap }; gap = 0 end
			shown[#shown + 1] = { row = rows[i] }
		else
			gap = gap + 1
		end
	end
	if gap > 0 then shown[#shown + 1] = { more = gap } end
	-- the header: "Beat: <target name> <target score>" (a name from the board, else the roster's), or "Leading:" while safe
	local label = M.target_label(match)
	local header
	if label ~= nil then
		local name = target_row and target_row.full_name or (type(opts.target) == "table" and opts.target.name) or nil
		header = label
		if name ~= nil then header = header .. " " .. short_name(tostring(name), M.HEAD_NAME_MAX) .. (scores and (" " .. (target_row and target_row.score or M.UNKNOWN)) or "") end
	end
	local alive, total = tonumber(st.alive), tonumber(st.total)
	local counts = (alive and string.format("%d", alive) or M.UNKNOWN) .. "/" .. (total and string.format("%d", total) or M.UNKNOWN)
	local collapsed = opts.collapsed == true
	return {
		collapsed = collapsed, scores = scores, header = header, rows = rows, shown = shown, line = line,
		left = "Players left " .. counts,
		short = counts .. " left, you: " .. (you_rank ~= nil and ("#" .. string.format("%d", you_rank)) or M.UNKNOWN),
		toggle = collapsed and "SHOW" or "HIDE",
	}
end

-- ---- the layout ------------------------------------------------------------------------------------------------------------------------
-- Game units, like the neighbouring HUD boxes: the panel is a vanilla L_BLACK plate (r 0.1, emboss 0.05) holding a BLACK one (HUD style).
-- Every size below is both what the nodes are built with and what M.size / M.box measure, so the spec can check the panel against the
-- native areas. The measure follows UIBox:calculate_xywh (engine/ui.lua:118-190): a parent's padding sits around every child and between
-- them (a stack is padding + sum(child + padding)), so only the plate and the black body carry padding; rows and cells carry none.
M.TEXT = 0.22    -- the table's text scale (the HUD's small labels are 0.28-0.34)
M.STATUS_TEXT = 0.24
M.HEAD = 0.26    -- the "Beat:" line
M.COUNT = 0.25   -- "Players left 5/8"
M.COLHEAD = 0.17 -- the column header row
-- column widths of a row; hands is wide enough for its HANDS label so it never runs into SCORE, and status
-- keeps a margin past its longest word, the total staying the same
M.COLS = { rank = 0.24, name = 0.55, lives = 0.24, score = 0.52, hands = 0.34, status = 0.64 }
M.COLS_REST = { rank = 0.24, name = 1.41, lives = 0.24, status = 0.64 } -- between PvP blinds: the name takes the room of score and hands
M.PAD_OUTER, M.PAD_INNER = 0.05, 0.04 -- the plate and the black body: the only padding
M.H = { head = 0.28, count = 0.45, colhead = 0.2, row = 0.26, more = 0.2, line = 0.16 } -- row heights (the minh of each row node)
M.COUNT_W, M.TOGGLE_W = 1.55, 0.75 -- the counts cell (minw) and the HIDE / SHOW button as the engine lays it out (minw 0.6 + the button's own padding)
M.TOGGLE = { button = "slatro_standings_toggle", minw = 0.6, minh = 0.3, scale = 0.24 }
M.PLACE = { align = "cri", offset = { x = -0.12, y = 0 } } -- inside the right edge, centred on the room's height: the free gutter between the consumables and the deck
M.TILE_W, M.TILE_H = 20, 11.5 -- the room (globals.lua:271-272), the panel's align frame (G.ROOM_ATTACH, game.lua:1259-1263)

M.ALIGN = { rank = "cr", name = "cl", lives = "cm", score = "cr", hands = "cm", status = "cl" }

local function table_w() -- the same with or without the score columns
	local w = 0
	for _, v in pairs(M.COLS) do w = w + v end
	return w
end

-- The panel's width and height in game units, from the model alone: { w, h }.
function M.size(model)
	local body = {} -- the heights of the black body's children, top to bottom
	if model.header ~= nil then body[#body + 1] = M.H.head end
	body[#body + 1] = M.H.count
	local inner_w
	if model.collapsed then
		inner_w = M.COUNT_W + M.TOGGLE_W
	else
		inner_w = table_w()
		body[#body + 1] = M.H.colhead
		for _, item in ipairs(model.shown) do body[#body + 1] = item.row and M.H.row or M.H.more end
		if model.line ~= nil then body[#body + 1] = M.H.line end
	end
	local h = M.PAD_INNER
	for _, ch in ipairs(body) do h = h + ch + M.PAD_INNER end
	return { w = inner_w + 2 * (M.PAD_INNER + M.PAD_OUTER), h = h + 2 * M.PAD_OUTER }
end

-- Where the panel lands, as a rectangle in game units { x1, y1, x2, y2 }: right-aligned on the room (M.PLACE), centred on its height.
function M.box(model)
	local s = M.size(model)
	local x2 = M.TILE_W + M.PLACE.offset.x
	local cy = M.TILE_H / 2 + M.PLACE.offset.y
	return { x1 = x2 - s.w, y1 = cy - s.h / 2, x2 = x2, y2 = cy + s.h / 2 }
end

-- ---- the nodes -------------------------------------------------------------------------------------------------------------------------
local function text(kit, s, scale, colour, maxw)
	return { n = kit.UIT.T, config = { text = s, scale = scale, colour = colour, shadow = true, maxw = maxw } }
end

local function cell(kit, width, align, s, scale, colour)
	return { n = kit.UIT.C, config = { align = align, minw = width, maxw = width, padding = 0 }, nodes = { text(kit, s, scale, colour, width) } }
end

-- the row's background: your row and the target row stand out (the push's `you` / `target`); the rest sit on the plate
local function background(kit, r)
	local C = kit.C
	if r.you then return C.BLUE end
	if r.target then return C.RED end
	return C.CLEAR
end

-- the status word's ink: greyed for a seat that is out, orange while it is away, green once its hands are done, else the row's own
local function status_ink(C, r, ink)
	if r.out then return C.UI.TEXT_INACTIVE end
	if r.you or r.target then return ink end
	if r.key == "reconnecting" then return C.ORANGE end
	if r.key == "done" then return C.GREEN end
	return ink
end

-- a table line's cells: the SCORE and HANDS cells only while they mean something (M.model's `scores`)
local function cells(kit, scores, c)
	local w = scores and M.COLS or M.COLS_REST
	local out = {}
	for _, k in ipairs({ "rank", "name", "lives", "score", "hands", "status" }) do
		if w[k] ~= nil then out[#out + 1] = cell(kit, w[k], M.ALIGN[k], c[k][1], c[k][2], c[k][3]) end
	end
	return out
end

local function table_row(kit, r, scores)
	local C, UIT = kit.C, kit.UIT
	local plain = r.you or r.target
	local ink = r.out and C.UI.TEXT_INACTIVE or C.UI.TEXT_LIGHT -- a greyed row for a seat that is out
	local lives_ink = (r.out or plain) and ink or C.RED
	local s = M.TEXT
	return { n = UIT.R, config = { align = "cm", padding = 0, minh = M.H.row, minw = table_w(), r = 0.06, colour = background(kit, r) }, nodes = cells(kit, scores, {
		rank = { r.rank ~= nil and (string.format("%d", r.rank) .. ".") or "", s, ink }, name = { r.name, s, ink }, lives = { r.lives, s, lives_ink },
		score = { r.score, s, ink }, hands = { r.hands, s, ink }, status = { r.status, M.STATUS_TEXT, status_ink(C, r, ink) },
	}) }
end

-- the one small header over the columns: what the bare numbers are
local function column_header(kit, scores)
	local s, ink = M.COLHEAD, kit.C.UI.TEXT_INACTIVE
	return { n = kit.UIT.R, config = { align = "cm", padding = 0, minh = M.H.colhead, minw = table_w() }, nodes = cells(kit, scores, {
		rank = { "", s, ink }, name = { "", s, ink }, lives = { "LIVES", s, ink }, score = { "SCORE", s, ink }, hands = { "HANDS", s, ink }, status = { "", s, ink },
	}) }
end

-- the rows not drawn: one muted line for the gap
local function more_row(kit, n)
	return { n = kit.UIT.R, config = { align = "cm", padding = 0, minh = M.H.more }, nodes = { text(kit, "+" .. string.format("%d", n) .. " more", M.TEXT, kit.C.UI.TEXT_INACTIVE, 1.5) } }
end

-- the danger line: a red rule, its label, a red rule
local function danger_row(kit, line)
	local UIT, C = kit.UIT, kit.C
	return { n = UIT.R, config = { align = "cm", padding = 0, minh = M.H.line }, nodes = {
		{ n = UIT.B, config = { w = 0.2, h = 0.03, colour = C.RED, r = 0.015 } },
		{ n = UIT.B, config = { w = 0.05, h = 0.03 } },
		text(kit, line.text, 0.2, C.RED, 1.7),
		{ n = UIT.B, config = { w = 0.05, h = 0.03 } },
		{ n = UIT.B, config = { w = 0.2, h = 0.03, colour = C.RED, r = 0.015 } },
	} }
end

-- The whole panel as a ROOT definition: header, "Players left" (or the one collapsed line) with the HIDE / SHOW button, the column header,
-- then the rows. kit = { UIT, C, button }. `model` = M.model(...).
function M.definition(kit, model)
	local UIT, C = kit.UIT, kit.C
	local inner = {}
	if model.header ~= nil then
		inner[#inner + 1] = { n = UIT.R, config = { align = "cm", padding = 0, minh = M.H.head }, nodes = { text(kit, model.header, M.HEAD, C.UI.TEXT_LIGHT, table_w()) } }
	end
	local toggle = kit.button({ label = { model.toggle }, button = M.TOGGLE.button, colour = C.BLUE, minw = M.TOGGLE.minw, minh = M.TOGGLE.minh,
		scale = M.TOGGLE.scale, col = true })
	local counts = model.collapsed and model.short or model.left
	inner[#inner + 1] = { n = UIT.R, config = { align = "cm", padding = 0, minh = M.H.count }, nodes = {
		{ n = UIT.C, config = { align = "cl", minw = M.COUNT_W, padding = 0 }, nodes = { text(kit, counts, M.COUNT, C.UI.TEXT_LIGHT, M.COUNT_W) } },
		toggle,
	} }
	if not model.collapsed then
		inner[#inner + 1] = column_header(kit, model.scores)
		local cut = model.line ~= nil and model.line.after or nil
		if cut == 0 then inner[#inner + 1] = danger_row(kit, model.line) end -- every row is below the line
		for _, item in ipairs(model.shown) do
			if item.row ~= nil then
				inner[#inner + 1] = table_row(kit, item.row, model.scores)
				if cut == item.row.index then inner[#inner + 1] = danger_row(kit, model.line) end
			else
				inner[#inner + 1] = more_row(kit, item.more)
			end
		end
	end
	return { n = UIT.ROOT, config = { align = "cm", colour = C.CLEAR, id = "slatro_standings" }, nodes = {
		{ n = UIT.R, config = { align = "cm", padding = M.PAD_OUTER, r = 0.1, colour = C.L_BLACK, emboss = 0.05 }, nodes = {
			{ n = UIT.R, config = { align = "cm", padding = M.PAD_INNER, r = 0.1, colour = C.BLACK }, nodes = inner },
		} },
	} }
end

return M
