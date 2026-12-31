-- Competitive menu part: the match HUD data, speed clock row, cancel and forfeit buttons, ante timer and small status plates.
--
-- Technical notes:
-- Part of lib/ui_competitive.lua: the match HUD data (M.hud_data, opponent score, END PVP), the PvP speed-clock row, CANCEL MATCH /
-- FORFEIT, the ante-timer row, and the small plates (opponent away, status, IN_MATCH, reconnecting). Called from lib/hooks/match.lua and
-- match_hud.lua. Display only: the server's view decides every state; nothing here asks a native table whether something happened.
return function(M, W)
local menus, kit, bound, match_hud, open_overlay = W.menus, W.kit, W.bound, W.match_hud, W.open_overlay
local grid_area, open_menu_on = W.grid_area, W.open_menu_on
-- ---------------------------------------------------------------------------------------------------
-- Match HUD hud_data: the native HUD (lib/hooks/match_hud.lua) draws Lives / Timer / Enemy location / Calculate Score from what the
-- controller hands over here; the only widget of our own left is the END PVP button under the PvP blind panel.
-- ---------------------------------------------------------------------------------------------------

-- The opponent score line. The server WITHHOLDS the score until you have played a hand in the PvP blind (ruleset
-- visibility, BMP hide_score_until_played), so an absent roundScore renders "???" and the number once it is present.
-- A score from an earlier ante's blind (the push table outlives the blind) is stale: also "???". Pure.
-- The PvP blind's enemy panel (name, "Current Enemy score", enemy hands) stays up from the blind's start until the blind is LEFT, as BMP's
-- does (it resets only when the next blind starts). The server's own flag says which blind this is: view.inPvpBlind is true from the
-- Nemesis blind's select screen and is rewritten only when the NEXT blind is offered (RunBlind.startBlind), so it covers the whole
-- blind, its decided state and the shop views that carry its cash-out (the HUD panel itself slides away with vanilla's Blind:defeat).
-- The phases list only drops the select screens. Server fields only. Pure.
--   CLASS: the panel's lifetime was keyed on view.roundOutcome, a field only SOME ways of ending the PvP blind set (a won / failed
--   blind do, Run.pvpEnd does not), so the panel went the moment the server cleaned up the score. Now keyed on the blind flag alone.
local PVP_PANEL_PHASES = { BLIND_ACTIVE = true, PVP_PENDING = true, BLIND_FAILED = true, SHOP = true }
function M.pvp_panel_shown(view)
	if type(view) ~= "table" or view.inPvpBlind ~= true then return false end
	return PVP_PANEL_PHASES[view.phase] == true
end

-- The opponent's LIVE score for the HUD panel (opponentUpdate; withheld until you played), when it is a number from THIS ante (a score
-- from an earlier ante's blind is stale), else nil. The cash-out row does not use it (see eval_blind_text). Pure.
local function current_opp_score(match, view)
	local target = W.messages_of().match_opponent(match) -- the target seat's row (the pair's opponent)
	local o = target and target.opp
	if type(o) ~= "table" or type(o.roundScore) ~= "number" then return nil end
	if view and view.ante ~= nil and o.ante ~= nil and o.ante ~= view.ante then
		-- The PvP blind is the boss: once it is beaten the view's ante is already N+1 (Run.vanillaAnte) while the panel still shows THIS
		-- blind (PVP_PENDING / BLIND_FAILED / SHOP), so its score is stamped N. Only that one step back is the same blind's, never an older one.
		--   CLASS: the boss-defeat ante flip was read as a new blind, hiding (and, keyed on it, resetting) the opponent's final score.
		local same_blind = o.ante == view.ante - 1 and view.phase ~= "BLIND_ACTIVE" and PVP_PANEL_PHASES[view.phase] == true
		if not same_blind then return nil end
	end
	return o.roundScore
end

-- The number part, shared with the blind-target HUD (hooks/run.lua): the opponent's score, or nil while it is hidden.
function M.opp_score_value(match, view)
	local score = current_opp_score(match, view)
	if score == nil then return nil end
	-- defence in depth (server fields only, never native G.*): in the PvP blind with no hand played is ??? whatever arrived
	if view and view.inPvpBlind and (tonumber(view.handsPlayed) or 0) == 0 then return nil end
	return score
end

-- The cash-out's blind row (vanilla add_round_eval_row 'blind1' prints G.GAME.blind.chip_text). BMP blind_hud.lua:196-215 sets it to the
-- enemy's score (PVP.Score.display) just before the row: the opponent's FINAL score of the blind. Its only source is the VIEW that
-- builds the cash-out (view.pvpEnemyScore, set by the server at the cleanup for two players and, the Robot's, for a solo run), so it is
-- there whenever the rows are, in order and after a reconnect: "???" while the view has none. nil = not a PvP blind: native's text
-- stays. `match` is unused (kept for the callers' signature). Server fields only. Pure.
--   CLASS: the eval row read the blind's native chip_text (stale "???" / the forced target) because the HUD hud_data that rewrites it each
--   frame is gone by cash-out; the row's one producer (roundend emit_row) now asks this for the text. And the score was a fact of a
--   second channel (the live opponentUpdate, then a pvpResult push) whose order against the view was timing: it is now a field of the
--   view the rows are built from.
function M.eval_blind_text(match, view, fmt)
	if not M.pvp_panel_shown(view) then return nil end
	local score = type(view) == "table" and view.pvpEnemyScore or nil
	if type(score) ~= "number" then return "???" end
	return (fmt or tostring)(score)
end

-- The cash-out blind row's chip: BMP (blind_hud.lua:201-202) points it at the nemesis avatar (atlas + the nemesis key's pos). This is
-- the nemesis key for a PvP blind (the same key the HUD avatar uses: both lives + the opponent's colour), nil for any other blind.
-- Server fields only, keyed on the server's inPvpBlind (through pvp_panel_shown), never on a blind's name. Pure.
function M.eval_blind_nemesis_key(match, view)
	if not M.pvp_panel_shown(view) then return nil end
	local mh = match_hud()
	local nemesis = W.messages_of().match_nemesis(match) -- the Nemesis seat the server named (never the live target): its lives and colour
	return W.load_lib("lib/ui/nemesis.lua").key(mh.my_lives(view, match), mh.opp_lives(view, nemesis), nemesis and nemesis.col)
end

-- The HUD hud_data: what the controller (hooks/match.lua, lib/sync.lua, hooks/run.lua) hands over, all server fields. The native HUD
-- (lib/hooks/match_hud.lua) derives its Lives / Timer / Enemy location / Calculate Score boxes from it through lib/ui/match_hud.lua.
local function fresh_hud_data()
	return { view = nil, match = nil, ante_row = nil, pvp_row = nil, opp_clock = nil, timer_ms = nil,
		calc = nil }
end
M.hud_data = fresh_hud_data()

-- The Royale Standings panel (n-seat spec 2.6 / 7, B2): a UIBox of its own on the right edge of the screen, drawn from the last `standings`
-- push as received (lib/ui/standings.lua says what it shows and lays it out; nothing is ranked or cut here). A pair or a solo game has no
-- board, so nothing is ever built there. Rebuilt only by M.sync_standings: from refresh_opp_score (once per frame, after a push, through
-- F.seats_redraw), from the HIDE / SHOW press, and from M.ensure_standings (the box is gone without a push: Game:delete_run removes every
-- stage object at each start_run). The collapsed flag is this part's own UI state; hide_standings resets it.
local standings_lib
local function standings() standings_lib = standings_lib or W.load_lib("lib/ui/standings.lua"); return standings_lib end
local standings_collapsed = false
local standings_pvp = false -- the viewer is playing the PvP blind (server view): the score and hands columns show only then

local function remove_standings()
	if M.standings_box then pcall(function() M.standings_box:remove() end); M.standings_box = nil end
end

function M.sync_standings(match)
	local msgs = W.messages_of()
	local lib = standings()
	local model = lib.model(match, { collapsed = standings_collapsed, pvp = standings_pvp, score_text = msgs.score_text, target = msgs.match_opponent(match) })
	remove_standings()
	if model == nil then return end -- no board: a pair, a solo game, or a Royale match before its first standings push
	pcall(function()
		M.standings_box = UIBox({ definition = lib.definition(kit(), model), config = { align = lib.PLACE.align, offset = lib.PLACE.offset, major = G.ROOM_ATTACH } })
	end)
end

-- The frame hook's check: the panel is up while the HUD has a match with a board. A box that is missing or REMOVED (a new run, a reconnect
-- resume or a rematch clears the stage) is rebuilt once. Cheap on every other frame: no model is built unless a rebuild is due.
-- `view` = the server view now: entering or leaving the PvP blind redraws the board (no standings push has to say so).
function M.ensure_standings(view)
	local match = M.hud_data.match
	if match == nil or not standings().applies(match) then return end
	local pvp = W.messages_of().pvp_started(view)
	local same = pvp == standings_pvp
	standings_pvp = pvp
	if same and M.standings_box ~= nil and not M.standings_box.REMOVED then return end
	if M.standings_box ~= nil and M.standings_box.REMOVED then M.standings_box = nil end -- a live box is removed by the redraw
	M.sync_standings(match)
end

-- HIDE / SHOW on the panel: the one-line form and back. Redraws once, from the match the last push left in the hud data.
function M.toggle_standings()
	standings_collapsed = not standings_collapsed
	M.sync_standings(M.hud_data.match)
end

function M.hide_standings()
	standings_collapsed, standings_pvp = false, false
	remove_standings()
end

-- Re-read on an opponentUpdate (the match table is replaced / its opp sub-table changed), a standings push or a target change.
function M.refresh_opp_score(match, view)
	M.hud_data.match, M.hud_data.view = match, view or M.hud_data.view
	M.sync_standings(match)
end

-- END PVP: one button beside the PvP blind panel (G.HUD_blind) while the server would accept it, in a SOLO / practice run only
-- (ends the blind as a win now). BMP's match HUD has no such button, so a live match never shows it: the mode is the server's own
-- word (no match table from matchStart, or view.facts.soloPvp), never a native field. The panel's own text (opponent name, enemy
-- score, enemy hands) is drawn by hooks/match_hud.lua.
function M.end_pvp_wanted(view, match)
	return match == nil or match_hud().solo(view)
end

-- The button sits to the RIGHT of the panel (align "cr": left edge on the panel's right edge), not under it where the Round score
-- row is, pushed down so it clears the joker row.
M.END_PVP_PLACE = { align = "cr", offset = { x = 0.15, y = 1.9 } }
local function remove_end()
	if M.end_box then pcall(function() M.end_box:remove() end); M.end_box = nil end
	M.end_for = nil
end

local function show_end()
	if M.end_box and not M.end_box.REMOVED and M.end_for == G.HUD_blind then return end
	remove_end()
	if not G.HUD_blind then return end
	pcall(function()
		M.end_for = G.HUD_blind
		M.end_box = UIBox({
			definition = { n = G.UIT.ROOT, config = { align = "cm", padding = 0.05, colour = G.C.CLEAR }, nodes = {
				UIBox_button({ label = { "END PVP" }, button = "slatro_end_pvp", colour = G.C.RED, minw = 2.4, minh = 0.5, scale = 0.32 }) } },
			config = { align = M.END_PVP_PLACE.align, offset = M.END_PVP_PLACE.offset, major = G.HUD_blind },
		})
	end)
end

function M.hide_pvp_hud() -- the match is over / left: the hud_data starts empty again
	remove_end()
	M.hide_standings()
	M.hud_data = fresh_hud_data()
end

-- From the latest view (called after every view application): the hud_data's view / match, and END PVP where the server accepts it.
function M.manage_pvp_hud(view, match)
	M.hud_data.view, M.hud_data.match = view, match
	if view and view.inPvpBlind and (view.phase == "BLIND_ACTIVE" or view.phase == "PVP_PENDING") then
		-- END PVP only where the server accepts it (view.actions.canEndPvpEarly; phase fallback: never after standing)
		local acts = view.actions
		local can
		if type(acts) == "table" and acts.canEndPvpEarly ~= nil then can = acts.canEndPvpEarly == true
		else can = view.phase ~= "PVP_PENDING" end
		if can and M.end_pvp_wanted(view, match) then show_end() else remove_end() end
	else
		remove_end()
	end
end

-- The TIMER box's hover popup on canned data (menushots hook point: a capture has no pointer): the real tip + opponent rows and popup box, centred.
function M.show_timer_hover_demo(model)
	local mh, k = match_hud(), kit()
	local rows = mh.timer_hover_rows(k, model, model.opp_name, false)
	M.timer_demo_box = UIBox({ definition = mh.popup_definition(k, rows), config = { align = "cm", offset = { x = -4.5, y = 2.5 }, major = G.ROOM_ATTACH } })
end

-- The Standings panel on canned pushes (menushots hook point: G.FUNCS.slatro_demo_standings8 / _standings8_collapsed / _standings16 /
-- _royale_header, defined by lib/hooks/match_hud.lua only under SRVLATRO_AUTOPILOT=menushots). The match is a plain table shaped like
-- S.MATCH; the panel is the real one. Names are neutral handles, never a real person's.
local function demo_row(id, name, rank, lives, score, hands, status, flags)
	return { playerId = id, name = name, rank = rank, lives = lives, pvpScore = score, handsLeft = hands, status = status,
		you = flags == "you", target = flags == "target" }
end
-- sixteen players: you are 10th (just under the line after 8), the target 7th, five players out at the bottom
local function demo_sixteen()
	local rows = {}
	for i = 1, 16 do
		local out = i >= 12
		local flag = (i == 10 and "you") or (i == 7 and "target") or nil
		rows[i] = demo_row("s" .. i, "Player " .. i, (not out) and i or nil, out and 0 or (4 - i % 3), (not out) and (5200000 - i * 310000) or nil,
			(not out) and (i % 3) or nil, out and "eliminated" or (i <= 3 and "done" or "playing"), flag)
	end
	return { cutAfter = 8, alive = 11, total = 16, rows = rows }
end
local DEMO_STANDINGS = {
	-- eight players mid PvP blind: you are the 5th, just under the danger line; one player reconnecting, one out, two scores hidden
	standings8 = { cutAfter = 4, alive = 7, total = 8, rows = {
		demo_row("a", "Rook", 1, 3, 4820000, 1, "done"), demo_row("b", "Moth", 2, 4, 3905000, 0, "done"),
		demo_row("f", "Wren", 3, 2, 3402000, 1, "playing"), demo_row("c", "Lynx", 4, 2, 3114000, 1, "playing", "target"),
		demo_row("m", "Kai", 5, 3, 2480000, 2, "playing", "you"), demo_row("d", "Sixteen Chars Ok", 6, 1, 1730000, 2, "playing"),
		demo_row("e", "Newt", 7, 2, nil, nil, "reconnecting"), demo_row("g", "Orca", nil, 0, nil, nil, "eliminated") } },
	-- five of eight left: three rows greyed at the bottom, the line under the third
	royale_header = { cutAfter = 3, alive = 5, total = 8, rows = {
		demo_row("a", "Rook", 1, 3, 4820000, 1, "done"), demo_row("b", "Moth", 2, 4, 3905000, 0, "done"),
		demo_row("c", "Lynx", 3, 2, 3114000, 1, "playing", "target"), demo_row("m", "Kai", 4, 3, 2480000, 2, "playing", "you"),
		demo_row("f", "Wren", 5, 1, 1730000, 2, "playing"), demo_row("d", "Kite", nil, 0, nil, nil, "eliminated"),
		demo_row("e", "Newt", nil, 0, nil, nil, "eliminated"), demo_row("g", "Orca", nil, 0, nil, nil, "eliminated") } },
	standings16 = demo_sixteen(),
	-- between PvP blinds: what the server sends then (no points, a full hand count), so no score and hands columns
	standings_rest = { cutAfter = 2, alive = 4, total = 5, rows = {
		demo_row("a", "Rook", 1, 4, 0, 5, "playing"), demo_row("c", "Lynx", 2, 3, 0, 5, "playing", "target"), demo_row("m", "Kai", 3, 3, 0, 5, "playing", "you"),
		demo_row("d", "Sixteen Chars Ok", 4, 1, 0, 4, "reconnecting"), demo_row("g", "Orca", nil, 0, nil, nil, "eliminated") } },
}
local DEMO_TARGET = { standings8 = "c", royale_header = "c", standings16 = "s7", standings_rest = "c" }
function M.show_standings_demo(kind, collapsed)
	local board = DEMO_STANDINGS[kind]
	if not board then return false end
	local roster = {}
	for _, r in ipairs(board.rows) do if not r.you then roster[r.playerId] = { id = r.playerId, name = r.name, lives = r.lives, out = r.status == "eliminated" } end end
	local match = { mode = "royale", roster = roster, target = DEMO_TARGET[kind], target_safe = false, standings = board }
	standings_collapsed = collapsed == true
	M.hud_data.match = match -- what the HIDE / SHOW press redraws from
	M.sync_standings(match)
	return true
end

-- The Lobby Info overlay (BMP lobby_info_overlay.lua): "Lobby Info" over the black player grid; hovering a card shows the player's
-- name, lives, skips and best PvP score (match_hud.info_rows) with a Player badge. `players` = { { name, lives, skips, best_text }, ... }.
function M.show_lobby_info(players)
	pcall(function()
		local mh = match_hud()
		local Menus = menus()
		local entries = {}
		for i, p in ipairs(players or {}) do
			local pop = Menus.info_popup(mh, p)
			entries[i] = { name = pop.name, present = true, popup = pop, joker = p.joker }
		end
		local area = grid_area(entries)
		open_overlay("lobbyinfo", "exit_overlay_menu", create_UIBox_generic_options({
			contents = Menus.lobby_info_content(kit(), { area = area, card = { w = G.CARD_W or 2.4, h = G.CARD_H or 3.2 } }) }))
	end)
end

-- ---------------------------------------------------------------------------------------------------
-- PvP timer row (the speed clock of each side, BMP 1.0.6): a plate inside the PvP HUD, under the score line. Render-only: the
-- controller (hooks/match.lua pvp_tick) hands it the per-side pushes and the link clock; the server decides every expiry.
-- ---------------------------------------------------------------------------------------------------
-- What the row says. `mine` / `theirs` = the last pushed { running } of each side (nil = none pushed), `*_ms` the time left at the
-- link clock now. nil (no row) unless a clock is RUNNING. kind "run", "warn" (our clock running in its last 30 s) or "dim" (ours
-- stopped while theirs runs). Pure.   -> { text = "PvP timer  You 1:10  Rival 0:58", kind = "run" }
function M.pvp_clock_row(mine, mine_ms, theirs, theirs_ms, opp_name)
	local mine_run = type(mine) == "table" and mine.running == true
	local theirs_run = type(theirs) == "table" and theirs.running == true
	-- CLASS: the timer box kept the last ms a row had carried (hud_data.timer_ms) whenever no row was built, so a stopped, paused or
	-- idle clock of ours showed a stale copy of the server's number until the opponent's clock ran and a row came back. Our own clock
	-- is always a row, in every state (idle, paused, stopped, running): the box shows the server's value (BMP's box always shows its own
	-- PVP.GAME.timer, ui/game/timer.lua:83-88).
	if not (mine_run or theirs_run) then
		if type(mine) == "table" then
			return { text = "PvP timer  You " .. M.ante_mmss(mine_ms), kind = "dim", ms = tonumber(mine_ms), running = false, theirs_running = false }
		end
		return nil
	end
	local parts = {}
	if type(mine) == "table" then parts[#parts + 1] = "You " .. M.ante_mmss(mine_ms) end
	if type(theirs) == "table" then
		local name = tostring(opp_name or "Rival"):sub(1, 12):gsub("%s+$", "")
		parts[#parts + 1] = name .. " " .. M.ante_mmss(theirs_ms)
	end
	local kind = "run"
	if type(mine) == "table" then
		if not mine_run then kind = "dim"
		elseif (tonumber(mine_ms) or 0) <= M.ANTE_WARN_MS then kind = "warn" end
	end
	local ms = type(mine) == "table" and tonumber(mine_ms) or nil
	return { text = "PvP timer  " .. table.concat(parts, "  "), kind = kind, ms = ms, running = mine_run, theirs_running = theirs_run }
end

-- The opponent's own PvP clock, shown in the TIMER box's hover popup. `theirs` = the last pushed clock
-- of the opponent (nil = none pushed -> nil, the hover shows "-"), `theirs_ms` the time left at the link clock now. Shown running, paused
-- or at rest alike: the server's push says whether it moves. Pure.   -> { ms = 58000, text = "0:58", running = true }
function M.opp_clock_row(theirs, theirs_ms)
	if type(theirs) ~= "table" or tonumber(theirs_ms) == nil then return nil end
	return { ms = tonumber(theirs_ms), text = M.ante_mmss(theirs_ms), running = theirs.running == true }
end

-- Show / update the opponent's clock line (nil clears it). The timer box reads it from the hud_data.
function M.set_opp_clock_row(r)
	M.hud_data.opp_clock = type(r) == "table" and r or nil
end

-- Juice the TIMER box's number (BMP restore_timer / consume_timer: timer_UI_count's object:juice_up()). Ours is vanilla's round_UI_count
-- DynaText, retargeted to show the timer (hooks/match_hud.lua). `style` = lib/present.lua CLOCK_JUICE. No HUD = nothing to juice.
function M.juice_timer(style)
	local node = G and G.HUD and G.HUD:get_UIE_by_ID("round_UI_count")
	local obj = node and node.config and node.config.object
	if obj and obj.juice_up then obj:juice_up(style and style.scale) end
end

-- Show / update the PvP clock (nil clears it). The timer box reads it from the hud_data.
function M.set_pvp_clock_row(r)
	if type(r) ~= "table" then M.hud_data.pvp_row = nil; return end
	M.hud_data.pvp_row = r
	if r.ms ~= nil then M.hud_data.timer_ms = r.ms end
end

-- ---------------------------------------------------------------------------------------------------
-- Cancel match (agreement of both players, server side in Match.proposeCancel). The Options menu gains CANCEL MATCH under Main
-- Menu; our proposal shows a waiting plate (WITHDRAW), the opponent's a prompt (ACCEPT / DECLINE). Both are our "cancel" overlay,
-- whose back button is the safe answer (WITHDRAW / DECLINE), so Esc and the controller B button take it.
-- ---------------------------------------------------------------------------------------------------
-- Insert `node` into the contents list right after the entry holding the button named `button_name`. Pure tree edit; true when done.
local function holds_button(n, button_name)
	if type(n) ~= "table" then return false end
	if type(n.config) == "table" and n.config.button == button_name then return true end
	if type(n.nodes) == "table" then
		for i = 1, #n.nodes do if holds_button(n.nodes[i], button_name) then return true end end -- index loop: the native lists can hold nil gaps
	end
	return false
end

-- The button may sit under wrapper nodes (UIBox_button's R > C, a mod's own wrap): the node goes into the DEEPEST list that holds
-- several entries and has the button somewhere inside one of them, right after that entry.
function M.insert_after_button(nodes, button_name, node)
	if type(nodes) ~= "table" then return false end
	local top = table.maxn(nodes) -- native lists can hold nil gaps: # and ipairs stop early
	for i = 1, top do
		local n = nodes[i]
		if n ~= nil and holds_button(n, button_name) then
			if type(n.nodes) == "table" and M.insert_after_button(n.nodes, button_name, node) then return true end
			local present = 0
			for j = 1, top do if nodes[j] ~= nil then present = present + 1 end end
			if present >= 2 then
				for j = top, i + 1, -1 do nodes[j + 1] = nodes[j] end -- shift by hand (table.insert misbehaves with holes)
				nodes[i + 1] = node
				return true
			end
			return false
		end
	end
	return false
end

-- Called from the create_UIBox_options wrap with the definition the native builder returned (ROOT).
function M.add_cancel_button(def)
	if type(def) ~= "table" then return false end
	local node = UIBox_button({ label = { "Cancel Match" }, button = "slatro_cancel_match", colour = G.C.ORANGE, minw = 5 })
	return M.insert_after_button({ def }, "go_to_menu", node)
end

M.CANCEL_PROMPT_LINE = " wants to cancel the match. It will not count."

M.NEW_SEED_PROMPT_LINE = " wants a NEW SEED. Both of you restart on a fresh seed."

-- kind = "newSeed" asks the same question about a restart; anything else is the cancel. Same overlay, other words.
function M.show_cancel_waiting(kind)
	pcall(function()
		local mn = menus()
		local k = kit()
		local seed = kind == "newSeed"
		open_overlay("cancel", "slatro_cancel_withdraw", create_UIBox_generic_options({ back_func = "slatro_cancel_withdraw",
			back_label = "WITHDRAW", contents = {
				mn.row(k, { mn.text(k, seed and "NEW SEED" or "CANCEL MATCH", 0.8, G.C.ORANGE) }, 0.06),
				mn.row(k, { mn.text(k, "Waiting for opponent...", mn.SIZES.heading) }, 0.04),
				mn.row(k, { mn.text(k, seed and "The game restarts if they accept." or "The match is cancelled if they accept.", mn.SIZES.small, G.C.UI.TEXT_INACTIVE) }, 0.04),
			} }))
	end)
end

function M.show_cancel_prompt(opp_name, kind)
	pcall(function()
		local mn = menus()
		local k = kit()
		local seed = kind == "newSeed"
		local rows = { mn.row(k, { mn.text(k, seed and "NEW SEED?" or "CANCEL MATCH?", 0.8, G.C.ORANGE) }, 0.06) }
		for _, l in ipairs(mn.wrap_words(tostring(opp_name or "Opponent") .. (seed and M.NEW_SEED_PROMPT_LINE or M.CANCEL_PROMPT_LINE), 40)) do
			rows[#rows + 1] = mn.row(k, { mn.text(k, l, mn.SIZES.heading) }, 0.03)
		end
		rows[#rows + 1] = mn.panel(k, { mn.row(k, { mn.button(k, { label = { "ACCEPT" }, button = "slatro_cancel_accept", colour = G.C.GREEN }) }, 0.05) }, { minw = 5.4 })
		open_overlay("cancel", "slatro_cancel_decline", create_UIBox_generic_options({ back_func = "slatro_cancel_decline",
			back_label = "DECLINE", contents = rows }))
	end)
end

function M.hide_cancel()
	if M.overlay_is("cancel") then pcall(G.FUNCS.exit_overlay_menu) end
end

-- ---------------------------------------------------------------------------------------------------
-- Forfeit (the explicit way to concede a live match). BMP 1.0.6 has no such dialog: a mid-match leave is a silent forfeit there
-- (pvp_api/lobby_bridge.lua PLAYER_LEFT) and its only confirm (ui/game/confirmation.lua) guards leaving a lobby. Ours asks first,
-- both from the Options menu's FORFEIT and from Main Menu while a match is live; the controller (hooks/match.lua) sends the action.
-- ---------------------------------------------------------------------------------------------------
-- Called from the create_UIBox_options wrap: FORFEIT under CANCEL MATCH (under Main Menu when no cancel button is there).
function M.add_forfeit_button(def)
	if type(def) ~= "table" then return false end
	local node = UIBox_button({ label = { "Forfeit" }, button = "slatro_forfeit", colour = G.C.RED, minw = 5 })
	return M.insert_after_button({ def }, "slatro_cancel_match", node) or M.insert_after_button({ def }, "go_to_menu", node)
end

M.FORFEIT_LINE = "You lose the match and your opponent wins it."

function M.show_forfeit_confirm()
	pcall(function()
		local mn = menus()
		local k = kit()
		local rows = { mn.row(k, { mn.text(k, "FORFEIT MATCH?", 0.8, G.C.RED) }, 0.06) }
		for _, l in ipairs(mn.wrap_words(M.FORFEIT_LINE, 40)) do
			rows[#rows + 1] = mn.row(k, { mn.text(k, l, mn.SIZES.heading) }, 0.03)
		end
		rows[#rows + 1] = mn.panel(k, { mn.row(k, { mn.button(k, { label = { "FORFEIT" }, button = "slatro_forfeit_yes", colour = G.C.RED }) }, 0.05) }, { minw = 5.4 })
		open_overlay("forfeit", "slatro_forfeit_no", create_UIBox_generic_options({ back_func = "slatro_forfeit_no",
			back_label = "BACK", contents = rows }))
	end)
end

function M.hide_forfeit()
	if M.overlay_is("forfeit") then pcall(G.FUNCS.exit_overlay_menu) end
end

-- ---------------------------------------------------------------------------------------------------
-- TIMER box (BMP 1.0.6 ui/game/timer.lua: the "Timer" box in the HUD IS the start/pause button, mp_timer_button). A press starts the
-- OPPONENT's clock (timerOpponent) or pauses it (pauseTimer); the server decides whether either is allowed and a refusal comes back as
-- an error reply (shown as a toast by the controller). The box itself is drawn by lib/hooks/match_hud.lua from M.hud_data. Start or pause,
-- and the box's look, are the view's own actions.canTimerOpponent / canPauseOpponentTimer / opponentTimerRunning (messages.timer_action,
-- lib/ui/match_hud.lua derive): this module keeps no button state.
-- ---------------------------------------------------------------------------------------------------

-- ---------------------------------------------------------------------------------------------------
-- Ante timer (BMP 1.0.6 ante timer): the Timer box shows it until the PvP blind STARTS, its select screen included. The server stops
-- the ante clock where the PvP blind starts, so the row is nil in a started PvP blind (the PvP clock owns the box there). Render-only: the controller (hooks/match.lua
-- ante_tick) hands over the last `anteClock` push and the link clock.
-- ---------------------------------------------------------------------------------------------------
M.ANTE_WARN_MS = 30000        -- the last 30 s of a running timer use the warning colour (BMP 1.0.6 ui/game/timer.lua: G.C.IMPORTANT)

-- "m:ss", rounded UP like the game's own clocks (0:00 only when nothing is left). Pure.
function M.ante_mmss(ms)
	local s = math.max(0, math.ceil((tonumber(ms) or 0) / 1000 - 1e-9))
	return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

-- What the row says for the last pushed local ante clock `c` ({ running, stoppedBy }), `remaining_ms` left at the link clock now,
-- `age_s` link-clock seconds since the push was received, and whether the view's PvP blind has started (messages.pvp_started). Returns nil (no row) or
-- { text, kind, ms, running } with kind "run" (running), "warn" (running, last 30 s) or "dim" (stopped, time frozen). Pure.
--   running                 -> "Ante timer 2:07"
--   stopped "paused"        -> "Ante timer 2:07 (paused)"   (any unknown reason reads as paused: the time is frozen)
--   stopped "expired"       -> "Ante timer 0:00 (expired)" until a restart push replaces it
--   stopped "pvp"/"matchEnd" -> the frozen value; any state in a started PvP blind -> the frozen value (a PvP row, when there is one, wins the box)
function M.ante_row(c, remaining_ms, age_s, in_pvp_blind)
	if type(c) ~= "table" then return nil end
	local left = M.ante_mmss(remaining_ms)
	-- CLASS: inside a started PvP blind the ante row said "hide" while the PvP row only exists once a PvP clock is pushed, so the box had
	-- no number source between the two and read "-". The ante clock never runs in a PvP blind: it is the box's frozen fallback there.
	if in_pvp_blind then
		if c.stoppedBy == "expired" then return { text = "Ante timer 0:00 (expired)", kind = "dim", ms = 0, running = false } end
		return { text = "Ante timer " .. left, kind = "dim", ms = tonumber(remaining_ms), running = false }
	end
	if c.running then
		return { text = "Ante timer " .. left, kind = ((tonumber(remaining_ms) or 0) <= M.ANTE_WARN_MS) and "warn" or "run",
			ms = tonumber(remaining_ms), running = true }
	end
	local why = c.stoppedBy
	-- CLASS: a row that said "hide" in some clock states (stopped for the PvP blind, match over, expired 10 s ago) was also the box's only
	-- number source, so the TIMER box read "-" there. The row is now only the box's input (the text plate is gone, x106 M2): our own clock
	-- is a row in every stopped state, frozen at the server's value (BMP's box always shows its own PVP.GAME.timer, ui/game/timer.lua:83-88).
	if why == "idle" or why == "pvp" or why == "matchEnd" then return { text = "Ante timer " .. left, kind = "dim", ms = tonumber(remaining_ms), running = false } end
	if why == "expired" then return { text = "Ante timer 0:00 (expired)", kind = "dim", ms = 0, running = false } end
	return { text = "Ante timer " .. left .. " (paused)", kind = "dim", ms = tonumber(remaining_ms), running = false }
end

function M.hide_ante()
	M.hud_data.ante_row = nil
end

-- The controller hands the row every check_messages; nil clears it. The timer box reads it from the hud_data (nothing is built here).
function M.set_ante_row(row)
	if type(row) ~= "table" then return M.hide_ante() end
	M.hud_data.ante_row = row
	if row.ms ~= nil then M.hud_data.timer_ms = row.ms end
end

-- ---------------------------------------------------------------------------------------------------
-- Opponent-away MODAL: BMP's "Opponent disconnected, waiting for reconnection..." overlay with a live "Ns remaining" line and no back
-- button (action_handlers.lua:152-168 -> node_builders.lua:45), then its "Opponent reconnected!" overlay (:170-175, node_builders.lua:96,
-- with BACK). Neither makes a sound. Unlike BMP's they do NOT pause the game: the server keeps charging my own clock while the opponent is
-- away, so the countdown modal has a BACK (and Esc, through the overlay registry) that just closes it and play goes on.
-- One renderer at a time: a modal never replaces another overlay of ours (draft, choose-first, cancel, forfeit, in-match, notice) or a vanilla
-- one; the countdown state lives in the controller (W.away) and is untouched.
-- The controller hands over the countdown text each check_messages from the link clock (graceEndsAt, counted down); this renders only what it is handed.
-- ---------------------------------------------------------------------------------------------------
M.away_state = { display = "" }

local function away_kind_up()
	return M.overlay_is("away") or M.overlay_is("away_back") or M.overlay_is("away_over")
end

local function other_overlay_up()
	if away_kind_up() then return false end
	return M.overlay_is() or G.OVERLAY_MENU ~= nil
end

local function away_modal(kind, back, lines, with_countdown)
	if other_overlay_up() then return end
	pcall(function()
		local k = kit()
		local countdown
		if with_countdown and k.dyna then
			countdown = { n = G.UIT.O, config = { object = k.dyna({ string = { { ref_table = M.away_state, ref_value = "display" } },
				colours = { G.C.UI.TEXT_LIGHT }, shadow = true, silent = true, scale = match_hud().MODAL.count_scale, pop_in = 0 }) } }
		end
		open_overlay(kind, back, create_UIBox_generic_options({ back_func = back,
			contents = match_hud().modal_contents(k, lines, countdown) }))
	end)
end

function M.show_away(display)
	M.away_state.display = tostring(display or "")
	if M.overlay_is("away") then return end
	away_modal("away", "slatro_away_wait", W.messages_of().AWAY_LINES, true)
end

function M.set_away_text(display) M.away_state.display = tostring(display or "") end

function M.show_away_back()
	away_modal("away_back", "exit_overlay_menu", W.messages_of().BACK_LINES, false)
end

-- The opponentWaitOver offer: the wait ran out in a pair in play, so the server asks instead of forfeiting. Same BMP modal body as the
-- countdown one (it replaces it in place), with CLAIM WIN (claimWin, hooks/match_actions.lua) and KEEP WAITING as its BACK (and Esc):
-- keeping waiting needs no message, the server never forfeits until claimWin, so it only closes the modal.
-- Returns false when another overlay holds the screen: the caller keeps the offer pending and away_tick asks again once it closes.
function M.show_away_wait_over()
	if M.overlay_is("away_over") then return true end
	if other_overlay_up() then return false end
	pcall(function()
		local mn = menus()
		local k = kit()
		local rows = match_hud().modal_contents(k, W.messages_of().WAIT_OVER_LINES, nil)
		-- INTO the body's one column, under its lines: a row beside that column is laid from the top again and lands on the title
		--   CLASS: a row and a column as siblings (the button covered the title and nobody could find it).
		local body = rows[1].nodes
		body[#body + 1] = mn.panel(k, { mn.row(k, { mn.button(k, { label = { "CLAIM WIN" }, button = "slatro_claim_win", colour = G.C.RED }) }, 0.05) }, { minw = 5.4 })
		open_overlay("away_over", "slatro_away_wait", create_UIBox_generic_options({ back_func = "slatro_away_wait",
			back_label = "KEEP WAITING", contents = rows }))
	end)
	return true
end

-- The lasting CLAIM WIN entry point while the win stands offered: a small plate with the button, left up after KEEP WAITING closed the
-- modal. Same build as the status plate; it renders only, the press is slatro_claim_win. Idempotent; away_clear takes it down.
-- It is only ever built with NO overlay up: the offer's own modal carries CLAIM WIN itself and the plate would cover its
-- title, and a box built while a menu pauses the game cannot be reached with a controller (created_on_pause, controller.lua). The caller (match_clock away_tick) asks every tick while the
-- offer stands, so it appears as soon as the last overlay closes, whichever way that was.
--   CLASS: two entry points for one action drawn at once (the plate covered the modal's title).
function M.show_claim_plate()
	if M.claim_plate then return end
	if not match_hud().claim_plate_visible(G.OVERLAY_MENU ~= nil) then return end
	pcall(function()
		local mn = menus()
		local k = kit()
		M.claim_plate = UIBox({
			definition = { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {
				{ n = G.UIT.R, config = { align = "cm", padding = 0.08, r = 0.1, colour = G.C.L_BLACK, emboss = 0.05 }, nodes = {
					mn.button(k, { label = { "CLAIM WIN" }, button = "slatro_claim_win", colour = G.C.RED }),
				} },
			} },
			-- just under the joker row, and an ALERT: plain UI boxes are drawn before the cards, so the jokers covered it at the top
			config = { align = "tm", offset = { x = 0, y = 3.55 }, major = G.ROOM_ATTACH, instance_type = "ALERT" },
		})
	end)
end

function M.hide_claim_plate()
	if M.claim_plate then pcall(function() M.claim_plate:remove() end); M.claim_plate = nil end
end

-- Closes whichever of the away modals is on screen (a result or a cancel took the screen first: nothing of ours to close).
function M.hide_away()
	M.away_state.display = ""
	if away_kind_up() then pcall(G.FUNCS.exit_overlay_menu) end
end

-- ---------------------------------------------------------------------------------------------------
-- Status plate (M1): a small plate with one line the controller hands it, e.g. the dead player's "Waiting for <opponent> to
-- finish <blind>" while a pendingDeath is open. Idempotent; renders only its text.
-- ---------------------------------------------------------------------------------------------------
M.status_plate_state = { line = "" }

function M.show_status_plate(line)
	M.status_plate_state.line = tostring(line or "")
	if M.status_plate then return end
	pcall(function()
		M.status_plate = UIBox({
			definition = { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {
				{ n = G.UIT.R, config = { align = "cm", padding = 0.12, r = 0.1, colour = G.C.L_BLACK, emboss = 0.05 }, nodes = {
					{ n = G.UIT.R, config = { align = "cm", padding = 0.1, r = 0.1, colour = G.C.BLACK }, nodes = {
						bound(M.status_plate_state, "line", 0.4, G.C.ORANGE),
					} },
				} },
			} },
			config = { align = "tm", offset = { x = 0, y = 0.9 }, major = G.ROOM_ATTACH },
		})
	end)
end

function M.hide_status_plate()
	M.status_plate_state.line = ""
	if M.status_plate then pcall(function() M.status_plate:remove() end); M.status_plate = nil end
end

-- ---------------------------------------------------------------------------------------------------
-- IN_MATCH (C4): a create/join was refused because the player is still seated in a PLAYING match. Plain English plus a LEAVE OLD
-- MATCH button: it sends leaveMatch (concedes) and, on the accept, repeats the press that was refused. BACK only closes.
-- ---------------------------------------------------------------------------------------------------
M.in_match_retry = nil

function M.show_in_match(text, retry)
	M.in_match_retry = retry
	pcall(function()
		local mn = menus()
		local k = kit()
		local rows = { mn.row(k, { mn.text(k, "YOU ARE IN A MATCH", 0.8, G.C.ORANGE) }, 0.06) }
		for _, l in ipairs(mn.wrap_words(tostring(text or ""), 40)) do
			rows[#rows + 1] = mn.row(k, { mn.text(k, l, mn.SIZES.heading) }, 0.03)
		end
		rows[#rows + 1] = mn.panel(k, { mn.row(k, { mn.button(k, { label = { "LEAVE OLD MATCH" }, button = "slatro_leave_old_match", colour = G.C.RED }) }, 0.05) }, { minw = 5.4 })
		open_overlay("inmatch", "slatro_inmatch_back", create_UIBox_generic_options({ back_func = "slatro_inmatch_back",
			back_label = "BACK", contents = rows }))
	end)
end

function M.hide_in_match()
	M.in_match_retry = nil
	if M.overlay_is("inmatch") then pcall(G.FUNCS.exit_overlay_menu) end
end

-- ---------------------------------------------------------------------------------------------------
-- The Reconnecting screen after a relaunch (lib/resume.lua hands over the words): the same full-screen freeze a dropped line shows.
-- button = { label, func } or nil. Idempotent; renders only what it is handed.
-- ---------------------------------------------------------------------------------------------------
local reconnect_screen
function M.show_reconnect(text, sub, button)
	reconnect_screen = reconnect_screen or W.load_lib("lib/ui/freeze_screen.lua").new()
	reconnect_screen.show({ text = tostring(text or ""), sub = sub, button = button })
end

function M.hide_reconnect()
	if reconnect_screen then reconnect_screen.hide() end
end

-- Open the overlay again on the PRACTICE tab (the solo button's label changed: RESUME RUN -> SOLO RUN after a NO_RUN).
function M.reopen_play(ctrl)
	if not M.overlay_is("menu") then return end
	open_menu_on("PRACTICE")
end

end
