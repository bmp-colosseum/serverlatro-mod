-- Competitive menu part: connection hook points and the install step that defines every button action of the menus.
--
-- Technical notes:
-- Part of lib/ui_competitive.lua: the async hook points (bind_async, begin_connect, link status) and M.install, which defines every
-- G.FUNCS action of the screens. Called by lib/hooks/match.lua at mod install (frame 200). Delegates every action to the controller; never
-- touches G / Game / Card at chunk scope.
return function(M, W)
local messages_of, menus, kit, open_overlay = W.messages_of, W.menus, W.kit, W.open_overlay
local end_screen, end_select, end_show, end_deck_tab = W.end_screen, W.end_select, W.end_show, W.end_deck_tab
local open_menu_on = W.open_menu_on
M.api = nil
function M.bind_async(api) M.api = api end

-- Which screen/overlay generation a pending connect belongs to. BACK and re-opening the menu bump it, so a connect that
-- finishes after the player left (the runner does NOT drop a pending connect on a stage change) finds `gen` stale and
-- does nothing -- in particular it never begins a solo run or a lobby on a screen the player moved to.
M.gen = 0
M.state.connecting = false
function M.bump()
	M.gen = M.gen + 1
	M.state.connecting = false
	M.held = nil
end

-- The login-only boot connect (lib/resume.lua) reports here, in the words the CONNECT press uses. A connect the player started
-- themselves owns the line of text until it lands. M.held is the follow-up of a press made while the boot connect was in flight:
-- it runs when the boot connects (still the same overlay generation, stage and run), and is dropped, with the failure shown, when
-- the boot attempt fails (the boot keeps retrying on its own; a lobby must not appear minutes later).
function M.link_status(text)
	if M.state.connecting then return end
	text = tostring(text or "")
	local h = M.held
	if not h then M.state.status = text; return end
	if text:sub(1, 12) == "connected as" then
		M.held = nil
		M.state.status = text
		if h.gen ~= M.gen then return end
		if (G and G.STAGE) ~= h.stage0 or (G and G.GAME) ~= h.game0 then return end
		h.after(h.api, h.gen)
	elseif text == "not connected" then
		M.held = nil
		M.state[h.line] = "connection failed: could not reach the server"
	else
		M.state[h.line] = text
	end
end

local function async_api(ctrl)
	if M.api then return M.api end
	if ctrl.connect then return { connect = ctrl.connect, create_lobby = ctrl.create_lobby, join_lobby = ctrl.join_lobby } end
	return nil
end

-- Start a connect: "connecting..." at once, a second press sends nothing, and `after` runs only if the player is still on
-- this overlay (same generation, same stage and run) when the connect lands.
-- `line` names the state field the pressing screen shows ("status" = the ACCOUNT line, "lobby" = the PVP bar's line): every
-- outcome of the press that is not a success goes there, so a refused or failed connect is never written where the player is
-- not looking. Success ("connected as") is the connection's own state and always goes to status.
local function begin_connect(ctrl, after, line)
	line = line or "status"
	if M.state.connecting then return false end -- a second CONNECT while one is running: nothing sent
	local api = async_api(ctrl)
	if not (api and api.connect) then M.state[line] = "connection failed: no connector"; return false end
	-- the NAME field is an edit buffer over the saved name: a connect before the menu seeded it logs in with the saved name
	if M.state.username == "" then M.state.username = (ctrl.cfg().username or "") end
	local saved, why = ctrl.save_username(M.state.username)
	if saved == false then -- no name, no login: the server would have to invent one
		M.state[line] = tostring(why or "set a name first (ACCOUNT > NAME)")
		return false
	end
	M.state.connecting = true
	M.state[line] = "connecting..."
	local gen = M.gen
	local stage0, game0 = G and G.STAGE, G and G.GAME
	local began, why = api.connect(function(ok, err)
		if gen ~= M.gen then return end -- BACK / menu re-open since: this connect is not the player's any more
		M.state.connecting = false
		if (G and G.STAGE) ~= stage0 or (G and G.GAME) ~= game0 then return end -- moved to another screen/run
		if not ok then M.state[line] = "connection failed: " .. tostring(err); return end
		M.state.status = "connected as " .. tostring(ctrl.player_id())
		if after then after(api, gen) end
	end)
	if began == false then
		M.state.connecting = false
		-- the boot login (lib/resume.lua) already has the one connect in flight: the press joins it, no error, nothing sent; the boot
		-- machine reports the outcome on this same status line (link_status)
		if why == "connecting" then
			M.state[line] = "connecting..."
			-- a press that owes a follow-up (SOLO / RESUME / CREATE LOBBY / JOIN) holds it for the boot connect's outcome (M.link_status runs it
			-- with the same generation / stage / run check); a bare CONNECT has nothing owed
			if after then M.held = { after = after, api = api, gen = gen, stage0 = stage0, game0 = game0, line = line } end
			return false
		end
		M.state[line] = "connection busy: " .. tostring(why) .. " -- try again"
		return false
	end
	return true
end

local CREATING = "creating the lobby..."
local JOINING_LOBBY = "joining lobby"

-- Screenshot entry points (tools/capture-session.ps1 -MenuShots): canned local data through the real overlay builders,
-- no server and no match. Defined ONLY when the dev autopilot's menushots scenario is the process environment, so a
-- normal launch has no G.FUNCS.slatro_demo_* at all.
function M.install(ctrl)
	M.ctrl = ctrl
	-- Button handlers (plain G.FUNCS entries; safe to define unconditionally).
	-- Main-menu PVP button: the title's bottom menu becomes the pre-lobby bar (or the lobby page when a lobby is already open,
	-- e.g. a reconnect restored one).
	G.FUNCS.slatro_competitive_menu = function()
		M.bump()
		M.state.status = ctrl.connected() and ("connected as " .. tostring(ctrl.player_id())) or "not connected"
		local view = M.state.lobby_view
		if M.state.lobby_kind ~= "none" and type(view) == "table" then
			M.state.lobby = M.lobby_status_text(view)
			M.show_page("lobby", true)
		else
			M.state.lobby = ""
			M.show_page("prelobby", true)
		end
	end

	-- The status pill re-tints itself each frame from the status text (menus.status_kind): green connected, blue
	-- working, red failed, grey idle. A render of our own state, nothing native is read.
	G.FUNCS.slatro_status_tint = function(e)
		local st = e and e.config and e.config.ref_table
		local Menus = menus()
		local c = Menus.status_tint(G.C, Menus.status_kind(st and st.status))
		if e.config.colour ~= c then e.config.colour = c end
	end

	M.install_key_guard()
	M.install_demos(ctrl)

	-- C3: saving the NAME. The controller's own save_username (the bootstrap's) only writes the config; here an empty or over-long
	-- name is refused first (nothing saved, nothing sent) and, on a live connection with a changed name, one setName follows so the
	-- seat's name changes server-side. A login uses the saved name. Returns true, or false + the plain-English reason.
	local save_orig = ctrl.save_username
	ctrl.save_username = function(name)
		local clean, why = messages_of().clean_name(name)
		if not clean then return false, why end
		local before = ctrl.cfg and ctrl.cfg() and ctrl.cfg().username
		if save_orig then save_orig(clean) end
		if clean ~= before and ctrl.connected() and M.api and M.api.set_name then
			M.api.set_name(clean, function(ok, err)
				if not ok then M.state.status = tostring(err or "a name must be 1 to 16 characters") end
			end)
		end
		return true
	end

	G.FUNCS.slatro_inmatch_back = function() M.hide_in_match() end
	G.FUNCS.slatro_away_wait = function() -- BACK / Esc on the countdown modal: close it, the countdown state stays
		M.hide_away() -- after KEEP WAITING the clock tick (match_clock away_tick) puts the lasting CLAIM WIN plate up
	end
	-- LEAVE OLD MATCH: leaveMatch (concede), and only on the accept the refused create/join is repeated.
	G.FUNCS.slatro_leave_old_match = function()
		local retry = M.in_match_retry
		local api = M.api
		if not (api and api.leave_match) then M.state.lobby = "could not leave the old match - not connected"; return end
		api.leave_match(function(r, why)
			if r and r.accepted then
				M.hide_in_match()
				if retry then retry() end
			else
				M.state.lobby = "could not leave the old match: " .. tostring(why or "no answer")
			end
		end)
	end

	G.FUNCS.slatro_connect = function()
		begin_connect(ctrl)
	end

	G.FUNCS.slatro_bundle = function()
		M.set_bundle(ctrl.next_bundle(M.state.bundle))
	end

	-- The LOBBY tab pickers (host only): each press computes the NEXT value from the latest lobbyState (ctrl.lobby_next, the
	-- pure messages.lobby_next over the server's offers) and sends exactly one lobbySettings. Nothing is changed locally: the
	-- screen shows the new value when the server's next lobbyState says so, and a refusal lands on the status line.
	local function lobby_pick(field)
		return function()
			local view = M.state.lobby_view
			if type(view) ~= "table" or not view.is_host then return end
			local s = ctrl.lobby_next and ctrl.lobby_next(field, view.settings)
			if s and field == "ruleset" and s.ruleset == view.settings.ruleset then s = nil end -- the only offer: a no-op press must not un-ready the guest
			if not s then M.set_lobby_status("nothing else to pick here"); return end
			local api = async_api(ctrl)
			if api and api.lobby_set and not api.lobby_set(s) then M.set_lobby_status("could not send the change - not connected") end
		end
	end
	local ruleset_next = lobby_pick("ruleset")
	-- The `<` and `>` beside the lobby page's ruleset plate (host only). `>` is the bare press: the next offer. `<` lands on the offer
	-- before the current one by stepping lobby_next round the ring (ruleset_choices lists the offers current-first, so the last key is
	-- the previous one). Each sends exactly one lobbySettings; the plate changes when the server's next lobbyState says so.
	G.FUNCS.slatro_lobby_ruleset = function() return ruleset_next() end
	G.FUNCS.slatro_lobby_ruleset_prev = function()
		local view = M.state.lobby_view
		if type(view) ~= "table" or not view.is_host or not ctrl.lobby_next then return end
		local keys = M.ruleset_choices(ctrl, view.settings)
		local target = keys[#keys]
		if #keys < 2 or target == view.settings.ruleset then M.set_lobby_status("nothing else to pick here"); return end
		local s = view.settings
		for _ = 1, 32 do
			s = ctrl.lobby_next("ruleset", s)
			if not s or s.ruleset == target then break end
		end
		if not s or s.ruleset ~= target then M.set_lobby_status("nothing else to pick here"); return end
		local api = async_api(ctrl)
		if api and api.lobby_set and not api.lobby_set(s) then M.set_lobby_status("could not send the change - not connected") end
	end
	G.FUNCS.slatro_avatar_col = function(args)
		M.pick_avatar_col(ctrl, type(args) == "table" and args.to_key or nil)
	end
	-- CHOOSE AVATAR (account tab): the joker picker; a click on a card saves and sends the pick and goes back to the account tab,
	-- as does BACK. The page cycle rebuilds the picker on the page it moved to.
	-- Opened from your own lobby seat card (M.state.avatar_from_lobby), a pick or BACK just closes the picker: the lobby page is
	-- still under it and redraws from the server's lobbyState echo of the new joker.
	local function back_to_account()
		if M.state.avatar_from_lobby then
			M.state.avatar_from_lobby = nil
			pcall(function() G.FUNCS.exit_overlay_menu() end)
		else
			open_menu_on("ACCOUNT")
		end
	end
	local function on_pick(key)
		M.pick_avatar_joker(ctrl, key)
		back_to_account()
	end
	G.FUNCS.slatro_open_avatar_picker = function()
		M.state.avatar_from_lobby = nil
		if not M.open_avatar_picker(ctrl, nil, on_pick) then M.state.status = "could not open the avatar picker" end
	end
	G.FUNCS.slatro_lobby_avatar = function()
		M.state.avatar_from_lobby = true
		if not M.open_avatar_picker(ctrl, nil, on_pick) then M.state.avatar_from_lobby = nil end
	end
	G.FUNCS.slatro_avatar_page = function(args)
		local to = type(args) == "table" and tonumber(args.to_key) or nil
		M.open_avatar_picker(ctrl, to, on_pick)
	end
	G.FUNCS.slatro_avatar_back = back_to_account

	-- The deck + stake box (host only): opens the native run setup on the lobby's deck and stake; SELECT sends one lobbySettings
	-- (M.picker_select), BACK (and Esc) sends nothing and returns to the lobby tab.
	G.FUNCS.slatro_lobby_choose_deck = function() M.open_picker() end
	G.FUNCS.slatro_picker_back = function() if W.picker_held() then W.close_picker() end end
	-- the picker's copies selector (x1 / x2 / x3 of the deck on view): the cycle's callback, and the per-frame rebuild when the deck changes
	G.FUNCS.slatro_picker_copies = function(args) if W.picker_held() then M.picker_set_copies(args and args.to_key) end end
	G.FUNCS.slatro_picker_copies_check = function(e) M.picker_copies_check(e) end

	-- READY (guest only): a toggle. One ready{true}, and again ready{false} when pressed ready; the label and colour follow the
	-- server's flag (the next lobbyState), the press only sends.
	G.FUNCS.slatro_lobby_ready = function()
		local view = M.state.lobby_view
		if type(view) ~= "table" or view.is_host then return end
		local api = async_api(ctrl)
		if api and api.lobby_ready and not api.lobby_ready(not view.guest_ready, view.settings and view.settings.rev) then M.state.lobby = "could not send READY - not connected" end
	end

	-- START GAME (host only; enabled by the page only while the guest is ready): one startMatch. The server still refuses with
	-- an English reason if the guest is not ready, which lands on the status line.
	G.FUNCS.slatro_lobby_start = function()
		local view = M.state.lobby_view
		if type(view) ~= "table" or not view.is_host then return end
		local api = async_api(ctrl)
		if api and api.lobby_start and not api.lobby_start() then M.state.lobby = "could not start - not connected" end
	end

	-- VIEW CODE shows the code on the button; COPY CODE puts it on the clipboard and says COPIED for 1.5 s.
	G.FUNCS.slatro_lobby_view_code = function() M.state.code_shown = not M.state.code_shown end
	G.FUNCS.slatro_lobby_copy_code = function()
		local lv = rawget(_G, "love")
		if lv and lv.system and lv.system.setClipboardText and M.state.lob_code ~= "" then
			pcall(lv.system.setClipboardText, M.state.lob_code)
			M.state.copied_at = M.now()
		end
	end
	G.FUNCS.slatro_code_tint = function(e)
		local st = M.state
		local code, copy, copied = menus().code_labels(st.lob_code, st.code_shown, M.now(), st.copied_at)
		st.code_label, st.copy_label = code, copy
		local view_c, copy_c = menus().code_colours(G.C, st.code_shown, copied)
		if e and e.config then e.config.colour = e.config.id == "slatro_copy_code_button" and copy_c or view_c end
	end

	-- COPY MY OVERLAY LINK (the mod settings tab) puts the seat link (the server's overlayLink on its web base) on the clipboard and
	-- says COPIED! for 1.5 s; the link is never logged. The switch itself is a settings row (lib/hooks/match_lobby.lua).
	G.FUNCS.slatro_overlay_copy = function()
		local lv = rawget(_G, "love")
		local url = M.state.overlay_url
		if url and lv and lv.system and lv.system.setClipboardText then
			pcall(lv.system.setClipboardText, url)
			M.state.overlay_copied_at = M.now()
		end
	end
	G.FUNCS.slatro_overlay_tint = function()
		local st = M.state
		st.overlay_copy_label = W.stream_overlay().copy_label(M.now(), st.overlay_copied_at)
	end

	-- COCKTAIL: the recipe editor (host edits, guest reads; in a Different-decks lobby the guest edits their own). Every host edit is one
	-- lobbySettings carrying the recipe, every guest edit one loadout.
	local function send_cocktail(recipe)
		local view = M.state.lobby_view
		if type(view) ~= "table" or not recipe or not messages_of().cocktail_editable(view) then return end
		local api = async_api(ctrl)
		if not view.is_host then -- the guest's own recipe in a Different-decks lobby: a loadout on the Cocktail deck
			local l = { deck = view.settings.deck, stake = view.settings.stake, cocktail = recipe }
			if api and api.lobby_loadout and not api.lobby_loadout(l) then M.state.lobby = "could not send your recipe - not connected" end
			return
		end
		local s = {}
		for k, v in pairs(view.settings or {}) do s[k] = v end
		s.cocktail = recipe
		if api and api.lobby_set and not api.lobby_set(s) then M.state.lobby = "could not send the change - not connected" end
	end

	-- BACK: the screen the editor was opened from (the picker on the Cocktail deck and its stake), else the page.
	G.FUNCS.slatro_cocktail_back = function() M.leave_to_origin() end
	G.FUNCS.slatro_cocktail_send = send_cocktail
	-- the Deck copies selector (Off / 2 / 3): its option index is the cap; one lobbySettings with the clamped recipe and the suffix
	G.FUNCS.slatro_cocktail_cap = function(args) send_cocktail(M.cocktail_set_cap(M.state.lobby_view, args and args.to_key)) end
	G.FUNCS.slatro_cocktail_stickers =function() send_cocktail(M.cocktail_flip_stickers(M.state.lobby_view)) end

	-- Pre-lobby bar: PRACTICE / ACCOUNT open our tabbed overlay; ENTER CODE the join overlay; PASTE CODE joins with the clipboard.
	-- PRACTICE opens the same lobby screen the PvP lobbies use: a lobby with the host alone on a solo seat (the server's mode word
	-- "solo"), with the same ruleset / deck / stake pickers and a START GAME button. Only a held solo run keeps the old tab, because
	-- RESUME RUN lives there (resumeRun, never a new lobby). The lobby page that arrives is the server's lobbyState, never this press.
	-- Defined after create_lobby (below); see slatro_prelobby_practice there.
	-- ACCOUNT on the bar: the name and CONNECT, on the Account tab of the tabbed overlay.
	G.FUNCS.slatro_prelobby_account = function()
		M.bump()
		M.state.status = ctrl.connected() and ("connected as " .. tostring(ctrl.player_id())) or "not connected"
		open_menu_on("ACCOUNT")
	end
	G.FUNCS.slatro_prelobby_enter_code = function()
		M.state.join_code = M.join_code_on_open(M.state.join_code, M.state.join_refused)
		M.state.join_refused = false
		pcall(function()
			open_overlay("joincode", "slatro_join_back", create_UIBox_generic_options({ back_func = "slatro_join_back",
				contents = menus().join_content(kit(), { state = M.state, callbacks = M.callbacks(ctrl) }) }))
		end)
	end
	G.FUNCS.slatro_prelobby_paste = function()
		local lv = rawget(_G, "love")
		local clip = lv and lv.system and lv.system.getClipboardText and lv.system.getClipboardText() or ""
		local code = M.normalize_code(clip)
		if code == "" then M.state.lobby = "the clipboard holds no lobby code"; return end
		M.state.join_code = code
		G.FUNCS.slatro_lobby_join()
	end

	-- RESUME RUN (the label while the server holds a solo run): resumeRun, never newRun. When the line is up and the server
	-- says nothing is held (a NO_RUN, or authed.resumable no longer "solo") the player is told and the label goes back to
	-- SOLO RUN; a fresh run is never started in place of the one they asked to resume.
	G.FUNCS.slatro_solo = function()
		local resuming = ctrl.resumable and ctrl.resumable() == "solo"
		begin_connect(ctrl, function(api)
			if resuming then
				local function nothing(msg)
					M.state.status = msg or "Nothing to resume."
					M.reopen_play(ctrl)
				end
				if ctrl.resumable() ~= "solo" or not api.resume_solo then nothing("Nothing to resume."); return end
				M.state.status = "resuming your run..."
				api.resume_solo(function(ok, msg)
					if not ok then nothing(msg) end -- on success the adoption closes the overlay and starts the native run
				end)
				return
			end
			ctrl.start_solo(M.state.seed, M.state.bundle)
			pcall(function() G.FUNCS.exit_overlay_menu() end)
			-- Open the NATIVE deck/stake election screen (what setup_run does internally -- setup_run itself
			-- needs a button element and crashes on e.config.id when called programmatically). The player picks
			-- deck + stake there; PLAY then fires start_run -> the competitive-gated go online forwards both.
			pcall(function()
				G.SETTINGS.paused = true
				G.FUNCS.overlay_menu({ definition = G.UIDEF.run_setup() })
			end)
		end)
	end

	-- CREATE LOBBY: connect if needed, ask for a lobby. The code and both names arrive with the server's lobbyState push
	-- (set_lobby_view); the lobbyCreated reply only says it worked. Every late callback checks the overlay generation.
	-- The Lab menu's PLAY WITH A FRIEND presses this same action with ref_table { lab = true } (lib/ui/lab.lua menu_content): the
	-- request then asks for a Lab lobby and the Lab overlay closes so the bar's status line shows the outcome. Whether the lobby that
	-- arrives IS a Lab lobby is the server's lobbyState.lab, never this press.
	-- One guard for both presses: a lobby already open, or a create / join in flight, makes a press do nothing at all.
	local function can_create()
		return M.state.lobby_kind == "none" and M.state.lobby ~= CREATING and M.state.lobby:sub(1, #JOINING_LOBBY) ~= JOINING_LOBBY
	end
	local function create_lobby(opts)
		if not can_create() then return end
		begin_connect(ctrl, function(api, gen)
			if not api.create_lobby then M.state.lobby = "could not create the lobby: this build has no lobbies"; return end
			M.state.lobby = CREATING
			api.create_lobby(function(created, v, in_match)
				if gen ~= M.gen or M.state.lobby ~= CREATING then return end -- left the overlay, or the lobbyState already spoke
				if in_match then
					M.state.lobby = tostring(v)
					M.show_in_match(v, function() create_lobby(opts) end)
				elseif not created then M.state.lobby = "could not create the lobby: " .. tostring(v) end
			end, opts)
		end, "lobby")
	end
	G.FUNCS.slatro_prelobby_practice = function()
		M.bump()
		M.state.status = ctrl.connected() and ("connected as " .. tostring(ctrl.player_id())) or "not connected"
		if ctrl.resumable and ctrl.resumable() == "solo" then open_menu_on("PRACTICE"); return end
		if not can_create() then return end
		create_lobby({ practice = true }) -- the server marks the lobby practice; the page reads that mark back from lobbyState
	end
	G.FUNCS.slatro_lobby_create = function(e)
		local rt = type(e) == "table" and type(e.config) == "table" and e.config.ref_table or nil
		local lab = type(rt) == "table" and rt.lab == true
		if not can_create() then return end -- checked before the overlay closes, so a busy press leaves the Lab menu up
		if lab then pcall(function() G.FUNCS.exit_overlay_menu() end) end
		create_lobby(lab and { lab = true } or nil)
	end

	-- JOIN: send the typed code. Success has no reply of its own (the server seats us and pushes lobbyState), so the line
	-- keeps saying "joining" until set_lobby_view moves it on; a refusal comes back through the callback in plain English.
	G.FUNCS.slatro_lobby_join = function()
		local code = M.normalize_code(M.state.join_code)
		M.state.join_code = code
		if M.state.lobby_kind ~= "none" then M.state.lobby = "you already have a lobby open - BACK leaves it"; return end
		if M.state.lobby == CREATING or M.state.lobby:sub(1, #JOINING_LOBBY) == JOINING_LOBBY then return end
		if code == "" then M.state.lobby = "type the lobby code first"; return end
		begin_connect(ctrl, function(api, gen)
			if not api.join_lobby then M.state.lobby = "could not join: this build has no lobbies"; return end
			local line = JOINING_LOBBY .. " " .. code .. "..."
			M.state.lobby = line
			api.join_lobby(code, function(joined, why, in_match)
				if gen ~= M.gen or M.state.lobby ~= line then return end
				if in_match then
					M.state.join_refused = true
					M.state.lobby = tostring(why)
					M.show_in_match(why, function() M.state.join_code = code; G.FUNCS.slatro_lobby_join() end)
				elseif not joined then M.state.join_refused = true; M.state.lobby = "could not join: " .. tostring(why) end
			end)
		end, "lobby")
	end

	-- LEAVE LOBBY (and a BACK pressed while a lobby is up): ONE leaveLobby to the server; the page changes only on its ack
	-- (match.lua lobby_leave -> set_lobby_view(nil) -> the pre-lobby bar) and the socket stays open. A refusal is the server's English
	-- on the status line and the page stays. Nothing could be sent (no line): the local exit, the connection is gone anyway.
	local function leave_lobby()
		M.bump()
		local api = M.api
		local sent = api and api.lobby_leave and api.lobby_leave(function(done, why)
			if done then
				if M.overlay_is() then pcall(function() G.FUNCS.exit_overlay_menu() end) end
			else
				M.state.lobby = tostring(why or "could not leave the lobby")
			end
		end)
		if sent then return end -- sent, or an earlier press is still waiting on the server
		pcall(function() G.FUNCS.exit_overlay_menu() end)
		if not ctrl.run_live() then ctrl.leave_competitive() end
		M.restore_title()
		M.set_lobby_view(nil)
	end
	G.FUNCS.slatro_lobby_leave = leave_lobby

	-- Pre-lobby BACK: leave competitive mode (unless a run is live) and put the vanilla title menu back. With a lobby up it is LEAVE LOBBY.
	G.FUNCS.slatro_back = function()
		if M.state.lobby_kind ~= "none" and not ctrl.run_live() then return leave_lobby() end
		M.bump() -- a pending connect / lobby request now belongs to no one
		if not ctrl.run_live() then ctrl.leave_competitive() end -- no live run -> fully back to vanilla
		M.state.lobby = ""
		M.restore_title()
	end

	-- BACK on our overlays over the page: close the overlay, the page behind stays.
	G.FUNCS.slatro_menu_back = function() pcall(function() G.FUNCS.exit_overlay_menu() end) end

	-- Match-end screen (show_match_end): Esc does nothing (REMATCH / MAIN MENU are the exits); the player cycle swaps the joker
	-- area's cards and the heading in place (end_select); View Deck's BACK rebuilds from end_state; Copy puts the whole reveal key
	-- on the clipboard.
	G.FUNCS.slatro_end_esc = function() end
	G.FUNCS.slatro_end_player = function(args)
		if args and args.to_key then pcall(end_select, args.to_key) end
	end
	-- The Rematch button, every frame: its colour and whether it can be pressed, from the table the server's rematch pushes write.
	G.FUNCS.slatro_rematch_button = function(e)
		local r = e and e.config and e.config.ref_table
		if type(r) ~= "table" then return end
		e.config.colour = r.enabled and G.C.GREEN or G.C.UI.BACKGROUND_INACTIVE
		e.config.button = r.enabled and "slatro_rematch" or nil
	end
	G.FUNCS.slatro_end_back = function() pcall(end_show, W.end_state() and W.end_state().sel or 1, false) end
	G.FUNCS.slatro_end_copy_seed = function()
		local seed = W.end_state() and W.end_state().model.seed
		local lv = rawget(_G, "love")
		if seed and lv and lv.system and lv.system.setClipboardText then pcall(lv.system.setClipboardText, seed) end
	end
	-- Match History: this match's page in the system browser (the URL is built by end_screen.history_url when the result arrives)
	G.FUNCS.slatro_end_history = function()
		local url = W.end_state() and W.end_state().model.history_url
		local lv = rawget(_G, "love")
		if url and lv and lv.system and lv.system.openURL then pcall(lv.system.openURL, url) end
	end
	G.FUNCS.slatro_end_view_deck = function()
		pcall(function()
			local es, st = end_screen(), W.end_state()
			if not st then return end
			local m = st.model
			local tabs = {}
			for _, t in ipairs(es.deck_tabs(m)) do
				tabs[#tabs + 1] = { label = t.label, chosen = t.chosen, tab_definition_function = end_deck_tab(es.deck_of(m, t.player)) }
			end
			if #tabs == 0 then return end
			open_overlay("end_deck", "slatro_end_back", create_UIBox_generic_options({ back_func = "slatro_end_back", contents = {
				create_tabs({ tabs = tabs, tab_h = 8, snap_to_nav = true }) } }))
		end)
	end
	G.FUNCS.slatro_join_back = G.FUNCS.slatro_menu_back

	-- Main-menu COMPETITIVE button: wrap the vanilla builder and APPEND our button to the button column
	-- (vanilla Play is untouched -- the mode split). The node path mirrors the vanilla layout; if the
	-- layout ever shifts, the pcall leaves the vanilla menu intact (the overlay is still reachable for
	-- debugging via G.FUNCS.slatro_competitive_menu).
	-- The lovely patch menu.main_menu_buttons (lovely/menu.toml) calls BB.main_menu_buttons(t) on the definition the native builder
	-- just made, before its `return t` (an in-place edit, the same table is returned). Registered here, at mod load: exactly when the
	-- old wrap was installed, so the first main-menu build has it. No online check (the menu exists before a session).
	if BB then
		-- The "Serverlatro" label under the top-right Steamodded version text: BMP 0.5.5's version box (ui/main_menu/version_display.lua),
		-- one per menu: kept in a module local, rebuilt only when the old one was removed (Node:remove sets .REMOVED).
		local version_box
		-- Row 1 "Serverlatro"; row 2 the release number ("beta r479", updater_core.beta_label) when this is a release build.
		local function version_rows()
			local function row(text, scale)
				return { n = G.UIT.R, config = { align = "cm" }, nodes = { { n = G.UIT.T, config = { scale = scale, text = text, colour = G.C.UI.TEXT_LIGHT } } } }
			end
			local rows = { row("Serverlatro", 0.3) }
			local okv, v = pcall(function() return SMODS.Mods["serverlatro"].version end)
			local label = okv and W.load_lib("lib/updater_core.lua").beta_label(v) or nil
			if label then rows[#rows + 1] = row(label, 0.25) end
			-- row 3: the self-updater's live line ("Downloading update beta r480...", "Just updated to beta r480"); a ref_table text node
			-- re-reads BB.update_notice.text every frame, so the updater only writes the string
			local notice = BB.update_notice
			if type(notice) == "table" then
				rows[#rows + 1] = { n = G.UIT.R, config = { align = "cm" }, nodes = { { n = G.UIT.T, config = { scale = 0.25, text = "", ref_table = notice, ref_value = "text", colour = G.C.GOLD } } } }
			end
			return rows
		end
		local function ensure_version_box()
			if version_box and not version_box.REMOVED then return end
			version_box = UIBox({
				definition = { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.UI.TRANSPARENT_DARK }, nodes = version_rows() },
				config = { align = "tri", bond = "Weak", offset = { x = 0, y = 0.6 }, major = G.ROOM_ATTACH },
			})
		end
		BB.main_menu_buttons = function(menu)
			pcall(function() menus().attach_main_menu_button(kit(), menu) end)
			pcall(ensure_version_box)
		end
	end
end

end
