-- Part of lib/hooks/scoring.lua: the play's rows, the money rendering, the create / discard / round-end stream helpers and the play ops.
-- Moved as-is from lib/hooks/scoring.lua. Loaded through ctx.load_lib; not a module (see bridge_files.parts).
-- The play state (SHOWING, the press, the marks, the hook tables) is on W, shared with the other parts and the parent.
return function(S, F, ctx, M, W)
local PLAY, PlayCore, Present, ServerDriven, log = W.PLAY, W.PlayCore, W.Present, W.ServerDriven, W.log

function M.play_rows(group, ctx)
	ctx = ctx or {}
	ctx.group = group
	return PLAY.build(nil, ctx, Present.fill)
end
local function play_rows_through_game_call(rows)
	for _, row in ipairs(rows) do
		local fn = F.game_call[row.game_call] -- the bootstrap's one adapter (def_game_call); a spec rig installs its own F.game_call
		if fn then fn(row) end
	end
end
function M.play_group(group, ctx)
	play_rows_through_game_call(M.play_rows(group, ctx))
end

local ScreenAreas = ctx.load_lib("lib/render/screen_areas.lua")

-- G12 / consumable money: the server's money after an action must reach native through native's OWN animated
-- ease (ease_dollars: the +$ popup and coin sound), and only AFTER native's own chain for that action has run --
-- never as a snap BEFORE it (native's ease_dollars then added the same $ again: a double count that only a
-- later fix the screen after the reply snapped back) and never skipped for an effect the mod cut (a held Hermit/Temperance never
-- runs natively, so native's money simply stayed behind). The event is queued AFTER the caller has handed the
-- action to native, so as a blockable event it runs once native's earlier blocking events are done, and it
-- computes its delta THEN (not at queue time), against whatever native has by that point. render_money("ease").
-- `view`: the view the caller's sequence is animating, taken NOW (the immediate call) and handed to the deferred event; S.VIEW is read
-- only here, when no caller passes one, never inside the event body (a newer push may have replaced it by then).
function F.queue_money_render(view)
	view = view or S.VIEW
	if G and G.E_MANAGER and Event then
		F.bb_event(Event({ trigger = "immediate", blocking = false, slatro_tag = "money_render",
			func = function() pcall(F.render_money, "ease", view); return true end }))
	else
		pcall(F.render_money, "ease", view)
	end
end

-- MONEY, single-sourced (the money.render fill from server): every dollars write goes through here, at one of
-- three explicit moments. Native's ease_dollars stays untouched -- it is the ANIMATION; these are
-- the truth points where the store value must equal the server's.
--   ease             -- native's own animated ease_dollars(server - native), run AFTER native's chain for an
--                       action (play/discard/consumable use); see F.queue_money_render. Never at the win: the
--                       server has already added the blind reward in winBlind, but natively that money arrives when
--                       the player clicks Cash Out (fed by the cash_out moment) and native's end_round pays its own
--                       end-of-round money first -- rendering anything early spoils the eval screen / double counts.
--   cash_out         -- fill from server the ITEMIZED server figures into current_round.dollars right before
--                       native eases them in (reward + per-hand/discard money + interest).
--   post_transaction -- after a buy/sell/reroll/redeem/open cleanups: set G.GAME.dollars DIRECTLY
--                       (HUD DynaText rebinds next frame); easing a delta mid-animation compounds.
-- JOKER CASH-OUT ROWS. Vanilla adds one row per joker that pays at round end (state_events.lua:1175-1182, Card:calculate_dollar_bonus
-- card.lua:1655). The server lists them in view.cashJokers ({uid, key, dollars}, joker order); the cash-out renders exactly that
-- list, never native calculate_dollar_bonus. Pure: entries without a nonzero numeric dollars are dropped.
function M.joker_rows(view)
	local out = {}
	local list = type(view) == "table" and view.cashJokers or nil
	if type(list) ~= "table" then return out end
	for _, j in ipairs(list) do
		if type(j) == "table" and type(j.dollars) == "number" and j.dollars ~= 0 then out[#out + 1] = j end
	end
	return out
end

function M.joker_rows_total(view)
	local sum = 0
	for _, j in ipairs(M.joker_rows(view)) do sum = sum + j.dollars end
	return sum
end

-- TAG CASH-OUT ROWS. Vanilla adds one row per tag that pays at the eval (Investment, tag.lua:115-127), after the joker rows
-- (state_events.lua:1177-1183). The server lists them in view.cashTags ({key, dollars}, order earned); pure, like joker_rows.
function M.tag_rows(view)
	local out = {}
	local list = type(view) == "table" and view.cashTags or nil
	if type(list) ~= "table" then return out end
	for _, t in ipairs(list) do
		if type(t) == "table" and type(t.dollars) == "number" and t.dollars ~= 0 then out[#out + 1] = t end
	end
	return out
end

function M.tag_rows_total(view)
	local sum = 0
	for _, t in ipairs(M.tag_rows(view)) do sum = sum + t.dollars end
	return sum
end

-- MONEY-CAP CASH-OUT (fu 44). On a money-capped deck (Oracle $75 / $100 / $150) the server credits the cash-out through
-- MoneyRules.credit, so its bankroll rises by LESS than the nominal rows (reward + hands + interest + comeback + joker rows +
-- tag rows such as Investment's $25). BMP applies
-- the cap inside ease_dollars and shows "MAX" (multiplayer-0.5.5 lovely/decks.toml:13-24 and :37). Pure helper, plain numbers
-- in and out: `view` is the server view. nominal sums the cash* fields present; credited is view.cashCredited, the server's
-- own count of what the cash-out credit actually added (counters.cashOutCredited, decoded by messages.lua; a current server
-- always sends it: while the cash-out window is open, what the Cash Out click will credit after the cap; after the click, what it credited; nil only from an older server). nil -> total = nominal and never capped (no MAX). Present -> total =
-- credited, capped = credited < nominal (credited above nominal cannot happen; it renders as is, uncapped).
function M.cashout_rows(view)
	local nominal = 0
	if type(view) == "table" then
		nominal = (view.cashReward or 0) + (view.cashHands or 0) + (view.cashInterest or 0) + (view.cashComeback or 0)
			+ M.joker_rows_total(view) + M.tag_rows_total(view)
	end
	local credited = type(view) == "table" and view.cashCredited or nil
	if type(credited) ~= "number" then
		return { total = nominal, nominal = nominal, capped = false }
	end
	return { total = credited, nominal = nominal, capped = credited < nominal }
end

-- What the cash-out should render: the server's credited amount when it reports one, else the nominal sum.
local function cashout_rendering(view)
	local r = M.cashout_rows(view)
	return r.total, r
end

-- `view`: the view this render belongs to. Read S.VIEW only here at entry when none is passed (an immediate top-level call); the body
-- below names no S.VIEW, so a render run late renders the view its sequence started with.
F.render_money = function(moment, view)
	local v = view or S.VIEW
	pcall(function()
		if not (S.ONLINE and v and G and G.GAME) then return end
		if moment == "ease" then
			-- (see F.queue_money_render) bring native to the server's money through native's own animated ease.
			if not v.money then return end
			local target = v.money
			-- NOT while the round-end module owns the phase (the win: view.phase SHOP with canSettleRound / canCashOut, the
			-- cash-out screen, a failed blind) or the run is over: the server's money there already holds the blind reward,
			-- which the roundend module eases itself at the Cash Out click (the cash_out moment). The decision is screen_areas.lua's,
			-- from the view alone: native's stage is never read.
			local screen_area = ScreenAreas.phase_screen_area(v)
			if screen_area == nil or screen_area == "roundend" or screen_area == "run_end" then return end
			local delta = target - (G.GAME.dollars or 0)
			if delta == 0 then return end -- native already got there by itself: nothing to render
			log.debug(string.format("money ease: native=$%s -> server=$%s (delta %s)", tostring(G.GAME.dollars),
				tostring(target), tostring(delta)))
			if rawget(_G, "ease_dollars") then ease_dollars(delta, true) else G.GAME.dollars = target end
			ServerDriven.hit("money.render")
		elseif moment == "cash_out" then
			if G.GAME.current_round and (v.cashReward or v.cashHands or v.cashInterest or v.cashComeback) then
				local native = G.GAME.current_round.dollars
				-- on a money-capped deck the credited (capped) amount, so native eases exactly to the server bankroll
				G.GAME.current_round.dollars = cashout_rendering(v)
				F.logln("cash_out -> server total $" .. tostring(G.GAME.current_round.dollars))
				log.dev("CASHOUT", "server reward=$" .. tostring(v.cashReward or 0) .. " + hands=$" ..
					tostring(v.cashHands or 0) .. " + interest=$" .. tostring(v.cashInterest or 0) ..
					" + comeback=$" .. tostring(v.cashComeback or 0) .. " = $" .. tostring(G.GAME.current_round.dollars) ..
					"  (native had $" .. tostring(native) .. ", new bankroll $" .. tostring(v.money) .. ")")
				ServerDriven.hit("money.render")
			end
		elseif moment == "post_transaction" then
			if not v.money then return end
			local native = G.GAME.dollars or 0
			if native ~= v.money then
				log.debug(string.format("money snap: native=$%s -> server=$%s (delta %s) [cashout reward=%s interest=%s]",
					tostring(native), tostring(v.money), tostring(v.money - native),
					tostring(v.cashReward), tostring(v.cashInterest)))
			end
			G.GAME.dollars = v.money
			ServerDriven.hit("money.render")
		end
	end)
end

-- Send the played indices to the server; return {score, chips, mult, accepted, rejection, handsLeft, hand}.
-- The final count-up totals are the FINAL_SCORE entry's running totals, found by kind (entries may follow it: destroys,
-- PRE_HAND, AFTER-phase messages); the last entry only when no FINAL_SCORE is present.
function M.final_totals(steps)
	if type(steps) ~= "table" or #steps == 0 then return nil, nil end
	for i = #steps, 1, -1 do
		local e = steps[i]
		if type(e) == "table" and e.kind == "FINAL_SCORE" then return e.runningChips, e.runningMult end
	end
	local last = steps[#steps]
	return last.runningChips, last.runningMult
end
-- (was: the LAST steps entry's running totals (read structurally now, not a
-- "take the last runningChips the regex sees" scrape).
-- Async (lib/action.lua): sends the playHand action and returns at once; `k(result)` runs from the frame step with the
-- scored result, or `k(nil, why)` when no reply can come. `opts` is the runner's (e, still_valid, moved_on, label).
-- Returns what F.action returns (false when another action is held: k is then never called).
function F.server_play(indices, k, opts)
	return F.action("playHand", ',"cards":[' .. table.concat(indices, ",") .. ']', function(r, why)
		if not r then return k(nil, why) end
		local v = r.view
		local chips, mult
		chips, mult = M.final_totals(r.replay) -- (parse_reply already logged it)
		return k({
			score = v and v.roundScore,
			chips = chips, mult = mult,
			accepted = r.accepted == true,
			rejection = r.rejection,
			reason = r.reason,
			handsLeft = v and v.handsLeft,
			hand = (v and v.hand) or {},
			view = v,
			replay = r.replay,
			events = r.events, -- the reply's WireEvents
			-- the held-card stream of a reply that ends the round: the play stream's money target is planned without it (M.play_money_view)
			roundEndReplay = r.roundEndReplay,
		})
	end, opts)
end

-- A DISCARD'S REACTIONS and the round end's held CREATEs. A discard's reply carries `steps`: HOOK_DISCARD entries at the head, then the
-- joker reactions and the Purple Seal Tarot, planned by F.player.animation_steps (pure: stream + the reply's view + the view the action was sent
-- against -> ops) and emitted synchronously (F.player.emit); G.E_MANAGER is the FIFO, so call order is effect animation order. Native G.* is a render
-- target here, never an input: a card is found by the uid the SERVER named. The round end's own stream is lib/render/roundend.lua's.

-- THE ONE CREATE RULE. A server CREATE step (ReplayEntry kind CREATE with targetUid + targetKey, any origin: a joker, a seal, ...)
-- becomes one create op: the card appears at its effect animation from the server's row (F.spawn_created, area by the VIEW row), with the
-- vanilla "+1 <set>" text on the source card (a joker's own sourceUid, else the card the step binds to). The stream carries a
-- CREATE only when the server made the card, so there is no capacity logic here: no CREATE = nothing drawn. A step that names
-- no target (a face-down joker's, or one the server does not stamp) is not a create op: the release fix the screen renders it.
function M.create_op(e)
	-- a COPY (Perkeo's copy of a consumable, DNA, Ankh) is the same server-made card on its own effect_animation
	if type(e) ~= "table" or (e.kind ~= "CREATE" and e.kind ~= "COPY") or e.targetUid == nil or e.targetKey == nil then return nil end
	return { op = "create", card_uid = e.cardId, src_uid = (e.origin == "JOKER" and e.sourceUid) or e.cardId,
		uid = e.targetUid, key = e.targetKey, rep = e.rep }
end

-- Every create of a stream, in stream order, plus the uids to hold: { ops = {...}, uids = {...} }.
function M.create_entrance(entries)
	local ops, uids = {}, {}
	if type(entries) == "table" then
		for _, e in ipairs(entries) do
			local op = M.create_op(e)
			if op then ops[#ops + 1] = op; uids[#uids + 1] = op.uid end
		end
	end
	return { ops = ops, uids = uids }
end

-- The uids a stream's CREATE entries name (the cards the row fixes the screen must leave to their effect animation).
local function create_uids(entries)
	return M.create_entrance(entries).uids
end

-- DOLLARS ORDER. Vanilla queues the money ease BEFORE the dollars popup: ease_dollars(d) then card_eval_status_text(card, 'dollars', d)
-- (state_events.lua:722-723 for a played card, :846-847 held in hand at the score, :222-223 held at the round end), so coin1 and the
-- "+$N" attention text come at the popup's start, not a popup later. The planner emits text, then ease (player.lua, shared with the
-- discard / use / rent streams, which this does not touch); this pure post-pass moves each DOLLARS entry's own money ease (not the
-- cleanup) in front of that entry's text. Returns a new list; every other op keeps its place.
function M.dollars_first(ops, entries)
	local out = {}
	for _, op in ipairs(ops or {}) do
		local e = type(op) == "table" and op.entry ~= nil and entries and entries[op.entry] or nil
		if type(e) == "table" and e.kind == "DOLLARS" and op.p == "ease" and op.counter == "dollars" and not op.cleanup then
			local at
			for j = #out, 1, -1 do
				local o = out[j]
				if o.entry ~= op.entry then break end
				if o.p == "text" then at = j; break end
			end
			if at then table.insert(out, at, op) else out[#out + 1] = op end
		else
			out[#out + 1] = op
		end
	end
	return out
end

-- The dollars a stream's own DOLLARS entries pay (the round-end steps's held Gold). PURE.
function M.entries_dollars(entries)
	local sum = 0
	for _, e in ipairs(type(entries) == "table" and entries or {}) do
		if type(e) == "table" and e.kind == "DOLLARS" and type(e.amount) == "number" then sum = sum + e.amount end
	end
	return sum
end

-- The reply view as the PLAY stream must see it: the round end's DOLLARS (held Gold) are already in view.money (the server applied
-- them in the same reply), but they are paid later, by the round-end stream behind the hand's end (vanilla state_events.lua:171-233
-- after the scoring), so the play's money cleanup targets the money WITHOUT them -- else it eases them at the play (money
-- expected=31 got=25 in the residual, an extra ease_dollars before the round end). Returns the view unchanged when the reply carries
-- no round-end DOLLARS; otherwise a shallow copy with money lowered. PURE.
function M.play_money_view(view, round_end_entries)
	local d = M.entries_dollars(round_end_entries)
	if d == 0 or type(view) ~= "table" or type(view.money) ~= "number" then return view end
	local out = {}
	for k, v in pairs(view) do out[k] = v end
	out.money = view.money - d
	return out
end

-- Animation steps one stream with the event player and emit it; then (behind the player's drain) let go of the holds it owed. Returns the
-- number of ops emitted, or nil when the player is not wired (nothing is played: the drain-less path renders from the rows).
-- `view` = the reply's own view, `pre_view` = the view the action was sent against; never read back from native.
local function play_stream(kind, entries, view, pre_view, uids, tail, cards, events)
	local pl = F.player
	if not (pl and pl.animation_steps and pl.emit) then return nil end
	local ops = (pl.animation_steps_carried or pl.animation_steps)({ kind = kind, entries = entries, events = {} }, view, pre_view)
	if cards then ops = M.interleave_discard_moves(ops, entries, cards) end
	local n = pl.emit(ops, { tail = tail, no_handoff = true })
	if uids and #uids > 0 then
		local function release() F.release_creates(uids) end
		if G and G.E_MANAGER and Event then
			F.bb_event(Event({ trigger = "immediate", blocking = false, slatro_tag = "steps_playback", func = function() pcall(release); return true end }))
		else
			release()
		end
	end
	return n
end

-- ONE MONEY AUTHOR per discard reply. When the event player voices the reply's steps it also eases the money: every DOLLARS effect animation by
-- its amount and a last cleanup to the reply view's number, planned from the pre-view's baseline. The discard hook's own queued money
-- render (F.queue_money_render, an ease to view.money computed against the live counter) would then pay the same dollars a second
-- time, so the hook drops it exactly when this says the player has the stream. No player, an empty steps, or no baseline money in
-- the pre-view: the render stays the author.
function F.player_voices(steps, pre_view)
	local pl = F.player
	if not (pl and pl.animation_steps and pl.emit) then return false end
	if type(steps) ~= "table" or #steps == 0 then return false end
	return type(pre_view) == "table" and tonumber(pre_view.money) ~= nil
end

-- A discard reply's playback (entry point 3): the reply's steps, HOOK_DISCARD entries at the head and the joker reactions and
-- Purple Seal Tarot after them, planned and emitted through the event player. `view` = the reply's view, `pre_view` = the view
-- the discard was sent against. Called from the discard hook BEFORE native's own discard chain is queued, so the steps's effect animations
-- sit ahead of native's draws in the event queue.
-- `tail` (optional) = the discard's own trailing effect animations, queued behind the stream's last op and ahead of its drain; it runs exactly once
-- (after the stream when nothing was emitted).
-- `cards` (optional) = the discarded cards in hand order, { uid, pct, move, card }: each card's trip to the pile is an op of the stream at
-- its place (M.interleave_discard_moves), as vanilla queues the loop (state_events.lua:399-428: that card's seal, its jokers, then its
-- draw_card). `move` false = the stream destroys it.
function M.interleave_discard_moves(ops, entries, cards)
	local idx = {}
	for i, c in ipairs(cards) do idx[c.uid] = i end
	local out, emitted = {}, 0
	local function flush(upto)
		while emitted < upto do
			emitted = emitted + 1
			local c = cards[emitted]
			if c.move then out[#out + 1] = { p = "discard", uid = c.uid, pct = c.pct } end
		end
	end
	for _, op in ipairs(ops) do
		local e = op.entry ~= nil and entries[op.entry] or nil
		local k = e and e.cardId ~= nil and idx[e.cardId] or nil
		if k then flush(k - 1) end -- the cards ahead of this card's own effect animations have left already
		out[#out + 1] = op
	end
	flush(#cards)
	return out
end

local function move_cards_direct(cards)
	local rr = F.render.renderer
	for _, c in ipairs(cards or {}) do
		if c.move and c.card and rr and rr.discard_card then rr.discard_card(c.card, c.pct) end
	end
end

function F.render_discard_steps(steps, view, pre_view, tail, cards, events)
	local ran = false
	local function once() if not ran then ran = true; if tail then tail() end end end
	if type(steps) ~= "table" or #steps == 0 then move_cards_direct(cards); once(); return 0 end
	local uids = create_uids(steps)
	if #uids > 0 then F.wait_for_animation_creates(uids) end -- the row fixes the screen leave them to their effect animation
	local n = play_stream("discard", steps, view or S.VIEW, pre_view, uids, tail and once or nil, cards, events)
	if n == nil then move_cards_direct(cards) end -- no player: the cards still leave
	once()
	if n == nil and #uids > 0 then F.release_creates(uids) end -- no player: render them from the rows
	return n or 0
end

-- THE ROUND END'S HOLD (the stream itself is played by the roundend module, lib/render/roundend.lua). The action runner
-- (lib/action.lua) and the push path (lib/hooks/match.lua) call this with the message's `roundEndReplay` (nil when it has none).
-- Staging only HOLDS the stream's CREATE uids back from the row fixes the screen (the consumable row must not spawn a Planet ahead of
-- its pass). A message with no stream never clears a hold; only a non-empty stream replaces it. The hold is released by
-- F.clear_round_end (roundend.lua once the stream has run, and on leave / a new blind from lib/hooks/run.lua).
function M.after_animations_round_end(entries)
	if type(entries) == "table" and #entries > 0 then
		-- the Planets this stream makes are the stream's: the consumable row must not spawn them ahead of their pass
		local uids = create_uids(entries)
		W.held_creates = #uids > 0 and uids or nil -- outlives the stream's drain: the release of these uids is owed until it has run
		F.wait_for_animation_creates(uids)
	end
	return W.held_creates ~= nil
end
F.after_animations_round_end = M.after_animations_round_end

-- Drop the stream and let go of EVERY hold unconditionally (a blind change, a match adoption, a resume: a queued release may have
-- been dropped with the event queue, and nothing of a dead stream may stay held), rendering the cards from the server's rows.
function M.clear_round_end()
	local any = F.creates_held()
	if W.held_creates or any then
		W.held_creates = nil
		F.release_creates()
	end
end
F.clear_round_end = M.clear_round_end

-- THE PLAY'S STREAM, played by the event player. play_frame (below, reached through
-- F.play_accepted_render from the renderer) animation step lists the reply's steps ONCE (F.player.animation_steps: stream + the reply's own view + the view
-- the play was sent against), then CALLS the game's own G.FUNCS.evaluate_play with the reply's facts active: the frame
-- (the scoring cards rising, the hand name, the holds, the total, the round-score ease, the clear, the per-play bookkeeping) is that
-- function's own lines, its deciders answered by lovely/evalplay.toml from the facts, and the planned ops are emitted in ordered runs at
-- the sites its SMODS walks would have run (lib/render/play_core.lua: play_facts, play_segments, smods_proxy). The per-op choices of the
-- reply's own entries are lib/effect_animations/play.lua's `rewrite`; M.play_ops binds its shell hook points.
local REWRITE_DEPS = {
	dollars_first = function(ops, entries) return M.dollars_first(ops, entries) end,
	warn = function(msg) log.warn(msg) end,
	kind_style = Present.kind_style,
}
function M.play_facts(entries, view, pre_view, opts) return PlayCore.play_facts(entries, view, pre_view, opts) end
-- The planned ops of one played hand, rewritten and cut by site. Returns segments (PlayCore.play_segments), facts.
function M.play_ops(ops, entries, view, pre_view, opts)
	local facts = PlayCore.play_facts(entries, view, pre_view, opts)
	return PlayCore.play_segments(PLAY.rewrite(ops, entries, facts, opts, REWRITE_DEPS), entries, facts), facts
end
-- PURE alias of the play frame's helper (lib/effect_animations/play.lua owns it).
function M.joker_juice_anchor(e) return PLAY.joker_juice_anchor(e, Present.kind_style) end

-- The redraw after a play is vanilla's own chain: native's update_draw_to_hand event and smods' blocking redraw trigger both run, every

W.create_uids = create_uids
end
