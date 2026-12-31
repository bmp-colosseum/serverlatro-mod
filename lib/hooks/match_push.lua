-- Part of lib/hooks/match.lua: routes every unprompted message the server sends during the lobby and match.
-- Each branch only records what the server said and hands it to the right part.
--
-- Technical notes:
-- Covers F.route_push (every server push in the lobby / match flow that has no sequence number) and the money baseline that an accepted
-- reply or push gives the event player. Called from check_messages in the transport and from the PvP-blind countdown release. Every
-- branch only RECORDS what the server said and hands it to the part that owns it; a handler never decides a rule, is wrapped in pcall,
-- and stays tiny. Loaded through ctx.load_lib; not a module (see bridge_files.parts).
return function(S, F, ctx, M, W)
local log, messages = ctx.log, ctx.messages
local mh_lib = W.mh_lib
local now_s = W.now_s
local hide_status_plate = W.hide_status_plate
local rematch_stands = W.rematch_stands
local end_tick = W.end_tick
local short_name = W.short_name
local survivor_notice = W.survivor_notice
local cancel_close = W.cancel_close
local take_update_lobby_state = W.take_update_lobby_state
local result_key = W.result_key
local countdown_start = W.countdown_start
local away_clear = W.away_clear
local away_back = W.away_back
local away_start = W.away_start
local away_wait_over = W.away_wait_over
local take_update_resume = W.take_update_resume
-- The seats redraw: a push that changed the roster, the target or the standings only MARKS the match dirty (F.seats_changed); the one redraw
-- (the HUD's match handle re-pointed at the match) runs from the frame hook (F.seats_redraw, registered by lib/hooks/match_hud.lua), so
-- any number of pushes in one frame cost one redraw. Module-private; reset on leave.
local seats_dirty = false
W.resets[#W.resets + 1] = function() seats_dirty = false end
function F.seats_changed() seats_dirty = true end
function F.seats_redraw()
	if not seats_dirty then return end
	seats_dirty = false
	pcall(function() if S.UI_MOD then S.UI_MOD.refresh_opp_score(S.MATCH, S.VIEW) end end)
end
-- A connection / match event as a line of the on-screen message list (lib/ui/logfeed.lua F.feed_notice); nil / empty text adds nothing.
local function notice(text) if text then pcall(F.feed_notice, text) end end

-- an accepted reply's / a push's stream plays through the event player (F.voice_reply, lib/hooks/shop.lua owns it); the
-- view applies at the player's drain.
-- The money baseline handed to the player. Only a reply / push INSIDE a blind (same phase before and after, BLIND_ACTIVE or
-- PVP_PENDING) may cleanup money: a Nemesis misfire's +$10 has no other author. A reply or push that changes phase, or is not
-- mid-blind, carries the blind payout, which the cash-out owns (scoring.lua): its baseline is the view's own money less the stream's
-- DOLLARS entries, so the player eases only those and its cleanup does nothing. `force` = never cleanup (the caller owns the money
-- render). Pure: (pre_view, view, steps entries, force) -> the pre_view the player animation step lists from.
local MID_BLIND = { BLIND_ACTIVE = true, PVP_PENDING = true }
local function baseline_of(pre_view, view, steps, force)
	if type(view) ~= "table" or tonumber(view.money) == nil then return pre_view end
	if not force and type(pre_view) == "table" and pre_view.phase == view.phase and MID_BLIND[view.phase] then return pre_view end
	local copy = {}
	if type(pre_view) == "table" then for k, v in pairs(pre_view) do copy[k] = v end end
	local sum = 0
	for _, e in ipairs(type(steps) == "table" and steps or {}) do if e.kind == "DOLLARS" then sum = sum + (tonumber(e.amount) or 0) end end
	copy.money = tonumber(view.money) - sum
	return copy
end
F.money_baseline = baseline_of -- the pure decision, exposed for the p5 specs
local function push_events_debug(v) if F.log_events then F.log_events(v) end end

-- ---------------------------------------------------------------------------------------------------
-- PUSH ROUTING (the lobby / match flow). Pushes carry NO seq (docs/MOD-PROTOCOL.md); the check_messages below reads them
-- while idle and a request stashes any that arrive mid-flight. Every handler is pcall'd + tiny.
-- ---------------------------------------------------------------------------------------------------
W.last_push_key = nil -- the last un-seq'd view push's identity (see push_key); reset with the clock on leave
-- MONEY IN AN UN-SEQ'D PUSH (Nemesis Let's Go Gambling misfire: +$10 mid-PvP). No action hook owns it, so no money display ran
-- and only a fix the screen after the reply snapped native back. Server-vs-server: eased by the push's money minus the previous VIEW's money
-- (captured before the push is applied), through native's ease_dollars. Only inside a blind (same phase before and after,
-- BLIND_ACTIVE / PVP_PENDING): a resolution push to the SHOP carries the blind payout, which the cash-out moment owns.
-- A re-delivered push (reconnect) has the same money and events as the last one: delta 0, and its [JOKER] lines are not
-- logged again. The key is server data only; module-private, reset on leave.
local function push_key(v)
	local ev = type(v.events) == "table" and table.concat(v.events, "\n") or ""
	return tostring(v.money) .. "|" .. ev
end
-- pre_view = the view held when the push arrived (one snapshot, taken before anything in the push branch runs); v = the push's view.
-- Both sides are server views, so the delta is server-vs-server.
--   CLASS: a second copy of server truth (a separately captured money / prev phase) could disagree with the pre-push view the rest
--   of the branch uses; both now read the one snapshot.
local function push_money_delta(pre_view, v)
	local before_money = type(pre_view) == "table" and pre_view.money or nil
	if type(before_money) ~= "number" or type(v.money) ~= "number" then return end
	if v.phase ~= pre_view.phase or (v.phase ~= "BLIND_ACTIVE" and v.phase ~= "PVP_PENDING") then return end
	local delta = v.money - before_money
	if delta == 0 then return end
	pcall(function()
		if rawget(_G, "ease_dollars") then ease_dollars(delta) elseif G and G.GAME then G.GAME.dollars = (G.GAME.dollars or 0) + delta end
		log.debug("push money ease: " .. tostring(before_money) .. " -> " .. tostring(v.money) .. " (delta " .. tostring(delta) .. ")")
	end)
end

-- MY lives from a push (pvpResult, lifeLost): "did I lose a life" is the number before this push vs the number it carries, both the
-- server's; the "+N"/"-N" cue goes to the HUD (lib/hooks/match_hud.lua F.hud_lives_cue), which plays it behind my showing hand.
-- The one cue path for MY lives moving: life_delta of the server's number before vs after, handed to the HUD.
local function my_lives_cue(before, after)
	local okm, mh = pcall(mh_lib)
	local fx = okm and mh.life_delta(before, after) or nil
	-- called directly: a guarded F lookup would grow name_resolve_spec's shrink-only ceiling, and that spec pins the name as declared
	if fx then F.hud_lives_cue(fx) end
end
-- A reconnect's restated matchStart (messages_lobby.lua apply_start) moves the number through the same path; a fresh match's start held no
-- number before it and shows no cue.
messages.my_lives_moved = my_lives_cue
local function take_my_lives(n)
	if S.MATCH == nil then return end
	local before = S.MATCH.yourLives
	S.MATCH.yourLives = n
	my_lives_cue(before, n)
end

-- The server has no run for us (link.lua run_lost: a restart drops every match, and its own matchCancelled may never have reached this
-- seat): a live match ends through the ONE cancel path above, as the line the server would have sent (route_push takes a messages line).
function F.run_gone_cancel()
	if S.MATCH == nil then return end
	F.route_push(ctx.json.encode({ type = "matchCancelled", reason = "The server no longer has this match (it was updated or restarted)" }))
end

-- The timer-start sound (lib/ui/match_hud.lua TIMER_START): played for a clock push the SERVER marks started (a timer-button start or resume,
-- the one case BMP's action_start_ante_timer voices); a reconnect resend, the run-out restart, a pause or any other push carries no mark and is
-- silent. Nothing is inferred here and no state is kept. The rows are the style's; a delayed row rides a non-blocking event scaled by the
-- game speed (BMP queues it that way), the first plays at once.
local function timer_start_cue(d)
	if type(d) ~= "table" or d.started ~= true then return end
	local say = F.game_call.play_sound
	if not say then return end
	local okm, mh = pcall(mh_lib)
	if not okm then return end
	local speed = (G and G.SETTINGS and G.SETTINGS.GAMESPEED) or 1
	for _, r in ipairs(mh.timer_start_cues()) do
		local function play() pcall(say, { code = r.code, pitch = r.pitch, volume = r.volume }) end
		if r.delay > 0 and G and G.E_MANAGER and rawget(_G, "Event") then
			G.E_MANAGER:add_event(Event({ trigger = "after", delay = speed * r.delay, blocking = false, blockable = false,
				func = function() play(); return true end }))
		else
			play()
		end
	end
end

-- NIGHTMARE BUFFER (holder only). The pending buffer is a fact of the VIEW (view.buffer, messages.buffer_uids): the button and the tags read it, so a
-- reconnect that missed the clearing push cannot keep a stale one. The bufferState push is a cue only: its reason (why a buffer was dropped)
-- shows once as a popup (M.buffer_refused, lib/ui/buffer_tag.lua); nothing is stored here.

-- A fired buffered hand: the server played it for us. The push's update is the play's reply, rendered through the press path (the
-- renderer's press_buffered) so real Balatro animates it natively and the steps drives the count-up. Synchronous: S.PENDING_PLAY is
-- raised before this returns, so the cleanup's lines behind this one in the same batch wait (transport.lua check_messages_body).
local function route_buffer_played(d)
	local u = type(d.update) == "table" and d.update or nil
	local v = u and messages.view_of(u) or nil
	local rr = F.render.renderer
	if not (v and u.accepted == true and type(d.uids) == "table" and rr and rr.press_buffered) then
		log.warn("[BUFFER] bufferPlayed without an accepted update / renderer: ignored")
		return
	end
	if F.view_stale(v) then return end -- an older revision than the view held: nothing to render
	pcall(F.log_events, v)
	if type(u.replay) == "table" and #u.replay > 0 then pcall(F.log_steps, u.replay, "bufferPlayed") end
	pcall(F.note_tag_steps, u.replay); pcall(F.note_tag_steps, u.roundEndReplay)
	F.logln("BUFFER: fired (" .. tostring(d.cause) .. ")")
	rr.press_buffered({
		score = v.roundScore, accepted = true, handsLeft = v.handsLeft, hand = v.hand or {}, view = v,
		replay = u.replay, events = type(u.events) == "table" and u.events or nil,
		roundEndReplay = type(u.roundEndReplay) == "table" and u.roundEndReplay or nil,
	}, d.uids)
end

-- The wall-clock moment the draft turn times out, from the server's whole seconds left (nil = no clock). The 30 s turn clock itself
-- is the server's (BMP nakama setup.ts :31); this only lets the screen count down to it.
local function draft_deadline(turn_seconds)
	local secs = tonumber(turn_seconds)
	if not (secs and secs > 0) then return nil end
	return W.draft_now() + secs
end

function W.draft_now()
	local ok, t = pcall(function() return love.timer.getTime() end)
	return ok and t or os.clock()
end

function F.route_push(line)
	local d = F.decode(line)
	if not (d and d.type) then return end
	local t = d.type
	if W.countdown and mh_lib().countdown_holds(true, t) then W.countdown_held[#W.countdown_held + 1] = line; return end
	if t == "draftStart" then
		-- pool = 9 deck x stake COMBOS ({index,deck,stake,deckName,stakeName}); remaining/banned = indices.
		local remaining = {}
		for _, c in ipairs(d.pool or {}) do remaining[#remaining + 1] = c.index end
		S.DRAFT = { pool = d.pool, remaining = remaining, banned = {}, yourTurn = d.yourTurn,
			phase = d.phase or "BAN", bansLeftThisTurn = d.bansLeftThisTurn,
			youBanFirst = d.youBanFirst, game = d.game, selected = {}, deadline = draft_deadline(d.turnSeconds) }
		F.logln("DECK DRAFT (game " .. tostring(d.game) .. ")" ..
			(d.youBanFirst and " -> you ban first" or " -> opponent bans first"))
		if S.UI_MOD then pcall(function() S.UI_MOD.show_draft(S.DRAFT) end) end
	elseif t == "chooseFirst" then
		if d.youChoose then
			F.logln("you lost the last game -> choose who bans first")
			if S.UI_MOD then pcall(function() S.UI_MOD.show_choose_first() end) end
		else
			F.popup("OPPONENT IS CHOOSING WHO BANS FIRST...", G.C.ORANGE)
		end
	elseif t == "draftUpdate" then
		if S.DRAFT then
			S.DRAFT.remaining = d.remaining or S.DRAFT.remaining
			S.DRAFT.banned = d.banned or S.DRAFT.banned
			S.DRAFT.yourTurn = d.yourTurn
			S.DRAFT.phase = d.phase or S.DRAFT.phase
			S.DRAFT.bansLeftThisTurn = d.bansLeftThisTurn
			S.DRAFT.selected = {} -- a new server state: the pending choice is stale
			S.DRAFT.deadline = draft_deadline(d.turnSeconds)
			if S.UI_MOD then pcall(function() S.UI_MOD.show_draft(S.DRAFT) end) end
		end
	elseif t == "lobbyState" then
		take_update_lobby_state(d)
	elseif t == "error" and W.lobby_role ~= nil and S.MATCH == nil and S.DRAFT == nil then
		-- a refused lobby action (lobbySettings / ready): the server's English reason, shown on the lobby screen
		F.logln("lobby: refused (" .. tostring(d.rejection) .. ")")
		F.ui_lobby_status(tostring(d.rejection or "refused"))
	elseif t == "matchStart" then
		-- A new game ends every request about the old one (a New Seed or Return to Lobby the opponent just accepted included):
		-- close it here, so a "request sent, waiting" mark from the old game never hides the pause menu's buttons in the new one.
		cancel_close()
		W.cancel_notice, W.cancel_dismissed = nil, nil
		W.resume = nil
		W.match_over = false
		W.pending_end = nil -- a rematch / next game: the previous result screen has nothing left to wait for
		if F.opp_cues_reset then F.opp_cues_reset() end -- a new match: no opponent cue, lives baseline or clock baseline of the old one survives into it
		hide_status_plate()
		F.take_update_match(d)
	elseif t == "opponentUpdate" then
		if S.MATCH then
			-- The named seat's lives and summary go on its roster row (messages_lobby.lua match_take_update).
			-- roundScore / money are ABSENT (nil) while the ruleset's visibility withholds them (ranked: the opponent's
			-- score until our first hand in the PvP blind): keep them nil, never default them to 0.
			-- blindKey: raw, nullable (the enemy-location icon); handsLeft / bestPvpScore: nil while withheld (the HUD shows "?").
			-- A summary equal to the one held is not news: the table keeps its identity, so the HUD (match_hud.lua enemy_score juices on a
			-- NEW table) moves once per real change, however often the server restates it.
			messages.match_take_update(S.MATCH, d, S.PLAYER_ID)
			F.seats_changed()
		end
	elseif t == "pvpResult" then
		-- a solo match has no opponent lives (the HUD reads them as nil); the Robot's push carries 0. (The cash-out row's enemy score is
		-- on the view, view.pvpEnemyScore: nothing here stores it.)
		if S.MATCH then
			take_my_lives(d.yourLives)
			if S.MATCH.solo ~= true then messages.match_set_opp_lives(S.MATCH, d.oppLives) end
			-- The result carries BOTH final scores (self-contained: the last opponentUpdate can land behind it): the opponent HUD takes the
			-- final one now, and the round end holds its dwell (roundend.lua, Present.STYLE.pvp_result) so both numbers are read first.
			local fin = messages.score(d.oppScore)
			S.MATCH.pvp_result = { ante = d.ante, oppScore = fin }
			-- a NEW summary table on the target's row: the HUD juices once on it
			if fin ~= nil and messages.match_take_final_score(S.MATCH, fin, d.ante) then F.seats_changed() end
		end
		local msg = (d.outcome == "win" and "PVP WON") or (d.outcome == "lose" and "PVP LOST") or "PVP TIE"
		F.logln(msg .. " (" .. messages.score_text(d.yourScore) .. " vs " .. messages.score_text(d.oppScore) .. ")")
		-- no popup: BMP draws no round-result text (action_end_pvp only resets state and sends newRound); the lives ease is the effect animation
	elseif t == "pvpCountdown" then
		countdown_start(d)
	elseif t == "pvpClock" then
		timer_start_cue(d) -- a cue only: the clock itself is the view's (ClientView.clocks), which follows this push
		log.debug("pvp clock << " .. tostring(d.playerId) .. (d.running == true and " running" or (" stopped: " .. tostring(d.stoppedBy))))
	elseif t == "anteClock" then
		timer_start_cue(d) -- either side's start is heard by both players (BMP)
		log.debug("ante clock << " .. tostring(d.playerId) .. (d.running == true and " running" or (" stopped: " .. tostring(d.stoppedBy))))
	elseif t == "cancelProposed" then
		-- Both sides get it (`by` = the proposer's playerId). A log line only: the prompt (waiting plate for ours, prompt for theirs) is
		-- what the view's cancelProposal says (match_end cancel_tick), and the view follows this push.
		if S.MATCH == nil then return end
		F.logln("cancel proposed by " .. tostring(d.by) .. ((S.PLAYER_ID ~= nil and d.by == S.PLAYER_ID) and " (us)" or ""))
	elseif t == "cancelDeclined" then
		local mine = S.PLAYER_ID ~= nil and d.by == S.PLAYER_ID
		cancel_close((not mine) and (short_name() .. (d.kind == "newSeed" and " declined the new seed" or " declined to cancel the match")) or nil)
	elseif t == "cancelWithdrawn" then
		local mine = S.PLAYER_ID ~= nil and d.by == S.PLAYER_ID
		cancel_close((not mine) and (short_name() .. (d.kind == "newSeed" and " withdrew the new seed request" or " withdrew the cancel request")) or nil)
	elseif t == "cancelExpired" then
		cancel_close(type(d.reason) == "string" and d.reason ~= "" and d.reason or (d.kind == "newSeed" and "The new seed request ran out" or "The cancel request ran out"))
	elseif t == "pendingDeath" then
		-- M1: a player is on their last life and lost the blind, but the other side is still playing it. The dead player waits on a
		-- plate; the survivor is told what is at stake. Both seats get the push: playerId says whose death it is.
		local mine = S.PLAYER_ID ~= nil and d.playerId == S.PLAYER_ID
		if mine then
			-- queued behind the play that cost the last life (match_end.lua end_tick), opened at once when nothing is animating
			W.pending_death = { players = d.players, blind = d.blind, since = now_s() }
			end_tick()
		else
			survivor_notice()
		end
		F.logln("pending death: " .. tostring(d.playerId) .. " on " .. tostring(d.blind) .. (mine and " (us)" or ""))
	elseif t == "pvpReady" then
		F.pvp_ready_push(d) -- lib/hooks/run.lua owns the Select button the wait belongs to
	elseif t == "opponentCue" then
		-- the opponent skipped / lost a life: a server event, voiced once by the HUD (lib/hooks/match_hud.lua F.opp_cue -> the sound owner)
		F.opp_cue(d.kind)
	elseif t == "lifeLost" then
		-- the number, and its "-N" cue from the push's own before/after (take_my_lives); the HUD plays it behind my hand
		if S.MATCH then take_my_lives(d.yourLives) end
	elseif t == "update" then
		-- The un-seq'd view push (e.g. PvP resolution moved us to the shop): voiced, then applied through the view funnel
		-- (voice_reply / end_native_blind; a stream-less push applies at once).
		local v = messages.view_of(d)
		if v and F.view_stale(v) then return end -- an older revision than the view held (a newer reply landed first): nothing to voice or apply
		if v then
			local pre_view = S.VIEW -- the view before this push (the player's baseline): the one snapshot every "before" below reads
			local prev = pre_view and pre_view.phase
			local key = push_key(v)
			if key ~= W.last_push_key then push_events_debug(v) end -- a re-delivered push is the same server event; debug only (the stream is the voice)
			W.last_push_key = key
			-- C8: both players ready -> this push is the PvP blind's entry; run.lua enters it (native select) from the view
			if F.pvp_entry_take and F.pvp_entry_take(v, d) then return end
			-- the push that ends a Match round carries the held-card stream (the round ends after the action reply was built);
			-- staged BEFORE voice_reply / end_native_blind so native's end_round finds it (the other staging point: lib/action.lua)
			-- (not when pvp_wait takes the push: F.render.roundend.enter stages the stream itself, one copy of it)
			local pw = F.render and F.render.pvp_wait
			local okp, takes_round_end = false, nil
			if pw and pw.takes_round_end then okp, takes_round_end = pcall(pw.takes_round_end, pre_view, v) end
			-- (nor when this round's end was already entered WITH this stream: a refused action's reply answered the blind's end and took the stream off
			-- this still-held push, view_writes.lua left_blind; it plays once, in that round end)
			--   CLASS: a round's identity stood in for a message's: every later push of that round (the shop's Almanac offer) counted as the stream's
			--   carrier and its view was dropped. Only a push that carries a stream can be the one whose stream was played.
			local has_stream = type(d.roundEndReplay) == "table" and #d.roundEndReplay > 0
			local stream_played = has_stream and F.render.roundend.round_entered_with_stream(v)
			if not (okp and takes_round_end == "round_end") and not stream_played then
				local stream = has_stream and d.roundEndReplay or nil
				pcall(F.after_animations_round_end, stream)
				-- the stream goes to its ONE player (roundend) on this branch too: a play still in flight (the failed blind of a
				-- match, its cleanup pushed behind the reply) enters roundend through the renderer, which plays what is staged here
				local RE = F.render and F.render.roundend
				if stream and RE and RE.after_animations then pcall(RE.after_animations, stream, pre_view, v, d.events) end
			end
			-- PUSH stream (a Nemesis LEVELUP, a failed round's shop entry): played through the event player, the view applies at its
			-- drain. A push with nothing to voice applies the view now, as before.
			-- (a push that changes phase or is not mid-blind never cleanups money: the cash-out owns the payout)
			-- (but a push that answered an Almanac offer pays its deck's money itself: no cash-out follows it)
			local drafted = type(pre_view) == "table" and pre_view.almanacOffer ~= nil and v.almanacOffer == nil -- server view against server view
			-- The events that came with a round-end stream are the round end's, like the stream: it is their one player. Voiced here too, the net
			-- DESTROYED of a joker that leaves at the round end (Popcorn, Gros Michel) dissolved it before the walk that says its words.
			--   CLASS: one message, two players: the stream went to the round end and its events to the event player. A stood blind that enters no
			--   round end (a decided match) keeps them here: no round end will play them.
			local enters = okp and takes_round_end == "round_end"
			local owned = has_stream and (enters or stream_played or prev ~= "PVP_PENDING")
			local voice = owned and { replay = d.replay } or d
			local played = F.voice_reply(voice, v, drafted and pre_view or baseline_of(pre_view, v, d.replay), { kind = "push", pays = drafted,
				-- the round end applies this view itself, behind its own marking: applied here, a joker that leaves at the round end (Gros Michel,
				-- Popcorn) was off the row before the walk that shows it going
				--   CLASS: two appliers of one view; whoever takes the round end is the one.
				-- (a play in flight stages its stream: the view still waits for the drain, as it did behind the events)
				only_stream = enters or stream_played, deferred = owned and not enters and not stream_played })
			if not played then push_money_delta(pre_view, v) end -- the player's money cleanup covers a played push
			-- a mid-blind push supersedes the view an in-flight discard/play queued its counter backstop for (the backstop drops
			-- itself when S.VIEW moved on); the superseding view asserts its own counters, so the server's count is never lost
			if v.phase == "BLIND_ACTIVE" and prev == "BLIND_ACTIVE" then pcall(F.queue_counter_sync, v) end
			pcall(F.end_native_blind, prev, v, pre_view, type(d.roundEndReplay) == "table" and d.roundEndReplay or nil, owned and d.events or nil)
		end
	elseif t == "bufferPlayed" then
		route_buffer_played(d)
	elseif t == "bufferState" then
		local rr = F.render.renderer
		if type(d.reason) == "string" and rr and rr.buffer_refused then pcall(rr.buffer_refused, d.reason) end -- the cue; the buffer itself is in the next view
	elseif t == "pong" then
		return -- the heartbeat answer (F.link_tick): its only job was to be sent
	elseif t == "matchResume" then
		take_update_resume(d)
		if F.resume_note then F.resume_note("resume", d) end
	elseif t == "opponentAway" then
		away_start(d)
	elseif t == "opponentWaitOver" then
		away_wait_over(d) -- the wait ran out in a pair in play: CLAIM WIN / KEEP WAITING (the server never forfeits on its own here)
	elseif t == "opponentBack" then
		away_back() -- the countdown modal closes and BMP's "Opponent reconnected!" one opens (nothing when nobody was away)
	elseif t == "overlayLink" then
		F.take_overlay_link(d)
	elseif t == "opponentOverlay" then
		-- the server's flag for the seat it names (no id: the pair's other seat), kept on that seat's roster row (a new game's matchStart
		-- makes a fresh match; the server pushes it again); the PvP HUD marks the opponent's name from it
		if S.MATCH then messages.match_take_overlay(S.MATCH, d, S.PLAYER_ID) end
	elseif t == "standings" then
		-- a game of three or more seats: the live board, kept exactly as the server sent it (the mod ranks nothing and computes no cut)
		if S.MATCH then messages.match_take_standings(S.MATCH, d); F.seats_changed() end
	elseif t == "royaleTarget" then
		-- the seat we are now shown as our target (no id: none); the roster row of that seat is the accessor's answer from here
		if S.MATCH then messages.match_take_target(S.MATCH, d); F.seats_changed() end
	elseif t == "seatEliminated" then
		-- that seat is out: its row is marked, never removed (the end screen and the board still name it)
		if S.MATCH then messages.match_take_eliminated(S.MATCH, d, S.PLAYER_ID); F.seats_changed() end
		if S.MATCH and S.PLAYER_ID ~= nil and d.playerId == S.PLAYER_ID and not S.MATCH.we_are_out then -- sent again after a reconnect: said once
			S.MATCH.we_are_out = true; F.show_we_are_out()
		end
	elseif t == "serverNotice" then
		notice(messages.server_notice_text(d))
	elseif t == "matchResult" then
		away_clear() -- the game is over: nobody is being waited for
		cancel_close()
		W.match_over = true -- the game is decided: leaving from here is no forfeit
		pcall(function() if S.UI_MOD and S.UI_MOD.hide_forfeit then S.UI_MOD.hide_forfeit() end end)
		if F.resume_note then F.resume_note("result") end -- the close-out ends the claim (a repeated one just clears again)
		local rkey = result_key(d, S.MATCH, W.games_started)
		if W.applied_results[rkey] then
			log.debug("matchResult duplicate ignored (" .. rkey .. ")")
			return
		end
		W.applied_results[rkey] = true
		local won = d.winner ~= nil and d.winner == S.PLAYER_ID
		local drawn = d.draw == true
		-- a watched game: the result is read for the watched seat (the other seat of the match start), and one that names no winner (winnerUnknown) is never a loss
		if S.WATCH then local opp0 = messages.match_opponent(S.MATCH); won, drawn = F.watch_result(d, opp0 and opp0.id) end
		-- A game of three or more says how it ended in `placements` (ties share a place) and a seat that left while the game goes on gets
		-- `atExit` (its own place only, winner ""): both are read here, and the screen reads the places, never the winner. The result a restart
		-- kept is shown at the next sign-in with NO match held (S.MATCH nil): every read below copes with that.
		local ES = ctx.load_lib("lib/ui/end_screen.lua")
		local facts = ES.result_facts(d, { match = S.MATCH, player_id = S.PLAYER_ID })
		-- the result carries the final lives: they are the number the end flush compares (a pvpResult that did not precede it leaves none)
		if S.MATCH and S.MATCH.solo ~= true and facts.placements == nil and type(d.oppLives) == "number" then messages.match_set_opp_lives(S.MATCH, d.oppLives) end
		F.logln("MATCH OVER -> winner " .. tostring(d.winner))
		F.end_draft_ui()
		-- M2: queue the screen behind the deciding play's steps; it opens at once when nothing is animating
		local seed = type(d.rngReveal) == "table" and type(d.rngReveal.key) == "string" and d.rngReveal.key or nil
		-- the match's history page: the server's public archive id on the base the mod logs in to (nil = no button)
		local history_url
		if type(d.historyId) == "string" and ctx.serveraddr then
			local okb, base = pcall(function() return ctx.serveraddr.login_url(ctx.serveraddr.resolve(F.cfg())) end)
			if okb then history_url = ES.history_url(base, d.historyId) end
		end
		local opp = messages.match_opponent(S.MATCH) -- the target seat's row (the pair's opponent): name and avatar colour for the end screen
		W.pending_end = { won = won, opp = opp and opp.name, since = now_s(), result = {
			history_url = history_url,
			draw = drawn, solo = S.MATCH ~= nil and S.MATCH.solo == true, players = d.players, seed = seed, seat = W.match_seat, yourLives = d.yourLives, oppLives = d.oppLives,
			oppCol = opp and opp.col } }
		for k, v in pairs(facts) do W.pending_end.result[k] = v end
		end_tick()
	elseif t == "rematchOffered" then
		F.logln("rematch: offered by the opponent")
		rematch_stands("offered")
		F.popup("OPPONENT WANTS A REMATCH", G.C.ORANGE)
	elseif t == "rematchPending" then
		F.logln("rematch requested -> waiting for the opponent")
		rematch_stands("waiting")
	elseif t == "rematchDeclined" then
		F.logln("rematch: the opponent left, no rematch")
		rematch_stands("declined")
	elseif t == "matchCancelled" then
		cancel_close() -- an accepted cancel (or any other end): the prompt has nothing left to ask
		if F.resume_note then F.resume_note("cancelled") end
		-- the cause is the server's word (kind); the lobby state only says there is a waiting lobby screen to tear down
		local was_waiting = d.kind == "expired" and W.lobby_role == "host" and S.LOBBY ~= nil and S.LOBBY.guest == nil and S.MATCH == nil
		local host_closed = W.lobby_role == "guest" and S.LOBBY ~= nil and S.MATCH == nil and d.kind == "hostclosed" -- the server's cause word, never its English reason
		W.lobby_role, S.LOBBY = nil, nil
		F.ui_lobby_view(nil)
		away_clear()
		if was_waiting then -- the server expired our WAITING lobby: nobody joined, nothing to tear down
			W.lobby_over(messages.LOBBY_EXPIRED_NOTICE) -- the message list line replaces the toast
			return
		end
		if host_closed then -- the host left the lobby: this screen is over, the server's words on the pre-lobby bar and in the message list
			W.lobby_over(messages.HOST_CLOSED_NOTICE)
			return
		end
		-- The server's plain-English reason (e.g. after a restart: "could not be restored") replaces the generic line. A stored cancel
		-- notice is shown ONCE (W1c1): the server sends it at the next sign-in and drops it, so a repeat of the same text is not toasted again.
		local reason = type(d.reason) == "string" and d.reason ~= "" and d.reason or nil
		local line = reason and ("MATCH CANCELLED - " .. reason) or "MATCH CANCELLED - opponent left"
		-- ONE banner either way: the persistent OK notice on the main menu (notice_tick). A live match no longer toasts over the
		-- blind plate and strands the dead run screen: the server dropped the lobby with the match, so both clients leave the run
		-- for the main menu on this push (server word, never native state). An idle resend of an acknowledged text stays closed.
		local was_live = S.MATCH ~= nil
		W.last_cancel_reason = reason or W.last_cancel_reason
		-- the dead end of a live cancel: the banner on the main menu and out of the run (the session is over: the server holds no match for us)
		local function cancel_to_menu()
			if was_live then W.cancel_dismissed = nil end
			-- show only a live cancel, or a text that differs from the one already standing (a stored notice arrives once)
			if was_live or (line ~= W.cancel_dismissed and line ~= W.cancel_notice) then notice(messages.cancel_notice(reason)) end
			if was_live or line ~= W.cancel_dismissed then W.cancel_notice = line end
			S.MATCH = nil
			W.match_over, W.forfeit_exit = false, nil
			W.pending_end = nil
			hide_status_plate()
			F.end_draft_ui()
			pcall(function() if S.UI_MOD then S.UI_MOD.hide_pvp_hud() end end)
			pcall(function() if S.UI_MOD and S.UI_MOD.hide_forfeit then S.UI_MOD.hide_forfeit() end end)
			if was_live then
				pcall(function() G.FUNCS.exit_overlay_menu() end)
				pcall(function() G.FUNCS.go_to_menu() end)
			end
		end
		-- A live match cancelled by agreement keeps its lobby: ask the server to take this seat back to it (returnToLobby). Its accept
		-- brings us to the lobby page; a refusal (no lobby any more: the server restarted, the host left) or no line is the old end above.
		-- A repeat of the push while the return is in flight (a resend) is the same event: it asks nothing more and leaves nothing.
		if was_live and d.kind == "agreed" and S.CONN and S.AUTHED then
			if W.return_pending then return end
			W.return_pending = true
			F.action("returnToLobby", "", function(r)
				W.return_pending = false
				-- the same decision as the end screen's button (W.return_reply); here a refusal of either kind is the old end
				W.return_reply(r, function()
					notice(messages.cancel_notice(reason))
					F.back_to_lobby_ui()
				end, cancel_to_menu, cancel_to_menu)
			end, { notify = true, label = "returnToLobby" })
			return
		end
		cancel_to_menu()
	else
		log.debug("push (unhandled) << " .. tostring(t))
	end
end
W.baseline_of = baseline_of

end
