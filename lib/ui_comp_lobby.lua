-- Competitive menu part: the lobby view, its status line and the deck and stake picker.
--
-- Technical notes:
-- Part of lib/ui_competitive.lua: the lobby view (set_lobby_view, status line, options extras, callbacks, avatar pick, build_menu) and the
-- lobby's deck + stake picker over Balatro's run-setup screen. Called from lib/hooks/match.lua and lib/sync.lua. The picker's saved native
-- state (picker) is private here: other parts ask W.picker_held / W.release_picker / W.close_picker. Never decides from native G.*.
return function(M, W)
local load_lib, messages_of, menus, kit, open_overlay = W.load_lib, W.messages_of, W.menus, W.kit, W.open_overlay
local cocktail_signature, generated = W.cocktail_signature, W.generated
local picker, release_picker -- the lobby deck/stake picker's saved native state (see "The lobby's deck + stake picker")

-- The seat list of a lobby that lists seats is part of what the lobby page shows, so it joins the page's signature: the page is rebuilt when a
-- seat joins, leaves, readies or goes away, or the size changes, or the server's mode word changes (a second player seating turns
-- "solo" into "pair"; the Game Mode plate follows it), and not on any other push. The title part's own signature (host, guest, ruleset,
-- deck mode, cycles, stream marker) is unchanged; a pair adds nothing to it.
-- The server's Lab flag (lobby_view.lab, from lobbyState.lab) is part of it too, as a "|lab" marker only on a Lab lobby (a plain lobby's
-- signature is unchanged): the LAB tag comes and goes with a rebuild.
local seats_lib
local function lobby_sig(view)
	seats_lib = seats_lib or load_lib("lib/lobby_seats.lua")
	local seats = type(view) == "table" and view.seat_info or nil
	local base = W.lobby_sig(view)
	if type(view) == "table" and view.lab == true then base = base .. "|lab" end
	if seats == nil then return base end
	return base .. "|seats:" .. seats_lib.signature(seats) .. "|mode:" .. tostring(view.mode) .. "|losers:" .. tostring(view.royale_losers)
end

-- The lobby page's LAB tag (lib/ui/lab.lua lobby_tag): a small UIBox riding on top of the roster box as one of its children, so it is
-- drawn with it and removed with it (UIBox:remove removes its children). Shown only from the server's lobby_view.lab.
local lab_ui
local function attach_lab_tag(top, view)
	if not (type(view) == "table" and view.lab == true) then return end
	lab_ui = lab_ui or load_lib("lib/ui/lab.lua")
	pcall(function()
		local def = lab_ui.lobby_tag(kit(), view)
		if not def then return end
		top.children.slatro_lab_tag = UIBox({ definition = def,
			config = { align = "tm", offset = { x = 0, y = -0.05 }, major = top, parent = top } })
	end)
end

-- The page the title part builds knows host and guest only: after it builds a lobby page, the page's remembered signature is the one that
-- includes the seats (the top box swaps the card grid for the seat list itself, menus.lobby_top), and a Lab lobby gets its tag.
local title_show_page = M.show_page
function M.show_page(kind, animate)
	local shown = title_show_page(kind, animate)
	if shown and kind == "lobby" and M.page and M.page.kind == "lobby" then
		M.page.sig = lobby_sig(M.state.lobby_view)
		if M.page.top then attach_lab_tag(M.page.top, M.state.lobby_view) end
	end
	return shown
end

-- Bring the open screens in line with M.state after a lobbyState: the page is rebuilt when what it shows changed (kind, names, ready
-- flag, ruleset, draft). Nothing else is rebuilt.
local function refresh_lobby_screens()
	if M.overlay_is("cocktail") then
		local view = M.state.lobby_view
		if type(view) ~= "table" or not M.ruleset_allows_cocktail(view.settings and view.settings.ruleset, generated()) then
			pcall(G.FUNCS.exit_overlay_menu)
		elseif M.cocktail_shown ~= cocktail_signature(view) then
			M.show_cocktail()
		else
			M.cocktail_sync(view) -- the cards and the toggle show the server's recipe, in place
		end
	end
	if M.overlay_is("joincode") and M.state.lobby_kind ~= "none" then pcall(G.FUNCS.exit_overlay_menu) end -- joined: the page takes over
	M.page_tick() -- the roster follows the lobby view: gone with the lobby, back if the title swapped our bar under a live one
	if not M.page_is() then return end
	local view = M.state.lobby_view
	if M.state.lobby_kind ~= "none" and type(view) == "table" then
		if M.page.kind ~= "lobby" then M.show_page("lobby", true)
		elseif M.page.sig ~= lobby_sig(view) then M.show_page("lobby", false) end
	elseif M.page.kind == "lobby" then
		M.show_page("prelobby", true) -- the lobby ended under us (expired, cancelled): the pre-lobby bar, its status line says why
	end
end

-- The stream overlay pieces (lib/ui/stream_overlay.lua). The lobby page shows one marker line, only while the server says the opponent is
-- on a stream; the player's own switch and link live in the mod settings tab (M.overlay_settings_nodes). Never reads a native table.
local overlay_lib
local function stream_overlay() overlay_lib = overlay_lib or load_lib("lib/ui/stream_overlay.lua"); return overlay_lib end -- cached
W.stream_overlay = stream_overlay
function M.overlay_opp_line(view)
	if type(view) ~= "table" then return nil end
	return stream_overlay().opp_line(view)
end
-- What the lobby page shows of it, as a comparable string (part of the page's signature: the marker appearing rebuilds the page).
function M.overlay_sig(view)
	return tostring(M.overlay_opp_line(view) ~= nil)
end
-- The rows under the settings tab's switch: the consent wording and the copy-my-link button (live only while a link exists).
function M.overlay_settings_nodes()
	local ov = stream_overlay()
	return menus().overlay_settings(kit(), { state = M.state, lines = ov.wrap(ov.WORDING, ov.WRAP), link = ov.link_row(M.state.overlay_url),
		copy_label = ov.COPY_LABEL })
end
-- Taking a seat sends the saved choice when the server's flag for this seat differs from it (the saved choice is the settings switch,
-- config key overlay_consent). The lobby is told apart by its code; no lobby (nil) forgets it, so the next one sends again.
local overlay_joined -- the code of the lobby the saved choice was handled for
function M.overlay_join(view)
	if type(view) ~= "table" then overlay_joined = nil; return end
	if overlay_joined == view.code then return end
	overlay_joined = view.code
	local ov = stream_overlay()
	local c = M.ctrl and M.ctrl.cfg and M.ctrl.cfg()
	local want = ov.join_send(ov.saved_choice(c), view.overlay_me)
	if want ~= nil and M.api and M.api.lobby_overlay then M.api.lobby_overlay(want) end
end

-- The seat link the server pushed, as the full URL (nil = none / the match is over). Stored for the settings tab's copy button only.
function M.set_overlay_link(url)
	M.state.overlay_url = type(url) == "string" and url or nil
	M.state.overlay_copied_at = nil
end

-- The latest lobbyState as a view model (messages.lobby_view), or nil = no lobby. This is the ONLY writer of the lobby screen's
-- values: pickers never change them, they send an action and wait for the next lobbyState.
function M.set_lobby_view(view)
	local st = M.state
	local prev = st.lobby_view
	st.lobby_view = view
	M.overlay_join(view)
	if type(view) == "table" then st.join_refused = false end -- in a lobby now: an old refusal no longer describes the field
	if type(view) ~= "table" then
		if picker then -- the lobby is gone: the picker has nothing to pick for. Native state back first, then the screen closes
			local was_up = M.overlay_is("picker")
			release_picker()
			if was_up then pcall(G.FUNCS.exit_overlay_menu) end
		end
		st.lobby_kind = "none"
		st.lob_code, st.lob_host, st.lob_guest, st.lob_ruleset, st.lob_deck, st.lob_stake = "", "", "", "", "", ""
		st.lobby = ""
		st.code_shown, st.copied_at = false, nil
		refresh_lobby_screens()
		return
	end
	local Menus = menus()
	local s = view.settings or {}
	st.lobby_kind = view.is_host and "host" or "guest"
	st.lob_code = view.code
	st.lob_host = view.host_name
	st.lob_guest = view.guest_present and view.guest_name or "waiting..."
	-- the offer's display name whole: a parenthetical or suffix is what tells two rulesets apart (Standard vs Standard Draft)
	st.lob_ruleset = (M.ctrl and M.ctrl.ruleset_label and M.ctrl.ruleset_label(s.ruleset)) or tostring(s.ruleset or "?")
	st.lob_deck = s.deck and Menus.deck_name({ deck = s.deck }, M.names()) or "default"
	st.lob_stake = s.stake and Menus.stake_name({ stake = s.stake }, M.names()) or "default"
	st.lobby = M.lobby_status_text(view) -- a refusal (set_lobby_status) clears with the next state
	-- the deck picker / Cocktail editor of a seat that may no longer use them (the mode flipped, or this seat's pick went away) close
	-- first: the seat is never left on a screen that could only send a refused action
	local close_picker_now, close_cocktail_now = messages_of().stale_screens(prev, view, picker ~= nil, M.overlay_is("cocktail"))
	if close_picker_now then
		local was_up = M.overlay_is("picker")
		release_picker()
		if was_up then pcall(G.FUNCS.exit_overlay_menu) end
	end
	if close_cocktail_now then pcall(G.FUNCS.exit_overlay_menu) end
	refresh_lobby_screens()
	if prev and prev.settings and view.settings and picker and (prev.settings.deck ~= view.settings.deck or prev.settings.stake ~= view.settings.stake) then
		M.picker_resync() -- the lobby's deck or stake changed under an open picker: it shows the new one
	end
end

-- The offered rulesets in cycle order from the current one (lobby_next stepped until it comes back round): { keys }, { labels }.
-- Reads only the server's settings and offers (ctrl.lobby_next / ctrl.ruleset_label), never a native table.
function M.ruleset_choices(ctrl, settings)
	local keys, labels, seen, cur = {}, {}, {}, settings
	for _ = 1, 32 do
		if type(cur) ~= "table" or seen[cur.ruleset] then break end
		seen[cur.ruleset] = true
		keys[#keys + 1] = cur.ruleset
		labels[#labels + 1] = (ctrl.ruleset_label and ctrl.ruleset_label(cur.ruleset)) or tostring(cur.ruleset)
		cur = ctrl.lobby_next and ctrl.lobby_next("ruleset", cur) or nil
	end
	if #keys == 0 then keys[1], labels[1] = tostring(settings and settings.ruleset), "?" end
	return keys, labels
end

-- Does the host's ruleset plate get its `<` `>`? Only the host picks, and only when the server offers more than one ruleset. Reads the
-- server's offers (ctrl.lobby_next), never a native table.
function M.lobby_cycles(view)
	if type(view) ~= "table" or not view.is_host or not M.ctrl then return false end
	local keys = M.ruleset_choices(M.ctrl, view.settings)
	return #keys > 1
end

-- The lobby screen's status line (a refused lobby action's English reason). The server offers only playable rulesets now, so a
-- refusal is shown as it is and the next press just moves on.
function M.set_lobby_status(text)
	M.state.lobby = tostring(text or "")
	if M.state.lobby ~= "" then M.picker_resync() end -- a refusal: an open picker shows the server's choice, not the stale local one
end

-- An open deck picker is brought back to what the server holds (viewed deck, copies, stake) by opening it again from the lobby view:
-- the same path as the first open, so there is one way a picker gets its values. A picker that is not on screen is left alone.
function M.picker_resync()
	if not (picker and M.overlay_is("picker")) then return false end
	return M.open_picker() == true
end

-- Enter in a field is that field's confirm and nothing else (vanilla calls args.callback, then releases the hook).
-- None of these close an overlay.
function M.callbacks(ctrl)
	return {
		-- username: keep the name; the status says so unless a connection already speaks for itself
		username = function()
			-- ctrl.save_username is wrapped by M.install: it refuses an empty/too-long name (returns false, english) and, on a live
			-- connection, sends setName (C3). The status line says what happened.
			local saved, why = ctrl.save_username(M.state.username)
			if saved == false then
				M.state.status = tostring(why or "a name must be 1 to 16 characters")
			elseif not M.state.connecting and not ctrl.connected() then
				M.state.status = "name saved: " .. tostring(M.state.username)
			end
		end,
		-- seed: normalise what was typed (the field is all-caps already); confirm only, no run starts
		seed = function()
			M.state.seed = tostring(M.state.seed or ""):gsub("^%s+", ""):gsub("%s+$", "")
		end,
		-- lobby code: normalise what was typed; confirm only, nothing is joined and the overlay stays
		lobby_code = function()
			M.state.join_code = M.normalize_code(M.state.join_code)
		end,
	}
end

-- The avatar picker's model: the saved colour (mod config blind_col, BMP's default 1), the 25 blind names as cycle labels.
local function blind_name(key)
	local loc = rawget(_G, "localize")
	if type(loc) ~= "function" then return nil end
	local ok, n = pcall(loc, { type = "name_text", key = key, set = "Blind" })
	return ok and n or nil
end
function M.avatar_model(ctrl)
	local nem = load_lib("lib/ui/nemesis.lua")
	local c = ctrl.cfg and ctrl.cfg() or {}
	local col = nem.colour(c.blind_col)
	return { options = nem.options(blind_name), index = col, key = nem.ORDER[col] }
end

-- A picker step (BMP's cycle callback): save the colour in the mod config, send it on a live line, and move the shown sprite to it.
-- Returns the colour saved, or nil when the step names none. Never reads native state: the cycle only reports the index it moved to.
function M.pick_avatar_col(ctrl, to_key)
	local nem = load_lib("lib/ui/nemesis.lua")
	local col = nem.col_from_step(to_key)
	if not col or not ctrl.save_avatar_col then return nil end
	ctrl.save_avatar_col(col)
	if ctrl.connected() and M.api and M.api.set_name then
		local name = ctrl.cfg().username
		if type(name) == "string" and name ~= "" then M.api.set_name(name, nil) end
	end
	local spr = M.state.avatar_sprite
	local def = G and G.P_BLINDS and G.P_BLINDS[nem.ORDER[col]]
	if spr and def and def.pos then
		pcall(nem.repoint, spr, G.ANIMATION_ATLAS and (G.ANIMATION_ATLAS[nem.ATLAS] or G.ANIMATION_ATLAS.blind_chips), def.pos)
	end
	-- the cycle's label is the blind's name (BMP smods_menu.lua:33-36): rewrite its text node and relayout the box
	pcall(function()
		local opt = G.OVERLAY_MENU and G.OVERLAY_MENU:get_UIE_by_ID("slatro_avatar_cycle")
		local node = opt and opt.children and opt.children[1] and opt.children[1].children and opt.children[1].children[1]
		if node and node.config then
			node.config.text = nem.label(col, blind_name)
			opt.UIBox:recalculate()
		end
	end)
	return col
end

-- The avatar JOKER (BMP 1.0.9's Choose Avatar). The saved pick (mod config avatar_joker) is only the picker's starting point and the
-- key sent on auth / setName; every lobby screen draws the avatar from the server's lobbyState (host.joker / guest.joker).
local function joker_name(key)
	local loc = rawget(_G, "localize")
	if type(loc) ~= "function" then return nil end
	local ok, n = pcall(loc, { type = "name_text", key = key, set = "Joker" })
	return ok and type(n) == "string" and n ~= "ERROR" and n or nil
end
function M.avatar_joker_model(ctrl)
	local key = ctrl.avatar_joker and ctrl.avatar_joker() or messages_of().AVATAR_JOKER
	return { key = key, name = joker_name(key) }
end

-- A click on a picker card: save the key in the mod config, send it on a live line (setName carries it, as it carries the colour),
-- then go back to the account tab. Returns the key saved, or nil when it names none.
function M.pick_avatar_joker(ctrl, key)
	if not ctrl.save_avatar_joker then return nil end
	local saved = ctrl.save_avatar_joker(key)
	if not saved then return nil end
	if ctrl.connected() and M.api and M.api.set_name then
		local name = ctrl.cfg().username
		if type(name) == "string" and name ~= "" then M.api.set_name(name, nil) end
	end
	return saved
end

-- The picker screen: three native card areas of five jokers each (BMP's CardArea shape), the page cycle under them. `on_pick(key)`
-- runs when a card is clicked. The list is the base-game jokers of G.P_CENTER_POOLS.Joker, read only to show them (a cosmetic pick;
-- the server checks the key's shape and holds it). `page` nil = the page holding the saved pick.
function M.open_avatar_picker(ctrl, page, on_pick)
	if not (rawget(_G, "CardArea") and rawget(_G, "Card") and G.P_CENTER_POOLS and G.P_CENTERS and G.ROOM) then return false end
	local P = load_lib("lib/ui/avatar_picker.lua")
	local keys = P.keys_of(G.P_CENTER_POOLS.Joker)
	local selected = M.avatar_joker_model(ctrl).key
	local pg = P.page(keys, page or P.page_of(keys, selected))
	M.state.avatar_page = pg.page
	local areas = {}
	for r = 1, P.ROWS do
		local area = M.title_area(P.COLS)
		areas[r] = area
		for _, key in ipairs(pg.rows[r]) do
			local center = G.P_CENTERS[key]
			if center then
				local card = Card(area.T.x + area.T.w / 2, area.T.y, G.CARD_W, G.CARD_H, nil, center,
					{ bypass_discovery_center = true, bypass_lock = true })
				M.keep_in_area(card, area)
				card.click = function(self)
					if self.juice_up then self:juice_up(0.1, 0.1) end
					if on_pick then on_pick(key) end
				end
				M.lay_card(area, card)
				if key == selected and card.juice_up then card:juice_up(0.3, 0.3) end
			end
		end
	end
	local contents = P.contents(kit(), { areas = areas, page = pg })
	open_overlay("avatar", "slatro_avatar_back", create_UIBox_generic_options({ back_func = "slatro_avatar_back", contents = contents }))
	return true
end

function M.build_menu(ctrl)
	M.state.username = (ctrl.cfg().username or "")
	M.set_bundle(M.state.bundle or ctrl.next_bundle(nil))
	local Addr = load_lib("lib/serveraddr.lua")
	local content = menus().competitive_content(kit(), {
		state = M.state, server_label = Addr.label(ctrl.cfg()), callbacks = M.callbacks(ctrl),
		connected = ctrl.connected(), tab = M.start_tab, avatar = M.avatar_model(ctrl), avatar_joker = M.avatar_joker_model(ctrl),
		resumable = ctrl.resumable and ctrl.resumable() or "none", -- "solo": the solo button reads RESUME RUN
	})
	return create_UIBox_generic_options({ back_func = "slatro_menu_back", contents = content })
end

-- ---------------------------------------------------------------------------------------------------
-- The lobby's deck + stake picker: the host's deck box opens Balatro's own run-setup screen (the New Run tab: deck cycle,
-- stake cycle, the deck's card back and description) and SELECT sends one lobbySettings instead of starting a run
-- (lib/hooks/match.lua wraps start_setup_run and calls picker_select; nothing else diverts). What it offers is what the server
-- accepts for the lobby's ruleset (ctrl.lobby_filter_decks narrows the deck pool, the stake cycle lists the server's stakes),
-- whatever the profile has unlocked: while the screen is up the Back pool is narrowed, and that (plus the profile's MEMORY deck
-- and stake) is put back before the screen closes (release_picker: Back, Select, the lobby ending, another overlay, the frame
-- tick). Nothing is ever marked unlocked: the Start gate (G.FUNCS.can_start_run) is lifted by match.lua while the picker is up,
-- and the stake cycle is our own list (picker_stake_definition, over G.UIDEF.stake_option), because Game:save_progress writes
-- every center's `unlocked` and the profile's all_unlocked to the profile at call time or on a deferred flush. The seed row is removed (as BMP's lobby_choose_deck does); the tab strip reads New Run like BMP's, but its Challenges tab (and vanilla's Continue) is not built: a challenge pick has no server meaning.
-- It opens on the lobby's deck and stake as the latest lobbyState says; the box the player returns to shows the NEXT lobbyState's.
-- ---------------------------------------------------------------------------------------------------
local function profile_of()
	return G.PROFILES and G.SETTINGS and G.PROFILES[G.SETTINGS.profile] or nil
end

function release_picker()
	local p = picker
	picker = nil
	if not p then return end
	if p.pages then pcall(p.pages.release) end -- Steamodded's run select functions and options back first
	pcall(function()
		local pool = G.P_CENTER_POOLS.Back
		for i = #pool, 1, -1 do pool[i] = nil end
		for i, c in ipairs(p.pool) do pool[i] = c end
		local pr = profile_of()
		if pr then
			if pr.MEMORY then pr.MEMORY.deck, pr.MEMORY.stake = p.deck, p.stake end
		end
		G.viewed_stake = p.viewed_stake
	end)
	if p.play_label then p.play_label.buttons.b_play_cap = p.play_label.old end
end

-- Our picker's screen is up (the identity of the overlay we opened, never a guess from native state).
function M.picker_active() return picker ~= nil and M.overlay_is("picker") end

-- The picker's own screen is up (overlay identity) or still being built (the tab's content is made before the overlay is
-- registered). The shared predicate of every picker-only wrap in lib/hooks/match.lua (stake cycle, Back identity).
function M.picker_on_screen()
	return picker ~= nil and (picker.opening == true or M.overlay_is("picker"))
end

-- Frame check: the picker's native state never outlives its screen (an overlay that replaced ours without going through us).
function M.picker_tick()
	if picker and not M.overlay_is("picker") then release_picker() end
	M.page_tick()
	M.cocktail_tick()
	M.picker_cocktail_route()
end

-- The picker's stake cycle (match.lua calls this from its G.UIDEF.stake_option wrap while a picker is being built; nil = not ours):
-- vanilla's node shape over only the stakes the server accepts (ctrl.lobby_stake_indices), the native change_stake callback, the
-- cycle on G.viewed_stake (moved to the first legal stake when the viewed one is not offered). Reads the Stake pool, writes no profile.
local COPIES_SLOT_H = 0.9 -- the row above the stake cycle: always reserved, so the panel is one height for every deck
function M.picker_stake_definition(_type)
	if not M.picker_on_screen() or not M.ctrl or not M.ctrl.lobby_stake_indices or _type == "Continue" then return nil end
	local options = M.ctrl.lobby_stake_indices()
	if #options == 0 then return nil end
	local at = 1
	local found = false
	for i, v in ipairs(options) do if v == G.viewed_stake then at, found = i, true end end
	if not found then G.viewed_stake = options[1] end
	local middle = { n = G.UIT.R, config = { align = "cm", minh = 1.7, minw = 7.3 }, nodes = {
		{ n = G.UIT.O, config = { id = nil, func = "RUN_SETUP_check_stake2", object = Moveable() } },
	} }
	return { n = G.UIT.ROOT, config = { align = "tm", colour = G.C.CLEAR, minh = 2.03, minw = 8.3 }, nodes = {
		{ n = G.UIT.R, config = { align = "cm", minh = COPIES_SLOT_H }, nodes = {
			{ n = G.UIT.O, config = { id = false, func = "slatro_picker_copies_check", object = Moveable() } },
		} },
		create_option_cycle({ options = options, opt_callback = "change_stake", current_option = at, colour = G.C.RED, w = 6, mid = middle }),
	} }
end

-- ---- the copies selector (a base deck and its x2 / x3 stacked copies are one deck in the picker) -------------------------------
local function viewed_back_key()
	local ok, key = pcall(function() return G.GAME.viewed_back.effect.center.key end)
	return ok and key or nil
end

-- The copy choices of the deck on view (ctrl.lobby_stack_options: the generated rows' stackOf / copies within the lobby's allow-list).
function M.picker_copy_options()
	local view, ctrl, back = M.state.lobby_view, M.ctrl, viewed_back_key()
	if not (back and ctrl and ctrl.lobby_stack_options and type(view) == "table" and type(view.settings) == "table") then return {} end
	return ctrl.lobby_stack_options(view.settings.ruleset, back)
end

-- The selector's node: "COPIES" and an x1 / x2 / x3 cycle (only the counts that exist); an empty spacer for a deck with no copies.
-- The row above the stake cycle is always there (messages.copies_row): "COPIES" and an x1 / x2 / x3 cycle for a deck with copies, a greyed
-- "x1 only" for a deck with one count. While the Cocktail deck is on view and this seat may edit its mix: an EDIT MIX button (the same
-- editor the card click opens) and one line saying what the saved mix holds (messages.mix_summary).
local function slot(nodes)
	return { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR, minh = COPIES_SLOT_H }, nodes = nodes }
end

-- EDIT MIX and the one line saying what the saved mix holds, for the Cocktail deck `back` (the native picker's row and the run select
-- pages' slot share it; `button` is the G.FUNCS entry the press calls).
local function mix_definition(back, button)
	local view = M.state.lobby_view
	local info = M.cocktail_mix_info(back)
	local summary = messages_of().mix_summary(view and view.settings and view.settings.cocktail, info and info.adv)
	return slot({ { n = G.UIT.C, config = { align = "cm" }, nodes = {
		{ n = G.UIT.R, config = { align = "cm", padding = 0.02 }, nodes = { { n = G.UIT.C, config = { align = "cm", r = 0.1, minw = 2.4, minh = 0.5,
			padding = 0.05, colour = G.C.ORANGE, button = button, hover = true, shadow = true }, nodes = {
			{ n = G.UIT.T, config = { text = "EDIT MIX", scale = 0.4, colour = G.C.UI.TEXT_LIGHT, shadow = true } } } } } },
		{ n = G.UIT.R, config = { align = "cm" }, nodes = {
			{ n = G.UIT.T, config = { text = summary, scale = 0.3, colour = G.C.UI.TEXT_LIGHT } } } },
	} } })
end

function M.picker_copies_definition()
	if M.picker_mix_editable() then
		G.FUNCS.slatro_picker_edit_mix = G.FUNCS.slatro_picker_edit_mix or function() M.picker_edit_mix() end
		return mix_definition(viewed_back_key(), "slatro_picker_edit_mix")
	end
	local row = messages_of().copies_row(M.picker_copy_options(), viewed_back_key())
	local label = { n = G.UIT.C, config = { align = "cm", padding = 0.05 }, nodes = {
		{ n = G.UIT.T, config = { text = "COPIES", scale = 0.35, colour = row.single and G.C.UI.TEXT_INACTIVE or G.C.WHITE, shadow = not row.single } } } }
	if row.single then
		return slot({ label, { n = G.UIT.C, config = { align = "cm", r = 0.1, minw = 2.4, minh = 0.5, padding = 0.05, colour = G.C.UI.BACKGROUND_INACTIVE }, nodes = {
			{ n = G.UIT.T, config = { text = row.text, scale = 0.35, colour = G.C.UI.TEXT_INACTIVE } } } } })
	end
	return slot({ label, create_option_cycle({ options = row.labels, opt_callback = "slatro_picker_copies", current_option = row.at,
		colour = G.C.BLUE, w = 3, scale = 0.5 }) })
end

-- The Cocktail deck is on view in the picker and this seat may edit the mix. The one test the EDIT MIX button, the card click and the
-- row's rebuild share. It reads what the player is looking at plus the server's lobby view, never a native fact.
function M.picker_mix_editable(back)
	back = back or viewed_back_key()
	-- the deck is a Cocktail when its content row says so (compose / slotCopies), whichever Cocktail it is
	return M.cocktail_deck_kind(back) ~= nil and messages_of().cocktail_editable(M.state.lobby_view) and true or false
end

-- EDIT MIX and a click on the Cocktail card: the recipe editor, BACK returning to the picker on the same deck and stake. `back` and `stake`
-- (a Stake pool index) default to the native picker's viewed deck and stake; the run select pages pass the deck and stake they chose.
function M.picker_edit_mix(back, stake)
	back = back or viewed_back_key()
	if not M.picker_mix_editable(back) then return end
	if stake == nil then stake = G.viewed_stake end
	local info = M.cocktail_deck_kind(back)
	local row = info and M.cocktail_deck_row(back)
	M.show_cocktail({ origin = { kind = "picker", deck_key = row and row.key or back, stake = type(stake) == "number" and stake or nil } })
end

-- The viewed deck becomes the chosen copy count's deck (the native name text, card back and description follow it): vanilla's own
-- change_viewed_back does the same to the viewed Back.
function M.picker_set_copies(to_key)
	local o = M.picker_copy_options()[to_key]
	local c = o and o.back and G.P_CENTERS[o.back]
	if not c then return false end
	G.GAME.viewed_back:change_to(c)
	if G.sticker_card then G.sticker_card.sticker = get_deck_win_sticker(c) end
	return true
end

-- Per frame (the vanilla RUN_SETUP_check_* shape): the selector is rebuilt when the deck on view changed.
function M.picker_copies_check(e)
	local key = viewed_back_key()
	if key then
		local v = M.state.lobby_view
		key = key .. "|" .. tostring(v and v.settings and v.settings.cocktail) -- the mix line follows the saved mix
	end
	if not (key and e.config.object and M.picker_on_screen()) or key == e.config.id then return end
	e.config.object:remove()
	e.config.object = UIBox{ definition = M.picker_copies_definition(), config = { offset = { x = 0, y = 0 }, align = "cm", parent = e } }
	e.config.id = key
end

-- The localised PLAY label reads SELECT while the picker's tab is built (the button is vanilla's, only its word differs).
-- The tab's content is built on the overlay's first frame, so the word stays swapped until release_picker puts it back.
local function set_play_label(p, label)
	local b = G.localization and G.localization.misc and G.localization.misc.dictionary -- localize('b_play_cap') reads misc.dictionary
	if not b then return end
	p.play_label = { buttons = b, old = b.b_play_cap }
	b.b_play_cap = label
end

-- A native misc.dictionary word (BMP reads the same keys), with a fallback when localize is absent.
local function native_text(key, fallback)
	local ok, t = pcall(function() return localize(key) end)
	return ok and type(t) == "string" and t ~= "ERROR" and t or fallback
end

local function picker_definition(tab)
	return create_UIBox_generic_options({ back_func = "slatro_picker_back", contents = {
		{ n = G.UIT.R, config = { align = "cm", padding = 0, draw_add_on = 1 }, nodes = {
			create_tabs({ tabs = { {
				label = native_text("b_new_run", "NEW RUN"), chosen = true,
				tab_definition_function = tab or G.UIDEF.run_setup_option, tab_definition_function_args = "New Run",
			} }, snap_to_nav = true }),
		} },
		{ n = G.UIT.R, config = { align = "cm", minh = 0.5 }, nodes = {} }, -- a gap between SELECT and BACK
	} })
end

-- ---- Steamodded run select (lib/compat/run_select.lua) ----------------------------------------------------------------------
-- When Steamodded's own run select is on (SMODS.RunSelect, and "Use Vanilla Run Select" off), the picker's New Run tab is its deck page then
-- stake page, over the narrowed Back pool and the lobby's stakes (the lib borrows what it needs and release_picker puts it back). Its last
-- button ends in run_select_confirm, the same picker_select our SELECT ends in; nothing is saved to the profile and no run starts. The double
-- and triple decks are cards of their own there, each with an xN badge (from the server's deck rows), the draft screen's hover info (the deck's
-- description and the chosen stake) and, on the big deck, the chosen stake's chip. A Cocktail whose mix this seat may edit gets an EDIT MIX
-- button and the mix summary on the deck page itself (rs_mix_slot); the editor's BACK returns to the pages on the same deck and stake.
local run_select_confirm
local run_select_lib
local draft_lib
local rs_pick -- the pages' getter of the chosen deck's back key and stake index while a picker is up (the EDIT MIX slot reads it)

local function say(s)
	if M.ctrl and M.ctrl.log then pcall(M.ctrl.log, (tostring(s):gsub("[\r\n]+%s*", " | "))) end
end

-- The draft screen's tile code (lib/ui/draft.lua: the hover popup and the stake chip), with the game's natives; nil when they are not up.
local function draft_env()
	draft_lib = draft_lib or load_lib("lib/ui/draft.lua")
	return draft_lib, draft_lib.env_from_globals()
end

-- The deck page's EDIT MIX row: a fixed-height slot (so the page never jumps) whose content follows the deck the pages have chosen.
local function rs_mix_slot(get_pick)
	rs_pick = get_pick
	G.FUNCS.slatro_rs_mix_check = G.FUNCS.slatro_rs_mix_check or function(e) M.run_select_mix_check(e) end
	G.FUNCS.slatro_rs_edit_mix = G.FUNCS.slatro_rs_edit_mix or function()
		local back, index = rs_pick()
		M.picker_edit_mix(back, index)
	end
	return { n = G.UIT.R, config = { align = "cm", minh = COPIES_SLOT_H, minw = 3 }, nodes = {
		{ n = G.UIT.O, config = { id = false, func = "slatro_rs_mix_check", object = Moveable() } } } }
end

-- Per frame: the slot shows EDIT MIX + the summary while the chosen deck is a Cocktail this seat may edit, nothing otherwise.
function M.run_select_mix_check(e)
	if not (e.config.object and rs_pick and M.picker_on_screen()) then return end
	local ok, back = pcall(rs_pick)
	local editable = ok and type(back) == "string" and M.picker_mix_editable(back)
	local view = M.state.lobby_view
	local key = editable and (back .. "|" .. tostring(view and view.settings and view.settings.cocktail)) or "-"
	if key == e.config.id then return end
	e.config.object:remove()
	local def = editable and mix_definition(back, "slatro_rs_edit_mix")
		or slot({ { n = G.UIT.B, config = { w = 0.1, h = 0.1 } } })
	e.config.object = UIBox{ definition = def, config = { offset = { x = 0, y = 0 }, align = "cm", parent = e } }
	e.config.id = key
end

local function run_select_env(opening)
	return { smods = rawget(_G, "SMODS"), uidef = G.UIDEF, try = pcall, log = say, opening = opening,
		mix_slot = rs_mix_slot,
		-- how many copies the deck of this native back is (the server's deck rows: stackOf / copies), nil when it is a single deck
		copies_of = function(back)
			local view, ctrl = M.state.lobby_view, M.ctrl
			if not (ctrl and ctrl.lobby_stack_options and type(view) == "table" and type(view.settings) == "table") then return nil end
			local ok, opts = pcall(ctrl.lobby_stack_options, view.settings.ruleset, back)
			for _, o in ipairs(ok and type(opts) == "table" and opts or {}) do
				if o.back == back then return o.copies end
			end
			return nil
		end,
		-- the word a deck with no copies wears: "ADV" for a Cocktail whose slots take several copies (the deck row's slotCopies)
		mark_of = function(back)
			local kind = M.cocktail_deck_kind(back)
			return kind and kind.advanced and "ADV" or nil
		end,
		-- the xN badge over a card's top right corner (the lobby deck card's pill, coloured by count); the stake chip owns the lower right
		badge = function(card, b)
			card.children.slatro_badge = UIBox{
				definition = { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {
					{ n = G.UIT.C, config = { align = "cm", padding = 0.05, r = 0.1, colour = G.C[b.colour], emboss = 0.05 }, nodes = {
						{ n = G.UIT.T, config = { text = b.label, scale = 0.3, colour = G.C.WHITE, shadow = true } } } } } },
				config = { align = "tri", offset = { x = -0.05, y = 0.05 }, major = card, parent = card } }
		end,
		-- the chosen stake's chip on the big deck: the draft tile's chip, pinned again when the stake changes
		chip = function(card, stake_key)
			local lib, env = draft_env()
			if env then lib.pin_chip(env, card, { stake_key = stake_key }, function() end) end
		end,
		-- the draft screen's hover: the deck's description box and the stake line, for the stake the pages have chosen now
		hover = function(card, stake_key_of)
			card.no_ui = true -- the base hover (juice, sound) runs; the popup is the draft one
			card.hover = function(self)
				local lib, env = draft_env()
				if not env then return end
				if env.Card.hover then env.Card.hover(self) end
				local ok = pcall(function()
					local center = self.config.center
					local deck_name = center.name
					pcall(function() deck_name = env.Back(center):get_name() end)
					local skey = messages_of().stake_messages_key(stake_key_of())
					local stake_name = skey and menus().stake_name({ stake = skey }, M.names()) or ""
					self.config.h_popup = lib.popup_of(env, self, center, { deck_name = deck_name, stake_name = stake_name, stake_key = stake_key_of() })
					self.config.h_popup_config = self:align_h_popup()
				end)
				if ok and env.Node then env.Node.hover(self) end
			end
		end,
		profile = profile_of(), settings = G.SETTINGS,
		dictionary = G.localization and G.localization.misc and G.localization.misc.dictionary,
		stake_pool = function() return G.P_CENTER_POOLS.Stake end,
		allowed = function() return M.ctrl and M.ctrl.lobby_stake_indices and M.ctrl.lobby_stake_indices() or {} end,
		reveal_deck = function(card) -- the deck's own face on a card Steamodded draws as a padlock (the sprite it draws for an unlocked deck)
			local center = card.config.center
			local atlas = G.ASSET_ATLAS and G.ASSET_ATLAS[center.atlas or "centers"]
			local old = card.children and card.children.back
			if not (atlas and old and center.pos) then return end
			old:remove()
			local sprite = Sprite(card.T.x, card.T.y, card.T.w, card.T.h, atlas, center.pos)
			sprite.states.hover, sprite.states.click, sprite.states.drag = card.states.hover, card.states.click, card.states.drag
			sprite.states.collide.can = false
			sprite:set_role({ major = card, role_type = "Glued", draw_major = card })
			card.children.back = sprite
		end }
end

-- The run select session for this picker, or nil (not installed, switched off, or an API mismatch said once). Never throws.
local function run_select_session(view, opening)
	local lib_ok, session = pcall(function()
		run_select_lib = run_select_lib or load_lib("lib/compat/run_select.lua")
		local env = run_select_env(opening)
		local state, why = run_select_lib.status(env)
		if state == "mismatch" then run_select_lib.warn_once(env, why) end
		if state ~= "use" then return nil end
		return run_select_lib.engage(env, { confirm = function(back, index, key) return run_select_confirm(back, index, key) end })
	end)
	if not lib_ok then
		say("run select: could not start (" .. tostring(session) .. "), the lobby uses its own deck picker")
		return nil
	end
	return session
end

local function run_select_fail(p, why, ruleset)
	M.ctrl.lobby_filter_decks(ruleset) -- our own picker shows the copies as a selector, not as decks
	say("run select: its pages could not be built (" .. tostring(why) .. "), the lobby uses its own deck picker")
	if p.pages then pcall(p.pages.release) end
	p.pages = nil
end

-- Open the picker on this seat's current deck and stake (the host, or the guest in a Different-decks lobby: messages.deck_live). false when
-- it could not open (the status line says why).
function M.open_picker(opts)
	local view, ctrl = M.state.lobby_view, M.ctrl
	if not messages_of().deck_live(view) or not ctrl or not ctrl.lobby_filter_decks then return false end
	if picker then release_picker() end
	local pr = profile_of()
	local p = { pool = {},
		deck = pr and pr.MEMORY and pr.MEMORY.deck, stake = pr and pr.MEMORY and pr.MEMORY.stake, viewed_stake = G.viewed_stake }
	for i, c in ipairs(G.P_CENTER_POOLS.Back) do p.pool[i] = c end
	picker = p
	p.opening = true
	local ok = pcall(function()
		if ctrl.lobby_filter_decks(view.settings.ruleset) < 1 then error("no deck to pick", 0) end
		if not pr.MEMORY then pr.MEMORY = {} end
		local preset = ctrl.lobby_preset(view.settings)
		local center = preset.back and G.P_CENTERS[preset.back]
		if type(opts) == "table" and opts.deck_key then center = G.P_CENTERS[(opts.deck_key:gsub("^d_", "b_"))] or center end -- back from the Cocktail editor
		local pooled = false
		for _, c in ipairs(G.P_CENTER_POOLS.Back) do if c == center then pooled = true end end
		pr.MEMORY.deck = (pooled and center or G.P_CENTER_POOLS.Back[1]).name
		local st = preset.stake_key and G.P_STAKES and G.P_STAKES[preset.stake_key]
		pr.MEMORY.stake = st and st.order or 1
		if type(opts) == "table" and type(opts.stake) == "number" then pr.MEMORY.stake = opts.stake end
		G.SETTINGS.paused = true
		set_play_label(p, native_text("b_select", "SELECT")) -- BMP deck_select.toml: PVP.LOBBY.code and localize('b_select')
		local def
		do
			local first = (pooled and center or G.P_CENTER_POOLS.Back[1]).key
			if pooled and center == G.P_CENTERS[preset.back] and preset.copies_back and G.P_CENTERS[preset.copies_back] then first = preset.copies_back end
			p.pages = run_select_session(view, { deck_key = first, stake = pr.MEMORY.stake })
			if p.pages then
				ctrl.lobby_filter_decks(view.settings.ruleset, true)
				local built, made = pcall(picker_definition, p.pages.tab)
				if built then def = made else run_select_fail(p, made, view.settings.ruleset) end -- a tab that fails to build: our own picker instead
			end
		end
		def = def or picker_definition()
		open_overlay("picker", "slatro_picker_back", def)
		local seed = G.OVERLAY_MENU and G.OVERLAY_MENU:get_UIE_by_ID("run_setup_seed")
		if seed then seed:remove() end -- BMP lobby_choose_deck (ui/lobby/code.lua:62): the seed row is removed, not hidden
		G.run_setup_seed = nil
		-- a stacked deck (x2 / x3) is on view as its base's copies choice: the lobby's current copy count comes up selected
		local at = preset.copies and preset.copies > 1 and preset.copies_back and G.P_CENTERS[preset.copies_back]
		if at and pooled and center == G.P_CENTERS[preset.back] and not p.pages and G.GAME and G.GAME.viewed_back then
			G.GAME.viewed_back:change_to(at)
			if G.sticker_card then G.sticker_card.sticker = get_deck_win_sticker(at) end
		end
	end)
	p.opening = false
	if not ok then
		release_picker()
		pcall(G.FUNCS.exit_overlay_menu)
		M.state.lobby = "could not open the deck picker"
		return false
	end
	return true
end

-- Close the picker (native state back first); the lobby page is behind it. Sends nothing.
local function close_picker()
	release_picker()
	pcall(G.FUNCS.exit_overlay_menu)
end

-- The run select's confirm: the deck (a native back key), the stake's pool index and key it picked. Every deck, a Cocktail included, sends
-- exactly what SELECT sends (EDIT MIX is on the deck page, not a detour).
function run_select_confirm(back, index, stake_key)
	return M.picker_select({ back = back, stake_key = stake_key })
end

-- The Cocktail deck card of the picker opens the recipe editor (BMP ZZ_cocktail.lua Card:click, :266-387): while the picker shows the
-- Cocktail deck, the deck's card instances get a click of their own (no wrap of Card:click; G.sticker_card is the run setup's top
-- card and its area holds the stack). The click reads what the player is looking at, never a server fact.
function M.picker_cocktail_route()
	if not (picker and M.overlay_is("picker")) then return end
	local top = G.sticker_card
	local area = top and top.area
	if not (area and area.cards) then return end
	for _, c in ipairs(area.cards) do
		if not c.bbr_cocktail_click then
			c.bbr_cocktail_click = true
			c.click = function() M.picker_edit_mix() end
		end
	end
end

-- SELECT: the host: one lobbySettings with the picked deck and stake (server keys), the lobby's other settings unchanged; the guest (Different
-- decks): one loadout with the pick. Then the lobby.
-- The deck is the picker's viewed back, the stake the native cycle's G.viewed_stake (an index into the Stake pool).
-- Returns true (the press is consumed: no run starts).
-- `pick` ({ back, stake_key }) is the choice the run select pages made (lib/compat/run_select.lua); without it the choice is read off the native screen.
function M.picker_select(pick)
	if not M.picker_active() then return false end
	local view, ctrl = M.state.lobby_view, M.ctrl
	local back, stake_key
	if type(pick) == "table" then
		back, stake_key = pick.back, pick.stake_key
	else
		pcall(function()
			back = G.GAME.viewed_back.effect.center.key
			stake_key = G.P_CENTER_POOLS.Stake[G.viewed_stake or 1].key
		end)
	end
	close_picker()
	if not messages_of().deck_live(view) or not ctrl or not ctrl.lobby_pick then return true end
	local s, why = ctrl.lobby_pick(view.settings, back, stake_key)
	if not s then M.state.lobby = why or "that pick is not available"; return true end
	local api = M.api
	if view.is_host then
		if api and api.lobby_set and not api.lobby_set(s) then M.state.lobby = "could not send the change - not connected" end
	else -- the guest's own pick in a Different-decks lobby: a loadout, never a lobbySettings
		local l = messages_of().loadout_of_pick(s, view.settings, M.cocktail_deck_kind(s.deck) ~= nil)
		if api and api.lobby_loadout and not api.lobby_loadout(l) then M.state.lobby = "could not send your deck - not connected" end
	end
	return true
end

-- The DECK DRAFT overlay (the Balatro League format): a 9-combo DECK x STAKE pool; status pill + the remaining
-- combos as a button grid (clickable on your turn: red = ban, green = pick) + the running ban list.
-- The SECOND player picks the final combo and BOTH play it. Re-shown on every draftUpdate; closed by
-- the matchStart adoption. The back button re-shows it (the draft can't be dismissed).

W.picker_held = function() return picker ~= nil end
W.release_picker, W.close_picker = release_picker, close_picker
end
