-- Part of lib/hooks/match.lua: the match clocks, the countdown before a PvP blind, and the reconnect grace period.
-- Shows the server's numbers only; it never decides when a blind starts.
--
-- Technical notes:
-- Covers the pushed PvP and ante clocks, the shared server-time estimate, the PvP-blind countdown, the opponent-away dialog, adopting a
-- matchResume, and the per-frame row ticks. Called from route_push (match_push) and, as check_messages ticks, from the install in
-- lib/hooks/match.lua. Display only: every number is the server's push counted on the link clock. Loaded through ctx.load_lib; not a
-- module (see bridge_files.parts).
return function(S, F, ctx, M, W)
local log, messages = ctx.log, ctx.messages
local mh_lib = W.mh_lib

-- THE MATCH CLOCKS come from the VIEW (ClientView.clocks): the server's ante timer, our PvP speed clock and the opponent's, each
-- {budgetMillis, elapsedMillis, serverNowMillis, running, stoppedBy} as of the moment the view was built. The mod keeps no copy of a
-- clock: a reconnect view with no push says the same thing a push would (a stopped or cleared clock comes back stopped or cleared).
-- A running clock is counted up locally from the view's own fields (the link clock since the view ARRIVED, F.view_arrival) and nothing
-- else; a stopped one holds still (the server's `running` flag, never inferred from the elapsed value). The pvpClock / anteClock
-- pushes stay as cues only (match_push). Derived anchors are memoised by the view's identity (views are immutable); the memo and the
-- pending clock juice below are module-private and reset on leave.
local anchored = { view = nil }

-- One view clock as an anchored clock: the view's fields, `at` = the link-clock arrival of the view, ageMs = how stale the
-- elapsed value already was at arrival (the server's now, through the shared offset, minus serverNowMillis).
local function anchor(c, arrived_wall, at)
	if type(c) ~= "table" then return nil end
	local age = 0
	if type(c.serverNowMillis) == "number" and W.clock_offset_ms ~= nil then
		age = math.max(0, arrived_wall + W.clock_offset_ms - c.serverNowMillis)
	end
	return { budgetMillis = c.budgetMillis or 0, elapsedMillis = c.elapsedMillis or 0, running = c.running == true,
		stoppedBy = c.stoppedBy, at = at, ageMs = age }
end

-- "The server moved my clock" (time added by the opponent's skip, a timeout's cost): set when a new view's clock differs from what the
-- previous view's clock owed at its arrival (lib/ui/match_hud.lua clock_jump, server-vs-server), consumed by the next row tick that shows
-- the number (juice_clock). The style is lib/present.lua CLOCK_JUICE. The pending jump is tied to the VIEW that caused it: it plays only
-- while that view is still the current one, so a jump with no row on show is dropped, never played at a later clock start.
local juice_pending = nil -- the view whose clock jumped
local function note_jump(prev, now)
	if prev.view == nil or now.view == nil then return end
	local mh = mh_lib()
	if mh.clock_jump(prev.mine, now.mine) or mh.clock_jump(prev.ante, now.ante) then juice_pending = now.view end
end

local function view_clocks()
	local v = S.VIEW
	if anchored.view == v and v ~= nil then return anchored end
	local prev = anchored
	anchored = { view = v }
	local fresh = anchored
	local c = v and v.clocks
	local at = v and F.view_arrival(v)
	if type(c) ~= "table" or at == nil then return anchored end
	local wall = W.wall_at(at)
	-- the server-time estimator learns from the view's clocks (largest sample = least delayed, as for every push that carries a server now)
	for _, k in ipairs({ "anteClock", "pvpClock", "opponentPvpClock", "opponentAnteClock" }) do
		if type(c[k]) == "table" then W.note_server_now(c[k].serverNowMillis, wall) end
	end
	anchored.ante = anchor(c.anteClock, wall, at)
	anchored.mine = anchor(c.pvpClock, wall, at)
	anchored.theirs = anchor(c.opponentPvpClock, wall, at)
	anchored.opp_ante = anchor(c.opponentAnteClock, wall, at)
	note_jump(prev, fresh)
	return anchored
end

-- The PvP clock: ours (no player id, or our own id) or the opponent's (any other id); nil when the view shows none.
function F.pvp_clock(player_id)
	local c = view_clocks()
	if player_id ~= nil and player_id ~= S.PLAYER_ID then return c.theirs end
	return c.mine
end
-- Milliseconds left on a clock at link-clock time `now_s` (nil when none is shown); never negative. Pure in (the view's clock, the
-- link clock): a stopped clock holds its elapsed value, a running one adds the time since the view arrived.
local function clock_remaining_ms(c, now_s)
	if not c then return nil end
	local elapsed = c.elapsedMillis
	if c.running then elapsed = elapsed + (c.ageMs or 0) + math.max(0, (now_s - c.at) * 1000) end
	return math.max(0, c.budgetMillis - elapsed)
end
function F.pvp_clock_remaining_ms(now_s, player_id)
	return clock_remaining_ms(F.pvp_clock(player_id), now_s)
end

-- The LOCAL player's ANTE timer (BMP 1.0.6 ante timer) from the view, counted exactly like the PvP clock above. The opponent's timer
-- is not ours to show (the view carries only ours). `stoppedBy` is the server's word: "paused" | "idle" (nil while running).
function F.ante_clock() return view_clocks().ante end
-- Milliseconds left on the local ante timer at link-clock time `now_s` = budget - elapsed - time since arrival while running.
function F.ante_clock_remaining_ms(now_s) return clock_remaining_ms(F.ante_clock(), now_s) end
-- The OPPONENT's ante timer (the clock my timer button starts): the view's opponentAnteClock, counted the same way. Before this field the
-- view carried only OUR ante clock and the clock I started was a push-only cue, so nothing could draw it per frame (the no-tick bug).
function F.opp_ante_clock() return view_clocks().opp_ante end
function F.opp_ante_clock_remaining_ms(now_s) return clock_remaining_ms(F.opp_ante_clock(), now_s) end

-- ---------------------------------------------------------------------------------------------------
-- RECONNECT (docs/MOD-PROTOCOL.md "Reconnect"). `resume` = the last matchResume (what this client re-attached to). `away` = the opponent's grace countdown
-- while they are disconnected: the end time on the LINK clock (monotonic after receipt). graceEndsAt is the SERVER's wall
-- clock, so it is converted once at receipt, using the server-minus-local offset of the last push that carried the server's
-- "now" (pvpClock.serverNowMillis; opponentAway has none), then counted down on the link clock. Module-private; reset on leave.
-- ---------------------------------------------------------------------------------------------------
W.resume = nil
W.away = nil -- { ends_at = <link clock seconds> }
W.clock_offset_ms = nil
-- Local epoch ms at sub-second resolution: os.time() once, then the monotonic link clock (the anchor's own whole-second error is
-- a constant that cancels in every offset difference). Without a link clock (a test rig) plain os.time().
local wall_anchor = nil
W.wall_ms = function()
	local l = F.link_clock() * 1000
	if wall_anchor == nil then wall_anchor = os.time() * 1000 - l end
	return wall_anchor + l
end
local function link_now() return F.link_clock() or 0 end
-- The local epoch ms of an earlier link-clock reading (a view's arrival): the wall clock now minus the link time since.
W.wall_at = function(link_s) return W.wall_ms() - (link_now() - link_s) * 1000 end

-- THE server-time estimator (one for the grace countdown, the PvP clock and the ante timer). Every push that carries the server's
-- "now" is a sample of (server - local); a push delayed in flight reads a SMALLER offset than a prompt one, so the largest sample
-- seen is the least-delayed one and is kept. Reset on leave.
local function note_server_now(server_now_ms, local_ms)
	local sample = messages.clock_offset_ms(server_now_ms, local_ms or W.wall_ms())
	if sample ~= nil and (W.clock_offset_ms == nil or sample > W.clock_offset_ms) then W.clock_offset_ms = sample end
end

-- The PvP-blind countdown (pvpCountdown push): the server's start time through the shared clock offset, the numbers BMP shows (lib/ui/match_hud.lua
-- COUNTDOWN) and the controller lock BMP holds until zero. The server refuses plays before startsAtMillis; the lock is only the matching feel.
-- Each digit is VANILLA attention_text with args.timer = "REAL" (lovely/ui_text.toml: its events run on the real timer and its hold has no
-- game-speed padding), which is what BMP's G.FUNCS.attention_text_realtime (P/ui/game/functions.lua:259) does, so a digit stays drawn as long
-- as BMP's at every game speed (test/pvp_countdown_realtime_spec.lua).
-- The digit CHANGE counts on the game's own REAL timer (G.TIMERS.REAL: the clock the digit's own events run on, and the one BMP's countdown ticks
-- on, P/ui/game/timer.lua:163-169, an Event with timer = "REAL", delay 1). The server's start time is converted ONCE, at receipt, into the seconds
-- left (through the clock offset, as the grace countdown above converts graceEndsAt); from there the numbers are a second of game time apart on
-- every machine and in every frame pacing. Reading the link clock every frame instead put the digits on a different clock from the one that draws
-- them (steps of 0.87 s and 1.36 s where BMP's are 1.01 s and 1.02 s).
-- Module-private; reset on leave.
W.countdown = nil -- { go_ms = <local epoch ms the server opens the blind: the countdown's identity>, ends = <game REAL seconds>, shown = <last digit> }
local function game_now() return (G and G.TIMERS and G.TIMERS.REAL) or link_now() end
local function countdown_lock(on)
	pcall(function() if G and G.CONTROLLER and G.CONTROLLER.locks then G.CONTROLLER.locks.enter_pvp = on or nil end end)
end
-- The pushes that open the blind (the pushed blind-active view, then the pvpReady pair going false) reach us right behind the pvpCountdown push,
-- because the server starts the blind for both sides the instant both are ready. BMP shows 3-2-1 on the blind select screen and starts the
-- blind from the countdown's callback (P/ui/game/timer.lua:107-179), so those pushes wait here, in arrival order, and are routed at zero
-- (which ones: lib/ui/match_hud.lua COUNTDOWN.waits). The time is the server's; nothing here decides whether the blind starts.
W.countdown_held = {}
local function countdown_release()
	W.countdown = nil
	countdown_lock(false)
	local lines = W.countdown_held
	W.countdown_held = {}
	for _, line in ipairs(lines) do
		local okr, err = pcall(F.route_push, line)
		if not okr then log.warn("pvp countdown: a held push threw: " .. tostring(err)) end
	end
end
local function countdown_tick()
	local c = W.countdown
	if not c then return end
	local n = mh_lib().countdown_digit((c.ends - game_now()) * 1000)
	if n == nil then countdown_release(); return end
	if n == c.shown then return end
	c.shown = n
	local cd = mh_lib().COUNTDOWN
	pcall(function()
		attention_text({ text = tostring(n), scale = cd.scale, hold = cd.hold, timer = cd.timer, align = "cm", major = G.play, backdrop_colour = G.C[cd.backdrop] })
	end)
	local say = F.game_call.play_sound
	if say then say({ code = cd.sound[1], pitch = cd.sound[2], volume = cd.sound[3] }) end
end
local function countdown_start(d)
	if type(d.startsAtMillis) ~= "number" then return end
	note_server_now(d.serverNowMillis)
	local go = d.startsAtMillis - (W.clock_offset_ms or 0)
	if W.countdown and W.countdown.go_ms == go then return end -- the same countdown re-sent after a reconnect
	W.countdown = { go_ms = go, ends = game_now() + (go - W.wall_ms()) / 1000, shown = nil }
	countdown_lock(true)
	countdown_tick()
end

-- The opponent-away MODAL (BMP's overlay_message_countdown, ui_comp_match_hud.lua): opened by opponentAway, its "Ns remaining" re-rendered
-- from the link clock every check_messages, closed by opponentBack (then "Opponent reconnected!"), a result, a cancel, a re-attach or leaving.
-- Which of those does what is messages.away_action (pure).

-- Whether the away modals ("Opponent disconnected" / "Opponent reconnected!") open: only once the match is taken in (S.MATCH, from
-- matchStart) and only in a pair (lib/ui/match_hud.lua is_pair, the server's match mode). In a game of three or more the Standings row of
-- the seat that dropped says it instead; the away countdown state (W.away) is kept either way.
-- An unknown mode is never a pair here: a rejoin routes matchResume, opponentAway, then matchStart (docs/MOD-PROTOCOL.md "Reconnect"), and
-- matchResume carries no mode. An opponentAway after a PLAYING matchResume only records W.away with the modal pending; away_tick opens it
-- once matchStart has taken the match in, and only if that match is a pair.
--   CLASS: a missing server fact (the mode) was read as "pair", so the two-player modal opened in a game of three or more on rejoin.
local function away_modal_wanted()
	return S.MATCH ~= nil and mh_lib().is_pair(S.MATCH)
end

local function resume_playing() return W.resume ~= nil and W.resume.phase == "PLAYING" end

local function away_tick()
	if not W.away then return end
	local text = messages.away_remaining_text(W.away.ends_at - link_now())
	-- the offer an opponentAway left pending while the mode was unknown: decided once, as soon as matchStart has taken the match in
	if W.away.modal_pending and S.MATCH ~= nil then
		W.away.modal_pending = nil
		local ui = S.UI_MOD
		if not (away_modal_wanted() and ui) then -- a game of three or more: the Standings row says it
		elseif W.away.wait_over then
			-- another overlay held the screen: keep the offer pending, this tick asks again once it has closed
			if ui.show_away_wait_over then
				local shown, up = pcall(ui.show_away_wait_over)
				if shown and up == false then W.away.modal_pending = true end
			end
		elseif ui.show_away then pcall(ui.show_away, text) end
	end
	-- the lasting entry point: KEEP WAITING only closes the modal, CLAIM WIN stays on its plate while the offer stands (built once no overlay is up)
	if W.away.wait_over and S.MATCH ~= nil and away_modal_wanted() and S.UI_MOD and S.UI_MOD.show_claim_plate then pcall(S.UI_MOD.show_claim_plate) end
	if S.UI_MOD and S.UI_MOD.set_away_text then pcall(S.UI_MOD.set_away_text, text) end
end

local function away_clear()
	local was = messages.away_action(W.away ~= nil, "end") == "close"
	W.away = nil
	-- always: hide_away is a no-op with nothing open, and the "Opponent reconnected!" modal outlives W.away (a result / cancel / resume closes it too)
	if S.UI_MOD and S.UI_MOD.hide_away then pcall(S.UI_MOD.hide_away) end
	if S.UI_MOD and S.UI_MOD.hide_claim_plate then pcall(S.UI_MOD.hide_claim_plate) end
	return was
end

-- opponentBack: close the countdown modal and open BMP's "Opponent reconnected!" one. false = nobody was being waited for.
local function away_back()
	if messages.away_action(W.away ~= nil, "back") ~= "reconnected" then return false end
	away_clear()
	-- the modal only while PLAYING, like away_start: in the lobby the presence line (messages_lobby.presence_notice) already says it
	if away_modal_wanted() and S.UI_MOD and S.UI_MOD.show_away_back then pcall(S.UI_MOD.show_away_back) end
	return true
end

local function away_start(d)
	-- the push's own serverNowMillis (the server clock at send) is the freshest skew reference; older servers send none: the
	-- offset of the last pvpClock stays
	note_server_now(d.serverNowMillis)
	local rem = messages.away_remaining_s(d.graceEndsAt, W.wall_ms(), W.clock_offset_ms)
	if not rem then return end
	local act = messages.away_action(W.away ~= nil, "away") -- a re-send while still away (the other's re-auth) only moves the end time
	local was_pending = W.away ~= nil and W.away.modal_pending == true
	W.away = { ends_at = link_now() + rem }
	-- every opponentAway push offers the modal (show_away is a no-op while it is up, so BACK stays closed until the next push), but only
	-- once matchStart has taken the match in (S.MATCH). A PLAYING matchResume with no matchStart yet: the mode is unknown, so the offer
	-- waits (modal_pending) for away_tick. Draft / lobby phases keep just the countdown state.
	if S.MATCH == nil then
		if act ~= "none" and (was_pending or resume_playing()) then W.away.modal_pending = true end
	elseif act ~= "none" and away_modal_wanted() and S.UI_MOD and S.UI_MOD.show_away then
		pcall(S.UI_MOD.show_away, messages.away_remaining_text(rem))
	end
	F.logln("opponent away: " .. messages.mmss(rem) .. " of grace left")
end

-- opponentWaitOver: the grace ran out in a pair in play and the server offers the win (claimWin) instead of forfeiting. The offer rides
-- on W.away, so opponentBack / a result / a cancel / a re-attach / leaving clear it with the countdown. On a rejoin it follows the
-- opponentAway re-send; with no matchStart yet it waits (modal_pending) for away_tick like the countdown modal does.
local function away_wait_over(_d)
	if messages.away_action(W.away ~= nil, "over") ~= "offer" then return end
	W.away = W.away or { ends_at = link_now() }
	W.away.wait_over = true
	if S.MATCH == nil then
		if W.away.modal_pending or resume_playing() then W.away.modal_pending = true end
	elseif away_modal_wanted() and S.UI_MOD and S.UI_MOD.show_away_wait_over then
		local shown, up = pcall(S.UI_MOD.show_away_wait_over)
		if shown and up == false then W.away.modal_pending = true end -- under another overlay: away_tick opens it when that closes
	end
	F.logln("opponent still away: the win can be claimed")
end

-- Re-render the ante timer row from the view's clock and the link clock (runs from the check_messages: F.on_check_messages). Render-only: the row is
-- a function of (the view's clock, the link clock, whether the view's PvP blind has STARTED); it sends nothing and decides nothing. The row
-- stays on the Nemesis blind's select screen: the ante timer runs until that blind starts (BMP 1.0.6 action_handlers.lua:441-445).
local ante_shown = false
-- Play the pending clock juice on the number the box shows (called by a row tick that has just handed a row over).
local function juice_clock(ui)
	if juice_pending == nil or not ui.juice_timer then return end
	local fresh = juice_pending == S.VIEW -- a jump of an older view is stale: dropped
	juice_pending = nil
	if not fresh then return end
	pcall(ui.juice_timer, ctx.load_lib("lib/present.lua").CLOCK_JUICE)
end
local function ante_tick()
	local ui = S.UI_MOD
	if not ui or not ui.ante_row or not ui.set_ante_row then return end
	local c = F.ante_clock()
	local row = nil
	if c and S.MATCH then
		local now = link_now()
		row = ui.ante_row(c, F.ante_clock_remaining_ms(now), now - c.at, messages.pvp_started(S.VIEW))
	end
	if row then
		ante_shown = true
		pcall(ui.set_ante_row, row)
		juice_clock(ui)
	elseif ante_shown then
		ante_shown = false
		pcall(ui.set_ante_row, nil)
	end
end

-- Re-render the PvP clock row from the per-side pushes and the link clock (check_messages). Render-only like ante_tick: a function of
-- (the view's clocks, the link clock, whether the view's PvP blind has started); it sends nothing and decides nothing (expiry is the
-- server's push). The TIMER box's start / pause / running state is NOT derived here or from any clock push: it is the view's own
-- actions.canTimerOpponent / canPauseOpponentTimer / opponentTimerRunning (messages.timer_action, lib/ui/match_hud.lua derive).
local pvp_shown = false
local function pvp_tick()
	local ui = S.UI_MOD
	if not ui or not ui.pvp_clock_row or not ui.set_pvp_clock_row then return end
	local row, opp = nil, nil
	if S.MATCH and S.PLAYER_ID ~= nil and messages.pvp_started(S.VIEW) then
		local now = link_now()
		local mine, theirs = F.pvp_clock(), F.pvp_clock("opponent")
		local theirs_ms = clock_remaining_ms(theirs, now)
		row = ui.pvp_clock_row(mine, clock_remaining_ms(mine, now), theirs, theirs_ms)
		-- their clock for the timer hover, running or not (its own gate: the PvP blind started and their push is in)
		if ui.opp_clock_row then opp = ui.opp_clock_row(theirs, theirs_ms) end
	elseif S.MATCH and S.PLAYER_ID ~= nil and ui.opp_clock_row then
		-- short of the PvP blind their clock is the ANTE timer the button starts (the view's opponentAnteClock), ticking from its own stamp
		local oc = F.opp_ante_clock()
		if oc and oc.stoppedBy ~= "pvp" and oc.stoppedBy ~= "matchEnd" then opp = ui.opp_clock_row(oc, F.opp_ante_clock_remaining_ms(link_now())) end
	end
	if row then
		pvp_shown = true
		pcall(ui.set_pvp_clock_row, row)
		juice_clock(ui)
	elseif pvp_shown then
		pvp_shown = false
		pcall(ui.set_pvp_clock_row, nil)
	end
	if ui.set_opp_clock_row then pcall(ui.set_opp_clock_row, opp) end
end

-- The match this client was re-attached to: the lobby role + code come back and the agreed ruleset is restored.
local function take_update_resume(d)
	away_clear() -- the re-attach starts a fresh picture of the opponent (an opponentAway may follow)
	W.resume = { code = d.code, role = d.role, phase = d.phase, agreed = d.agreed }
	if d.role == "host" or d.role == "guest" then W.lobby_role = d.role end
	if type(d.agreed) == "string" and d.agreed ~= "" then S.RULESET = d.agreed end
	F.logln("match resume: " .. tostring(d.phase) .. " as " .. tostring(d.role) .. " in " .. tostring(d.code))
end

W.resets[#W.resets + 1] = function()
	pcall(function() if S.UI_MOD and S.UI_MOD.set_pvp_clock_row then S.UI_MOD.set_pvp_clock_row(nil) end end)
	pcall(function() if S.UI_MOD and S.UI_MOD.set_opp_clock_row then S.UI_MOD.set_opp_clock_row(nil) end end)
	pvp_shown = false
	juice_pending, anchored = nil, { view = nil }
	W.resume, W.clock_offset_ms = nil, nil
	W.countdown = nil; W.countdown_held = {}; countdown_lock(false)
	pcall(function() if S.UI_MOD and S.UI_MOD.hide_ante then S.UI_MOD.hide_ante() end end)
	-- leaving closes the countdown modal AND a still-open "Opponent reconnected!" one (W.away is already nil once the opponent is back)
	-- away_clear also takes the CLAIM WIN plate down, so no claim control outlives the match
	away_clear()
end

W.note_server_now = note_server_now
W.countdown_start = countdown_start
W.countdown_tick = countdown_tick
W.away_clear = away_clear
W.away_back = away_back
W.away_start = away_start
W.away_tick = away_tick
W.away_wait_over = away_wait_over
W.ante_tick = ante_tick
W.pvp_tick = pvp_tick
W.take_update_resume = take_update_resume
end
