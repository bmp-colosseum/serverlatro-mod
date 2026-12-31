-- Takes in each new view from the server and updates the screen files from it. Also runs the per-frame tick.
-- Never compares the game's own state with the server; the screen files are the only writers.
--
-- Technical notes:
-- Owns F.bb_event, the blind-start counter fill (write_server_blind_start_counts), the phase gate (lib/fix_screen_all.lua), the
-- actions fill, and apply_server_writes / apply_view. The game is never compared with the server here: the lib/render modules are the
-- only writers of native state (D6a2: every phase fact is the view's). M.tick runs from the Game.update frame hook.
-- Shape: `return function(S, F, ctx) ... return M end`; see lib/transport.lua for the conventions.

return function(S, F, ctx) --@wrap
local log, ServerDriven, messages, FixScreenAll = ctx.log, ctx.ServerDriven, ctx.messages, ctx.FixScreenAll --@wrap
local ScreenAreas = ctx.load_lib("lib/render/screen_areas.lua") --@wrap
local M = {} --@wrap

-- Every deferred event the mod queues goes through here (not G.E_MANAGER:add_event directly): the `slatro` mark is how
-- F.bridge_events_pending tells the mod's own work from native's.
function F.bb_event(ev, queue, front)
	ev.slatro = true
	ev.handy_never_modify = true -- every event of the mod's is played as written: a mod that rewrites queued events (delays, blocking) leaves it alone
	return G.E_MANAGER:add_event(ev, queue, front)
end
-- The completion marker of a mod-initiated NATIVE write (a sell's dissolve, a Tag:yep pop, ease_dollars / ease_ante / ease_chips):
-- the native events those queue are unmarked, so the mod queues one `slatro` event right behind them. The event manager runs a
-- queue in order, so the sentinel runs only after the native events queued before it, and F.bridge_events_pending sees the mod's
-- own marker until then (no native queue state is read). Call it right after the native call. Returns true when it was queued.
-- nonblocking: the marker costs no hand-off frame (a blocking event holds the rest of its pass even when complete, engine/event.lua:185); it still waits
-- behind every blocking event above it (blockable), so it completes only after them and the queue behind it runs on vanilla's frames.
function F.bb_sentinel(queue, nonblocking)
	if not (G and G.E_MANAGER and Event) then return false end
	F.bb_event(Event({ trigger = "immediate", blocking = not nonblocking, func = function() return true end }), queue)
	return true
end
-- The mod's own idle report (the renderer's scene_built hands it to the headless harness; never a decision input): is any event the
-- mod queued still waiting in the event manager's queues? An event native dropped (a cleared queue) is no longer there, so it never
-- holds idle forever. It is also the cleanup's timing gate (lib/render/cleanup.lua): it reads only the mod's own `slatro` mark, never native state.
function F.bridge_events_pending()
	local queues = G and G.E_MANAGER and G.E_MANAGER.queues
	for _, q in pairs(queues or {}) do
		for i = 1, #q do
			local e = q[i]
			if type(e) == "table" and e.slatro == true and e.complete ~= true then return true end
		end
	end
	return false
end
-- The Almanac draft the server is waiting on ({ante, choices}) or nil: a read of the view, never a copy. The draft screen (its own
-- leaf) renders from this and answers with the almanacPick intent.
function F.almanac_offer(view)
	return view and view.almanacOffer or nil
end
-- Blind-start counters (source blind.counts): native's new_round() assigns hands_left / discards_left from
-- G.GAME.round_resets.{hands,discards}, and the boss's set_blind takes its share from the same numbers (The Water eases every
-- discard away, The Needle round_resets.hands - 1). Nothing else in the mod writes those two fields (a bought joker's and a
-- voucher's deciders are off), so they are fed here with the server's round base (messages.blind_start_counts of the select's reply),
-- from the run.new_round_wait gate: the line before native's assignment, with the reply in hand (lib/hooks/blind.lua). Native
-- then shows the server's numbers from the first frame of the blind and its boss eases the server's amount; the counter write
-- queued behind (F.queue_counter_sync, after_set_blind) lands on the same numbers.
function F.write_server_blind_start_counts(counts)
	pcall(function()
		if not (S.ONLINE and type(counts) == "table" and G and G.GAME and G.GAME.round_resets) then return end
		local rr = G.GAME.round_resets
		if type(counts.hands) == "number" then rr.hands = counts.hands end
		if type(counts.discards) == "number" then rr.discards = counts.discards end
		ServerDriven.hit("blind.counts")
		log.dev("BLIND", "blind-start counters fed: hands=" .. tostring(counts.hands) .. " discards=" .. tostring(counts.discards))
	end)
end

-- THE PHASE FULL SCREEN FIX GATE. Every hook whose native action only makes sense in one server phase asks
-- lib/fix_screen_all.lua (pure) whether native may go ahead, and obeys:
--   ok     -> true: native proceeds.
--   action -> the server is one transition behind: send it (proceed / ...), re-ask with the phase the server
--             answers with; true only if that answer is `ok`. The caller's native action waits for the reply.
--   block  -> false: native does NOT act; a visible message says why and a one_press button is re-activated `e`.
-- Never "keep" a mismatched run and let native play it alone (the 2026-10-17 capture: a Next Round the
-- server never got, then a whole blind of `play: no server response`). Leaving the shop is the normal path of
-- its own action, so only the unusual outcomes are tagged [RESYNC]; a deliberate block always is.
-- The tail of a gate that sent an action: apply the reply `r` (nil = no reply) and decide again.
-- Returns the new decision and the server phase after.
local function gate_after_send(native_action, before, d, r, go)
	local after = before
	if r and r.accepted and r.view then
		after = r.view.phase
		-- Next Round: the server only OFFERS the next blind on the way out (RunSchedule.leaveShop: shop-exit effects such as Perkeo's
		-- copy, then startBlind). The blind-start grants (Cartomancer's tarot, Ceremonial Dagger, Riff-raff, Marble) are raised by
		-- enterBlind at Select, so they ride the SELECT reply's stream (test/blind_start_grant_spec.lua). The proceed reply's rows are
		-- therefore the rows to show; nothing is held back or copied from the pre-leave view.
		if native_action == "leave_shop" then
			-- a proceed reply that carries a stream (Perkeo's Negative copy + its message) plays through the event player,
			-- the ONE money author, planned server-vs-server from the pre-proceed view; its drain applies the reply's own view
			-- once (the copy rows are in it). No stream -> the view is taken in here and the caller's apply renders it.
			local pre_view = S.VIEW
			-- a leave that reacts (Perkeo) runs vanilla's toggle_shop NOW, its walk answered from this reply: the player voices what is left
			local walked = go and go.on_reply and go.on_reply(r) or nil
			local vr = walked or r
			local voiced = type(F.voice_reply) == "function" and F.voice_reply(vr, r.view, pre_view, { only_stream = true })
			if not voiced then
				-- no stream (or a leave that reacts: the walk's copy is made from this view's rows when its event runs). The rows are the
				-- newest server view's own, never a copy kept from an older view (CLASS: a second copy of the server's rows drifts).
				local took = F.view_take_update(r.view)
				if not took then after = S.VIEW and S.VIEW.phase or after end -- stale: the newer view's phase decides
			end
		else
			local took = F.view_take_update(r.view)
			if not took then after = S.VIEW and S.VIEW.phase or after end -- stale: the newer view's phase decides
		end
		if after == "RUN_WON" or after == "RUN_LOST" then S.RUN_LIVE = false end -- run over: the next Select opens a fresh run
		if native_action == "leave_shop" and before == "SHOP" then
			F.logln("next round -> server proceed (phase=" .. tostring(after) .. ")")
		else
			F.logln(string.format("[RESYNC] %s: server phase %s -> sent %s -> server phase %s",
				native_action, tostring(before), d.action, tostring(after)))
		end
		return FixScreenAll.decide(native_action, after), after
	end
	F.logln(string.format("[RESYNC] %s: server phase %s -> sending %s FAILED: %s", native_action, tostring(before), d.action, F.fail_text(r)))
	return { kind = "block", reason = F.fail_text(r), say = string.upper(F.fail_text(r)) }, after
end

-- The verdict: true = native proceeds; false = blocked (message shown, the one_press button re-activated).
local function gate_verdict(native_action, before, after, d, e)
	if d.kind == "ok" then return true end
	F.logln(string.format("[RESYNC] %s BLOCKED (server phase %s -> %s): %s", native_action, tostring(before), tostring(after), d.reason))
	F.popup(FixScreenAll.message(native_action, d), G.C.RED)
	if e then e.disable_button = nil end
	return false
end

-- The gate: k(ok) (true = native proceeds, false = blocked and already reported). When the server is already in step k runs at once; when an action is needed it is HELD (lib/action.lua)
-- and k runs from the action step with the verdict. Returns false (k never called) when another action is held.
-- LATENCY L10: the optional 4th argument `go` lets a caller start native's step at the press: { start, still_valid_started, repair }.
-- Only a gate that SENDS an action can start (one already in step has nothing in flight to start against). A started gate runs
-- go.start in the send frame (the input lock is released at once), calls k(ok, true) when the reply cleanups (native already took
-- its step, so k must not take it again), and runs go.undo_press(r) exactly once on a refusal / no reply / moved-on, or when the
-- verdict turns out false (an accepted reply the gate blocks, e.g. RUN_LOST): then go.undo_press(r, "verdict") runs AND k(false, true)
-- still runs (k takes native's step only on ok and not started, so it does nothing), and the reply's view is rendered once HELD
-- clears (F.resolve_later runs it on the next action step).
-- Every other caller keeps today's held prelude.
function F.fix_screen_all_gate_async(native_action, e, k, go)
	local before = S.VIEW and S.VIEW.phase
	local d = FixScreenAll.decide(native_action, before)
	if d.kind ~= "action" then k(gate_verdict(native_action, before, before, d, e)); return true end
	local iopts = { e = e, label = native_action }
	local started = false
	if go and go.start then
		iopts.optimistic, iopts.still_valid_started, iopts.undo_press = true, go.still_valid_started, go.undo_press
		iopts.moved_on = go.moved_on or function(r, rec) return F.moved_on_take_update(r, rec) end
		iopts.start = function() started = true; go.start() end
	end
	local began = F.action(d.action, "", function(r)
		local d2, after = gate_after_send(native_action, before, d, r, go)
		local ok = gate_verdict(native_action, before, after, d2, e)
		if started and not ok then
			if go.undo_press then pcall(go.undo_press, r, "verdict") end
			local view = r and r.view
			if view then
				F.resolve_later(function()
					if S.VIEW == view then pcall(F.apply_view, view) end -- (a newer view renders itself)
				end)
			end
		end
		k(ok, started)
	end, iopts)
	return began ~= false
end

-- ODDS (full-state L6b). Native's "1 in N" tooltips and every roll site read G.GAME.probabilities.normal as the
-- NUMERATOR (card.lua:746-882 and common_events.lua:2592-2683 for the text; Steamodded's get_probability_vars,
-- src/utils.lua:2704, multiplies it in for the SMODS-routed tooltips). The server's numerator (Oops! All 6s doubles it)
-- is VIEW.facts.probabilityNumerator, so the tooltip number is written straight from it. The native ROLLS no longer
-- depend on this number: the "probability.rolls" switch off (serverlatro.lua) wraps SMODS.pseudorandom_probability, the one
-- function every vanilla roll site routes through under Steamodded, and makes it fail while online -- native never
-- destroys a glass card / procs a Lucky the SERVER did not (server outcomes arrive via steps + hand render + money).
-- FALLBACK: when that wrap did not install (no Steamodded probability function), the old route stays -- zero the
-- numerator so every roll fails, at the known cost of "1 in X" tooltips reading 0. Restored on leave_competitive.
function F.render_odds(view)
	view = view or S.VIEW
	local g = G and G.GAME
	if not (view and g and g.probabilities) then return end
	local reg = ServerDriven.registry["probability.rolls"]
	local want
	if reg and reg.installed then
		local facts = view.facts
		want = facts and facts.probabilityNumerator
		if type(want) ~= "number" then return end -- an older server: native's own number stands, the rolls are still switched off
	else
		want = 0
	end
	if g.probabilities.normal ~= want then g.probabilities.normal = want end
end

-- LAST TAROT/PLANET: native decides whether The Fool is usable (card.lua:1555) and renders its tooltip
-- (common_events.lua:2660) from G.GAME.last_tarot_planet. The server's record is VIEW.facts.lastTarotPlanetUsed, so it is
-- written straight from it. The wire omits the field when the server has no record, so "none" is the field absent from a PRESENT facts
-- table; a view with no facts table at all is not a full view, says nothing about the record, and writes nothing (an absent table is
-- never read as "none"). This feed is the ONLY writer while online: native's own write
-- inside set_consumeable_usage is a no-op then (lovely/use.toml use.usage), for a held use and a pack pick alike.
ServerDriven.register("consumables.last_tarot", { kind = "write_server_value", target = "G.GAME.last_tarot_planet",
	desc = "The Fool's usability and tooltip read the server's last Tarot/Planet (facts.lastTarotPlanetUsed)" })
function F.render_last_tarot(view)
	view = view or S.VIEW
	local g = G and G.GAME
	if not (view and g) then return end
	local facts = view.facts
	if type(facts) ~= "table" then return end -- not a full view: the record is unknown here, not empty
	local want = facts.lastTarotPlanetUsed
	if type(want) ~= "string" then want = nil end
	-- CLASS: a server key written into a native table without the native-key boundary (messages.native_key); native looks it up in
	-- G.P_CENTERS (common_events.lua:2660), so a key the two sides spell apart (c_hierophant vs c_heirophant) read as "None".
	if want then want = messages.native_key(want) end
	g.last_tarot_planet = want
	ServerDriven.hit("consumables.last_tarot")
end

-- RUN COUNTERS: native renders the Handy / Garbage / Speed Tag payout text from G.GAME.hands_played, unused_discards and
-- skips (tag.lua:550-554). Nothing native counts them while online, so the text read $0 while the server paid the real
-- amount. The server's counters are facts.handsPlayedTotal / unusedDiscards / blindsSkipped; they are written straight in.
ServerDriven.register("run.tag_counters", { kind = "write_server_value",
	target = "G.GAME.hands_played, unused_discards, skips, ecto_minus, starting_deck_size, interest_amount, interest_cap, consumeable_usage_total, hands[x].played / played_this_round, current_round.hands_played / discards_used",
	desc = "every native run counter the screen reads comes from the server (facts / counters): Handy / Garbage / Speed Tag text, Fortune Teller, Run Info's played column, Supernova / Card Sharp / Obelisk, JokerDisplay; the cash-out interest row reads its rate and cap" })
-- CLASS: a run counter the screen reads (vanilla loc_vars, Run Info, JokerDisplay) had two writers or none: native code that moved it
-- (play / discard / use / new_round) next to a feed, or native code switched off with no feed. Now the server's view is the ONLY writer
-- while online: the feed writes it absolutely each sync, and every native write is gated off at the source (lovely/counters.toml,
-- use.toml use.usage, press.toml press.tail_counters); no reader routes around it (compat/jokerdisplay.lua had an UNFED list for it).
-- Each pair below is { native table field, the server's value } and is written only when the server's value is a number.
local USAGE_FIELDS = { "tarot", "planet", "spectral", "tarot_planet", "all" }
local USAGE_MESSAGES = { tarot = "tarot", planet = "planet", spectral = "spectral", tarot_planet = "tarotPlanet", all = "all" }

-- G.GAME.consumeable_usage_total (misc_functions.lua:1196-1206): Fortune Teller's text reads .tarot (card.lua:743).
local function write_server_usage_total(g, facts)
	local u = facts.consumableUsageTotal
	if type(u) ~= "table" then return end
	g.consumeable_usage_total = g.consumeable_usage_total or {}
	for _, f in ipairs(USAGE_FIELDS) do
		local n = u[USAGE_MESSAGES[f]]
		if type(n) == "number" then g.consumeable_usage_total[f] = n end
	end
end

-- G.GAME.hands[display].played / .played_this_round (state_events.lua:574-575): Run Info's Played column (UI_definitions.lua:3069),
-- Supernova, Card Sharp, Obelisk and the most-played-hand tallies read them. The server keys a row by HandType name; the display
-- name (the native key) comes from the view's handLevelRows.
local function write_server_hand_plays(g, view, facts)
	if type(facts.handPlays) ~= "table" or type(view.handLevelRows) ~= "table" or type(g.hands) ~= "table" then return end
	local display = {}
	for _, row in ipairs(view.handLevelRows) do if type(row) == "table" then display[row.hand] = row.display end end
	for _, p in ipairs(facts.handPlays) do
		local h = type(p) == "table" and g.hands[display[p.hand]] or nil
		if h then
			if type(p.played) == "number" then
				h.played = p.played
				-- Run Info's Poker Hands page lists a hand only once it is `visible` (UI_definitions.lua:3043, :1512). Vanilla sets
				-- it in evaluate_play (state_events.lua:578) off the NATIVE hand; a hand the server has counted as played is shown
				-- from the server's count, so a rebuilt native table (reconnect, joined mid-run) cannot hide it. Never hides one.
				if p.played > 0 then h.visible = true end
			end
			if type(p.playedThisRound) == "number" then h.played_this_round = p.playedThisRound end
		end
	end
end

-- ROUND-TARGET SLOTS: the game keeps Idol / Mail-In / Ancient / Castle's target in G.GAME.current_round.{idol,mail,ancient,castle}_card and
-- reads it from every card that names it (collection, tooltip, a card with no server row of its own) and from JokerDisplay's own
-- definitions. The native reset that rolled them is off while online (lovely roundend.toml); the server's rolled value is written here.
-- Which slot a row feeds is the server's `target.nativeSlot`; no joker key is read.
ServerDriven.register("run.target_slots", { kind = "write_server_value", target = "G.GAME.current_round.{idol,mail,ancient,castle}_card",
	desc = "server joker rows' target.nativeSlot -> the native round-target slot every card and JokerDisplay reads; native resets stay off (lovely roundend.toml)" })
function F.render_target_slots(view)
	view = view or S.VIEW
	local cr = G and G.GAME and G.GAME.current_round
	if type(cr) ~= "table" then return end
	if messages.apply_target_slots(cr, view) then ServerDriven.hit("run.target_slots") end
end

-- The cash-out interest row's text ("{amount} per $5 ({amount*cap/5} max)", common_events.lua:1224) reads G.GAME.interest_amount and
-- interest_cap, which nothing native sets while online: the view's rate and cap (the ones the round-end payout used) are written in.
function F.render_run_counters(view)
	view = view or S.VIEW
	local g = G and G.GAME
	if g and view and type(view.interestAmount) == "number" then g.interest_amount = view.interestAmount end
	if g and view and type(view.interestCap) == "number" then g.interest_cap = view.interestCap end
	-- G.GAME.starting_deck_size: Erosion's JokerDisplay line counts the deck down from it (display_definitions.lua:1284); the server's
	-- number (deckStats.startingSize, the deck the run began with) is written whatever jokers are owned.
	if g and view and type(view.startingDeckSize) == "number" then g.starting_deck_size = view.startingDeckSize end
	-- this round's counters (state_events.lua:437 / :567): Delayed Gratification, Burnt Joker and JokerDisplay read discards_used
	local cr = g and g.current_round
	if cr and view and type(view.discardsUsed) == "number" then cr.discards_used = view.discardsUsed end
	if cr and view and type(view.handsPlayed) == "number" then cr.hands_played = view.handsPlayed end
	-- G.GAME.current_round.most_played_poker_hand (game.lua:1964): the boss text's first argument (Blind:set_text, blind.lua:58; The Ox's
	-- "Playing a #1# sets money to $0"). Native recomputes it at a boss's end (state_events.lua:129-137), switched off while online
	-- (lovely counters.most_played_*), so the server's stored hand (blindSelect.boss.textHand, RunState.storedMostPlayedHand: the one carrier,
	-- the same the select panels read, null on a PvP row and when there is no boss) is its one writer. The hand's native name is the view's own handLevelRows
	-- display; no boss key is read.
	local text_hand = view and type(view.blindSelect) == "table" and type(view.blindSelect.boss) == "table" and view.blindSelect.boss.textHand
	if cr and type(text_hand) == "string" and type(view.handLevelRows) == "table" then
		for _, row in ipairs(view.handLevelRows) do
			if type(row) == "table" and row.hand == text_hand and type(row.display) == "string" then
				cr.most_played_poker_hand = row.display
				break
			end
		end
	end
	local facts = view and view.facts
	if not (g and type(facts) == "table") then return end
	write_server_usage_total(g, facts)
	write_server_hand_plays(g, view, facts)
	if type(facts.handsPlayedTotal) == "number" then g.hands_played = facts.handsPlayedTotal end
	if type(facts.unusedDiscards) == "number" then g.unused_discards = facts.unusedDiscards end
	if type(facts.blindsSkipped) == "number" then g.skips = facts.blindsSkipped end
	-- G.GAME.ecto_minus (game.lua:1896, starts 1): Ectoplasm's text reads it (common_events.lua:2645) and its use bumps it
	-- (card.lua:1497). The native use is switched off while online, so it stayed 1 ("-1 hand size" on every Ectoplasm). The
	-- server counts the uses (facts.ectoplasmUses); the next one costs uses + 1, the same number the server applies.
	if type(facts.ectoplasmUses) == "number" then g.ecto_minus = facts.ectoplasmUses + 1 end
	ServerDriven.hit("run.tag_counters")
end

-- ---- fullstate-client L6c: the server's affordances as RENDER feeds -------------------------------------------------
-- The view's `actions` (and the per-row affordable / sellable / usable / pickable flags) say what the server will
-- accept now. The mod renders that as native button state and nothing else: a feed only ever WRITES the widget (it
-- reads the server's view, never a native table, to decide), it never blocks an action (the server still refuses,
-- the action hooks still act, the reconcilers still verify), and when the view carries no actions (an old server, a
-- non-owner view) native's own state stands untouched and one line says so. The native idiom is the can_* callback
-- family (button_callbacks.lua:2049-2161 and :55-60): `e.config.colour = G.C.UI.BACKGROUND_INACTIVE;
-- e.config.button = nil` greys a button, the callback itself re-runs every frame and re-enables it. A feed wraps the
-- callback (func-driven buttons) or writes the element once from apply_view (buttons without a callback).
local actions_absent_logged = false -- module-private: one "no actions" line per run

-- The server's ActionsView for the VIEW now, or nil (not online / none on the messages; says so once).
function F.actions_now()
	if not (S.ONLINE and S.VIEW) then return nil end
	local a = messages.actions_of(S.VIEW)
	if not a and not actions_absent_logged then
		actions_absent_logged = true
		F.logln("actions: the view carries none (old server or non-owner view): native button state stands")
	end
	return a
end

-- One row flag of the VIEW's `list` ("shop" | "vouchers" | "packs" | "jokers" | "consumables"), by 0-based index.
function F.row_flag_now(list, idx0, flag)
	if not (S.ONLINE and S.VIEW) then return nil end
	return messages.row_flag(S.VIEW[list], idx0, flag)
end

-- Grey a func-driven button the way its own can_* callback does (the callback re-evaluates next frame).
function F.button_grey(e)
	local bconf = e and e.config
	if type(bconf) ~= "table" then return end
	bconf.colour = G.C.UI.BACKGROUND_INACTIVE
	bconf.button = nil
end

-- A button that has no can_* callback (Next Round, Select, Skip): `enabled == false` greys it and stashes what it
-- was, `enabled == true` puts the stash back, nil leaves it alone. Idempotent; the stash is the mod's own marker.
function F.button_follow(e, enabled)
	local bconf = e and e.config
	if type(bconf) ~= "table" then return end
	if enabled == false then
		if bconf.button ~= nil then
			bconf.slatro_off = { button = bconf.button, colour = bconf.colour }
			bconf.colour = G.C.UI.BACKGROUND_INACTIVE
			bconf.button = nil
		end
	elseif enabled == true and bconf.slatro_off then
		-- restore only a control that still carries OUR grey; if native retired it since (blind_choice_handler,
		-- button_callbacks.lua:2697-2711 sets button = nil with its own colour), drop the stash and leave it retired
		if bconf.button == nil and bconf.colour == G.C.UI.BACKGROUND_INACTIVE then
			bconf.button, bconf.colour = bconf.slatro_off.button, bconf.slatro_off.colour
		end
		bconf.slatro_off = nil
	end
end

-- Every element under `root` (a UIBox or UIElement) whose button is `name`, live or greyed by button_follow.
-- The shop and blind-select ticks call this every frame, so it allocates nothing: one result table, one visited set and one
-- walker are reused. The result is only valid until the next call (every caller loops over it at once and never keeps it).
--   CLASS: perf (per-frame garbage from tables built per call).
local fb_out, fb_seen, fb_name, fb_n = {}, {}, nil, 0
local function fb_walk(node, depth)
	if type(node) ~= "table" or fb_seen[node] or depth > 16 then return end
	fb_seen[node] = true
	local bconf = node.config
	if type(bconf) == "table" and (bconf.button == fb_name or (bconf.slatro_off and bconf.slatro_off.button == fb_name)) then
		fb_n = fb_n + 1
		fb_out[fb_n] = node
	end
	if type(node.children) == "table" then
		for _, ch in pairs(node.children) do fb_walk(ch, depth + 1) end
	end
end
function F.find_buttons(root, name)
	for k in pairs(fb_seen) do fb_seen[k] = nil end
	for i = #fb_out, 1, -1 do fb_out[i] = nil end
	fb_name, fb_n = name, 0
	fb_walk(type(root) == "table" and (root.UIRoot or root) or nil, 0)
	fb_name = nil
	return fb_out
end

-- The apply_view pass: each owner module renders its own widgets from the same ActionsView.
function F.render_actions(view)
	if not messages.actions_of(view) then F.actions_now(); return end
	pcall(F.render_actions_hand, view)
	pcall(F.render_actions_shop, view)
	pcall(F.render_actions_blind, view)
end


-- F.apply_server_writes(view): the feeds that write server truth into native tables and the PvP HUD. It writes the last-used card, then
-- defers everything else while the event player voices a stream (a row render mid-stream IS the visible card swap; the player's own
-- drain applies the view once, behind its last effect_animation), then runs the list in order and logs `[FEEDS] manage_pvp_hud` right after the HUD
-- call. It does NOT set S.VIEW. Returns true when the list ran, false when it was deferred.
-- `with_rows` (apply_view only) interleaves the render modules' take in calls at their old positions: each module decides from the view's
-- phase owner (lib/render/screen_areas.lua) whether the view is its own, and is the ONLY writer of its rows (D6a: no legacy looks-like copy, no claim).
-- (events are logged by the action reply/fix_screen, which fetch the view -> not re-logged here to avoid dupes)
local function take_update_into(mod, fn, view)
	local m = F.render and F.render[mod]
	if not (m and type(m[fn]) == "function") then return end
	local okr, err = pcall(m[fn], view)
	if not okr then log.warn("[ADOPT] " .. mod .. "." .. fn .. " threw: " .. tostring(err)) end
end

function F.apply_server_writes(view, with_rows)
	if not (S.ONLINE and view) then return false end
	-- a plain scalar the native tooltip / usability reads: written at every adoption, never waiting for a stream's drain (the use's native
	-- write is off while online, so this feed is the field's only writer)
	--   CLASS: a display field fed only on a path that can be deferred -> fed on every adoption.
	pcall(F.render_last_tarot, view)
	if F.player ~= nil and F.player.active() then return false end
	local function row(mod, fn) if with_rows then take_update_into(mod, fn, view) end end
	pcall(F.render_odds, view)
	pcall(F.render_win, view)         -- G.GAME.won = facts.won (the win-ante Boss was beaten)
	pcall(F.render_run_counters, view) -- hands_played / unused_discards / skips = the server's (tag payout text)
	pcall(F.render_target_slots, view) -- the round-target slots (Idol / Mail-In / Ancient / Castle) every card reads
	row("rows", "apply")              -- jokers, consumables and slot limits
	row("shop", "take_update")              -- a shop slot the server added (Overstock) gets its card now
	pcall(F.render_phantoms, view)   -- the Nemesis's phantom jokers = VIEW.phantoms (own area, never G.jokers)
	row("tags", "take_update")              -- the held-tag row = the server's, in EVERY phase (owner-independent writer, lib/render/tags.lua)
	row("blind_select", "take_update")      -- the select tables = the server's
	row("packs", "take_update")             -- pack tags (Charm/...) open their free booster ON the select screen
	pcall(F.render_hand_levels)       -- keep native's hand levels, chips and mult (+ its pre-play preview) = the server's
	pcall(F.render_owned_vouchers)    -- G.GAME.used_vouchers = the server's redeemed vouchers
	pcall(F.render_boss_hand_rule)    -- The Eye / The Mouth hand memory = the server's bossStatus.handRule
	pcall(F.render_actions, view)     -- the server's affordances -> native button state (L6c; render only, never blocks)
	row("pvp_wait", "take_update")          -- the stood PvP blind's held hand
	-- native draw pile = the view's count (the renderer's one writer; it leaves the round-end, run-end and pack scenes their own piles)
	if with_rows then
		local rr = F.render and F.render.renderer
		if rr and rr.sync_pile then pcall(rr.sync_pile, view) end
	end
	pcall(function() if S.UI_MOD then S.UI_MOD.manage_pvp_hud(view, S.MATCH) end end) -- PvP HUD show/hide
	pcall(F.logln, "[FEEDS] manage_pvp_hud")
	return true
end

-- The ONE entry every server response funnels through: take in the view as S.VIEW and render it. Nothing is compared with native.
function F.apply_view(view)
	if not (S.ONLINE and view) then return end
	local took, now = F.view_take_update(view)
	if not took then return end -- a stale view (an older revision than the one held): the newer view is already rendered
	F.apply_server_writes(now, true)
end

ctx.on_leave(function() --@wrap
	actions_absent_logged = false
end) --@wrap

-- The frame tick: the server's affordances re-apply to widgets native rebuilt since the last apply (select screen, shop).
function M.tick(done) --@wrap
	if done and S.ONLINE and S.VIEW then pcall(F.render_actions, S.VIEW) end
	-- the screen-clean cleanup (lib/render/cleanup.lua): active at a break point, runs on a quiet frame run; a tick that arms nothing allocates nothing
	local cleanup = F.render and F.render.cleanup
	if cleanup then pcall(cleanup.tick) end
end --@wrap

M.test_exports = { --@wrap
	queue_money_render = F.queue_money_render,
	apply_view = F.apply_view, apply_server_writes = F.apply_server_writes,
	-- the connection-health + phase-full reconcile shell, driven against a fake socket / fake clock.
	link_tick = F.link_tick, check_messages_pushes = F.check_messages_pushes,
	fix_screen_all_gate_async = F.fix_screen_all_gate_async,
} --@wrap

return M --@wrap
end --@wrap
