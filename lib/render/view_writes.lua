-- Part of lib/render/renderer.lua: writes the server's numbers (hand total, counters, rows) into the game's display fields.
--
-- Technical notes:
-- Covers the hand total, counters and rows. Loaded by renderer.lua (called with S, F, ctx, M, W). Never answers a question from native
-- state: every number is the view's.
return function(S, F, ctx, M, W)
local log = ctx.log
local ScreenAreas = W.ScreenAreas
local ticks = W.ticks

-- `reply` (optional): the server's answer to the refused action. Its view, when it carries one, is the truth about the run: taken in BEFORE
-- the refusal is shown, so a refusal never leaves the screen on a view the server has moved past.
-- A REFUSED action whose reply view has LEFT THE BLIND (the opponent ended the PvP blind while the press was in flight: the push that
-- said so was left to "the reply", pvp_wait_core.decide in_flight, and the reply is a refusal). The transition is answered here, once,
-- server-vs-server: the view the press was sent against vs the view now held. Same funnel as a push (F.end_native_blind -> pvp_wait);
-- a stream a push staged meanwhile goes with it. Nothing happens when the blind is still on.
-- The stream of the round end: the one a push already staged, else the one a push still HELD behind the action carries (the wire puts the
-- opponent's push ahead of this reply, the held action keeps it unrouted). Either way it goes into roundend.enter, which is its ONE player;
-- the push's own release then finds the round end entered with its stream and stages nothing (match_push.lua, RE.round_entered).
local function left_blind(pre_view)
	local v = S.VIEW
	if type(pre_view) ~= "table" or type(v) ~= "table" or v == pre_view or not F.end_native_blind then return end
	local RE = F.render and F.render.roundend
	local held = RE and RE.after_animations_entries and RE.after_animations_entries() or nil
	local events = held ~= nil and RE.after_animations_events() or nil
	if held == nil then held, events = F.held_round_end_stream() end
	-- the round end lays the view behind its own marking; any other way out of the blind (a decided match) has it laid here
	if F.render.pvp_wait.takes_round_end(pre_view, v) ~= "round_end" then
		pcall(F.apply_view, v)
		pcall(M.write_view, v)
	end
	pcall(F.end_native_blind, pre_view.phase, v, pre_view, held, events)
end

-- Did the server's reply move the player OUT of the blind the press was sent in? Server-vs-server (the press-time view vs the reply's).
local PvpCore = ctx.load_lib("lib/render/pvp_wait_core.lua")
local IN_BLIND = { BLIND_ACTIVE = true, PVP_PENDING = true }
function M.blind_left(pre_view, view)
	return type(pre_view) == "table" and type(view) == "table" and IN_BLIND[PvpCore.phase_of(pre_view)] == true and not IN_BLIND[view.phase]
end

-- THE ONE ANSWER to a refused (or lost) action whose reply view left the blind (lib/action.lua process: the funnel every refused record passes
-- through, after the site's own repair has put its card / cards home). Queued behind the events the repair queued (FIFO: the cards are home
-- before the scene turns), run inline where there is no event manager.
--   CLASS: a refusal adopted the reply's view without answering the phase transition it carried, so the push that owned the transition
--   (held behind the action) saw "no change" and never ended the blind natively; each refusing site had its own copy of the answer.
function M.answer_refusal(pre_view)
	local function run() left_blind(pre_view); return true end
	if W.ev and G and G.E_MANAGER and rawget(_G, "Event") then W.ev("immediate", nil, run, { blocking = false }) else run() end
end

local function refuse(e, text, reply)
	-- (the reply's view was taken in by the action funnel, lib/action.lua process; a stale one took in nothing)
	F.logln("renderer: " .. text)
	if not (type(reply) == "table" and reply.presented) then F.popup("CAN'T: " .. string.upper(text), G.C.RED) end
	S.PENDING_PLAY = nil
	S.INFLIGHT_UIDS = {}
	if e then e.disable_button = nil end
end

-- Take in an accepted reply's view: the view is what the renderer renders from; the native hand-size cap and the hands counter are
-- render-target writes of the server's word.
-- THE HAND-SIZE TOTAL ("#held / total" under the hand, and the slots the hand spaces its cards over). One writer: the view, here.
-- Native's own deciders of that number (CardArea:change_size on the hand: The Manacle's set_blind / defeat / disable, the Juggle Tag, a
-- voucher, a joker's h_size) are switched off at their source while online (lovely/hand.toml hand.size_writer). Written where the
-- screen starts showing a hand for a view (M.deal), on a reply that leaves the round going (take in, M.write_view), behind my own hand
-- (M.hand_shown), by the round end's own effect_animation (roundend.lua write_back), and at the two effect animations native's own change_size calls moved it
-- when a blind starts: the blind's set (hooks/run.lua F.blind_set_hand_total) and each consumed tag's apply (M.write_hand_step).
-- What is written is the view's handSize as SMODS' `mod` (total = base + mod + one slot per Negative card IN the native hand, counted
-- by SMODS every frame, smods src/utils.lua handle_card_limit): a Negative card's slot shows when the card is in the hand, so the total
-- equals the view's handSlots whenever the hand on screen is the view's hand, and never counts a Negative card twice while it is still
-- on its way (the card_limit setter subtracts the Negative slots present at the WRITE, not at the read).
--   CLASS: the hand total had two writers (native change_size from native rules, the view at some replies only), so a blind's first
--   deal showed native's number (13 cards dealt under "13/7") until the first reply; the view is the only writer.
function M.write_hand_total(view)
	local cfg = G and G.hand and G.hand.config
	if type(view) ~= "table" or not cfg then return false end
	local lim = rawget(cfg, "card_limits")
	if type(view.handSize) == "number" and type(lim) == "table" and type(lim.base) == "number" then
		lim.mod = view.handSize - lim.base
		lim.total_slots = (lim.extra_slots or 0) + lim.base + lim.mod -- the label holds the number this frame (SMODS recomputes it per frame)
		lim.display_slots = math.max(0, lim.total_slots)
		return true
	end
	local n = view.handSlots or view.handSize -- no SMODS slot table (a plain rig): the plain field
	if type(n) ~= "number" then return false end
	cfg.card_limit = n
	return true
end

-- A STEP of the total on the way to the view's: the hand size a steps entry says the hand had AFTER the cue it voices (a consumed
-- tag's TAG_CONSUMED.handSize: 11 after the first Juggle Tag, 14 after the second), written when that tag is applied (hooks/run.lua
-- M.write_hand_step: both in one pass, like native's change_size calls) through the one writer above.
-- The number is the server's, off the entry; nothing is added up here and no native number is read. The view's own write still lands
-- where it always did (M.deal) and carries the same last value.
--   CLASS: a consequence the messages carried only as a final total could not be written by the cue that caused it -> each entry carries
--   the value after it, and its cue writes that value.
function M.write_hand_step(hand_size)
	if type(hand_size) ~= "number" then return false end
	return M.write_hand_total({ handSize = hand_size })
end

-- My own hand has been shown (the play hook's tail event, behind everything that hand queued): a round still going takes the view's
-- total now; a round the hand ended is the round end's to write.
function M.hand_shown()
	local v = S.VIEW
	if type(v) == "table" and ScreenAreas.phase_screen_area(v) == "round" then return M.write_hand_total(v) end
	return false
end

local function take_update(view)
	if type(view) ~= "table" then return end
	if not F.view_take_update(view) then return end -- a stale view (an older revision than the one held): the newer one's render-target writes stand
	pcall(F.log_events, view)
	-- a play's reply is taken in when it arrives, ahead of that hand's count-up: what the hand did to the hand size (the round it ended: The
	-- Manacle beaten, a Juggle Tag's round over) is written behind the hand (M.hand_shown, the play hook's tail event) or by the round end's
	-- own effect_animation (roundend.lua write_back), never ahead of the score that caused it.
	--   CLASS: a consequence of my own hand voiced when its reply arrives instead of behind that hand's presentation.
	if not (F.hand_showing ~= nil and F.hand_showing() == true) then M.write_hand_total(view) end
	local cr = G.GAME and G.GAME.current_round
	-- (not while a press's hands tick is still queued: ease_hands_played is RELATIVE, so an absolute write that lands ahead of it would be
	-- ticked again, N-2. The tick's own follow-up event writes the server's number once the tick has run: press_counter)
	-- (nor while a shop press's hands tick is queued, M.counter_tick: the tick shows the number at vanilla's effect animation)
	if cr and view.handsLeft and not W.hands_tick_pending and not ticks.held("hands") then cr.hands_left = view.handsLeft end
end

-- A shop press's counter cue (a voucher redeem, a joker buy, a sale): Core.counter_ticks. `press` = { before, view, refused }, the
-- press's own record of its two server views; the tick shows the server's number with vanilla's ease, at the place it is called from.
function M.counter_tick(kind, press)
	if not (S.ONLINE and Event) then return nil end
	return ticks.tick(kind, press)
end
function M.counter_cancel(press) return ticks.cancel(press) end

-- THE NUMBERS AND ROWS of an taken in view, for a path that takes in a view outside a scene render (an accepted action native had moved
-- on from, a Lab reply): money for every screen area whose screen shows the bankroll (not the round-end / run-end screens, which ease the
-- reward in themselves at the Cash Out click), and the held hand rows for the round screen area (M.sync_hand, the one hand screen fixer).
-- Called after F.apply_view by lib/action.lua complete() and lib/ui_lab_spawn.lua render_reply. The screen area is a read of the VIEW
-- (Screen areas.phase_screen_area); the shop scene is not re-run here (it resets G.STATE), the smallest screen area writers are. Deferred while the
-- event player voices a stream: its drain applies the view once. Returns the screen area it wrote for (nil: nothing).
function M.write_view(view)
	if type(view) ~= "table" or not S.ONLINE then return nil end
	if F.player ~= nil and F.player.active() then return nil end
	local who = ScreenAreas.phase_screen_area(view)
	if who == nil then return nil end
	if who ~= "roundend" and who ~= "run_end" and S.VIEW == view then pcall(F.render_money, "post_transaction") end
	if who == "round" then M.write_hand_total(view) end
	if who == "round" and type(view.hand) == "table" then pcall(M.sync_hand, view.hand) end
	return who
end

-- THE counter backstop (moved here from lib/sync.lua in D6a: the renderer is the one writer of the HUD counters). The server owns
-- discards_left and hands_left. Queued by the discard / play hooks AFTER native's action chain returns, so it is a non-blocking event
-- BEHIND native's own single animated decrement (ease_discard / ease_hands_played): native's ease lands first, then this writes the
-- server's number. It never runs ahead of the ease it would otherwise be double-counted with.
-- `opts` = { after_set_blind = true } is the blind-start form: ORDER-based, not time-based. Native's new_round assigns the counters in
-- one event and runs the boss's set_blind in that same event, which queues the boss's ease (blind.lua:180/184). So the event polls
-- (non-blockable) until current_round.used_packs is no longer the table it was when this was queued (new_round replaces it in that
-- assignment event), then queues the assert at the END of the queue, behind the ease. A cap of COUNTER_CAP_SECONDS asserts anyway.
-- Native is read only to time the render; every number comes from `view`.
local COUNTER_CAP_SECONDS = 5
local function counter_clock() return (G and G.TIMERS and G.TIMERS.REAL) or os.clock() end

function M.queue_counters(view, opts)
	pcall(function()
		if not (S.ONLINE and view and G and G.E_MANAGER and Event) then return end
		local function assert_counts()
			-- The numbers are always the LATEST server view's (S.VIEW), never the copy this was queued for: a push that lands between
			-- the reply and this event (the PvP blind start's update) is the server's current word, and no other writer runs for it.
			-- A newer view the round does not own (the shop, the round end) has its own scene writer: nothing is written here.
			local v = view
			if S.VIEW ~= nil and S.VIEW ~= view then
				if ScreenAreas.phase_screen_area(S.VIEW) ~= "round" then
					log.debug("counter write dropped: the newer server view is not a round view (queued for phase=" .. tostring(view.phase)
						.. ", now " .. tostring(S.VIEW.phase) .. ")")
					return true
				end
				v = S.VIEW
			end
			local cr = G.GAME and G.GAME.current_round
			if cr then
				if v.discardsLeft then cr.discards_left = v.discardsLeft end
				if v.handsLeft then cr.hands_left = v.handsLeft end
			end
			return true
		end
		if type(opts) == "table" and opts.after_set_blind then
			local cr = G.GAME and G.GAME.current_round
			local marker = cr and cr.used_packs
			local started = counter_clock()
			F.bb_event(Event({ trigger = "immediate", blocking = false, blockable = false, func = function()
				local now = G.GAME and G.GAME.current_round
				local ran = not now or now.used_packs ~= marker
				if not ran and counter_clock() - started < COUNTER_CAP_SECONDS then return false end
				F.bb_event(Event({ trigger = "immediate", blocking = false, func = assert_counts }))
				return true
			end }))
			return
		end
		F.bb_event(Event({ trigger = "after", delay = 0.6, blocking = false, func = assert_counts }))
	end)
end

-- The one statement of Card:remove_from_deck's body a view-owned card keeps that the player SEES (card.lua pinned dump :841-844): a joker with
-- discards leaves with vanilla's own ease_discard(-d_size), the HUD counter's ease and its attention pop at vanilla's effect animation. The registered
-- center carries no d_size (the content manifest has the words only), so the amount is the SERVER's own: the sale's reply view against the
-- view the sale was sent from (card.slatro_press, set at the reply), shown by the one view-fed counter tick (M.counter_tick): the counter
-- lands on the reply's number by construction. The round_resets write and every other number are the server's (they arrive in the view).
function M.view_remove_from_deck(card)
	local press = card and card.slatro_press
	if type(press) ~= "table" then return end
	card.slatro_press = nil
	M.counter_tick("discards", press)
end

M.refuse, M.take_update = refuse, take_update

end
