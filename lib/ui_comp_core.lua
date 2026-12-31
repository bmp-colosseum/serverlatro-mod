-- Competitive menu part, loaded first: lazy loaders, the overlay registry, the live menu state and tiny layout helpers.
--
-- Technical notes:
-- Part of lib/ui_competitive.lua: the lazy lib loaders, the native kit, the overlay registry (open_overlay / origin_for), the Enter guard,
-- the live state table (M.state) and the three tiny node helpers (text / bound / row). Loaded first by lib/ui_competitive.lua; every other
-- part reads these through W. Never draws a screen of its own and never reads a native table to decide anything.
return function(M, W)
local load_lib = W.load_lib
local messages_lib
local function messages_of()
	messages_lib = messages_lib or load_lib("lib/messages.lua")
	return messages_lib
end

local menus_lib
local match_hud_lib
local function match_hud()
	match_hud_lib = match_hud_lib or load_lib("lib/ui/match_hud.lua")
	return match_hud_lib
end
local function menus()
	menus_lib = menus_lib or load_lib("lib/ui/menus.lua")
	return menus_lib
end

-- The native constructors the pure builders take (looked up at call time, never at chunk scope).
local nemesis_lib
local function nemesis_avatar(key, size)
	nemesis_lib = nemesis_lib or load_lib("lib/ui/nemesis.lua")
	return (nemesis_lib.sprite({ G = G, AnimatedSprite = rawget(_G, "AnimatedSprite") }, key, size))
end

local function kit()
	nemesis_lib = nemesis_lib or load_lib("lib/ui/nemesis.lua")
	return { UIT = G.UIT, C = G.C, button = UIBox_button, input = create_text_input, avatar = nemesis_avatar, nemesis = nemesis_lib,
		tabs = rawget(_G, "create_tabs"), generic = create_UIBox_generic_options, mix = rawget(_G, "mix_colours"),
		cycle = rawget(_G, "create_option_cycle"), toggle = rawget(_G, "create_toggle"), hex = rawget(_G, "HEX"), chip = M.mode_chip,
		dyna = rawget(_G, "DynaText") and function(o) return DynaText(o) end or nil,
		score_row = rawget(_G, "create_UIBox_round_scores_row"),
		watching = function() return M.watching ~= nil and M.watching() == true end } -- watching a finished game (set by lib/ui/watch_ui.lua): the end screen offers the list
end

-- ---------------------------------------------------------------------------------------------------
-- Our overlay registry. Every overlay of ours opens through open_overlay, which remembers the native object it
-- created; "is our overlay up" is then identity (G.OVERLAY_MENU is the object we made), never a guess from state.
-- ---------------------------------------------------------------------------------------------------
M.overlay = nil -- { kind = "menu"|"draft"|"first"|"end", ref = <the UIBox> }

-- (the lobby deck/stake picker's saved native state, `picker` / release_picker, lives in lib/ui_comp_lobby.lua; open_overlay asks it through W)

-- `origin` is where BACK returns to: the ONE place that fact lives (set here when a screen is opened from another of ours, read by
-- M.leave_to_origin, gone with the overlay). nil = BACK just closes the overlay and the page behind shows.
--   { kind = "picker", deck_key = .., stake = .. } the deck picker, on that deck and stake
local function open_overlay(kind, back, definition, config, origin)
	if W.picker_held() and kind ~= "picker" then W.release_picker() end -- another overlay of ours takes the screen: put the native state back first
	G.FUNCS.overlay_menu({ definition = definition, config = config })
	M.overlay = { kind = kind, back = back, ref = G.OVERLAY_MENU, origin = origin }
end

-- The origin a screen of `kind` opens with: an explicit one (a fresh open from another screen), else the one already on screen when
-- the screen is rebuilt in place (a lobbyState changed what it shows), else none.
local function origin_for(kind, opts)
	if type(opts) == "table" and opts.origin ~= nil then return opts.origin end
	if M.overlay_is(kind) then return M.overlay.origin end
	return nil
end

function M.overlay_is(kind)
	local o = M.overlay
	if o ~= nil and o.ref == nil and G.OVERLAY_MENU ~= nil then o.ref = G.OVERLAY_MENU end -- vanilla opened the screen we handed its definition to
	return o ~= nil and G.OVERLAY_MENU ~= nil and G.OVERLAY_MENU == o.ref and (kind == nil or o.kind == kind)
end

-- ---------------------------------------------------------------------------------------------------
-- The Enter guard. While one of our overlays is up, Enter is ours alone: if a field is hooked it is the field's
-- confirm (vanilla's own RETURN path: callback, release the hook), otherwise it is swallowed. Either way no other
-- mod's Enter binding (HandyBalatro's cash-out / skip-booster, an SMODS keybind) and nothing in the controller
-- ever sees it, so it can neither close nor act on the screen behind the overlay. Installed as a wrap of
-- love.keypressed, which runs before any lovely patch inside it. Returns true = consumed.
-- ---------------------------------------------------------------------------------------------------
local ENTER = { ["return"] = true, kpenter = true, enter = true }

-- Esc on one of our overlays is the overlay's own BACK button: native Esc calls exit_overlay_menu directly and would
-- skip the back_func (slatro_draft_back re-shows the undismissable draft, slatro_back leaves competitive mode).
-- A hooked text field takes the first Esc itself (vanilla only unfocuses it); the second one is ours.
function M.handle_escape(key)
	if key ~= "escape" or not M.overlay_is() then return false end
	if G.CONTROLLER and G.CONTROLLER.text_input_hook then return false end
	local back = G.FUNCS[M.overlay.back]
	if back then back() end
	return true
end

function M.handle_enter(key)
	if M.handle_escape(key) then return true end
	if not ENTER[key] or not M.overlay_is() then return false end
	if G.CONTROLLER and G.CONTROLLER.text_input_hook and G.FUNCS.text_input_key then
		pcall(G.FUNCS.text_input_key, { key = "return" })
	end
	return true
end

-- The watch hotkeys (1-5, H, Space, Left / Right, Up / Down; R is swallowed): ONE handler, set by lib/ui/watch_ui.lua at install as
-- M.watch_key. It answers false unless a watch is on and no text field or overlay has the keys. Returns true = consumed.
function M.handle_watch(key)
	local h = M.watch_key
	if not h then return false end
	return h(key) == true
end

-- The release is half of the key event: HandyBalatro's Enter binds fire on release (its trigger mode 2) and SMODS
-- 'released' keybinds run from key_release_update. So the release of an Enter whose press we consumed is consumed
-- too; `swallowed` pairs them even if the overlay changed in between.
function M.install_key_guard()
	local lv = rawget(_G, "love")
	if M.key_guard or not (lv and lv.keypressed) then return false end
	local orig, orig_release = lv.keypressed, lv.keyreleased
	local swallowed = {}
	lv.keypressed = function(key, ...)
		local took_w, watch_took = pcall(M.handle_watch, key)
		if took_w and watch_took then swallowed[key] = true; return end
		local ok, consumed = pcall(M.handle_enter, key)
		if ok and consumed then swallowed[key] = true; return end
		return orig(key, ...)
	end
	if orig_release then
		lv.keyreleased = function(key, ...)
			if swallowed[key] then swallowed[key] = nil; return end
			return orig_release(key, ...)
		end
	end
	M.key_guard = orig
	return true
end

-- Live UI state (ref_table bindings read these; buttons write them).
M.state = {
	username = "", -- the saved name (build_menu fills it from the config); empty is refused, there is no default name
	seed = "",
	bundle = nil, -- the solo bundle name (set from ctrl.next_bundle when the menu builds)
	bundle_line = "",
	status = "not connected",
	lobby = "",      -- the LOBBY tab's status line
	join_code = "",  -- the JOIN field
	join_refused = false, -- the server refused the last join: the next open of the join screen keeps join_code
	-- the lobby as the latest lobbyState says it (set_lobby_view): live-bound text of the LOBBY tab
	lobby_view = nil, lobby_kind = "none", -- "none" | "host" | "guest"
	lob_code = "", lob_host = "", lob_guest = "", lob_ruleset = "", lob_deck = "", lob_stake = "",
	code_label = "VIEW CODE", copy_label = "COPY CODE", code_shown = false, copied_at = nil, -- the lobby code panel (VIEW CODE / COPY CODE)
	-- the stream overlay row: the full link of this seat (overlayLink push on the server's web base; a secret, never logged), the copy
	-- button's live label and the clock stamp of the last copy
	overlay_url = nil, overlay_copy_label = "COPY MY OVERLAY LINK", overlay_copied_at = nil,
}

-- What a typed lobby code means: letters and digits only, upper-case (the field is all-caps already). Pure.
function M.normalize_code(s)
	return (tostring(s or ""):upper():gsub("[^A-Z0-9]", ""))
end

-- What the JOIN field holds when the join screen opens: a fresh open starts empty; a retry after the server refused the
-- last join keeps the text. `refused` comes from the server's join refusal, never from native state. Pure.
function M.join_code_on_open(code, refused)
	if refused then return tostring(code or "") end
	return ""
end

-- The default status line under a lobby view. Pure.
function M.lobby_status_text(view)
	if type(view) ~= "table" then return "" end
	-- the server's reason this lobby's game mode cannot start with the players present (lobbyState.startBlocker), word for word, for
	-- host and guest alike; absent = the usual ready/start line below
	if type(view.start_blocker) == "string" then return view.start_blocker end
	if view.is_host then
		-- a lobby that lists its players: the host's line follows the server's canStart (the pair's "the guest" has no meaning among several
		-- players)
		if view.seat_info then
			if view.can_start then return "Everyone is ready - press START GAME" end
			return "Waiting for players to press READY"
		end
		if not view.guest_present then
			-- a practice lobby has no code to share (the server's lobbyState.practice)
			if view.practice then return "press START GAME to play" end
			if view.can_start then return "share the code, or press START GAME to play alone" end
			return "waiting for a friend - share the code"
		end
		if view.guest_ready then return tostring(view.guest_name) .. " is ready - press START GAME" end
		return "waiting for " .. tostring(view.guest_name) .. " to press READY"
	end
	if view.guest_ready then return "waiting for the host to start" end
	return "press READY when you are set"
end

local function text(s, scale, colour)
	return { n = G.UIT.T, config = { text = s, scale = scale or 0.4, colour = colour or G.C.UI.TEXT_LIGHT } }
end

-- A live-updating text node bound to tbl[key] (native ref binding).
local function bound(tbl, key, scale, colour)
	return { n = G.UIT.T, config = { ref_table = tbl, ref_value = key,
		scale = scale or 0.35, colour = colour or G.C.UI.TEXT_LIGHT } }
end

local function row(nodes, padding)
	return { n = G.UIT.R, config = { align = "cm", padding = padding or 0.08 }, nodes = nodes }
end

-- The chosen solo bundle (a name from the generated bundles table, offered by ctrl.next_bundle) and its live label.
function M.set_bundle(name)
	M.state.bundle = name
	M.state.bundle_line = "Bundle: " .. tostring(name)
end


W.messages_of, W.menus, W.match_hud, W.kit = messages_of, menus, match_hud, kit
W.open_overlay, W.origin_for, W.text, W.bound, W.row = open_overlay, origin_for, text, bound, row
end
