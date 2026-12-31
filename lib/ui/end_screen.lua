-- Builds the match end screen layout: result title, jokers, stats, opponent row, Copy, Rematch and Leave. Pure.
--
-- Technical notes:
-- The match end screen (BMP 1.0.6 game_end.lua / api/end_screen.lua layout): outcome title with a Jimbo spot, the selected
-- player's jokers CardArea with a player cycle + View Deck, the stat rows on the left, the nemesis row + seed + Copy +
-- Rematch / Leave Lobby on the right (plus the out-of-lives screen). Pure: data in, node tables out. The native constructors (DynaText title, the option
-- cycle, the CardArea object) come in through `kit` / `view`; nothing here touches G, a global or a native, so
-- test/end_screen_spec.lua asserts the tree with a recording kit. lib/ui_competitive.lua owns the overlay; the sounds,
-- the jiggle and the Jimbo quip are win_game's / Game:update_game_over's own lines; the data is the server's matchResult (C7 `players`), never native state.

local M = {}

-- jokers = the "<Name>'s Jokers" heading (API end_screen.lua:354 jokers_text_scale 0.7); nemesis_name = the opponent's name in the
-- Your Nemesis row (game_end.lua:31 DynaText scale 0.45)
M.SIZES = { label = 0.5, stat = 0.4, value = 0.45, small = 0.3, jokers = 0.7, nemesis_name = 0.45 }
-- The outcome title's scale: BMP's end_screen_uibox DynaText (API end_screen.lua:77) and vanilla's win / game over screens use 1.5.
M.TITLE_SCALE = 1.5
-- The selector row (API end_screen.lua:335-345 / :311-317): the cycle is 3 wide in a 3 wide column, View Deck is minh 0.7, padding
-- 0.12, label scale 0.5; a 0.45 spacer sits between Copy and the buttons (:455).
M.SELECTOR = { cycle_w = 3, view_deck = { padding = 0.12, minh = 0.7, scale = 0.5 }, view_deck_w = 2, heading_w = 5.6, button_gap = 0.45 }

-- outcome -> background colour name (a G.C entry) and the alpha the screen eases to, as BMP's end_screen_uibox
M.BG = { won = { colour = "GREEN", alpha = 0.5 }, lost = { colour = "RED", alpha = 0.8 }, draw = { colour = "BLUE", alpha = 0.65 },
	pending = { colour = "RED", alpha = 0.8 },
	unknown = { colour = "BLACK", alpha = 0.6 } } -- a watched game that names no winner: neutral, no win or loss colour
M.TITLE = { won = "YOU WIN!", lost = "GAME OVER", draw = "DRAW!", pending = "OUT OF LIVES", unknown = "GAME FINISHED" }
-- BMP's exit buttons (game_end.lua:16-31): 3.8 x 0.85, scale 0.32, mixed case. REMATCH keeps our rematch action; the leave button
-- keeps the main-menu action under BMP's "Leave Lobby" label.
M.BUTTON = { minw = 3.8, minh = 0.85, scale = 0.32 }
-- BMP's pending-death screen (localization/en-us.lua:1362-1366, ui/game/game_end.lua:172-186): three lines { text, scale }.
M.PENDING_LINES = {
	{ "Your result is pending.", 0.5 },
	{ "Your Nemesis must beat the same blind.", 0.4 },
	{ "Leaving now concedes the match.", 0.4 },
}
-- The same screen for a player who is out of a game of three or more while the others play on (the server's seatEliminated naming us).
-- Leaving then concedes nothing: the server keeps the place (Match.MatchLeave.RELEASED).
M.OUT_LINES = {
	{ "You're out. The others are still playing.", 0.5 },
	{ "Your place shows here when the game ends.", 0.4 },
	{ "Leaving now keeps your place.", 0.4 },
}
M.AVATAR_SIZE = 0.5
M.JIMBO_PADDING = 2 -- the Jimbo spot's column padding (API end_screen.lua:104)
M.SEED_SHOWN = 12 -- characters of the (256-bit) reveal key shown beside the label; Copy takes the whole key

function M.outcome(won, draw)
	if draw == true then return "draw" end
	return won and "won" or "lost"
end

local function str(s, fallback)
	if type(s) == "string" and s ~= "" then return s end
	return fallback
end

-- ---------------------------------------------------------------------------------------------------
-- a game of three or more seats: the ranked screen (matchResult.placements: sent in seat order, drawn by place, ties sharing a place)
--   The screen shows the places the server sent and ranks nothing itself. `placements` is what says a game is ranked (never a winner of "",
--   which a leaver's result also has); `atExit` is the result of a seat that LEFT while the game goes on (its own place only, no players).
-- ---------------------------------------------------------------------------------------------------
-- 1 -> "1st", 2 -> "2nd", 3 -> "3rd", 4 -> "4th", 11 -> "11th", 21 -> "21st". nil for anything but a positive whole number.
function M.ordinal(n)
	if type(n) ~= "number" or n < 1 or n % 1 ~= 0 then return nil end
	local last, tens = n % 10, n % 100
	local suffix = "th"
	if tens < 11 or tens > 13 then suffix = (last == 1 and "st") or (last == 2 and "nd") or (last == 3 and "rd") or "th" end
	return string.format("%d%s", n, suffix)
end

-- The headline of a ranked screen, from the player's own place: "2ND PLACE".
function M.place_title(place)
	local o = M.ordinal(place)
	return o and (o:upper() .. " PLACE") or nil
end

-- The ranked rows by finishing place: { { place, name, yours } }, 1st first. The place is the server's (matchResult.placements, sent in
-- seat order); seats the server gave the same place keep the order it sent them in, and nothing here ranks a seat or splits a shared
-- place. `names` = playerId -> name (the result's summaries and the match's roster, M.result_facts); a seat the mod knows no name for
-- reads "Player", our own "You". Entries without a whole place are skipped.
--   CLASS: the screen drew the server's list in the order it came (seat order), so a 6th place sat above a 3rd.
function M.standings(placements, names, own_id)
	local rows = {}
	for _, p in ipairs(type(placements) == "table" and placements or {}) do
		if type(p) == "table" and M.ordinal(p.place) then
			local yours = own_id ~= nil and p.playerId == own_id
			local name = type(names) == "table" and str(names[p.playerId], nil) or nil
			rows[#rows + 1] = { place = p.place, name = name or (yours and "You" or "Player"), yours = yours, sent = #rows + 1 }
		end
	end
	table.sort(rows, function(a, b)
		if a.place ~= b.place then return a.place < b.place end
		return a.sent < b.sent
	end)
	for _, r in ipairs(rows) do r.sent = nil end
	return rows
end

-- What the matchResult push adds to the screen's facts, from the push and what the mod already holds: { match = S.MATCH | nil,
-- player_id = S.PLAYER_ID }. Works with no match at all (a result the server kept is shown at the next sign-in, before any match
-- exists). `agreements_offered` is the match's flag, true when there is no match to say otherwise.
-- `names` = playerId -> name: the roster of the match in hand first, then every summary of the result itself (a game of three or more
-- gives each PlayerSummary its playerId, seen through the recipient: our own id as it is, the others' as the server labels them), so a
-- result shown with no match still names every row that has a summary. Our own name is its summary's, never a guess.
function M.result_facts(d, who)
	who = who or {}
	local names = {}
	local roster = type(who.match) == "table" and rawget(who.match, "roster") or nil
	for id, r in pairs(type(roster) == "table" and roster or {}) do
		if type(r) == "table" and str(r.name, nil) then names[id] = r.name end
	end
	for _, p in ipairs(type(d.players) == "table" and d.players or {}) do
		if type(p) == "table" and type(p.playerId) == "string" and str(p.name, nil) then names[p.playerId] = p.name end
	end
	local placed = type(d.placements) == "table" and #d.placements > 0 and d.placements or nil
	-- a watched game whose winner the recording does not say (the end line's winnerUnknown): the screen names no winner, and it is never a loss
	return { placements = placed, at_exit = d.atExit == true, own_id = who.player_id, names = names, winner_unknown = d.winnerUnknown == true,
		agreements_offered = not (type(who.match) == "table" and who.match.agreements_offered == false) }
end

-- The screen's model from the matchResult facts. res = { won, draw, opp, players = { { name, seat, jokers, deckKey, deck,
-- stats } }, seed, seat, yourLives, oppLives }. Own player first (by seat, else the one that is not the opponent, else the
-- first); `players` is empty when the server sent no roster (a journal-restored result): the screen then shows the title,
-- the opponent and the buttons only.
-- One roster entry as the model carries it: the messages player with its jokers' sticker facts under snake_case names (eternal,
-- rental, perish_rounds = rounds left, 0 = perished) and the row's joker_slots. Facts the server did not send stay nil (an older
-- server renders as before). Copies, never the messages tables.
local function carry_player(p)
	local out = {}
	for k, v in pairs(p) do out[k] = v end
	out.joker_slots = type(p.jokerSlots) == "number" and p.jokerSlots or nil
	if type(p.jokers) == "table" then
		out.jokers = {}
		for i, j in ipairs(p.jokers) do
			if type(j) == "table" then
				local c = {}
				for k, v in pairs(j) do c[k] = v end
				c.eternal = j.eternal == true or nil
				c.rental = j.rental == true or nil
				c.perish_rounds = type(j.perishRounds) == "number" and j.perishRounds or nil
				out.jokers[i] = c
			else
				out.jokers[i] = j
			end
		end
	end
	return out
end

-- The Rematch button by where the rematch stands. The state is the server's: "idle" (nobody asked), "waiting" (rematchPending: we
-- asked), "offered" (rematchOffered: the opponent asked), "declined" (rematchDeclined: the opponent left, no rematch can happen).
-- BMP 1.0.6 has no rematch (its end screen returns both players to the lobby, PvP game_end.lua:6-12, :160-178); the status line is
-- worded like its lobby's waiting lines. enabled = false: the button is drawn inactive and does nothing.
M.REMATCH = {
	idle = { label = "Rematch", enabled = true, status = "" },
	waiting = { label = "Rematch Requested", enabled = false, status = "Waiting for %s" },
	offered = { label = "Accept Rematch", enabled = true, status = "%s wants a rematch" },
	declined = { label = "Rematch", enabled = false, status = "%s left the lobby" },
}
M.REMATCH_STATUS_SCALE = 0.3

function M.rematch_view(state, opp)
	local r = M.REMATCH[state] or M.REMATCH.idle
	local name = (type(opp) == "string" and opp ~= "") and opp or "Opponent"
	return { state = M.REMATCH[state] and state or "idle", label = r.label, enabled = r.enabled,
		status = (r.status:gsub("%%s", function() return name end)) }
end

-- The joker area's slot limit for one roster entry: the server's joker_slots, else (older server) the row's own length, never
-- under vanilla's 5.
function M.slot_limit(p)
	local n = type(p) == "table" and type(p.jokers) == "table" and #p.jokers or 0
	if type(p) == "table" and type(p.joker_slots) == "number" then return p.joker_slots end
	return math.max(n, 5)
end

-- Stamp one model joker's sticker facts on its card with vanilla's own setters (card.lua set_eternal / set_perishable /
-- set_rental); the rounds left are the server's, and a perished joker (0) takes vanilla's debuff look through set_debuff.
function M.stamp(card, j)
	if type(card) ~= "table" or type(j) ~= "table" then return end
	if j.eternal and card.set_eternal then card:set_eternal(true) end
	if j.perish_rounds ~= nil and card.set_perishable then
		card:set_perishable(true)
		if type(card.ability) == "table" then card.ability.perish_tally = j.perish_rounds end
		if j.perish_rounds <= 0 and card.set_debuff then card:set_debuff() end
	end
	if j.rental and card.set_rental then card:set_rental(true) end
end

-- The view one player's cards read their text from: { jokers = <that player's final OwnedJoker rows, in order> }, or nil when the
-- server sent no rows (an older server). The card's loc_vars (lib/joker_spec.lua) finds its row by uid in it, exactly as it does in
-- the run's view, so Idol's rank and suit, Lucky Cat's number and a copier's box come from the SAME server rows (messages.joker_row).
function M.row_view(p)
	if type(p) ~= "table" or type(p.jokers) ~= "table" then return nil end
	local rows = {}
	for _, j in ipairs(p.jokers) do
		if type(j) == "table" and type(j.row) == "table" then rows[#rows + 1] = j.row end
	end
	if #rows == 0 then return nil end
	-- `partial`: a hidden (face-down) slot left no row, so row positions are not the owner's slots (messages.copy_compat leaves its box off)
	return { jokers = rows, partial = (#rows ~= #p.jokers) or nil }
end

-- Dress one end-screen card from its roster joker's server row: the text view + the row's uid (loc_vars) and the live numbers /
-- counters / perish tally / debuff word (`core` = lib/render/rows_core.lua: the same stamp_values + apply_values an owned joker row
-- gets). A joker with no row (older server) keeps the plain card. Data only; nothing is decided here.
function M.stamp_row(card, j, view, core)
	if type(card) ~= "table" or type(j) ~= "table" or type(j.row) ~= "table" or view == nil then return end
	card.slatro_view, card.slatro_view_uid = view, j.row.uid
	if core then
		core.stamp_values(card, j.row)
		core.apply_values(card)
	end
end

function M.model(res)
	res = res or {}
	local list = {}
	local raw = type(res.players) == "table" and res.players or {}
	local own
	local standings = M.standings(res.placements, res.names, res.own_id)
	local ranked = #standings > 0
	if ranked then
		-- A game of three or more: every roster entry carries the server's playerId (seen through us: our own id as it is), so the own entry
		-- is the one whose playerId is S.PLAYER_ID (res.own_id), and only when exactly one entry has it. Never a name, the seat label
		-- ("guest"), "the first that is not the target", index 1 or a position matched against the placements: with no hit the screen has
		-- NO own entry (model.own false).
		local hits = 0
		if res.own_id ~= nil then
			for i, p in ipairs(raw) do
				if type(p) == "table" and p.playerId == res.own_id then hits = hits + 1; own = i end
			end
		end
		if hits ~= 1 then own = nil end
	else
		for i, p in ipairs(raw) do
			if type(p) == "table" and own == nil and res.seat and p.seat == res.seat then own = i end
		end
		if own == nil then
			for i, p in ipairs(raw) do
				if type(p) == "table" and own == nil and res.opp and p.name ~= res.opp then own = i end
			end
		end
		if own == nil and #raw > 0 then own = 1 end
	end
	if own then list[1] = carry_player(raw[own]) end
	for i, p in ipairs(raw) do
		if i ~= own and type(p) == "table" then list[#list + 1] = carry_player(p) end
	end
	local opp_name = res.opp
	if not opp_name then
		for i = 2, #list do opp_name = opp_name or list[i].name end
	end
	local your_place
	for _, r in ipairs(standings) do if r.yours then your_place = r.place end end
	local outcome = M.outcome(res.won, res.draw)
	if ranked and your_place ~= nil then outcome = your_place == 1 and "won" or "lost" end -- the place decides, never the winner field
	if res.at_exit == true then outcome = "lost" end
	if res.winner_unknown == true and not ranked and res.at_exit ~= true then outcome = "unknown" end -- no winner on record: neither a win, a draw nor a loss
	return {
		outcome = res.pending == true and "pending" or outcome,
		ranked = ranked, standings = standings, your_place = your_place, -- the server's places as sent (nothing here ranks)
		at_exit = res.at_exit == true, -- this seat LEFT: its place, and the game goes on without it
		unknown = outcome == "unknown" and res.pending ~= true, -- the winner is not known (a watched game): a neutral title, never GAME OVER
		watching = res.watching == true, -- a watched game: the labels say "Opponent", never "Your"
		agreements = res.agreements_offered ~= false and not ranked, -- false: no rematch is offered (a game of three or more, ranked by placements)
		pending = res.pending == true, -- the dead seat's screen while the other side still plays (BMP game_end.lua pending_death_screen)
		out = res.pending == true and res.out == true, -- ...of a game of three or more that goes on without this player (M.OUT_LINES)
		solo = res.solo == true, -- a lobby started alone (the server's facts.soloPvp): no nemesis row
		players = list,
		own = own ~= nil, -- players[1] is this player (false: a ranked roster with no unique playerId match: no entry is ours)
		opp = str(opp_name, "Opponent"),
		seed = type(res.seed) == "string" and res.seed or nil,
		yourLives = res.yourLives, oppLives = res.oppLives,
		history_url = type(res.history_url) == "string" and res.history_url or nil, -- this match's page (M.history_url); nil = no Match History button
		oppCol = res.oppCol, -- the opponent's avatar colour from the matchStart push (nil = BMP default)
		rematch = M.REMATCH[res.rematch] and res.rematch or "idle", -- where the rematch stands by the server's pushes (M.rematch_view)
	}
end

-- The title's colour name for an outcome, from the kit's palette (a watched game with no winner is plain white).
function M.title_colour(kit, outcome)
	if outcome == "unknown" then return kit.C.WHITE end
	if outcome == "draw" then return kit.C.BLUE end
	if outcome == "won" then return kit.C.EDITION or kit.C.GOLD end
	return kit.C.RED
end

-- The title of the screen: the outcome's own (YOU WIN! / GAME OVER / ...), or at a ranked game the player's own place ("2ND PLACE").
function M.title_text(model)
	if model.pending then return M.TITLE.pending end
	if model.ranked and model.your_place then return M.place_title(model.your_place) end
	if model.unknown then return M.TITLE.unknown end
	return M.TITLE[model.outcome]
end

-- "<Name>'s Jokers" heading for the shown player: BMP's k_end_player_jokers "#1#'s Jokers" with the player's own name, yours included
-- (PvP game_end.lua:64-77; there is no "Your Jokers").
function M.jokers_heading(model, sel)
	local p = model.players[sel]
	if not p then return "Jokers" end
	return str(p.name, "Player") .. "'s Jokers"
end

-- The cycle's option labels: every player's plain name, the local one first (MPAPI.end_screen_default_selection, API end_screen.lua:254-267:
-- displayName only, no "(you)" mark).
function M.cycle_options(model)
	local out = {}
	for i, p in ipairs(model.players) do out[i] = str(p.name, "Player") end
	return out
end

-- The player the screen opens on: your opponent (players[2]) when the roster has one, else you. players[1] stays
-- you; only the initial selection moves. The deck tabs already open on the opponent's deck (M.deck_tabs), so both agree.
function M.default_selection(model)
	if model.own == false then return 1 end -- no entry is ours: nobody is "the opponent"
	return #model.players >= 2 and 2 or 1
end

-- What the player cycle changes, and nothing else: the shown player's index (clamped to the roster), the heading over the joker
-- area, the area's slot limit and its joker rows. BMP's pvp_end_screen_select_player changes exactly these (PvP game_end.lua:94-102:
-- MPAPI.rebuild_jokers_area swaps the cards of the ONE CardArea, the heading is a ref-bound string); the screen is never rebuilt.
function M.selection(model, sel)
	local n = #model.players
	sel = tonumber(sel) or 1
	if sel < 1 or sel > n then sel = 1 end
	local p = model.players[sel]
	return { sel = sel, heading = M.jokers_heading(model, sel), limit = M.slot_limit(p), jokers = p and p.jokers or {} }
end

-- ---------------------------------------------------------------------------------------------------
-- the run summary (the server's series totals as sent) and the Match History link
--   CLASS: the end screen shows the server's totals; it never derives money or outcomes (only the counts are read as sent).
-- ---------------------------------------------------------------------------------------------------
M.SUMMARY = { stat_scale = 0.35, cell_w = 2.3 }
-- the rows, in order: key, label, colour name (a G.C entry)
M.SUMMARY_ROWS = { { "rerolls", "Reroll $", "GREEN" }, { "spent", "Spent", "MONEY" }, { "earned", "Earned", "MONEY" } }

local function series_of(p) return type(p) == "table" and type(p.series) == "table" and p.series or nil end

-- true when any player carries series totals (no summary block otherwise: an older server)
function M.has_summary(model)
	for _, p in ipairs(model.players or {}) do
		local s = series_of(p)
		if s and type(s.totals) == "table" then return true end
	end
	return false
end

-- The summary strings of one player { rerolls, spent, earned }, straight from series.totals and the player's stats
-- (rerolls = the totals' reroll $ only; the count is the vanilla Times Rerolled row). A fact the server did not send reads "-".
function M.summary(model, sel)
	local p = model.players and model.players[sel]
	local s = series_of(p)
	local t = s and type(s.totals) == "table" and s.totals or {}
	local function money(v) return type(v) == "number" and ("$" .. v) or "-" end
	-- the reroll COUNT is the vanilla "Times Rerolled" row above; this row is only the money spent on rerolls
	return { rerolls = money(t.rerollSpent), spent = money(t.spent), earned = money(t.earned) }
end

-- The page of one finished match: <server base>/history/<id>, only for a well-formed archive id (the server's HistoryId: 26 chars of
-- a-z2-7) on a non-empty base; nil otherwise (the Match History button is then not drawn).
function M.history_url(base, id)
	if type(base) ~= "string" or base == "" or type(id) ~= "string" or not id:match("^[a-z2-7]+$") or #id ~= 26 then return nil end
	return (base:gsub("/+$", "")) .. "/history/" .. id
end

-- The native tables vanilla's own stat rows read (create_UIBox_round_scores_row: G.GAME.round_scores / hand_usage /
-- round_resets.ante / round), as plain data from one player's messages stats. The shell writes them into G.GAME (a render target,
-- server truth in) and vanilla builds the rows, exactly as BMP's end_screen_body does (API end_screen.lua:405-431): the hand row
-- is the best hand SCORE, the poker_hand row the most played hand and its count. A player who played nothing reads vanilla's
-- "None (0)". Returns { scores = { <key> = amt }, hand_usage = { [name] = { count, order } }, ante, round }.
-- `score` is the messages's score decoder (messages.score, passed in by the shell: this file loads nothing). A score is the game's
-- double, so a naneinf run sends 1e999 (math.huge) or the string "nan": the decoder hands back the number vanilla's row
-- prints as naneinf / nan. Counts are plain integers and never go through it.
function M.native_scores(stats, score)
	stats = type(stats) == "table" and stats or {}
	local function num(v) return type(v) == "number" and v or 0 end
	local function sc(v)
		if score then v = score(v) end
		return type(v) == "number" and v or 0
	end
	local usage = {}
	if type(stats.mostPlayedHand) == "string" and type(stats.mostPlayedHandCount) == "number" and stats.mostPlayedHandCount > 0 then
		usage[stats.mostPlayedHand] = { count = stats.mostPlayedHandCount, order = stats.mostPlayedHand }
	end
	return {
		scores = { hand = sc(stats.bestHandScore), poker_hand = 0, cards_purchased = num(stats.cardsPurchased),
			times_rerolled = num(stats.rerolls), furthest_ante = num(stats.ante), furthest_round = num(stats.round) },
		hand_usage = usage, ante = num(stats.ante), round = num(stats.round),
	}
end

-- The shown deck's cards as plain { rank, suit, ... } rows in server order; nil when the player has none on record.
function M.deck_of(model, sel)
	local p = model.players[sel]
	if p and type(p.deck) == "table" and #p.deck > 0 then return p.deck end
	return nil
end

-- The View Deck overlay's tabs, as BMP's create_UIBox_view_nemesis_deck (PvP game_end.lua:481-502): "Nemesis Deck" first and chosen,
-- then "Your Deck", whichever player the joker cycle shows. One opponent = "Nemesis Deck"; several = "<Name>'s Deck" each. A solo
-- lobby (no opponent on the roster) has only "Your Deck". Rows are { label, player = <model.players index>, chosen }.
--   CLASS: the deck tabs were derived from the joker cycle's selection, so with yourself selected (the default) the opponent's deck
--   was unreachable; the tab set is a function of the roster alone.
function M.deck_tabs(model)
	local tabs, n = {}, #model.players
	if model.own == false then -- no entry is ours: every deck is somebody's, by name
		for i = 1, n do tabs[#tabs + 1] = { label = str(model.players[i].name, "Player") .. "'s Deck", player = i, chosen = i == 1 } end
		return tabs
	end
	for i = 2, n do
		tabs[#tabs + 1] = { label = (n == 2 and not model.watching) and "Nemesis Deck" or (str(model.players[i].name, "Player") .. "'s Deck"), player = i, chosen = #tabs == 0 }
	end
	if n >= 1 then tabs[#tabs + 1] = { label = model.watching and (str(model.players[1].name, "Player") .. "'s Deck") or "Your Deck", player = 1, chosen = #tabs == 0 } end
	return tabs
end

-- ---------------------------------------------------------------------------------------------------
-- nodes
-- ---------------------------------------------------------------------------------------------------
local function text(kit, s, scale, colour, extra)
	local c = { text = s, scale = scale, colour = colour or kit.C.UI.TEXT_LIGHT, shadow = true }
	for k, v in pairs(extra or {}) do c[k] = v end
	return { n = kit.UIT.T, config = c }
end

local function row(kit, nodes, config)
	local c = { align = "cm" }
	for k, v in pairs(config or {}) do c[k] = v end
	return { n = kit.UIT.R, config = c, nodes = nodes }
end

local function col(kit, nodes, config)
	local c = { align = "cm" }
	for k, v in pairs(config or {}) do c[k] = v end
	return { n = kit.UIT.C, config = c, nodes = nodes }
end

-- The nemesis avatar's key comes from kit.nemesis (lib/ui/nemesis.lua: both lives, read-only) and the sprite from
-- kit.avatar(key, size); both are the shell's (lib/ui_competitive.lua kit()). A kit without them (a bare spec) gets no avatar.
local function nemesis_key(kit, model)
	local n = kit.nemesis
	if n and n.key then return n.key(model.yourLives, model.oppLives, model.oppCol) end
	return nil
end

local function nemesis_row(kit, model)
	local value = { col(kit, { text(kit, model.opp, M.SIZES.nemesis_name, kit.C.WHITE, { maxw = 2.9 }) }, { minh = 0.7, padding = 0.1 }) }
	local key = nemesis_key(kit, model)
	local sprite = key and kit.avatar and kit.avatar(key, M.AVATAR_SIZE)
	if sprite then value[#value + 1] = col(kit, { { n = kit.UIT.O, config = { object = sprite, id = "end_nemesis_avatar" } } }, { padding = 0.05 }) end
	return row(kit, {
		row(kit, { text(kit, model.watching and "Opponent" or "Your Nemesis", M.SIZES.label) }, { padding = 0.02, minw = 2.9, maxw = 2.9 }),
		row(kit, {
			col(kit, value, { minh = 0.7, r = 0.1, minw = 3.8, colour = kit.C.BLACK, emboss = 0.05, padding = 0.05 }),
		}, { align = "cr" }),
	}, { padding = 0.05, r = 0.1, colour = kit.C.JOKER_GREY or kit.C.L_BLACK, emboss = 0.05 })
end

-- The ranked rows of a game of three or more, in the nemesis row's place (the same grey plate and black well, 3.8 wide): one line per seat in
-- the order the server sent, "<place> <name>", your own line on a blue plate. Up to 4 lines to a column; never more than TWO columns (a name
-- keeps room to read: 1.0 units or more), so past 8 seats the rows get shorter (`dense`) instead of the columns narrower.
M.STANDINGS = { w = 3.8, per_col = 4, max_cols = 2, line_h = 0.36, scale = 0.34, place_w = 0.6, dense_after = 8, dense_line_h = 0.24, dense_scale = 0.25 }
local function standings_row(kit, model)
	local Z = M.STANDINGS
	local list = model.standings
	local cols = math.min(Z.max_cols, math.max(1, math.ceil(#list / Z.per_col)))
	local per = math.ceil(#list / cols)
	local dense = #list > Z.dense_after
	local line_h, scale = dense and Z.dense_line_h or Z.line_h, dense and Z.dense_scale or Z.scale
	local cw = Z.w / cols - 0.12
	local columns = {}
	for c = 1, cols do
		local lines = {}
		for i = (c - 1) * per + 1, math.min(#list, c * per) do
			local s = list[i]
			lines[#lines + 1] = row(kit, {
				col(kit, { text(kit, M.ordinal(s.place), scale, kit.C.WHITE) }, { minw = Z.place_w, align = "cl" }),
				col(kit, { text(kit, s.name, scale, kit.C.WHITE, { maxw = cw - Z.place_w - 0.15 }) }, { minw = cw - Z.place_w, align = "cl" }),
			}, { minw = cw, minh = line_h, r = 0.08, colour = s.yours and kit.C.BLUE or nil, padding = 0.02 })
		end
		columns[c] = col(kit, lines, { align = "tm" })
	end
	return row(kit, {
		row(kit, { text(kit, "Standings", M.SIZES.label) }, { padding = 0.02, minw = 2.9, maxw = 2.9 }),
		row(kit, {
			row(kit, columns, { align = "tm", minw = Z.w, r = 0.1, colour = kit.C.BLACK, emboss = 0.05, padding = 0.05 }),
		}, { align = "cm" }),
	}, { padding = 0.05, r = 0.1, colour = kit.C.JOKER_GREY or kit.C.L_BLACK, emboss = 0.05 })
end

-- The result of a seat that left while the game goes on: no jokers, no stats, just its place and what it means.
M.EXIT_LINES = { { "Your place when you left the game.", 0.5 }, { "The game goes on without you.", 0.4 } }

local function seed_rows(kit, model)
	local out = {}
	local shown
	if model.seed then
		shown = model.seed
		if #shown > M.SEED_SHOWN then shown = shown:sub(1, M.SEED_SHOWN) .. "..." end
		out[#out + 1] = row(kit, {
			row(kit, { text(kit, "Seed", M.SIZES.stat) }, { padding = 0.02, minw = 2.9, maxw = 2.9 }),
			row(kit, {
				col(kit, { text(kit, shown, M.SIZES.stat, kit.C.WHITE, { maxw = 3.6 }) },
					{ minh = 0.5, r = 0.1, minw = 3.8, colour = kit.C.BLACK, emboss = 0.05, padding = 0.05 }),
			}, { align = "cr" }),
		}, { padding = 0.05, r = 0.1, colour = kit.C.JOKER_GREY or kit.C.L_BLACK, emboss = 0.05 })
	end
	-- Copy and Match History share one row (the right column is the screen's tallest): halves of the 3.8 wide well
	local pair = (model.seed and model.history_url) and true or nil
	local half = pair and 1.85 or 3.8
	local buttons = {}
	if model.seed then
		buttons[#buttons + 1] = kit.button({ id = "copy_seed_button", button = "slatro_end_copy_seed", label = { "Copy" }, colour = kit.C.BLUE,
			scale = 0.3, minw = half, maxw = half, minh = 0.4, col = pair })
	end
	if model.history_url then
		buttons[#buttons + 1] = kit.button({ id = "history_button", button = "slatro_end_history", label = { "Match History" }, colour = kit.C.BLUE,
			scale = 0.3, minw = half, maxw = half, minh = 0.4, col = pair })
	end
	if #buttons == 2 then out[#out + 1] = row(kit, { buttons[1], col(kit, {}, { minw = 0.1 }), buttons[2] }, {})
	elseif #buttons == 1 then out[#out + 1] = buttons[1] end
	return out
end

-- The left column, as MPAPI.end_screen_body builds it (API end_screen.lua:405-431): vanilla's own create_UIBox_round_scores_row for
-- hand, poker_hand, then two columns of cards purchased / rerolled and ante / round. kit.score_row = that vanilla function.
function M.stat_nodes(kit)
	local function sr(key, colour) return kit.score_row(key, colour) end
	local gap = { n = kit.UIT.R, config = { minh = 0.08 } }
	return {
		sr("hand"), sr("poker_hand"),
		{ n = kit.UIT.R, config = {}, nodes = {
			{ n = kit.UIT.C, nodes = { sr("cards_purchased", kit.C.MONEY), gap, sr("times_rerolled", kit.C.GREEN) } },
			{ n = kit.UIT.C, config = { minw = 0.08 } },
			{ n = kit.UIT.C, nodes = { sr("furthest_ante", kit.C.FILTER), gap, sr("furthest_round", kit.C.FILTER) } },
		} },
	}
end

-- One compact stat cell in vanilla's create_UIBox_round_scores_row look: the label over the value in a black well. The value text is
-- bound (ref_table / ref_value) to the live `values` table so the player cycle rewrites it without a rebuild.
local function summary_cell(kit, key, label, colour, values)
	local G_ = M.SUMMARY
	return col(kit, {
		row(kit, { text(kit, label, G_.stat_scale) }, { padding = 0.02 }),
		row(kit, { col(kit, { text(kit, values[key], G_.stat_scale + 0.05, colour, { id = "end_summary_" .. key, ref_table = values, ref_value = key, maxw = G_.cell_w - 0.2 }) },
			{ minh = 0.4, r = 0.1, minw = G_.cell_w - 0.2, colour = kit.C.BLACK, emboss = 0.05, padding = 0.04 }) }, { padding = 0.02 }),
	}, { padding = 0.04, r = 0.1, minw = G_.cell_w, colour = kit.C.JOKER_GREY or kit.C.L_BLACK, emboss = 0.05 })
end

-- The summary block: ONE row of three cells (rerolls / spent / earned), as wide as the vanilla stat grid above it, so it adds one cell's
-- height to the screen and not three rows'. `values` is the live table.
--   CLASS: an overlay stacked in fixed units with no fit to the room (the end screen ran past the window edge).
function M.summary_nodes(kit, values)
	local cells = {}
	for i, d in ipairs(M.SUMMARY_ROWS) do
		if i > 1 then cells[#cells + 1] = col(kit, {}, { minw = 0.08 }) end
		cells[#cells + 1] = summary_cell(kit, d[1], d[2], kit.C[d[3]], values)
	end
	return row(kit, cells, {})
end

-- The player cycle: the top of the right column (nil for a lone player).
local function cycle_row(kit, model, sel)
	if not (#model.players > 1 and kit.cycle) then return nil end
	return row(kit, { col(kit, { kit.cycle({ options = M.cycle_options(model), current_option = sel,
		opt_callback = "slatro_end_player", w = M.SELECTOR.cycle_w, cycle_shoulders = true, no_pips = true,
		focus_args = { snap_to = true, nav = "wide" } }) }, { minw = M.SELECTOR.cycle_w }) }, { padding = 0.04 })
end

-- View Deck sits at the right end of the jokers heading's row (the row is already as tall as the button), with an empty column of its
-- width at the left so the heading stays centred over the joker area.
local function view_deck_button(kit)
	local V = M.SELECTOR.view_deck
	return col(kit, { {
		n = kit.UIT.C, config = { button = "slatro_end_view_deck", align = "cm", padding = V.padding, colour = kit.C.BLUE, emboss = 0.05,
			minh = V.minh, minw = M.SELECTOR.view_deck_w, maxw = M.SELECTOR.view_deck_w, r = 0.1, shadow = true, hover = true },
		nodes = { text(kit, "View Deck", V.scale, nil, { col = true }) },
	} }, {})
end

-- The whole contents list for create_UIBox_generic_options. `view` = { sel = <player index>, area = <the jokers CardArea
-- object>, title = <a node for the title, or nil for plain text> }.
-- The stack is title / jokers heading + View Deck / joker area / [stats | cycle + nemesis + seed] / the exit buttons in ONE row. The room is a
-- constant 11.5 units tall (G.TILE_H), so the screen is laid out to fit it: the player cycle sits in the right column beside the stats and the
-- buttons share a row, where they used to take a full row and a 2.8 unit column (the screen ran 3 units past the window edge).
--   CLASS: an overlay stacked in fixed units with no fit to the room.
function M.content(kit, model, view)
	view = view or {}
	local sel = view.sel or 1
	local title = view.title or text(kit, M.title_text(model), M.TITLE_SCALE, M.title_colour(kit, model.outcome))
	local rows = { row(kit, { title }, { padding = 0.08 }) }

	local body = {}
	local p = model.players[sel]
	if model.at_exit then
		-- a seat that left: its place and the one button that goes on (no rematch, no jokers, no deck: the server sent none)
		for _, line in ipairs(M.EXIT_LINES) do body[#body + 1] = row(kit, { text(kit, line[1], line[2]) }, { padding = 0.05 }) end
		body[#body + 1] = row(kit, {}, { minh = M.SELECTOR.button_gap })
		for _, n in ipairs(M.right_nodes(kit, model, view)) do body[#body + 1] = n end
	elseif p then
		-- the jokers panel: heading (with View Deck), the CardArea
		-- the heading follows view.heading.text when the shell hands one in (the player cycle writes it; BMP binds its heading the
		-- same way, API end_screen.lua:335-362: ref_table / ref_value, maxw 5)
		local heading = type(view.heading) == "table" and { ref_table = view.heading, ref_value = "text", maxw = 5 } or nil
		if heading then view.heading.text = M.jokers_heading(model, sel) end
		body[#body + 1] = row(kit, { col(kit, {}, { minw = M.SELECTOR.view_deck_w + 0.3 }), col(kit, { text(kit, M.jokers_heading(model, sel), M.SIZES.jokers, nil, heading) }, { minw = M.SELECTOR.heading_w }),
			view_deck_button(kit) }, { padding = 0.04 })
		if view.area then
			body[#body + 1] = row(kit, { { n = kit.UIT.O, config = { object = view.area } } }, { padding = 0.05 })
		end

		-- left column: the stats of the shown player
		local left = M.stat_nodes(kit)
		if M.has_summary(model) then -- the run summary under the vanilla rows; its values stay the local player's, like the vanilla rows above it
			local values = type(view.summary) == "table" and view.summary or M.summary(model, 1)
			if type(view.summary) == "table" then for k, v in pairs(M.summary(model, 1)) do values[k] = v end end
			left[#left + 1] = { n = kit.UIT.R, config = { minh = 0.1 } }
			left[#left + 1] = M.summary_nodes(kit, values)
		end
		-- right column: the selector over the nemesis + seed rows
		local right = { cycle_row(kit, model, sel) }
		for _, n in ipairs(M.info_nodes(kit, model)) do right[#right + 1] = n end
		body[#body + 1] = row(kit, { col(kit, left, { padding = 0.04 }), col(kit, right, { align = "tm", padding = 0.04 }) }, { padding = 0.05 })
		if model.pending then
			body[#body + 1] = row(kit, M.right_nodes(kit, model, view), { padding = 0.05 })
		else
			for _, n in ipairs(M.right_nodes(kit, model, view)) do body[#body + 1] = n end
		end
	else
		if not model.out then body[#body + 1] = row(kit, { text(kit, "vs " .. model.opp, 0.6) }, { padding = 0.1 }) end -- out of three or more: no one opponent
		for _, n in ipairs(M.info_nodes(kit, model)) do body[#body + 1] = n end
		for _, n in ipairs(M.right_nodes(kit, model, view)) do body[#body + 1] = n end
	end
	rows[#rows + 1] = row(kit, { col(kit, body) }, { padding = 0.1 })
	return rows
end

-- Bind the first text node under `node` (a UIBox_button's label) to tbl[key], so the label follows the table without a rebuild.
local function bind_label(kit, node, tbl, key)
	if type(node) ~= "table" then return false end
	if node.n == kit.UIT.T and type(node.config) == "table" then
		node.config.ref_table, node.config.ref_value = tbl, key
		return true
	end
	for _, child in ipairs(node.nodes or {}) do
		if bind_label(kit, child, tbl, key) then return true end
	end
	return false
end

-- The nemesis row and the seed + Copy / Match History rows (the right column under the selector). Nothing for the out-of-lives screen.
function M.info_nodes(kit, model)
	local nodes = {}
	if model.pending then return nodes end
	if model.ranked then nodes[1] = standings_row(kit, model) -- the places the server sent, where a pair has its nemesis
	elseif not model.solo then nodes[1] = nemesis_row(kit, model) end
	for _, n in ipairs(seed_rows(kit, model)) do nodes[#nodes + 1] = n end
	return nodes
end

-- The exits under both columns: the rematch status line over ONE row of buttons (Rematch / Return to Lobby / Leave Lobby), each BMP's
-- 3.8 x 0.85. view.rematch = the live table of M.rematch_view fields the shell keeps for the screen on show (nil = built from the
-- model's state); the status line and the Rematch button's label read it every frame, and the button's own per-frame func
-- (slatro_rematch_button) takes its colour and its press from the same table.
function M.right_nodes(kit, model, view)
	local nodes = {}
	local rematch = type(view) == "table" and view.rematch or M.rematch_view(model.rematch, model.opp)
	local B = M.BUTTON
	if kit.watching and kit.watching() then -- watching a finished game: back to the list of games, or out to the menu (no rematch, no lobby)
		nodes[1] = row(kit, {
			col(kit, { kit.button({ id = "end_list", button = "slatro_watch_end_list", label = { "Back to the list" }, colour = kit.C.BLUE,
				minw = B.minw, minh = B.minh, scale = B.scale }) }, { padding = 0.04 }),
			col(kit, { kit.button({ id = "end_leave", button = "slatro_watch_exit", label = { "Main Menu" }, colour = kit.C.RED,
				minw = B.minw, minh = B.minh, scale = B.scale }) }, { padding = 0.04 }),
		}, {})
		return nodes
	end
	if model.out then
		for _, line in ipairs(M.OUT_LINES) do nodes[#nodes + 1] = row(kit, { text(kit, line[1], line[2]) }, { padding = 0.05 }) end
		nodes[#nodes + 1] = row(kit, {}, { minh = M.SELECTOR.button_gap })
		nodes[#nodes + 1] = row(kit, {
			col(kit, { kit.button({ id = "end_watch", button = "slatro_out_watch", label = { "Keep Watching" }, colour = kit.C.ORANGE,
				minw = B.minw, minh = B.minh, scale = B.scale }) }, { padding = 0.04 }),
			col(kit, { kit.button({ id = "end_leave", button = "slatro_leave_match", label = { "Leave Lobby" }, colour = kit.C.RED,
				minw = B.minw, minh = B.minh, scale = B.scale }) }, { padding = 0.04 }),
		}, { padding = 0.04 })
		return nodes
	end
	if model.pending then -- BMP: the three lines replace the nemesis row, Leave Lobby is the only button (it concedes here, the third line says so)
		for _, line in ipairs(M.PENDING_LINES) do nodes[#nodes + 1] = row(kit, { text(kit, line[1], line[2]) }, { padding = 0.05 }) end
		nodes[#nodes + 1] = row(kit, {}, { minh = M.SELECTOR.button_gap })
		nodes[#nodes + 1] = row(kit, { kit.button({ id = "end_leave", button = "slatro_leave_match", label = { "Leave Lobby" }, colour = kit.C.RED,
			minw = B.minw, minh = B.minh, scale = B.scale }) }, { padding = 0.04 })
		return nodes
	end
	if model.at_exit then -- the game goes on without this seat: one button, the way out (this seat is already out of the lobby: Main Menu)
		nodes[1] = row(kit, { kit.button({ id = "end_leave", button = "slatro_leave_match", label = { "Main Menu" }, colour = kit.C.RED,
			minw = B.minw, minh = B.minh, scale = B.scale }) }, { padding = 0.04 })
		return nodes
	end
	if model.agreements == false then -- no agreements at this size: no rematch, no status line; back to the lobby or out
		nodes[1] = row(kit, {
			col(kit, { kit.button({ id = "end_return", button = "slatro_return_lobby", label = { "Return to Lobby" }, colour = kit.C.ORANGE,
				minw = B.minw, minh = B.minh, scale = B.scale }) }, { padding = 0.04 }),
			col(kit, { kit.button({ id = "end_leave", button = "slatro_leave_match", label = { "Leave Lobby" }, colour = kit.C.RED,
				minw = B.minw, minh = B.minh, scale = B.scale }) }, { padding = 0.04 }),
		}, {})
		return nodes
	end
	nodes[1] = row(kit, { text(kit, rematch.status, M.REMATCH_STATUS_SCALE, nil,
		{ ref_table = rematch, ref_value = "status", maxw = B.minw, id = "end_rematch_status" }) }, { minh = 0.3 })
	local button = kit.button({ id = "end_rematch", button = rematch.enabled and "slatro_rematch" or "nil", label = { rematch.label },
		colour = rematch.enabled and kit.C.GREEN or kit.C.UI.BACKGROUND_INACTIVE, func = "slatro_rematch_button", ref_table = rematch,
		minw = B.minw, minh = B.minh, scale = B.scale })
	bind_label(kit, button, rematch, "label")
	-- BMP game_end.lua:418-433: RETURN TO LOBBY (the pairing goes back to its lobby, both seats seated) beside LEAVE LOBBY (out to the main menu)
	nodes[2] = row(kit, {
		col(kit, { button }, { padding = 0.04 }),
		col(kit, { kit.button({ id = "end_return", button = "slatro_return_lobby", label = { "Return to Lobby" }, colour = kit.C.ORANGE,
			minw = B.minw, minh = B.minh, scale = B.scale }) }, { padding = 0.04 }),
		col(kit, { kit.button({ id = "end_leave", button = "slatro_leave_match", label = { "Leave Lobby" }, colour = kit.C.RED,
			minw = B.minw, minh = B.minh, scale = B.scale }) }, { padding = 0.04 }),
	}, {})
	return nodes
end

-- The full overlay definition: the generic frame (no BACK, win/draw ring in the edition colour) with the Jimbo column wrapped
-- around it exactly as vanilla create_UIBox_game_over does (t.nodes[1] replaced by [jimbo_spot | frame]).
-- `bg` = the eased background colour table; `spot` = the Moveable for the Jimbo spot (nil in specs).
function M.definition(kit, model, view, bg, spot)
	local won_or_draw = model.outcome == "won" or model.outcome == "draw"
	local t = kit.generic({
		padding = 0, bg_colour = bg, no_back = true,
		colour = won_or_draw and kit.C.BLACK or nil,
		outline_colour = won_or_draw and (kit.C.EDITION or kit.C.GOLD) or nil,
		contents = M.content(kit, model, view),
	})
	if type(t) == "table" and t.nodes then
		t.nodes[1] = row(kit, {
			col(kit, { { n = kit.UIT.O, config = { padding = 0, id = "jimbo_spot", object = spot } } }, { padding = M.JIMBO_PADDING }),
			col(kit, { t.nodes[1] }, { padding = 0.1 }),
		}, { padding = 0.1 })
		t.config = t.config or {}
		t.config.id = "slatro_end_screen"
	end
	return t
end

-- A canned matchResult for the dev menu-shots hook point (G.FUNCS.slatro_demo_end) and the specs: two players, five jokers and a
-- full 52-card deck each (a few cards carry an enhancement / edition / seal). outcome = "won" | "lost" | "draw".
function M.demo_result(outcome)
	local ranks = { "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT", "NINE", "TEN", "JACK", "QUEEN", "KING", "ACE" }
	local suits = { "SPADES", "HEARTS", "CLUBS", "DIAMONDS" }
	local function deck(seed)
		local d = {}
		for _, su in ipairs(suits) do
			for i, r in ipairs(ranks) do
				local c = { rank = r, suit = su }
				if (i + seed) % 11 == 0 then c.enhancement = "GLASS" end
				if (i + seed) % 13 == 0 then c.edition = "FOIL" end
				if (i + seed) % 17 == 0 then c.seal = "RED" end
				d[#d + 1] = c
			end
		end
		return d
	end
	local function player(name, seat, seed, jokers)
		return { name = name, seat = seat, jokers = jokers, series = { rounds = {}, shops = {}, totals = { earned = 1312 + seed, spent = 1240 + seed, rerollSpent = 310,
			packsOpened = 3, vouchers = 2, pvpWon = 3 - seed % 3, pvpLost = 1 + seed % 3 } }, deckKey = "d_srv_red", deck = deck(seed),
			stats = { bestHand = "Flush", bestHandScore = 48000 * (seed + 1), mostPlayedHand = "Pair", mostPlayedHandCount = 7 + seed, cardsPurchased = 9 + seed, rerolls = 4 + seed, ante = 6, round = 17 + seed,
				highestPvpScore = 1.5e6 * (seed + 1) } }
	end
	return {
		won = outcome == "won", draw = outcome == "draw", opp = "Rival", seat = "host",
		history_url = M.history_url("http://127.0.0.1:28788", "abcdefghijklmnopqrstuvwxyz"),
		seed = "9F3A7C21D0B84E65A1C93D7720EE18B4",
		players = {
			player("Alex", "host", 0, { { key = "j_srv_abstract" }, { key = "j_srv_banner", edition = "FOIL" },
				{ key = "j_srv_baron", edition = "POLYCHROME" }, { key = "j_srv_acrobat" }, { key = "j_srv_ancient", edition = "HOLOGRAPHIC" } }),
			player("Rival", "guest", 3, { { key = "j_srv_arrowhead" }, { key = "j_srv_astronomer", edition = "NEGATIVE" }, { key = "j_srv_baseball" } }),
		},
	}
end

-- A canned Royale result for the screenshots, built the way the live push is read (result_facts): four seats, Alex (us, playerId "p1",
-- the id the demo holds as S.PLAYER_ID) tied for 2nd with Wren, Rival 1st, Tess 4th; every summary carries its playerId and the names
-- come from the summaries. `left` = the result of a seat that left (its own place only, no players). `seats` = a bigger game's seat
-- count (the placements only; "Player 5" to "Player <n>" are named by the match's roster, as a player with no summary would be).
function M.demo_royale_result(left, seats)
	local base = M.demo_result("lost")
	local d = { atExit = left == true, placements = { { playerId = "p1", place = 3 } } }
	local roster = {}
	if not left then
		local players = { base.players[1], base.players[2] }
		for i, nm in ipairs({ "Wren", "Tess" }) do
			local p = {}
			for k, v in pairs(base.players[i]) do p[k] = v end
			p.name, p.seat = nm, "seat" .. (i + 2)
			players[#players + 1] = p
		end
		for i, p in ipairs(players) do p.playerId = "p" .. i end
		d.players = players
		d.placements = { { playerId = "p1", place = 2 }, { playerId = "p2", place = 1 }, { playerId = "p3", place = 2 }, { playerId = "p4", place = 4 } }
		for i = 5, tonumber(seats) or 0 do
			local id = "p" .. i
			roster[id] = { name = "Player " .. i }
			d.placements[#d.placements + 1] = { playerId = id, place = i }
		end
	end
	local res = M.result_facts(d, { match = { roster = roster, agreements_offered = false }, player_id = "p1" })
	res.won, res.draw, res.seat, res.opp, res.seed, res.history_url = false, false, "host", "Rival", base.seed, base.history_url
	res.players = d.players
	return res
end

return M
