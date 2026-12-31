-- Blind-select screen, calculation half: decides what the blind screen should show from the server's data.
-- Pure. lib/render/blind_select.lua reads the world, calls this, and draws the result.

local M = {}

-- The server names a hand by its HandType enum; native keys G.GAME.hands (and orbital_choices) by the display name.
local HAND_NAMES = {
	HIGH_CARD = "High Card", PAIR = "Pair", TWO_PAIR = "Two Pair", THREE_OF_A_KIND = "Three of a Kind", STRAIGHT = "Straight",
	FLUSH = "Flush", FULL_HOUSE = "Full House", FOUR_OF_A_KIND = "Four of a Kind", STRAIGHT_FLUSH = "Straight Flush",
	FIVE_OF_A_KIND = "Five of a Kind", FLUSH_HOUSE = "Flush House", FLUSH_FIVE = "Flush Five",
}
M.HAND_NAMES = HAND_NAMES

-- messages BlindRow.state -> native blind_states value. The row on deck (CURRENT at BLIND_SELECT) is native's "Select".
local STATES = { SKIPPED = "Skipped", DEFEATED = "Defeated", CURRENT = "Select", UPCOMING = "Upcoming" }
M.STATES = STATES

local KINDS = { "Small", "Big", "Boss" }
M.KINDS = KINDS

local function norm_kind(s)
	if type(s) ~= "string" or s == "" then return nil end
	local k = s:sub(1, 1):upper() .. s:sub(2):lower()
	if k == "Small" or k == "Big" or k == "Boss" then return k end
	return nil
end

-- The native hand name an Orbital offer shows: the server's word, nil when it has not filled one.
function M.orbital_name(orbital_hand)
	if type(orbital_hand) ~= "string" then return nil end
	return HAND_NAMES[orbital_hand]
end

-- select_screen(view) -> nil | { ante, on_deck, panels = { Small, Big, Boss }, reroll = { can } }
-- Each panel: { kind, requirement, state, on_deck, reward, tagKey, orbitalHand (native name), bossKey, pvp, textHand (native name), reference (the pvp row only) }. Built only from the view's
-- blindSelect (server truth); nothing here ever reads a native table.
function M.select_screen(view)
	local bs = type(view) == "table" and view.blindSelect
	if type(bs) ~= "table" then return nil end
	local rows = { Small = bs.small, Big = bs.big, Boss = bs.boss }
	local on_deck = norm_kind(bs.onDeck) or norm_kind(view.onDeck)
	if on_deck == nil then
		for _, k in ipairs(KINDS) do
			local r = rows[k]
			if type(r) == "table" and r.state == "CURRENT" then on_deck = k; break end
		end
	end
	local panels = {}
	for _, k in ipairs(KINDS) do
		local r = rows[k]
		if type(r) == "table" then
			local p = { kind = k, requirement = r.requirement, state = STATES[r.state] or "Upcoming", on_deck = (k == on_deck) }
			if STATES[r.state] == nil then p.unknown_state = tostring(r.state) end -- shown Upcoming; the shell logs it
			p.reward = type(r.reward) == "number" and r.reward or nil -- the dollars the blind pays (the "$$$+" row; 0 = no row): the server's RunRound.rowReward
			if k == "Boss" then
				p.pvp = r.pvp == true
				p.textHand = M.orbital_name(r.textHand) -- the hand the boss description names as its argument 1 (native name), nil when the row carries none
				p.bossKey = r.bossKey or (r.pvp and "bl_bbr_nemesis") or nil
				if p.pvp then p.reference = r.reference end -- the PvP row's own goal number (its requirement stays 0): the raw wire value, read with messages.score
			else
				p.tagKey = r.tagKey
				p.orbitalHand = M.orbital_name(r.orbitalHand)
			end
			panels[k] = p
		end
	end
	local a = type(view.actions) == "table" and view.actions or {}
	return { ante = view.ante, on_deck = on_deck, panels = panels, reroll = { can = a.canRerollBoss == true } }
end

-- the round_resets tables a animation steps writes (the render target): ante, blind_tags, blind_choices.Boss, blind_states, blind_on_deck
function M.resets_of(animation_steps)
	if type(animation_steps) ~= "table" then return nil end
	local r = { ante = animation_steps.ante, blind_on_deck = animation_steps.on_deck, blind_tags = {}, blind_states = {}, blind_choices = {}, orbital = {} }
	for _, k in ipairs(KINDS) do
		local p = animation_steps.panels[k]
		if p then
			r.blind_states[k] = p.state
			if k == "Boss" then r.blind_choices.Boss = p.bossKey
			else
				r.blind_tags[k] = p.tagKey
				r.orbital[k] = p.orbitalHand
			end
		end
	end
	return r
end

-- ---- the run end (P5b) -------------------------------------------------------------------------------------------------------
-- route_end(view, in_match) -> nil when the view is not a run end, else { outcome, overlay, summary, reason }.
--   outcome  "won" (RUN_WON) | "lost" (RUN_LOST)
--   overlay  "game_over"  a solo loss: vanilla's game-over overlay from the summary
--            "win"        the win screen (Endless / New Run), only while actions.canContinueEndless says the choice is open
--            "match"      a match decided: the PvP end screen is the matchResult push's (lib/ui/end_screen.lua), nothing built here
--            "none"       an ended run with no screen of ours (endRun from the win screen: native sets up the next run)
-- The decision is the view's alone (phase, actions, matchOver, runSummary), never native state. Pure; the same view gives the same animation steps.
function M.route_end(view, in_match)
	if type(view) ~= "table" then return nil end
	local phase = view.phase
	if phase ~= "RUN_WON" and phase ~= "RUN_LOST" then return nil end
	local a = type(view.actions) == "table" and view.actions or nil
	local can_endless = a ~= nil and a.canContinueEndless == true
	local outcome = phase == "RUN_WON" and "won" or "lost"
	local overlay, reason
	if view.matchOver == true or in_match == true then
		overlay, reason = "match", "match over"
	elseif can_endless then
		overlay, reason = "win", "win choice"
	elseif outcome == "lost" then
		overlay, reason = "game_over", "lost"
	else
		overlay, reason = "none", "won"
	end
	return { outcome = outcome, overlay = overlay, summary = view.runSummary, reason = reason }
end

-- Does the boss's own Blind:press_play body run at a play (blind.lua:510-546)? The SERVER says so on the view's boss status
-- (bossStatus.pressRuns: the boss has a rule at the press or one the press arms, and is not disabled), so nothing here knows which boss it
-- is. Each such body has its decider switched off by a named lovely patch (round.hook_target, round.tooth_dollars, run.crimson_heart) and
-- takes the server's entries. PURE: `status` is the view's bossStatus (nil = no boss = nothing runs).
function M.press_runs(status)
	return type(status) == "table" and status.pressRuns == true
end

-- Does the blind-select build event (vanilla's Game:update_blind_select inner event, lovely round.blind_select_build) build a screen? Only
-- when none is up: the build is requested by every `STATE_COMPLETE = false` write (the run-start pack's one-shot, the last pack's close,
-- an unwound select) and each request sits TWO events ahead of the assignment of G.blind_select, so a request-time "is it built?" check
-- reads a screen that is already on its way. The build event asks at the moment it assigns: check and set in one event, never twice.
-- WHETHER a select screen is wanted at all is the SERVER's answer (the view's phase), never native's: a build that vanilla's request
-- takes while the view says SHOP (the run opens in the shop, a resume into one: native's start_run left BLIND_SELECT active) leaves a
-- select UIBox no path removes (vanilla removes it in select_blind, a run that never selects skips that), and the real build at the shop's
-- exit then read it as "a screen is up" and was dropped. Off-phase there is no screen, so there is nothing
-- stale to read. The native `live` read stays ONLY as the double-request guard inside one phase (see above).
-- There is NO off-phase exception: a relaunch into a live blind enters the blind straight from the view
-- (blind.lua enter_direct), so no select screen is built, slid in or sounded for it.
-- PURE: server_run = a server view is taken in; view_phase = that view's phase; live = G.blind_select ~= nil.
-- Returns (want, reason): reason is nil when wanted, "off_phase" | "live" when dropped.
function M.select_build_wanted(server_run, view_phase, live)
	if server_run ~= true then return true end -- no server run: vanilla's own build
	if view_phase ~= "BLIND_SELECT" then return false, "off_phase" end
	if live == true then return false, "live" end
	return true
end

-- Which side of the gate a frame is on: the one-line log is written once per take of the screen, never per frame.
-- state = { taken = bool }; returns (new_state, log_now)
function M.take(state, owned)
	local taken = state and state.taken == true
	if owned and not taken then return { taken = true }, true end
	if not owned and taken then return { taken = false }, false end
	return state or { taken = false }, false
end

return M
