-- Competitive menu part: deck draft tile names and the title-screen pages.
--
-- Technical notes:
-- Part of lib/ui_competitive.lua: the draft-tile names, and the title-screen pages (pre-lobby
-- bar, lobby page, roster, logo offset, restore_title). Called from lib/hooks/match.lua, lib/sync.lua and the lobby part. Never answers a
-- lobby question from a native table: the page follows M.state and the server's lobby view.
return function(M, W)
local load_lib, messages_of, menus, kit, open_overlay = W.load_lib, W.messages_of, W.menus, W.kit, W.open_overlay
-- Display names for the draft tiles when the server's pool entry lacks one: the generated decks / stakes.
local names_index, names_for
function M.names()
	local gen = M.ctrl and M.ctrl.content and M.ctrl.content.raw() or nil -- the content store's table in force
	if names_index == nil or names_for ~= gen then
		names_for = gen
		names_index = menus().name_index(gen)
	end
	return names_index
end

-- ---------------------------------------------------------------------------------------------------
-- The title-screen pages. PVP on the main menu swaps the title's bottom menu (G.MAIN_MENU_UI) for the pre-lobby bar, as BMP does:
-- no overlay window. Create / join turns it into the lobby page (roster, banner, controls). The vanilla menu comes back through
-- set_main_menu_UI (leave / back); a run that starts removes G.MAIN_MENU_UI itself. M.page remembers the UIBox we made, so "our page
-- is up" is identity (G.MAIN_MENU_UI == M.page.ref), never a guess from state.
-- THE ROSTER'S LIFETIME IS THE LOBBY'S: the roster box (M.page.top) is on screen while the server says this seat is in a lobby and
-- goes when the lobby view goes (set_lobby_view(nil): left, expired, match started) or the page is rebuilt / left. The native menu
-- pointer never removes it: page_is only answers "is our bar the one up", and a native swap of the bar under a live lobby is
-- repaired by M.page_tick (the page is shown again from the lobby view).
-- ---------------------------------------------------------------------------------------------------
M.page = nil -- { kind = "prelobby"|"lobby", ref = <the UIBox>, sig = <what the lobby page showed>, top = <the roster box> }

function M.page_is(kind)
	local p = M.page
	return p ~= nil and G.MAIN_MENU_UI ~= nil and G.MAIN_MENU_UI == p.ref and (kind == nil or p.kind == kind)
end

-- One line in the mod's log (ctrl.log = the mod's info logger); line breaks flattened so a traceback stays one line.
local function info(s)
	if M.ctrl and M.ctrl.log then pcall(M.ctrl.log, (tostring(s):gsub("[\r\n]+%s*", " | "))) end
end

local function in_lobby() return M.state.lobby_kind ~= "none" and type(M.state.lobby_view) == "table" end

-- Frame tick (and the first step of every lobby refresh) of the lobby page. No lobby any more: the roster goes, whatever the
-- native menu is doing. Still in the lobby and the title put its own bar up over ours (vanilla's delayed set_main_menu_UI after
-- Game:main_menu, which never removes the box it replaces): our old bar is removed and the page is shown again from the lobby view.
-- No bar at all (the menu is being torn down) is left alone: nothing to repair onto.
function M.page_tick()
	local p = M.page
	if not p or p.kind ~= "lobby" then return end
	if not in_lobby() then
		if p.top then pcall(function() p.top:remove() end); p.top = nil end
		return
	end
	if G.MAIN_MENU_UI ~= nil and G.MAIN_MENU_UI ~= p.ref then
		pcall(function() p.ref:remove() end)
		info("lobby page: the title menu replaced the lobby bar; lobby page shown again")
		M.show_page("lobby", false)
	end
end

-- The seconds clock the COPIED flash runs on.
function M.now()
	local lv = rawget(_G, "love")
	if lv and lv.timer and lv.timer.getTime then return lv.timer.getTime() end
	return os.clock()
end

-- The logo rides up off screen on the lobby page (BMP MPAPI.set_logo_offset): y from the logo's own resting place.
local function set_logo_offset(y)
	for _, name in ipairs({ "title_top", "SPLASH_LOGO" }) do
		local o = G[name]
		if type(o) == "table" and o.T then
			o._slatro_base_y = o._slatro_base_y or o.T.y
			o.T.y = o._slatro_base_y + y
		end
	end
end

-- The player grid's native card area (BMP lobby_card_grid): one slot per seat of the lobby (`slots`, the server's seat count; without
-- it one per entry, menus.grid_slots) in one title-type, non-interactive CardArea, each seat a face-up card of the seat's avatar joker
-- and every empty slot a face-up The Soul card (EMPTY_SEAT_CENTER). `entries` = { { name, present, joker, popup }, ... }
-- (popup = the player_popup model shown on hover; nil = no popup). Hovering a card sets its h_popup to the pure popup tree
-- (menus.player_popup) on the card INSTANCE (no wrap of Card:hover): vanilla's own hover path then draws it.
-- EACH CARD IS BUILT ON ITS OWN: a card that throws leaves its slot empty, is logged with its traceback ("lobby card build failed"),
-- and every other card stays. nil only when the native constructors are missing or the area itself cannot be made (logged too): the
-- page then shows the black box without cards.

-- A title-area card stays draggable but only inside its own area: CardArea:set_ranks (run on every emplace) sets drag.can = true on a
-- title-area card whatever it was built with (cardarea.lua:213-226), so a drag could carry the card over the lobby panel and its buttons.
-- The instance's drag is vanilla's, then the card's position is pulled back into the area's box (menus.clamp_into). The area is read at
-- drag time, so it is the box the card is in.
-- CLASS: a drag flag set before emplace was reset by the area's own ranking; the limit is now part of the drag, not a flag.
function M.keep_in_area(card, area)
	local Moveable = rawget(_G, "Moveable")
	card.drag = function(self, offset)
		if Moveable and Moveable.drag then Moveable.drag(self, offset) end
		local box = area and area.T
		if not (box and self.T) then return end
		local t = self.T
		t.x, t.y = menus().clamp_into(t.x, t.y, t.w, t.h, box, 0.1)
	end
end

-- A lobby card the player may carry anywhere on the screen: vanilla's drag, then the position is held inside the screen box
-- (menus.clamp_into, margin 0) so a card is never lost off-screen. CardArea:align_cards puts a title-area card that is not being
-- dragged back into its slot, so a released card returns to its own place and never keeps covering a button. The avatar picker keeps
-- keep_in_area (its own box).
-- CLASS: the lobby clamped a card to a box the player could not see; the limit is now the screen, one helper.
function M.screen_box()
	local g = rawget(_G, "G") or {}
	if g.TILE_W and g.TILE_H then return { x = 0, y = 0, w = g.TILE_W, h = g.TILE_H } end
	local r = g.ROOM and g.ROOM.T
	return r and { x = r.x or 0, y = r.y or 0, w = r.w, h = r.h } or nil
end
function M.keep_on_screen(card)
	local Moveable = rawget(_G, "Moveable")
	card.drag = function(self, offset)
		if Moveable and Moveable.drag then Moveable.drag(self, offset) end
		local box = M.screen_box()
		if not (box and self.T) then return end
		local t = self.T
		t.x, t.y = menus().clamp_into(t.x, t.y, t.w, t.h, box, 0)
	end
end

-- The card an empty seat shows, face up: The Soul (a fixed UI choice like the j_joker default). bypass_discovery_center makes the card
-- draw its animated soul layer (card.lua: G.shared_soul) with no extra work.
M.EMPTY_SEAT_CENTER = "c_soul"

-- One roster card for `e` (nil / not present = an empty slot's The Soul card), not yet in the area. Cards are the size of the area's
-- slots (area.card_w, and the area's height is 0.95 of a card's), so a scaled area gets scaled cards.
function M.roster_card(area, e)
	local Menus = menus()
	local present = e and e.present
	-- a seated player shows the avatar joker the server holds for that seat (e.joker); the plain Joker (BMP's default) when the key
	-- names no card this game knows; an empty slot is The Soul
	local center = present and ((type(e.joker) == "string" and G.P_CENTERS[e.joker]) or G.P_CENTERS.j_joker)
		or G.P_CENTERS[M.EMPTY_SEAT_CENTER] or G.P_CENTERS.j_joker
	local params = { bypass_discovery_center = true, bypass_lock = true }
	local cw = area.card_w or G.CARD_W
	local ch = G.CARD_H * cw / G.CARD_W
	local card = Card(area.T.x + area.T.w / 2, area.T.y, cw, ch, nil, center, params)
	card.no_ui = true
	M.keep_on_screen(card)
	if present and e.mine then
		card.click = function(self)
			if self.juice_up then self:juice_up(0.1, 0.1) end
			if G.FUNCS.slatro_lobby_avatar then G.FUNCS.slatro_lobby_avatar() end
		end
	end
	if present and e.popup then
		local popup = e.popup
		card.hover = function(self)
			self:juice_up(0.05, 0.03)
			self.config.h_popup = Menus.player_popup(kit(), popup)
			self.config.h_popup_config = self:align_h_popup()
			Node.hover(self)
		end
	end
	return card
end

-- One title-type, non-interactive CardArea of `cols` card slots (BMP's lobby grid and avatar picker rows share this shape), and the ONE
-- place a menu card is laid into such an area (the lobby grid and the avatar picker both lay through it).
-- `scale` (default 1) shrinks the slots of a wide row: the cards are scale * the vanilla card size (the area's config.card_w).
function M.title_area(cols, scale)
	local cw = G.CARD_W * (scale or 1)
	return CardArea(G.ROOM.T.x + 0.2 * G.ROOM.T.w / 2, G.ROOM.T.h, cols * cw, 0.95 * G.CARD_H * (scale or 1),
		{ card_limit = cols, type = "title", highlight_limit = 0, collection = true, card_w = cw })
end
function M.lay_card(area, card, stay_flipped) area:emplace(card, nil, stay_flipped) end

local function grid_area(entries, slots, scale)
	if not (rawget(_G, "CardArea") and rawget(_G, "Card") and G.CARD_W and G.CARD_H and G.ROOM and G.P_CENTERS) then return nil end
	local cols = menus().grid_slots(slots, entries)
	local made, area = xpcall(function() return M.title_area(cols, scale) end, debug.traceback)
	if not made then
		info("lobby card build failed: the card area: " .. tostring(area))
		return nil
	end
	for i = 1, cols do
		local e = entries[i]
		local card
		local ok, err = xpcall(function()
			card = M.roster_card(area, e)
			M.lay_card(area, card)
		end, debug.traceback)
		if not ok then
			info(string.format("lobby card build failed: slot %d (%s): %s", i, e and e.present and "a player" or "empty", tostring(err)))
			if card then pcall(function() card:remove() end) end
		end
	end
	return area
end
M.grid_area = grid_area

-- THE LOBBY'S DECK CARD: the back of the deck the lobby plays, as a real card in its own one-slot title area beside the roster. What it
-- shows comes from the server's lobby settings (messages.lobby_deck_back over ctrl.lobby_preset), never from a native table. The back is
-- set the way vanilla's deck viewer builds one (bypass_back = the deck's atlas position, no playing_card, so no G.GAME or RNG is touched),
-- a stack wears its "xN" badge as a child UIBox of the card (Card:draw draws and removes extra children), and hover shows the deck and
-- stake names through the player popup tree. It can be carried like the roster cards (keep_on_screen) and returns to its slot on release.
-- nil when the view names no deck or the native constructors / the deck's center are missing.
function M.deck_card_info(view)
	local ctrl = M.ctrl
	if not (view and view.settings and ctrl and ctrl.lobby_preset) then return nil end
	local preset = ctrl.lobby_preset(view.settings)
	local kind = preset and preset.back and M.cocktail_deck_kind and M.cocktail_deck_kind(preset.back) or nil
	-- the Cocktail whose slots take several copies wears "ADV", as on the deck page (run_select_env mark_of)
	return messages_of().lobby_deck_back(preset, kind and { text = kind.advanced and "ADV" or nil } or nil)
end

local function deck_popup(view)
	local Menus = menus()
	local s = view.settings or {}
	local st = M.state or {}
	local rows = {}
	local stake = s.stake and Menus.stake_name({ stake = s.stake }, M.names()) or nil
	if stake and stake ~= "" then rows[1] = stake end
	return Menus.player_popup(kit(), { name = s.deck and Menus.deck_name({ deck = s.deck }, M.names()) or tostring(st.lob_deck or "Deck"),
		rows = #rows > 0 and rows or nil, badges = false })
end

function M.deck_area(view, scale)
	local back = M.deck_card_info(view)
	if not back then return nil end
	if not (rawget(_G, "CardArea") and rawget(_G, "Card") and G.CARD_W and G.CARD_H and G.ROOM and G.P_CENTERS and G.P_CARDS) then return nil end
	local center = G.P_CENTERS[back.back]
	if not (center and center.pos) then return nil end
	local made, area = xpcall(function() return M.title_area(1, scale) end, debug.traceback)
	if not made then info("lobby deck card failed: the card area: " .. tostring(area)); return nil end
	local ok, err = xpcall(function()
		local cw = area.card_w or G.CARD_W
		local card = Card(area.T.x + area.T.w / 2, area.T.y, cw, G.CARD_H * cw / G.CARD_W, G.P_CARDS.S_A, G.P_CENTERS.c_base,
			{ bypass_back = center.pos, viewed_back = true })
		M.own_back_sprite(card, center) -- the deck's own sheet: Card() cuts the back from the sheet of whichever deck the game last showed
		card.sprite_facing, card.facing = "back", "back"
		card.no_ui = true
		M.keep_on_screen(card)
		card.hover = function(self)
			self:juice_up(0.05, 0.03)
			self.config.h_popup = deck_popup(view)
			self.config.h_popup_config = self:align_h_popup()
			Node.hover(self)
		end
		if back.badge then
			card.children.slatro_badge = UIBox{
				definition = { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {
					{ n = G.UIT.C, config = { align = "cm", padding = 0.05, r = 0.1, colour = G.C.BLACK, emboss = 0.05 }, nodes = {
						{ n = G.UIT.T, config = { text = back.badge, scale = 0.3, colour = G.C.WHITE, shadow = true } } } } } },
				config = { align = "bm", offset = { x = 0, y = -0.1 }, major = card, parent = card },
			}
		end
		M.lay_card(area, card, true) -- stay_flipped: emplace would flip a back-facing card to its face
	end, debug.traceback)
	if not ok then info("lobby deck card failed: " .. tostring(err)) ; pcall(function() area:remove() end); return nil end
	return area
end

-- The grid entries of the lobby page: host and guest seats with the server's names and ready flag. The popup model per seat:
-- name, Host flag and ready (nil on the host: BMP shows no ready badge for it).
local function lobby_entries(view)
	if view.seat_info then return menus().seat_entries(view, M.names()) end -- a lobby that lists its seats: one card per seat
	local roster = menus().roster_of(kit(), view, M.names())
	local out = {}
	for i, p in ipairs(roster) do
		-- the popup's stat rows: the deck and stake the server says this seat plays (when it shows them to us), then the avatar hint
		local rows = {}
		if p.pick then rows[#rows + 1] = p.pick end
		if p.mine then rows[#rows + 1] = "Click to change your joker" end
		local stream = (i == 1 and view.host_overlay or i == 2 and view.guest_overlay) == true -- the server's flag for that seat
		-- your own seat (the server's role for this client) opens the avatar picker on click; its popup says so
		out[i] = { name = p.name, present = p.present, joker = p.joker, mine = p.present and p.mine == true or nil,
			popup = p.present and { name = p.name, host = p.host, ready = p.ready, stream = stream, rows = #rows > 0 and rows or nil } or nil }
	end
	return out
end

-- What the lobby page shows, as one comparable string: a lobbyState that changes none of it (the deck box and the code are live-bound)
-- leaves the page standing, so the cards do not rebuild on every push.
local function lobby_sig(view)
	local s = view.settings or {}
	return table.concat({ tostring(view.is_host), tostring(view.host_name), tostring(view.guest_present), tostring(view.guest_name),
		tostring(view.guest_ready), tostring(view.host_joker), tostring(view.guest_joker), tostring(view.max_seats),
		tostring(view.can_start), tostring(view.practice), tostring(view.host_deck), tostring(view.host_stake),
		tostring(view.guest_deck), tostring(view.guest_stake), tostring(s.ruleset), tostring(s.deck_mode), tostring(s.deck), tostring(s.stake), tostring(M.lobby_cycles(view)),
		M.overlay_sig(view) }, "|")
end

local function page_definition(kind)
	local Menus = menus()
	if kind == "lobby" then
		local view = M.state.lobby_view
		return Menus.lobby_page(kit(), { state = M.state, view = view, host = view.is_host == true, deck_live = messages_of().deck_live(view),
			split = true, opp_line = M.overlay_opp_line(view) }), lobby_sig(view), true
	end
	local def = Menus.prelobby_page(kit(), { state = M.state })
	if M.ctrl and M.ctrl.lab then def = M.ctrl.lab.attach(def) end -- the LAB button (lib/ui_lab.lua), only while authed.lab
	return load_lib("lib/ui/compat_notice.lua").attach(def) -- one line on top while a known-incompatible mod is loaded
end

-- The server's Lab switch just changed (lib/ui_lab.lua read it off the auth line, or the connection ended): the pre-lobby bar
-- is rebuilt in place so its LAB button appears / goes.
function M.lab_changed()
	if M.page_is("prelobby") then M.show_page("prelobby") end
end

-- Swap the title screen's bottom menu for `kind`'s page. `animate`: slide up from below (the first page after the title menu);
-- a rebuild of the same page appears in place.
function M.show_page(kind, animate)
	local ok, def, sig, has_top = pcall(page_definition, kind)
	if not ok then M.state.lobby = "could not open the PVP screen"; return false end
	if M.page and M.page.top then pcall(function() M.page.top:remove() end); M.page.top = nil end
	if G.MAIN_MENU_UI then G.MAIN_MENU_UI:remove(); G.MAIN_MENU_UI = nil end
	if G.PROFILE_BUTTON then G.PROFILE_BUTTON:remove(); G.PROFILE_BUTTON = nil end
	G.MAIN_MENU_UI = UIBox({ definition = def,
		config = { align = "bmi", offset = { x = 0, y = animate and 10 or 0 }, major = G.ROOM_ATTACH, bond = "Weak" } })
	G.MAIN_MENU_UI.alignment.offset.y = 0
	G.MAIN_MENU_UI:align_to_major()
	M.page = { kind = kind, ref = G.MAIN_MENU_UI, sig = sig }
	if has_top then
		local view = M.state.lobby_view
		-- one card slot per seat of the lobby, as the server counts them (view.max_seats: 2 in a Nemesis lobby); a lobby that lists its
		-- seats shows the seat list under the cards, so its cards are scaled to leave it room (menus.card_scale)
		local Menus = menus()
		local card = { w = G.CARD_W or 2.4, h = G.CARD_H or 3.2 }
		local scale = Menus.card_scale(view.max_seats, card, view.seat_info ~= nil)
		local area = grid_area(lobby_entries(view), view.max_seats, scale)
		local deck_area = M.deck_area(view, scale)
		local okt, top = pcall(function()
			return UIBox({ definition = Menus.lobby_top(kit(), { state = M.state, view = view, area = area, deck_area = deck_area, slots = view.max_seats,
				card = { w = card.w * scale, h = card.h * scale },
				ruleset_cycle = M.lobby_cycles(view) }),
				config = { align = "cm", offset = { x = 0, y = animate and -10 or -1.2 }, major = G.ROOM_ATTACH, bond = "Weak" } })
		end)
		if okt and top then
			top.alignment.offset.y = -1.2
			top:align_to_major()
			M.page.top = top
		end
	end
	set_logo_offset(kind == "lobby" and -10 or 0)
	return true
end

-- Put the vanilla title menu back (the PVP button comes with it: create_UIBox_main_menu_buttons is wrapped). No-op when our page is
-- not the one up (a run already replaced it).
function M.restore_title()
	local was = M.page_is()
	if M.page and M.page.top then pcall(function() M.page.top:remove() end) end
	M.page = nil
	set_logo_offset(0)
	if not was then return false end
	G.MAIN_MENU_UI:remove()
	G.MAIN_MENU_UI = nil
	if rawget(_G, "set_main_menu_UI") then set_main_menu_UI() end
	return true
end

-- The overlay of ours that opens over the page: PRACTICE / ACCOUNT (kind "menu"). Its BACK only closes it.
local function open_menu_on(tab)
	if not M.ctrl then return end
	M.start_tab = tab
	local ok = pcall(function() open_overlay("menu", "slatro_menu_back", M.build_menu(M.ctrl)) end)
	M.start_tab = nil
	return ok
end

W.open_menu_on, W.lobby_sig, W.grid_area = open_menu_on, lobby_sig, grid_area
end
