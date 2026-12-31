-- Part of lib/hooks/scoring.lua: the hand-showing clock, the marks, the Hook / Tooth press deciders, the press in flight, the play primitives and native_play.
-- Moved as-is from lib/hooks/scoring.lua. Loaded through ctx.load_lib; not a module (see bridge_files.parts).
-- The play state (SHOWING, the press, the marks, the hook tables) is on W, shared with the other parts and the parent.
return function(S, F, ctx, M, W)
local BlindCore, Check, PlayCore, Present, log = W.BlindCore, W.Check, W.PlayCore, W.Present, W.log

-- blocking event costs the events behind it one queue tick, and the mod never removes one (timeline_parity effect animations-chance / effect animations-held).
-- Accepted plays whose count-up has not finished: +1 when the play frame takes the reply, -1 from the event queued behind everything that
-- hand put on the queue (the same event that sends handShown). With the reply still waiting for its frame (S.PENDING_PLAY) this is
-- "my own hand is being shown": what that hand caused (a life lost, the opponent's life) is drawn after it, never ahead of its score.
-- Capped like F.player.active (player.HOLD_CAP): a count-up whose closing event is gone or has not moved up the queue for that many seconds stops
-- reading as "showing". A long hand (30 s and more) keeps moving, so it reads as showing to its end.
local function showing_clock() return (G and G.TIMERS and G.TIMERS.REAL) or os.clock() end
function F.hand_showing()
	if S.PENDING_PLAY == nil and W.SHOWING <= 0 then W.SHOWING_SINCE = nil; return false end
	local now = showing_clock()
	if W.SHOWING_SINCE == nil then W.SHOWING_SINCE = now end
	local cap = F.player ~= nil and F.player.HOLD_CAP or 10
	if now - W.SHOWING_SINCE <= cap then return true end
	local place = W.queue_place(W.SHOWING_EVENT)
	if place == nil or place == W.SHOWING_PLACE then return false end
	W.SHOWING_SINCE, W.SHOWING_PLACE = now, place
	return true
end
-- ONE predicate for "a reply's presentation is still being voiced": my own hand's count-up OR an event-player stream. What shows a reply's end
-- state (the joker badges) waits on it.
--   CLASS: one release point for the display of a reply's end state.
function F.stream_showing()
	return F.hand_showing() == true or (F.player ~= nil and F.player.active() == true)
end

-- The primitives the play frame adds to the player's closed set (read by emit at call time). Native G is a render target: the cards
-- are found by the uids the server named, their on-screen order is a render read (state_events.lua:600 sorts the scoring hand by T.x).
local function qe(ev)
	if F.bb_event then return F.bb_event(ev) end
	if G and G.E_MANAGER then return G.E_MANAGER:add_event(ev) end
end

-- The marks the play frame sets SYNCHRONOUSLY and releases on a later effect animation (slatro_dissolving on a Hook target, shattered / destroyed
-- on a played card). Those effect animations are player-tagged events, and a re-auth / leave drops tagged events: the marks are tracked here so
-- release_marks (on_leave, on_reauth) clears every one still set -- no card stays stuck dissolving in G.hand or unmoved in G.play.
local function set_mark(card, field)
	card[field] = true
	W.P3_MARKS[#W.P3_MARKS + 1] = { card = card, field = field }
end
local function clear_mark(card, field)
	card[field] = nil
	for i = #W.P3_MARKS, 1, -1 do
		local m = W.P3_MARKS[i]
		if m.card == card and m.field == field then table.remove(W.P3_MARKS, i) end
	end
end
function M.forget_marks(card)
	for i = #W.P3_MARKS, 1, -1 do
		if W.P3_MARKS[i].card == card and W.P3_MARKS[i].field ~= "slatro_dissolving" then table.remove(W.P3_MARKS, i) end
	end
end
function M.forget_marks_of(cards)
	for _, c in ipairs(cards) do M.forget_marks(c) end
end
function M.mark_count() return #W.P3_MARKS end -- spec hook point
function M.release_marks()
	for _, m in ipairs(W.P3_MARKS) do m.card[m.field] = nil end
	W.P3_MARKS = {}
end

-- The Hook's target leaves BEFORE the score, from the messages (state_events.lua:395-425; blind.lua:479 one card1 per target). The card is
-- marked slatro_dissolving until its move has run so the hand module's forced-discard inference (it reads the server hand) does not
-- discard it a second time. Native's joker discard effects are not run: the server applied its own. Used by the press below.
local function move_hook_target(c, percent)
	local rr = F.render.renderer
	if rr and rr.discard_card then rr.discard_card(c, percent) end -- the renderer's one hand -> discard mover (vanilla's draw_card through move_card)
	-- NON-blocking (latency F2): the release is blockable, so it waits behind the pending (blocking) draw_card move in the same queue
	-- (engine/event.lua:182: a blockable event is not handled while an earlier blocking one is pending or completed this tick), and
	-- being non-blocking it does not hold the next target's move one more tick. It can never run before or in the move's tick.
	qe(Event({ trigger = "immediate", blocking = false, func = function() clear_mark(c, "slatro_dissolving"); return true end }))
end
local function hook_discard(uid)
	local pl = F.player
	local c = pl and pl.resolve and pl.resolve(uid)
	local rr = F.render.renderer
	if not (c and rr and rr.discard_card and G and G.hand and G.discard) then return false end
	set_mark(c, "slatro_dissolving")
	if c.ability then c.ability.discarded = true end
	-- no sound here: this target was NOT picked by vanilla's press_play, so its card1 is the step's style sound (STYLE.sound.hook_discard,
	-- played by the owner inside the move's event; blind.lua:479 voices the picked ones)
	move_hook_target(c, 100)
	return true
end

-- THE HOOK: vanilla's own Blind:press_play runs (blind.lua:466-485: the pick event, card1 per target, the 0.7 s delay) with its decider
-- switched off by the lovely patch round.hook_target: the pick is the SERVER's HOOK_DISCARD cards (BB.hook_target), and the discard it
-- calls is the renderer's hook branch (F.hook_move_highlighted: the move only, the server applied the joker reactions). Whether the press
-- runs is the reply view's boss (bossKey + not disabled, server truth), never how many targets there are: vanilla's press_play returns
-- true and plays its 0.7 + juice + 0.4 chain with none. The targets are known only from the reply, so this runs at the reply, BEFORE the
-- play's own effect animations are queued (the renderer's play_accepted): vanilla queues evaluate_play behind it.
function F.hook_press_seen() return W.hook_seen end
function F.sink_press_seen() return W.sink_seen end
function M.hook_target(cards)
	W.hook_seen = true -- the decider branch of lovely round.hook_target ran (the runtime check's marker)
	local pl = F.player
	while #W.hook_uids > 0 do
		local uid = table.remove(W.hook_uids, 1)
		local c = pl and pl.resolve and pl.resolve(uid)
		for k, v in ipairs(cards) do
			if v == c then
				if W.moved_now then W.moved_now[uid] = true end
				return c, k
			end
		end
	end
end
-- THE TOOTH: the same vanilla press (blind.lua:538-546: per played card a juice_up and an ease_dollars, delay(0.23) between), its decider
-- switched off by the lovely patch round.tooth_dollars: the amount of each ease is the SERVER's, the reply's own DOLLARS entry of the boss
-- (origin BOSS, source = the boss key), split over the played cards by M.split_press_dollars; the mod subtracts nothing itself. The $1 per
-- card is public (the cards played and the boss are on every screen), and the press never waits on the reply: it is queued AT the reply
-- (like the Hook's, the amount is in hand by then) and every ease inside it reads the animation steps below, a table already built, never a messages call.
-- The entry that paid for the press is dropped from the play stream (M.without_press_dollars) and its sum moved out of the pre-view, so
-- the event player does not ease the same dollars a second time and its cleanup lands on the reply's money.
function F.tooth_press_seen() return W.tooth_seen end

-- PURE. The server's dollars for a boss's press: the reply's DOLLARS entries of origin BOSS whose source is the boss key.
-- Returns the total and the set of those entry tables.
function M.press_dollars(entries, boss_key)
	local total, taken = 0, {}
	for _, e in ipairs(type(entries) == "table" and entries or {}) do
		if type(e) == "table" and e.kind == "DOLLARS" and e.origin == "BOSS" and e.source == boss_key and type(e.amount) == "number" then
			total = total + e.amount
			taken[e] = true
		end
	end
	return total, taken
end

-- PURE. `total` whole dollars over `n` played cards: each card gets the truncated share, the remainder one dollar each from the first card
-- on, so the parts sum to the total exactly (the server's number is never rounded away). {} when there is nothing to split.
function M.split_press_dollars(total, n)
	local out = {}
	if type(total) ~= "number" or type(n) ~= "number" or n < 1 or total ~= total then return out end
	local sign = total < 0 and -1 or 1
	local mag = math.floor(math.abs(total) + 0.5)
	local base, rest = math.floor(mag / n), mag % n
	for i = 1, n do out[i] = sign * (base + (i <= rest and 1 or 0)) end
	return out
end

-- PURE. The play stream without the DOLLARS entries the press already eased, and the pre-view the stream is planned against once the press
-- has run (its money already lowered by the press's dollars). `paid` = { total, taken } from M.press_dollars; no paid entry: both unchanged.
function M.without_press_dollars(entries, pre_view, paid)
	if type(paid) ~= "table" or type(paid.taken) ~= "table" or next(paid.taken) == nil then return entries, pre_view end
	local kept = {}
	for _, e in ipairs(entries or {}) do
		if not paid.taken[e] then kept[#kept + 1] = e end
	end
	local pv = pre_view
	if type(pre_view) == "table" and tonumber(pre_view.money) ~= nil then
		pv = {}
		for k, v in pairs(pre_view) do pv[k] = v end
		pv.money = pre_view.money + (paid.total or 0)
	end
	return kept, pv
end

-- The decider of lovely round.tooth_dollars: the i-th of n played cards' ease, the server's amount (through the money game call, which keeps
-- SMODS's money_altered contexts out as every mod ease does).
function M.tooth_dollars(i, n)
	W.tooth_seen = true
	local totals = W.press_totals
	if not totals then return end
	totals.by_n[n] = totals.by_n[n] or M.split_press_dollars(totals.total, n)
	local amount = totals.by_n[n][i]
	if not amount or amount == 0 then return end
	local row = { amount = amount }
	row["game_call"] = "ease_dollars"
	F.game_call.ease_dollars(row)
end

-- THE REPLY LATCH of the play press. Vanilla's own G.FUNCS.play_cards_from_highlighted runs at the click (lovely/press.toml); the lines of it that need what
-- only the reply knows WAIT INSIDE vanilla's own events, the shape of the shop reroll's latch (lovely/shop.toml shop.reroll_create): the event returns false
-- (the manager re-runs it next frame) until THIS press's reply has landed, then vanilla's own lines run fed by the reply. Three waits, each in vanilla:
--   the Hook's pick event / The Tooth's ease event (blind.lua:466-485 / :538-546, lovely press.hook_wait / press.tooth_wait): the targets and the dollars are the entries;
--   the evaluate_play event (state_events.lua:555-557, lovely press.tail): BB.press_frame fills from server it the reply's stream (the mod's one play-accept body).
-- Everything vanilla runs ahead of those (the cards rising, the hands tick, delay(0.4)) runs at once. Vanilla's own draw_from_play_to_discard then sinks the
-- played cards, the ones the reply's DESTROY entries name excluded (lovely press.sink_filter, BB.play_destroys). A refused press (or no reply) CANCELS the
-- token: every latched event completes doing nothing and the renderer's press_undo puts the cards back. The token is made by the renderer's press, before
-- vanilla's function runs.
function F.press_begin(pre_view)
	W.PRESS = { pre_view = pre_view, landed = false, cancelled = false, rendered = false, tail = false, destroyed = {} }
	return W.PRESS
end
-- the press is over without a play: the latched events complete doing nothing (a refusal, no reply, a leave)
function F.press_cancel()
	if W.PRESS and not W.PRESS.rendered then W.PRESS.cancelled = true end
end
-- nil = run vanilla's line now, "wait" = the reply has not landed (the event is re-run next frame), "cancel" = the press never happened
function M.press_gate(tok)
	tok = tok or W.PRESS
	if not tok then return nil end
	if tok.cancelled then return "cancel" end
	if not tok.landed then return "wait" end
	return nil
end
function M.press_token() return W.PRESS end
-- the marker of vanilla's own tail: the press whose latched tail was queued by vanilla's function (without it no frame would ever render the reply)
function M.press_tail_queued(tok) if tok then tok.tail = true end end
function F.press_tail_queued() return W.PRESS ~= nil and W.PRESS.tail end
-- vanilla's release event of the press tail (lovely press.tail_release, the STATE_COMPLETE = false that hands HAND_PLAYED on) runs ahead of the
-- scoring events (the play frame queued them from inside the evaluate_play event, behind it) and after the discard event queued the cards' trip.
-- BMP queues its play_hand send from the frame after that release (ui/game/game_state.lua:187-193), so the report lands behind the whole
-- scoring chain AND the cards' trip to the discard. The play frame leaves the send here (tok.send_shown); this queues it.
--   CLASS: the release moment was decided by a different event than the one the player sees (an event queued inside the evaluate_play event, ahead of
--   the discard's own queue) -- the send now has the one release point BMP has.
function M.press_released(tok)
	if not tok then return end
	tok.released = true
	local send = tok.send_shown
	tok.send_shown = nil
	if send and G and G.E_MANAGER and Event then
		qe(Event({ trigger = "immediate", slatro_tag = "hand_shown_send", no_delete = true, func = function() send(); return true end }))
	elseif send then
		send()
	end
end
-- the decider of lovely press.blind: whether vanilla's Blind:press_play runs at all is the SERVER's boss as it stood when the hand was played (the view the
-- play was sent against: bossKey + not disabled, never how many targets there are); then vanilla's own press_play queues its events (latched above)
function M.press_blind(tok)
	local view = tok and tok.pre_view
	local blind = G and G.GAME and G.GAME.blind
	local status = view and view.bossStatus
	if not BlindCore.press_runs(status) then return nil end
	if not (blind and blind.press_play) then return nil end
	return blind:press_play()
end
-- the reply landed (the renderer's play_accepted): the Hook's targets, The Tooth's dollars and the destroyed cards come from the reply's entries, and the
-- latch is released. Returns the table of cards the press really moves (filled as vanilla's Hook event picks), nil when no press ran.
function F.press_landed(res)
	local tok = W.PRESS
	if not tok or tok.cancelled then return nil end
	local view = res and (res.pre_view or res.view) -- the boss as it stood when the hand was played (the play may end the blind)
	local status = view and view.bossStatus
	local boss = view and view.bossKey
	local moved
	if BlindCore.press_runs(status) then
		local uids = {}
		for _, e in ipairs(res.replay or {}) do
			if type(e) == "table" and e.kind == "HOOK_DISCARD" and e.cardId ~= nil then uids[#uids + 1] = e.cardId end
		end
		W.hook_uids = uids
		moved = {}
		W.moved_now = moved
		-- the dollars the boss's press moved are the reply's own entries (origin BOSS, this boss): a press that moved none animation step lists none
		local total, taken = M.press_dollars(res.replay, boss)
		if next(taken) ~= nil then
			res.press_paid = { total = total, taken = taken } -- the entries the press eases (play_frame animation step lists the stream without them)
			W.press_totals = { total = total, by_n = {} }
		end
	end
	local rr = F.render.renderer
	if rr and rr.stream_destroys then tok.destroyed = rr.stream_destroys(res and res.replay) end
	tok.res = res
	tok.landed = true
	return moved
end
-- the decider of lovely press.sink_filter: vanilla's draw_from_play_to_discard leaves a played card the reply's DESTROY entries name (its dissolve / shatter is its exit)
function M.play_destroys(card)
	W.sink_seen = true
	local tok = W.PRESS
	return tok ~= nil and card ~= nil and card.slatro_uid ~= nil and tok.destroyed[card.slatro_uid] == true
end
-- the decider of the evaluate_play event inside vanilla's tail (lovely press.tail): false until the reply has landed, then the mod's one play-accept body
-- (animation steps + emit + bookkeeping; native scoring is never an option), behind the Hook's / Tooth's events and the juice: vanilla's own order
function M.press_frame(tok)
	if not tok then return true end
	local gate = M.press_gate(tok)
	if gate == "wait" then return false end
	if gate == "cancel" or tok.rendered then return true end
	tok.rendered = true
	-- the Hook / Tooth events are ahead of this one in the queue: they have run, their reply-fed state is spent
	W.hook_uids = {}; W.moved_now = nil; W.press_totals = nil
	if F.play_accepted_render then
		F.play_accepted_render()
	else
		log.warn("[PLAY] no F.play_accepted_render: the play is refused, native scoring does not run")
		F.popup("CAN'T RENDER THIS PLAY", G.C.RED)
		S.PENDING_PLAY, S.INFLIGHT_UIDS = nil, {}
	end
	return true
end
-- the Hook's discard (Blind:press_play calls discard_cards_from_highlighted(nil, true)): the highlighted targets leave for the pile
function F.hook_move_highlighted()
	local cards = {}
	for _, c in ipairs(G.hand.highlighted) do cards[#cards + 1] = c end
	table.sort(cards, function(a, b) return a.T.x < b.T.x end)
	for i, c in ipairs(cards) do
		G.hand:remove_from_highlighted(c, true)
		set_mark(c, "slatro_dissolving")
		if c.ability then c.ability.discarded = true end
		move_hook_target(c, i * 100 / #cards)
	end
end

local function install_play_primitives()
	local pl = F.player
	if not (pl and type(pl.register_primitive) == "function" and pl.resolve) then return false end
	local BASIC_ANIMATION = setmetatable({}, { __index = pl.primitives }) -- reads (dissolve) fall through to the player's; writes stay here
	local function by_x(uids)
		local cards = {}
		for _, uid in ipairs(uids or {}) do
			local c = pl.resolve(uid)
			if c then cards[#cards + 1] = c end
		end
		-- vanilla's scoring_hand is sorted by T.x once the cards stand in G.play (state_events.lua:600), and G.play was filled in the hand's T.x
		-- order (:463): the order IS the play area's own card order. At emit time the cards are still travelling, so their T.x are mid-flight and
		-- tie or cross (the Vampire case sank the second card first): the area's index is the vanilla data, T.x only for a card not in it.
		local idx = {}
		for i, pc in ipairs((G and G.play and G.play.cards) or {}) do idx[pc] = i end
		table.sort(cards, function(a, b)
			local ia, ib = idx[a], idx[b]
			if ia and ib then return ia < ib end
			return ((a.T and a.T.x) or 0) < ((b.T and b.T.x) or 0)
		end)
		return cards
	end
	M.cards_by_x = by_x
	-- the un-highlight of the scoring cards, one per card (fork src/utils.lua:2354-2361: it sits inside the destroying-cards walk the per-call
	-- proxy answers, so it is the one row of the frame the mod still plays). The destroyed cards leave through native's own destroy effect animation.
	function BASIC_ANIMATION.sink(op)
		local cards = by_x(op.uids)
		for i, c in ipairs(cards) do M.play_group("sink_card", { card = c, percent = (i - 0.999) / (#cards - 0.998) }) end
	end
	function BASIC_ANIMATION.hook_discard(op) return hook_discard(op.uid) end -- false = no card moved: the owner plays no sound for it
	-- the vanilla status text of a created card (card.lua:1371, :2634, :2543, :2617, :3110) on the source card: "+1 Tarot" / "+1 Planet" / "+1 Spectral" / "+1 Joker", the kind read off the created card's center set
	function BASIC_ANIMATION.create_text(op)
		local a = op.anchor
		local card = pl.resolve(a and a.uid, a and a.slot)
		local ces = rawget(_G, "card_eval_status_text")
		if not (card and ces) then return end
		local msg, colour = M.create_text(op.key, op.style)
		if not msg then return end
		-- No juice here: primitives run at EMIT time, before any queued effect animation plays, so a direct juice_up made the joker twirl
		-- before its proc. card_eval_status_text juices the card itself inside its queued event (common_events.lua:907-930).
		ces(card, op.main and "jokers" or "extra", nil, nil, nil, { message = msg, colour = colour })
	end
	for name, fn in pairs(BASIC_ANIMATION) do
		if not pl.register_primitive(name, fn) then
			log.warn("[PLAY] could not register player primitive " .. name .. " (duplicate or refused)")
			return false
		end
	end
	return true
end

-- The "+1 <set>" message and its colour for a plain text op: the style table's words and the colour path the step's style names (Present.create_text), read off G.C.
function M.create_text(key, style)
	local center = G and G.P_CENTERS and key and G.P_CENTERS[key]
	local msg, path = Present.create_text(center and center.set, rawget(_G, "localize"), style)
	if not msg then return nil end
	if not path then return msg, nil end -- no colour named for the step: the status text's own default
	local colour = G and G.C
	for part in path:gmatch("[^%.]+") do colour = colour and colour[part] end
	return msg, colour
end

-- THE ACTIVE PLAY. ACTIVE = the facts of the one accepted play whose native call is about to be made; the call's header takes
-- them once (BB.play_eval, lovely/round.toml) and they are IN FLIGHT until the call returns. Every hook below answers BB.PASS / nil with
-- nothing in flight, so a call the mod did not arm runs the game's own lines.
function M.play_eval()
	local p = W.ACTIVE
	if not p then return nil end
	W.ACTIVE, W.FLIGHT = nil, p
	return p
end
function M.play_flight() return W.FLIGHT ~= nil end
function F.play_call_active() return W.ACTIVE ~= nil end
-- Blind:debuff_hand (evalplay.ep_blind): the boss's own take (the Arm's level, the Ox's money) is the reply's entries, played here, then
-- the blind's own wiggle; the answer is the reply's (a NOT_ALLOWED entry). A `check` call is the hand preview: never the mod's.
function M.play_blind(check)
	local p = W.FLIGHT
	if check or not p then return BB.PASS end
	p.raise("blind")
	local blind = G and G.GAME and G.GAME.blind
	if p.boss_take and blind and blind.wiggle then blind:wiggle() end
	return p.refused
end
-- Blind:modify_hand (evalplay.ep_modify): the totals after the boss's rule are the reply's BOSS_MODIFY entry (The Flint)
function M.play_modify(mult, chips)
	local p = W.FLIGHT
	if not p then return BB.PASS end
	if p.modify then return p.modify.mult, p.modify.chips, true end
	return mult, chips, false
end
function M.play_disarm() W.ACTIVE, W.FLIGHT = nil, nil end

-- The native call of ONE accepted play: the facts active, G.FUNCS.evaluate_play called once, each segment of the planned ops emitted when
-- the body reaches its site, the rest behind it. Raises (the caller's pcall is the failure path) when the hand cannot be shown.
function M.native_play(pl, segs, facts)
	local hands = G and G.GAME and G.GAME.hands
	local smods = PlayCore.game_walks()
	if not (facts.text and type(hands) == "table" and type(hands[facts.text]) == "table") then error("no native hand row for " .. tostring(facts.text), 0) end
	if not (facts.row and facts.base and facts.base_scoring and facts.round_score ~= nil) then error("the reply names no hand row / round score", 0) end
	if not (smods and G.FUNCS and type(G.FUNCS.evaluate_play) == "function") then error("no walk table / G.FUNCS.evaluate_play", 0) end
	local next_seg = 1
	local function emit_through(site)
		local last = PlayCore.INDEX[site]
		while segs.list[next_seg] and PlayCore.INDEX[segs.list[next_seg].site] <= last do
			local seg = segs.list[next_seg]
			next_seg = next_seg + 1
			pl.emit(seg.ops, { slice = true })
		end
	end
	local leaving, taken, done, misses = {}, {}, {}, {}
	-- a gate this hand should have passed / a walk name the proxy does not answer: said, and the next connect refuses (F.go_online_refusal)
	local checked, late = false, {}
	local function gate_missed(msg) F.lovely_gate_missed = F.lovely_gate_missed or msg; F.logln(msg); F.popup(msg, G.C and G.C.RED, 12) end
	local function miss_line(names) return "EVALUATE_PLAY READ AN UNANSWERED WALK NAME: " .. table.concat(names, ", ") .. " (smods version mismatch?)" end
	for _, d in ipairs(facts.destroyed) do if d.playing then leaving[d.uid] = d end end
	local loc = rawget(_G, "localize")
	local p = { text = facts.text, disp_text = loc and loc(facts.disp_text or facts.text, "poker_hands") or facts.disp_text or facts.text, scoring_hand = M.cards_by_x(facts.scoring),
		name_changes = facts.name_changes, row = facts.row, base = facts.base, base_scoring = facts.base_scoring, round_score = facts.round_score,
		refused = facts.refused, boss_take = facts.boss_take, modify = facts.modify, raise = emit_through }
	p.smods = PlayCore.smods_proxy(smods, {
		site = emit_through,
		held = function(area) return area ~= nil and area == G.hand end,
		total = function() return facts.total end,
		-- a read from one of the body's QUEUED closures lands after the check below has run: it is said when it happens, once per name
		miss = function(name)
			if not checked then misses[#misses + 1] = name
			elseif not late[name] then late[name] = true; gate_missed(miss_line({ name })) end
		end,
		-- the cards of `area` the reply's DESTROY entries name, in the area's own order, flagged the way the walk flags them (fork
		-- src/utils.lua:2378-2384): Glass (the pre-view's enhancement, else the game's own render test) shatters, the rest dissolve
		destroyed = function(area, list)
			for _, c in ipairs((type(area) == "table" and area.cards) or {}) do
				local d = c.slatro_uid ~= nil and leaving[c.slatro_uid] or nil
				if d and not taken[d.uid] then
					taken[d.uid] = true
					set_mark(c, "getting_sliced")
					set_mark(c, (d.glass or (ctx.shatters and ctx.shatters(c))) and "shattered" or "destroyed")
					list[#list + 1] = c
					done[#done + 1] = c
				end
			end
		end,
	})
	emit_through("press")
	W.ACTIVE = p
	local ok, err = pcall(G.FUNCS.evaluate_play)
	local entered = W.FLIGHT == p
	W.ACTIVE, W.FLIGHT = nil, nil
	-- the profile's and the run's most-played-hand counters (the Stats screen): the game's own function, once per accepted play, with
	-- the reply's hand. The body's own call of it is gated in flight (evalplay.ep_usage), so this is the one write.
	local usage = rawget(_G, "set_hand_usage")
	if usage then
		local uok, uerr = pcall(usage, facts.text)
		if not uok then log.warn("[PLAY] the hand-usage counters were not written: " .. tostring(uerr)) end
	end
	if not (ok and entered) then checked = true end -- the check below is not reached: a later read is still said
	if not ok then error(err, 0) end
	if not entered then error("the active call never reached the game's evaluate_play body", 0) end
	emit_through("tail")
	for _, d in ipairs(facts.destroyed) do
		if d.playing and not taken[d.uid] then -- not standing in a playing-card area: the generic effect animation, said
			log.info("PLAYER_RESIDUAL play_destroy uid=" .. tostring(d.uid) .. " not in a played / held area")
			pl.emit({ { p = "dissolve", uid = d.uid, glass = d.glass or nil, entry = d.entry } }, { slice = true })
		end
	end
	if #done > 0 then
		-- the game's destroy events are unmarked: the one mod event behind them lets go of the marks (the flags stay on the cards, the game's)
		qe(Event({ trigger = "immediate", blocking = false, func = function() M.forget_marks_of(done); return true end }))
	end
	for _, op in ipairs(segs.late) do log.info("PLAYER_RESIDUAL play_late p=" .. tostring(op.p) .. " entry=" .. tostring(op.entry)) end
	-- the body gates this hand must have passed, and every name the body used that the proxy does not answer: said, and the next connect refuses
	local seen = {}
	for _, id in ipairs(facts.refused and Check.EP_REFUSED or Check.EP_SCORED) do seen[id] = true end
	local msg = Check.message(Check.runtime_missing(rawget(_G, "BBR_LOVELY"), seen, F.lovely_rt_done))
	if type(F.lovely_rt_done) == "table" then for id in pairs(seen) do F.lovely_rt_done[id] = true end end
	if not msg and #misses > 0 then msg = miss_line(misses) end
	checked = true
	if msg then gate_missed(msg) end
	pl.emit({}) -- the ONE drain of the hand, behind everything the call queued
end


W.install_play_primitives = install_play_primitives
end
