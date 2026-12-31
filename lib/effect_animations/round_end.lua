-- Animation recipe for cards held in hand at the end of a round (steel, gold, and similar effects).
-- Played by the round-end steps. Follows the order vanilla uses for each held card. Plain data.
--
-- Technical notes:
-- Held cards at the end of a round (vanilla SE:171-233; SMODS order U:2301-2345 is the same per-card walk). lib/hooks/scoring.lua's
-- round-end steps play it; the rows each pass plays come from `GROUPS` through present.fill. Pure: nothing runs at load except locals
-- and the return.
--
-- Vanilla's held loop (SE:171-233), per card i of the hand, per pass j (the card itself, then one pass per repetition):
--   effects = the card's get_end_of_round_effect (a Blue Seal's Planet is made and announced here, card.lua:1364 / :1371), then
--   ease_dollars (SE:222) + the dollars popup (SE:223) at
--   percent = (i-0.999)/(n-0.998) + (j-1)*0.1 (SE:176). The unpatched source's delay(0.3) behind the loop is NOT a row: the SMODS-patched
--   end_round the game runs (SMODS.calculate_end_of_round_effects, then draw_from_hand_to_discard) has no such line.
-- Rows that changed citation (2b, U:2301-2345 -> SE:171-233), none citing U now: dollars SE:222-223 (the dollars key), plus card.lua:1371.
-- NO held-card juice row: vanilla's SE:214-217 juice_up(0.7) is the unpatched loop; the SMODS held loop the cue8 reference runs
-- (SMODS.calculate_end_of_round_effects -> calculate_effect, utils.lua:1310) juices only an effect.card that is not the scored card, and a held
-- card's dollars effect IS the scored card, so the reference shows the popup's own juice_up and no 0.28 (held, held-gold3-mime fixtures).
-- CLASS: the mod copied a row from vanilla's unpatched loop that the SMODS reference loop does not run.
-- The ease_dollars is the money render's job here (the stream pays it, scoring.lua dollars_first puts it ahead of the popup), so no row.
-- A held x_mult at round end has no vanilla row (SE:171-233 only pays h_dollars and extras), so there is no x_mult row.
--

local PLUS_PERCENT = 1.0

local GROUPS = {
	-- SE:222-223: the ease and the dollars popup at the card's held percent, both the SMODS dollars key's own (effect animations.money)
	dollars = {
		{ game_call = "effect", key = "dollars", card = "$ctx.anchor", amount = "$ctx.amount", percent = "$ctx.percent", cite = "SE:222-223" },
	},
	-- card.lua:1371: the "+1 <set>" popup on the source card, right behind the Planet's materialize (card.lua:1364): SMODS's message key, whose
	-- 'extra' popup juices and voices generic1 itself. Vanilla passes a nil percent (CE:780 draws 0.9-1.1); the row takes the fixed midpoint
	-- PLUS_PERCENT instead, as player.lua does for a message popup, so a built cest percent is never nil (3b).
	plus = {
		{ game_call = "effect", key = "message", card = "$ctx.anchor", percent = "$ctx.percent", extra = { message = "$ctx.msg", colour = "$ctx.colour" },
			cite = "card.lua:1371" },
	},
}
local ORDER = { "dollars", "plus" }
local rows = (function()
	local out = {}
	for _, g in ipairs(ORDER) do for _, r in ipairs(GROUPS[g]) do out[#out + 1] = r end end
	return out
end)()

-- build(entry, ctx, fill): the rows of ONE group (ctx.group); an unknown group is a bug, so it raises.
local function build(entry, ctx, fill)
	local group = GROUPS[ctx and ctx.group]
	if not group then error("effect_animations.round_end: unknown group " .. tostring(ctx and ctx.group)) end
	return fill(group, entry, ctx)
end

-- SE:176: the pitch fraction of a held card's popup. i = the card's place in the hand, n = the hand size, rep = j - 1 (a repetition pass is 2+).
local function percent(i, n, rep)
	return (i - 0.999) / (n - 0.998) + (tonumber(rep) or 0) * 0.1
end

-- The order of one held card's pass. Vanilla gathers a card's effects FIRST (SE:180): a Blue Seal's "+1 Planet" and its queued Planet come out of
-- that call (card.lua:1040-1062); only then does the loop pay h_dollars (SE:221-224). The server lists a pass as DOLLARS then CREATE, so each held
-- pass's SEAL CREATEs move ahead of that card's DOLLARS of the same pass (render order only: a new list, the entries are not mutated).
local function order(entries)
	if type(entries) ~= "table" then return entries end
	local out, taken = {}, {}
	local function same_pass(a, b)
		return a.cardId ~= nil and a.cardId == b.cardId and (a.rep or 0) == (b.rep or 0) and a.phase == "HELD" and b.phase == "HELD"
	end
	for i, e in ipairs(entries) do
		if not taken[i] then
			if type(e) == "table" and e.kind == "DOLLARS" and e.phase == "HELD" then
				for j = i + 1, #entries do
					local f = entries[j]
					if type(f) == "table" and f.kind == "CREATE" and f.origin == "SEAL" and same_pass(e, f) then
						taken[j] = true; out[#out + 1] = f
					elseif not (type(f) == "table" and f.kind == "CREATE") then
						break
					end
				end
			end
			out[#out + 1] = e
		end
	end
	return out
end

-- A joker that destroys ITSELF at the end of the round (Turtle Bean / Popcorn / Ramen / Gros Michel / Cavendish: card.lua:2896-2916, :3419-3430)
-- queues its pinch event INSIDE its calculate and only then returns its message, so the effect animation plays tarot1 + the pinch, then the message's popup
-- (vanilla: tarot1 0.23 s, 'Eaten!' 0.25 s). The server lists the joker's MESSAGE first, then its DESTROY; the DESTROY goes ahead of the
-- trailing MESSAGE entries of the SAME joker (render order only: a new list). One rule keyed by the entry's shape (origin JOKER, target ==
-- source), never by joker.
local function self_destroy_first(entries)
	if type(entries) ~= "table" then return entries end
	local out = {}
	for _, e in ipairs(entries) do
		local at = #out + 1
		if type(e) == "table" and e.kind == "DESTROY" and e.origin == "JOKER" and e.targetUid ~= nil and e.targetUid == e.sourceUid then
			while at > 1 do
				local p = out[at - 1]
				if type(p) == "table" and p.kind == "MESSAGE" and p.origin == "JOKER" and p.sourceUid == e.sourceUid then at = at - 1 else break end
			end
		end
		table.insert(out, at, e)
	end
	return out
end

local function copy(t)
	local o = {}
	for k, v in pairs(t) do o[k] = v end
	return o
end

-- The table walk. `ops` = the step builder's ops for the ordered stream, `entries` = that stream, `uids` = the held cards' uids in hand order (false
-- for a card with no uid: it still holds its slot, n = #uids), `fill` = present.fill, `name_of(key)` -> msg, colour for a created card's popup.
-- Returns a NEW list: each held DOLLARS popup carrying its dollars-key row at the held percent,
-- and a "+1 <set>" popup op right behind each CREATE's materialize. Every other op keeps its place.
local function shape(ops, entries, uids, fill, name_of)
	local at, n = {}, #(uids or {})
	for i, uid in ipairs(uids or {}) do if uid then at[uid] = i end end
	local out = {}
	for _, op in ipairs(ops or {}) do
		local e = type(op) == "table" and op.entry ~= nil and entries and entries[op.entry] or nil
		local uid = op.p == "text" and op.msg == nil and op.anchor and op.anchor.uid or nil
		if uid ~= nil and at[uid] and type(e) == "table" and e.kind == "DOLLARS" then
			-- A HELD dollars popup belongs to the round end (SE:222-223 at the held percent): this row REPLACES the step builder's money.lua
			-- popup row (U:1321, same cest dollars game call at the play percent), so the popup is voiced exactly once.
			local o = copy(op)
			o.pct = percent(at[uid], n, e.rep or 0)
			o.rows = build(e, { group = "dollars", anchor = op.anchor, amount = op.amt or e.amount, percent = o.pct }, fill)
			out[#out + 1] = o
		else
			out[#out + 1] = op
		end
		if type(e) == "table" and e.kind == "CREATE" and op.p == "materialize" and name_of then
			local msg, colour = name_of(op.key, e.style)
			if msg then
				out[#out + 1] = { p = "text", anchor = op.anchor, msg = msg, colour = colour, entry = op.entry, pct = PLUS_PERCENT,
					rows = build(e, { group = "plus", anchor = op.anchor, msg = msg, colour = colour, percent = PLUS_PERCENT }, fill) }
			end
		end
	end
	return out
end

return { plus_percent = PLUS_PERCENT, rows = rows, groups = GROUPS, order = ORDER, build = build, percent = percent, order_entries = function(entries) return self_destroy_first(order(entries)) end, self_destroy_first = self_destroy_first, shape = shape }
