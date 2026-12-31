-- Part of lib/render/renderer.lua: dealing cards to your hand from the server's list, and the check that follows each new view.
--
-- Technical notes:
-- Covers stage_row, M.queue_draws and M.deal, plus the cleanup check that follows every view taken in. Loaded by renderer.lua (called with
-- S, F, ctx, M, W). Never reads a drawn card's identity; the hand it deals is the view's rows.
return function(S, F, ctx, M, W)
local log = ctx.log
local Core, ScreenAreas, Active, ev = W.Core, W.ScreenAreas, W.Active, W.ev
local native_uids, find_hand_card = W.native_uids, W.find_hand_card
local spend_pool_card, build_card, move_card = W.spend_pool_card, W.build_card, W.move_card

-- Module-private round state, reset through ctx.on_leave.
-- A card the blind's entry creates into the hand (Certificate) is the opening deal's follow-up, not part of it: its materialize op waits here
-- (M.defer_after_deal, called by the player's emit) and plays when the deal's last card has landed (vanilla first_hand_drawn, game.lua:3227-3230)
local after_deal_ops = {}
-- The creates INTO THE HAND of vanilla's first_hand_drawn context (Certificate): { taken, view, pre_view } from lib/calc.lua M.split_first_hand.
-- Vanilla's SMODS raises the context right behind the state flip to SELECTING_HAND; the deal below raises the same walk at the same place
-- (M.wait_for_animation_first_hand, called by the select's adoption). The cards are not part of the deal: their uids are undrawn until the walk makes them.
local first_hand = nil
local first_hand_pending = false -- the flip is done and the walk's cards are not yet made (the uid checks wait)
-- first_hand has ONE owner for the whole window: active (waiting for the flip) -> walking (flipped, events queued) -> cleared behind the walk's
-- own events. It is scoped to its blind: M.deal drops it when a deal for another blind arrives, so a dropped event queue cannot leak its uids.
W.resets[#W.resets + 1] = function() after_deal_ops = {}; first_hand = nil; first_hand_pending = false end
-- Each op keeps the view it came from. A deal consumes it only for a view of the SAME blind (server-vs-server: ante + blindKey); an op
-- from an earlier blind's view is dropped, never played into the next blind's hand.
local function blind_id(v) return v and (tostring(v.ante) .. ":" .. tostring(v.blindKey)) or nil end
function M.defer_after_deal(op) after_deal_ops[#after_deal_ops + 1] = { op = op, view = S.VIEW }; return true end
function M.wait_for_animation_first_hand(taken, view, pre_view) first_hand = { taken = taken, view = view, pre_view = pre_view } end

-- The hand rows the pile does NOT give a card for: cards on their way out (in flight) and the cards the blind's entry CREATES into the hand
-- (not drawn: nothing is spent from the pile for them). The deal and the pile's target both read this one set.
--   CLASS: two readings of "which hand rows are drawn from the pile": the deal skipped the created rows, the pile target counted them, so the
--   native pile sat one card above the server's for the rest of the run (Certificate).
local function undrawn_uids()
	local skip = {}
	for u in pairs(S.INFLIGHT_UIDS or {}) do skip[u] = true end
	for _, e in ipairs(after_deal_ops) do skip[e.op.uid] = true end
	if first_hand then for _, u in ipairs(first_hand.taken.uids) do skip[u] = true end end
	return skip
end
W.undrawn_uids = undrawn_uids
M.undrawn_uids = undrawn_uids

-- ---- the deal --------------------------------------------------------------------------------------------------------------

-- The rows of ONE draw, drawn the vanilla way. Staging (one pool card spent, the card built from the row, face-down ON the pile) happens
-- when the draw is queued, so every card is seen on the pile before its draw event runs, as vanilla's pile cards are; the draws are then
-- queued UP FRONT in one loop (common_events.lua draw_card: pile -> hand through the event queue, the card1 sound, the vibration, the flip on
-- arrival unless the row says face-down), one per card with vanilla's per-card argument (Core.draw_schedule = state_events.lua
-- draw_from_deck_to_hand's i*100/hand_space, sort on), behind one lead (`lead`, vanilla's delay(0.3)). One bookkeeping event rides behind the
-- last draw; it is not an effect_animation (non-blocking: vanilla has none between draws). drawing[uid] holds a row between its staging and the
-- bookkeeping so a second sync never draws it twice (`drawing`, declared at the top: module-private; a cleared event queue (a new run, the
-- menu, a match adoption) would strand its flags, so they reset on leave and at the start of every deal).
--   CLASS: the rows of a draw were chained one by one (each row built and queued by the previous arrival: a second scheduler beside
--   vanilla's event queue), so a card was never seen on the pile, the spacing and start of later cards and the re-sort of the hand drifted
--   from vanilla's for every draw; the rows are now all staged and queued at once.
local function stage_row(sc)
	if find_hand_card(sc.uid) then return nil end -- already there: never a second copy
	spend_pool_card() -- the pile shrinks by one per dealt card; an empty pile still deals the row (the server holds more)
	local card = build_card(sc, { dealt = true })
	if not card then
		log.warn("[RENDERER] could not build the card for " .. tostring(sc.uid))
		return nil
	end
	card.facing, card.sprite_facing = "back", "back" -- it leaves the pile face-down, as every pile card is
	if card.states then card.states.visible = true end
	card.slatro_drawing = sc.uid
	W.drawing[sc.uid] = true
	-- The card sits ON TOP of the pile, at the pile's own slot, from its first frame: a deck's emplace inserts at the FRONT (the pile's bottom),
	-- so the built card is moved to the end (the end is the top: vanilla draws from there) and its visible transform is snapped to the slot's, so
	-- it is seen ON the pile and leaves it only when its draw runs (vanilla's pile cards are the same: placed, still, then drawn).
	pcall(function()
		local d = G.deck
		d:emplace(card)
		for i, c in ipairs(d.cards) do if c == card then table.remove(d.cards, i); break end end
		d.cards[#d.cards + 1] = card
		if d.set_ranks then d:set_ranks() end
		if d.align_cards then d:align_cards() end
		if card.VT and card.T then card.VT.x, card.VT.y = card.T.x, card.T.y end
	end)
	return card
end

-- rows: the server rows to draw, in draw order. ctx = { view, over }. lead: seconds before the first draw (nil = none). then_ runs behind the
-- last draw. Returns the number of cards queued.
function M.queue_draws(rows, ctx, lead, then_)
	local staged = {}
	local view = (ctx and ctx.view) or S.VIEW -- fixed when the deal is queued, never re-read when its events run
	for _, sc in ipairs(rows) do
		if ctx and ctx.over and ctx.over() then break end -- the scene ended: its new screen area has the cards
		local card = stage_row(sc)
		if card then staged[#staged + 1] = card end
	end
	-- the first card to be drawn is the pile's TOP, the last one just under it (vanilla draws from the end of the pile, one card per event):
	-- stacked in reverse so every draw leaves from the top slot it would have in vanilla
	pcall(function()
		local d = G.deck
		local mine = {}
		for _, c in ipairs(staged) do mine[c] = true end
		local keep = {}
		for _, c in ipairs(d.cards) do if not mine[c] then keep[#keep + 1] = c end end
		for i = #staged, 1, -1 do keep[#keep + 1] = staged[i] end
		d.cards = keep
		if d.set_ranks then d:set_ranks() end
		if d.align_cards then d:align_cards() end
		for _, c in ipairs(staged) do if c.VT and c.T then c.VT.x, c.VT.y = c.T.x, c.T.y end end
	end)
	if lead and #staged > 0 then ev("after", lead, function() return true end) end
	-- SMODS' draw loop (state_events.lua draw_from_deck_to_hand) keeps its in-flight count (SMODS.cards_to_draw) and queues one slot-accounting
	-- event ahead of each card that carries card_limit / extra_slots_used (every playing card): that event is BLOCKING, so it costs the queue
	-- one frame per card, and vanilla's draws are 8 frames apart, not 7. The same count and the same per-card event are queued here, so the
	-- spacing is vanilla's by construction, not by a constant.
	local smods = rawget(_G, "SMODS")
	if smods then smods.cards_to_draw = (smods.cards_to_draw or 0) + #staged end
	for i, step in ipairs(Core.draw_schedule(#staged)) do
		local ab = staged[i].ability
		if smods and ab and (ab.extra_slots_used or ab.card_limit) then
			smods.cards_to_draw = smods.cards_to_draw + (smods.cards_to_draw < #G.deck.cards and (ab.extra_slots_used or 0) - (ab.card_limit or 0) or 0)
			ev("immediate", nil, function()
				smods.cards_to_draw = (smods.cards_to_draw or 0) - (ab.extra_slots_used or 0) + (ab.card_limit or 0)
				return true
			end)
		end
		move_card(G.deck, G.hand, step.pct, step.dir, staged[i], { sort = step.sort })
	end
	ev("immediate", nil, function()
		if smods then smods.cards_to_draw = math.max(0, (smods.cards_to_draw or 0) - #staged) end
		for _, card in ipairs(staged) do
			local uid = card.slatro_drawing
			card.slatro_drawing = nil
			if uid ~= nil then W.drawing[uid] = nil end
			M.stats.dealt[#M.stats.dealt + 1] = uid
		end
		M.cleanup_hand(view)
		return true
	end)
	-- SMODS' draw ends with TWO blocking immediates behind the last card (state_events.lua draw_from_deck_to_hand: the in-flight count, then
	-- the drawing context's calculate); a completed blocking event still holds the queue for the rest of that tick (engine/event.lua:181), so
	-- each costs one frame and whatever the caller queues next (the step to SELECTING_HAND, a pack's recall) runs two frames after the
	-- last draw, as in vanilla. The two events above and here are those two, by construction.
	--   CLASS: the mod's draw tail had fewer queue events than SMODS', so every step behind a deal (the play/discard buttons) ran frames early.
	ev("immediate", nil, function()
		if then_ then then_() end
		return true
	end)
	return #staged
end

-- Queue the deal of the view's hand, then the step to SELECTING_HAND. Returns the number of cards queued. Vanilla's order
-- (state_events.lua draw_from_deck_to_hand): delay(0.3), then one draw_card per card, each leaving the pile face-down and flipping up in the
-- hand. The rows chain (row i+1 is queued by row i's arrival, so the scene check runs at each row's own turn), so the step to SELECTING_HAND is queued behind the LAST draw.
function M.deal(view, opts)
	local hand = view and view.hand
	if type(hand) ~= "table" then hand = {} end
	-- A deal belongs to the scene it started in (the round, or a pack that shows the hand). Server-vs-server: the screen area of the view
	-- the caller dealt from against the screen area of the view now; once they differ (a PvP blind the opponent closed, a pack that shut) it is over.
	local owner0 = ScreenAreas.phase_screen_area(view)
	local function over()
		return S.ONLINE ~= true or S.VIEW == nil or ScreenAreas.phase_screen_area(S.VIEW) ~= owner0
	end
	if over() then -- the scene moved on before the deal began: its new screen area has the cards (no drop, no draw)
		M.stats.deals_abandoned = (M.stats.deals_abandoned or 0) + 1
		return 0
	end
	M.write_hand_total(view) -- the hand this deal fills is sized by the deal's own view (The Manacle, a Juggle Tag: the server's number)
	W.drawing = {} -- a deal starts from a cleaned up hand step: a flag stranded by a cleared queue dies here
	do
		local keep, id = {}, blind_id(view)
		for _, e in ipairs(after_deal_ops) do
			if e.view == view or blind_id(e.view) == id then keep[#keep + 1] = e end
		end
		after_deal_ops = keep -- anything from another blind is dropped
		if first_hand and not (first_hand.view == view or blind_id(first_hand.view) == id) then first_hand = nil end
	end
	local animation_steps = Core.deal_diff(hand, native_uids(), undrawn_uids()) -- in flight, plus the cards the blind's entry creates after this deal
	for _, uid in ipairs(animation_steps.drop) do
		local c = find_hand_card(uid)
		if c then F.hand_remove(c, "renderer: the server's hand no longer holds it") end
	end
	local n = #animation_steps.add
	local function finish()
		-- the blind's creates into the hand play behind the last card (queued here, ahead of the cleanup below)
		if #after_deal_ops > 0 then
			local ops = {}
			for i, e in ipairs(after_deal_ops) do ops[i] = e.op; e.op.after_deal = nil end
			after_deal_ops = {}
			local pl = rawget(F, "player")
			if pl and pl.emit and not over() then pcall(pl.emit, ops, { no_apply = true }) end
		end
		ev("immediate", nil, function()
			-- the scene ended under this deal: its new screen area has the cards, this deal is over
			if over() then M.stats.deals_abandoned = (M.stats.deals_abandoned or 0) + 1; return true end
			M.stats.uid_checks = M.stats.uid_checks + 1 -- server-vs-server: the native hand's uids against the view's, after every deal
			-- the cards the first_hand_drawn walk makes right behind the flip are not in the native hand yet (the walk raises below)
			local fh = first_hand
			if fh and fh.walking then fh = nil end -- a second finish for the same blind does not raise the walk again
			if fh then fh.walking = true end
			local have = native_uids()
			for _, u in ipairs(fh and fh.taken.uids or {}) do have[#have + 1] = u end
			if not Core.same_uids(have, view and view.hand) then
				M.stats.uid_mismatch = M.stats.uid_mismatch + 1
				log.warn("[RENDERER] native hand uids != view hand uids after a deal")
			end
			if G.STATE == G.STATES.DRAW_TO_HAND then
				G.STATE, G.STATE_COMPLETE = G.STATES.SELECTING_HAND, false
				-- vanilla's own call, in the same event that flips the state (game.lua:3419-3423): the boss's draw-time effect
				if G.GAME and G.GAME.blind and G.GAME.blind.drawn_to_hand then pcall(G.GAME.blind.drawn_to_hand, G.GAME.blind) end
			end
			M.cleanup_hand(view)
			-- vanilla's first_hand_drawn (SMODS better_calc.toml:1175-1190): raised once the state has flipped, by the jokers' own calculate
			-- and the active jokers' own juice_card_until loops start in that same raise (DNA card.lua:2864, Trading Card :2868), so a loop's
			-- 0.8 s cadence starts where vanilla's does: behind the last draw, not at the deal's queueing
			--   CLASS: the mod started a vanilla loop at the moment it QUEUED the deal where vanilla starts it when the deal's draws have run
			--   (SMODS draw_from_deck_to_hand queues the context's event BEHIND the draws), so every tick of the loop sat at another phase.
			local function arm() if Active.first_hand_drawn(view) then pcall(F.render_active_jokers, view) end end
			if fh then
				first_hand_pending = true
				ev("immediate", nil, function()
					first_hand_pending = false
					if over() then if first_hand == fh then first_hand = nil end; return true end
					local jc = F.joker_calc
					if jc then pcall(jc.first_hand_walk, fh.taken, fh.view, fh.pre_view) end
					arm()
					-- behind the walk's own events: the cards it made are in the hand by then, so the rows stop being skipped
					ev("immediate", nil, function() if first_hand == fh then first_hand = nil end; return true end)
					return true
				end)
			else
				arm()
			end
			return true
		end)
	end
	if n > 0 then
		M.stats.deals = M.stats.deals + 1
		M.stats.last_deal_view = view
		log.dev("DEAL", "renderer dealing " .. n .. " card(s) from the view")
		-- vanilla's order: the lead (state_events.lua delay(0.3)), then every draw queued up front (M.queue_draws); the step to
		-- SELECTING_HAND rides behind the LAST draw. Queued NOW (also for a caller that queues its own event next: the pack's recall),
		-- so the draws sit ahead of anything the caller queues after.
		M.queue_draws(animation_steps.add, { view = view, over = over }, 0.3, finish)
	else
		finish()
	end
	return n
end

-- The invariant after EVERY reply: once the event queue has drained and nothing is in flight, the native hand's uid MULTISET equals the
-- view's. Checked once per taken in view table (each reply installs a new one); a mismatch is counted and logged, never screen fixed after the reply here.
--
-- THE HAND AT REST FOLLOWS THE VIEW. A reply can change the held rows without a deal: a sold joker that held the hand size down (vanilla
-- draws at once, cardarea.lua:94-106 CardArea:change_size: delta > 0 in DRAW_TO_HAND / SELECTING_HAND draws `delta` cards), a card made
-- into the hand. Those rows are drawn by M.sync_hand, which only adds at rest; so the first cleaned up frame of every taken in view runs it
-- once when the hands differ, whichever path taken in the view and whatever the screen was doing when it arrived (a deal still running, a
-- sale's exit). A row staged on the pile for its draw (`drawing`) and a stream the event player is still voicing are in flight: the
-- check waits for them like it waits for a play.
--   CLASS: (4) the client moved on without rendering a reply's hand change: the refill was one-shot work of the reply's own path (lost
--   when that moment was not at rest), and the invariant was checked on the frame the view arrived, before the draw it caused had landed.
local checked_view, synced_view -- (view tables: every reply installs a new one, so neither needs a reset on leave)

-- THE one at-rest test of the hand, shared by cleaned_up_check (every taken in view) and the screen-clean cleanup's hand screen area (M.cleanup_full):
-- nil when nothing of the mod's is moving the hand, else the name of what is (mod-side bookkeeping only, never a native read):
--   inflight   a play is pending or a card is on its way out (S.PENDING_PLAY, S.INFLIGHT_UIDS)
--   first_hand the first_hand_drawn walk has not made its cards yet
--   drawing    a row is staged on the pile for its draw
--   stream     the event player is still voicing a stream
-- (a name per cause, in this order, so cleaned_up_check's per-cause skip counters keep their meaning)
local function hand_busy()
	if S.PENDING_PLAY or next(S.INFLIGHT_UIDS or {}) ~= nil then return "inflight" end
	if first_hand_pending then return "first_hand" end
	if next(W.drawing) ~= nil then return "drawing" end
	if F.player ~= nil and F.player.active ~= nil and F.player.active() then return "stream" end
	return nil
end
M.hand_busy = hand_busy

local function cleaned_up_check()
	local v = S.VIEW
	if v == nil or v == checked_view or v.phase ~= "BLIND_ACTIVE" then return end
	local sk = M.stats.cleaned_up_skips
	local busy = hand_busy()
	if busy == "inflight" then sk.inflight = (sk.inflight or 0) + 1; return end
	-- cleaned up = the hand step finished its own setup (native's STATE_COMPLETE, set by update_selecting_hand once the deal is done)
	if G.STATE_COMPLETE ~= true or G.STATE ~= G.STATES.SELECTING_HAND then sk.unsettled = (sk.unsettled or 0) + 1; return end
	if G.play and G.play.cards and #G.play.cards > 0 then sk.play = (sk.play or 0) + 1; return end
	if busy then sk[busy] = (sk[busy] or 0) + 1; return end
	if v ~= synced_view and not Core.same_uids(native_uids(), v.hand) then
		synced_view = v
		M.stats.cleaned_up_syncs = (M.stats.cleaned_up_syncs or 0) + 1
		M.sync_hand(v.hand) -- queues the draws (the rows are `drawing` from here); the check runs when they have landed
		return
	end
	checked_view = v
	M.stats.uid_checks = M.stats.uid_checks + 1
	M.stats.reply_checks = (M.stats.reply_checks or 0) + 1
	if not Core.same_uids(native_uids(), v.hand) then
		M.stats.uid_mismatch = M.stats.uid_mismatch + 1
		log.warn("[RENDERER] native hand uids != view hand uids after a reply: native=[" .. table.concat((function()
			local t = {}
			for _, u in ipairs(native_uids()) do t[#t + 1] = tostring(u) end
			return t
		end)(), ",") .. "] view=[" .. table.concat(Core.uid_list(v.hand), ",") .. "]")
	end
end
M.cleaned_up_check = cleaned_up_check

-- The screen-clean cleanup's hand screen area: this renderer's RECORD of the playing cards it drew (hand_cards.lua DRAWN) against the view's hand
-- uids, for the two areas the hand's cards stand in, G.hand and G.play. A recorded card the view's hand no longer lists is removed and
-- reported once ({ area = "hand" | "play", uid, key, why }); a card in G.play is only ever judged when the record says this renderer drew it.
-- The decision is Core.hand_leftovers: record-vs-VIEW by uid, never a native read of a card's centre / edition / base. Spares: the whole
-- screen area waits while a play is pending, a card is in flight, a draw is staged, the first_hand walk is open or the stream is voicing (hand_busy,
-- the one test cleaned_up_check shares); a card leaving natively (the mod's own dissolving mark, or removed) or in the player's drag is
-- spared one by one. A stream's destroy targets need no spare: the roundend staging is cleared before any break fires. A view with no hand
-- list decides nothing. A reordered hand (same uids) cleans nothing: removal is by uid, never position.
-- The record is read through the card's own slatro_uid (F.hand_restamp rewrites it, so no uid copy is kept). Gap: a hand card the legacy
-- hooks/hand.lua stamp path alone dresses (never built, converted or F.hand_create'd) is not in the record and is not cleaned.
-- (A consumable's target selection is not in this record: the cleanup shell already waits on a held action.)
--   CLASS: a hand/play card the server no longer holds stayed drawn; the hand renderer's record vs VIEW resolves it at a break point.
local function game_is_removing(c)
	return c.slatro_dissolving == true or c.removed == true
end

function M.cleanup_full(view)
	local out = {}
	if not (S.ONLINE and type(view) == "table" and type(view.hand) == "table" and G and G.hand and G.hand.cards) then return out end
	if hand_busy() then return out end
	local dragged = G.CONTROLLER and G.CONTROLLER.dragging and G.CONTROLLER.dragging.target or nil
	local cards, plain = {}, {}
	local function collect(area_name, area)
		for _, c in ipairs((area and area.cards) or {}) do
			if M.is_drawn(c) then
				cards[#cards + 1] = { area = area_name, uid = c.slatro_uid, leaving = game_is_removing(c), dragged = c == dragged }
				plain[#cards] = c
			end
		end
	end
	collect("hand", G.hand)
	collect("play", G.play)
	for _, i in ipairs(Core.hand_leftovers(view.hand, cards)) do
		local e, c = cards[i], plain[i]
		M.forget_drawn(c)
		if F.hand_remove then F.hand_remove(c, "cleanup: the hand renderer drew it and the view's hand no longer lists it")
		elseif c.remove then pcall(c.remove, c) end
		M.stats.strays = (M.stats.strays or 0) + 1
		out[#out + 1] = { area = e.area, uid = e.uid, key = c.slatro_rank ~= nil and (tostring(c.slatro_rank) .. tostring(c.slatro_suit)) or nil,
			why = "the hand renderer drew it and the view's hand no longer lists it" }
	end
	return out
end

-- Called once the cleanup module is loaded (serverlatro.lua install_hooks, after F.load_render_modules): the renderer installs before it.
function M.register_cleanup()
	local cleanup = F.render.cleanup
	if cleanup and cleanup.register then return cleanup.register("hand", M.cleanup_full) end
	return false
end
end
