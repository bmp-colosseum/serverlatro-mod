-- The node trees of the watch screens: the replays list, the seat choice, the play bar and the hotkey panels. Pure: a kit of the native
-- constructors and plain data in, node tables out. No G, no S, no F.
--
-- Technical notes:
-- Built on the menus helpers (kit.menus = lib/ui/menus.lua: text / row / col / title / panel / SIZES) so the sizes, paddings and radii
-- are the ones the neighbouring menus use. The bar and the panels are NOT overlays: lib/ui/watch_ui.lua places them as small boxes on
-- the room so the run stays visible and clickable around them. Live text (the time, the blind, the play label) is a bound node (a
-- ref_table + ref_value T node, re-read every frame); the tint of a toggle is a G.FUNCS name in config.func.

local M = {}

M.PER_PAGE = 4
M.IDS = { link = "slatro_watch_link" } -- the paste field's id (SMODS keys every field's nodes off it: one per overlay, no id a prefix of another)
M.TINT_FUNC = "slatro_watch_tint"
M.SPEEDS = { 1, 2, 4, 8, 16 }
M.TRACK_W, M.TRACK_H = 7.2, 0.24 -- the timeline

local BAR_SCALE, BAR_H = 0.3, 0.42

-- Secondary text: the light grey of the game's own plates (JOKER_GREY). TEXT_INACTIVE (88888899) is dim on the black row plates.
local function dark(kit) return kit.C.JOKER_GREY or kit.C.WHITE end

-- A title with a readable subtitle (menus.title draws it in TEXT_INACTIVE, too dim here).
local function title(kit, text, subtitle)
	local Mn = kit.menus
	local rows = { Mn.row(kit, { Mn.text(kit, text, Mn.SIZES.title, kit.C.GOLD) }, 0.02) }
	if subtitle and subtitle ~= "" then rows[#rows + 1] = Mn.row(kit, { Mn.text(kit, subtitle, Mn.SIZES.small, dark(kit)) }, 0.02) end
	return Mn.row(kit, { Mn.col(kit, rows, 0) }, 0.04)
end

-- ---- the replays list --------------------------------------------------------------------------------------------------------------
local function game_row(kit, r, i)
	local Mn, UIT = kit.menus, kit.UIT
	local who = Mn.text(kit, r.who, 0.34); who.config.maxw = 5.2
	local sub = r.when
	if r.detail ~= "" then sub = (sub ~= "" and (sub .. " - ") or "") .. r.detail end
	local info = Mn.text(kit, sub, Mn.SIZES.small, dark(kit)); info.config.maxw = 5.2
	return Mn.row(kit, { {
		n = UIT.C, config = { align = "cm", r = 0.1, colour = kit.C.BLACK, padding = 0.1, emboss = 0.05, minw = 8.2 }, nodes = {
			{ n = UIT.C, config = { align = "cl", minw = 5.4, padding = 0.02 }, nodes = {
				{ n = UIT.R, config = { align = "cl" }, nodes = { who } },
				{ n = UIT.R, config = { align = "cl" }, nodes = { info } },
			} },
			kit.button({ id = "slatro_watch_row_" .. i, label = { "WATCH" }, button = "slatro_watch_pick", colour = kit.C.GREEN,
				minw = 1.8, minh = 0.6, scale = 0.4, col = true, ref_table = { id = r.id, index = i } }),
		} } }, 0.04)
end

-- m = { text = live table holding `status`, link = live table holding `value`, rows (this page's rows), page, pages, callbacks = { link = fn },
--       empty = the line shown when there are no rows (nil = rows are there) }
function M.list(kit, m)
	local Mn, UIT = kit.menus, kit.UIT
	local nodes = {
		title(kit, "REPLAYS", "Pick a game to watch, or paste a link"),
		Mn.row(kit, {
			kit.input({ id = M.IDS.link, ref_table = m.link, ref_value = "value", prompt_text = "PASTE A LINK OR ID", max_length = 120,
				extended_corpus = true, callback = m.callbacks and m.callbacks.link, w = 5.6, h = 0.6 }),
			Mn.button(kit, { id = "slatro_watch_go", label = { "WATCH" }, button = "slatro_watch_link_go", colour = kit.C.GREEN,
				minw = 1.8, minh = 0.6, scale = 0.4 }),
		}, 0.1),
		Mn.row(kit, { Mn.bound(kit, m.text, "status", Mn.SIZES.body, kit.C.ORANGE) }, 0.02, { minh = 0.4 }),
	}
	if m.empty then
		nodes[#nodes + 1] = Mn.row(kit, { Mn.text(kit, m.empty, Mn.SIZES.heading) }, 0.3)
	else
		for i, r in ipairs(m.rows or {}) do nodes[#nodes + 1] = game_row(kit, r, i) end
	end
	local pager = {}
	if (m.pages or 1) > 1 then
		pager[#pager + 1] = Mn.button(kit, { id = "slatro_watch_prev_page", label = { "PREV" }, button = "slatro_watch_page_prev",
			colour = kit.C.BLUE, minw = 1.4, minh = 0.5, scale = 0.36 })
		pager[#pager + 1] = Mn.col(kit, { Mn.text(kit, string.format("Page %d of %d", m.page or 1, m.pages), Mn.SIZES.body) }, 0.1, { minw = 2.2 })
		pager[#pager + 1] = Mn.button(kit, { id = "slatro_watch_next_page", label = { "NEXT" }, button = "slatro_watch_page_next",
			colour = kit.C.BLUE, minw = 1.4, minh = 0.5, scale = 0.36 })
	end
	pager[#pager + 1] = Mn.button(kit, { id = "slatro_watch_refresh", label = { "REFRESH" }, button = "slatro_watch_refresh",
		colour = kit.C.PURPLE, minw = 1.8, minh = 0.5, scale = 0.36 })
	nodes[#nodes + 1] = Mn.row(kit, pager, 0.1)
	return { Mn.row(kit, nodes, 0.06) }
end

-- The hotkeys, said once where the player picks a side.
M.KEYS_LINES = { "Keys: 1 deck  2 hand levels  3 vouchers and tags  4 so far", "5 opponent score  H hide all  B hide bar  Space pause  arrows jump" }

-- ---- the seat choice ----------------------------------------------------------------------------------------------------------------
-- m = { row = one list row ({ who, when, detail, names }), text = live table holding `status`, second = true when a second window can be opened }
function M.seat(kit, m)
	local Mn = kit.menus
	local r = m.row
	local sub = r.when
	if r.detail ~= "" then sub = (sub ~= "" and (sub .. " - ") or "") .. r.detail end
	local rows = {
		title(kit, "WHOSE SIDE?", "You will watch the game as this player"),
		Mn.row(kit, { Mn.text(kit, sub, Mn.SIZES.small, dark(kit)) }, 0.04),
		Mn.row(kit, { kit.button({ id = "slatro_watch_seat_host", label = { r.names[1] }, button = "slatro_watch_seat", colour = kit.C.GREEN,
			minw = Mn.BUTTON_W, minh = 0.8, scale = 0.45, col = true, ref_table = { seat = "HOST" } }) }, 0.08),
		Mn.row(kit, { kit.button({ id = "slatro_watch_seat_guest", label = { r.names[2] }, button = "slatro_watch_seat", colour = kit.C.BLUE,
			minw = Mn.BUTTON_W, minh = 0.8, scale = 0.45, col = true, ref_table = { seat = "GUEST" } }) }, 0.08),
	}
	if m.second then -- both sides on one clock: in this window, or one window each
		rows[#rows + 1] = Mn.row(kit, { kit.button({ id = "slatro_watch_seat_side", label = { "SIDE BY SIDE" }, button = "slatro_watch_side", colour = kit.C.PURPLE,
			minw = Mn.BUTTON_W, minh = 0.6, scale = 0.4, col = true }) }, 0.08)
		rows[#rows + 1] = Mn.row(kit, { kit.button({ id = "slatro_watch_seat_two", label = { "2 WINDOWS" }, button = "slatro_watch_two", colour = kit.C.PURPLE,
			minw = Mn.BUTTON_W, minh = 0.6, scale = 0.4, col = true }) }, 0.08)
	end
	rows[#rows + 1] = Mn.row(kit, { Mn.bound(kit, m.text, "status", Mn.SIZES.body, kit.C.ORANGE) }, 0.02, { minh = 0.4 })
	rows[#rows + 1] = Mn.row(kit, { Mn.text(kit, M.KEYS_LINES[1], Mn.SIZES.small, dark(kit)) }, 0.01)
	rows[#rows + 1] = Mn.row(kit, { Mn.text(kit, M.KEYS_LINES[2], Mn.SIZES.small, dark(kit)) }, 0.01)
	return { Mn.row(kit, rows, 0.06) }
end

-- ---- the play bar --------------------------------------------------------------------------------------------------------------------
-- A bar button. o = { id, label (text) | key (a bound label in o.state), button, w, colour, ref (the ref_table; carries `kind` for the tint) }
local function bar_button(kit, o)
	local Mn, UIT = kit.menus, kit.UIT
	local label
	if o.key then label = Mn.bound(kit, o.state, o.key, BAR_SCALE, kit.C.UI.TEXT_LIGHT)
	else label = Mn.text(kit, o.label, BAR_SCALE, kit.C.UI.TEXT_LIGHT) end
	return { n = UIT.C, config = { align = "cm", id = o.id, r = 0.1, padding = 0.04, minw = o.w, minh = BAR_H, hover = true, shadow = true,
		colour = o.colour or kit.C.BLUE, button = o.button, func = o.ref and M.TINT_FUNC or nil, ref_table = o.ref }, nodes = { label } }
end

local function bar_text(kit, state, key, w, colour)
	local Mn = kit.menus
	return Mn.col(kit, { Mn.bound(kit, state, key, BAR_SCALE, colour or kit.C.UI.TEXT_LIGHT) }, 0.04, { minw = w, align = "cm" })
end

-- s = the live table: play_label, blind_line, time_line, status_line (strings, re-read every frame). The tint of the speed and skip buttons
-- comes from the func named TINT_FUNC reading each button's ref_table ({ kind = "speed", value = n } / { kind = "skip" }).
-- show = { menu = the row of show/hide buttons is open, hidden = the bar is folded to one small button }.
M.SHOW = { { "DECK", "panel_deck", 0.9 }, { "HAND LEVELS", "panel_levels", 1.6 }, { "VOUCHERS + TAGS", "panel_owned", 2.1 }, { "SO FAR", "panel_stats", 1.0 },
	{ "OPPONENT SCORE", "opponent", 2.1 }, { "HIDE ALL", "hide_all", 1.2 }, { "HIDE BAR", "bar", 1.2 } }
local function show_button(kit, label, what, w)
	return bar_button(kit, { id = "slatro_watch_show_" .. what, label = label, button = "slatro_watch_show", w = w, ref = { kind = "show", value = what } })
end
-- second = false | "offer" (both sides can be opened) | "pane" (both are in this window)
function M.bar(kit, s, with_status, second, show)
	show = show or {}
	local Mn, UIT = kit.menus, kit.UIT
	if show.hidden then
		return { n = UIT.ROOT, config = { align = "cm", colour = kit.C.CLEAR }, nodes = { show_button(kit, "SHOW BAR", "bar", 1.2) } }
	end
	local items = {
		bar_button(kit, { id = "slatro_watch_prev", label = "< BLIND", button = "slatro_watch_prev", w = 1.1 }),
		bar_button(kit, { id = "slatro_watch_play", state = s, key = "play_label", button = "slatro_watch_play", w = 1.0 }),
		bar_button(kit, { id = "slatro_watch_next", label = "BLIND >", button = "slatro_watch_next", w = 1.1 }),
	}
	for _, sp in ipairs(M.SPEEDS) do
		items[#items + 1] = bar_button(kit, { id = "slatro_watch_speed" .. sp, label = sp .. "x", button = "slatro_watch_speed", w = 0.55,
			ref = { kind = "speed", value = sp } })
	end
	items[#items + 1] = bar_button(kit, { id = "slatro_watch_skip", label = "SKIP WAITS", button = "slatro_watch_skip", w = 1.5, ref = { kind = "skip" } })
	items[#items + 1] = show_button(kit, "SHOW", "menu", 0.8)
	if second == "pane" then
		items[#items + 1] = bar_button(kit, { id = "slatro_watch_sound", state = s, key = "sound_label", button = "slatro_watch_sound", w = 1.6 })
		items[#items + 1] = bar_button(kit, { id = "slatro_watch_one", label = "ONE SIDE", button = "slatro_watch_one", w = 1.3, colour = kit.C.PURPLE })
	elseif second then
		items[#items + 1] = bar_button(kit, { id = "slatro_watch_side", label = "SIDE BY SIDE", button = "slatro_watch_side", w = 1.6, colour = kit.C.PURPLE })
		items[#items + 1] = bar_button(kit, { id = "slatro_watch_second", label = "WINDOW 2", button = "slatro_watch_second", w = 1.3, colour = kit.C.PURPLE })
	end
	items[#items + 1] = bar_button(kit, { id = "slatro_watch_exit", label = "EXIT", button = "slatro_watch_exit", w = 0.9, colour = kit.C.RED })
	-- the timeline: the played part filled, press or drag anywhere to go there (the drag itself is the func's, lib/ui/watch_ui.lua)
	-- (in a plain frame of the same width: the game moves the dragged node itself, so the place is measured from the frame)
	local track = { n = UIT.C, config = { align = "cm", minw = M.TRACK_W }, nodes = { { n = UIT.C, config = { align = "cl", id = "slatro_watch_track", minw = M.TRACK_W, minh = M.TRACK_H, r = 0.1, colour = kit.C.BLACK,
		emboss = 0.05, collideable = true, hover = true, refresh_movement = true, func = "slatro_watch_scrub" }, nodes = {
		{ n = UIT.B, config = { w = 0.01, h = M.TRACK_H, r = 0.1, colour = kit.C.RED, refresh_movement = true } } } } } }
	local rows = { Mn.row(kit, items, 0.03),
		Mn.row(kit, { bar_text(kit, s, "time_line", 2.4), track, bar_text(kit, s, "blind_line", 2.9) }, 0.02) }
	if show.menu then
		local toggles = {}
		for _, b in ipairs(M.SHOW) do toggles[#toggles + 1] = show_button(kit, b[1], b[2], b[3]) end
		rows[#rows + 1] = Mn.row(kit, toggles, 0.04)
	end
	if with_status then rows[#rows + 1] = Mn.row(kit, { Mn.bound(kit, s, "status_line", Mn.SIZES.small, kit.C.ORANGE) }, 0, { minh = 0.26 }) end
	return { n = UIT.ROOT, config = { align = "cm", colour = kit.C.CLEAR }, nodes = {
		{ n = UIT.C, config = { align = "cm", r = 0.1, padding = 0.05, colour = kit.C.L_BLACK, emboss = 0.05 }, nodes = rows },
	} }
end

-- ---- the plate of a second window ------------------------------------------------------------------------------------------------------
-- A plain notice with no buttons: the launched window shows it while it opens and while it says why it is closing (nothing to press, so no
-- menu path from it). m = { text = live table holding `status` }
function M.plate(kit, m)
	local Mn, UIT = kit.menus, kit.UIT
	return { n = UIT.ROOT, config = { align = "cm", colour = kit.C.CLEAR, minw = 8, minh = 3 }, nodes = {
		{ n = UIT.C, config = { align = "cm", r = 0.1, padding = 0.3, colour = kit.C.L_BLACK, emboss = 0.05, minw = 7 }, nodes = {
			title(kit, "REPLAY WINDOW", ""),
			Mn.row(kit, { Mn.bound(kit, m.text, "status", Mn.SIZES.body, kit.C.UI.TEXT_LIGHT) }, 0.1, { minh = 0.5 }),
		} } } }
end

-- ---- the hotkey panels -----------------------------------------------------------------------------------------------------------------
-- columns = { { { title, lines } ... } ... } left to right: each column is a stack of rounded dark boxes, `width` units wide.
function M.panels(kit, columns, width)
	local Mn, UIT = kit.menus, kit.UIT
	local cols = {}
	for _, panels in ipairs(columns) do
	local boxes = {}
	for _, p in ipairs(panels) do
		local rows = { { n = UIT.R, config = { align = "cl", padding = 0.03 }, nodes = { Mn.text(kit, p.title, 0.3, kit.C.GOLD) } } }
		local lines = #p.lines > 0 and p.lines or { "Nothing yet" }
		for _, l in ipairs(lines) do
			local t = Mn.text(kit, l, 0.25, kit.C.UI.TEXT_LIGHT); t.config.maxw = (width or 3.0) - 0.2
			rows[#rows + 1] = { n = UIT.R, config = { align = "cl" }, nodes = { t } }
		end
		boxes[#boxes + 1] = { n = UIT.R, config = { align = "tl", padding = 0.04 }, nodes = {
			{ n = UIT.C, config = { align = "tl", r = 0.1, padding = 0.1, colour = kit.C.BLACK, emboss = 0.05, minw = width or 3.0 }, nodes = rows } } }
	end
	cols[#cols + 1] = { n = UIT.C, config = { align = "tl" }, nodes = boxes }
	end
	return { n = UIT.ROOT, config = { align = "tl", colour = kit.C.CLEAR }, nodes = cols }
end

return M
