-- Part of lib/hooks/tags.lua: the Orbital list, the one tag builder, the hand steps a consumed tag leaves, the tag ops and the held-tag row's screen fix.
-- Moved as-is from lib/hooks/tags.lua. Loaded through ctx.load_lib; not a module (see bridge_files.parts). Shared state is on W.
return function(S, F, ctx, M, W)
local log, messages, ScreenAreas, BlindCore, RV, verdict = W.log, W.messages, W.ScreenAreas, W.BlindCore, W.RV, W.verdict
local colour_of_style, tag_pop_colour, spend_tag, entry_of, mark_spent = W.colour_of_style, W.tag_pop_colour, W.spend_tag, W.entry_of, W.mark_spent
local tag_sentinel, finish_passed = W.tag_sentinel, W.finish_passed

--   entry for keeps vanilla's "[Poker Hand]" placeholder with the roll switched off (BB.orbital_tag_hand) and is counted as a miss.
-- While a build runs, the server's Orbital list is ARMED (module-private, set around that one constructor call only): the Orbital
-- constructor itself, at the one place vanilla's Tag:set_ability asks (lovely round.orbital_tag -> BB.orbital_tag_hand -> F.orbital_take_entry),
-- takes the NEXT entry of counters.heldOrbitalHands, in held order. The mod never picks which tag is the Orbital one: only a constructor that
-- reaches that line takes an entry, so a non-Orbital tag built in the same row takes none.
--   arm = { hands = the server's list, cursor = how many entries are already taken, took = this constructor took one }

-- PURE. How many entries of the server's Orbital list the tags already built hold: the ledger rows that took an entry, are not removed, are not
-- spent and are still held by the view the list came from (a multiset on the key, so a tag the view no longer holds is not counted). The next
-- Orbital constructor takes entry cursor + 1.
function M.orbital_cursor(rows, held_keys)
	local want = {}
	for _, k in ipairs(held_keys or {}) do want[k] = (want[k] or 0) + 1 end
	local n = 0
	for _, r in ipairs(rows) do
		if r.took_entry and not r.gone and r.spent_seq == nil and (want[r.key] or 0) > 0 then
			want[r.key] = want[r.key] - 1
			n = n + 1
		end
	end
	return n
end

-- PURE. The `cursor + 1`-th entry of the server's list: (kind, hand) with kind "stamp" (hand = native's hand name), "blank" (the entry is ""),
-- or nil (no list, no entry left, or a hand text the mod has no name for: the caller counts a miss); then the cursor after the take. The entry
-- is spent whenever one exists, even an unknown text, so the k-th Orbital constructor always sees the k-th entry.
-- An entry "" is NOT "the server says no hand": the hand is chosen when the tag fires, so until then the tag shows
-- vanilla's own "[Poker Hand]" placeholder.
function M.take_orbital_entry(hands, cursor)
	local h = type(hands) == "table" and hands[cursor + 1] or nil
	if type(h) ~= "string" then return nil, nil, cursor end
	if h == "" then return "blank", nil, cursor + 1 end
	local name = BlindCore.orbital_name(h)
	if name ~= nil then return "stamp", name, cursor + 1 end
	return nil, nil, cursor + 1
end

-- Called by the Orbital constructor (BB.orbital_tag_hand): (kind, hand) of the next entry while a build has the list armed, else nil.
function F.orbital_take_entry()
	if not W.arm then return nil end
	local kind, hand, cursor = M.take_orbital_entry(W.arm.hands, W.arm.cursor)
	if cursor ~= W.arm.cursor then W.arm.took = true end
	W.arm.cursor = cursor
	return kind, hand
end

-- F.build_tag(key, opts) -> tag, took. opts.view = the view whose heldOrbitalHands list the build is armed with (nil = no list: a build
-- outside any view); opts.hand = the skip press's offered hand (native's hand name), given to vanilla's own stamp input. G.orbital_hand is
-- vanilla's stamp input (tag.lua:105); it is nil for the build unless opts.hand is given, so a stale value can never reach a tag whose
-- constructor takes its entry from the list. The arm and G.orbital_hand are restored on a throw too (the error then goes on to the caller).
-- A tag that holds an entry of the server's list is marked `took_entry` in the ledger HERE (the one owner of that rule), so the next build's
-- cursor counts it whether or not the caller's add went on to succeed: a constructor that took the next entry of the list, or a build given
-- a hand (opts.hand: the press's offered Orbital and its Double copy, each with an entry of its own in heldOrbitalHands,
-- :104-113). `took` (the constructor took an entry) is returned for a caller that wants it. The caller adds the tag to the row.
W.make_tag = function(key, opts)
	opts = opts or {}
	local view = opts.view
	local hands = view ~= nil and messages.held_orbital_hands(view) or nil
	local cursor = hands ~= nil and M.orbital_cursor(W.ledger, view.heldTags) or 0
	local saved_arm, saved_hand = W.arm, G.orbital_hand
	W.arm = { hands = hands, cursor = cursor, took = false }
	G.orbital_hand = opts.hand
	local built, t = pcall(Tag, key)
	local took = W.arm.took
	W.arm, G.orbital_hand = saved_arm, saved_hand
	if not built then error(t) end
	local e = entry_of(t)
	if e and (took or opts.hand ~= nil) then e.took_entry = true end
	return t, took
end
F.build_tag = W.make_tag

-- The skip's tag steps, active by the skip reply and run from vanilla's own call site: the Tag:apply_to_run pass inside native's skip
-- event (button_callbacks.lua:2776-2781), through the apply_to_run_tag gate below. { tag = the press's icon, ctx = the context native's
-- pass carries when the step's moment comes, run = the steps }. A reply that lands after that pass runs them from the fallback event
-- queued behind it. Module-private, reset on leave.
-- { [key] = n } icons a queued pop's func still adds (granted behind that pop): owed to the pop, left alone by the row render.
-- Module-private, reset on leave.

-- The hand size each tag consumed by the entered blind's reply left behind, in stream order, waiting for those tags' turn at the draw
-- ({ key, handSize } per step). Set by the Select reply (M.arm_hand_steps), spent by the apply_to_run_tag gate below as each tag is applied.
-- Module-private, reset on leave.
local pending_hand_steps = nil

-- PURE. The hand size after each consumed tag that changed it, in stream order: { key = the tag, handSize = the hand size AFTER it } for
-- every TAG_CONSUMED entry that carries a handSize (the server writes it on the entry of a tag whose own effects changed the hand size,
-- RunTags.fireHeld: two Juggle Tags read 11 then 14). A tag that left the hand size alone has no step.
--   CLASS: a consequence the messages carried only as a final total (view.handSize) could not be shown behind each cue that caused it -> read
--   from the entry of the cue that caused it; the mod never adds a tag's amount up itself.
function M.tag_hand_steps(server_steps)
	local out = {}
	if type(server_steps) ~= "table" then return out end
	for _, e in ipairs(server_steps) do
		if type(e) == "table" and e.kind == "TAG_CONSUMED" and type(e.targetKey) == "string" and type(e.handSize) == "number" then
			out[#out + 1] = { key = e.targetKey, handSize = e.handSize }
		end
	end
	return out
end

-- PURE on its list. Takes the first waiting step of the tag `key` out of `steps` (stream order: the first Juggle Tag to pop takes the first
-- Juggle step); nil when that tag has none.
function M.take_hand_step(steps, key)
	if type(steps) ~= "table" then return nil end
	for i, s in ipairs(steps) do
		if s.key == key then return table.remove(steps, i) end
	end
	return nil
end

-- The reply that entered a blind: the steps its consumed tags carry wait for their pops. A reply with none clears what an earlier one left.
function M.arm_hand_steps(server_steps)
	pending_hand_steps = M.tag_hand_steps(server_steps)
	return #pending_hand_steps
end

-- The hand total a tag left behind, at vanilla's effect animation: the game runs SMODS' CardArea:change_size (smods lovely/card_limit.toml:84-99), which
-- writes `card_limits.mod` in the call, so the Juggle Tag's G.hand:change_size (tag.lua:339) moves the number under the hand in the SAME
-- pass that applies the tag (update_draw_to_hand's round_start_bonus loop, game.lua:3214-3216), about 1.2 s BEFORE its icon is removed, and
-- two Juggle Tags move it once (7 > 13), both inside that loop. Call it from the gate that stands in for that apply: the ENTRY's value is
-- written at once through the one writer (renderer.write_hand_step). Returns true when a step of `key` was written.
--   CLASS: an effect_animation copied from the unpatched vanilla source (cardarea.lua:94-111 queues the write as an event, so it would land behind the
--   tag's pop) instead of the SMODS-patched function the game runs (the same class as end_round's delay(0.3), roundend.lua). The event is
--   gone, the write happens where the patched native writes.
function M.write_hand_step(key)
	local step = M.take_hand_step(pending_hand_steps, key)
	if not step then return false end
	local R = F.render.renderer
	return R ~= nil and R.write_hand_step ~= nil and R.write_hand_step(step.handSize) == true
end

-- PURE. Is the view's hand size the number the blind's set leaves under the hand? Yes when the view is a round's and no consumed tag still
-- owes a step: the view's hand size is then the entered blind's own (The Manacle: 7). With a step waiting the view's number already holds
-- the tags' share (two Juggle Tags into The Manacle: 13), which belongs to the tags' apply, and the messages carries no number for the blind
-- alone, so nothing is written (the label is not drawn in that window: CardArea:draw skips the hand's count in BLIND_SELECT, cardarea.lua:278).
function M.blind_set_writes(screen_area, steps_waiting)
	return screen_area == "round" and (tonumber(steps_waiting) or 0) == 0
end

-- The blind has been set (Blind:set_blind, called by the add-on in lib/render/blind_select.lua right behind native's body). Vanilla's set_blind
-- changes the hand size in the call (The Manacle, blind.lua:187-189: G.hand:change_size(-1)); that native write is off (lovely/hand.toml
-- hand.size_writer) and the number is the server's, written here from the view the Select reply brought, at the same beat.
--   CLASS: a render-target write made only by a LATER effect animation's writer (the deal), so the number moved when the deal started instead of when
--   the blind was set -> the effect animation that owns the change writes it, from the same view, through the same one writer.
function F.blind_set_hand_total()
	local v = S.VIEW
	if not S.ONLINE or type(v) ~= "table" then return false end
	if not M.blind_set_writes(ScreenAreas.phase_screen_area(v), pending_hand_steps and #pending_hand_steps or 0) then return false end
	local R = F.render.renderer
	return R ~= nil and R.write_hand_total ~= nil and R.write_hand_total(v) == true
end

local function native_add(t)
	local add = F.native_add_tag or rawget(_G, "add_tag")
	if add then add(t); entry_of(t) end
end

-- The icon of the tag a skip offers, added at the press (vanilla's skip_blind adds its tag there). The key is the SERVER's offered tag
-- (the pre-view), never native's own roll. Returns the Tag, or nil (no key / no game).
local function add_press_tag(key, hand_name)
	local t
	pcall(function()
		if not (key and G and G.P_TAGS and G.P_TAGS[key] and Tag) then return end
		if not (F.native_add_tag or rawget(_G, "add_tag")) then return end
		t = W.make_tag(key, { hand = hand_name })
		native_add(t)
	end)
	return t
end

-- The first row icon of `key` no step has claimed: WHICH icon a pop animates (a render-target lookup, never a decision).
local function row_icon(key)
	for _, t in ipairs(G and G.GAME and G.GAME.tags or {}) do
		if t.key == key and not t.slatro_consumed and t.yep then return t end
	end
	return nil
end

local function owe(t, on)
	if on then
		t.slatro_owed = true
		W.pop_grants = W.pop_grants or {}
		W.pop_grants[t.key] = (W.pop_grants[t.key] or 0) + 1
	elseif t.slatro_owed then
		t.slatro_owed = nil
		local n = (W.pop_grants and W.pop_grants[t.key] or 0) - 1
		if W.pop_grants then W.pop_grants[t.key] = n > 0 and n or nil end
		if W.pop_grants and next(W.pop_grants) == nil then W.pop_grants = nil end
	end
end

-- Whether the reply's stream leads its pops: only a lone pop of a level-up tag does. Vanilla interleaves per tag (a level-up, then ITS pop,
-- tag.lua:191-199), so with two pops (a held Double copying a pressed Orbital) a stream voiced whole ahead of both would play every level
-- before every pop; those replies keep the stream behind the pops until the per-step voice exists.
function M.tag_leads(ops)
	return ops.pops == 1 and ops.press_pop ~= nil and RV.leads_of_tag(ops.press_pop.step.style) or false
end

-- THE TAG STEPS OF A REPLY, CLAIMED. Every step of M.tag_steps gets its icon, in stream order, with no question about which tag it is:
--   grant  the icon joins the row: the press's own icon for the first grant of its key (it is already there); an icon granted BEHIND a pop
--          is added inside that pop's func (vanilla adds a copy from yep's func, tag.lua:319-333) and is owed to it until then (pop_grants)
--   pop    the icon of that key pops: the oldest one this reply granted, else the first unclaimed one in the row (a held tag)
-- Returns the ops for run_tag_ops: { kind = "add", tag } / { kind = "pop", tag, step, adds }, .pops = how many pops, .press_pop = the pop
-- of the press's icon. Claimed icons are marked so the row fix the screen leaves them to their pop.
--   CLASS: one hand-written path per tag (a Double arm, a money body, an Orbital body, a pack body, a copy claim) -> the server's ordered
--   steps, each played with the one tag style.
-- PURE. The hand a granted copy is built with: the offered Orbital's hand for a step of the OFFERED key (a Double Tag's copy is the pressed tag's
-- own key and inherits its hand, tag.lua:324-328; the server gives it its own entry), nothing for any other key (it holds no entry).
function M.copy_hand(step_key, offered_key, hand_name)
	if step_key ~= nil and step_key == offered_key then return hand_name end
	return nil
end

local function claim_tag_steps(steps, press_tag, hand_name, offered_key)
	local ops, mine, press_used, last = { pops = 0, paid = 0 }, {}, false, nil
	for _, s in ipairs(steps) do
		if s.kind == "grant" then
			local t
			if press_tag and not press_used and s.key == press_tag.key then
				press_used, t = true, press_tag
			else
				local ok, made = pcall(W.make_tag, s.key, { hand = M.copy_hand(s.key, offered_key, hand_name) })
				t = ok and made or nil
				if t and last then last.adds[#last.adds + 1] = t; owe(t, true)
				elseif t then ops[#ops + 1] = { kind = "add", tag = t }; owe(t, true) end
			end
			if t then
				mine[s.key] = mine[s.key] or {}
				table.insert(mine[s.key], t)
			end
		elseif s.kind == "pop" then
			local t = (mine[s.key] and table.remove(mine[s.key], 1)) or row_icon(s.key)
			if t then
				t.slatro_consumed = true
				mark_spent(t)
				last = { kind = "pop", tag = t, step = s, adds = {} }
				ops[#ops + 1] = last
				ops.pops = ops.pops + 1
				ops.paid = ops.paid + (s.dollars or 0)
				if t == press_tag and not ops.press_pop then ops.press_pop = last end
			end
		end
	end
	return ops
end

-- Play the claimed ops in order: an add is native's add_tag, a pop is THE TAG STYLE (Tag:yep: the "+" over the icon in the tag's colour,
-- generic1 + holo1, the icon removed), whose func adds the icons granted behind it and, for the press's own pop, runs `after` (what the
-- reply's view brought: a pack, the row's new jokers, the re-rolled boss). Returns true when `after` rides a pop.
-- What a pop step paid (the step's own amount: one per application, so a tag applied twice pays twice) is THE MONEY STYLE, queued right
-- behind that pop's own events (tag.lua:181-187) and so ahead of the next step's. A paying step (style TAG_PAYS) shows its money even
-- when it paid nothing: vanilla's ease_dollars(0) still pops "+$0" (a Garbage Tag with no unused discards, a Handy Tag with no hands played).
local function pay(amount)
	local row = { amount = amount, instant = true }
	row["game_call"] = "ease_dollars"
	local function run()
		F.game_call.ease_dollars(row)
	end
	local queued = pcall(function() F.bb_event(Event({ trigger = "immediate", func = function() pcall(run); return true end })) end)
	if not queued then pcall(run) end
end

local function run_tag_ops(ops, after)
	local hooked = false
	for _, op in ipairs(ops) do
		if op.kind == "add" then
			owe(op.tag, false)
			pcall(native_add, op.tag)
		else
			local hook = (op == ops.press_pop) and after or nil
			local function adds()
				for _, g in ipairs(op.adds) do owe(g, false); pcall(native_add, g) end
			end
			local paid = op.step.dollars or 0
			local ok = pcall(op.tag.yep, op.tag, "+", colour_of_style(op.step.style), function()
				adds()
				if hook then pcall(hook) end
				return true
			end)
			if ok then
				tag_sentinel()
				hooked = hooked or hook ~= nil
			else
				adds()
			end
			if RV.pays_of_tag(op.step.style) or paid ~= 0 then pay(paid) end
		end
	end
	return hooked
end

-- A tag the server spent that is still in the row (the reply that closed one pack opened the next: its tag's entry came with that reply)
-- pops, and `after` (the pack's opening) runs in the pop's func, as vanilla's does (tag.lua:210-220). The icon is the first one the
-- server's held list no longer accounts for: which icon to animate, the same reading the row fix the screen makes. False when there is none.
function F.pop_spent_tag(after)
	local view = S.VIEW
	if not (S.ONLINE and view and view.heldTags and G and G.GAME and G.GAME.tags) then return false end
	local want = {}
	for _, k in ipairs(view.heldTags) do want[k] = (want[k] or 0) + 1 end
	for _, t in ipairs(G.GAME.tags) do
		if not t.slatro_consumed then
			if (want[t.key] or 0) > 0 then want[t.key] = want[t.key] - 1
			elseif t.yep then
				t.slatro_consumed = true
				mark_spent(t)
				local ok = pcall(t.yep, t, "+", tag_pop_colour(t.key), function()
					if after then pcall(after) end
					return true
				end)
				if ok then tag_sentinel(); return true end
			end
		end
	end
	return false
end

-- Render the HELD TAGS (G.GAME.tags + HUD) to match the server's VIEW.heldTags. Native's skip adds its OWN
-- rolled tag (wrong key) and its effect is switched off, so the player saw an inert wrong tag = "skip reward not
-- applied". This makes the displayed tags exactly the server's: remove tags the server doesn't hold
-- (Tag:remove clears the HUD too), add server tags not shown (add_tag builds the HUD icon). Idempotent
-- (no-op when they already match) + fully pcall'd. The tag EFFECT is server-authoritative (applied there).
function F.fix_screen_tags_to_server(view, pre_view)
	view = view or S.VIEW
	pcall(function()
		local is_live = S.ONLINE
		if not (is_live and view and view.heldTags and G and G.GAME and G.GAME.tags and Tag and add_tag) then return end
		-- when a pop plays is the VIEW transition's screen, not native's state: the caller's pre-send view (captured before send_action),
		-- else the view the row last drew (render memory, above), against the view now drawn. Never the view store's previous view: with
		-- renders deferred, the store's predecessor can be a view the row never drew (a push taken in before the drain).
		local pre_stage, post_stage = M.view_stage(pre_view or W.last_tag_view), M.view_stage(view)
		local stage = M.tag_pop_stage(pre_stage, post_stage)
		W.last_tag_view = view
		-- the stage count (server-vs-server) and the writer's own finish of a pop whose moment has passed (the ledger above)
		if post_stage ~= W.last_stage then W.stage_seq = W.stage_seq + 1; W.last_stage = post_stage end
		finish_passed(view.rev)
		local want = {} -- multiset of server-held tag keys
		for _, k in ipairs(view.heldTags) do want[k] = (want[k] or 0) + 1 end
		local kept = {} -- per key: how many of the server's occurrences native already shows (a new tag comes after them, in held order)
		for i = #G.GAME.tags, 1, -1 do -- keep tags the server still holds; remove/animate-consume the rest
			local t = G.GAME.tags[i]
			local k = t and t.key
			if k and want[k] and want[k] > 0 and not (t and t.slatro_consumed) then
				want[k] = want[k] - 1
				kept[k] = (kept[k] or 0) + 1
			elseif t and t.slatro_consumed then
				-- consumption animation already in flight (yep removes the icon after ~0.7s) -- leave it be, until its moment passes
				mark_spent(t)
			elseif t then
				mark_spent(t)
				-- The server consumed this tag (its effect fired server-side). In the shop, play native's
				-- "used" pop so the icon doesn't just vanish (the reported "no tag-used animation") -- yep runs
				-- an EMPTY effect (the server owns the effect) then removes the icon. A round-start tag (Juggle)
				-- pops at select like vanilla (game.lua:3215). Otherwise remove silently to avoid spurious
				-- mid-blind/pack pops.
				if M.tag_pop_at_eval(t.config and t.config.type, stage) and t.yep then
					-- an eval tag (Investment) the server paid in the reply that beat the blind: the icon stays and the pop is
					-- played by F.pop_eval_tags from the round-eval tag row (vanilla state_events.lua:1177-1189), not here
					t.slatro_consumed = true
					t.slatro_pop_at_eval = true
				elseif M.tag_pop_at_draw(t.config and t.config.type) and t.yep then
					-- active here, fired by the Tag:apply_to_run hook point when native reaches update_draw_to_hand
					t.slatro_consumed = true
					t.slatro_pop_at_draw = true
				elseif M.tag_pop_at_shop(k) and stage ~= "SHOP" and t.yep then
					-- the server applied a shop-time tag while building the shop, i.e. in the reply that beat the
					-- blind: the icon stays put and F.pop_shop_tags pops it on the first SHOP tick (vanilla pops it
					-- as the shop card is made)
					t.slatro_consumed = true
					t.slatro_pop_at_shop = true
				elseif M.tag_pops_on_consume(stage, t.config and t.config.type) and t.yep then
					t.slatro_consumed = true
					spend_tag(t, function() return true end)
					tag_sentinel()
				elseif view.openPack ~= nil and view.phase == "BLIND_SELECT" and t.yep then
					-- spent by the reply that opened a pack on the select screen: the icon stays and pops as that pack opens (F.pop_spent_tag)
				elseif t.remove then
					pcall(function() t:remove() end)
				end
			end
		end
		-- what the round's eval granted is the eval screen's to add (eval_grants above), never this row's
		local add_now
		W.eval_grants, add_now = M.owed_grants(W.eval_grants, want, pre_stage, post_stage)
		if W.eval_grant_stage == "called" and post_stage ~= "ROUND_EVAL" then W.eval_grant_stage = "ran" end
		for k, n in pairs(add_now) do -- add server tags not yet shown
			n = n - ((W.pop_grants and W.pop_grants[k]) or 0) -- an icon a queued pop's func adds is that pop's, never this row's
			if G.P_TAGS and G.P_TAGS[k] then
				-- F.native_add_tag, not the global: the global is the tags.native_add switch off, which swallows
				-- every add_tag while ONLINE -- including this renderer's own (skip icons vanished after
				-- the first blind). Falls back to the global when the switch off was never installed.
				-- The one builder arms this view's Orbital list around the constructor (F.orbital_take_entry), so native's roll never runs.
				for _ = 1, n do
					pcall(function()
						local nt = W.make_tag(k, { view = view })
						local add = F.native_add_tag or add_tag
						add(nt)
					end)
				end
			end
		end
	end)
end

W.resets[#W.resets + 1] = function() pending_hand_steps = nil end
W.add_press_tag, W.claim_tag_steps, W.run_tag_ops = add_press_tag, claim_tag_steps, run_tag_ops
end
