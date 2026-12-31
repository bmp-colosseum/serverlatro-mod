-- Layout and data for the Lab menu (a picker of test scenarios). Pure.
-- The wiring is lib/ui/lab_messages.lua.
--
-- Technical notes:
-- The Lab menu's layout and view-model (pure: data + a kit of the native constructors in, node tables / plain tables out).
-- The live wiring (the G.FUNCS, the actions, the overlay) is lib/ui/lab_messages.lua; the data is generated/lab_index.lua
-- (tools/gen-lab-index.py). Nothing here reads a native table or a server field: it renders what it is handed.
--
-- The menu walks three levels, each a paged list: FAMILY (jokers, joker_pairs, ...) -> FILE (one corpus file: the item under
-- test) -> SCENARIO (name + one-line summary). Picking a scenario is the only action that talks to the server.

local M = {}

M.PER_PAGE = { family = 10, file = 10, scenario = 6 }
M.COLS = { family = 2, file = 2, scenario = 1 }
M.SIZES = { title = 0.55, label = 0.38, sub = 0.3, button = 0.38, page = 0.32 }
M.ITEM = { family = { w = 4.0, h = 0.6 }, file = { w = 4.0, h = 0.6 }, scenario = { w = 8.4, h = 0.78 } }
M.LABEL_MAX, M.SUB_MAX = 42, 62

-- "copied_by_blueprint__true" -> "COPIED BY BLUEPRINT / TRUE"; "j_8_ball" -> "8 BALL"; a key's j_/c_/v_/tag_/bl_ prefix is dropped. Pure.
function M.humanize(name)
	local s = tostring(name or "")
	s = s:gsub("^j_", ""):gsub("^c_", ""):gsub("^v_", ""):gsub("^tag_", ""):gsub("^bl_", ""):gsub("^m_", ""):gsub("^d_", "")
	s = s:gsub("__", " / "):gsub("_", " ")
	return s:upper()
end

local function clip(s, n)
	s = tostring(s or "")
	if #s <= n then return s end
	return s:sub(1, n - 2) .. ".."
end
M.clip = clip

-- The families the index offers: [{ id, count }] in generated order. Pure.
function M.families(index)
	local out = {}
	for _, f in ipairs(type(index) == "table" and index.families or {}) do
		out[#out + 1] = { id = f.id, count = f.count }
	end
	return out
end

-- The corpus files of a family, in index order: [{ file, count }]. Pure.
function M.files(index, family)
	local out, at = {}, {}
	for _, s in ipairs(type(index) == "table" and index.scenarios or {}) do
		if s.family == family then
			local i = at[s.file]
			if not i then out[#out + 1] = { file = s.file, count = 0 }; i = #out; at[s.file] = i end
			out[i].count = out[i].count + 1
		end
	end
	return out
end

-- The scenarios of one file, in index order. Pure.
function M.scenarios(index, family, file)
	local out = {}
	for _, s in ipairs(type(index) == "table" and index.scenarios or {}) do
		if s.family == family and s.file == file then out[#out + 1] = s end
	end
	return out
end

-- One page of a list: items, the page actually shown (clamped to 1..pages), and the page count (>= 1). Pure.
function M.page_of(list, page, per)
	local n = #list
	local pages = math.max(1, math.ceil(n / per))
	page = math.max(1, math.min(tonumber(page) or 1, pages))
	local items = {}
	for i = (page - 1) * per + 1, math.min(n, page * per) do items[#items + 1] = list[i] end
	return items, page, pages
end

-- The English line a refused lab action shows, from the closed reason key (server ReasonKey) and its params. nil key -> nil. Pure.
function M.refusal_text(key, params)
	if key == "scenarioDisabled" then return "LAB IS OFF ON THIS SERVER" end
	if key == "scenarioInvalid" then
		local d = type(params) == "table" and params.detail
		return "SCENARIO REFUSED" .. ((type(d) == "string" and d ~= "") and (": " .. clip(d:upper(), 60)) or "")
	end
	if key == "labNotWhileInMatch" then return "LEAVE THE LOBBY OR MATCH FIRST" end
	if key == "labRunActive" then return "A LAB RUN IS ACTIVE - CLEAR IT FIRST" end
	-- a Lab match plays one shared schedule: a spawn that would move the ante or change the boss for one seat is refused
	if key == "labNotInMatchSchedule" then return "ANTE AND BOSS ARE SHARED IN A LAB MATCH" end
	return nil
end

-- PLAY WITH A FRIEND: the competitive menu's own CREATE LOBBY action (lib/ui_comp_install.lua slatro_lobby_create), pressed with the
-- ref_table { lab = true } (menu_content), asks the server for a Lab lobby; the friend joins it with the usual code. Whether the lobby
-- IS a Lab lobby is the server's lobbyState.lab, never this press.
M.FRIEND_BUTTON = "slatro_lobby_create"
M.FRIEND_LABEL = "PLAY WITH A FRIEND"

-- What the menu shows at `state` = { level = "family"|"file"|"scenario", family, file, page }: the title, the subtitle, the items
-- ({ label, sub, button }) of the page and the page numbers. Button names are the fixed per-slot G.FUNCS (slatro_lab_<level>_<i>).
-- Pure.
function M.view(index, state)
	local level = state.level or "family"
	local list, title, sub
	if level == "family" then
		list = {}
		for _, f in ipairs(M.families(index)) do list[#list + 1] = { label = M.humanize(f.id), sub = f.count .. " scenarios", raw = f.id } end
		title, sub = "LAB", "pick a family"
	elseif level == "file" then
		list = {}
		for _, f in ipairs(M.files(index, state.family)) do list[#list + 1] = { label = M.humanize(f.file), sub = f.count .. " scenarios", raw = f.file } end
		title, sub = "LAB / " .. M.humanize(state.family), "pick the item under test"
	else
		list = {}
		for _, s in ipairs(M.scenarios(index, state.family, state.file)) do
			list[#list + 1] = { label = M.humanize(s.name), sub = s.summary, entry = s }
		end
		title, sub = "LAB / " .. M.humanize(state.file), "pick a scenario - it starts a solo run"
	end
	local items, page, pages = M.page_of(list, state.page, M.PER_PAGE[level])
	for i, it in ipairs(items) do it.button = "slatro_lab_" .. (level == "scenario" and "pick" or level) .. "_" .. i end
	return { level = level, title = title, subtitle = sub, items = items, page = page, pages = pages,
		can_prev = page > 1, can_next = page < pages, cols = M.COLS[level], total = #list }
end

-- ---------------------------------------------------------------------------------------------------
-- nodes
-- ---------------------------------------------------------------------------------------------------
-- row / col / text are the Lab views' shared primitives (lib/ui/lab_nodes.lua); 0.06 is this view's default row / column padding.
local function load_pure(path)
	local sm = rawget(_G, "SMODS")
	if type(sm) == "table" and sm.load_file then return assert(sm.load_file(path, "serverlatro"))() end
	return assert(loadfile(path))()
end
local row, col, text = load_pure("lib/ui/lab_nodes.lua").with(0.06)

-- One list entry: a rounded blue button holding the label, and the one-line summary under it when it has one.
local function item_node(kit, it, level)
	local dim = M.ITEM[level]
	local lines = { row(kit, { text(kit, clip(it.label, M.LABEL_MAX), M.SIZES.label) }, 0.01) }
	if it.sub and it.sub ~= "" then
		lines[#lines + 1] = row(kit, { text(kit, clip(it.sub, M.SUB_MAX), M.SIZES.sub, kit.C.WHITE) }, 0.01)
	end
	return col(kit, lines, 0.04, { r = 0.1, minw = dim.w, minh = dim.h, colour = level == "scenario" and kit.C.BLUE or kit.C.L_BLACK,
		hover = true, shadow = true, button = it.button, id = it.button })
end

-- The overlay body for `view` (M.view's result): title, the item grid, the page strip and CLEAR LAB. Pure.
function M.menu_content(kit, view)
	local rows = { row(kit, { col(kit, {
		row(kit, { text(kit, clip(view.title, 40), M.SIZES.title, kit.C.GOLD) }, 0.02),
		row(kit, { text(kit, view.subtitle, M.SIZES.sub, kit.C.UI.TEXT_INACTIVE) }, 0.02),
	}, 0) }, 0.04) }
	local grid = {}
	local per_row = view.cols or 1
	local line
	for i, it in ipairs(view.items) do
		if (i - 1) % per_row == 0 then line = {}; grid[#grid + 1] = line end
		line[#line + 1] = item_node(kit, it, view.level)
	end
	local body = {}
	for _, l in ipairs(grid) do body[#body + 1] = row(kit, l, 0.04) end
	if #body == 0 then body[1] = row(kit, { text(kit, "NOTHING HERE", M.SIZES.label, kit.C.UI.TEXT_INACTIVE) }, 0.1) end
	rows[#rows + 1] = row(kit, { col(kit, body, 0.04, { r = 0.1, colour = kit.C.BLACK, emboss = 0.05, padding = 0.1 }) }, 0.02)
	rows[#rows + 1] = row(kit, {
		view.can_prev and kit.button({ label = { "PREV" }, button = "slatro_lab_prev", colour = kit.C.BLUE, minw = 1.5, minh = 0.5, scale = M.SIZES.button, col = true })
			or { n = kit.UIT.B, config = { w = 1.5, h = 0.5 } },
		col(kit, { text(kit, "PAGE " .. view.page .. " OF " .. view.pages, M.SIZES.page) }, 0.05, { minw = 2.4 }),
		view.can_next and kit.button({ label = { "NEXT" }, button = "slatro_lab_next", colour = kit.C.BLUE, minw = 1.5, minh = 0.5, scale = M.SIZES.button, col = true })
			or { n = kit.UIT.B, config = { w = 1.5, h = 0.5 } },
	}, 0.06)
	-- the actions: a Lab lobby for two (the competitive CREATE LOBBY with the lab flag) and CLEAR LAB
	rows[#rows + 1] = row(kit, {
		kit.button({ id = "slatro_lab_friend", label = { M.FRIEND_LABEL }, button = M.FRIEND_BUTTON, ref_table = { lab = true },
			colour = kit.C.GREEN, minw = 3.6, minh = 0.5, scale = M.SIZES.button, col = true }),
		{ n = kit.UIT.B, config = { w = 0.3, h = 0.5 } },
		kit.button({ label = { "CLEAR LAB" }, button = "slatro_lab_clear", colour = kit.C.ORANGE, minw = 2.6, minh = 0.5, scale = M.SIZES.button, col = true }),
	}, 0.06)
	-- contents lay out side by side: one column holding every row keeps the footer under the grid, inside the frame
	return { col(kit, rows, 0) }
end

-- The LAB button on the pre-lobby bar: a short button under PRACTICE (same width). Pure.
function M.bar_button(kit)
	return kit.button({ id = "slatro_lab_button", label = { "LAB" }, button = "slatro_lab_menu", colour = kit.C.PURPLE,
		minw = 2.65, minh = 0.6, scale = 0.45, col = true })
end

-- Add the LAB button to the pre-lobby page `def` (menus.prelobby_page's tree): the entry that carries slatro_prelobby_practice,
-- wherever it sits, becomes a column of itself over the LAB button. Returns true when it was found. Pure (mutates `def`).
function M.attach_button(kit, def)
	local function walk(nodes)
		if type(nodes) ~= "table" then return false end
		for i = 1, table.maxn(nodes) do
			local n = nodes[i]
			if type(n) == "table" then
				if n.config and n.config.button == "slatro_prelobby_practice" then
					nodes[i] = col(kit, { row(kit, { n }, 0.03), row(kit, { M.bar_button(kit) }, 0.03) }, 0)
					return true
				end
				if walk(n.nodes) then return true end
			end
		end
		return false
	end
	if type(def) ~= "table" then return false end
	return walk(def.nodes)
end

-- The small LAB tag shown through a Lab run: the ante-timer plate's look (dark plate in a lighter one). Pure.
function M.tag_node(kit)
	return { n = kit.UIT.ROOT, config = { align = "cm", colour = kit.C.CLEAR }, nodes = {
		{ n = kit.UIT.R, config = { align = "cm", padding = 0.06, r = 0.1, colour = kit.C.L_BLACK, emboss = 0.05 }, nodes = {
			{ n = kit.UIT.R, config = { align = "cm", padding = 0.06, r = 0.1, colour = kit.C.PURPLE }, nodes = {
				text(kit, "LAB", 0.4, kit.C.WHITE),
			} },
		} },
	} }
end

-- The lobby page's LAB tag for `view` (messages.lobby_view's result): the same plate, only when the SERVER says this lobby is a Lab
-- lobby (view.lab, from lobbyState.lab). nil otherwise. Pure.
function M.lobby_tag(kit, view)
	if type(view) == "table" and view.lab == true then return M.tag_node(kit) end
	return nil
end

return M
