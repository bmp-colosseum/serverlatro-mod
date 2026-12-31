-- Part of lib/render/renderer.lua: using a held consumable. The game's call is made at the press; the server's reply decides.
--
-- Technical notes:
-- Covers press_use, the exit state, the reply's wait, and M.retire. Loaded by renderer.lua (called with S, F, ctx, M, W); the sell part
-- shares its lock and row helpers through W. Never runs the game's use_card body: vanilla's call is made at the press with its deciders
-- turned off, and the server's reply decides.
return function(S, F, ctx, M, W)
local log = ctx.log
local Core, ScreenAreas, ev = W.Core, W.ScreenAreas, W.ev
local move_card = W.move_card
local refuse, take_update = M.refuse, M.take_update

-- A consumable used mid-blind. The renderer owns it like play / discard: the action goes out, the card leaves its slot by move_card into
-- G.play, the reply's stream is rendered (F.render_use: no native use_card / use_consumeable body), the card dissolves, and the hand
-- follows the view (rebuilt fresh where an identity changed, created cards through the generic create op).
-- The server uid of a held card: ONLY the stamp rows.lua writes at build. An unstamped card has no identity here (no positional
-- guess): Screen areas.screen_area reads it as "other" and the legacy add-on answers. Screen areas.screen_area decides from this uid by lookup in the view.
local function held_uid(card)
	if card == nil or card.slatro_hidden then return nil end
	return card.slatro_uid
end

-- the 0-based index of the row `uid` names in a view's row list (nil when the view has no such row): the server's order, found by uid
local function row_index_by_uid(rows, uid)
	if uid == nil or type(rows) ~= "table" then return nil end
	for i, r in ipairs(rows) do if type(r) == "table" and r.uid == uid then return i - 1 end end
	return nil
end
M.row_index_by_uid = row_index_by_uid

-- The native input lock of a use / sell exit: native's use_card holds G.CONTROLLER.locks.use from the press to the last event
-- (button_callbacks.lua:2206 / :2299) and Card:sell_card holds locks.selling_card (card.lua:1913 / :1964); the renderer's bodies replace
-- both, so it holds the one lock itself from the press until the exit's LAST event. Any lock set stops the controller
-- (engine/controller.lua:192-194), so Next Round / reroll / buy cannot overlap the effect animation. action.lua's use_gate_watchdog releases a stuck
-- locks.use. The release is the last event of a straight line queued AFTER the stream it follows (never an event that waits for the stream
-- to drain: a queued blocking event waits on events queued behind it only if the stream is queued later, which this order never does).
local function wait_for_animation_exit_lock()
	local c = rawget(_G, "G") and G.CONTROLLER
	if c and c.locks then c.locks.use = true end
end
local function release_exit_lock()
	local c = rawget(_G, "G") and G.CONTROLLER
	if c and c.locks then c.locks.use = false end
end

-- Does the view still hold a hand the use can change? The round's, or an Arcana-style pack's dealt hand; the shop and the cash-out
-- have none, and syncing an empty hand there would build nothing and dissolve nothing but is a write with no subject.
local function view_has_hand(view)
	if type(view) ~= "table" then return false end
	if view.phase == "BLIND_ACTIVE" then return true end
	return type(view.openPack) == "table" and view.openPack.dealsHand == true
end

-- The use.* markers sit inside function bodies (lib/lovely_check.lua RUNTIME_IDS): a patch miss shows once the call's effect animation has run.
local function check_use_markers(seen)
	local chk = ctx.load_lib and ctx.load_lib("lib/lovely_check.lua")
	if not (chk and type(F.lovely_rt_done) == "table") then return end
	local msg = chk.message(chk.runtime_missing(rawget(_G, "BBR_LOVELY"), seen, F.lovely_rt_done))
	for id in pairs(seen) do F.lovely_rt_done[id] = true end
	if msg then F.logln(msg); F.popup(msg, G.C.RED, 12) end
end
M.check_markers = check_use_markers -- (the selecting-hand step's ids ask through the same check: step_markers)

-- Move the events `fn` queues (through the mod's queue) to sit right BEHIND `anchor`, the event that is running: a use's stream belongs
-- between vanilla's flight / delay / prefix and the tail vanilla queued at the press, and the reply is only in when the wait event completes.
-- The queue is the engine's own (EventManager:update walks it by index, so what sits behind the running event is handled next).
local function queue_behind(anchor, fn)
	local q = G and G.E_MANAGER and G.E_MANAGER.queues and G.E_MANAGER.queues.base
	if not q then return fn() end
	local n0 = #q
	local r = fn()
	local moved = {}
	for i = n0 + 1, #q do moved[#moved + 1] = q[i] end
	for i = #q, n0 + 1, -1 do table.remove(q, i) end
	local at = #q
	for i = 1, #q do if q[i] == anchor then at = i; break end end
	for k, ev2 in ipairs(moved) do table.insert(q, at + k, ev2) end
	return r
end

-- The exit sync of a use runs INSIDE vanilla's own last event of the use (the state restore of G.FUNCS.use_card's tail, the line lovely
-- packs.use_tail answers through the exit state's on_tail): the hand follows the view, the rows and money render. The hand's highlight is NOT touched: vanilla unhighlights only inside the conversion Tarots and the seal Spectrals (card.lua:1150, :1190; the stream's own game call), so a Planet leaves the selection raised and a destroyed card leaves it through CardArea:remove_card.
-- It is not an event of its own: an event queued where vanilla has none sits ahead of the restore and delays it. The lock is vanilla's:
-- its tail releases it on the next line.
local function use_sync(st)
	if st.synced then return end
	st.synced = true
	-- (the tail's dissolve marker sits in the event ahead of this one, and the usage marker in the event the game's usage count queues for
	-- a Tarot / Planet: both have run by now; st.usage_event only says whether that event exists, a diagnostic and never a decision)
	local seen = { ["use.body"] = true, ["use.dissolve"] = true, ["use.usage"] = st.usage_event or nil, ["packs.use_tail"] = true }
	check_use_markers(seen)
	-- st.view = the view the use was started for / the reply carried (captured, never the latest S.VIEW): a newer view renders itself
	local view = st.view
	if S.VIEW == view then
		if view_has_hand(view) then M.sync_hand(view and view.hand) end
		pcall(F.apply_view, view) -- the jokers + consumables rows follow the view
	end
	F.queue_money_render(view)
	if st.e then st.e.disable_button = nil end
end

-- The ONE wait of a use: a blocking event queued where vanilla's effect body would start (BB.use_body, behind the prefix, ahead of the tail).
-- It completes when the reply has landed; the effects then play behind it by the reply's stream (F.render_use), a refused use puts the card
-- back in its slot (vanilla's tail does not dissolve it: lovely use.dissolve), and the sync runs inside the tail's restore event (use_sync).
-- vanilla raises `using_consumeable` in G.FUNCS.use_card right after the effect body, ahead of the tail (button_callbacks.lua:2264). The press ran
-- that line with SMODS shadowed quiet (no reply yet), so the renderer raises it here, behind the use's stream and ahead of the tail: the jokers'
-- answers (Constellation, Glass Joker, Fortune Teller) come from the reply's entries of that context, the steps player skips them (Core.context_owned).
-- The raise is an event ONLY when the reply carries an answer of a raised context: vanilla has an event at this place only when a joker's own
-- branch queues one (card.lua:2706 / :2724 / :2730, plain game), and an unconditional one costs a frame ahead of the tail.
-- A consumable's own destroy raises remove_playing_cards from inside use_consumeable (card.lua pinned dump :1688, ahead of using_consumeable). The
-- jokers' MESSAGE entries of that context are stamped here (Core.CONTEXT.remove_playing_cards) so the player skips them, and the destroyed
-- cards are taken NOW, while their objects are still in the hand: context.removed is what Canio / Glass Joker count (is_face, shattered).
local function walk_use_prepare(st)
	local r = st.reply or {}
	if Core.stamp_raised(r.replay, { remove_playing_cards = true }) == 0 then return nil end
	local by_uid = {}
	for _, e in ipairs(r.replay or {}) do
		if type(e) == "table" and e.kind == "DESTROY" and e.origin == "CONSUMABLE" and e.targetUid ~= nil then by_uid[e.targetUid] = true end
	end
	local removed = {}
	for _, area in ipairs({ G.hand, G.play, G.deck }) do
		for _, c in ipairs((area and area.cards) or {}) do
			if c.slatro_uid ~= nil and by_uid[c.slatro_uid] then removed[#removed + 1] = c end
		end
	end
	return removed
end

local function use_answered(r)
	for _, e in ipairs(r.replay or {}) do
		if Core.context_claimed(e) then return true end
	end
	return false
end

local function walk_use(card, st, removed)
	local jc = F.joker_calc
	local r = st.reply or {}
	if not (jc and use_answered(r)) then return end
	-- vanilla's callout is an event the joker's own using_consumeable branch queues (card.lua:2706 / :2724 / :2730, plain game): it runs behind the use's
	-- body and its text event queues behind the tail. So the raise is ONE event at that place; the index lives only inside it
	-- The SMODS-booted game raises the context SYNCHRONOUSLY at the call site (button_callbacks.lua:2264, card.lua:1688), so the joker's callout is
	-- queued ahead of the tail's dissolve: the raise runs here, inside the wait's queue_behind, not in an event behind the tail.
	local began = jc.begin(r.replay, r.view, st.before, r.events)
	if began > 0 then
		if removed ~= nil then pcall(jc.raise, "remove_playing_cards", { removed = removed }) end
		pcall(jc.raise, "using_consumeable", { consumeable = card, area = card.from_area })
	end
	jc.finish()
end

local function queue_use_wait(card, st)
	if st.wait_queued then return end
	st.wait_queued = true
	local p
	-- blocking only while the reply is out: a wait the reply has already beaten (the usual case, the 0.2 delay is longer than the round trip)
	-- completes inside one pass without blocking, so the effects behind it run on the same pass, as vanilla's do with no wait at all
	-- (a completed blocking event holds the rest of its pass, engine/event.lua:184-188)
	p = Event({ trigger = "immediate", blocking = not st.landed, func = function()
		if not st.landed then return false end
		queue_behind(p, function()
			if st.accepted then
				M.retire(card) -- a retired card, not a real removal (no in-blind set_blind re-decision, no remove_from_deck)
				if st.cut then return end -- accepted, but the reply's continuation never ran: the card dissolves, nothing streams (cleaned up)
				local removed = walk_use_prepare(st)
				F.render_use(card, st.reply, st.before)
				walk_use(card, st, removed)
			else
				-- HOME is the area the press took the card out of, recorded in the exit state at the press (a held consumable: its row; a
				-- pack card: the pack row, packs_ops vanilla_use). A refused use brings the card back THERE, never to a hard-coded row.
				--   CLASS: a second, hard-coded copy of "where a refused card goes home" in a wait two callers share.
				-- No default: a press that recorded no home has nothing to put the card back to (warn, do nothing).
				local home = st.home
				if not home then
					if not card.removed then log.warn("[RENDERER] refused use: the press recorded no home area, card left as is") end
				elseif card.removed or card.area == home then
					-- gone, or already put home by the press's own fix the screen after the reply (a pack pick's: packs_press.lua emplaces it back)
				elseif card.area == G.play then
					move_card(G.play, home, 100, "up", card)
				else
					-- vanilla's use_card took the card out of its slot (area nil, button_callbacks.lua:2209-2215) and, with a pack open, its
					-- flight may have left it somewhere that is not G.play: a refused use brings it home from wherever it is
					-- (a nil area: vanilla's draw_card from the play area, the same one-call move as the other refusals)
					move_card(card.area or G.play, home, 100, "up", card)
				end
			end
		end)
		return true
	end })
	st.wait_ev = p
	F.bb_event(p)
end

-- The reply is in: the wait (if queued) stops blocking, the stream is spliced when it is handled.
local land_use = ctx.load_lib("lib/render/use_wait.lua") -- the one release, shared with shop_support and packs_press

-- vanilla's G.FUNCS.use_card for a held consumable, CALLED at the press (the same call a pack pick makes, lovely/packs.toml): the flight,
-- delay(0.2), the prefix of Card:use_consumeable (the hand display clear) and the tail are vanilla's, queued now. The deciders are off at
-- the source for this call (lovely/use.toml): the effect body (BB.use_body: the wait above) and a refused use's dissolve. The game's usage
-- count runs where vanilla runs it (its two immediate events are part of vanilla's queue); its one deciding write is off while online.
local function vanilla_use(card, st)
	local use = G and G.FUNCS and G.FUNCS.use_card
	if not use then log.warn("[RENDERER] no G.FUNCS.use_card to call"); return false end
	local pe = { config = { ref_table = card, button = "use_card", slatro_pack_call = true, slatro_pack_exit = st } }
	local set = card.config and card.config.center and card.config.center.set
	st.usage_event = (set == "Tarot" or set == "Planet") or nil -- misc_functions.lua set_consumeable_usage queues its event for these two only
	card.slatro_use_press = st
	st.home = card.area -- home = the row the press takes the card out of (a held consumable: G.consumeables), as packs_ops records the pack row
	local ok, err = pcall(use, pe)
	card.slatro_use_press = nil
	if not ok then log.warn("[RENDERER] native use_card failed: " .. tostring(err)) end
	check_use_markers({ ["use.press"] = true })
	return ok
end

local function press_use(e, card)
	if G.play and G.play.cards[1] then return end
	if F.action_held() then
		F.wait_notice()
		if e then e.disable_button = nil end
		return
	end
	if not S.CONN then log.warn("[RENDERER] no connection to the server: the use is not sent"); return refuse(e, "no connection to the server") end
	local uid = held_uid(card)
	local idx = row_index_by_uid(S.VIEW and S.VIEW.consumables, uid)
	if idx == nil then
		log.warn("[RENDERER] use: this card is not a consumable the server lists: refused, native use does not run")
		return refuse(e, "this card is not in the server's consumables")
	end
	F.logln("[RENDER] phase owned: use (held consumable " .. tostring(uid) .. " at " .. tostring(S.VIEW and S.VIEW.phase) .. ")")
	local targets, hand_rows, by_uid = {}, (S.VIEW and S.VIEW.hand) or {}, {}
	for _, row in ipairs(hand_rows) do if row.uid ~= nil then by_uid[row.uid] = true end end
	for _, hc in ipairs((G.hand and G.hand.highlighted) or {}) do
		local u = hc.slatro_uid
		if u ~= nil and by_uid[u] then targets[#targets + 1] = '"' .. tostring(u) .. '"' end -- JSON strings
	end
	local pre_view = S.VIEW
	-- the exit state vanilla's call carries (plain data): `cancelled` keeps the pack-tail gate off it, the reply fills reply / before / landed
	local st = { press = true, cancelled = true, landed = false, accepted = false, refused = false, e = e, view = pre_view }
	st.on_tail = function() use_sync(st) end -- vanilla's restore event asks the exit state (lovely packs.use_tail -> BB.pack_tail)
	-- A row vanilla keeps live and refuses at the press (pressRefusal: Ankh on a full joker row, Card:check_use, card.lua:1581-1588):
	-- the press is sent with NO start, so the card never leaves its slot; the refusal is shown by the reply hook point (lib/refusals.lua).
	local held_row = S.VIEW.consumables[idx + 1]
	if F.press_refused_row and F.press_refused_row(held_row) then
		F.action("useConsumable", ',"index":' .. idx .. ',"targets":[' .. table.concat(targets, ",") .. "]", function(r, why)
			if r and r.accepted then -- the server took it after all: the reply's view is the truth the rows are rendered from
				take_update(r.view)
				pcall(F.apply_view, r.view)
				if e then e.disable_button = nil end
				return
			end
			refuse(e, "use " .. tostring(F.fail_text(r) or why), r)
		end, { e = e, card = card, label = "useConsumable", still_valid = function() return S.ONLINE == true end })
		return
	end
	F.action("useConsumable", ',"index":' .. idx .. ',"targets":[' .. table.concat(targets, ",") .. "]", function(r, _, pre)
		-- (the started record's k runs on an ACCEPTED reply only: a refusal or no reply goes to `fix the screen after the reply`)
		M.stats.uses = (M.stats.uses or 0) + 1
		st.before = pre or pre_view
		take_update(r.view)
		F.logln("renderer: use -> server consumable " .. idx .. " targets=" .. #targets)
		st.reply, st.accepted, st.view = r, true, r.view
		land_use(st)
	end, {
		e = e, card = card, label = "useConsumable", before = function(v) return v end,
		-- vanilla's use_card at the press: the card's flight to G.play, delay(0.2), the prefix and the tail are queued now, in vanilla's order
		start = function() vanilla_use(card, st) end,
		-- Only "still online" decides whether the stream is rendered; WHERE the card sits is animation (a pack open, vanilla's flight, a
		-- moved area) and never turns the server's accepted reply into a refusal (usepack: the Sun used with a pack open).
		still_valid_started = function() return S.ONLINE == true end,
		moved_on = function(r, rec) return F.moved_on_take_update(r, rec) end,
		-- the ONE release of the wait on every way the record ends (action.lua cleanup): an accepted reply that found native moved on (k never
		-- runs), a throw inside k / fix the screen after the reply, a stage / run drop, leaving. Only the BLOCKING stops; an outcome the reply did not carry in here is a
		-- refusal for the card (it goes home, the tail does not dissolve it) and the server's view is what the rows are rendered from.
		--   CLASS: the wait's release lived at the end of k / fix the screen after the reply, so every exit that skipped or cut one froze the event queue.
			-- The outcome is the REPLY's (cleaned_up(accepted, reply)), never how far k got: an accepted reply whose k was skipped or cut
			-- finishes as accepted (st.cut: the card is retired and dissolves, no stream) and S.VIEW is made the reply's, which the tail's
			-- use_sync renders the rows from. No reply (drop, leave) keeps the refused look.
		cleaned_up = function(accepted, r)
			if not st.accepted then
				if accepted then
					st.accepted, st.cut = true, true
					if type(r) == "table" and r.view then pcall(F.view_take_update, r.view); st.view = r.view end
				else
					st.refused = true
				end
			end
			land_use(st)
		end,
		undo_press = function(r, why)
			-- a refusal or no reply: the wait completes, the card goes back to its slot behind the flight it already made (the stream never plays,
			-- vanilla's tail does not dissolve it) and the hand / rows follow the view the reply carried (take in: the one screen fixer)
			-- (the reply's view is taken in, and a phase change out of the blind answered AFTER this repair, by the action funnel, lib/action.lua process)
			F.logln("renderer: use refused: " .. tostring(F.fail_text(r)))
			if not (type(r) == "table" and r.presented) then F.popup("CAN'T: " .. string.upper(tostring(F.fail_text(r))), G.C.RED) end
			st.refused = true
			if type(r) == "table" and type(r.view) == "table" then st.view = r.view end -- the refusal reply's view, when it carries one
			land_use(st)
			if e then e.disable_button = nil end
		end,
	})
end

-- A card the server removed or the renderer retires leaves WITHOUT native's remove_from_deck: no in-blind set_blind re-decision
-- (from_quantum), and no center remove_from_deck callback / h_size / d_size write over the view's numbers (added_to_deck cleared, so
-- Card:remove skips it). The server's numbers arrive in the view (take in, the counter sync); the card only plays its exit.
-- (A built joker is the exception: it leaves through Card:remove_from_deck's view-owned shim, lovely/run.toml run.view_remove_from_deck.)
function M.retire(card)
	if not card then return end
	if card.slatro_view_owned then return end -- a built joker leaves through remove_from_deck's view-owned shim (run.view_remove_from_deck): vanilla's one queued event
	card.from_quantum = true
	card.added_to_deck = false
end

M.press_use = press_use

-- A consumable used mid-blind (or anywhere screen_areas.lua says `use`) is the renderer's press_use: the native use_card body never runs.
-- G.FUNCS.use_card is gated at its header (lovely/packs.toml packs.use_card); this is the OUTERMOST add-on (registered
-- last), asked before consumables.lua's own use_card add-on, which it falls through to with BB.PASS. The decision is screen_areas.lua's, by
-- the pressed card's uid in the view.
-- the answers of lovely/use.toml (a held consumable's press CALLS vanilla's use_card; the exit state `st` is plain data, press_use):
-- use.press runs vanilla's use_consumeable where vanilla's call ran (its prefix first); use.body is where the effect body would start,
-- the reply's stream waits behind the ONE blocking wait queued there
function M.use_press(card, st, area)
	card:use_consumeable(area or card.from_area)
	queue_use_wait(card, st) -- (a no-op once use.body queued it; a use_consumeable that returned before the body still waits)
end
function M.use_body(card)
	local st = card.slatro_use_press
	if type(st) == "table" then queue_use_wait(card, st) end
end

function M.use_add_on(e)
	local card = e and e.config and e.config.ref_table
	if e and e.config and e.config.slatro_pack_call then return BB.PASS end -- vanilla's own call (press_use's, a pack pick's)
	if card and card.area == G.consumeables and card.ability and card.ability.consumeable
		and ScreenAreas.screen_area("use_card", S.VIEW, S.ONLINE, held_uid(card)) == "use" then
		return press_use(e, card)
	end
	return BB.PASS
end

W.held_uid, W.view_has_hand, W.wait_for_animation_exit_lock, W.release_exit_lock = held_uid, view_has_hand, wait_for_animation_exit_lock, release_exit_lock
end
