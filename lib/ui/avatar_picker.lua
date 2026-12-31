-- The avatar joker picker: which jokers it lists, how they split into pages, and the screen's node tree. Pure.
--
-- What the player sees: BMP 1.0.9's "Choose Avatar" screen (MultiplayerAPI ui/avatar_selection.lua): a title, one black box of
-- three rows of five joker cards, and a "Page i/n" cycle under it. Clicking a card picks it as the avatar. The pick is only sent
-- to the server; every lobby screen draws the avatar from the server's value (lobbyState host.joker / guest.joker).
--
-- Technical notes:
-- Loaded with load_lib (a plain data chunk, no S/F). The native card areas and cards are built by lib/ui_comp_lobby.lua; this
-- file only decides the list, the pages and the layout. `pool` is handed in by the caller (G.P_CENTER_POOLS.Joker at the edge),
-- so nothing here reads G.
local M = {}

M.ROWS = 3
M.COLS = 5
M.PER_PAGE = M.ROWS * M.COLS

-- The keys the picker offers, in the pool's order: base-game jokers only (an entry with no `mod` field). The mod's own j_srv_*
-- copies come from SMODS and carry a `mod`, so each joker is listed once. Keys that would not pass the server's check are skipped.
function M.keys_of(pool)
	local out = {}
	if type(pool) ~= "table" then return out end
	for _, c in ipairs(pool) do
		if type(c) == "table" and c.mod == nil and type(c.key) == "string" and c.key:match("^j_[a-z0-9_]+$") then
			out[#out + 1] = c.key
		end
	end
	return out
end

-- How many pages `keys` fill (at least one, so an empty list still shows "Page 1/1").
function M.page_count(keys)
	local n = type(keys) == "table" and #keys or 0
	return math.max(1, math.ceil(n / M.PER_PAGE))
end

-- The page that holds `selected` (the saved pick), else page 1.
function M.page_of(keys, selected)
	for i, k in ipairs(keys or {}) do
		if k == selected then return math.floor((i - 1) / M.PER_PAGE) + 1 end
	end
	return 1
end

-- One page: { page, pages, labels = { "Page 1/n", ... }, rows = { { key, ... } x ROWS } }. The page number is clamped into range.
-- Cards fill row by row, as BMP's populate_page does (index = i + (row - 1) * COLS + offset).
function M.page(keys, page)
	keys = keys or {}
	local pages = M.page_count(keys)
	local p = math.floor(tonumber(page) or 1)
	if p < 1 then p = 1 elseif p > pages then p = pages end
	local labels = {}
	for i = 1, pages do labels[i] = "Page " .. i .. "/" .. pages end
	local rows, offset = {}, (p - 1) * M.PER_PAGE
	for r = 1, M.ROWS do
		local row = {}
		for c = 1, M.COLS do
			local k = keys[offset + (r - 1) * M.COLS + c]
			if k then row[#row + 1] = k end
		end
		rows[r] = row
	end
	return { page = p, pages = pages, labels = labels, rows = rows }
end

-- The screen's contents (BMP's layout): the title, the black box holding one O node per row area, the page cycle.
-- model = { areas = { native CardArea per row }, page = M.page(...) }. kit = { UIT, C, cycle (create_option_cycle) }.
function M.contents(kit, model)
	local C = kit.C
	local rows = {}
	for _, area in ipairs(model.areas or {}) do
		rows[#rows + 1] = { n = kit.UIT.R, config = { align = "cm", padding = 0.07, no_fill = true }, nodes = {
			{ n = kit.UIT.O, config = { object = area } } } }
	end
	local nodes = {
		{ n = kit.UIT.R, config = { align = "cm", padding = 0.1 }, nodes = {
			{ n = kit.UIT.T, config = { text = "Choose Avatar", scale = 0.5, colour = C.UI.TEXT_LIGHT, shadow = true } } } },
		{ n = kit.UIT.R, config = { align = "cm", r = 0.1, colour = C.BLACK, emboss = 0.05, id = "slatro_avatar_picker" }, nodes = rows },
	}
	local pg = model.page
	if kit.cycle and pg and pg.pages > 1 then
		nodes[#nodes + 1] = { n = kit.UIT.R, config = { align = "cm" }, nodes = {
			kit.cycle({ options = pg.labels, w = 4.5, cycle_shoulders = true, no_pips = true, current_option = pg.page,
				opt_callback = "slatro_avatar_page", colour = C.RED, focus_args = { snap_to = true, nav = "wide" } }) } }
	end
	return nodes
end

return M
