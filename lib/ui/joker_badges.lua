-- The numbers shown under each of your jokers (chips, mult, and so on), taken from the server's data.
-- With cards selected it uses the server's preview of that hand.
--
-- Technical notes:
-- This file draws the numbers under each joker you own. It is the half of JokerDisplay support that puts the server's values in.
-- The numbers come only from the server's row for that joker (S.VIEW.jokers[*].liveValues and display, matched to the card by
-- card.slatro_uid). They never come from the game's own state.
--
--   * F.joker_badge_values(uid) -> { chips, mult, xmult, dollars, chance, reminder } | nil. This is the one place the numbers are read:
--     every drawing function below asks it and nothing else. With cards selected it answers from the server's `preview` reply rows for
--     that hand (this file sends the request; see the preview driver). Otherwise it answers from the view row. The reminder line
--     always comes from the view row.
--   * With JokerDisplay installed and enabled, every j_srv key is registered straight into JokerDisplay.Definitions[key]. It is never
--     put in joker_display_def, so the off switch works. JokerDisplay's own calc_function never runs for our jokers (it reads native
--     state the server owns). There are two ways to register a key:
--       - LAYOUT: the look-alike vanilla key has a JokerDisplay definition that compat.layout_plan can read as data. Its nodes, colours
--         and scales are kept and every field they read is fed from the server row (compat.layout_values), with no per-joker code.
--       - COPIER: a card whose row carries the server's `copying` target (Blueprint, Brainstorm): JokerDisplay's copier look, the
--         copied card's box found by the server's uid, or "(incompatible)" (M.build_copier_definition).
--       - SERVER: one generic definition per key. It is used for these cases: a multiplayer-only card and a joker JokerDisplay has
--         no definition for. The shape of the definition comes from
--         the kinds the owned rows carry (+chips, +mult, an Xmult box, +$, counter text from `display`). Its calc_function copies the
--         hook's numbers into card.joker_display_values, changing fields in place and never replacing the table. It has no
--         retrigger_type and no get_blueprint_joker.
--   * Whether a key uses JokerDisplay follows "JokerDisplay installed and enabled". A key that went SERVER stays SERVER while you own
--     a card of it. The number shape of a server definition only grows: it is the union of the kinds seen, and it resets when you leave
--     or when you own no card of that key. Number kinds missing from the values show neutral text. The odds and reminder lines exist
--     only while a card of that key has one (M.shape_next: no empty brackets, no empty box). The last preview is kept while a play is
--     in flight, so a box never empties between selecting and the play's reply. The server preview is requested while you own a
--     joker with any definition of ours (every one reads its numbers and retrigger counts from it).
--   * Without JokerDisplay (missing, or switched off in its own config) nothing is drawn and nothing is asked of the server. Switching
--     it off removes our definitions and asks JokerDisplay to start over. There is no second drawing path.
-- Everything runs from M.tick (once per frame, after install). Nothing wraps a native function. This file keeps no state that needs
-- resetting: registered definitions stay valid across runs, and the badges follow the rows. Shape: `return function(S, F, ctx) ... return M end`.
--

return function(S, F, ctx) --@wrap
local log = ctx.log --@wrap
local M = {} --@wrap
local SelectionKey = ctx.load_lib("lib/render/selection_key.lua") -- pure: the one key of a hand selection (server indices, ascending)
local compat = ctx.load_lib("lib/compat/jokerdisplay.lua") -- pure: layout plans of JokerDisplay's own definitions

M.KINDS = { "chips", "mult", "xmult", "dollars" } -- the numeric shapes, in display order (a reminder line rides below them)

-- ---- pure: the row -> values hook point --------------------------------------------------------------------------------------------

local LIVE_FIELD = { chips = "chips", mult = "mult", xmult = "xmult", money = "dollars", roundMoney = "dollars" }

-- The reminder under a payout joker's end-of-round dollars: JokerDisplay's own "(Round)" (display_definitions.lua j_golden /
-- j_cloud_9 / j_rocket / j_delayed_grat: "(" .. localize("k_round") .. ")"), the word read from the game's localization.
local function round_word()
	local w = type(localize) == "function" and localize("k_round") or nil
	return (type(w) == "string" and w ~= "" and w ~= "ERROR") and w or "Round"
end

-- The values of one server joker row. `chance` (a "N in M" odds line) is the row's resting odds (abilityCounters odds_num / odds_den).
-- Live kinds with no numeric shape here (xchips, emult, retriggers) fall back to the row's display text as the reminder, so
-- the player still sees them. Two rows of one kind: the later one wins (the same rule as rows.lua live_vals).
function M.values_of(row)
	if type(row) ~= "table" then return nil end
	local v, other = {}, false
	if type(row.liveValues) == "table" then
		for _, lv in ipairs(row.liveValues) do
			local f = type(lv) == "table" and LIVE_FIELD[lv.kind]
			if f and type(lv.amount) == "number" then
				v[f] = lv.amount
				if lv.kind == "roundMoney" then v.reminder = round_word() end
			elseif type(lv) == "table" and lv.kind ~= nil then other = true end
		end
	end
	-- A chance-gated joker's resting odds: the server's listed "N in M" (oddsCounters; N already carries Oops! All 6s),
	-- so the odds line shows with no hand selected. A selected hand's preview row replaces it (preview_values).
	local ac = row.abilityCounters
	if type(ac) == "table" and type(ac.odds_num) == "number" and type(ac.odds_den) == "number" then
		v.chance = string.format("%d in %d", ac.odds_num, ac.odds_den)
		-- what ONE hit pays (BMP prints it at rest): not a KIND (the shape is untouched), the neutral fallback of an MP layout
		if type(ac.hit_xmult_x100) == "number" then v.hit_xmult = ac.hit_xmult_x100 / 100 end
		if type(ac.hit_dollars) == "number" then v.hit_dollars = ac.hit_dollars end
	end
	local numeric = v.chips ~= nil or v.mult ~= nil or v.xmult ~= nil or v.dollars ~= nil
	local d = row.display
	if type(d) == "string" and d ~= "" and (not numeric or other) then v.reminder = d end
	return v
end

-- A number as the badge prints it: integers bare, anything else to at most 2 decimals ("1.5", "0.25").
-- One number formatter: JokerDisplay's own number_format when JD is loaded (it always is in game). The fallback below
-- (specs, or JD missing) is deliberately tiny: commas, at most 2 decimals, and d.ddeN from 1e6, the same shape JD prints.
function M.fmt_fallback(num)
	if math.abs(num) >= 1e6 then
		local m, e = string.format("%.2e", num):match("^(.-)e%+?(%-?%d+)$")
		return m .. "e" .. tonumber(e)
	end
	if num ~= math.floor(num) then return (string.format("%.2f", num):gsub("0+$", ""):gsub("%.$", "")) end
	local s = string.format("%.0f", math.abs(num)):reverse():gsub("(%d%d%d)", "%1,"):gsub(",$", ""):reverse()
	return (num < 0 and "-" or "") .. s
end

function M.fmt(n)
	if type(n) ~= "number" then return "" end
	local jd = rawget(_G, "JokerDisplay")
	if type(jd) == "table" and type(jd.number_format) == "function" then
		local ok, out = pcall(jd.number_format, n)
		if ok and type(out) == "string" then return out end
	end
	return M.fmt_fallback(n)
end

-- The shape signature of a values table: the kinds present, in KINDS order, plus "reminder". "" = nothing to show.
function M.sig_of(v)
	if type(v) ~= "table" then return "" end
	local parts = {}
	for _, k in ipairs(M.KINDS) do if v[k] ~= nil then parts[#parts + 1] = k end end
	if v.count ~= nil then parts[#parts + 1] = "count" end
	if v.chance ~= nil then parts[#parts + 1] = "chance" end
	if v.reminder ~= nil then parts[#parts + 1] = "reminder" end
	return table.concat(parts, ",")
end

-- The union of two signatures (the definition is per KEY; two owned copies of one key must agree on one shape).
function M.sig_union(a, b)
	local have = {}
	for w in ((a or "") .. "," .. (b or "")):gmatch("[^,]+") do have[w] = true end
	local parts = {}
	for _, k in ipairs(M.KINDS) do if have[k] then parts[#parts + 1] = k end end
	if have.count then parts[#parts + 1] = "count" end
	if have.chance then parts[#parts + 1] = "chance" end
	if have.reminder then parts[#parts + 1] = "reminder" end
	return table.concat(parts, ",")
end

-- The shape to register for a key (pure): `prev` = the registered signature, `seen` = the union of what its owned cards say now.
-- NUMBER kinds are sticky (a shape only grows: a quiet moment prints the neutral "+0" / "X1", never an emptied box). The TEXT
-- lines (odds, reminder) have no neutral text, so they follow the values: JokerDisplay draws its box for every definition that
-- HAS nodes, whatever they print (ui.lua has_text / has_extra / has_reminder_text count children), so a kept text line with no
-- value is an empty dark box under the joker.
function M.shape_next(prev, seen)
	local parts = {}
	for w in (prev or ""):gmatch("[^,]+") do
		if w ~= "chance" and w ~= "reminder" then parts[#parts + 1] = w end
	end
	return M.sig_union(table.concat(parts, ","), seen)
end

-- Long text is clipped (ASCII "..") so a reminder never runs past the joker's box.
M.MAX_CLIP = 24
function M.clip(s, n)
	s = tostring(s or "")
	n = n or M.MAX_CLIP
	if #s <= n then return s end
	return s:sub(1, n - 2) .. ".."
end

-- The text a card's joker_display_values / badge table carries for `v` (strings, so a ref_value node prints them verbatim).
-- `shape` (optional, a signature) names kinds the definition draws: a kind in the shape but missing from `v` gets a neutral
-- text ("+0" / "+$0" / "1" for Xmult, "" for chance / reminder) so a sticky box never prints a blank or a stale value.
-- `mp` (an MP layout's joker): its sticky number slots rest on BMP's values, the per-hit payoff (hit_xmult / hit_dollars) and a
-- count of 0; a generic definition keeps the plain neutrals.
function M.texts_of(v, shape, mp)
	v = v or {}
	if shape and shape ~= "" then
		local neutral, have = {}, {}
		for w in shape:gmatch("[^,]+") do have[w] = true end
		for k, x in pairs(v) do neutral[k] = x end
		if have.chips and neutral.chips == nil then neutral.chips = 0 end
		if have.mult and neutral.mult == nil then neutral.mult = 0 end
		if have.xmult and neutral.xmult == nil then neutral.xmult = mp and v.hit_xmult or 1 end
		if have.dollars and neutral.dollars == nil then neutral.dollars = mp and v.hit_dollars or 0 end
		if mp and have.count and neutral.count == nil then neutral.count = 0 end
		v = neutral
	end
	return {
		chips = v.chips, mult = v.mult, x_mult = v.xmult, dollars = v.dollars, count = v.count, -- raw numbers (JokerDisplay's own naming)
		chips_text = v.chips ~= nil and ("+" .. M.fmt(v.chips)) or "",
		mult_text = v.mult ~= nil and ("+" .. M.fmt(v.mult)) or "",
		xmult_text = v.xmult ~= nil and M.fmt(v.xmult) or "",
		dollars_text = v.dollars ~= nil and ((v.dollars < 0 and "-$" or "+$") .. M.fmt(math.abs(v.dollars))) or "",
		count_text = v.count ~= nil and (M.fmt(v.count) .. "x") or "",
		chance_text = M.wrapped(v.chance),
		reminder_text = M.wrapped(v.reminder),
	}
end

-- A reminder / odds line as the box prints it: "(text)", or "" when there is no text. The brackets are PART OF THE VALUE, never
-- nodes of their own: a line's node can outlive its value (a second owned copy of the key has one, this card does not), and
-- separate "(" / ")" nodes then print an empty "()" under the joker.
function M.wrapped(s)
	if s == nil then return "" end
	s = tostring(s):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then return "" end
	return "(" .. M.clip(s) .. ")"
end

-- The layout of a signature, as plain data both renderers consume:
--   { line = { {ref=<field>, colour=<G.C name>} | {box=true, colour=..., parts={ {text=} | {ref=} }} ... },
--     reminder = {ref=...} | nil, extra = {ref=...} | nil }
-- Colours are names of G.C entries (CHIPS, MULT, XMULT, GOLD, GREEN, UI TEXT_INACTIVE for the reminder).
function M.layout(sig)
	local have = {}
	for w in (sig or ""):gmatch("[^,]+") do have[w] = true end
	local line = {}
	if have.count then line[#line + 1] = { ref = "count_text", colour = "WHITE" } end -- BMP's "count x [X1.5]": the hits, then one hit
	if have.chips then line[#line + 1] = { ref = "chips_text", colour = "CHIPS" } end
	if have.mult then line[#line + 1] = { ref = "mult_text", colour = "MULT" } end
	if have.xmult then line[#line + 1] = { box = true, colour = "XMULT", parts = { { text = "X" }, { ref = "xmult_text" } } } end
	if have.dollars then line[#line + 1] = { ref = "dollars_text", colour = "GOLD" } end
	return {
		line = line,
		extra = have.chance and { ref = "chance_text", colour = "GREEN" } or nil,
		reminder = have.reminder and { ref = "reminder_text" } or nil,
	}
end

-- ---- pure: the server preview rows ---------------------------------------------------------------------------------------------
-- The `preview` reply carries
-- `jokers`: one JokerPreview per face-up joker: uid, key, chips, mult, xMult (1 = none), dollars,
-- chance (a "1 in N" string, no value rolled). The field is absent when empty (NON_EMPTY), so a reply with no `jokers` = no rows.

-- uid -> preview row of a decoded reply (nil when it carries none).
function M.preview_rows(reply, field)
	field = field or "jokers"
	if type(reply) ~= "table" or type(reply[field]) ~= "table" then return nil end
	local rows, n = {}, 0
	for _, r in ipairs(reply[field]) do
		if type(r) == "table" and type(r.uid) == "string" then rows[r.uid] = r; n = n + 1 end
	end
	return n > 0 and rows or nil
end

-- PURE: what a `preview` reply makes of the held preview. `asked` = the selection the reply answers, `now` = the selection now, `d` = the
-- decoded reply. Returns the new held preview { sel, order, rows } or nil to leave the old one: nil for a STALE reply (the selection moved
-- while it was in flight) and for a REFUSED one (an error or rate-limit reply is no answer: the selection stays unanswered and is asked
-- again after the gap, so its badges are never stuck blank). One reply carries both the play rows (`jokers`) and the same selection
-- discarded (`discardJokers`: Mail-In, Faceless ...: the server's numbers, Gradient's neighbour ranks and 10 / Ace faces included).
-- A valid reply with no rows still answers the selection (no re-ask loop).
function M.take_reply(asked, now, order, d)
	if asked ~= now then return nil end
	if type(d) ~= "table" or d.type ~= "preview" then return nil end
	local rows = M.merge_discard_rows(M.preview_rows(d), M.preview_rows(d, "discardJokers"))
	return { sel = asked, order = order, rows = rows }
end

-- PURE: the play preview's rows with the discard preview's rows added for every joker the play preview has no row for (a joker's
-- play number wins: a joker with both is shown by what a PLAY would give). Returns a new table; neither input is changed.
function M.merge_discard_rows(play_rows, discard_rows)
	local out = {}
	for uid, r in pairs(discard_rows or {}) do out[uid] = r end
	for uid, r in pairs(play_rows or {}) do out[uid] = r end
	return out
end

-- The badge values of one joker for the previewed hand: the preview's numbers (zero / xMult 1 = nothing to show), the "1 in N"
-- chance line, and the reminder the VIEW row's display gave (`base` = values_of(view row)). Definitions and layout are unchanged.
function M.preview_values(base, prow)
	local v = {}
	if type(prow) ~= "table" then return base end
	if type(prow.chips) == "number" and prow.chips ~= 0 then v.chips = prow.chips end
	if type(prow.mult) == "number" and prow.mult ~= 0 then v.mult = prow.mult end
	if type(prow.xMult) == "number" and prow.xMult ~= 1 then v.xmult = prow.xMult end
	if type(prow.dollars) == "number" and prow.dollars ~= 0 then v.dollars = prow.dollars end
	if type(prow.chance) == "string" and prow.chance ~= "" then
		v.chance = prow.chance
		-- A chance-gated joker (Bloodstone, Business Card ...): the server names how many triggers would be rolled (retriggers counted)
		-- and what ONE hit gives; the badge prints "count x [X1.5]" as BMP's JokerDisplay does, never the compounded product.
		if type(prow.chanceRolls) == "number" and prow.chanceRolls > 0 then
			v.count = prow.chanceRolls
			if type(prow.chanceChips) == "number" then v.chips = prow.chanceChips end
			if type(prow.chanceMult) == "number" then v.mult = prow.chanceMult end
			if type(prow.chanceXMult) == "number" then v.xmult = prow.chanceXMult end
			if type(prow.chanceDollars) == "number" then v.dollars = prow.chanceDollars end
		end
	end
	-- a count joker (Seance, Sixth Sense, Superposition, Vagabond): how many cards the server's preview would create
	if v.count == nil and type(prow.count) == "number" and prow.count > 0 then v.count = prow.count end
	-- an end-of-round payout (Golden Joker) is not a hand result: the preview row names no dollars for it, the resting row keeps them
	if type(base) == "table" and base.reminder ~= nil then
		v.reminder = base.reminder
		if v.dollars == nil then v.dollars = base.dollars end
	end
	if type(base) == "table" then -- a hand that meets no gate keeps the resting odds and the per-hit payoff
		if v.chance == nil then v.chance = base.chance end
		v.hit_xmult, v.hit_dollars = base.hit_xmult, base.hit_dollars
		v.label, v.label_suit = base.label, base.label_suit -- the round target does not change with the selection
		v.active = base.active -- nor does the server's active flag (Chicot, Luchador ..)
		v.counters = base.counters
		v.sell_value = base.sell_value
	end
	return v
end

-- ---- the hook point ---------------------------------------------------------------------------------------------------------------

-- THE VIEW THE BADGES SHOW. A play / discard / use reply is taken in into S.VIEW when it lands, ahead of the presentation that leads to it
-- (the steps stream the player voices). Every badge number is read from the SHOWN view: the view in force, except while a stream is
-- being voiced, when it stays the one the badges last showed; the stream's end releases it (the next frame shows S.VIEW). A scaling step
-- still ticks its joker mid-stream through the row writer (rows.lua write_values), which is the step's own beat.
--   CLASS: a computed joker value was voiced when its reply arrived (the end-state view read at reply time) instead of behind the
--   presentation that leads to it; the badge server fill has one source, the shown view, which only advances outside a stream.
-- PURE: cur = S.VIEW, held = the view shown last, streaming = a stream is being voiced.
function M.shown_view(cur, held, streaming)
	if cur == nil then return nil end
	if streaming and held ~= nil then return held end
	return cur
end

-- Derived render state (set once per frame by M.tick, reset in on_leave): the view the badges show, and whether a stream is voiced now.
local shown, streaming = nil, false

-- The ONE "a reply's presentation is still being voiced" predicate (hooks/scoring.lua F.stream_showing, capped like the player's hold).
local function streaming_now()
	return type(F.stream_showing) == "function" and F.stream_showing() == true
end

-- PURE: while a stream is voiced the badge numbers are the step-stamped ones (card.slatro_vals, written by rows.lua write_values at each
-- scaling step) over the held row's: a server-definition badge ticks per step like a vanilla one. vals = { mult =, x_mult =, chips = }.
function M.step_values(base, vals)
	if type(base) ~= "table" or type(vals) ~= "table" then return base end
	local v = {}
	for k, x in pairs(base) do v[k] = x end
	if vals.mult ~= nil then v.mult = vals.mult end
	if vals.x_mult ~= nil then v.xmult = vals.x_mult end
	if vals.chips ~= nil then v.chips = vals.chips end
	return v
end

local function stepped_vals(uid)
	local a = G and G.jokers
	for _, c in ipairs((a and a.cards) or {}) do
		if c.slatro_uid == uid then return c.slatro_vals end
	end
	return nil
end

local function owned_row(uid)
	if uid == nil then return nil end
	local v = shown or S.VIEW
	for _, row in ipairs((v and v.jokers) or {}) do
		if row.uid == uid then return row end
	end
	return nil
end

local pv = nil -- { sel = key, rows = uid -> preview row }: the server preview of the CURRENT selection (nil: none is current)

-- {chips, mult, xmult, dollars, chance, reminder} of the owned joker `uid`: the server's preview row of the selected hand when a
-- preview is current and names the joker, else the server's view row (nil: no such row). Server rows only, never native state.
function F.joker_badge_values(uid)
	local row = owned_row(uid)
	if not row then return nil end
	local base = M.values_of(row)
	if streaming then base = M.step_values(base, stepped_vals(uid)) end
	-- a round-target joker's reminder line is its CURRENT target (Mail-In's rank, To Do's hand ..): the owned row's server-resolved target.label, one
	-- generic field (the owned row's server-resolved target.label; no row field, no line)
	local tgt = row.target
	local label = type(tgt) == "table" and tgt.label or nil
	if label then base.reminder = label end
	base.label, base.label_suit = label, type(tgt) == "table" and tgt.suit or nil -- a JokerDisplay layout's target word + its suit colour
	base.active = row.active -- the server's active flag: a JokerDisplay layout's (Active)/(Inactive) word and its colour
	base.counters = row.abilityCounters -- the server's ability counters (Loyalty Card's loyalty_remaining): a layout word's #1#
	base.sell_value = row.sellValue -- the server's sell value of the card (Egg's reminder)
	local prow = pv and pv.rows[uid]
	if prow then return M.preview_values(base, prow) end
	return base
end

-- ---- retriggers -------------------------------------------------------------------------------------------------------------
-- PURE: how many times the owned joker `joker_uid` retriggers the played or held card `card_uid`, from the held preview rows (uid -> row; a play
-- row's `retriggers` is card uid -> count, a copy counted under the copier's uid; held cards too, e.g. Mime). 0 for a missing row or an unlisted card.
--   CLASS: a retrigger count was decided by the mod (Seltzer "every scoring card", Chad "the first n", JokerDisplay's own Dusk/Sock/Mime
--   math reading native rank, face and hands left); the server now counts it from the preview replay and every joker reads that one number.
function M.retriggers_of(rows, joker_uid, card_uid)
	if type(rows) ~= "table" or joker_uid == nil or card_uid == nil then return 0 end
	local row = rows[joker_uid]
	local per = type(row) == "table" and row.retriggers or nil
	local n = type(per) == "table" and per[card_uid] or nil
	return type(n) == "number" and n or 0
end

-- The one retrigger_function every definition carries (JokerDisplay passes the COPIED joker as joker_card for a copier, so the lookup
-- of that uid is the count the copier gives too; never multiplied by calculate_joker_triggers: the server count already holds the copies).
function M.retrigger_function(playing_card, _scoring_hand, _held_in_hand, joker_card)
	return M.retriggers_of(pv and pv.rows, joker_card and joker_card.slatro_uid, playing_card and playing_card.slatro_uid)
end

-- ---- JokerDisplay definitions -----------------------------------------------------------------------------------------------

-- A layout's view-derived value (compat.mp_layout `view_fields`): the text of one named line, computed from the VIEW's facts only
-- ("" when the view does not carry them). skip_diff = BMP's "N Skips Ahead / Behind / Tied" (BMP's own localisation keys).
function M.view_field(name, view)
	if name == "skip_diff" then
		local key, n = compat.skip_diff(view and view.facts)
		local lz = rawget(_G, "localize")
		if not key or type(lz) ~= "function" then return "" end
		local ok, res = pcall(lz, { type = "variable", key = key, vars = { n } })
		return ok and type(res) == "table" and M.wrapped(res[1]) or ""
	end
	if name == "skip_hands" or name == "skip_discards" then return tostring(compat.skip_ease(view and view.facts)) end
	return ""
end

-- The text sizes of the small lines under a JokerDisplay box, the ones JokerDisplay's own definitions and BMP's (compatibility/JokerDisplay.lua:46,
-- :241 extra_config scale 0.3) use; JokerDisplay's reminder default is 0.3 (src/display_functions.lua:113). They were 0.25: visibly smaller than BMP.
M.JD_EXTRA_SCALE = 0.3
M.JD_REMINDER_SCALE = 0.3

-- The generic definition for one key. `C` is G.C (colour lookup); the calc_function copies the hook point's numbers into the card's
-- joker_display_values (fields written one by one: JokerDisplay resolved the table once at node creation).
function M.build_definition(sig, C, mp, crow)
	local R = "card.joker_display_values"
	local function calc(card)
		local jdv = card and card.joker_display_values
		if type(jdv) ~= "table" then return end
		local v = F.joker_badge_values(card.slatro_uid)
		-- the row's running counters by name (a counter slot reads them here, never from the native ability)
		for k, x in pairs(type(v) == "table" and v.counters or {}) do
			if type(x) == "number" then jdv[k] = x end
		end
		local t = M.texts_of(v, sig, mp ~= nil)
		for k, val in pairs(t) do jdv[k] = val end
		jdv.chips, jdv.mult, jdv.x_mult, jdv.dollars = t.chips, t.mult, t.x_mult, t.dollars
		for _, name in ipairs(mp and mp.view_fields or {}) do jdv[name] = M.view_field(name, shown or S.VIEW) end
	end
	if mp then -- BMP's own layout of this joker (compat.mp_layout): its nodes only, fed by the same server values
		local nodes = compat.mp_nodes(mp, C, R, crow)
		return { text = nodes.text, text_config = nodes.text_config, reminder_text = nodes.reminder_text,
			reminder_text_config = nodes.reminder_text_config, extra = nodes.extra, extra_config = nodes.extra_config, style_function = nodes.style_function, retrigger_function = M.retrigger_function, calc_function = calc }
	end
	local lay = M.layout(sig)
	local text = {}
	for _, seg in ipairs(lay.line) do
		if seg.box then
			local inner = {}
			for _, p in ipairs(seg.parts) do inner[#inner + 1] = p.ref and { ref_table = R, ref_value = p.ref } or { text = p.text } end
			text[#text + 1] = { border_nodes = inner, border_colour = C[seg.colour] }
		else
			text[#text + 1] = { ref_table = R, ref_value = seg.ref, colour = C[seg.colour] }
		end
	end
	local def = { calc_function = calc, retrigger_function = M.retrigger_function }
	if #text > 0 then def.text = text end
	if lay.reminder then
		def.reminder_text = { { ref_table = R, ref_value = "reminder_text" } } -- one node: the value carries its own brackets (M.wrapped)
	end
	if lay.extra then
		def.extra = { { { ref_table = R, ref_value = "chance_text" } } }
		def.extra_config = { colour = C.GREEN, scale = M.JD_EXTRA_SCALE }
	end
	if lay.reminder then def.reminder_text_config = { scale = M.JD_REMINDER_SCALE } end -- a static scale: JokerDisplay builds the node once
	return def
end

-- JokerDisplay's own definition of a joker, its layout kept (compat.layout_plan: its nodes, colours, scales and a style_function that reads
-- no state), every field fed from the server values (compat.layout_values). The native calc_function is never run.
-- `C` is G.C (the suit colours of a target word's node); `lighten` is the game's colour helper (nil: the plain suit colour).
function M.build_layout_definition(plan, C, lighten)
	local function calc(card)
		local jdv = card and card.joker_display_values
		if type(jdv) ~= "table" then return end
		local vals = compat.layout_values(plan, F.joker_badge_values(card.slatro_uid), rawget(_G, "localize"))
		for k, x in pairs(vals) do jdv[k] = x end
	end
	local own_style = plan.style_function
	local style = nil
	local active_nodes = plan.active_nodes or {}
	local active_colours = plan.active_colours
	local function resolve(path)
		local c = C
		for part in tostring(path):gmatch("[^.]+") do
			if type(c) ~= "table" then return nil end
			c = c[part]
		end
		return c
	end
	if own_style or plan.suit_nodes[1] ~= nil or active_nodes[1] ~= nil or active_colours then
		style = function(card, text, reminder_text, extra)
			local again = own_style and own_style(card, text, reminder_text, extra) or false
			local v = (plan.suit_nodes[1] ~= nil or active_nodes[1] ~= nil or active_colours) and card and F.joker_badge_values(card.slatro_uid) or nil
			-- the definition's own active/inactive colours (Sixth Sense, Trading Card), switched by the server's active flag
			if active_colours then
				local hot = type(v) == "table" and v.active == true
				local trees = { text = text, reminder_text = reminder_text, extra = extra }
				for line, nodes in pairs(active_colours) do
					local tree = trees[line]
					for i, pc in pairs(nodes) do
						local node = type(tree) == "table" and type(tree.children) == "table" and tree.children[i] or nil
						local col = resolve(hot and pc.hot or pc.cold)
						if col and type(node) == "table" and type(node.config) == "table" then node.config.colour = col end
					end
				end
			end
			-- JokerDisplay's (Active)/(Inactive) word: green when the server says active, else the inactive grey
			local acol = type(C) == "table" and (type(v) == "table" and v.active == true and C.GREEN
				or type(C.UI) == "table" and C.UI.TEXT_INACTIVE) or nil
			if acol and active_nodes[1] ~= nil and type(reminder_text) == "table" and type(reminder_text.children) == "table" then
				for _, an in ipairs(active_nodes) do
					local node = reminder_text.children[an.index]
					if type(node) == "table" and type(node.config) == "table" then node.config.colour = acol end
				end
			end
			local suit = type(v) == "table" and v.label_suit or nil
			local col = suit and type(C) == "table" and type(C.SUITS) == "table" and C.SUITS[suit] or nil
			if col and type(reminder_text) == "table" and type(reminder_text.children) == "table" then
				if type(lighten) == "function" then col = lighten(col, 0.35) end -- JokerDisplay's own suit word colour
				for _, sn in ipairs(plan.suit_nodes) do
					local node = reminder_text.children[sn.index]
					if type(node) == "table" and type(node.config) == "table" then node.config.colour = col end
				end
			end
			return again
		end
	end
	return { text = plan.text, text_config = plan.text_config, reminder_text = plan.reminder_text,
		reminder_text_config = plan.reminder_text_config, extra = plan.extra, extra_config = plan.extra_config,
		style_function = style, retrigger_function = M.retrigger_function, calc_function = calc }
end

-- ---- the driver --------------------------------------------------------------------------------------------------------------

local mode = "off"      -- what is applied now: "off" | "jd"
local def_sig = {}      -- key -> signature of the SERVER definition registered in JokerDisplay.Definitions (sticky: only grows)
local def_mode = {}     -- key -> "layout" (JokerDisplay's own layout, server values) | "server" (ours), for the keys owned now
local wants_preview = false -- a joker with a definition of ours is owned: only then is the server preview asked
local def_reg = {}      -- key -> true for every definition we ever registered (what remove_defs must clear)
local layout_cache = {} -- vanilla key -> its compat.layout_plan, or false when JokerDisplay's layout cannot be fed (the layout route)

-- JokerDisplay present AND enabled (a failed load leaves the global nil; its config tab can switch it off).
local function jd_active()
	local jd = rawget(_G, "JokerDisplay")
	if type(jd) ~= "table" or type(jd.Definitions) ~= "table" then return false end
	local c = jd.config
	if type(c) == "table" and c.enabled == false then return false end
	return true
end
M.jd_active = jd_active

-- True while a play / discard is on its way and not yet cleaned up: the mod's own action records (never native state):
-- S.INFLIGHT_UIDS (cards sent), S.PENDING_PLAY (reply fetched, not yet consumed).
function M.in_flight(s)
	if type(s) ~= "table" then return false end
	return (type(s.INFLIGHT_UIDS) == "table" and next(s.INFLIGHT_UIDS) ~= nil) or s.PENDING_PLAY ~= nil
end

-- The preview to keep (pure): an empty selection drops it at idle, but keeps it while a play is in flight (the cards left the
-- selection because they were sent, the hand's boxes must not flip back to the empty view row).
-- ONE hold rule: the played hand's preview is held until the steps are done = a play on its way (in_flight) OR its steps being voiced
-- (streaming, the stream/player state, never native card positions). `in_flight` below is that combined flag.
--   CLASS: the hold ended at the reply (a network event) while the presentation it belongs to ran on; it now ends with the presentation.
function M.holding(s, streaming_flag)
	return M.in_flight(s) or streaming_flag == true
end

function M.wait_for_animation_preview(sel, in_flight, pv)
	if in_flight then return pv end
	if sel == "" then return nil end
	return pv
end


local function remove_defs()
	local jd = rawget(_G, "JokerDisplay")
	if type(jd) == "table" and type(jd.Definitions) == "table" then
		for key in pairs(def_reg) do jd.Definitions[key] = nil end
		if type(jd.update_all_joker_display) == "function" then pcall(jd.update_all_joker_display, true, true, "slatro_off") end
	end
	def_sig, def_reg, def_mode, wants_preview = {}, {}, {}, false
	layout_cache = {}
end

local function jokers_cards()
	local a = G and G.jokers
	return a and a.cards or {}
end

local last_order = nil -- the joker order the boxes were last recomputed for (sync_jd)

-- A copier's box (Blueprint, Brainstorm, any card whose row carries `copying`): JokerDisplay's own copier look, "(incompatible)" or
-- the copied joker's box, drawn from the server's copy target. The server decides what is copied and whether the copy works
-- (CopyTarget: key, uid, state); the mod only finds that uid among the joker cards to draw its box (render target, never input).
--   CLASS: JokerDisplay decided the copy target from native G.jokers (native state as a decision input); the server now names it.
function M.build_copier_definition(C)
	local function calc(card)
		card.joker_display_values = card.joker_display_values or {}
		local lz = rawget(_G, "localize")
		card.joker_display_values.blueprint_compat = lz and lz("k_incompatible") or "incompatible"
		local row = owned_row(card.slatro_uid)
		local c = row and row.copying
		local target
		if type(c) == "table" and c.uid ~= nil and c.state ~= "incompatible" then
			for _, o in ipairs(jokers_cards()) do
				if o ~= card and o.slatro_uid == c.uid then target = o end
			end
		end
		local jd = rawget(_G, "JokerDisplay")
		if type(jd) == "table" and type(jd.copy_display) == "function" then
			jd.copy_display(card, target, target ~= nil and c.state == "debuffed" or false)
		end
	end
	return {
		reminder_text = { { text = "(" }, { ref_table = "card.joker_display_values", ref_value = "blueprint_compat", colour = C.RED }, { text = ")" } },
		calc_function = calc,
	}
end

local function vanilla_config(vkey)
	local centers = G and G.P_CENTERS
	local c = type(centers) == "table" and centers[vkey] or nil
	return type(c) == "table" and c.config or nil -- the game's static content, a seed, never a decision input
end

-- JokerDisplay mode: every owned key wears JokerDisplay's own layout fed from the server row (compat.layout_plan) or, when the
-- definition cannot be read as a layout, a server definition whose shape is the union of the owned rows' kinds. A re-init follows every
-- definition change (JokerDisplay builds its node tree once).

-- WHEN sync_jd runs (perf, jdperf): never as per-frame work. Its inputs change on events only, and every one has a cheap identity:
-- S.VIEW (view_store replaces the table on every server reply / push; an taken in view is immutable, enforced by the guard in
-- test/view_store_spec.lua: the rows and live values), S.RULESET / S.MATCH (content.differs' arguments), the content store's table
-- in force (ctx.content.raw(): a content_store.activate switch changes it with no view change, as lib/ui/stickers.lua), `pv` (the
-- preview), and the owned set (each G.jokers card with its uid, ability table and centre). `snap` holds those identities; the per-frame cost with nothing changed is a handful of comparisons and
-- no allocation. The snapshot IS the dirty signal (no flag to forget to set); `force` only covers what is not an input identity: a
-- fresh start (leave / JokerDisplay toggled on) and a sync that faulted half-way (retried next frame).
local snap = { n = 0 }
local force = true
local SNAP_STRIDE = 4

local function inputs_changed()
	local cards = jokers_cards()
	local n = #cards
	local raw = ctx.content and ctx.content.raw and ctx.content.raw() or nil
	local changed = snap.n ~= n or snap.view ~= shown or snap.ruleset ~= S.RULESET or snap.match ~= S.MATCH or snap.pv ~= pv or snap.raw ~= raw
	snap.view, snap.ruleset, snap.match, snap.pv, snap.raw = shown, S.RULESET, S.MATCH, pv, raw
	for i = 1, n do
		local c, b = cards[i], (i - 1) * SNAP_STRIDE
		local ab, uid, ctr = c.ability, c.slatro_uid, c.config and c.config.center
		if snap[b + 1] ~= c or snap[b + 2] ~= uid or snap[b + 3] ~= ab or snap[b + 4] ~= ctr then
			changed = true
			snap[b + 1], snap[b + 2], snap[b + 3], snap[b + 4] = c, uid, ab, ctr
		end
	end
	for i = n * SNAP_STRIDE + 1, snap.n * SNAP_STRIDE do snap[i] = nil end -- cards that left the set
	snap.n = n
	return changed
end

-- The layout route (compat.layout_plan) of a joker: every vanilla look-alike key whose JokerDisplay definition can be read as a layout,
-- and only while that definition is still JokerDisplay's own (never one we registered). Plans are cached by key: the definitions are
-- JokerDisplay's static content.
local function layout_of(jd, w)
	local lk = w.lk
	if w.mp or type(lk) ~= "string" or def_reg[lk] then return nil end
	local p = layout_cache[lk]
	if p == nil then
		p = compat.layout_plan(jd.Definitions[lk], vanilla_config(lk)) or false
		layout_cache[lk] = p
	end
	return p or nil
end

local function sync_jd()
	local jd = rawget(_G, "JokerDisplay")
	local content = ctx.content
	local okd, differs = false, nil
	if content and content.differs then okd, differs = pcall(content.differs, shown, S.RULESET, S.MATCH) end
	local want, cards = {}, {}
	for _, card in ipairs(jokers_cards()) do
		local key = card.config and card.config.center and card.config.center.key
		local row = owned_row(card.slatro_uid)
		if type(key) == "string" and row then
			local w = want[key]
			if not w then
				local crow = content and content.joker and content.joker(key)
				local keep = content and content.keep_ours and content.keep_ours() or nil
				local tkey = ctx.messages.vanilla_looks_like(key, okd and differs or nil, function(k) return G and G.P_CENTERS and G.P_CENTERS[k] ~= nil end, keep)
				local mp = type(crow) == "table" and crow.mp or nil -- an MP-exclusive card has no vanilla looks-like copy to show
				w = { sig = "", mp = mp and true or nil, lk = (not mp) and (tkey or compat.vanilla_key(key)) or nil }
				want[key] = w
			end
			w.sig = M.sig_union(w.sig, M.sig_of(F.joker_badge_values(card.slatro_uid)))
			if row.copying ~= nil then w.copier = true end -- the server names a copy target: the copier box
			cards[#cards + 1] = { card = card, row = row, key = key }
		end
	end
	local changed
	for key in pairs(def_mode) do
		if want[key] == nil then def_mode[key], def_sig[key] = nil, nil end -- no owned card of the key any more: it starts over
	end
	wants_preview = false
	for key, w in pairs(want) do
		-- The route is decided from the definition alone (a layout plan exists or not), never latched from a transient view state.
		--   CLASS: a transient view state was latched into a permanent display choice (a second copy of truth outliving the view that
		--   justified it). The mode cache now only records what was built; it never decides.
		-- BMP's layout (compat.mp_layout) wins over JokerDisplay's vanilla layout: a reworked card's rules differ from the vanilla one.
		local mp = compat.mp_layout(key)
		local plan = (not mp) and (not w.copier) and layout_of(jd, w) or nil
		if w.copier then
			if def_mode[key] ~= "copier" then
				jd.Definitions[key] = M.build_copier_definition(G.C)
				def_mode[key], def_sig[key], def_reg[key] = "copier", "copier", true
				changed = true
			end
		elseif plan then
			-- JokerDisplay's own layout of the joker, every field fed from the server values (compat.layout_plan)
			wants_preview = true
			if def_mode[key] ~= "layout" or def_sig[key] ~= w.lk then
				jd.Definitions[key] = M.build_layout_definition(plan, G.C, rawget(_G, "lighten"))
				def_mode[key], def_sig[key], def_reg[key] = "layout", w.lk, true
				changed = true
			end
		else
			wants_preview = true
			local sig = mp and compat.mp_sig(mp) or M.shape_next(def_sig[key], w.sig) -- numbers sticky, text lines follow their values (no empty box)
			if def_mode[key] ~= "server" or def_sig[key] ~= sig then
				jd.Definitions[key] = M.build_definition(sig, G.C, mp, content and content.joker and content.joker(key)) -- the content row: static card data (Misprint's range)
				def_mode[key], def_sig[key], def_reg[key] = "server", sig, true
				changed = true
			end
		end
	end
	-- JokerDisplay recomputes a box on its own timer, but a reorder moves what a box depends on (Brainstorm's leftmost, Blueprint's right
	-- neighbour; the reply's row values reach the cards through the server fill above): recompute every box now, the same refresh a hand highlight gets (no re-init).
	local uids = {}
	for i, c in ipairs(cards) do uids[i] = c.card.slatro_uid end
	local reordered = compat.is_reorder(last_order, uids)
	last_order = uids
	if changed and type(jd.update_all_joker_display) == "function" then
		pcall(jd.update_all_joker_display, true, true, "slatro_shape")
	elseif reordered and type(jd.update_all_joker_display) == "function" then
		pcall(jd.update_all_joker_display, false, false, "slatro_order")
	end
end


-- ---- the preview driver ------------------------------------------------------------------------------------------------------
-- The selection (G.hand.highlighted, read as INPUT: which cards the player picked) becomes the `cards` array of a `preview` action;
-- the reply's per-joker rows are filled in at the hook point. One request in flight, at least PREVIEW_GAP frames apart (the server allows 20 a
-- second). A reply for a selection that is no longer current is dropped; an empty selection drops the preview at once, and a
-- played / discarded hand empties the selection, so the view row (the cleaned up value) shows again.
local PREVIEW_GAP = 6
local asking, asking_order, last_send, frames = nil, nil, -1000, 0
-- the view the server said "no run is being played" for (the end screen of a finished match): the same question of the same view has the same
-- answer, so nothing is asked again until a newer view is held. Any other refusal (rate limited, a screen that moved on) is asked again.
--   CLASS: a final "no" was treated like a lost reply and retried for as long as the screen stayed open.
local no_run_view = nil

-- PURE: is the held preview the answer for this selection AND this state? A joker's number depends on the jokers around it (Blueprint's
-- neighbour), on the order of the cards (Photograph's first face card) and on the counters (Bull's money), so the key is the card
-- selection plus M.order_of, never the selection alone.
function M.preview_current(held, sel, order)
	return type(held) == "table" and held.sel == sel and held.order == order
end

-- PURE: the state part of the key: the joker order and the hand order the SERVER answers for, the money and the hands / discards left.
--   CLASS: the key was read from the native row, which moves while a card is still being dragged. The request went out before the reorder, the
--   server answered for its old order, and that answer was kept as the new order's: the box never changed. The key now follows the order
--   the server holds or will hold when the request arrives. The hand order was not in it at all: swapping two picked cards kept the key.
function M.order_of(jokers, hand, view)
	local v = type(view) == "table" and view or {}
	return compat.order_key(jokers) .. "#" .. compat.order_key(hand) .. "#" .. tostring(v.money) .. "#" .. tostring(v.handsLeft) .. "#" .. tostring(v.discardsLeft)
end

local function order_now() return M.order_of(F.joker_server_order(), F.hand_server_order(), S.VIEW) end
ctx.on_leave(function() no_run_view = nil; shown, streaming = nil, false; pv, asking, def_sig, def_mode, force, last_order = nil, nil, {}, {}, true, nil end) -- def_reg stays: remove_defs still clears what was registered

-- The key of the selection now: "" with no run line (nothing is asked), NO_SELECTION with a run line and nothing selected. The
-- server previews an empty selection too (the held pass: Baron, Raised Fist, Shoot the Moon... name their number with no
-- card chosen), so an idle hand asks like any other selection.
--   CLASS: no selection meant no ask, so every held-in-hand joker showed its zero/base number until a card was picked.
local NO_SELECTION = "none"
local function selection_now()
	if not (S.CONN and S.ONLINE) then return "" end
	local hl = G and G.hand and G.hand.highlighted
	if type(hl) ~= "table" or hl[1] == nil then return NO_SELECTION end
	if type(F.uid_to_index) ~= "function" then return "" end
	local uids = {}
	for _, c in ipairs(hl) do uids[#uids + 1] = c.slatro_uid end
	local ok, key = pcall(SelectionKey.of, uids, F.uid_to_index)
	return ok and key or ""
end

local function preview_tick()
	frames = frames + 1
	local sel = selection_now()
	if M.holding(S, streaming) then pv = M.wait_for_animation_preview(sel, true, pv); return end -- a play is on its way or its steps are shown: hold, ask nothing
	if sel == "" then pv = M.wait_for_animation_preview(sel, false, pv); return end
	local order = order_now()
	if M.preview_current(pv, sel, order) then return end
	-- the selection or an order moved: the rows held in pv stay on screen until the reply replaces them (never a reset to
	-- the view row in between: that was the 0 / base frame between two moves). pv no longer matches, so it is asked again.
	if no_run_view ~= nil and no_run_view == S.VIEW then return end
	if asking or frames - last_send < PREVIEW_GAP or type(F.request) ~= "function" then return end
	asking, asking_order, last_send = sel, order, frames
	local asked_view = S.VIEW
	F.request("preview", ',"cards":[' .. (sel == NO_SELECTION and "" or sel) .. ']', function(line)
		local asked, asked_order = asking, asking_order
		asking, asking_order = nil, nil
		local d = line and F.decode(line)
		if type(d) == "table" and type(d.reason) == "table" and d.reason.key == "noActiveRun" then no_run_view = asked_view end
		-- a reply asked before a reorder is kept (better than the view row) but stays stale: its order differs, so it is asked again
		local held = M.take_reply(asked, selection_now(), asked_order, d)
		if held then pv = held end -- a stale or refused reply leaves the selection unanswered (asked again after the gap)
	end)
end

function M.tick(done)
	if not done then return end
	local want = jd_active() and "jd" or "off"
	if want ~= mode then
		if mode == "jd" then remove_defs() end
		mode = want
		force = true -- toggled: off -> on registers afresh (remove_defs emptied the tables), on -> off has nothing to sync
	end
	local was = streaming
	streaming = streaming_now()
	if was and not streaming then force = true end -- the server fill was skipped while it ran: one sync at its end
	shown = M.shown_view(S.VIEW, shown, streaming)
	if mode == "off" then pv, asking = nil, nil; return end -- no JokerDisplay: nothing is drawn, nothing is asked
	if wants_preview then pcall(preview_tick) else pv, asking = nil, nil end -- vanilla definitions run JokerDisplay's own selection math
	if inputs_changed() or force then
		force = true -- stays set if sync_jd faults (F.protect swallows it): the next frame retries
		sync_jd()
		force = false
	end
end

M.mode = function() return mode end -- read by the spec

return M --@wrap
end --@wrap
