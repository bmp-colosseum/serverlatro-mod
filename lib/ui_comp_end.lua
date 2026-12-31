-- Competitive menu part: deck draft overlay, choose-first overlay, match end screen and notice overlay.
--
-- Technical notes:
-- Part of lib/ui_competitive.lua: the deck-draft overlay, the choose-first overlay, the match-end screen (player cycle, deck tabs, rematch
-- state) and the notice overlay. Called from lib/hooks/match.lua and lib/hooks/run.lua. Shows the server's matchResult facts; never
-- computes an outcome and never plays vanilla's end-of-run sounds itself.
return function(M, W)
local load_lib, messages_of, menus, kit, open_overlay = W.load_lib, W.messages_of, W.menus, W.kit, W.open_overlay
-- The clock the draft screen counts down against (seconds); nil when love.timer is absent.
local function draft_now()
	local ok, t = pcall(function() return love.timer.getTime() end)
	return ok and t or nil
end
-- The draft screen on show: { live = the table its texts / tint / buttons are bound to, cards = its native tiles }. Cleared with the screen:
-- it is only used while M.overlay_is("draft") says the overlay it was built for is still the one on screen.
local draft_shown = nil

-- Take a new draft state into the screen on show without opening it again: the bound texts, the status tint and the Confirm / Random
-- buttons follow `live` (menus.draft_apply), and each native tile whose state changed is changed in place (draft.update). Returns true when
-- the screen on show took it; false means there is no such screen (or it has no native tiles to update) and the caller opens one.
--   CLASS: a state update rebuilt the whole screen (its slide-in and every tile) instead of changing the open one.
local function draft_update_in_place(draft)
	local shown = draft_shown
	if not (shown and shown.cards and shown.pool == draft.pool and M.overlay_is("draft")) then return false end -- another pool = another draft: a new screen
	local Menus = menus()
	local lib = Menus.draft_lib()
	local env = lib and lib.env_from_globals()
	if not env then return false end
	Menus.draft_apply(shown.live, draft, draft_now())
	draft.clock = shown.live.clock
	local names = M.names()
	lib.update(env, shown.cards, lib.tile_specs(draft, function(c) return Menus.deck_name(c, names) end, function(c) return Menus.stake_name(c, names) end))
	return true
end

function M.show_draft(draft)
	pcall(function()
		if draft_update_in_place(draft) then return end
		local Menus = menus()
		local lib = Menus.draft_lib()
		if lib then lib.last_cards = nil end
		local live = {}
		open_overlay("draft", "slatro_draft_back", create_UIBox_generic_options({ back_func = "slatro_draft_back",
			contents = Menus.draft_content(kit(), { draft = draft, names = M.names(), now = draft_now(), live = live }) }))
		draft_shown = { live = live, cards = lib and lib.last_cards or nil, pool = draft.pool }
	end)
end

M.combo_label = function(combo) return menus().combo_label(combo, M.names()) end

-- Next-game first-banner choice (the previous LOSER chooses -- the league's rule).
function M.show_choose_first()
	pcall(function()
		open_overlay("first", "slatro_draft_back", create_UIBox_generic_options({ back_func = "slatro_draft_back",
			contents = menus().choose_first_content(kit()) }))
	end)
end

-- Match-end screen (BMP 1.0.6 layout, lib/ui/end_screen.lua): built from the server's matchResult facts
-- `result` = { draw, players, seed, seat, yourLives, oppLives } (all optional; a result with no roster shows the title,
-- the opponent and the buttons). The sounds, the room jiggle and Jimbo's quip are never ours: vanilla's own functions play them (show_match_end).
local end_screen_lib
local function end_screen()
	end_screen_lib = end_screen_lib or load_lib("lib/ui/end_screen.lua")
	return end_screen_lib
end

-- The screen on show: { model, sel, heading = { text }, rematch = <M.rematch_view fields>, area = <the joker CardArea of the
-- overlay on screen> }. The heading and rematch tables are the ones the screen's text nodes are bound to: the player cycle and the
-- rematch pushes write them in place, so neither ever rebuilds the overlay.
local end_state = nil

local function end_state_new(model)
	local es = end_screen()
	local sel = es.default_selection(model)
	return { model = model, sel = sel, heading = { text = es.jokers_heading(model, sel) }, summary = es.summary(model, 1), rematch = es.rematch_view(model.rematch, model.opp) }
end

-- Put the server's joker rows into `area` as native cards (built from the { key, edition } rows).
local rows_core_lib
local function end_fill_jokers(area, jokers)
	local es = end_screen()
	rows_core_lib = rows_core_lib or load_lib("lib/render/rows_core.lua")
	local view = es.row_view({ jokers = jokers }) -- the shown player's final server rows: every card's text and numbers come from its own row
	-- The native round-target slots (Idol / Mail-In / Ancient / Castle) that JokerDisplay and any card without a row read hold the shown
	-- player's final targets, not the last value the run's view wrote (the opponent's cards would show OUR Idol otherwise).
	pcall(function() messages_of().apply_target_slots(G and G.GAME and G.GAME.current_round, view) end)
	for _, j in ipairs(jokers or {}) do
		local center = G.P_CENTERS and G.P_CENTERS[j.key]
		if center then
			local c = Card(area.T.x + area.T.w / 2, area.T.y, G.CARD_W, G.CARD_H, G.P_CARDS and G.P_CARDS.empty, center,
				{ bypass_discovery_center = true, bypass_discovery_ui = true })
			local ed = messages_of().edition_table(j.edition)
			if ed and c.set_edition then pcall(function() c:set_edition(ed, true, true) end) end
			pcall(function() es.stamp(c, j) end)
			pcall(function() es.stamp_row(c, j, view, rows_core_lib) end)
			area:emplace(c)
		end
	end
end

-- The shown player's jokers as a native CardArea.
local function end_joker_area(p)
	-- BMP's area (PvP game_end.lua:104-109): 5 cards wide, one card tall, a joker area; full-size cards (API end_screen.lua:295)
	local area = CardArea(0, 0, 5 * G.CARD_W, G.CARD_H,
		{ card_limit = end_screen().slot_limit(p), type = "joker", highlight_limit = 1, fixed_limit = true })
	end_fill_jokers(area, p and p.jokers)
	return area
end

-- The player cycle: the screen stays; the ONE joker area's cards are swapped and the bound heading string is rewritten, as BMP does
-- (MPAPI.rebuild_jokers_area, API end_screen.lua:276-304: added_to_deck off so no removal ability fires, remove_all, emplace the new
-- cards; pvp_rebuild_end_game_jokers, PvP game_end.lua:69-78, rewrites the heading). Returns false when no end screen is up.
--   CLASS: a selection change re-ran the screen's constructor (a whole new overlay, its pop-in and its cards) where only the nodes
--   bound to the selection change.
local function end_select(sel)
	local st = end_state
	if not (st and st.area and M.overlay_is("end")) then return false end
	local pick = end_screen().selection(st.model, sel)
	st.sel, st.heading.text = pick.sel, pick.heading
	local area = st.area
	for _, c in ipairs(area.cards or {}) do c.added_to_deck = false end
	if area.cards then remove_all(area.cards) end
	area.cards = {}
	area.config.card_limit = pick.limit
	end_fill_jokers(area, pick.jokers)
	return true
end

-- Where the rematch stands, by the server's pushes (hooks/match.lua): the Rematch button's label, colour and press and the status
-- line read end_state.rematch every frame, so the screen on show follows without a rebuild.
function M.set_rematch(state)
	local st = end_state
	if not st then return end
	st.model.rematch = end_screen().REMATCH[state] and state or "idle"
	for k, v in pairs(end_screen().rematch_view(st.model.rematch, st.model.opp)) do st.rematch[k] = v end
end
function M.rematch_state() return end_state and end_state.rematch and end_state.rematch.state or nil end

-- A deck as BMP's View Deck tab draws it (PvP game_end.lua:266-286 G.UIDEF.view_nemesis_deck): vanilla's OWN G.UIDEF.view_deck (the tally
-- panel, the rank column, the suit rows) run over the shown player's cards with G.playing_cards swapped for them and put back after.
-- The cards are built from the server's deck rows (matchResult, order hidden). `end_deck_live` tells hooks/hand.lua's online view_deck
-- add-on to pass (it would list the OWN VIEW deck over this one). No deck on record: BMP's "still playing" box.
--   CLASS: a hand-built copy of vanilla's deck view (no tallies, wrong card type, wrong padding) beside the vanilla builder BMP reuses.
local end_deck_live = false
function M.end_deck_building() return end_deck_live end

local function end_deck_tab(deck)
	return function()
		local w = messages_of()
		local built = {}
		for _, dc in ipairs(deck or {}) do
			local key = w.card_key(dc)
			if key and G.P_CARDS[key] then
				local center = G.P_CENTERS[w.enhancement_center(dc.enhancement)] or G.P_CENTERS.c_base
				local c = Card(0, 0, G.CARD_W, G.CARD_H, G.P_CARDS[key], center, { bypass_discovery_center = true, bypass_discovery_ui = true })
				local ed = w.edition_table(dc.edition)
				if ed and c.set_edition then pcall(function() c:set_edition(ed, true, true) end) end
				local seal = w.seal_name(dc.seal)
				if seal and c.set_seal then pcall(function() c:set_seal(seal, true) end) end
				built[#built + 1] = c
			end
		end
		if #built == 0 then
			return { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.BLACK, r = 0.1, padding = 0.2, minw = 10, minh = 6 }, nodes = {
				{ n = G.UIT.T, config = { text = "NO DECK ON RECORD", scale = 0.5, colour = G.C.UI.TEXT_LIGHT, shadow = true } } } }
		end
		local real = G.playing_cards
		G.playing_cards, end_deck_live = built, true
		local ok, def = pcall(G.UIDEF.view_deck)
		G.playing_cards, end_deck_live = real, false
		for _, c in ipairs(built) do pcall(function() c:remove() end) end
		if ok and def then return def end
		return { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.BLACK, r = 0.1, padding = 0.2, minw = 10, minh = 6 }, nodes = {
			{ n = G.UIT.T, config = { text = "NO DECK ON RECORD", scale = 0.5, colour = G.C.UI.TEXT_LIGHT, shadow = true } } } }
	end
end

-- The native tables vanilla's stat rows read (G.GAME.round_scores / hand_usage / round_resets.ante / round) take the own player's
-- messages stats (a render target written from server truth, as lib/render/run_end.lua does for the solo loss); the rows themselves
-- are vanilla's create_UIBox_round_scores_row, as BMP's end_screen_body calls it.
local function write_native_scores(es, stats)
	local g = G and G.GAME
	if not g then return end
	local ns = es.native_scores(stats, messages_of().score)
	g.round_scores = g.round_scores or {}
	for key, amt in pairs(ns.scores) do
		g.round_scores[key] = g.round_scores[key] or { label = key, amt = 0 }
		g.round_scores[key].amt = amt
	end
	g.round_resets = g.round_resets or {}
	g.round_resets.ante = ns.ante
	g.round = ns.round
	g.hand_usage = ns.hand_usage
end

-- The definition of the end screen for `sel` (a pure build of the model: no overlay is opened here).
local function end_def(sel, fresh)
	local es, st = end_screen(), end_state
	if not st then return nil end
	st.sel = sel
	local model = st.model
	write_native_scores(es, model.own ~= false and model.players[1] and model.players[1].stats or nil) -- no own entry (a ranked roster with no unique name match): no stats are ours
	local spec = es.BG[model.outcome]
	local bg = copy_table(G.C[spec.colour])
	if fresh then
		bg[4] = 0
		ease_value(bg, 4, spec.alpha, nil, nil, true)
	else
		bg[4] = spec.alpha -- a rebuild in place (View Deck BACK) keeps the backdrop, it does not fade in again
	end
	local title_colour = es.title_colour(G, model.outcome)
	local celebrate = model.outcome == "won" or model.outcome == "draw"
	st.area = (not model.at_exit) and end_joker_area(model.players[sel]) or nil -- a seat that left has no jokers on record: no area to fill
	local view = { sel = sel, area = st.area, heading = st.heading, summary = st.summary, rematch = st.rematch,
		title = { n = G.UIT.O, config = { object = DynaText({ string = { es.title_text(model) }, colours = { title_colour }, shadow = true,
			float = true, spacing = celebrate and 10 or nil, rotate = celebrate or nil, scale = es.TITLE_SCALE, pop_in = fresh and 0.4 or 0, maxw = 6.5 }) } } }
	return es.definition(kit(), model, view, bg, Moveable(0, 0, G.CARD_W * 1.1, G.CARD_H * 1.1))
end

local function end_show(sel, fresh)
	local def = end_def(sel, fresh)
	if not def then return end
	open_overlay("end", "slatro_end_esc", def, { no_esc = true })
	-- the same screen BMP opens for a decided match and for the out-of-lives wait (P/ui/game/pending_death.lua:9-21 -> MPAPI.end_screen_show),
	-- and its definition takes the overlay's pause off (P/ui/game/game_end.lua:210): the hand behind the out-of-lives screen plays to its end.
	-- Ours kept overlay_menu's pause, so the last hand froze behind the screen and the match result waited out END_WAIT_MAX (hooks/match.lua).
	--   CLASS: the match-end screen kept vanilla's pause where BMP's own end screen runs the game on.
	if G.SETTINGS then G.SETTINGS.paused = false end
	-- No sound, jiggle or quip of ours: a decided match's are win_game's / Game:update_game_over's own lines (show_match_end below; the quip is
	-- SMODS.quip, smods lovely/jimboquip.toml), and BMP's out-of-lives screen has none (P/ui/game/pending_death.lua:15-25).
end

-- A decided match's screen is VANILLA's own: BMP's action_win_game calls win_game(), action_lose_game / action_draw_game set
-- G.STATE_COMPLETE = false and G.STATE = GAME_OVER (BMP networking/action_handlers.lua:505-545), so the two sounds, the pause, the overlay,
-- the room jiggle and Jimbo's quip are vanilla's lines (state_events.lua win_game, game.lua Game:update_game_over). The one thing that is ours
-- is the definition: lovely/run.toml run.create_UIBox_win / run.create_UIBox_game_over hand it out through match_end_def while native_end is set.
--   CLASS: a PvP effect animation presented by a hand-built mod sequence instead of BMP's / vanilla's own lines fed by the server's pushes.
local native_end = nil -- { kind = "win" | "game_over" } from the matchResult until the native screen asked for its definition

function M.match_end_native(kind) return native_end ~= nil and (kind == nil or native_end.kind == kind) end
-- true from the matchResult until the end screen is closed: no life popup draws over (or beside) the screen (BMP's loseGame shows none)
function M.match_end_active() return native_end ~= nil or M.overlay_is("end") end

function M.match_end_def(kind)
	if not (native_end and native_end.kind == kind) then return nil end
	native_end = nil
	-- BMP's end screen runs on an UNPAUSED game: vanilla pauses just before it asks for the definition (game.lua Game:update_game_over,
	-- state_events.lua win_game), and BMP's definition takes the pause back off (P/ui/game/game_end.lua:210), so the title's letters, the
	-- jiggle and Jimbo's quip play on a running game clock. Ours left the pause on.
	--   CLASS: the match-end screen kept vanilla's pause where BMP's own end screen runs the game on.
	if G and G.SETTINGS then G.SETTINGS.paused = false end
	local def = end_def(end_state and end_state.sel or 1, true)
	if def then M.overlay = { kind = "end", back = "slatro_end_esc", ref = nil } end -- taken in by overlay_is once vanilla's overlay_menu has opened it
	return def
end

-- `bare` (the menu demo): the screen alone, never vanilla's win_game / Game:update_game_over, whose bookkeeping needs a
-- live run (set_joker_loss reads G.jokers, nil at the menu).
--   CLASS: a demo path reaching native game-over bookkeeping that needs a live run.
function M.show_match_end(won, oppName, result, bare)
	pcall(function()
		local r = {}
		for k, v in pairs(result or {}) do r[k] = v end
		r.won, r.opp = won, oppName
		local k = kit(); r.watching = k.watching ~= nil and k.watching() == true -- the watched game's labels never say "Your"
		end_state = end_state_new(end_screen().model(r))
		-- a seat that LEFT a game that goes on is not at the end of a run: the screen alone, never vanilla's win / game-over state
		bare = bare or end_state.model.at_exit == true or end_state.model.unknown == true -- no winner on record: no win, game-over or draw state
		local native_ok = not bare and rawget(_G, "win_game") and G.STATES and G.STATES.GAME_OVER and BB and BB.win_game and BB.update_game_over
		if not native_ok then end_show(end_state.sel, true); return end -- no native functions (a bare spec): the screen alone, silent
		if end_state.model.outcome == "won" then
			native_end = { kind = "win" }
			win_game()
		else
			native_end = { kind = "game_over" }
			G.STATE_COMPLETE = false
			G.STATE = G.STATES.GAME_OVER
		end
	end)
end

-- BMP's out-of-lives screen: the end screen's one body in its pending variant (roster = the dead seat's own `players` from the
-- pendingDeath push). Returns true once the overlay is up.
-- `out`: this player is out of a game of three or more that goes on (seatEliminated); the text and buttons differ, the screen is the same.
function M.show_pending_death(players, oppName, out)
	local ok = pcall(function()
		end_state = end_state_new(end_screen().model({ pending = true, opp = oppName, players = players, out = out }))
		end_show(end_state.sel, true)
	end)
	return ok and M.overlay_is("end")
end

-- The persistent cancel notice (hooks/match.lua holds it until the main menu is up). `line` is the whole
-- "MATCH CANCELLED - <reason>" line; the heading carries the first half, the reason is wrapped under it.
function M.show_notice(line)
	pcall(function()
		local reason = tostring(line):gsub("^MATCH CANCELLED %- ", "")
		open_overlay("notice", "slatro_notice_ok", create_UIBox_generic_options({ back_func = "slatro_notice_ok", back_label = "OK",
			contents = menus().notice_content(kit(), menus().wrap_words(reason, 44)) }))
	end)
end

-- The async hook points (async-actions L3). The controller built by the bootstrap predates the async runner, so the calls
-- that need it come in through bind_async (lib/hooks/match.lua install_funcs calls it, or a controller that carries
-- connect / create_lobby / join_lobby itself): connect(k) -> true | false, "connecting" with k(true) | k(false, err) from
-- the frame step; create_lobby(k) / join_lobby(code, k) likewise. Nothing here ever blocks a frame.

W.end_screen, W.end_select, W.end_show, W.end_deck_tab = end_screen, end_select, end_show, end_deck_tab
W.end_state = function() return end_state end
end
