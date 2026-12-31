-- Builds the competitive menus: login and lobby, deck draft, choose first, match end. Pure.
-- lib/ui_competitive.lua opens them.
--
-- Technical notes:
-- Pure layout builders for the competitive overlays (login and lobby menu, deck draft, choose-first, match end). Data goes in and a
-- table of UI nodes comes out. The game's own constructors are passed in through `kit`. lib/ui_competitive.lua owns the kit, the live
-- state, and opening the overlays.
--
-- kit = {
--   UIT    = G.UIT,                 node kinds (R, C, T, B, O, ROOT)
--   C      = G.C,                   colours
--   button = UIBox_button,          (args) -> node
--   input  = create_text_input,     (args) -> node
--   tabs   = create_tabs or nil,    (args) -> node; when absent the tabs are stacked flat
--   generic = create_UIBox_generic_options, (args) -> ROOT definition
-- }
-- The look follows the vanilla and SMODS mod menus (title, dark rounded panels, uniform button widths, a tinted status pill, tabs).
-- The layout patterns are reused; none of the BMP mod's code is.
--

local M = {}

M.SIZES = { title = 0.6, heading = 0.38, body = 0.32, small = 0.26, button = 0.36, button_small = 0.28 }
M.BUTTON_W = 4.2 -- one width for the primary buttons of a screen
M.PANEL_W = 7.2

-- ---------------------------------------------------------------------------------------------------
-- status classification (pure): the pill background follows the kind of the status text
-- ---------------------------------------------------------------------------------------------------
local ERROR_WORDS = { "failed", "busy" }
local BUSY_PREFIXES = { "connecting" }
local OK_PREFIXES = { "connected" }

local function starts(s, p) return s:sub(1, #p) == p end

-- "ok" | "busy" | "error" | "idle"
function M.status_kind(text)
	local s = tostring(text or ""):lower()
	if s == "" then return "idle" end
	for _, w in ipairs(ERROR_WORDS) do
		if s:find(w, 1, true) then return "error" end
	end
	for _, p in ipairs(BUSY_PREFIXES) do
		if starts(s, p) then return "busy" end
	end
	for _, p in ipairs(OK_PREFIXES) do
		if starts(s, p) then return "ok" end
	end
	return "idle"
end

function M.status_tint(C, kind)
	if kind == "ok" then return C.GREEN end
	if kind == "busy" then return C.BLUE end
	if kind == "error" then return C.RED end
	return C.UI.BACKGROUND_INACTIVE
end

-- The draft status line and its kind, from the draft model the server sent. Pure.
function M.draft_status(draft)
	if draft.phase == "PICK" then
		if draft.yourTurn then return "PICK THE COMBO - both of you play it", "ok" end
		return "OPPONENT IS PICKING THE COMBO...", "busy"
	end
	if draft.yourTurn then
		return "YOUR BAN - " .. tostring(draft.bansLeftThisTurn or 1) .. " this turn", "ok"
	end
	return "OPPONENT IS BANNING...", "busy"
end

-- ---------------------------------------------------------------------------------------------------
-- draft tile names. The server's pool entry carries deckName / stakeName; when one is missing the tile still reads as a
-- proper name, never a raw key: the generated content's display names first (names = M.name_index(GEN)), then a
-- prettified key. Pure.
-- ---------------------------------------------------------------------------------------------------
M.STAKE_FALLBACK = { WHITE = "White Stake", RED = "Red Stake", GREEN = "Green Stake", BLACK = "Black Stake", BLUE = "Blue Stake",
	PURPLE = "Purple Stake", ORANGE = "Orange Stake", GOLD = "Gold Stake", PLANET = "Planet Stake", SPECTRAL = "Spectral Stake",
	SPECTRAL_PLUS = "Spectral+ Stake" }

-- key -> display name for the generated decks and stakes ({ decks = {[key]=name}, stakes = {[key]=name} }).
function M.name_index(gen)
	local idx = { decks = {}, stakes = {} }
	for _, d in ipairs(type(gen) == "table" and gen.decks or {}) do
		if type(d) == "table" and d.key and type(d.name) == "string" and d.name ~= "" then idx.decks[d.key] = d.name end
	end
	for _, s in ipairs(type(gen) == "table" and gen.stakes or {}) do
		if type(s) == "table" and s.key and type(s.name) == "string" and s.name ~= "" then idx.stakes[s.key] = s.name end
	end
	return idx
end

local function nonempty(s) return type(s) == "string" and s ~= "" end

-- "d_srv_violet" -> "Violet Deck", "SPECTRAL_PLUS" -> "Spectral Plus Stake" (the last resort, still words).
local function pretty(key, prefixes, suffix)
	local s = tostring(key)
	for _, p in ipairs(prefixes) do if s:sub(1, #p) == p then s = s:sub(#p + 1); break end end
	local words = {}
	for w in s:gsub("[_%-]+", " "):gmatch("%S+") do words[#words + 1] = w:sub(1, 1):upper() .. w:sub(2):lower() end
	if #words == 0 then return suffix end
	return table.concat(words, " ") .. " " .. suffix
end

-- The deck's display name: the server's deckName, else the generated name for its key, else a prettified key.
function M.deck_name(combo, names)
	if type(combo) ~= "table" then return "?" end
	if nonempty(combo.deckName) then return combo.deckName end
	local hit = names and names.decks and names.decks[combo.deck]
	if nonempty(hit) then return hit end
	return pretty(combo.deck or "", { "d_srv_", "d_" }, "Deck")
end

-- The stake's display name: the server's stakeName, else the generated name for "stake_<enum>", else the table above.
function M.stake_name(combo, names)
	if type(combo) ~= "table" then return "?" end
	if nonempty(combo.stakeName) then return combo.stakeName end
	local key = tostring(combo.stake or "")
	local hit = names and names.stakes and (names.stakes[key] or names.stakes["stake_" .. key:lower()])
	if nonempty(hit) then return hit end
	local up = key:upper()
	if M.STAKE_FALLBACK[up] then return M.STAKE_FALLBACK[up] end
	return pretty(key, { "stake_" }, "Stake")
end

-- "Red Deck / Gold Stake" from a pool entry. Pure.
function M.combo_label(combo, names)
	if not combo then return "?" end
	return M.deck_name(combo, names) .. " / " .. M.stake_name(combo, names)
end

-- The two button lines for a combo (deck over stake). Pure.
function M.combo_lines(combo, names)
	if not combo then return { "?" } end
	return { M.deck_name(combo, names), M.stake_name(combo, names) }
end

-- Split a list into rows of `n`. Pure.
function M.chunk(list, n)
	local rows = {}
	for i, v in ipairs(list) do
		local r = math.floor((i - 1) / n) + 1
		rows[r] = rows[r] or {}
		rows[r][#rows[r] + 1] = v
	end
	return rows
end

-- ---------------------------------------------------------------------------------------------------
-- primitives
-- ---------------------------------------------------------------------------------------------------
function M.text(kit, s, scale, colour)
	return { n = kit.UIT.T, config = { text = s, scale = scale or M.SIZES.body, colour = colour or kit.C.UI.TEXT_LIGHT } }
end

-- A live text node bound to tbl[key] (native ref binding).
function M.bound(kit, tbl, key, scale, colour)
	return { n = kit.UIT.T, config = { ref_table = tbl, ref_value = key,
		scale = scale or M.SIZES.body, colour = colour or kit.C.UI.TEXT_LIGHT } }
end

function M.row(kit, nodes, padding, config)
	local c = { align = "cm", padding = padding or 0.08 }
	for k, v in pairs(config or {}) do c[k] = v end
	return { n = kit.UIT.R, config = c, nodes = nodes }
end

function M.col(kit, nodes, padding, config)
	local c = { align = "cm", padding = padding or 0.08 }
	for k, v in pairs(config or {}) do c[k] = v end
	return { n = kit.UIT.C, config = c, nodes = nodes }
end

-- The standard dark rounded panel the sections sit on.
function M.panel(kit, nodes, opts)
	opts = opts or {}
	return M.row(kit, { M.col(kit, nodes, opts.padding or 0.12, {
		r = 0.1, colour = opts.colour or kit.C.BLACK, emboss = 0.05, minw = opts.minw or M.PANEL_W, minh = opts.minh,
	}) }, opts.outer_padding or 0.06)
end

-- Buttons here always sit in a row of ours: UIBox_button's default node is an R (it STACKS under its parent), `col = true`
-- makes it a C so it lines up with its neighbours (a missing col was what floated NEXT / SEND off their rows).
-- A button with the screen-wide defaults. o ={ label = {..}, button = "g_funcs_name", colour, minw, minh, scale, id }
function M.button(kit, o)
	return kit.button({
		id = o.id, label = o.label, button = o.button, colour = o.colour or kit.C.BLUE,
		minw = o.minw or M.BUTTON_W, minh = o.minh or 0.6, scale = o.scale or M.SIZES.button, col = true,
	})
end

function M.title(kit, title, subtitle)
	local rows = { M.row(kit, { M.text(kit, title, M.SIZES.title, kit.C.GOLD) }, 0.02) }
	if subtitle and subtitle ~= "" then
		rows[#rows + 1] = M.row(kit, { M.text(kit, subtitle, M.SIZES.small, kit.C.UI.TEXT_INACTIVE) }, 0.02)
	end
	return M.row(kit, { M.col(kit, rows, 0) }, 0.04)
end

-- The status pill: a tinted rounded box around live text. `func` (a G.FUNCS name) re-tints it every frame from
-- the status text (ui_competitive installs the function); `state` is the live table holding `key`.
function M.status_pill(kit, state, key, tint_func)
	return M.row(kit, { {
		n = kit.UIT.C,
		config = { align = "cm", padding = 0.1, r = 0.1, minw = M.PANEL_W - 0.4, minh = 0.5,
			colour = M.status_tint(kit.C, M.status_kind(state[key])), func = tint_func, ref_table = state },
		nodes = { M.bound(kit, state, key, M.SIZES.body, kit.C.WHITE) },
	} }, 0.14) -- room below for the tab strip's selected-tab marker
end

-- A labelled text field. o = { label, id, ref_table, ref_value, w, max_length, prompt, all_caps, callback }
-- The id must be unique per field in an overlay: SMODS keys every field's nodes off it ("text_input" by default).
function M.field(kit, o)
	return M.row(kit, {
		M.col(kit, { M.text(kit, o.label, M.SIZES.body) }, 0.1),
		kit.input({
			id = o.id, w = o.w or 3.6, max_length = o.max_length or 16, prompt_text = o.prompt, all_caps = o.all_caps,
			ref_table = o.ref_table, ref_value = o.ref_value, callback = o.callback,
		}),
	}, 0.05)
end

-- ---------------------------------------------------------------------------------------------------
-- the main-menu PVP button. Vanilla's row is [PLAY][column: OPTIONS . QUIT][COLLECTION] (+ MODS from Steamodded); the
-- button is one more cell of that row, between PLAY and the OPTIONS / QUIT column, so every native button keeps its size.
-- `menu` is create_UIBox_main_menu_buttons()'s definition; false (menu untouched) when the column cannot be found.
-- ---------------------------------------------------------------------------------------------------
local function is_button_wrapper(node, button)
	local inner = node and node.nodes and node.nodes[1]
	return inner and inner.config and inner.config.button == button
end

-- Narrow a vanilla button node: every config.minw equal to `from` becomes `to` (and a maxw of from - 0.2 follows). Pure, in place.
local function narrow(node, from, to)
	if type(node) ~= "table" then return end
	local c = node.config
	if c then
		if c.minw == from then c.minw = to end
		if c.maxw and math.abs(c.maxw - (from - 0.2)) < 1e-6 then c.maxw = to - 0.2 end
	end
	for _, n in ipairs(node.nodes or {}) do narrow(n, from, to) end
end

function M.attach_main_menu_button(kit, menu)
	local row = menu and menu.nodes and menu.nodes[1] and menu.nodes[1].nodes and menu.nodes[1].nodes[1]
	if not (row and row.nodes) then return false end
	-- its own cell (col = true like every vanilla title button, OPTIONS' height) between PLAY and the OPTIONS / QUIT column, so
	-- OPTIONS / QUIT / COLLECTION keep their vanilla size and baseline. The box is centred as a whole (bar + the language / Discord
	-- column to its right, minw 3.2 of which ~2.6 is used), so the new cell's width is taken back from that column's slack and the bar
	-- does not slide under the profile button
	local BTN_W, LANG_MIN, ROW_PAD = 2.5, 1.9, 0.06 -- vanilla's row padding is 0.2; the tighter gaps keep the bar clear of the Profile tile
	for i, col in ipairs(row.nodes) do
		local first = col.nodes and col.nodes[1]
		if first and is_button_wrapper(first, "options") then
			table.insert(row.nodes, i, kit.button({ id = "slatro_serverlatro_button", label = { "SERVERLATRO" }, button = "slatro_competitive_menu",
				colour = kit.C.GOLD, minw = BTN_W, minh = 1.35, scale = 0.46, col = true }))
			if row.config then row.config.padding = ROW_PAD end
			-- PLAY and COLLECTION (3.65 wide) give back the rest of the width so the bar keeps vanilla's gap to the Profile tile
			for _, cell in ipairs(row.nodes) do
				local inner = cell.nodes and cell.nodes[1]
				local b = inner and inner.config and inner.config.button
				if b == "setup_run" or b == "start_run" then narrow(cell, 3.65, 1.7) end
				if b == "your_collection" then narrow(cell, 3.65, 2.6) end
			end
			local side = menu.nodes[2]
			if side and side.config and side.config.minw and side.config.minw > LANG_MIN then side.config.minw = LANG_MIN end
			return true
		end
	end
	return false
end

-- ---------------------------------------------------------------------------------------------------
-- the PRACTICE / ACCOUNT overlay (opened from the pre-lobby bar): two tabs under a title and the status pill
-- model = { state, server_label, callbacks = { username, seed } }
-- ---------------------------------------------------------------------------------------------------
M.IDS = { username = "slatro_username", seed = "slatro_seed", lobby = "slatro_lobby_code" }

-- "login http://h:p  game h:p" -> two lines (the label is one string from lib/serveraddr.lua). Pure.
function M.server_lines(label)
	local s = tostring(label or "?")
	local login, game = s:match("^(.-)%s%s+(game .*)$")
	if login then return { login, game } end
	return { s }
end

-- The two tabs share one panel height so switching tabs never moves the Back button or leaves a gap above/below.
M.TAB_H = 5.6

-- The AVATAR picker (BMP 1.0.6 blind_col: an option cycle over the 25 blind colours, the animated avatar beside it, the blind's name
-- as the cycle's label). model.avatar = { options = { labels }, index = 1..25, key = nemesis key shown }. The cycle's callback is
-- G.FUNCS.slatro_avatar_col (saves the colour and sends it); the sprite is the shell's (kit.avatar) and is re-pointed by that callback.
-- A kit without cycle / a model without .avatar gets no row.
function M.avatar_row(kit, model)
	local av = model.avatar
	if not (kit.cycle and type(av) == "table" and av.options and #av.options > 0) then return M.row(kit, {}, 0) end
	-- BMP's shape (customization_tab.lua:140-185): the sprite in its own column, then the cycle over the NUMBERS 1..n with the blind's
	-- name as its label (the callback rewrites the label); the sprite is 1.4 like BMP's.
	local nums = {}
	for i = 1, #av.options do nums[i] = i end
	local cells = {}
	local sprite = kit.avatar and av.key and kit.avatar(av.key, M.AVATAR_SIZE) or nil
	if sprite then
		if model.state then model.state.avatar_sprite = sprite end
		cells[#cells + 1] = M.col(kit, { { n = kit.UIT.O, config = { object = sprite, id = "slatro_avatar_sprite" } } }, 0.05)
	end
	cells[#cells + 1] = M.col(kit, { kit.cycle({ id = "slatro_avatar_cycle", label = av.options[av.index or 1], options = nums,
		current_option = av.index or 1, w = 2.6, scale = 0.6, opt_callback = "slatro_avatar_col" }) }, 0.04)
	return M.row(kit, cells, 0.04)
end
M.AVATAR_SIZE = 1.4

-- The avatar JOKER row (BMP 1.0.9's "YOUR AVATAR" + Choose Avatar): the joker the player last picked, by name, and a button that
-- opens the picker (G.FUNCS.slatro_open_avatar_picker). model.avatar_joker = { key, name }; without it, no row.
function M.avatar_joker_row(kit, model)
	local aj = model.avatar_joker
	if type(aj) ~= "table" or type(aj.key) ~= "string" then return M.row(kit, {}, 0) end
	return M.row(kit, {
		M.col(kit, { M.text(kit, "AVATAR: " .. tostring(aj.name or aj.key), M.SIZES.small, kit.C.WHITE) }, 0.04),
		M.col(kit, { M.button(kit, { label = { "CHOOSE AVATAR" }, button = "slatro_open_avatar_picker", colour = kit.C.RED }) }, 0.04),
	}, 0.04)
end

function M.account_tab(kit, model)
	local cb = model.callbacks or {}
	local server = { M.row(kit, { M.text(kit, "SERVER", M.SIZES.small, kit.C.UI.TEXT_INACTIVE) }, 0.01) }
	for _, line in ipairs(M.server_lines(model.server_label)) do
		server[#server + 1] = M.row(kit, { M.text(kit, line, M.SIZES.small, kit.C.WHITE) }, 0.01)
	end
	return { n = kit.UIT.ROOT, config = { align = "cm", colour = kit.C.CLEAR }, nodes = {
		M.panel(kit, {
			M.row(kit, { M.text(kit, "ACCOUNT", M.SIZES.heading, kit.C.GOLD) }, 0.04),
			M.field(kit, { label = "NAME", id = M.IDS.username, ref_table = model.state, ref_value = "username",
				prompt = "username", max_length = 16, callback = cb.username }),
			M.row(kit, { M.text(kit, "click the box, type, press Enter to save", M.SIZES.small, kit.C.UI.TEXT_INACTIVE) }, 0.04),
			M.avatar_row(kit, model),
			M.avatar_joker_row(kit, model),
			M.row(kit, { M.button(kit, { label = { "CONNECT" }, button = "slatro_connect", colour = kit.C.BLUE }) }, 0.1),
			M.row(kit, { M.col(kit, server, 0.02) }, 0.06),
		}, { minh = M.TAB_H - 0.2 }),
	} }
end

-- The solo button's label: RESUME RUN while the server holds a solo run for this account (authed.resumable == "solo").
function M.solo_label(resumable)
	return resumable == "solo" and "RESUME RUN" or "SOLO RUN"
end

function M.play_tab(kit, model)
	local cb = model.callbacks or {}
	-- the bundle choice reads like a native option cycle: label, the live name on a dark plate, a NEXT button (the
	-- controller only steps forward)
	local bundle_row = M.row(kit, {
		M.col(kit, { M.text(kit, "BUNDLE", M.SIZES.body) }, 0.06),
		M.col(kit, { M.bound(kit, model.state, "bundle", M.SIZES.body, kit.C.WHITE) }, 0.08,
			{ r = 0.1, colour = kit.C.L_BLACK, minw = 2.9, minh = 0.5 }),
		M.button(kit, { label = { "NEXT" }, button = "slatro_bundle", colour = kit.C.BLUE, minw = 1.3, minh = 0.5, scale = M.SIZES.button_small }),
	}, 0.06)
	return { n = kit.UIT.ROOT, config = { align = "cm", colour = kit.C.CLEAR }, nodes = {
		M.panel(kit, {
			M.row(kit, { M.text(kit, "SOLO PRACTICE", M.SIZES.heading, kit.C.GOLD) }, 0.02),
			bundle_row,
			M.field(kit, { label = "SEED", id = M.IDS.seed, ref_table = model.state, ref_value = "seed",
				prompt = "random seed", max_length = 12, all_caps = true, callback = cb.seed }),
			M.row(kit, { M.button(kit, { label = { M.solo_label(model.resumable) }, button = "slatro_solo", colour = kit.C.GREEN }) }, 0.06),
		}, { minh = M.TAB_H - 0.2 }),
	} }
end

-- The lobby's deck + stake box (the shape of BMP's lobby deck button: one purple box, the deck name over the stake name).
-- The text is bound to the latest lobbyState's names (model.state.lob_deck / lob_stake), never to a native picker. The host's
-- box is a button (`slatro_lobby_choose_deck` opens the native run setup); the guest's is the same box with no `button`, so
-- it neither hovers nor clicks. `compact` = the controls bar's size (BMP buttons.lua deck box 2.65 x 1.35). PURE.
M.DECK_BOX = { minw = 4.55, guest_minw = 3.0, minh = 1.0, deck_scale = 0.46, stake_scale = 0.38 }
M.BAR_DECK_BOX = { minw = 2.65, minh = 1.35, deck_scale = 0.5, stake_scale = 0.5 } -- BMP controls.lua deck_button: both lines scale 0.5
-- On the controls bar (`compact`) BMP's box is a disableable_button (controls.lua:49-75): a guest's is greyed out (BACKGROUND_INACTIVE plate,
-- TEXT_INACTIVE text, no button, no hover), and a Deck Draft lobby greys the host's too and reads DECK / DRAFT (the players draft the deck).
-- `live` = messages.deck_live(view): this seat may pick a deck (BMP controls.lua:57-60 -- the host unless the players draft, the guest only in
-- Different decks; the same press opens the same picker); `draft` = the lobby is in Draft mode (the box then reads DECK / DRAFT). PURE.
function M.deck_box(kit, model, live, compact, draft)
	local b = compact and M.BAR_DECK_BOX or M.DECK_BOX
	local inactive = compact and not live
	local config = { id = "slatro_lobby_deck_box", align = "cm", padding = 0.06, r = 0.1,
		colour = inactive and kit.C.UI.BACKGROUND_INACTIVE or kit.C.PURPLE,
		minw = (compact or live) and b.minw or b.guest_minw, minh = b.minh }
	if live then
		config.button = "slatro_lobby_choose_deck"
		config.hover = true
		config.shadow = true
	end
	local text = inactive and kit.C.UI.TEXT_INACTIVE or kit.C.UI.TEXT_LIGHT
	if compact and draft == true then
		return M.col(kit, {
			M.row(kit, { M.text(kit, "Deck", b.deck_scale, text) }, 0.02),
			M.row(kit, { M.text(kit, "Draft", b.stake_scale, text) }, 0.02),
		}, 0.04, config)
	end
	return M.col(kit, {
		M.row(kit, { M.bound(kit, model.state, "lob_deck", b.deck_scale, text) }, 0.02),
		M.row(kit, { M.bound(kit, model.state, "lob_stake", b.stake_scale, text) }, 0.02),
	}, 0.04, config)
end

-- ---------------------------------------------------------------------------------------------------
-- The title-screen pages (BMP 1.0.6 pvp_main_menu.lua / lobby controls.lua): the pre-lobby bar and the lobby page replace the
-- title screen's bottom menu (lib/ui_competitive.lua swaps G.MAIN_MENU_UI). Sizes are BMP's buttons.lua.
-- ---------------------------------------------------------------------------------------------------
M.BAR = { big_w = 3.65, big_h = 1.55, big_scale = 0.7, mid_w = 2.65, mid_h = 1.35, mid_scale = 0.6,
	small_w = 3.65, small_h = 0.6, small_scale = 0.45 }

-- A bar button. o = { id, label = {lines}, button, colour, size = "big"|"mid"|"small" }
local function bar_button(kit, o)
	local B = M.BAR
	local size = o.size or "big"
	return kit.button({ id = o.id, label = o.label, button = o.button, colour = o.colour or kit.C.BLUE,
		minw = B[size .. "_w"], minh = B[size .. "_h"], scale = o.scale or B[size .. "_scale"], col = true })
end

-- A bar button that does nothing (START GAME before the guest is ready): the inactive grey plate, same size and label.
function M.inactive_button(kit, o)
	local B = M.BAR
	local size = o.size or "big"
	local w = B[size .. "_w"]
	local rows = {}
	for _, l in ipairs(o.label) do
		rows[#rows + 1] = { n = kit.UIT.R, config = { align = "cm", padding = 0, minw = w, maxw = w - 0.2 }, nodes = {
			M.text(kit, l, B[size .. "_scale"], kit.C.UI.TEXT_INACTIVE) } }
	end
	return { n = kit.UIT.C, config = { align = "cm", id = o.id, r = 0.1, padding = 0, minh = B[size .. "_h"],
		colour = kit.C.UI.BACKGROUND_INACTIVE }, nodes = rows }
end

-- A bar button whose label is a live text (state[o.key]) and whose colour a G.FUNCS `func` sets each frame (VIEW CODE / COPY CODE).
local function live_button(kit, o)
	local B = M.BAR
	return { n = kit.UIT.C, config = { align = "cm", id = o.id, r = 0.1, padding = 0.04, minw = o.minw or B.small_w, minh = B.small_h,
		hover = true, shadow = true, colour = o.colour, button = o.button, func = o.func, ref_table = o.state },
		nodes = { M.bound(kit, o.state, o.key, o.scale or B.small_scale, kit.C.UI.TEXT_LIGHT) } }
end

-- BMP's labelled panel (lobby/controls.lua code_panel, pvp_main_menu.lua JOIN LOBBY): a black rounded box (r 0.2, padding 0.1) holding a
-- vertical caption and ONE COLUMN of buttons, each in its own row (padding 0.1 between), so they stack.
local function caption_panel(kit, caption, buttons)
	local rows = {}
	for _, b in ipairs(buttons) do rows[#rows + 1] = { n = kit.UIT.R, config = { align = "cm" }, nodes = { b } } end
	return M.col(kit, {
		{ n = kit.UIT.C, config = { align = "cm", maxh = 1.4 }, nodes = {
			{ n = kit.UIT.T, config = { text = caption, scale = 0.45, colour = kit.C.UI.TEXT_LIGHT, vert = true, maxh = 1.4 } } } },
		M.col(kit, rows, 0.1),
	}, 0.1, { r = 0.2, colour = kit.C.BLACK })
end

-- The bar container: BMP's pre-lobby / lobby controls bar (one rounded dark strip holding one row of controls).
local function bar(kit, items)
	return M.col(kit, { M.row(kit, items, 0.1) }, 0.1, { r = 0.1, emboss = 0.1, colour = kit.C.L_BLACK, mid = true })
end

-- The page root: one column pinned to the bottom of the screen, `rows` stacked above the bar.
local function page_root(kit, rows)
	return { n = kit.UIT.ROOT, config = { align = "cm", colour = kit.C.CLEAR }, nodes = {
		{ n = kit.UIT.C, config = { align = "bm" }, nodes = rows },
	} }
end

local function status_line(kit, model)
	-- text on the row's upper part, a 0.2 clear band under it: the line never touches the bar's top edge
	return M.row(kit, { M.bound(kit, model.state, "lobby", M.SIZES.body, kit.C.ORANGE) }, 0.02, { minh = 0.6, align = "tm" })
end

-- The PRE-LOBBY bar: PRACTICE, the JOIN LOBBY panel (type a code / paste one), CREATE LOBBY, and a column with ACCOUNT (the
-- name and the connection) and BACK. No Find Game and no Leaderboard (no queue, no ladder). model = { state }.
function M.prelobby_page(kit, model)
	return page_root(kit, {
		status_line(kit, model),
		bar(kit, {
			-- BMP pvp_main_menu.lua:148-199: PRACTICE orange 2.65 x 1.35 at 0.54; BY CODE red / FROM CLIPBOARD purple; CREATE green
			-- PRACTICE over REPLAYS (watch a finished game): a small plate under the big one, the LAB button's size; its colour is a
			-- per-frame func (greyed while the player is not signed in or has a game going), its press says why in the status line
			M.col(kit, {
				M.row(kit, { bar_button(kit, { id = "slatro_practice_button", label = { "PRACTICE" }, button = "slatro_prelobby_practice",
					colour = kit.C.ORANGE, size = "mid", scale = 0.54 }) }, 0.03),
				M.row(kit, { kit.button({ id = "slatro_replays_button", label = { "REPLAYS" }, button = "slatro_replays_open",
					func = "slatro_replays_tint", colour = kit.C.BLUE, minw = M.BAR.mid_w, minh = M.BAR.small_h, scale = M.BAR.small_scale, col = true }) }, 0.03),
			}, 0),
			caption_panel(kit, "JOIN LOBBY", {
				bar_button(kit, { id = "slatro_enter_code_button", label = { "BY CODE" }, button = "slatro_prelobby_enter_code",
					colour = kit.C.RED, size = "small" }),
				bar_button(kit, { id = "slatro_paste_code_button", label = { "FROM CLIPBOARD" }, button = "slatro_prelobby_paste",
					colour = kit.C.PURPLE, size = "small" }),
			}),
			bar_button(kit, { id = "slatro_create_lobby_button", label = { "CREATE", "LOBBY" }, button = "slatro_lobby_create",
				colour = kit.C.GREEN, size = "big" }),
			M.col(kit, {
				bar_button(kit, { id = "slatro_account_button", label = { "ACCOUNT" }, button = "slatro_prelobby_account",
					colour = kit.C.BLUE, size = "mid" }),
				bar_button(kit, { id = "slatro_prelobby_back", label = { "BACK" }, button = "slatro_back",
					colour = kit.C.RED, size = "mid" }),
			}, 0.1),
		}),
	})
end

-- ---------------------------------------------------------------------------------------------------
-- The player grid (BMP 1.0.6 API ui/lobby_card_grid.lua + ui/lobby.lua): every player is a real joker card in ONE black rounded
-- container, four slots a row, no captions. Hovering a card shows a card_h_popup-shaped box: the name, an optional stat box, and
-- badges (Player, Host, Ready / Not Ready). The popup is a pure node tree (M.player_popup); lib/ui_competitive.lua owns the native
-- CardArea and the per-card hover.
-- ---------------------------------------------------------------------------------------------------
-- How many card slots the grid shows: the lobby's seat count as the server reports it (lobbyState maxSeats, 2 for a two-player
-- lobby such as Nemesis, see lib/lobby_seats.lua max_seats), never a number fixed in the mod. Without a seat count (a caller that
-- only has the players list) it is one slot per player given. Never fewer than one. PURE.
function M.grid_slots(seat_count, entries)
	local n = tonumber(seat_count)
	if n and n >= 1 and n == math.floor(n) then return n end
	local m = type(entries) == "table" and #entries or 0
	return m >= 1 and m or 1
end

-- Where a dragged card may be: the point (x, y) of a card of size (w, h) held inside the box `b` ({ x, y, w, h }) grown by `margin` on
-- every side (a box smaller than the card centres it). Returns the clamped x, y. The roster and picker cards stay draggable (vanilla
-- re-enables drag on every card it ranks into a title area) but cannot leave their own box, so a drag never covers the lobby buttons. PURE.
function M.clamp_into(x, y, w, h, b, margin)
	local m = margin or 0
	local lo_x, hi_x = b.x - m, b.x + b.w + m - w
	local lo_y, hi_y = b.y - m, b.y + b.h + m - h
	if hi_x < lo_x then lo_x, hi_x = (lo_x + hi_x) / 2, (lo_x + hi_x) / 2 end
	if hi_y < lo_y then lo_y, hi_y = (lo_y + hi_y) / 2, (lo_y + hi_y) / 2 end
	return math.min(math.max(x, lo_x), hi_x), math.min(math.max(y, lo_y), hi_y)
end

-- A badge (vanilla create_badge's shape, UI_definitions.lua:1153): a coloured rounded plate with a white label. `kit.dyna` (a
-- DynaText constructor) makes the label bob like the native ones; without it a plain T node.
function M.badge(kit, text, colour)
	local label
	if kit.dyna then
		label = { n = kit.UIT.O, config = { object = kit.dyna({ string = text, colours = { kit.C.WHITE }, float = true, shadow = true,
			offset_y = -0.05, silent = true, spacing = 1, scale = 0.33 }) } }
	else
		label = M.text(kit, text, 0.33, kit.C.WHITE)
	end
	return { n = kit.UIT.R, config = { align = "cm" }, nodes = {
		{ n = kit.UIT.R, config = { align = "cm", colour = colour, r = 0.1, minw = 2, minh = 0.4, emboss = 0.05, padding = 0.03 }, nodes = {
			{ n = kit.UIT.B, config = { h = 0.1, w = 0.03 } }, label, { n = kit.UIT.B, config = { h = 0.1, w = 0.03 } } } } } }
end

-- The numbers a base-game deck's description is filled with, exactly as BMP 1.0.8 objects/decks/ZZ_cocktail.lua base_deck_vars (and
-- Back:generate_UI, back.lua:55-70) compute them; `loc(type, key, set)` returns a localized name. nil for a deck whose description
-- needs none (a modded deck fills its own). PURE.
function M.deck_desc_vars(center, loc)
	local name, cfg = center.name, center.config or {}
	if name == "Blue Deck" then return { cfg.hands } end
	if name == "Red Deck" then return { cfg.discards } end
	if name == "Yellow Deck" then return { cfg.dollars } end
	if name == "Green Deck" then return { cfg.extra_hand_bonus, cfg.extra_discard_bonus } end
	if name == "Black Deck" then return { cfg.joker_slot, -(cfg.hands or 0) } end
	if name == "Magic Deck" then return { loc("v_crystal_ball", "Voucher"), loc("c_fool", "Tarot") } end
	if name == "Nebula Deck" then return { loc("v_telescope", "Voucher"), -1 } end
	if name == "Zodiac Deck" then return { loc("v_tarot_merchant", "Voucher"), loc("v_planet_merchant", "Voucher"), loc("v_overstock_norm", "Voucher") } end
	if name == "Painted Deck" then return { cfg.hand_size, cfg.joker_slot } end
	if name == "Anaglyph Deck" then return { loc("tag_double", "Tag") } end
	if name == "Plasma Deck" then return { cfg.ante_scaling } end
	return nil
end

-- The hover popup of one player card. p = { name, host (bool), ready (true | false | nil = no ready badge), rows = { "3 Lives", ... } }.
-- Outer frame lighten(JOKER_GREY, .5) r 0.12, inner box darken(BLACK, .1) at alpha .8 r 0.1 (card_h_popup, UI_definitions.lua:1072);
-- the stat rows sit in the white description box at 0.35 TEXT_DARK. PURE.
function M.player_popup(kit, p)
	local C = kit.C
	local name
	if kit.dyna then
		name = { n = kit.UIT.O, config = { object = kit.dyna({ string = tostring(p.name or "?"), colours = { C.WHITE }, float = true,
			shadow = true, silent = true, spacing = 1, scale = 0.45 }) } }
	else
		name = M.text(kit, tostring(p.name or "?"), 0.45, C.WHITE)
	end
	local inner = { M.row(kit, { name }, 0.04) }
	if p.rows and #p.rows > 0 then
		local lines = {}
		for _, s in ipairs(p.rows) do lines[#lines + 1] = M.row(kit, { M.text(kit, s, 0.35, C.UI.TEXT_DARK) }, 0.02) end
		inner[#inner + 1] = M.row(kit, { M.col(kit, lines, 0.04, { r = 0.1, colour = C.WHITE, emboss = 0.05, minw = 2 }) }, 0.03)
	end
	local badges = { M.badge(kit, "Player", C.PURPLE) }
	if p.host then badges[#badges + 1] = M.badge(kit, "Host", C.BLUE) end
	if p.ready == true then badges[#badges + 1] = M.badge(kit, "Ready", C.GREEN)
	elseif p.ready == false then badges[#badges + 1] = M.badge(kit, "Not Ready", C.RED) end
	if p.stream == true then badges[#badges + 1] = M.badge(kit, "On Stream", C.ORANGE) end -- the server's lobbyState overlay flag of that seat
	if p.badges ~= false then inner[#inner + 1] = { n = kit.UIT.R, config = { align = "cm", padding = 0.03 }, nodes = badges } end
	return { n = kit.UIT.ROOT, config = { align = "cm", colour = C.CLEAR }, nodes = {
		{ n = kit.UIT.C, config = { align = "cm" }, nodes = {
			{ n = kit.UIT.R, config = { padding = 0.05, r = 0.12, colour = kit.popup_outer or C.L_BLACK, emboss = 0.07 }, nodes = {
				{ n = kit.UIT.R, config = { align = "cm", padding = 0.07, r = 0.1, colour = kit.popup_inner or C.BLACK }, nodes = inner } } } } } } }
end

-- The grid container: one BLACK rounded box (r 0.1, emboss 0.05) holding the card area of the players' slots, nothing else.
-- model = { area (a native CardArea | nil), card = { w, h }, id, slots (the lobby's seat count) }. Without a native area (no CardArea
-- constructor) the box holds a bare placeholder of the area's size, still without text.
function M.lobby_grid(kit, model)
	local dims = model.card or { w = 2.4, h = 3.2 }
	local slots = M.grid_slots(model.slots, nil)
	local slot = model.area and { n = kit.UIT.O, config = { object = model.area } }
		or { n = kit.UIT.C, config = { align = "cm", minw = slots * dims.w, minh = 0.95 * dims.h } }
	-- An explicit size (the CardArea's dims + the padding each side): a box sized only from its O child rendered no black
	-- container around the cards (9-lobby.png), so the black plate is sized here, not left to the child.
	local pad = 0.14
	local w = model.area and model.area.T and model.area.T.w or slots * dims.w
	local h = model.area and model.area.T and model.area.T.h or 0.95 * dims.h
	return { n = kit.UIT.R, config = { align = "cm", r = 0.1, colour = kit.C.BLACK, emboss = 0.05, id = model.id,
		minw = w + 2 * pad, minh = h + 2 * pad }, nodes = {
		{ n = kit.UIT.R, config = { align = "cm", padding = pad }, nodes = { slot } } } }
end

-- The roster model from the lobby view: the server's names and the server's ready flag, one entry per seat. `present` is false for
-- an empty seat (a face-down card with no popup). The host never readies, so its `ready` is nil (no ready badge). `joker` is the
-- avatar joker the server holds for that seat (lobby_view host_joker / guest_joker); an empty seat has none. PURE.
function M.roster_of(kit, view, names)
	local guest_ready = nil
	if view.guest_present == true then guest_ready = view.guest_ready == true end
	return {
		{ name = view.host_name, host = true, present = true, ready = nil, joker = view.host_joker, mine = view.is_host == true,
			pick = M.seat_pick_line(view.host_deck, view.host_stake, names) },
		{ name = view.guest_present and view.guest_name or "...", host = false, present = view.guest_present == true, ready = guest_ready,
			joker = view.guest_present == true and view.guest_joker or nil, mine = view.guest_present == true and view.role == "guest",
			pick = view.guest_present == true and M.seat_pick_line(view.guest_deck, view.guest_stake, names) or nil },
	}
end

-- The card entries of a lobby that lists its seats (lobby_seats.info rows): one per player, in the server's order; the slots past the
-- last player are empty seats (grid_slots pads them). Same entry shape as the pair's (the shell's lobby_entries): name, present,
-- joker (the seat's avatar joker as the server sent it), mine (your own seat: a click opens the picker), and the hover popup model.
-- The host never readies, so its popup has no ready badge. PURE.
function M.seat_entries(view, names)
	local out = {}
	local info = type(view) == "table" and view.seat_info or nil
	for i, r in ipairs(info and info.rows or {}) do
		local rows = {}
		local pick = M.seat_pick_line(r.deck, r.stake, names)
		if pick then rows[#rows + 1] = pick end
		if r.yours then rows[#rows + 1] = "Click to change your joker" end
		out[i] = { name = r.name, present = true, joker = r.joker, mine = r.yours == true or nil,
			popup = { name = r.name, host = r.host == true, ready = (not r.host) and r.ready == true or nil, stream = r.overlay == true,
				rows = #rows > 0 and rows or nil } }
	end
	return out
end

-- How big the cards of the player row are, as a share of the vanilla card size. A pair's row is full size; a lobby that also lists its
-- players shares the screen with the list, so its cards shrink until the row fits MAX_ROW_W wide and MAX_CARD_H tall. PURE.
M.CARD_ROW = { max_w = 15, max_h = 1.7 }
function M.card_scale(slots, card, with_list)
	if not with_list then return 1 end
	local Z = M.CARD_ROW
	local n = M.grid_slots(slots, nil)
	return math.min(1, Z.max_w / (n * card.w), Z.max_h / card.h)
end

-- What a seat card's hover says it will play: "<deck name> / <stake name>", the names the deck picker shows (M.deck_name / M.stake_name),
-- from the deck and stake keys the SERVER sent for that seat. nil when the server sent neither (a seat's pick held back from this
-- viewer, or an older server). PURE.
function M.seat_pick_line(deck, stake, names)
	local parts = {}
	if type(deck) == "string" and deck ~= "" then parts[#parts + 1] = M.deck_name({ deck = deck }, names) end
	if type(stake) == "string" and stake ~= "" then parts[#parts + 1] = M.stake_name({ stake = stake }, names) end
	if #parts == 0 then return nil end
	return table.concat(parts, " / ")
end

-- The player list of a Battle Royale lobby (lib/lobby_seats.lua info): one row per player in the lobby, IN THE ORDER THE SERVER SENT,
-- on the same BLACK rounded box the card grid sits on, under a "<n> players" head. A row = its place in the list, the name, a Host plate
-- (the host never readies) or a Ready / Not ready plate, and an Away plate while the server says the player is away. Your own row has a
-- gold outline. Columns of 8 rows, a second column from the ninth player. PURE.
M.SEATS = { per_col = 8, row_w = 5.9, row_h = 0.4, index_w = 0.5, name_w = 2.4, mark_w = 1.2, name_scale = 0.38, mark_scale = 0.27, head_scale = 0.36 }

local function seat_mark(kit, label, colour)
	local Z = M.SEATS
	return M.col(kit, { M.text(kit, label, Z.mark_scale, kit.C.WHITE) }, 0.03, { r = 0.08, colour = colour, minw = Z.mark_w, minh = 0.3 })
end

local function seat_slot(kit, node)
	return M.col(kit, { node or { n = kit.UIT.B, config = { w = M.SEATS.mark_w, h = 0.3 } } }, 0.02, { minw = M.SEATS.mark_w + 0.04 })
end

-- One player row. `row` = a lobby_seats.info row.
function M.seat_row(kit, index, row)
	local Z, C = M.SEATS, kit.C
	local cells = { M.col(kit, { M.text(kit, tostring(index), Z.name_scale, C.UI.TEXT_INACTIVE) }, 0.02, { minw = Z.index_w }) }
	cells[#cells + 1] = M.col(kit, { { n = kit.UIT.T, config = { text = row.name, scale = Z.name_scale, maxw = Z.name_w - 0.1,
		colour = row.yours and C.GOLD or C.UI.TEXT_LIGHT, shadow = row.yours or nil } } }, 0.02, { minw = Z.name_w, align = "cl" })
	local status
	if row.host then status = seat_mark(kit, "Host", C.BLUE)
	elseif row.ready then status = seat_mark(kit, "Ready", C.GREEN)
	else status = seat_mark(kit, "Not ready", C.UI.BACKGROUND_INACTIVE) end
	cells[#cells + 1] = seat_slot(kit, status)
	cells[#cells + 1] = seat_slot(kit, row.away and seat_mark(kit, "Away", C.ORANGE) or nil)
	local cfg = { r = 0.08, colour = C.L_BLACK, minw = Z.row_w, minh = Z.row_h }
	if row.yours then cfg.outline, cfg.outline_colour = 1.2, C.GOLD end
	return M.row(kit, cells, 0.03, cfg)
end

function M.seat_list(kit, info)
	local Z, C = M.SEATS, kit.C
	local rows = info.rows or {}
	local total = #rows
	local cols = math.max(1, math.ceil(total / Z.per_col))
	local per = math.max(1, math.ceil(total / cols))
	local columns = {}
	for c = 1, cols do
		local lines = {}
		for i = (c - 1) * per + 1, math.min(total, c * per) do lines[#lines + 1] = M.seat_row(kit, i, rows[i]) end
		columns[c] = M.col(kit, lines, 0.02, { align = "tm" })
	end
	local head = total == 1 and "1 player" or (tostring(total) .. " players")
	return { n = kit.UIT.R, config = { align = "cm", r = 0.1, colour = C.BLACK, emboss = 0.05, padding = 0.14 }, nodes = {
		M.row(kit, { M.text(kit, head, Z.head_scale, C.UI.TEXT_LIGHT) }, 0.04),
		M.row(kit, columns, 0.06, { align = "tm" }) } }
end

-- BMP's chip art + plate colours (ui/main_menu/_mode_chips.lua): chip row in assets/{1x,2x}/game_mode_chips.png (34 px cells), colour hex.
M.MODE_CHIP_ROW = { expanded = 0, balanced = 1, vanilla = 2, mlba = 3, smallworld = 4, nemesis = 5 }
-- royale: BMP 1.0.9 ui/main_menu/_mode_chips.lua PVP.MODE_COLOUR.royale. The mod's chip atlas has no royale art (BMP's royale row is in
-- its newer atlas), so M.MODE_CHIP_ROW has no royale row and that plate is drawn without a chip.
M.MODE_COLOUR = { expanded = "B95C96", balanced = "B95B08", vanilla = "439A4F", mlba = "4B71E4", smallworld = "45967F", nemesis = "B52D2D",
	royale = "4E3381" }

-- Which BMP style a ruleset key wears (nil = a plain grey plate, like BMP's ruleset with no art). PURE.
function M.chip_style(ruleset_key)
	local k = tostring(ruleset_key or ""):lower()
	if k:find("expanded", 1, true) then return "expanded" end
	if k:find("balanced", 1, true) then return "balanced" end
	if k:find("major", 1, true) or k:find("mlba", 1, true) then return "mlba" end
	if k:find("small", 1, true) then return "smallworld" end
	if k:find("vanilla", 1, true) or k:find("055", 1, true) or k:find("standard", 1, true) then return "vanilla" end
	return nil
end

-- One part of the mode banner (BMP mode_banner.lua part_node): the chip (0.8) beside a caption (0.3) over the name (0.5), on a plate
-- tinted from the style colour (mix with black 0.3, outline 1.2, minw 3, padding 0.08).
-- `tip` (optional) = the plate's hover tooltip as a list of lines (BMP's on_demand_tooltip = { text = lines }).
M.CHIP_SIZE = 0.8 -- the chip's width and height beside a plate's caption and name
local function banner_part(kit, caption, name, style, id, tip, minw)
	local hex = style and M.MODE_COLOUR[style]
	local colour = hex and kit.hex and kit.hex(hex) or kit.C.UI.TEXT_INACTIVE
	local mix = kit.mix and kit.mix(colour, kit.C.BLACK, 0.3) or colour
	local nodes = {}
	local row = style and M.MODE_CHIP_ROW[style]
	local chip = row and kit.chip and kit.chip(row, M.CHIP_SIZE) or nil
	if chip then nodes[#nodes + 1] = { n = kit.UIT.C, config = { align = "cm" }, nodes = { { n = kit.UIT.O, config = { object = chip } } } } end
	nodes[#nodes + 1] = M.col(kit, {
		M.row(kit, { M.text(kit, caption, 0.3, kit.C.UI.TEXT_LIGHT) }, 0),
		M.row(kit, { { n = kit.UIT.T, config = { text = name, scale = 0.5, colour = kit.C.UI.TEXT_LIGHT, shadow = true } } }, 0),
	}, 0.05)
	-- a mode with a colour but no chip row (royale) keeps the height of the plates that carry the 0.8 chip, so the banner row stays level
	local minh = (style and not row) and (M.CHIP_SIZE + 2 * 0.08) or nil
	return { n = kit.UIT.C, config = { id = id, align = "cm", padding = 0.08, r = 0.1, minw = minw or 3, minh = minh, colour = mix, outline = 1.2, outline_colour = colour,
		on_demand_tooltip = tip and { text = tip } or nil }, nodes = nodes }
end

-- The Game Mode plate's hover text: BMP's k_pvp_gamemode_nemesis_desc, first sentence only (its second names the 3+ player rotation,
-- which a 1v1 lobby never has).
M.MODE_TIP = { "Head to head." }

-- The Game Mode plate by the server's mode word (LobbyState.mode, the same words MatchStart.mode uses): the name BMP gives the mode
-- (localization/en-us.lua k_pvp_gamemode_nemesis / k_pvp_gamemode_royale), the style that picks its colour and chip, and its hover text
-- (k_pvp_gamemode_royale_desc). "solo" has no row: BMP has no solo mode word and the host alone just starts practice.
M.GAME_MODES = {
	pair = { name = "PvP", style = "nemesis", tip = M.MODE_TIP },
	royale = { name = "Battle Royale", style = "royale", tip = { "Free for all; the lowest scores lose a life." } },
}

-- Who loses a life when a Battle Royale PvP blind ends, by the server's word (LobbyState.royaleLosers): the plate's name and its hover text.
M.ROYALE_LOSERS = {
	half = { name = "Bottom half", tip = { "The lower half of the scores,", "rounded up, lose a life." } },
	allButFirst = { name = "All but 1st", tip = { "Everyone but the top score", "loses a life." } },
}
-- The "Who loses a life" row a lobby view shows, or nil for no plate: only a Battle Royale lobby whose server named the choice. PURE.
function M.royale_losers_part(view)
	if M.game_mode_word(view) ~= "royale" then return nil end
	return M.ROYALE_LOSERS[view.royale_losers]
end

-- The server's game mode word for a lobby view, the one place the mod reads it: a lobby with no player list is a Nemesis lobby ("pair",
-- the server sends Nemesis lobbies without one); a lobby that lists players is whatever mode word the server put on it, nil when it
-- named none (an older server). PURE.
function M.game_mode_word(view)
	view = type(view) == "table" and view or {}
	if view.seat_info == nil then return "pair" end
	if type(view.mode) ~= "string" then return nil end
	return view.mode
end

-- The Game Mode plate a lobby view shows, as one row of M.GAME_MODES, or nil for no plate: the row of M.game_mode_word. "solo", a word
-- this table does not know, or no word at all shows no plate. PURE.
M.PRACTICE_MODE = { name = "Practice", style = "nemesis", tip = { "Play alone against the server." } }
function M.game_mode_part(view)
	if type(view) == "table" and view.practice == true then return M.PRACTICE_MODE end -- the server's lobbyState.practice
	local word = M.game_mode_word(view)
	return word and M.GAME_MODES[word] or nil
end

-- The mode banner row (BMP: Game Mode then Ruleset, each a chip plate). The Game Mode plate follows M.game_mode_part; the host has a
-- `<` and a `>` beside it, each one asking the server for the other mode (one setGameMode, lib/hooks/match_lobby.lua); the plate only
-- changes when the server's next lobbyState says so. The ruleset's own key picks the chip; its name is the server's label. The host's
-- ruleset plate has a `<` and a `>` beside it when the server offers more than one ruleset (model.ruleset_cycle). A guest reads both
-- plates as they are.
local function banner_arrow(kit, id, label, button)
	return M.button(kit, { id = id, label = { label }, button = button, colour = kit.C.RED, minw = 0.5, minh = 0.7, scale = 0.5 })
end
function M.lobby_banner(kit, model)
	local view = model.view or {}
	local settings = view.settings or {}
	local ruleset = banner_part(kit, "Ruleset", model.state.lob_ruleset, M.chip_style(settings.ruleset))
	local parts = {}
	local mode = M.game_mode_part(view)
	if mode then
		local plate = banner_part(kit, "Game Mode", mode.name, mode.style, nil, mode.tip)
		if view.is_host == true and view.practice ~= true then -- a practice lobby's mode is fixed: no arrows
			parts[#parts + 1] = banner_arrow(kit, "slatro_mode_prev", "<", "slatro_lobby_mode_prev")
			parts[#parts + 1] = plate
			parts[#parts + 1] = banner_arrow(kit, "slatro_mode_next", ">", "slatro_lobby_mode_next")
		else
			parts[#parts + 1] = plate
		end
	end
	local losers = M.royale_losers_part(view)
	if losers then
		local plate = banner_part(kit, "Who loses a life", losers.name, mode and mode.style, nil, losers.tip, 2.6)
		if view.is_host == true then
			parts[#parts + 1] = banner_arrow(kit, "slatro_losers_prev", "<", "slatro_lobby_losers")
			parts[#parts + 1] = plate
			parts[#parts + 1] = banner_arrow(kit, "slatro_losers_next", ">", "slatro_lobby_losers")
		else
			parts[#parts + 1] = plate
		end
	end
	if model.ruleset_cycle then
		parts[#parts + 1] = banner_arrow(kit, "slatro_ruleset_prev", "<", "slatro_lobby_ruleset_prev")
		parts[#parts + 1] = ruleset
		parts[#parts + 1] = banner_arrow(kit, "slatro_ruleset_next", ">", "slatro_lobby_ruleset")
	else
		parts[#parts + 1] = ruleset
	end
	return M.row(kit, parts, 0.1)
end

-- The LOBBY page: the roster of cards, the mode banner, then the controls bar.
--   host  bar: START GAME (live only while the server says the guest is ready), deck + stake box, code, LEAVE LOBBY
--   guest bar: READY / UNREADY (the label follows the server's ready flag), deck + stake box (read-only), code, LEAVE LOBBY
-- model = { state, view (messages.lobby_view), roster (M.roster_of), card = { w, h }, host }. Every value comes from the
-- latest lobbyState view; nothing here asks a native table.
-- The roster + banner half of the lobby page: its own UIBox on the title screen (BMP keeps its card grid apart from the bar), because
-- stacked in one box with the bar it is taller than the strip the title menu is anchored in and the bar falls off the screen.
function M.lobby_top(kit, model)
	local info = model.view and model.view.seat_info
	local rows = {}
	-- the player cards come first in every lobby; a lobby that lists its players puts the list under them
	if model.area or not info then
		local grid = M.lobby_grid(kit, { area = model.area, card = model.card, slots = model.slots })
		local first = { grid }
		-- the lobby's deck card stands to the right of the roster plate; an equal blank column on the left keeps the plate centred
		-- (a row's children are columns: the plate, itself a row, goes inside one)
		if model.deck_area then
			first[1] = { n = kit.UIT.C, config = { align = "cm" }, nodes = { grid } }
			local dw = model.deck_area.T and model.deck_area.T.w or (model.card and model.card.w) or 2.4
			local gap = 0.2
			table.insert(first, 1, { n = kit.UIT.C, config = { align = "cm", minw = dw + gap } })
			first[#first + 1] = { n = kit.UIT.C, config = { align = "cm", padding = gap / 2, minw = dw + gap, id = "slatro_lobby_deck" }, nodes = {
				{ n = kit.UIT.O, config = { object = model.deck_area } } } }
		end
		rows[#rows + 1] = M.row(kit, first, 0.1)
	end
	if info then rows[#rows + 1] = M.row(kit, { M.seat_list(kit, info) }, 0.1) end
	rows[#rows + 1] = M.lobby_banner(kit, model)
	return { n = kit.UIT.ROOT, config = { align = "cm", colour = kit.C.CLEAR }, nodes = {
		{ n = kit.UIT.C, config = { align = "cm" }, nodes = rows },
	} }
end

-- The stream overlay rows of the mod settings tab, under the switch (model = { lines, link = { enabled, reason }, state }): the consent
-- wording in small text, then COPY MY OVERLAY LINK (live-labelled) when a link exists, else a grey plate with the short reason.
M.OVERLAY = { copy_w = 3.6, h = 0.6, copy_scale = 0.38, wording_scale = 0.3, reason_scale = 0.3 }
function M.overlay_settings(kit, model)
	local Z = M.OVERLAY
	local rows = {}
	for _, l in ipairs(model.lines or {}) do rows[#rows + 1] = M.row(kit, { M.text(kit, l, Z.wording_scale, kit.C.UI.TEXT_LIGHT) }, 0) end
	local link = model.link or {}
	if link.enabled then
		rows[#rows + 1] = M.row(kit, { live_button(kit, { id = "slatro_overlay_copy", state = model.state, key = "overlay_copy_label", button = "slatro_overlay_copy",
			func = "slatro_overlay_tint", colour = kit.C.PURPLE, minw = Z.copy_w, scale = Z.copy_scale }) }, 0.05)
	else
		rows[#rows + 1] = M.row(kit, { { n = kit.UIT.C, config = { align = "cm", id = "slatro_overlay_copy_off", r = 0.1, minw = Z.copy_w, minh = Z.h,
			colour = kit.C.UI.BACKGROUND_INACTIVE }, nodes = { M.text(kit, model.copy_label or "COPY MY OVERLAY LINK", Z.copy_scale, kit.C.UI.TEXT_INACTIVE) } } }, 0.05)
		if link.reason then rows[#rows + 1] = M.row(kit, { M.text(kit, link.reason, Z.reason_scale, kit.C.UI.TEXT_INACTIVE) }, 0) end
	end
	return rows
end

-- The opponent marker of the lobby (model.opp_line, only while the server says they are on a stream): one small plain line above the bar.
local function opp_marker(kit, model)
	if not model.opp_line then return nil end
	return M.row(kit, { M.text(kit, model.opp_line, 0.3, kit.C.ORANGE) }, 0.02)
end

function M.lobby_page(kit, model)
	local view = model.view
	local items = {}
	if model.host then
		if view.can_start == true then -- the server's start rule (lobbyState.canStart), never a local seat or ready count
			items[#items + 1] = bar_button(kit, { id = "slatro_start_button", label = { "START", "GAME" }, button = "slatro_lobby_start",
				colour = kit.C.BLUE, size = "big" })
		else
			items[#items + 1] = M.inactive_button(kit, { id = "slatro_start_button", label = { "START", "GAME" }, size = "big" })
		end
	else
		items[#items + 1] = bar_button(kit, { id = "slatro_ready_button", button = "slatro_lobby_ready", size = "big",
			label = { view.guest_ready and "UNREADY" or "READY" }, colour = view.guest_ready and kit.C.ORANGE or kit.C.GREEN })
	end
	items[#items + 1] = M.deck_box(kit, model, model.deck_live == true, true, view.settings and view.settings.draft == true)
	if view.practice ~= true then -- a practice lobby has no code to share (the server's lobbyState.practice)
		items[#items + 1] = caption_panel(kit, "LOBBY CODE", {
			live_button(kit, { id = "slatro_view_code_button", state = model.state, key = "code_label", button = "slatro_lobby_view_code",
				func = "slatro_code_tint", colour = kit.C.GREEN }),
			live_button(kit, { id = "slatro_copy_code_button", state = model.state, key = "copy_label", button = "slatro_lobby_copy_code",
				func = "slatro_code_tint", colour = kit.C.PURPLE }),
		})
	end
	items[#items + 1] = bar_button(kit, { id = "slatro_leave_lobby_button", label = { "LEAVE", "LOBBY" }, button = "slatro_lobby_leave",
		colour = kit.C.RED, size = "big" })
	local rows = {}
	if not model.split then
		rows[#rows + 1] = M.row(kit, { M.lobby_grid(kit, { area = model.area, card = model.card, slots = model.slots }) }, 0.1)
		rows[#rows + 1] = M.lobby_banner(kit, model)
	end
	rows[#rows + 1] = status_line(kit, model)
	rows[#rows + 1] = opp_marker(kit, model) -- nil (no row) unless the opponent is on a stream
	rows[#rows + 1] = bar(kit, items)
	return page_root(kit, rows)
end

-- VIEW CODE / COPY CODE labels. `now` and `copied_at` are seconds on one clock; COPIED shows for 1.5 s. PURE.
M.COPIED_S = 1.5
function M.code_labels(code, shown, now, copied_at)
	local copied = copied_at ~= nil and now - copied_at < M.COPIED_S and now >= copied_at
	return shown and tostring(code) or "VIEW CODE", copied and "COPIED!" or "COPY CODE", copied
end

-- The two code buttons' colours (BMP code.lua:1-33): the pressed state is G.C.ETERNAL (VIEW CODE while the code shows, COPY CODE while it
-- says COPIED!), otherwise GREEN / PURPLE. Returns view_colour, copy_colour. PURE.
function M.code_colours(C, shown, copied)
	return shown and C.ETERNAL or C.GREEN, copied and C.ETERNAL or C.PURPLE
end

-- The JOIN BY CODE overlay body (BMP pvp_main_menu.lua:251-275): "LOBBY CODE" 0.5, the field (w 4, h 0.6) and a GREEN JOIN LOBBY button
-- (minw 2, minh 0.6, scale 0.45). The field keeps room for our 8-character codes (BMP's are 6).
function M.join_content(kit, model)
	local cb = model.callbacks or {}
	return {
		M.row(kit, {
			M.row(kit, { { n = kit.UIT.T, config = { text = "LOBBY CODE", scale = 0.5, colour = kit.C.UI.TEXT_LIGHT, shadow = true } } }, 0.05),
			M.row(kit, { kit.input({ id = M.IDS.lobby, ref_table = model.state, ref_value = "join_code", prompt_text = "LOBBY CODE",
				max_length = 8, all_caps = true, callback = cb.lobby_code, w = 4, h = 0.6 }) }, 0.1),
			M.row(kit, { M.button(kit, { id = "slatro_join_button", label = { "JOIN LOBBY" }, button = "slatro_lobby_join", colour = kit.C.GREEN,
				minw = 2, minh = 0.6, scale = 0.45 }) }, 0.1),
			status_line(kit, model),
		}, 0.2, { r = 0.1 }),
	}
end

-- The Lobby Info overlay body (BMP lobby_info_overlay.lua:27-90): "Lobby Info" 0.5 over the player grid, in a minw 10 clear box.
-- model = { area, card } as lobby_grid. The popups (lives, skips, best score) are the cards' own hover, set by ui_competitive.
function M.lobby_info_content(kit, model)
	return {
		{ n = kit.UIT.R, config = { align = "cm", minw = 10, padding = 0.2, r = 0.1, colour = kit.C.CLEAR }, nodes = {
			M.row(kit, { { n = kit.UIT.T, config = { text = "Lobby Info", scale = 0.5, colour = kit.C.UI.TEXT_LIGHT, shadow = true } } }, 0.1),
			M.row(kit, { M.lobby_grid(kit, { area = model.area, card = model.card }) }, 0.1),
		} },
	}
end

-- What a Lobby Info hover shows for one player, from match_hud.info_rows ({ name, "Lives: 3", "Skips: 1", "Best PvP Score: x" }): the
-- name is the popup's title, the rest are its stat rows. Pure.
function M.info_popup(mh, p)
	local rows = mh.info_rows(p)
	local stats = {}
	for i = 2, #rows do stats[#stats + 1] = rows[i] end
	return { name = rows[1], rows = stats }
end

-- Returns the overlay CONTENT list (what create_UIBox_generic_options wraps).
function M.competitive_content(kit, model)
	local content = {
		M.title(kit, "SERVERLATRO", "competitive mode"),
		M.status_pill(kit, model.state, "status", "slatro_status_tint"),
	}
	local tabs_ok = false
	-- which tab opens: model.tab (a label) when given, else PLAY once connected and ACCOUNT before
	local function chosen(label, default)
		if model.tab then return model.tab == label end
		return default
	end
	if kit.tabs then
		local ok, node = pcall(kit.tabs, {
			tabs = {
				{ label = "PRACTICE", chosen = chosen("PRACTICE", model.connected == true), tab_definition_function = function() return M.play_tab(kit, model) end },
				{ label = "ACCOUNT", chosen = chosen("ACCOUNT", model.connected ~= true), tab_definition_function = function() return M.account_tab(kit, model) end },
			},
			snap_to_nav = true, colour = kit.C.BOOSTER, tab_h = M.TAB_H, tab_w = M.PANEL_W, tab_alignment = "tm",
			text_scale = 0.4, scale = 0.8,
		})
		if ok and node then content[#content + 1] = node; tabs_ok = true end
	end
	if not tabs_ok then -- no create_tabs (or it failed): both screens stacked
		content[#content + 1] = M.account_tab(kit, model)
		content[#content + 1] = M.play_tab(kit, model)
	end
	return content
end

-- ---------------------------------------------------------------------------------------------------
-- deck draft overlay, laid out as BMP's DECK BAN screen (BMP API api/ban_pick.lua:495-610): the title, the turn line, "Bans left /
-- Decks left", "Time left", ONE row of the pool's tiles where they were dealt (a banned tile stays in place, dimmed, marked BANNED),
-- "Selected: n/k" and the Confirm Ban / Confirm Pick and Random buttons. A click only SELECTS a tile; Confirm sends the intents.
-- model = { draft, names, now }. draft.selected is the player's pending choice (pool indices): a UI choice, never server truth.
-- ---------------------------------------------------------------------------------------------------
local function combo_at(draft, idx)
	for _, c in ipairs(draft.pool or {}) do
		if c.index == idx then return c end
	end
	return nil
end

M.DRAFT_TITLE = "DECK BAN" -- k_banpick_title (BMP localization/en-us.lua:397)

-- How many tiles the turn needs: the ban block still owed, or the one pick. Pure.
function M.draft_limit(draft)
	if draft.phase == "PICK" then return 1 end
	return math.max(1, tonumber(draft.bansLeftThisTurn) or 1)
end

local function listed(list, idx)
	for _, v in ipairs(list or {}) do if v == idx then return true end end
	return false
end

-- The selection after a click on `idx` (pure): a selected tile is deselected, an open one added; past the limit the oldest
-- choice drops out (a limit of 1 therefore swaps). A banned tile never joins.
function M.draft_toggle(draft, idx)
	local out = {}
	local had = listed(draft.selected, idx)
	for _, v in ipairs(draft.selected or {}) do
		if v ~= idx then out[#out + 1] = v end
	end
	if had or not listed(draft.remaining, idx) then return out end
	out[#out + 1] = idx
	while #out > M.draft_limit(draft) do table.remove(out, 1) end
	return out
end

-- The selection Random makes: `limit` distinct open tiles, drawn with `rand(n)` -> 1..n (injected). Pure.
function M.draft_random(draft, rand)
	local open = {}
	for _, idx in ipairs(draft.remaining or {}) do open[#open + 1] = idx end
	local out = {}
	for _ = 1, math.min(M.draft_limit(draft), #open) do
		out[#out + 1] = table.remove(open, rand(#open))
	end
	table.sort(out)
	return out
end

-- "0:30" from whole seconds (BMP's clock reads m:ss). Pure.
function M.draft_clock_text(secs)
	secs = math.max(0, math.floor(tonumber(secs) or 0))
	return string.format("%d:%02d", math.floor(secs / 60), secs % 60)
end

-- Whole seconds left on the turn's clock at `now` (the deadline is the receipt time plus the server's turnSeconds); nil = no clock.
function M.draft_seconds_left(draft, now)
	if not (draft.deadline and now) then return nil end
	return math.max(0, math.ceil(draft.deadline - now))
end

local function count_text(draft)
	return tostring(#(draft.selected or {})) .. "/" .. tostring(M.draft_limit(draft))
end

-- The native tile row (lib/ui/draft.lua) as a node, or nil when the game's card classes are not up (specs, boot): the buttons stay then.
-- The draft module is loaded on first use, never at load time.
local draft_lib
local function draft_tiles_lib()
	if draft_lib then return draft_lib end
	local sm = rawget(_G, "SMODS")
	if type(sm) == "table" and sm.load_file then draft_lib = assert(sm.load_file("lib/ui/draft.lua", "serverlatro"))()
	elseif rawget(_G, "Card") then draft_lib = assert(loadfile("lib/ui/draft.lua"))() end
	return draft_lib
end

M.draft_lib = draft_tiles_lib -- the one loaded instance (the screenshot demo reads its tiles)

function M.draft_native_row(kit, draft, names)
	local lib = draft_tiles_lib()
	local env = lib and lib.env_from_globals()
	if not env then return nil end
	local specs = lib.tile_specs(draft, function(c) return M.deck_name(c, names) end, function(c) return M.stake_name(c, names) end)
	local ok, cell = pcall(lib.row, env, specs)
	if not (ok and cell) then return nil end
	local black = kit.C.BLACK
	local shade = type(black) == "table" and { black[1], black[2], black[3], 0.1 } or kit.C.BLACK -- BMP's dark panel behind the tiles
	return M.row(kit, { { n = kit.UIT.C, config = { align = "cm", padding = 0.2, r = 0.25, colour = shade }, nodes = { cell } } }, 0.1)
end

-- What the draft screen's changing nodes read, from the server's draft model. Filled IN PLACE: the screen on show binds its texts, its
-- status tint and its buttons to this one table (ref_table), so a ban or a pick changes what they say without opening the screen again.
-- live = { status, kind, detail, count, confirm_label, ready, turn, clock = { text }, selected_label }. Pure.
function M.draft_apply(live, draft, now)
	local picking = draft.phase == "PICK"
	local left = #(draft.remaining or {})
	live.status, live.kind = M.draft_status(draft)
	live.detail = picking and ("Decks left: " .. left) or ("Bans left: " .. M.draft_limit(draft) .. "   Decks left: " .. left)
	live.count = count_text(draft)
	live.confirm_label = picking and "Confirm Pick" or "Confirm Ban"
	live.turn = draft.yourTurn == true
	live.ready = live.turn and #(draft.selected or {}) == M.draft_limit(draft)
	live.secs = M.draft_seconds_left(draft, now)
	live.clock = live.clock or {}
	if live.secs then live.clock.text = M.draft_clock_text(live.secs) end
	return live
end

-- A row of the draft screen that shows only on your turn: a func (slatro_draft_turn) hides it and its children otherwise, so the
-- screen keeps one shape from one turn to the next.
local function turn_row(kit, live, nodes, padding)
	return M.row(kit, nodes, padding, { ref_table = live, func = "slatro_draft_turn" })
end

function M.draft_content(kit, model)
	local draft = model.draft
	local live = M.draft_apply(model.live or {}, draft, model.now)
	draft.clock = live.clock
	local content = {
		M.title(kit, M.DRAFT_TITLE, draft.game and ("game " .. tostring(draft.game)) or nil),
		M.row(kit, { { n = kit.UIT.C,
			config = { align = "cm", padding = 0.1, r = 0.1, minw = M.PANEL_W - 0.4, minh = 0.5, colour = M.status_tint(kit.C, live.kind),
				ref_table = live, func = "slatro_draft_tint" },
			nodes = { M.bound(kit, live, "status", M.SIZES.heading, kit.C.WHITE) } } }, 0.06),
		M.row(kit, { M.bound(kit, live, "detail", M.SIZES.body) }, 0.03),
	}
	if live.secs then
		content[#content + 1] = M.row(kit, { M.text(kit, "Time left: ", M.SIZES.body),
			{ n = kit.UIT.T, config = { ref_table = live.clock, ref_value = "text", scale = M.SIZES.body, colour = kit.C.UI.TEXT_LIGHT } } },
			0.03, { func = "slatro_draft_clock" })
	end
	-- one row, every tile where it was dealt: native deck cards when the game's card classes are up, else buttons
	local native = M.draft_native_row(kit, draft, model.names)
	if native then
		content[#content + 1] = native
	else
		local picking = draft.phase == "PICK"
		local tiles = {}
		for _, c in ipairs(draft.pool or {}) do
			local idx = c.index
			local lines = M.combo_lines(c, model.names)
			local banned = listed(draft.banned, idx)
			local selected = listed(draft.selected, idx)
			local colour = kit.C.BLUE
			if banned then
				colour = kit.C.UI.BACKGROUND_INACTIVE
				lines = { lines[1], "BANNED" } -- k_banpick_banned
			elseif selected then
				colour = picking and kit.C.GREEN or kit.C.RED
				lines = { lines[1], lines[2], "Selected" } -- k_banpick_selected_tag
			end
			tiles[#tiles + 1] = kit.button({
				id = tostring(idx), label = lines,
				button = (draft.yourTurn and not banned) and "slatro_draft_tile" or nil,
				colour = colour, minw = 1.5, minh = 1.1, scale = 0.2, col = true,
			})
		end
		content[#content + 1] = M.row(kit, tiles, 0.04)
	end
	content[#content + 1] = turn_row(kit, live, { M.text(kit, "Selected: ", 0.35), M.bound(kit, live, "count", 0.35) }, 0.03)
	-- Confirm: its press is armed at build (the engine only arms a click for a node that HAS a button then); slatro_draft_confirm_state
	-- takes it away until the selection is full. The label is bound, so Confirm Ban becomes Confirm Pick without a rebuild.
	content[#content + 1] = turn_row(kit, live, {
		{ n = kit.UIT.C, config = { id = "confirm", align = "cm", minw = 3.2, minh = 0.7, r = 0.1, padding = 0.08, shadow = true, hover = true,
			colour = live.ready and kit.C.GREEN or kit.C.UI.BACKGROUND_INACTIVE, button = "slatro_draft_confirm", ref_table = live,
			func = "slatro_draft_confirm_state" },
			nodes = { M.bound(kit, live, "confirm_label", 0.42, kit.C.UI.TEXT_LIGHT) } },
		{ n = kit.UIT.C, config = { minw = 0.25 } },
		kit.button({ id = "random", label = { "Random" }, button = "slatro_draft_random", colour = kit.C.ORANGE,
			minw = 1.6, minh = 0.7, scale = 0.42, col = true }),
	}, 0.06)
	return content
end

-- ---------------------------------------------------------------------------------------------------
-- choose-first and match-end overlays
-- ---------------------------------------------------------------------------------------------------
function M.choose_first_content(kit)
	return {
		M.title(kit, "YOU LOST THE LAST GAME"),
		M.row(kit, { M.text(kit, "choose who bans first this game", M.SIZES.body) }, 0.06),
		M.panel(kit, {
			M.row(kit, { M.button(kit, { label = { "I BAN FIRST" }, button = "slatro_first_me", colour = kit.C.BLUE }) }, 0.05),
			M.row(kit, { M.button(kit, { label = { "OPPONENT BANS FIRST" }, button = "slatro_first_opp", colour = kit.C.ORANGE }) }, 0.05),
		}, { minw = 5.4 }),
	}
end

-- Greedy word wrap to lines of at most `width` characters (a longer single word keeps its own line). Pure.
function M.wrap_words(text, width)
	local lines, cur = {}, ""
	for word in tostring(text):gmatch("%S+") do
		if cur ~= "" and #cur + 1 + #word > width then lines[#lines + 1] = cur; cur = word
		else cur = (cur == "") and word or (cur .. " " .. word) end
	end
	if cur ~= "" then lines[#lines + 1] = cur end
	return lines
end

-- The cancel notice body: the English reason, wrapped to lines by the caller. The OK button is the frame's own back
-- button (back_label "OK", back_func slatro_notice_ok), so Esc and the controller B button dismiss it too.
function M.notice_content(kit, lines)
	local rows = { M.row(kit, { M.text(kit, "MATCH CANCELLED", 0.8, kit.C.RED) }, 0.06) }
	for _, l in ipairs(lines) do rows[#rows + 1] = M.row(kit, { M.text(kit, l, M.SIZES.heading) }, 0.03) end
	return rows
end

return M
