-- Draws the run-end screens (win, game over) from the server's data using the game's own game-over code.
-- Which screen to show is decided in lib/render/blind_core.lua.
--
-- Technical notes:
-- The decision is route_end in lib/render/blind_core.lua (pure); this file opens the screen and shows the numbers of the server's
-- RunSummaryView through vanilla's own game-over code.
-- Native G.* is only drawn into here. The game's end_round reached GAME_OVER through the forced inputs (F.end_native_blind in
-- lib/hooks/match.lua), and its Game:update_game_over would then open the overlay from the game's OWN round_scores. This module answers that
-- site instead: the stats shown are the server's RunSummaryView, written once per view taken in into the tables vanilla's
-- create_UIBox_game_over reads, and then vanilla's OWN Game:update_game_over runs (run.game_over_* in lovely/run.toml turn off its
-- remove_save and its career / deck-loss writes at the source).
-- Owned while Screen areas.phase_screen_area(S.VIEW) == "run_end" and the run is online (RUN_WON / RUN_LOST). screen_areas.lua lists
-- update_game_over for run_end at those phases (and for roundend only at a decided match in any other phase), so exactly one module answers
-- the site.
--   update_game_over  solo loss: vanilla's own update_game_over from runSummary (remove_save, career writes and lose stats turned off by
--                     lovely); a decided match: no overlay here (the matchResult push opens lib/ui/end_screen.lua through match.lua),
--                     STATE_COMPLETE only.
-- The win CHOICE is a SHOP-phase view (canContinueEndless), not run_end, and RUN_WON exists only after endRun (the win screen has long been
-- raised by then), so win_game / exit_overlay_menu / notify_then_setup_run stay legacy add-ons in lib/hooks/run.lua.
-- Money is the player's (lib/player.lua), never written here.
-- F.render_scene.run_end is the reconnect scene (F.relink): the game-over overlay from the view alone. Any other run-end view keeps the
-- "run is already over" popup the relink always showed.

local S, F, ctx = ...
local log = ctx.log
local Core = ctx.load_lib("lib/render/blind_core.lua")
local ScreenAreas = ctx.load_lib("lib/render/screen_areas.lua")

local M = { core = Core, stats = { takes_update = 0, overlays = 0, completes = 0 } }

local taken = { taken = false } -- Core.take state: the one log line + the one apply_server_writes per take of the screen
local opened = nil              -- the view the game-over overlay was opened for: ONE overlay per taken in view

-- Is the run-end phase this module's, for `view`? Server-vs-server (the view's phase + the online flag).
local function owned(view)
	return S.ONLINE == true and ScreenAreas.phase_screen_area(view) == "run_end"
end
M.owned = owned

local function route_of(view) return Core.route_end(view, S.MATCH ~= nil) end

-- ---- the stats the overlay shows (the server's summary into the tables create_UIBox_round_scores_row reads) -----------------
local function write_summary(summary)
	local g = G and G.GAME
	if not (g and type(summary) == "table") then return end
	g.round_scores = g.round_scores or {}
	local function put(key, value)
		if type(value) ~= "number" then return end
		g.round_scores[key] = g.round_scores[key] or { label = key, amt = 0 }
		g.round_scores[key].amt = value
	end
	put("hand", summary.bestHandScore)
	put("cards_played", summary.cardsPlayed)
	put("cards_discarded", summary.cardsDiscarded)
	put("cards_purchased", summary.cardsPurchased)
	put("times_rerolled", summary.timesRerolled)
	if type(summary.ante) == "number" then g.round_resets.ante = summary.ante end
	if type(summary.round) == "number" then g.round = summary.round end
	local name = summary.mostPlayedHand
	if type(name) == "string" and type(summary.mostPlayedHandCount) == "number" then
		name = Core.HAND_NAMES[name] or name
		g.hand_usage = { [name] = { count = summary.mostPlayedHandCount, order = name } }
	else
		g.hand_usage = {} -- no hand played: vanilla's "None (0)" from the server's word, never native's tally
	end
end
M.write_summary = write_summary

-- The overlay is VANILLA's own Game:update_game_over, run by the add-on below through native_run: the two sounds, the overlay, the room
-- jiggle and the quip event are vanilla's calls in vanilla's order. What it persists or decides (remove_save, the career / deck-loss /
-- joker-loss writes) is switched off at its source by lovely/run.toml (run.game_over_*), keyed on the session being online. The server's
-- summary is written first, into the tables create_UIBox_game_over reads.
local function open_game_over(view, route, native_run, game, dt)
	if opened == view then return false end
	opened = view
	write_summary(route.summary)
	native_run(game, dt)
	M.stats.overlays = M.stats.overlays + 1
	return true
end

-- One take of the run-end phase: the one log line and the one apply_server_writes per take.
local function on_take(view, route)
	M.stats.takes_update = M.stats.takes_update + 1
	F.logln("[RENDER] phase owned: run_end (" .. tostring(route and route.reason) .. ", view phase " .. tostring(view.phase) .. ")")
	pcall(F.apply_server_writes, view)
end

-- ---- install ------------------------------------------------------------------------------------------------------------
function M.install()
	if M.did then return end
	M.did = true
	ctx.on_leave(function() taken = { taken = false }; opened = nil end)

	-- The reconnect scene (F.relink -> scenes.run_end): a run that ended while the client was away. Only the solo loss has a screen
	-- of ours; every other run-end view says so out loud (the popup the relink showed before this scene existed), never silently.
	F.render_scene = F.render_scene or {}
	F.render_scene.run_end = function(view, relink_info)
		local route = route_of(view)
		if not route then return end
		local nxt, now = Core.take(taken, true)
		taken = nxt
		if now then on_take(view, route) end
		if route.overlay == "game_over" and G and G.GAME and rawget(_G, "create_UIBox_game_over") then
			-- the GAME_OVER label first (the state roundend puts a lost run in), then the one overlay
			local st = G.STATES and G.STATES.GAME_OVER
			if st then G.STATE, G.STATE_COMPLETE = st, false end
			-- the per-frame update_game_over add-on below opens vanilla's overlay for this view
		else
			local say = (relink_info and relink_info.say) or "THE RUN IS ALREADY OVER ON THE SERVER"
			F.logln("[RELINK] run_end scene: no screen for overlay " .. tostring(route.overlay) .. "; " .. say)
			pcall(F.popup, say, G and G.C and G.C.RED or nil)
			return "block"
		end
	end

	if not (BB and BB.round_add_on) then return end

	BB.round_add_on("update_game_over", function(native_run, game, dt)
		if S.UI_MOD and S.UI_MOD.match_end_native and S.UI_MOD.match_end_native("game_over") then return BB.PASS end -- a decided match's screen is native's (roundend.lua)
		local view = S.VIEW
		local own = owned(view)
		local nxt, now = Core.take(taken, own)
		taken = nxt
		if not own then return BB.PASS end
		local route = route_of(view)
		if not route then return BB.PASS end
		if now then on_take(view, route) end
		if G.STATE_COMPLETE then return nil end
		if route.overlay == "game_over" then
			if not open_game_over(view, route, native_run, game, dt) then return nil end
		end
		-- match / win / none: nothing of vanilla's is built (the match screen is the push's); the screen is complete either way
		G.STATE_COMPLETE = true
		M.stats.completes = M.stats.completes + 1
		return nil
	end)
end

return M
