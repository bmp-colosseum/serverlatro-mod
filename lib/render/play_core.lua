-- Facts of one played hand and its planned steps cut into pieces at the points the game raises them.
-- Pure. Used by lib/hooks/scoring.lua and the play animation.
--
-- Technical notes:
-- Two functions:
--   play_facts(entries, view, pre_view, press)  every decision the game's own evaluate_play asks about this hand
--   play_segments(ops, entries, facts)          the planned steps as ordered, contiguous runs, one per point where vanilla raises them
-- No G, no SMODS, no localize.
-- CLASS: a hand-written copy of a vanilla / SMODS presentation chain drifts from the function it copied. This file is the ONE classifier of
-- a played hand: lib/effect_animations/play.lua and lib/hooks/scoring.lua ask it and decide nothing themselves.
local M = {}

-- The sites, in the order the body reaches them. `press` leads (the Hook's targets), `tail` trails (the ops with no entry behind the total).
M.SITES = { "press", "blind", "before", "initial", "played", "held", "jokers", "final", "destroy", "removed", "refused", "after", "tail" }
local INDEX = {}
for i, s in ipairs(M.SITES) do INDEX[s] = i end
M.INDEX = INDEX
-- Total over ReplayEntryPhase (generated/wire_types.lua): test/play_core_spec.lua walks the generated enum and fails on a value with no site.
M.PHASE_SITE = { INITIAL = "initial", BEFORE = "before", PLAYED = "played", HELD = "held", JOKER_MAIN = "jokers", OTHER_JOKER = "jokers",
	FINAL = "final", AFTER = "after" }

local function hand_row_of(view, hand)
	for _, r in ipairs((type(view) == "table" and view.handLevelRows) or {}) do
		if type(r) == "table" and r.hand == hand then return r end
	end
	return nil
end
M.hand_row_of = hand_row_of

local function finite(v)
	local n = tonumber(v)
	if n ~= nil and n == n then return n end
	return nil
end

-- The hand this play was scored as: the first INFO entry (its `source` is the hand's enum name) and the handLevelRows row that names it
-- (pre-view first, then the reply view). Returns entry, row (row nil when no view row names it); nil when no INFO entry.
function M.play_hand(entries, view, pre_view)
	for _, e in ipairs(entries or {}) do
		if type(e) == "table" and e.kind == "INFO" and e.source ~= nil then
			return e, hand_row_of(pre_view, e.source) or hand_row_of(view, e.source)
		end
	end
	return nil, nil
end

-- A boss rule's own take at the hand (The Arm's level, The Ox's money): Blind:debuff_hand does it and wiggles. The ENTRY decides it (origin
-- BOSS, a LEVELUP down or DOLLARS), never the boss key.
function M.boss_take(e)
	if type(e) ~= "table" or e.origin ~= "BOSS" or e.opponent then return false end
	return (e.kind == "LEVELUP" and (tonumber(e.amount) or 0) < 0) or e.kind == "DOLLARS"
end

local function running(e)
	local c, m = finite(e.runningChips), finite(e.runningMult)
	if c ~= nil and m ~= nil then return { chips = c, mult = m } end
	return nil
end

-- The name the game shows for a played hand: a Straight Flush whose scoring cards are all 10, Jack, Queen, King or Ace shows as
-- "Royal Flush" (state_events.lua:557-566, smods src/overrides.lua:1588-1596). `text` = the hand's own name, `ranks` = the scoring cards'
-- server ranks. The hand type stays Straight Flush; only the shown name changes.
-- CLASS: the play path named the hand from the server's hand type while the select path used the game's display rule, so the two
-- disagreed. This is the one display rule for the play path.
local ROYAL = { TEN = true, JACK = true, QUEEN = true, KING = true, ACE = true }
function M.display_name(text, ranks)
	if text ~= "Straight Flush" or type(ranks) ~= "table" or #ranks == 0 then return text end
	for _, r in ipairs(ranks) do if not ROYAL[r] then return text end end
	return "Royal Flush"
end

-- press = { press_moved = { [uid] = true } }: the targets the mod's own press moved (the Hook), from the reply's HOOK_DISCARD entries.
function M.play_facts(entries, view, pre_view, press)
	entries = entries or {}
	local f = { scoring = {}, destroyed = {}, destroy_of_entry = {}, playing = {}, boss_entry = {}, pre_glass = {}, refused = false, boss_take = false,
		boss_levels = false, press_cleared = false, face_down = false }
	local pre_cards = {}
	for _, c in ipairs((type(pre_view) == "table" and pre_view.hand) or {}) do
		if type(c) == "table" and c.uid ~= nil then
			pre_cards[c.uid] = c
			if type(c.enhancement) == "string" and c.enhancement:lower() == "glass" then f.pre_glass[c.uid] = true end
		end
	end
	for i, e in ipairs(entries) do
		if type(e) == "table" and e.kind == "FINAL_SCORE" and f.final_index == nil then f.final_index, f.final_score = i, e.finalScore end
	end
	local moved = type(press) == "table" and type(press.press_moved) == "table" and press.press_moved or {}
	local seen = {}
	local last_take, last_before
	-- The hand's INFO entry states the row the scoring starts from. An entry AHEAD of it (the blind's level-down) carries no totals of its
	-- own: the row it leaves is the INFO entry's. An entry BEHIND it states the row it leaves in its own running totals.
	local info_at, info_e
	for i, e in ipairs(entries) do
		if type(e) == "table" and e.kind == "INFO" and e.source ~= nil then info_at, info_e = i, e; break end
	end
	local level_ahead -- the last level entry of the played hand ahead of the INFO entry
	f.level_rows = {} -- entry index -> { chips, mult }: the played hand's row after that LEVELUP entry, from the entries alone
	for i, e in ipairs(entries) do
		if type(e) == "table" then
			-- the scoring cards: the uids with a PLAYED entry, in stream order
			if e.phase == "PLAYED" and e.cardId ~= nil and not seen[e.cardId] then
				seen[e.cardId] = true; f.scoring[#f.scoring + 1] = e.cardId
				if pre_cards[e.cardId] and pre_cards[e.cardId].faceDown == true then f.face_down = true end
			end
			-- the cards the hand destroys (the after-hand pass has its own effect animations): each with its shatter flag (Glass, as the pre-view shows it)
			if e.kind == "DESTROY" and e.phase ~= "AFTER" and (f.final_index == nil or i < f.final_index) then
				local uid = e.targetUid or e.cardId
				if uid ~= nil and not f.destroy_of_entry[uid] then
					f.destroy_of_entry[uid] = i
					-- playing: a card of the hand the play was sent against (played or held); it leaves through native's one destroy effect animation
					f.playing[uid] = pre_cards[uid] ~= nil
					f.destroyed[#f.destroyed + 1] = { uid = uid, glass = f.pre_glass[uid] == true, entry = i, playing = f.playing[uid] }
				end
			end
			if M.boss_take(e) then
				f.boss_take = true; f.boss_entry[i] = true
				if e.kind == "LEVELUP" then f.boss_levels = true end
				if info_at ~= nil and i > info_at then last_take = running(e) or last_take end
			end
			if e.kind == "LEVELUP" and info_e ~= nil and e.targetKey == info_e.source and (f.final_index == nil or i < f.final_index) then
				if i < info_at then level_ahead = i
				elseif e.phase == "BEFORE" then f.level_rows[i] = running(e) end
			end
			if e.kind == "NOT_ALLOWED" then f.refused = true end
			if e.kind == "HOOK_DISCARD" and e.cardId ~= nil and moved[e.cardId] then f.press_cleared = true end
			if e.kind == "BOSS_MODIFY" and f.modify == nil then f.modify = running(e) end
			if e.phase == "BEFORE" then last_before = running(e) or last_before end
		end
	end
	local info, row = M.play_hand(entries, view, pre_view)
	if info then
		f.source = info.source
		f.text = (row and row.display) or tostring(info.source) -- the hand's key in the game's own hand table
		local ranks = {}
		for _, uid in ipairs(f.scoring) do ranks[#ranks + 1] = pre_cards[uid] and pre_cards[uid].rank or "?" end
		f.disp_text = M.display_name(f.text, ranks) -- the name the game shows (Royal Flush), f.text stays the hand table key
		f.level = row and row.level or ""
		f.info = { chips = info.runningChips, mult = info.runningMult }
		-- Q2: the name effect animation shows the row as it stood when the hand was played (the boss's level-down lands after it, inside debuff_hand)
		local pr = hand_row_of(pre_view, info.source)
		if pr and tonumber(pr.chips) ~= nil and tonumber(pr.mult) ~= nil then
			f.pre_row = { chips = tonumber(pr.chips), mult = tonumber(pr.mult), level = pr.level }
		end
		f.row = f.pre_row or { chips = info.runningChips, mult = info.runningMult, level = f.level }
		-- Q2: the totals the scoring starts from are the entries' own running totals (the hand's INFO entry, or a boss's take behind it)
		f.base = last_take or running(info) or { chips = 0, mult = 0 }
		if level_ahead ~= nil then f.level_rows[level_ahead] = running(info) end
		f.base_scoring = last_before or f.base
	end
	-- the played cards ARE the highlighted ones, so the hand text already shows the name: it changes only when the press cleared it (the Hook)
	-- or a played card lay face down ('????', cardarea.lua:179-180)
	f.name_changes = f.press_cleared or f.face_down
	f.total = math.floor(tonumber(f.final_score) or 0) -- NaN stays NaN (vanilla's `> 0` test is then false), 1e999 stays huge
	f.round_score = type(view) == "table" and tonumber(view.roundScore) or nil
	return f
end

-- The site of one planned op. nil = it rides the site in flight; false = native's own lines show it (dropped); st is the walk's state.
local function site_of(op, e, facts, st)
	if type(e) ~= "table" then
		if st.finaled then return "tail" end
		return nil
	end
	local kind = e.kind
	if kind == "HOOK_DISCARD" then return "press" end
	-- The Hook's discard is the real discard path (RunPlay.hookDiscardBeforeScoring), so its REACTIONS (Mail-In Rebate's money, a Purple
	-- Seal's Tarot) are stamped phase AFTER like every discard reaction and by PHASE would land behind the total. The server says where
	-- they happened: their context is the discard's ("discard", "pre_discard"), and that is the press's.
	-- CLASS: a step placed by its phase label when the entry's own context says where it happened.
	if e.context == "discard" or e.context == "pre_discard" then return "press" end
	if kind == "NOT_ALLOWED" then st.refusing = true; return false end -- the refused branch is vanilla's (the juice, the tarot2 pair, the text)
	if kind == "BOSS_MODIFY" then return false end -- Blind:modify_hand's answer; vanilla's next line shows it
	if kind == "FINAL_SCORE" then -- the total, the round-score ease and the clear are vanilla's lines
		st.finaled = true
		if op.p == "totals" or (op.p == "ease" and op.counter == "chips") then return false end
		return "tail"
	end
	if kind == "INFO" then return nil end
	if st.finaled then return "after" end -- behind the total: the after-hand pass (a later site, the tail, keeps what follows it)
	if facts.boss_entry[op.entry] and st.cur <= INDEX.blind then return "blind" end
	if st.refusing and e.phase ~= "AFTER" then return "refused" end
	if op.p == "none" then return nil end -- nothing to show: it never moves the cut
	if op.p == "walk" and op.context == "remove_playing_cards" then return "removed" end
	-- the destroying_card pass (the jokers' calc that creates, Sixth Sense, and destroys): between the un-highlight and the dissolve
	if e.origin == "JOKER" and e.phase == "FINAL" and (kind == "CREATE" or kind == "DESTROY") then return "destroy" end
	return M.PHASE_SITE[e.phase] -- nil (no phase, or one this build does not know) rides
end

-- play_segments(ops, entries, facts) -> { list = { { site, ops }... in site order }, by_site, dropped, late }.
-- The stream is never reordered (the remove_playing_cards walk excepted: it waits for its one site): an op whose site is EARLIER than the
-- one in flight rides it and is listed in `late`. The `destroy` segment
-- is headed by the one typed row that survives, the un-highlight of the scoring cards (fork src/utils.lua:2354-2361 sits inside the
-- function the proxy replaces): a `sink` op over facts.scoring, on a hand the blind allowed.
function M.play_segments(ops, entries, facts)
	local by_site, dropped, late = {}, {}, {}
	local st = { cur = 1 }
	if not facts.refused and #facts.scoring > 0 then by_site.destroy = { { p = "sink", uids = facts.scoring, cleanup = true } } end
	for _, op in ipairs(ops or {}) do
		if not (op.p == "sink" and op.cleanup) then -- a cut fed its own output keeps the one head row
			local e = op.entry ~= nil and (entries or {})[op.entry] or nil
			local site = site_of(op, e, facts, st)
			if site == false then
				dropped[#dropped + 1] = op
			elseif site == "removed" and st.cur < INDEX.removed then
				-- the one context native raises once, behind the whole destroying pass, whichever entry destroyed the card (a Glass card
				-- breaks on its own PLAYED step): kept for its site, and the cut stays where it was
				by_site.removed = by_site.removed or {}
				by_site.removed[#by_site.removed + 1] = op
			else
				local idx = site and INDEX[site] or st.cur
				if idx < st.cur then late[#late + 1] = op; idx = st.cur else st.cur = idx end
				local name = M.SITES[idx]
				by_site[name] = by_site[name] or {}
				by_site[name][#by_site[name] + 1] = op
			end
		end
	end
	local list = {}
	for _, s in ipairs(M.SITES) do
		if by_site[s] then list[#list + 1] = { site = s, ops = by_site[s] } end
	end
	return { list = list, by_site = by_site, dropped = dropped, late = late }
end

-- The SMODS the active call sees (lovely/round.toml: `local SMODS = bbp and bbp.smods or SMODS`). Every walk the body would run is answered
-- by the reply: the walk's site is raised (h.site(name): the shell emits that site's segment) and no card or joker is ever evaluated.
--   h.site(name)                  raise a site
--   h.destroyed(area, list)       fill `list` with the native cards of `area` the reply destroys (marks set by the shell)
--   h.held(area)                  true when `area` is the held hand
--   h.total()                     the hand's score
--   h.miss(name)                  a name the body used that this table does not answer (the next connect is refused)
-- A WRITE stays on the proxy (never on the real SMODS), `last_hand` excepted: it is read by later native code, so it is written through.
M.CONTEXT_SITE = { { "before", "before" }, { "initial_scoring_step", "initial" }, { "final_scoring_step", "final" },
	{ "remove_playing_cards", "removed" }, { "debuffed_hand", "refused" }, { "after", "after" } }
-- THE ONE list of the walk names the active body may READ (the proxy below is driven by it; test/evalplay_call_spec.lua F walks both
-- pinned bodies against it through test/support/native_evaluate_play.lua, so a name SMODS adds to the body fails that spec):
--   "answer"   answered from the reply (a function of `answers` below)
--   "forward"  the game's own value, read through
--   "miss"     a line the gates leave unreached in an active call (the Splash test: evalplay.ep_splash; the per-card evaluation: the
--              loops over get_card_areas, answered empty). A read means a gate did not land: h.miss, the next connect is refused.
-- A name the body ASSIGNS needs no row: every write stays on the proxy and a later read of it is answered from there.
M.WALK_NAMES = {
	calculate_context = "answer", trigger_effects = "answer", calculate_main_scoring = "answer", calculate_destroying_cards = "answer",
	get_card_areas = "answer", calculate_round_score = "answer",
	Scoring_Parameters = "forward", hand_debuff_source = "forward", juice_up_blind = "forward",
	always_scores = "miss", never_scores = "miss", eval_individual = "miss",
}
local NO_FLAGS = setmetatable({}, { __newindex = function() end })
function M.smods_proxy(real, h)
	local own, written = { last_hand = real.last_hand }, { last_hand = true }
	local answers = {}
	function answers.calculate_context(ctx)
		if type(ctx) == "table" then
			if ctx.modify_scoring_hand then return NO_FLAGS end -- the walk that re-decides the scoring cards: the reply named them
			for _, cs in ipairs(M.CONTEXT_SITE) do
				if ctx[cs[1]] then h.site(cs[2]); return NO_FLAGS end
			end
		end
		h.miss("calculate_context (a context with no site)")
		return NO_FLAGS
	end
	function answers.trigger_effects() return NO_FLAGS end
	function answers.calculate_main_scoring(ctx, scoring_hand)
		if scoring_hand then h.site("played")
		elseif type(ctx) == "table" and h.held(ctx.cardarea) then h.site("held") end
	end
	function answers.calculate_destroying_cards(ctx, list, scoring_hand)
		if scoring_hand then h.site("destroy") end
		h.destroyed(type(ctx) == "table" and ctx.cardarea or nil, list)
	end
	function answers.get_card_areas(kind, sub)
		if kind == "playing_cards" then return real.get_card_areas(kind, sub) end -- the areas themselves: where the cards stand
		if kind == "jokers" then h.site("jokers") end
		return {} -- no joker and no individual area is ever evaluated
	end
	function answers.calculate_round_score() return h.total() end
	return setmetatable({}, {
		__index = function(_, k)
			local mode = M.WALK_NAMES[k]
			if mode == "answer" then return answers[k] end
			if written[k] then return own[k] end
			if mode == "forward" then return real[k] end
			h.miss(tostring(k))
			return real[k]
		end,
		__newindex = function(_, k, v)
			own[k], written[k] = v, true
			if k == "last_hand" then real.last_hand = v end
		end,
	})
end

-- The real table the proxy stands in front of (the one global read of this file; a hooks module names no loader global, test/modules_spec.lua).
function M.game_walks() return rawget(_G, "SMODS") end

return M
