-- Decides whether a joker should do its small repeating shake because its next trigger is ready.
-- It only reads two fields the server puts on each joker row. No game objects are touched here.
--
-- Technical notes:
-- Vanilla does this by joker name (DNA, Trading Card, Invisible Joker, Loyalty Card), which our j_srv_* jokers do not have. So the
-- server's joker row says it: `armed` (the next trigger is ready) and `armedStartContexts` (what starts the shake). Plain data in,
-- boolean out; no G, no Card.
--
--   CLASS: the mod kept a second, derived copy of the engine's "is this joker ready" decision (per-key rules over view counters and the
--   display text), which drifts from the server; the row now carries the one answer.
-- Pure file: loaded through ctx.load_lib in the game, loadfile in a bare spec ctx.
--

local function count_of(view, field)
	local c = view[field]
	return type(c) == "number" and c or nil
end

-- The owned joker row with this uid (a hidden / face-down slot has no key and is never active), or nil.
local function row_of(view, uid)
	if type(view) ~= "table" or type(view.jokers) ~= "table" or uid == nil then return nil end
	for _, row in ipairs(view.jokers) do
		if type(row) == "table" and row.uid == uid and row.key ~= nil then return row end
	end
	return nil
end

-- Is the joker with this uid active in this view? (the server's flag)
local function active(view, uid)
	local row = row_of(view, uid)
	return row ~= nil and row.armed == true
end

-- Does this row's joker ever arm? (the server sent it start contexts)
local function row_can_arm(row)
	return type(row) == "table" and type(row.armedStartContexts) == "table"
end

-- Does the row's shake loop START in vanilla context `ctx`?
local function row_starts_in(row, ctx)
	if not row_can_arm(row) then return false end
	for _, c in ipairs(row.armedStartContexts) do
		if c == ctx then return true end
	end
	return false
end

-- Does this view say the blind's OPENING deal just landed (vanilla's first_hand_drawn gate, game.lua:3227-3228: hands_played == 0 and
-- discards_used == 0 and facing the blind)? Vanilla starts DNA's and Trading Card's loops only from that context.
local function first_hand_drawn(view)
	if type(view) ~= "table" or view.phase ~= "BLIND_ACTIVE" or count_of(view, "handsPlayed") ~= 0 then return false end
	local used = count_of(view, "discardsUsed")
	return used == nil or used == 0 -- an older messages view carries no discards-used count: the hands-played count alone decides
end

-- The uids whose shake loop STARTS in vanilla context `ctx`: active in `view` (the reply's), not active in `pre_view` (nil = no earlier view,
-- so every active joker), and the row's start contexts name `ctx` (`has_site(row, ctx)` overrides that in a spec).
-- Server-vs-server and pure: the START effect animation is the caller's (the entry that arms it); this only answers which jokers.
local function starts(view, pre_view, ctx, has_site)
	has_site = has_site or row_starts_in
	local out = {}
	if type(view) ~= "table" or type(view.jokers) ~= "table" then return out end
	for _, row in ipairs(view.jokers) do
		if type(row) == "table" and row.uid ~= nil and row.key ~= nil and row_can_arm(row) and has_site(row, ctx)
			and active(view, row.uid) and not (pre_view ~= nil and active(pre_view, row.uid)) then
			out[#out + 1] = row.uid
		end
	end
	return out
end

-- Does any owned joker in this view ever arm? (the play / discard / round-end sync only matters then)
local function any_can_arm(view)
	for _, row in ipairs((type(view) == "table" and view.jokers) or {}) do
		if row_can_arm(row) then return true end
	end
	return false
end

return { active = active, can_arm = row_can_arm, first_hand_drawn = first_hand_drawn, starts = starts, starts_in = row_starts_in, any_can_arm = any_can_arm }
