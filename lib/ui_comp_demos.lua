-- Competitive menu part: screenshot entry points with canned data. Only defined when SRVLATRO_AUTOPILOT=menushots.
--
-- Technical notes:
-- Part of lib/ui_competitive.lua: the screenshot entry points (G.FUNCS.slatro_demo_*), canned local data through the real builders.
-- Called once from M.install; defined ONLY when SRVLATRO_AUTOPILOT=menushots, so a normal launch has none of them. Never talks to a
-- server and never runs outside the dev autopilot.
return function(M, W)
local end_screen, open_menu_on = W.end_screen, W.open_menu_on
local DEMO_DRAFT = {
	phase = "BAN", yourTurn = true, bansLeftThisTurn = 1, game = 2,
	pool = {
		-- an Expanded pool as the server sends it: the Violet, Orange and Cocktail decks and a Spectral+ tile. The first three carry
		-- the keys only (no deckName / stakeName), so the shot also proves the mod's own name lookup.
		{ index = 1, deck = "d_srv_violet", stake = "GOLD" }, { index = 2, deck = "d_srv_orange", stake = "SPECTRAL_PLUS" },
		{ index = 3, deck = "d_srv_cocktail", stake = "WHITE" }, { index = 4, deck = "d_green", stake = "GREEN", deckName = "Green Deck", stakeName = "Green Stake" },
		{ index = 5, deck = "d_black", stake = "PURPLE", deckName = "Black Deck", stakeName = "Purple Stake" }, { index = 6, deck = "d_plasma", stake = "SPECTRAL_PLUS", deckName = "Plasma Deck", stakeName = "Spectral+ Stake" },
		{ index = 7, deck = "d_zodiac", stake = "BLACK", deckName = "Zodiac Deck", stakeName = "Black Stake" }, { index = 8, deck = "d_ghost", stake = "GOLD", deckName = "Ghost Deck", stakeName = "Gold Stake" },
		{ index = 9, deck = "d_abandoned", stake = "WHITE", deckName = "Abandoned Deck", stakeName = "White Stake" },
	},
	remaining = { 1, 2, 3, 4, 5, 6, 7 }, banned = { 8, 9 },
}
-- A lobbyState push as the server sends it, for the lobby screens' captures.
local DEMO_LOBBY = {
	code = "K7Q2M", host = { name = "Alex" }, guest = { name = "Rival" },
	settings = { ruleset = "standard", deck = "d_red", stake = "WHITE", draft = false },
}

local DEMO_SECOND_RULESET = "small-world" -- demo only: the real name is whatever the server offers

function M.install_demos(ctrl)
	if os.getenv("SRVLATRO_AUTOPILOT") ~= "menushots" then return end
	-- A capture has no player: the sandbox window's idle cursor sits at its centre and hover-tints (G.C.UI.HOVER, engine/ui.lua:763)
	-- whichever button lands there - a "darker RULES" on the guest page, a darker COCKTAIL on the host's. The controller reads the cursor
	-- from love.mouse.getPosition (engine/controller.lua:177): park it off the window for the screenshot run only.
	local lv = rawget(_G, "love")
	if lv and lv.mouse then lv.mouse.getPosition = function() return -1000, -1000 end end
	-- the shot has no authed offers: the demo ruleset reads the server's displayName like the real lobby does
	local base_label = ctrl and ctrl.ruleset_label
	if ctrl then
		ctrl.ruleset_label = function(name)
			local l = base_label and base_label(name) or tostring(name)
			if l == name and name == DEMO_LOBBY.settings.ruleset then return "Standard" end
			if name == DEMO_SECOND_RULESET then return "Small World" end
			return l
		end
		-- the shot has one authed offer at most: a second demo offer shows the host's ruleset cycle (two or more offers = a cycle)
		local base_next = ctrl.lobby_next
		ctrl.lobby_next = function(field, settings)
			if field == "ruleset" and type(settings) == "table" and (settings.ruleset == DEMO_LOBBY.settings.ruleset or settings.ruleset == DEMO_SECOND_RULESET) then
				local nxt = {}
				for k, v in pairs(settings) do nxt[k] = v end
				nxt.ruleset = settings.ruleset == DEMO_SECOND_RULESET and DEMO_LOBBY.settings.ruleset or DEMO_SECOND_RULESET
				return nxt
			end
			return base_next and base_next(field, settings) or nil
		end
	end
	-- the draft screen in its four states: your ban turn with a tile raised, the opponent's turn, mid-ban with two bans in, the pick phase
	local function draft_variant(over)
		local d = {}
		for k, v in pairs(DEMO_DRAFT) do d[k] = v end
		for k, v in pairs(over) do d[k] = v end
		return d
	end
	local ALL_OPEN = { 1, 2, 3, 4, 5, 6, 7, 8, 9 }
	G.FUNCS.slatro_demo_draft = function() M.show_draft(draft_variant({ remaining = ALL_OPEN, banned = {}, selected = { 3 } })) end
	-- the hover popup of a tile (a capture has no pointer): the real hover handler of the fourth tile, run by hand
	G.FUNCS.slatro_demo_draft_hover = function()
		M.show_draft(draft_variant({ remaining = ALL_OPEN, banned = {}, selected = {} }))
		local ok, lib = pcall(function() return W.menus().draft_lib() end)
		local card = ok and lib.last_cards and lib.last_cards[4]
		if card then pcall(function() card:hover() end) end
	end
	G.FUNCS.slatro_demo_draft_opp = function() M.show_draft(draft_variant({ yourTurn = false, remaining = ALL_OPEN, banned = {}, selected = {} })) end
	G.FUNCS.slatro_demo_draft_bans = function() M.show_draft(draft_variant({ selected = { 2 } })) end
	G.FUNCS.slatro_demo_draft_pick = function()
		M.show_draft(draft_variant({ phase = "PICK", bansLeftThisTurn = 0, remaining = { 1, 4, 6 }, banned = { 2, 3, 5, 7, 8, 9 }, selected = { 4 } }))
	end
	G.FUNCS.slatro_demo_first = function() M.show_choose_first() end
	-- the login screen (ACCOUNT tab, name pre-filled, not connected)
	G.FUNCS.slatro_demo_login = function()
		M.state.status = "not connected"
		open_menu_on("ACCOUNT")
	end
	-- the PRE-LOBBY bar (no lobby yet) with a refused code on its status line
	G.FUNCS.slatro_demo_prelobby = function()
		M.set_lobby_view(nil)
		M.state.lobby, M.state.join_code = "no lobby with the code ABCDE - check it and try again", "ABCDE"
		M.state.join_refused = true -- the demo shows a server refusal: the ENTER CODE overlay keeps ABCDE
		M.show_page("prelobby", true)
	end
	-- the ENTER CODE overlay over the pre-lobby bar
	G.FUNCS.slatro_demo_lobby_join = function()
		G.FUNCS.slatro_demo_prelobby()
		G.FUNCS.slatro_prelobby_enter_code()
	end
	-- the lobby page: the real view models (messages.lobby_view) through the real page builder. `ready` = the guest's ready flag.
	-- `over` = settings fields to override (a Deck Mode demo: deckMode, and in Different the seat's own deck / stake); `status` = a status
	-- line to show over the default one (a server refusal, word for word)
	local function demo_lobby(role, ready, over, status)
		return function()
			local settings = {}
			for k, v in pairs(DEMO_LOBBY.settings) do settings[k] = v end
			for k, v in pairs(over or {}) do settings[k] = v end
			-- SLATRO_OVERLAY_DEMO = on: both seats are on a stream (the lobbyState flags) and this seat's link has arrived; default off
			local on = os.getenv("SLATRO_OVERLAY_DEMO") == "on"
			local push = { code = DEMO_LOBBY.code, host = { name = DEMO_LOBBY.host.name, overlay = on }, settings = settings,
				guest = { name = DEMO_LOBBY.guest.name, ready = ready == true, overlay = on },
				canStart = role == "host" and ready == true } -- the server's start rule: a ready guest lights START GAME
			M.set_overlay_link(on and "http://127.0.0.1:28788/overlay#demodemodemodemodemodemo" or nil)
			M.set_lobby_view(M.ctrl.lobby_view(push, role, "Alex"))
			M.show_page("lobby", true)
			if status then M.set_lobby_status(status) end
		end
	end
	-- A Battle Royale lobby: the lobbyState as the server sends it (maxSeats, the players in order, yourSeat, mode), through the same view
	-- model and player-list reader the live push uses. `mine` = our place in the list; per player: { name, ready, away }. `mode` = the
	-- lobbyState's mode word the server would send; `status` = a refusal's text on the status line; `blocker` = the lobbyState's
	-- startBlocker (the server's reason this mode cannot start with these players; it also clears canStart, as the server does).
	local function demo_seats(role, max, mine, seats, mode, status, blocker)
		return function()
			local lib = W.load_lib("lib/lobby_seats.lua")
			local rows = {}
			for i, s in ipairs(seats) do
				rows[i] = { seat = i, name = s[1], ready = s[2] == true, col = i, away = s[3] == true, overlay = false, host = i == 1, joker = s[4] }
			end
			local me = rows[mine]
			local push = { code = DEMO_LOBBY.code, host = { name = rows[1].name }, settings = DEMO_LOBBY.settings, maxSeats = max, seats = rows, mode = mode, royaleLosers = mode == "royale" and "half" or nil,
				yourSeat = mine, guest = role == "host" and rows[2] and { name = rows[2].name, ready = rows[2].ready } or { name = me.name, ready = me.ready } }
			local ready_all = true
			for i = 2, #rows do ready_all = ready_all and rows[i].ready end
			push.canStart = role == "host" and #rows > 1 and ready_all and blocker == nil
			push.startBlocker = blocker
			local view = M.ctrl.lobby_view(push, role, rows[mine].name)
			view.seat_info = lib.info(push)
			M.set_lobby_view(view)
			M.show_page("lobby", true)
			if status then M.set_lobby_status(status) end
		end
	end
	-- the server sends a Battle Royale lobby with maxSeats 16 (the most players it takes)
	G.FUNCS.slatro_demo_lobby_seats4 = demo_seats("host", 16, 1, { { "Alex", false, false, "j_gros_michel" }, { "Rival", true, false, "j_greedy_joker" }, { "Wren" }, { "Tess", false, true, "j_jolly" } }, "royale")
	G.FUNCS.slatro_demo_lobby_seats8_guest = demo_seats("guest", 16, 3, { { "Sam" }, { "Rival", true }, { "Alex" }, { "Wren", true },
		{ "Tess" }, { "Odo", true, true }, { "Pim" } }, "royale")
	-- the host's `<` Game Mode `>` in a Battle Royale lobby of three, after pressing `<`: the server refused Nemesis (setGameMode's
	-- PAIR_TOO_MANY refusal, LobbySeatRules.modeRefusal) and its own words are on the status line
	G.FUNCS.slatro_demo_lobby_mode_picker = demo_seats("host", 16, 1, { { "Alex" }, { "Rival", true }, { "Wren", true } }, "royale",
		"Nemesis is for 2 players and 3 are in the lobby")
	-- a Battle Royale lobby with the host and one other player: the server's startBlocker says why Start cannot start it
	G.FUNCS.slatro_demo_lobby_royale_two = demo_seats("host", 16, 1, { { "Alex" }, { "Rival", true } }, "royale", nil,
		"Battle Royale needs at least 3 players: switch to Nemesis to play with 2")
	G.FUNCS.slatro_demo_lobby_refused = demo_lobby("host", true, nil, "a player in the lobby needs to update the mod for Battle Royale")
	-- the host alone in the lobby (nobody has joined yet) and the guest's own views (READY pressable, then UNREADY)
	G.FUNCS.slatro_demo_lobby_alone = function()
		local push = { code = DEMO_LOBBY.code, host = DEMO_LOBBY.host, settings = DEMO_LOBBY.settings }
		M.set_lobby_view(M.ctrl.lobby_view(push, "host", "Alex"))
		M.show_page("lobby", true)
	end
	-- the lobby with its first roster card dragged: the idle cursor (parked off the window) pulls the card as far up-left as a pointer
	-- could; the drag follows it anywhere on screen (title.keep_on_screen), held in the drag state so the shot sees it far from its slot
	G.FUNCS.slatro_demo_lobby_drag = function()
		G.FUNCS.slatro_demo_lobby_ready()
		for _, area in pairs(G.I.CARDAREA or {}) do
			local card = area.config and area.config.type == "title" and area.cards and area.cards[1]
			if card and card.drag then
				card.states.drag.is = true; card:drag({ x = 0, y = 0 })
			end
		end
	end
	-- The lobby's deck card against the deck page's picture of the same deck. The game's last-viewed deck (G.GAME.viewed_back, which Card()
	-- cuts every back's sheet from, SMODS overrides.lua set_sprites) is set to a DIFFERENT deck first, or a card built from the wrong sheet
	-- would not show. slatro_demo_lobby_deck_<name> = the lobby page; slatro_demo_lobby_deckpage_<name> = the deck selection page on the
	-- same deck (open_picker, as the lobby's box opens it).
	local DECK_DEMOS = { red = "d_red", violet = "d_srv_violet", orange = "d_srv_orange", echo = "d_srv_echodeck", heidelberg = "d_srv_heidelberg",
		cocktail = "d_srv_cocktail", cocktail_advanced = "d_srv_cocktail_advanced", almanac = "d_srv_almanac", triple_violet = "d_srv_triple_violet",
		ghost = "d_ghost" }
	local function view_other_deck(key)
		local other = G.P_CENTERS[key:find("cocktail") and "b_blue" or "b_srv_cocktail"] or G.P_CENTERS.b_blue
		if G.GAME and other then G.GAME.viewed_back = setmetatable({ effect = { center = other } }, { __index = other }) end
	end
	for name, key in pairs(DECK_DEMOS) do
		G.FUNCS["slatro_demo_lobby_deck_" .. name] = function()
			view_other_deck(key)
			demo_lobby("host", true, { deck = key })()
		end
		G.FUNCS["slatro_demo_lobby_deckpage_" .. name] = function()
			demo_lobby("host", true, { deck = key })()
			M.open_picker()
		end
	end
	-- (a) the deck card held mid-drag (the idle cursor parked off screen pulls it, as slatro_demo_lobby_drag does the first roster card)
	G.FUNCS.slatro_demo_lobby_deck_drag = function()
		G.FUNCS.slatro_demo_lobby_deck_violet()
		local held = {}
		for _, card in pairs(G.I.CARD or {}) do if card.bbr_own_back and card.drag then held[#held + 1] = card end end
		for _, card in ipairs(held) do card.states.drag.is = true; card:drag({ x = 0, y = 0 }) end
	end
	-- (b) a deck change in the open lobby: Red first, then the host's pick (a settings push) makes it Violet while the game has since viewed Cocktail
	G.FUNCS.slatro_demo_lobby_deck_change = function()
		demo_lobby("host", true, { deck = "d_red" })()
		view_other_deck("d_srv_violet")
		demo_lobby("host", true, { deck = "d_srv_violet" })()
	end
	G.FUNCS.slatro_demo_lobby_guest_ready = demo_lobby("guest", true)
	-- Deck Mode is the ruleset's: the demos below only show the lobby and picker in Different, with the guest's OWN
	-- Black Deck / Red Stake and a live deck box
	local DIFF_GUEST = { deckMode = "DIFFERENT", deck = "d_black", stake = "RED" }
	G.FUNCS.slatro_demo_lobby_different = demo_lobby("host", true, { deckMode = "DIFFERENT" })
	G.FUNCS.slatro_demo_lobby_guest_different = demo_lobby("guest", false, DIFF_GUEST)
	G.FUNCS.slatro_demo_picker_guest = function()
		demo_lobby("guest", false, DIFF_GUEST)()
		M.open_picker()
	end
	G.FUNCS.slatro_demo_lobby = demo_lobby("host", false)
	G.FUNCS.slatro_demo_lobby_ready = demo_lobby("host", true)
	G.FUNCS.slatro_demo_lobby_guest = demo_lobby("guest", false)
	-- the Cocktail editors on the demo lobby (host: editable, with a recipe set; guest: read-only). `deck` picks the plain or the
	-- advanced Cocktail. The generated content carries compose / slotCopies / playsOnce on a deck row; the demo stands them in on the
	-- canned content rows so the screenshot shows what a build with those fields shows.
	local function demo_content_fields()
		local gen = M.ctrl and M.ctrl.content and M.ctrl.content.raw() or nil
		for _, d in ipairs(type(gen) == "table" and gen.decks or {}) do
			if d.key == "d_srv_cocktail" and d.compose == nil then d.compose = 3 end
			if d.key == "d_srv_cocktail_advanced" and d.compose == nil then d.compose = 3; d.slotCopies = 3 end
			if (d.key == "d_srv_indigo" or d.key == "d_srv_heidelberg" or d.key == "d_srv_echodeck") and d.playsOnce == nil then d.playsOnce = true end
		end
	end
	local function demo_cocktail(role, recipe, deck)
		return function()
			demo_content_fields()
			local settings = { ruleset = "standard", deck = deck or "d_srv_cocktail", stake = "WHITE", draft = false, cocktail = recipe }
			local push = { code = DEMO_LOBBY.code, host = DEMO_LOBBY.host, settings = settings, guest = { name = DEMO_LOBBY.guest.name, ready = true } }
			M.set_lobby_view(M.ctrl.lobby_view(push, role, "Alex"))
			M.show_page("lobby", true)
			M.show_cocktail({ origin = { kind = "picker", deck_key = deck or "d_srv_cocktail" } })
		end
	end
	G.FUNCS.slatro_demo_cocktail = demo_cocktail("host", "1111222111111122111111S")
	G.FUNCS.slatro_demo_cocktail_advanced = demo_cocktail("host", "4321001111110111111111S", "d_srv_cocktail_advanced")
	-- the way a player gets there: the lobby's deck box opens the picker on the Cocktail deck, and its card opens the editor
	G.FUNCS.slatro_demo_cocktail_own = function()
		demo_cocktail("host", "1111222111111122111111S", "d_srv_cocktail_advanced")()
		pcall(G.FUNCS.exit_overlay_menu)
		if M.open_picker() then
			M.show_cocktail({ origin = { kind = "picker", deck_key = "d_srv_cocktail_advanced" } })
		else
			M.show_cocktail()
		end
	end
	G.FUNCS.slatro_demo_cocktail_guest = demo_cocktail("guest", "1111222111111122111111S")
	G.FUNCS.slatro_demo_cocktail_advanced_guest = demo_cocktail("guest", "4311111111111111111111S", "d_srv_cocktail_advanced")
	-- the Lobby Info overlay (match_hud.lua's slatro_lobby_info during a match) on canned players
	G.FUNCS.slatro_demo_lobby_info = function()
		M.show_lobby_info({ { name = "Alex", lives = 3, skips = 1, best_text = "12.4K" },
			{ name = "Rival", lives = 2, skips = 0, best_text = "8.1K" } })
	end
	-- the TIMER box's hover popup: BMP's hint lines + the opponent's name and clock (canned; it is a pointer popup, not an overlay)
	G.FUNCS.slatro_demo_timer_hover = function()
		local m = { timer_tip1 = "Your Nemesis's timer is running", timer_tip2 = "Click to pause it", opp_name = "Rival", opp_clock_text = "0:58" }
		M.show_timer_hover_demo(m)
	end
	-- the host's deck + stake picker (the native run setup) opened from the lobby's box, on the demo lobby's deck and stake
	G.FUNCS.slatro_demo_lobby_picker = function()
		demo_lobby("host", true, { deck = "d_srv_triple_black" })() -- Black x3 (Vantablack): the copies selector on x3
		M.open_picker()
	end
	-- back to the vanilla title menu (the page demos leave their page up)
	G.FUNCS.slatro_demo_title = function()
		M.set_lobby_view(nil)
		M.restore_title()
	end
	-- SLATRO_END_DEMO = won | lost | draw | pending picks the canned result (default lost); a capture runs once per outcome
	G.FUNCS.slatro_demo_end = function()
		local outcome = os.getenv("SLATRO_END_DEMO")
		if outcome ~= "won" and outcome ~= "draw" and outcome ~= "pending" then outcome = "lost" end
		local res = end_screen().demo_result(outcome == "pending" and "lost" or outcome)
		if outcome == "pending" then -- the out-of-lives screen: the dead seat's own roster only, as the pendingDeath push carries it
			M.show_pending_death({ res.players[1] }, res.opp)
			return
		end
		M.show_match_end(res.won, res.opp, res, true) -- bare: no native game-over path at the menu (no G.jokers)
		-- SLATRO_END_PLAYER = 2: the opponent's view (the screen's own cycle callback, as a click would run it)
		if tonumber(os.getenv("SLATRO_END_PLAYER") or "") == 2 then G.FUNCS.slatro_end_player({ to_key = 2 }) end
	end
	-- the ranked screen of a four-seat game (places 2, 1, 2, 4: a tie shares its place), and the screen of a seat that left it
	local function demo_royale_end(left, seats)
		return function()
			M.set_lobby_view(nil) -- the title menu behind the screen, not the last lobby demo's page
			M.restore_title()
			local res = end_screen().demo_royale_result(left, seats)
			M.show_match_end(false, res.opp, res, true)
		end
	end
	G.FUNCS.slatro_demo_end_royale = demo_royale_end(false)
	G.FUNCS.slatro_demo_end_royale_left = demo_royale_end(true)
	G.FUNCS.slatro_demo_end_royale16 = demo_royale_end(false, 16) -- sixteen seats: two columns of eight short rows
	-- the match-end screen's View Deck overlay (the Nemesis Deck / Your Deck tabs) over the demo end screen
	G.FUNCS.slatro_demo_end_deck = function()
		-- the screen alone (end_show, no vanilla game-over state): both seats on the roster, so both tabs show
		local res = end_screen().demo_result("lost")
		M.show_pending_death(res.players, res.opp)
		G.FUNCS.slatro_end_view_deck()
	end
	-- the ante timer row in its three looks, from the same pure rule the controller uses (running, last 30 s, paused); the
	-- autopilot flow has no slot for these, so a capture needs a temporary alias (see the game call report)
	local function demo_ante(c, ms)
		return function()
			M.hide_ante()
			M.set_ante_row(M.ante_row(c, ms, 0, false))
		end
	end
	G.FUNCS.slatro_demo_ante = demo_ante({ running = true }, 127000)
	G.FUNCS.slatro_demo_ante_warn = demo_ante({ running = true }, 24500)
	G.FUNCS.slatro_demo_ante_paused = demo_ante({ running = false, stoppedBy = "paused" }, 127000)
	-- the opponent-away modal as the match screen shows it (the controller's countdown text, a fixed 187 s)
	G.FUNCS.slatro_demo_away = function()
		M.show_away(W.messages_of().away_remaining_text(187))
	end
	-- the wait-over offer (CLAIM WIN / KEEP WAITING) that replaces the countdown modal in a pair in play
	G.FUNCS.slatro_demo_away_over = function()
		M.hide_away()
		M.show_away_wait_over()
	end
	-- The native run-setup page as a competitive solo start leaves it (deck picker re-ordered from the generated
	-- decks, stake picker on the top BMP stake). The sandbox profile is made to have "won" every deck at Spectral so
	-- the stake picker reaches Spectral+. `at` = the 1-based position in the Back pool to show.
	local function demo_setup(at)
		return function()
			ctrl.start_solo(nil, "standard")
			local pool = G.P_CENTER_POOLS.Back
			local prof = G.PROFILES[G.SETTINGS.profile]
			for _, c in ipairs(pool) do
				prof.deck_usage[c.key] = { count = 1, wins = {}, losses = {}, wins_by_key = { stake_spectral = 1 } }
			end
			local names = {}
			for i, c in ipairs(pool) do names[i] = c.name end
			print("[slatro-demo] deck picker order: " .. table.concat(names, " | "))
			prof.MEMORY.deck = pool[at] and pool[at].name or pool[1].name
			prof.MEMORY.stake = #G.P_CENTER_POOLS.Stake
			G.FUNCS.setup_run({ config = {} })
		end
	end
	-- the Reconnecting plate as the auto-resume shows it over the main menu. Nothing but a reconnect closes the real plate, so the
	-- shots driver calls slatro_demo_reset before every demo: a plate left up would sit over every later screen of the run
	G.FUNCS.slatro_demo_reset = function() M.hide_reconnect(); M.hide_standings() end
	G.FUNCS.slatro_demo_reconnect = function() M.hide_away(); M.show_reconnect("Reconnecting... (attempt 2)", "Your game is kept. Hold on.", { label = "CANCEL", func = "slatro_reconnect_close" }) end
	G.FUNCS.slatro_demo_setup = demo_setup(1)
	G.FUNCS.slatro_demo_setup15 = demo_setup(15)
	G.FUNCS.slatro_demo_setup16 = demo_setup(16)
	G.FUNCS.slatro_demo_setup23 = demo_setup(23)
end

end
