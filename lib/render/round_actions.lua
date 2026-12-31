-- Part of lib/render/renderer.lua: the Play and Discard presses (the cards move at once; the server's reply decides the rest).
--
-- Technical notes:
-- Covers the press frame, the accepted reply, and undoing a refusal. Loaded by renderer.lua (called with S, F, ctx, M, W), which registers
-- M.press_play / M.press_discard as add-ons. Never scores, evaluates or draws: the cards move at the press and the reply's stream decides
-- the rest.
return function(S, F, ctx, M, W)
local log = ctx.log
local Core, ev = W.Core, W.ev
local move_card, at_hand_state, PENDING_WALK = W.move_card, W.at_hand_state, W.PENDING_WALK
local refuse, take_update = M.refuse, M.take_update

-- ---- the actions -----------------------------------------------------------------------------------------------------------

-- highlighted cards, left to right: returns the uid order and uid -> card
local function highlighted_ordered()
	local rows, by_uid = {}, {}
	for _, c in ipairs((G.hand and G.hand.highlighted) or {}) do
		if c.slatro_uid ~= nil then
			rows[#rows + 1] = { uid = c.slatro_uid, x = c.T and c.T.x or 0 }
			by_uid[c.slatro_uid] = c
		end
	end
	return Core.send_order(rows), by_uid
end

local function same_highlight(sent)
	local n = 0
	for _, c in ipairs((G.hand and G.hand.highlighted) or {}) do
		if not (c.slatro_uid ~= nil and sent[c.slatro_uid]) then return false end
		n = n + 1
	end
	local want = 0
	for _ in pairs(sent) do want = want + 1 end
	return n == want
end

-- THE PRESS HOLD. At a play / discard press the renderer takes the state itself, as native's own play / discard step does at its press:
-- HAND_PLAYED with the step marked complete (update_hand_played idles on it; the reply decides what comes next). Native's inline
-- auto-draw (game.lua:2544-2547: an EMPTY hand in SELECTING_HAND flips to DRAW_TO_HAND) can then never fire on the hand the press just
-- emptied: its precondition (the SELECTING_HAND state) is not there, so no native code decides the phase while the reply is out. Only
-- the renderer's own transitions enter DRAW_TO_HAND (the accepted discard, play's HAND_PLAYED -> after_play_state).
local function press_hold()
	G.STATE, G.STATE_COMPLETE = G.STATES.HAND_PLAYED, true
end
-- The discard's hold is vanilla's own discard state: DRAW_TO_HAND, taken synchronously at the press (state_events.lua:437), with the
-- step marked complete so update_draw_to_hand idles (no deal before the reply; the accepted reply re-opens the step). The held cards
-- stay up: vanilla lowers the hand row in every state but SELECTING_HAND and DRAW_TO_HAND (cardarea.lua:232), so the play hold's
-- HAND_PLAYED slid the hand down for the length of a discard's round trip.
--   CLASS: the renderer held a press in a native state other than the one vanilla is in at that moment (native reads the state to draw).
local function discard_hold()
	G.STATE, G.STATE_COMPLETE = G.STATES.DRAW_TO_HAND, true
end

-- THE PRESS FRAME. A play / discard does not hold the whole action: the cards the action names (exactly those uids,
-- read from the highlight at the press) start moving in the press frame (the action's `start`, input NOT locked: `optimistic`), and only
-- what depends on the reply waits behind them in the event queue (the scoring stream, the redraw). The motion decides nothing: no
-- evaluate, no draw, no state change. A refusal puts the SAME cards back (press_undo) and then the reply's view is the truth.
local function cards_by_order(ordered, by_uid)
	local cards = {}
	for _, u in ipairs(ordered) do if by_uid[u] then cards[#cards + 1] = by_uid[u] end end
	return cards
end

-- The counters of a press, at the press (vanilla: state_events.lua:475-476 play = ease_hands_played(-1) + delay(0.4) before the cards
-- rise; :391 / :436 discard = the hand-text reset + ease_discard(-1)). Native's own ease (the animated tick, RELATIVE: it adds -1 when its
-- event runs). The server's number stays the truth: a press the server refuses is put right by the absolute write in press_undo, never
-- by a second, opposite ease. The stream carries no ease for the press's own decrement (its hands / discards ease ops are effect rows
-- only: lib/present.lua DISCARDS = "unchanged VIEW-fed path"), so nothing ticks twice.
-- ORDER BY CONSTRUCTION (hands): the reply can land while the tick still waits behind a blocking event, and take in's absolute write would
-- then be ticked again. So take in writes handsLeft only while no tick is pending (hands_tick_pending), and the event queued right
-- behind the tick (FIFO: the tick has run) clears the flag and writes the server's number when a newer view than the press's is held.
-- (discardsLeft is never written by take in: the counter backstop writes it.)
local function press_counter(kind, pre_view)
	local fn = rawget(_G, kind == "hands" and "ease_hands_played" or "ease_discard")
	if not fn then return end
	pcall(fn, -1)
	if kind ~= "hands" then return end
	W.hands_tick_pending = true
	ev("immediate", nil, function()
		W.hands_tick_pending = false
		local cr, v = G.GAME and G.GAME.current_round, S.VIEW
		if cr and v ~= pre_view and type(v) == "table" and type(v.handsLeft) == "number" then cr.hands_left = v.handsLeft end
		return true
	end)
end
local function press_hand_text_reset()
	local uht = rawget(_G, "update_hand_text")
	if uht then pcall(uht, { immediate = true, nopulse = true, delay = 0 }, { mult = 0, chips = 0, level = "", handname = "" }) end
end
-- the counters' absolute write from the latest view (render target, the server's numbers)
local function write_counters(view)
	local cr = G.GAME and G.GAME.current_round
	if not (cr and type(view) == "table") then return end
	if type(view.discardsLeft) == "number" then cr.discards_left = view.discardsLeft end
	if type(view.handsLeft) == "number" then cr.hands_left = view.handsLeft end
end

-- THE sink rule, one for the play and the discard: a card goes to the discard pile unless the stream destroys it (its DESTROY entry names its
-- uid as targetUid: the dissolve / shatter effect animation is that card's exit, never a trip to the pile first). `destroyed` = M.stream_destroys(steps).
function M.stream_destroys(steps)
	local set = {}
	for _, e in ipairs(type(steps) == "table" and steps or {}) do
		if e.kind == "DESTROY" and e.targetUid ~= nil then set[e.targetUid] = true end
	end
	return set
end
function M.sinks(c, destroyed)
	return not (c.shattered or c.destroyed or (c.slatro_uid ~= nil and destroyed and destroyed[c.slatro_uid]))
end

local function press_move(cards, from, to, dir)
	for i, c in ipairs(cards) do move_card(from, to, i * 100 / #cards, dir, c) end
end

-- A press the server did not take (a refusal, or no reply at all). The moved cards go back behind the press's own motion (FIFO: they
-- are never put back before they left), then, in the event after them, the marks are dropped and the hand follows the view the reply
-- carried (take in + sync_hand: the one hand screen fixer), so a refusal never fixes the screen from native state. `reply` may be nil.
local function press_undo(e, cards, from, to, text, reply, drop, pre_view, eased)
	M.stats.undos = (M.stats.undos or 0) + 1
	F.logln("renderer: " .. text)
	if not (type(reply) == "table" and reply.presented) then F.popup(string.upper(text), G.C.RED) end
	press_move(cards, from, to, "up")
	local view = S.VIEW -- the view the refusal's take-in left: the one this undo animates
	ev("immediate", nil, function()
		drop()
		if eased then write_counters(view) end -- the press's tick put right: the server's own numbers (behind the tick, FIFO)
		pcall(M.sync_hand, view and view.hand)
		if S.VIEW == view and view then pcall(F.apply_view, view) end
		-- the press blanked the hand text (press_hand_text_reset): the returned highlight shows its own again, through native's
		-- highlight-change entry (the renderer's parse_highlighted add-on: display only)
		if eased == "discards" and G.hand and G.hand.parse_highlighted and G.hand.highlighted and #G.hand.highlighted > 0 then
			pcall(function() G.hand:parse_highlighted() end)
		end
		-- the cards are back: the hand step resumes ONLY where the server's word says the hand is still live: the view the press was sent
		-- against and the view now held are both the blind's hand phase (server-vs-server, never native G.STATE). Any other phase (a
		-- STALE_SCREEN, a blind that ended meanwhile) never rewinds the screen: the phase sync / round end scene owns the state from there.
		--   CLASS: native state used as a decision input (the undo asked G.STATE whether to rewind, and rewound a round end scene already entered).
		local v = S.VIEW
		local live = type(v) == "table" and type(pre_view) == "table" and v.phase == "BLIND_ACTIVE" and pre_view.phase == "BLIND_ACTIVE"
		if live and not S.PENDING_PLAY then
			G.STATE, G.STATE_COMPLETE = G.STATES.SELECTING_HAND, false
		elseif not live and G.STATE == G.STATES.HAND_PLAYED then
			-- the blind ended while the press was out, and the press's own hold is still on the screen: the round end's push left that label for a
			-- count-up's hand-off (pvp_wait.lua), and a refused hand has no count-up. So the undo releases the hold, and the one hand-off
			-- (update_hand_played) goes to the scene of the view now held.
			--   CLASS: a hold taken at the press was released on one outcome (the accepted hand) only.
			G.STATE_COMPLETE = false
		end
		M.cleanup_hand() -- the cards are back: the row stands in the view's order
		if e then e.disable_button = nil end
		return true
	end)
end

-- the accepted play: the cards are already rising (press_move at the press), the reply's stream plays through the event player (the
-- mod's evaluate_play plays res.replay through lib/player.lua and never calls native scoring), then they go to the pile and the
-- next state is decided. Everything queued here sits BEHIND the press's motion.
local function play_accepted(res)
	S.PENDING_PLAY = res
	-- the round-end stream rides the reply: roundend plays it when its state gate opens (it is staged before the state flips)
	if F.render and F.render.roundend and F.render.roundend.after_animations then pcall(F.render.roundend.after_animations, res.roundEndReplay, res.pre_view, res.view, res.events) end
	-- (no second HAND_PLAYED write here: press_hold took the state at the press, as vanilla's first event does ahead of the cards; a second one
	-- queued behind the moves was one more blocking event before the first effect_animation, one tick every later effect animation inherited)
	-- THE REPLY LATCH (hooks/scoring.lua F.press_landed): vanilla's own play_cards_from_highlighted queued its tail at the press (lovely/press.toml),
	-- and the events of it that need the reply (the Hook's pick, The Tooth's dollars, evaluate_play) are waiting for exactly this: landing releases them.
	-- Vanilla's own draw_from_play_to_discard sinks the played cards behind the stream (the reply's DESTROY entries excluded, lovely press.sink_filter).
	res.press_moved = F.press_landed(res)
	if F.press_tail_queued and not F.press_tail_queued() then
		-- vanilla's function never queued its tail (it raised): nothing would render the reply, said out loud
		log.warn("[RENDERER] the press queued no tail: the play is refused, native scoring does not run")
		F.popup("CAN'T RENDER THIS PLAY", G.C.RED)
		S.PENDING_PLAY, S.INFLIGHT_UIDS = nil, {}
	end
end

-- The press's presentation is VANILLA's own G.FUNCS.play_cards_from_highlighted (state_events.lua:482-582): the hands tick, its delay(0.4),
-- the cards rising to the play area. Its deciders are switched off at their source (lovely/press.toml: the SMODS walk, career stats, unlocks,
-- times_played / round_scores, Blind:press_play, and the whole tail behind the cards); the reply decides the rest (play_accepted).
-- native_press lets the one call through this module's own add-on.
local function press_native(e, pre_view)
	W.hands_tick_pending = true
	W.native_press = true
	F.press_begin(pre_view) -- the token vanilla's function reads at its head (lovely press.shadow): the latch of the reply
	local ok, err = pcall(G.FUNCS.play_cards_from_highlighted, e)
	W.native_press = false
	-- the event queued right behind the tick (FIFO: the tick has run) clears the flag and writes the server's number (see press_counter)
	ev("immediate", nil, function()
		W.hands_tick_pending = false
		M.press_seen = ok -- queued behind vanilla's own events (FIFO): the press.* markers in its body have been set by now
		local cr, v = G.GAME and G.GAME.current_round, S.VIEW
		if cr and v ~= pre_view and type(v) == "table" and type(v.handsLeft) == "number" then cr.hands_left = v.handsLeft end
		return true
	end, { blocking = false }) -- a bookkeeping write, never an effect_animation: a blocking event here would cost the scoring chain a frame (blockable stays: it runs behind the tick)
	if not ok then F.logln("[RENDER] native press raised: " .. tostring(err)) end
end

local function press_play(e)
	-- a press while an action is held (a play or discard in flight included) is the action add-on's refusal, said out loud
	if F.action_held() then
		F.wait_notice()
		if e then e.disable_button = nil end
		return
	end
	if G.play and G.play.cards[1] then return end
	S.PENDING_PLAY = nil
	S.INFLIGHT_UIDS = {}
	local view = S.VIEW
	if view and view.phase == "PVP_PENDING" then F.popup("WAITING FOR OPPONENT...", G.C.ORANGE); return end
	if not S.CONN then log.warn("[RENDERER] no connection to the server: the action is not sent"); return refuse(e, "no connection to the server") end
	pcall(stop_use)
	local ordered, by_uid = highlighted_ordered()
	local idx, missing = Core.action_indices(view and view.hand, ordered)
	if #idx == 0 or #missing > 0 then return refuse(e, "these cards are not in the server's hand") end
	local pre_view, money_before = view, view and view.money
	local function drop() S.PENDING_PLAY = nil; S.INFLIGHT_UIDS = {} end
	local cards = cards_by_order(ordered, by_uid)
	local function send()
		-- the marks go up only where the action goes out (a full screen fix gate that says no leaves nothing behind)
		for _, u in ipairs(ordered) do S.INFLIGHT_UIDS[u] = true end
		local began = F.server_play(idx, function(res, why)
			-- (the started record's k runs on an ACCEPTED reply only: a refusal or no reply goes to `fix the screen after the reply`)
			res.money_before = money_before; res.pre_view = pre_view
			M.stats.plays = M.stats.plays + 1
			play_accepted(res)
		end, {
			e = e, label = "play", optimistic = true,
			start = function()
				press_hold() -- first: a synchronous write behind nothing that can throw (the removed second write was the only backstop)
				press_native(e, pre_view)
			end,
			undo_press = function(r, why)
				F.press_cancel() -- the latched events of vanilla's press complete doing nothing; the cards go back
				press_undo(e, cards, G.play, G.hand, "CAN'T: " .. F.fail_text(r), r, drop, pre_view, "hands")
			end,
		})
		if began == false then drop() end
	end
	F.fix_screen_all_gate_async("play", e, function(ok) if ok then send() end end)
end

local function press_discard(e, hook)
	if hook then
		-- The Hook's targets, picked by the server's HOOK_DISCARD entries inside vanilla's Blind:press_play (hooks/scoring.lua hook_press)
		if F.hook_move_highlighted then F.hook_move_highlighted() else F.logln("boss-forced discard BLOCKED (no hook mover)") end
		return
	end
	-- a press while an action is held (a play or discard in flight included) is the action add-on's refusal, said out loud
	if F.action_held() then
		F.wait_notice()
		if e then e.disable_button = nil end
		return
	end
	if G.play and G.play.cards[1] then return end -- a play or a use is on the table
	S.INFLIGHT_UIDS = {}
	local view = S.VIEW
	if view and view.phase == "PVP_PENDING" then F.popup("WAITING FOR OPPONENT...", G.C.ORANGE); return end
	if not S.CONN then log.warn("[RENDERER] no connection to the server: the action is not sent"); return refuse(e, "no connection to the server") end
	pcall(stop_use)
	local ordered, by_uid = highlighted_ordered()
	local idx, missing = Core.action_indices(view and view.hand, ordered)
	if #idx == 0 or #missing > 0 then return refuse(e, "these cards are not in the server's hand") end
	local sent = {}
	for _, u in ipairs(ordered) do sent[u] = true end
	local function drop() S.INFLIGHT_UIDS = {} end
	-- A discard whose cards leave for the pile at the press (Core.discard_press_early: no card the server holds (heldDiscardCards: a Purple Seal), whose Tarot effect animation is
	-- anchored on the discarded card) is optimistic; any other keeps the whole-action hold, exactly as before.
	local early = Core.discard_press_early(view and view.hand, ordered, view and view.actions and view.actions.heldDiscardSizes, view and view.actions and view.actions.heldDiscardCards)
	local cards = cards_by_order(ordered, by_uid)
	local function send()
		for u in pairs(sent) do S.INFLIGHT_UIDS[u] = true end -- only where the action goes out (a refused full screen fix gate leaves nothing behind)
		local began
		began = F.action("discard", ',"cards":[' .. table.concat(idx, ",") .. ']', function(r, why)
			if not (r and r.accepted) then
				return refuse(e, r and tostring(r.rejection or "the server refused it") or F.fail_text(nil), r, view)
			end
			M.stats.discards = M.stats.discards + 1
			local pre_view = S.VIEW
			take_update(r.view) -- the renderer's own adoption (the old hand model's fix the screen entry is gone)
			local player_money = F.player_voices ~= nil and F.player_voices(r.replay, pre_view)
			-- vanilla's update_hand_text({immediate}) is the first thing the discard function does (state_events.lua:391), ahead of the jokers
			if not early then press_hand_text_reset() end
			-- vanilla raises pre_discard next, before any card leaves (state_events.lua:475): the jokers' reactions to it come from the reply's
			-- entries of that context, voiced by SMODS' own walk (lib/calc.lua); the steps player skips those entries (Core.context_owned)
			-- Then, per card, vanilla's `discard` context (state_events.lua:408-416): raised just before that card's own trip to the pile
			-- (M.discard_card), or all at once when the cards already left at the press. The index is reported once the last card is done (tail).
			local jc = F.joker_calc
			local function walk_card(c)
				if jc then pcall(jc.raise, "discard", { other_card = c, full_hand = cards }) end
			end
			local began = jc and jc.begin(r.replay, r.view, pre_view) or 0
			if jc and began > 0 then pcall(jc.raise, "pre_discard", { full_hand = cards, hook = false }) end
			if jc and began > 0 then
				for _, c in ipairs(cards) do
					if early then walk_card(c) else PENDING_WALK[c] = function() walk_card(c) end end
				end
			end
			local function walk_rest()
				for _, c in ipairs(cards) do
					local w = PENDING_WALK[c]
					if w then PENDING_WALK[c] = nil; w() end -- a card the stream destroyed never takes the trip: its walk runs here
				end
				if jc then jc.finish() end
			end
			-- the cards leave, then ease_discard(-1) (state_events.lua:420-436): queued as the stream's tail, behind its last op and
			-- ahead of its drain, so the drain's own hand-off frame never sits between the dissolve and the counter
			local tail_ran = false
			-- Each card's trip to the pile is an op of the stream, at its own place: after that card's seal and jokers, before the next card's
			-- (vanilla's loop, state_events.lua:399-428). The stream decides the order, never this handler; the stream's destroyed cards never take the trip.
			local moves
			if not early then
				local destroyed = M.stream_destroys(r.replay)
				moves = {}
				for i, c in ipairs(cards) do
					moves[i] = { uid = c.slatro_uid, pct = i * 100 / #cards, move = M.sinks(c, destroyed), card = c }
				end
			end
			local function tail()
				if tail_ran then return end
				tail_ran = true
				walk_rest()
				if early then return end -- (early: the tick and the cards left at the press)
				press_counter("discards")
			end
			if F.render_discard_steps then
				pcall(F.render_discard_steps, r.replay, r.view, pre_view, tail, moves, r.events)
			elseif moves then
				for _, m in ipairs(moves) do if m.move then move_card(G.hand, G.discard, m.pct, "down", m.card) end end -- (a bare rig: no scoring module)
			end
			tail()
			-- vanilla sets G.STATE = DRAW_TO_HAND synchronously at the end of the discard function (state_events.lua:437) and only
			-- STATE_COMPLETE = false rides an event (:438-444): a state set behind the stream's blocking effect animations left native in
			-- SELECTING_HAND while the destroyed card left the hand, which re-parsed the highlight (three extra hand-text events)
			G.STATE = G.STATES.DRAW_TO_HAND
			ev("immediate", nil, function()
				drop()
				G.STATE, G.STATE_COMPLETE = G.STATES.DRAW_TO_HAND, false
				return true
			end)
			F.queue_counter_sync(r.view)
			if not player_money then F.queue_money_render() end
		end, {
			e = e, label = "discard",
			still_valid = function()
				local valid = at_hand_state() and same_highlight(sent)
				if not valid then drop() end
				return valid
			end,
			moved_on = function(r)
				drop()
				log.info("[RENDERER] discard accepted after the highlighted cards changed; rendering the reply's view")
				if r.view and F.view_take_update(r.view) then pcall(F.apply_view, r.view) end
			end,
			optimistic = early or nil,
			start = early and function()
				press_hand_text_reset()
				press_move(cards, G.hand, G.discard, "down"); press_counter("discards"); discard_hold()
			end or nil,
			undo_press = early and function(r, why)
				press_undo(e, cards, G.discard, G.hand, "CAN'T: " .. F.fail_text(r), r, drop, view, "discards")
			end or nil,
		})
		if began == false then drop() end
	end
	F.fix_screen_all_gate_async("discard", e, function(ok) if ok then send() end end)
end

-- ---- a FIRED BUFFERED HAND (Nightmare Buffer L5) --------------------------------------------------------------------------------
-- The server played the holder's buffered hand (a `bufferPlayed` push: the cards' uids + the play's ServerUpdate). It is rendered exactly as a
-- press the player made: the named cards are raised, press_hold, vanilla's own play function (press_native), then play_accepted with the
-- push's update, so native animates the play and the steps drives the count-up. Identity only: the cards are found by uid, never by position.
-- PURE: the cards of `area_cards` the uid list names (in the list's order) and the uids it names that no card carries.
function M.cards_for_uids(area_cards, uids)
	local by = {}
	for _, c in ipairs(area_cards or {}) do if c.slatro_uid ~= nil then by[c.slatro_uid] = c end end
	local found, missing = {}, {}
	for _, u in ipairs(uids or {}) do
		if by[u] ~= nil then found[#found + 1] = by[u] else missing[#missing + 1] = u end
	end
	return found, missing
end

-- `res` is the play's result in the shape F.server_play hands its continuation (accepted, view, steps, events, roundEndReplay, ...).
-- Returns true when the play was handed to native; false when it could not be (the reply's view is then taken in and rendered, the
-- server having played the hand regardless).
function M.press_buffered(res, uids, sent_against)
	local pre_view = sent_against or S.VIEW -- a commit that played at once had its reply's view taken in already: the caller names the view it was sent against
	local found, missing = M.cards_for_uids(G.hand and G.hand.cards, uids)
	if #found == 0 or #missing > 0 or (G.play and G.play.cards[1]) then
		log.warn("[RENDERER] a fired buffered hand cannot be raised (cards missing or a play on the table): rendering the reply's view")
		if res.view and F.view_take_update(res.view) then pcall(F.apply_view, res.view) end
		return false
	end
	res.pre_view, res.money_before = pre_view, pre_view and pre_view.money
	S.PENDING_PLAY = res -- first: the pushes behind this one wait for the play to be handed to evaluate_play
	S.INFLIGHT_UIDS = {}
	for _, u in ipairs(uids) do S.INFLIGHT_UIDS[u] = true end
	if M.buffer_fired then -- the fire ends the BUFFERED tags (lib/ui/buffer_tag.lua)
		local tagged, terr = pcall(M.buffer_fired, uids, found)
		if not tagged then log.warn("[RENDERER] a fired buffered hand could not clear its tags: " .. tostring(terr)) end
	end
	local done, err = pcall(function()
		-- the raise: exactly these cards, by identity (a held highlight of the player's own is dropped first)
		if G.hand.unhighlight_all then pcall(function() G.hand:unhighlight_all() end) else G.hand.highlighted = {} end
		for _, c in ipairs(found) do
			if G.hand.add_to_highlighted then pcall(function() G.hand:add_to_highlighted(c, true) end)
			else G.hand.highlighted[#G.hand.highlighted + 1] = c end
		end
		press_hold()
		press_native({}, pre_view)
		M.stats.plays = M.stats.plays + 1
		play_accepted(res)
	end)
	if not done then -- never leave the pushes behind a play that will not reach evaluate_play
		log.warn("[RENDERER] a fired buffered hand failed to start: " .. tostring(err))
		S.PENDING_PLAY, S.INFLIGHT_UIDS = nil, {}
		if res.view and F.view_take_update(res.view) then pcall(F.apply_view, res.view) end
		return false
	end
	return true
end

M.press_play, M.press_discard = press_play, press_discard -- (the test hook point: test/render_press_spec.lua drives the press directly)
end
