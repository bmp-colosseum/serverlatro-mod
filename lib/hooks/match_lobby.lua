-- Part of lib/hooks/match.lua: the lobby (settings, ready, loadout, start, leave) and starting a run from it.
-- The server decides seats, settings and results; this file passes them on.
--
-- Technical notes:
-- Covers the lobby actions (lobby_set, ready, loadout, start, leave), lobbyState, the deck picker's visibility and wraps, take_update_match /
-- take_update_solo, and the create / join / leave hook points of the competitive menu (bind_async). Called from lib/hooks/match.lua
-- (install, install_funcs) and from route_push (match_push). Never decides a rule: the seat, the settings and the result are what the
-- server said. Loaded through ctx.load_lib; not a module (see bridge_files.parts).
return function(S, F, ctx, M, W)
local log, messages = ctx.log, ctx.messages
local mh_lib = W.mh_lib

-- The lobby screen's one-line status / error text (lib/ui_competitive.lua set_lobby_status).
function F.ui_lobby_status(text)
	if S.UI_MOD and S.UI_MOD.set_lobby_status then pcall(S.UI_MOD.set_lobby_status, text) end
end

-- The lobby screen's view model (messages.lobby_view of the latest lobbyState), nil = no lobby.
function F.ui_lobby_view(view)
	if S.UI_MOD and S.UI_MOD.set_lobby_view then pcall(S.UI_MOD.set_lobby_view, view) end
end

-- Which side of the lobby this player sits on: "host" (created it) or "guest" (joined it), nil outside a lobby. Set by the
-- create / join actions and by matchResume; lobbyState itself does not say. Module-private; reset on leave.
W.lobby_role = nil
-- The lobby settings the HOST sends: one lobbySettings action per picker change. `s` = {ruleset, deck?, stake?, draft?, cocktail?};
-- cocktail: nil = keep the host's recipe, "" = the ruleset's own recipe, else a BMP recipe string (messages.cocktail_valid). The server
-- answers with a lobbyState push whose settings.cocktail is the recipe in effect (success) or an error push (the English reason,
-- e.g. a malformed or empty recipe, shown on the lobby screen).
-- Returns false when nothing was sent (not the host, an invalid cocktail string, or no line).
function F.lobby_set(s)
	if W.lobby_role ~= "host" or type(s) ~= "table" then return false end
	local frag = messages.lobby_settings_fragment(s)
	if not frag then return false end
	return F.action_tracked("lobbySettings", frag, { label = "lobby change" })
end

-- The guest's Ready toggle: ready{ready=true|false} (nil = true). The host's START GAME is what begins the match.
-- Returns false when nothing was sent.
function F.lobby_ready(ready, rev)
	if W.lobby_role ~= "guest" then return false end
	return F.action_tracked("ready", messages.ready_fragment(ready, rev), { label = "ready" })
end

-- The guest's own deck / stake / Cocktail recipe in a Different-decks lobby: one loadout action `s` = { deck, stake?, cocktail? } (never a
-- lobbySettings). The server refuses it with an English error push unless the lobby is in Different, WAITING, and the pick is legal; the
-- refusal lands on the lobby status line like any other. Returns false when nothing was sent (not the guest, an unsendable pick, no line).
function F.lobby_loadout(s)
	if W.lobby_role ~= "guest" then return false end
	local frag = messages.loadout_body(s)
	if not frag then return false end
	return F.action_tracked("loadout", frag, { label = "deck pick" })
end

-- The host's START GAME: one startMatch. The server refuses it (an English error push) unless the guest is ready.
-- Returns false when nothing was sent.
function F.lobby_start()
	if W.lobby_role ~= "host" then return false end
	return F.action_tracked("startMatch", "", { label = "start" })
end

-- The stream overlay switch (Mods > Serverlatro > Config): one setOverlayConsent{on}. The switch is only what this player asked for (the
-- saved config key overlay_consent); the server's flag for the seat is the truth and nothing here guesses it. The saved choice is sent
-- on taking a seat (lib/ui_comp_lobby.lua overlay_join) and, through the settings row below, whenever it changes while seated.
-- Returns false when nothing was sent (no lobby, no line).
local overlay_lib
local function overlay() overlay_lib = overlay_lib or ctx.load_lib("lib/ui/stream_overlay.lua"); return overlay_lib end
function F.lobby_overlay(on)
	if W.lobby_role == nil then return false end
	return F.action_tracked("setOverlayConsent", overlay().consent_fragment(on == true), { label = "stream overlay" })
end

-- The settings row of the switch: registered once from M.install. Changing it while seated sends the new value; outside a lobby the
-- change is only saved (it is sent on the next seat).
function W.install_overlay_row()
	if not F.config_row then return end
	local ov = overlay()
	F.config_row({ key = "overlay_consent", label = ov.SWITCH_LABEL, default = false,
		on_change = function(on) F.lobby_overlay(on == true) end,
		extra = function()
			local ui = S.UI_MOD
			return ui and ui.overlay_settings_nodes and ui.overlay_settings_nodes() or {}
		end })
end

-- The overlayLink push: the seat link as a full URL on the web base the mod logs in to (the one history links use), handed to the lobby
-- screen's copy button. The path holds a secret token: it is validated and built into the URL here and never logged (the line says only
-- that a link arrived). A path that is no seat link, or no web base, shows no button.
function F.take_overlay_link(d)
	local url
	if type(d) == "table" and ctx.serveraddr then
		local okb, base = pcall(function() return ctx.serveraddr.login_url(ctx.serveraddr.resolve(F.cfg())) end)
		if okb then url = overlay().url(base, d.path) end
	end
	F.logln(url and "stream overlay: your link arrived" or "stream overlay: a link arrived but could not be built")
	if S.UI_MOD and S.UI_MOD.set_overlay_link then pcall(S.UI_MOD.set_overlay_link, url) end
end


-- The server ended this lobby (it expired, the host closed it, or it was gone when we reconnected): the lobby screen and any menu of ours
-- open over it (the deck picker, the Cocktail editor) go, and `line` says why on the bar that is left and in the message list.
function W.lobby_over(line)
	W.lobby_role, S.LOBBY = nil, nil
	local ui = S.UI_MOD
	if ui and ui.set_overlay_link then pcall(ui.set_overlay_link, nil) end
	if ui and ui.overlay_is and ui.overlay_is() then pcall(function() G.FUNCS.exit_overlay_menu() end) end
	F.ui_lobby_view(nil)
	F.ui_lobby_status(line)
	pcall(F.feed_notice, line)
end

-- Every sign-in says what the server holds for this seat (authed.resumable: "match" covers a waiting lobby too). A lobby still on
-- screen that the server does not hold is over: a server update drops waiting lobbies, and no push can reach a player who was away.
if ctx.on_reauth then
	ctx.on_reauth(function()
		if S.LOBBY == nil or S.MATCH ~= nil or S.RESUMABLE == "match" then return end
		F.logln("the server no longer has this lobby: closing its screen")
		W.lobby_over(messages.LOBBY_GONE_NOTICE)
	end)
end

-- LEAVE LOBBY: one leaveLobby (either seat, a WAITING lobby only). k(true) on the server's ack: the lobby state is cleared and the
-- screen goes back to the pre-lobby bar, the socket stays open. k(false, english) on a refusal (reason.params.message, e.g. "you are not
-- in a lobby"): nothing changes. Returns true when sent (or an earlier leave is still in flight, nothing more is sent), false when
-- nothing was sent: no lobby, a match already started (that exit is the forfeit path), or no line.
local leaving = false -- a leaveLobby is on the messages; module-private, reset on leave
function F.lobby_leave(k)
	if leaving then return true end
	if S.WATCH then return false end -- a watched game has no lobby of ours to leave
	if W.lobby_role == nil or S.LOBBY == nil or S.MATCH ~= nil or S.RUN_LIVE then return false end
	if not (S.CONN and S.AUTHED) then return false end
	leaving = true
	F.action("leaveLobby", "", function(r, why_nr)
		leaving = false
		local p = r and type(r.reason) == "table" and type(r.reason.params) == "table" and r.reason.params.message
		-- already gone counts as left: "you are not in a lobby" (the ack was lost across a reconnect and the server has since dropped us)
		-- and reply_unavailable (a retried leave whose cached answer is gone) both mean the server holds no lobby for us
		local gone = (type(p) == "string" and p == "you are not in a lobby") or (r == nil and why_nr == "reply_unavailable")
		if (r and r.accepted == true) or gone then
			W.lobby_role, S.LOBBY = nil, nil
			if S.UI_MOD and S.UI_MOD.set_overlay_link then pcall(S.UI_MOD.set_overlay_link, nil) end
			F.ui_lobby_view(nil)
			F.logln("left the lobby")
			if k then k(true) end
			return
		end
		if S.MATCH ~= nil then return end -- a match started meanwhile: a stale refusal says nothing on a screen that is gone
		local why = type(p) == "string" and p ~= "" and p or F.fail_text(r)
		if k then k(false, why) end
	end, { notify = true, label = "leaveLobby" })
	return true
end

-- (The accessor for the other seat the HUD, the blind card and the end screen are about is ONE name everywhere: messages.match_opponent(match),
-- the target seat's row { id, name, lives, col, opp, overlay, out }, nil when there is none. No F twin: a hook that has a match calls it.)

-- The lobby's player list as the last lobbyState carried it ({ max_seats, seats, your_seat }; all nil for a Nemesis lobby).
function F.lobby_seats() return messages.lobby_seat_info(S.LOBBY) end

-- The player list helpers (lib/lobby_seats.lua, pure): what the lobby screen shows of a Battle Royale lobby, and the game mode words.
local seats_lib
local function seats() seats_lib = seats_lib or ctx.load_lib("lib/lobby_seats.lua"); return seats_lib end

-- The lobby screen's view model of one lobbyState push `d` (nil = no lobby): messages.lobby_view plus the player list of a Battle Royale
-- lobby as received (nil for a Nemesis lobby).
local function lobby_view_of(d)
	local v = messages.lobby_view(d, W.lobby_role)
	if v then
		v.seat_info = seats().info(d)
		-- the offer's Cocktail parts for this lobby's ruleset (nil = repeats off): the Cocktail menu's caps and refusal texts, all the server's
		v.cocktail_parts = messages.cocktail_parts_of(S.OFFERS, v.settings and v.settings.ruleset)
		v.cocktail_default_cap = messages.cocktail_default_cap_of(S.OFFERS, v.settings and v.settings.ruleset) -- the ruleset's default deck-copies cap
		v.max_seats = seats().max_seats(d) -- how many players the lobby is built for (the push's maxSeats, 2 for Nemesis): the card grid's slots
	end
	return v
end

-- The host's `<` / `>` on the Game Mode plate: one setGameMode asking for `word` ("pair" = Nemesis, "royale" = Battle Royale). The
-- server decides (host only, a waiting lobby, enough players, everyone's mod new enough); a refusal comes back as the server's own words
-- and goes to the lobby's status line as they are (the reply's reason, never a text of ours). Returns false when nothing was sent (not
-- the host, a word that is not a game mode, no line).
function F.lobby_set_mode(word)
	if W.lobby_role ~= "host" then return false end
	local frag = seats().mode_fragment(word)
	if not frag then return false end
	return F.action_tracked("setGameMode", frag, { label = "game mode", on_fail = function(text, refused) if refused then F.ui_lobby_status(tostring(text)) end end })
end

-- The host's arrows on the "Who loses a life" plate of a Battle Royale lobby: one setRoyaleLosers asking for `word` ("half" or
-- "allButFirst"). The server decides; a refusal shows in its own words, as for the game mode. Returns false when nothing was sent.
function F.lobby_set_losers(word)
	if W.lobby_role ~= "host" then return false end
	local frag = seats().losers_fragment(word)
	if not frag then return false end
	return F.action_tracked("setRoyaleLosers", frag, { label = "who loses a life", on_fail = function(text, refused) if refused then F.ui_lobby_status(tostring(text)) end end })
end

-- A lobbyState push: store the latest, derive the screen's view model and hand it to the UI.
local function take_update_lobby_state(d)
	-- the seat is the SERVER's word (lobbyState.role, C1); never guessed from a name or from which button was pressed
	local v = lobby_view_of(d)
	if not v then return end
	-- who left / joined / dropped / came back is the difference between the server's previous lobbyState and this one (never a native table)
	local line = messages.presence_notice(messages.lobby_view(S.LOBBY, W.lobby_role), v)
	S.LOBBY = d
	W.lobby_role = v.role
	F.ui_lobby_view(v)
	if line then
		F.ui_lobby_status(line) -- the lobby screen's status line (the next push's default text replaces it)
		F.feed_notice(line) -- and the message list, as the host-closed notice does
	end
	if v.settings and type(v.settings.ruleset) == "string" and v.settings.ruleset ~= "" then S.RULESET = v.settings.ruleset end
end

-- Idempotent close-out (crash-reconnect R9). The server resends the last matchResult on every auth, so the same result can
-- arrive more than once; it is applied once. Key = rngReveal.matchCode .. ":" .. rngReveal.game when the reveal is present,
-- else the current match's code (or opponent) plus the game index this module counts (one per matchStart taken in).
-- Module-private; reset on leave. A duplicate is ignored silently: no second result screen, no second head-to-head update.
W.applied_results = {}
W.games_started = 0
-- The watch link starts a new generation or baseline: pushes the countdown holds back (lib/hooks/match_clock.lua) belong to the old one.
function F.watch_forget_held() W.countdown_held = {} end
W.match_seat = nil -- our seat ("host"|"guest", the lobbyState role) of the match in play: the end screen lists us first

local function result_key(d, match, game_index)
	local rr = type(d) == "table" and d.rngReveal
	if type(rr) == "table" and rr.matchCode ~= nil and rr.game ~= nil then
		return tostring(rr.matchCode) .. ":" .. tostring(rr.game)
	end
	local opp = messages.match_opponent(match)
	local code = match and (match.code or (opp and opp.name)) or "?"
	return tostring(code) .. "#" .. tostring(game_index)
end

-- The native run starts on whatever back this client LAST VIEWED (game.lua:2037), which for a guest is its own picker's
-- leftover (a Cocktail match showed the Blue back on the guest, the Cocktail back on the host). The server's view names the
-- deck the match plays (deckKey, d_*), so point the viewed back at that center before the native start. Returns true when set.
function F.take_update_native_back(v)
	local key = type(v) == "table" and v.deckKey
	if type(key) ~= "string" or key:sub(1, 2) ~= "d_" then return false end
	local ok, set = pcall(function()
		local center = G and G.P_CENTERS and G.P_CENTERS["b_" .. key:sub(3)]
		if not (center and G.GAME) then return false end
		local vb = G.GAME.viewed_back
		if vb and vb.change_to then vb:change_to(center)
		elseif rawget(_G, "Back") then G.GAME.viewed_back = Back(center)
		else return false end
		return true
	end)
	return ok and set == true
end


-- Take in a matchStart push: the server already built our run (view at BLIND_SELECT). Store the match
-- context, mark competitive, and start a NATIVE run programmatically -- the start_run wrap's TAKE IN
-- branch keeps the connection/view (no newRun). ONLINE is raised here, at the adoption; the first Select links the game's screens (NATIVE_LINKED).
function F.take_update_match(d)
	local v = messages.view_of(d)
	if not v then return end
	-- The match: the roster of every other seat, the target, the mode and whether agreements are offered, all from this push
	-- (messages_lobby.lua match_new). A lobby started alone: the server's flag on the view it sent, read once here; every opponent piece of
	-- the UI branches on it. The server's solo opponent name stays on its row: the Nemesis text names it.
	local solo = mh_lib().solo(v)
	S.MATCH = messages.match_new(d, solo, S.PLAYER_ID)
	if solo then S.MATCH.solo = true end
	S.DRAFT = nil -- the draft (if any) is over: matchStart carries the drafted deck in its view
	if type(d.ruleset) == "string" and d.ruleset ~= "" then S.RULESET = d.ruleset end -- absent: the lobbyState's name stays
	W.games_started = W.games_started + 1
	-- A watched game can be shown again from any point (a seek back): a recorded result always carries the same key, so the "applied once"
	-- memory of the first showing must not hide the second. (Live, a repeat of the same result stays ignored.)
	if S.WATCH then W.applied_results = {} end
	-- The native start queued below belongs to THIS game: the flag is the game's own token and the queued start carries it in its args
	-- (lib/hooks/run.lua start_run add-on), so a start whose game is gone (left, replaced) does nothing.
	--   CLASS: a start queued for a game outlived the game; the flag it was to consume stayed raised and the start ran as an offline run.
	local take = {}
	S.COMPETITIVE, S.RUN_LIVE, S.TAKE_UPDATE_RUN = true, true, take
	-- A matchStart is the baseline of its game: taken in, unless a view of a NEWER game is already held (the client holds pushes behind
	-- a held action, so an old game's start can route after a newer one's view). Game epochs order them (messages.view_adoptable),
	-- a higher epoch always adopts, and everything below renders the view in force, never this message's own copy.
	--   CLASS: two games' views had no common order, so arrival order decided which one the screen showed.
	local _, in_force = F.view_take_update(v)
	S.ONLINE, S.NATIVE_LINKED = true, false -- the run is the server's from here; the game's screens are linked to it later
	F.logln("MATCH START vs " .. tostring(d.opponent) .. " (" .. tostring(d.yourLives) .. " lives) -> taking in the run")
	W.match_seat = W.lobby_role or W.match_seat -- a rematch has no lobby in between: keep the seat
	-- the seat rides on the match for the modules outside this one (the Lab's host-only rewind buttons): the server's word (lobbyState
	-- role, refreshed by every matchResume.role), never a native table
	S.MATCH.seat = W.match_seat
	W.lobby_role, S.LOBBY = nil, nil
	F.ui_lobby_view(nil)
	pcall(function() if G.FUNCS.exit_overlay_menu then G.FUNCS.exit_overlay_menu() end end)
	F.take_update_native_back(in_force)
	local stake = F.take_update_stake and F.take_update_stake(in_force) or 1 -- the server's stake (lib/hooks/run.lua); 1 only where no run module is loaded
	-- a jump in a watched game (a run is already on screen, no wipe is running) skips the loading animation; the first opening keeps it
	G.slatro_no_wipe = S.WATCH and G.STAGES and G.STAGE == G.STAGES.RUN and not G.screenwipe and true or nil -- (lovely/menu.toml menu.no_wipe)
	pcall(function() G.FUNCS.start_run(nil, { stake = stake, slatro_take = take }) end) -- native run start on the server's stake; the wrap takes in
	G.slatro_no_wipe = nil
	if F.resume_note then F.resume_note("update_taken") end
end

-- Take in a live solo run the server handed back (resumeRun's update snapshot): the same adoption as a matchStart, minus the
-- match. The run's view is the server's; the native run is started programmatically and the start_run wrap's TAKE IN branch
-- keeps the connection + view (no newRun) and relinks the phase (relink_begin). Closes the competitive overlay first.
function F.take_update_solo(v)
	if type(v) ~= "table" then return end
	S.MATCH, S.DRAFT = nil, nil
	W.games_started = W.games_started + 1
	local take = {} -- this run's own token (see take_update_match)
	S.COMPETITIVE, S.RUN_LIVE, S.TAKE_UPDATE_RUN = true, true, take
	F.view_take_update(v) -- the resume snapshot is the baseline of its run: always taken in
	S.ONLINE, S.NATIVE_LINKED = true, false -- the run is the server's from here; the game's screens are linked to it later
	-- The rules of the resumed run are the rules of the next one: a New Run pressed from this run names the run's own ruleset
	-- (facts.rulesetName, the name newRun accepts). Leaving competitive cleared the menu's choice, and a newRun that names no
	-- ruleset gets the server default (plain vanilla rules).
	local rs = type(v.facts) == "table" and v.facts.rulesetName
	if type(rs) == "string" and rs ~= "" then S.PENDING_RUN, S.RULESET = { ruleset = rs }, rs end
	F.logln("SOLO RESUME (phase " .. tostring(v.phase) .. ") -> taking in the run")
	pcall(function() if G.FUNCS.exit_overlay_menu then G.FUNCS.exit_overlay_menu() end end)
	F.take_update_native_back(v)
	local stake = F.take_update_stake and F.take_update_stake(v) or 1 -- the server's stake (lib/hooks/run.lua); 1 only where no run module is loaded
	pcall(function() G.FUNCS.start_run(nil, { stake = stake, slatro_take = take }) end) -- native run start on the server's stake; the wrap takes in
end

W.resets[#W.resets + 1] = function() -- the R9 applied-result set, the lobby seat, a leaveLobby in flight
	W.applied_results, W.games_started, W.match_seat = {}, 0, nil
	W.lobby_role = nil; leaving = false
	if S.UI_MOD and S.UI_MOD.set_overlay_link then pcall(S.UI_MOD.set_overlay_link, nil) end
	F.ui_lobby_view(nil) -- drop a resumed lobby's screen state
end

-- The draft (if any) is over -- a match end, cancel or leave: drop it, and close a draft / choose-first overlay left up
-- (it would have no draft to go back to).
function F.end_draft_ui()
	S.DRAFT = nil
	pcall(function()
		local ui = S.UI_MOD
		if not ui then return end
		if ui.overlay_is("draft") or ui.overlay_is("first") then G.FUNCS.exit_overlay_menu() end
	end)
end

-- Deck picker visibility (fu 49): the native deck-select page lists only the decks the pending ruleset's bundle
-- allows. A renderer over server truth (the generated bundles table), driven by the ruleset name the entry path
-- just active in PENDING_RUN; nothing is decided from native state, and the server still refuses a disallowed
-- deck. Module-private: the decks list last rendered, so leaving restores the full picker.
local picker_decks = nil
function F.show_deck_picker(ruleset_name, bundles, decks)
	if type(decks) ~= "table" or not (G and G.P_CENTER_POOLS and G.P_CENTERS) then return 0, 0 end
	picker_decks = decks
	local allowed = messages.allowed_decks(bundles, ruleset_name, decks)
	local hidden, shown = messages.show_decks(G.P_CENTER_POOLS.Back, G.P_CENTERS, decks, allowed)
	local moved = 0
	pcall(function()
		local memory = G.PROFILES and G.SETTINGS and G.PROFILES[G.SETTINGS.profile] and G.PROFILES[G.SETTINGS.profile].MEMORY
		moved = messages.repoint_hidden(G.P_CENTER_POOLS.Back, G.P_CENTERS, decks, memory, G.GAME)
	end)
	if moved > 0 then F.logln("deck picker: repointed " .. moved .. " remembered/viewed back(s) off a hidden deck") end
	F.logln("deck picker for '" .. tostring(ruleset_name) .. "': " .. #allowed .. " allowed (hidden " .. hidden
		.. ", shown " .. shown .. ")")
	return hidden, shown
end
-- Leaving the session: the vanilla decks the ruleset hid come back, and a session-only back (messages.session_only) never stays in the
-- pool (the restore lists only messages.offline_decks), so offline New Run is vanilla. A remembered / viewed deck that pointed at a
-- server-only back moves to the first back left (repoint_hidden). Idempotent: the decks come from the last picker, else the content store.
W.resets[#W.resets + 1] = function()
	local decks = picker_decks or (ctx.content and ctx.content.decks and ctx.content.decks())
	picker_decks = nil
	if type(decks) == "table" and G and G.P_CENTER_POOLS and G.P_CENTERS then
		pcall(messages.show_decks, G.P_CENTER_POOLS.Back, G.P_CENTERS, decks, messages.offline_decks(G.P_CENTERS, decks))
		pcall(function()
			local memory = G.PROFILES and G.SETTINGS and G.PROFILES[G.SETTINGS.profile] and G.PROFILES[G.SETTINGS.profile].MEMORY
			messages.repoint_hidden(G.P_CENTER_POOLS.Back, G.P_CENTERS, decks, memory, G.GAME)
		end)
	end
end

-- The plain-English line for a refused create/join: the C4 IN_MATCH reply reads as a sentence about the old match, the rest as before.
local function lobby_refusal_text(code, r)
	if r and r.code == "IN_MATCH" then
		return messages.in_match_text({ match_code = r.match_code, match_phase = r.match_phase, opponent_away = r.opponent_away })
	end
	return messages.lobby_error_text(code, r and r.reason and r.reason.key, r and F.fail_text(r))
end

-- A mod on the known-incompatible list is loaded (the list is data, lib/ui/compat_notice.lua): the one line the menu already shows, and
-- no lobby is created or joined while it is. nil when none is.
local function compat_refusal()
	return ctx.load_lib("lib/ui/compat_notice.lua").notice()
end

-- the competitive menu's async hook points (M.install_funcs calls this once, before the G.FUNCS actions)
function W.bind_async()
	-- The competitive menu's async hook points (lib/ui_competitive.lua bind_async): connect(k) is the transport's; the lobby
	-- actions are NOTIFY actions (no input lock, no hold), so BACK always works while the reply is on its way.
	if S.UI_MOD and S.UI_MOD.bind_async then
		S.UI_MOD.bind_async({
			connect = F.connect,
			resume_solo = F.resume_solo, -- RESUME RUN: resumeRun, never newRun (lib/resume.lua)
			-- create_lobby(k) -> k(true, code) | k(false, plain-English why). A NOTIFY action (no input lock): BACK always works.
			-- The seat is NOT assumed here: the lobbyState push that follows carries the server's role (C1). A refusal is k(false, why,
			-- in_match): in_match = true for the C4 IN_MATCH refusal (a PLAYING match still seats us), where `why` is plain English and
			-- the UI offers LEAVE OLD MATCH (api.leave_match) and then repeats the press.
			-- opts.lab = true asks for a Lab lobby (the Lab menu's PLAY WITH A FRIEND); without it the body is unchanged.
			create_lobby = function(k, opts)
				local unfit = compat_refusal()
				if unfit then k(false, unfit); return end
				F.action("createLobby", messages.create_lobby_fragment(opts), function(r)
					if r and r.type == "lobbyCreated" and type(r.code) == "string" and r.code ~= "" then
						F.logln("lobby created: " .. r.code .. " (waiting for an opponent)")
						k(true, r.code)
						return
					end
					k(false, lobby_refusal_text(nil, r), r and r.code == "IN_MATCH" or nil)
				end, { notify = true, label = "createLobby" })
			end,
			-- join_lobby(code, k) -> k(false, why) on a refusal. A success has no seq'd reply: lobbyState / matchStart are
			-- pushes (route_push), so the screen moves on from them and k never runs for it.
			join_lobby = function(code, k)
				local unfit = compat_refusal()
				if unfit then k(false, unfit); return end
				local sent = F.send_fire("joinLobby", ',"code":"' .. messages.json_escape(code) .. '"', function(r)
					k(false, lobby_refusal_text(code, r), r and r.code == "IN_MATCH" or nil)
				end)
				if not sent then k(false, "not connected to the server") end
			end,
			-- C2: leaveMatch (concede a PLAYING match, cancel any other started one). k(r, why): r.accepted on success. A notify action.
			leave_match = function(k)
				-- Watching a finished game: leaving it is closing the watch (its own exit), never a message that concedes or cancels anything.
				if S.WATCH then F.watch_link.close(); if k then k({ accepted = true }) end; return end
				F.action("leaveMatch", "", function(r, why) if k then k(r, why) end end, { notify = true, label = "leaveMatch" })
			end,
			-- C3: setName, only worth sending on a live line (the login uses the saved name otherwise). Returns false when nothing was sent.
			-- k(true) on the ack, k(false, english) on a refusal (the server's "a name must be 1 to 16 characters").
			set_name = function(name, k)
				local clean, why = messages.clean_name(name)
				if not clean then if k then k(false, why) end; return false end
				if not (S.CONN and S.AUTHED) or S.WATCH then return false end
				-- the avatar colour rides with the name (BMP blind_col in the same config); the server keeps the seat's colour when it is absent
				local c = F.cfg and F.cfg()
				local col = messages.avatar_col(type(c) == "table" and c.blind_col or nil)
				-- the avatar joker too (saved in the mod config as avatar_joker); the server stores it on the seat and echoes it in lobbyState
				local joker = messages.avatar_joker(type(c) == "table" and c.avatar_joker or nil)
				F.action("setName", ',"name":"' .. messages.json_escape(clean) .. '","col":' .. col .. ',"joker":"' .. joker .. '"', function(r)
					if not k then return end
					if r and r.accepted then k(true) else k(false, F.fail_text(r)) end
				end, { notify = true, label = "setName" })
				return true
			end,
			-- the lobby page's actions (lib/ui/menus.lua lobby_page): one action per press, the server answers with lobbyState
			lobby_set = F.lobby_set,
			lobby_set_mode = F.lobby_set_mode,
			lobby_ready = F.lobby_ready,
			lobby_loadout = F.lobby_loadout,
			lobby_start = F.lobby_start,
			lobby_overlay = F.lobby_overlay,
			lobby_leave = F.lobby_leave,
		})
	end
	-- The `<` and `>` on the lobby page's Game Mode plate (host only): with two modes both arrows ask for the mode the LAST lobbyState did
	-- not name (the word lib/ui/menus.lua game_mode_word reads off the same view the plate shows) and send exactly one setGameMode;
	-- nothing is stored or changed here, the plate follows the server's next lobbyState. No mode word (an older server) = nothing sent.
	local menus_lib
	local function mode_toggle()
		if W.lobby_role ~= "host" then return end
		local view = lobby_view_of(S.LOBBY)
		if not view then return end
		menus_lib = menus_lib or ctx.load_lib("lib/ui/menus.lua")
		local other = seats().other_mode(menus_lib.game_mode_word(view))
		if other == nil then return end
		F.lobby_set_mode(other)
	end
	G.FUNCS.slatro_lobby_mode_prev = mode_toggle
	G.FUNCS.slatro_lobby_mode_next = mode_toggle
	-- Both arrows of the "Who loses a life" plate: there are two choices, so either one asks for the choice the last lobbyState did not name.
	G.FUNCS.slatro_lobby_losers = function()
		local view = lobby_view_of(S.LOBBY)
		local other = view and seats().other_losers(view.royale_losers)
		if other then F.lobby_set_losers(other) end
	end
end

-- the deck picker's native wraps (M.install calls this once)
function W.install_picker_wraps()
	-- 6d) G.UIDEF.stake_option (smods' override): while the lobby's picker is being built the stake cycle lists the server's legal
	-- stakes (the picker never writes the profile's all_unlocked). Every other caller gets the original.
	if G.UIDEF and G.UIDEF.stake_option then
		local _stake_option = G.UIDEF.stake_option
		G.UIDEF.stake_option = function(_type)
			local ui = S.UI_MOD
			if ui and ui.picker_stake_definition then
				local ok, def = pcall(ui.picker_stake_definition, _type)
				if ok and def then return def end
				if not ok then F.logln("deck picker stake cycle failed: " .. tostring(def)) end
			end
			return _stake_option(_type)
		end
	end
	-- 6c) start_setup_run: the PLAY button of the native run setup. While the LOBBY's deck/stake picker is the screen that was
	-- opened (the UI module's own overlay identity, never a native table) it is SELECT: one lobbySettings with the picked deck and
	-- stake, no run. Every other caller (singleplayer New Run, the solo picker, a challenge) passes straight through.
	-- A add-on of BB.start_setup_run (lovely/menu.toml menu.start_setup_run; header gate, no online check: the picker exists offline).
	-- nil = the call is answered (SELECT), BB.PASS = vanilla's start_setup_run body runs.
	BB.round_add_on("start_setup_run", function(native_run, e)
		local ui = S.UI_MOD
		if ui and ui.picker_active and ui.picker_active() then
			local ok, err = pcall(ui.picker_select)
			if not ok then F.logln("deck picker select failed: " .. tostring(err)) end
			return
		end
		return BB.PASS
	end)
	-- 6e) can_start_run: vanilla greys PLAY for a Back whose center is not unlocked (button_callbacks.lua:2058). The lobby's picker
	-- offers the server's decks whatever the profile has unlocked, and it does so HERE: the gate is lifted for the picker's own
	-- screen, no center's `unlocked` flag is ever flipped (Game:save_progress writes those flags to the profile at call time).
	-- Everywhere else the original runs untouched.
	-- A add-on of BB.can_start_run (menu.can_start_run, header gate, offline). It runs every frame the setup screen is up: while the
	-- picker is not active the add-on answers BB.PASS (vanilla's body), else it runs vanilla's body first (native_run) and then lifts the gate.
	BB.round_add_on("can_start_run", function(native_run, e)
		local ui = S.UI_MOD
		if not (ui and ui.picker_active and ui.picker_active()) then return BB.PASS end
		native_run(e)
		if e and e.config then
			e.config.colour = G.C and G.C.BLUE or e.config.colour
			e.config.button = "start_setup_run"
		end
	end)
	-- 6f) Back (the deck class the run setup draws): vanilla shows a locked deck as "Locked" with the unlock text and the locked
	-- sprite (back.lua:16/23/34/92). While the lobby's picker is on screen a locked deck shows its REAL identity instead, by
	-- overriding only what these methods draw: no center's `unlocked` is ever written (Game:save_progress persists those flags).
	-- Each wrap is a pure pass-through when the picker is not on screen.
	-- Four add-ons (menu.back_init / back_change_to / back_get_name / back_generate_UI, header gates, offline). Each answers BB.PASS
	-- (vanilla's body) when the picker is not on screen.
	do
		local function on_screen()
			local ui = S.UI_MOD
			return ui and ui.picker_on_screen and ui.picker_on_screen() or false
		end
		local function show_real(self)
			local c = self.effect and self.effect.center
			if c and not c.unlocked and c.pos then
				self.pos = self.pos or {}
				self.pos.x, self.pos.y = c.pos.x, c.pos.y
				self.atlas = c.atlas
			end
		end
		BB.round_add_on("back_init", function(native_run, self, ...)
			if not on_screen() then return BB.PASS end
			native_run(self, ...)
			show_real(self)
		end)
		BB.round_add_on("back_change_to", function(native_run, self, ...)
			if not on_screen() then return BB.PASS end
			native_run(self, ...)
			show_real(self)
		end)
		BB.round_add_on("back_get_name", function(native_run, self)
			if on_screen() and self.loc_name then return self.loc_name end
			return BB.PASS
		end)
		BB.round_add_on("back_generate_UI", function(native_run, self, other, ...)
			local c = other or (self.effect and self.effect.center)
			if on_screen() and c and not c.unlocked then
				return native_run(self, setmetatable({ unlocked = true }, { __index = c }), ...)
			end
			return BB.PASS
		end)
	end
end

W.take_update_lobby_state = take_update_lobby_state
W.result_key = result_key
end
