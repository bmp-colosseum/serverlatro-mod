-- Animation recipe for the parts of a played hand that the mod still writes itself.
-- Most of the play animation is the game's own evaluate_play (called from lib/hooks/scoring.lua). Plain data.
--
-- Technical notes:
-- What the mod still writes itself of a played hand. The frame itself (the scoring cards rising, the hand name, the holds, the total,
-- the round-score ease, the clear) is the game's own G.FUNCS.evaluate_play, called once per accepted play by lib/hooks/scoring.lua with
-- the reply's facts (lib/render/play_core.lua); none of it is written out here.
-- What is left is ONE group, the un-highlight of the scoring cards (it sits inside the SMODS walk that the per-call proxy answers), and
-- `rewrite`, the per-op choices for the reply's own entries. Pure data: nothing runs at load except locals and the return.
-- CLASS: a hand-written copy of a vanilla / SMODS presentation chain drifts from the function it copied.

local GROUPS = {
	-- fork src/utils.lua:2354-2361 (SMODS.calculate_destroying_cards, the walk the per-call proxy answers): the un-highlight, one per
	-- scoring card. The ONE row of the frame the mod still plays; every other effect animation is the game's own evaluate_play.
	sink_card = {
		{ game_call = "highlight_card", card = "$ctx.card", percent = "$ctx.percent", dir = "down", cite = "SE:954" },
	},
}

-- The flat seed list the generic specs walk (cite / game call / allowlist checks).
local ORDER = { "sink_card" }
local rows = (function()
	local out = {}
	for _, g in ipairs(ORDER) do
		for _, r in ipairs(GROUPS[g]) do out[#out + 1] = r end
	end
	return out
end)()

-- build(entry, ctx, fill): the rows of ONE group (ctx.group); an unknown group is a bug, so it raises.
local function build(entry, ctx, fill)
	local group = GROUPS[ctx and ctx.group]
	if not group then error("effect_animations.play: unknown group " .. tostring(ctx and ctx.group)) end
	return fill(group, entry, ctx)
end

-- Vanilla juices the JOKER before a per-card joker effect's status text (juice_card(effects[ii].card), state_events.lua:703-752;
-- common_events.lua:1120-1125 defines juice_card), the status text itself landing on the scored / held card (Wrathful Joker's +Mult on a
-- Spade). The server's entry for that step is origin JOKER, phase PLAYED / HELD, scoped to a cardId. Returns the joker's anchor ({ uid, slot }:
-- the outermost copier when one relayed the effect, since that is the card Balatro juices), or nil when the entry is not such a step.
local function joker_juice_anchor(e, kind_style)
	if type(e) ~= "table" or e.origin ~= "JOKER" or e.cardId == nil then return nil end
	if e.phase ~= "PLAYED" and e.phase ~= "HELD" then return nil end
	if not kind_style(e.kind).juiced then return nil end
	if e.copierUid ~= nil or e.copierSlot ~= nil then return { uid = e.copierUid, slot = e.copierSlot } end
	if e.sourceUid ~= nil or e.slot ~= nil then return { uid = e.sourceUid, slot = e.slot } end
	return nil
end

-- rewrite(ops, entries, facts, opts, d): the step builder's ops for one played hand, each as the op the event player voices. `facts` is
-- lib/render/play_core.lua play_facts for the same reply. No frame op is added: the rise, the name, the holds, the total and the clear are
-- the game's own evaluate_play, and lib/render/play_core.lua play_segments cuts this list by the site native raises each run at.
--   * HOOK_DISCARD ops are `none` for the targets the mod's press moved (opts.press_moved: uid -> true) and hook_discard for the rest
--   * a BALANCE entry's totals op is marked `balance` (the event player calls the game's own step for it) and its text op is `none`
--   * a destroyed playing card's dissolve is `none`: it leaves through native's one destroy effect animation (the proxy's destroying-cards answer)
--   * a joker's own dollars reply is the '$n' message and its ease; a create's "+1" text sits where vanilla queues it
-- `d` injects the shell hook points: d.dollars_first(ops, entries) (the money reorder), d.warn(msg), d.kind_style(kind).
local function rewrite(ops, entries, facts, opts, d)
	local out = {}
	local balance_totals = {}
	for _, op in ipairs(ops or {}) do
		local ent = type(op) == "table" and op.entry ~= nil and (entries or {})[op.entry] or nil
		if op.p == "totals" and type(ent) == "table" and ent.kind == "BALANCE" then balance_totals[op.entry] = true end
	end
	local press_moved = type(opts) == "table" and type(opts.press_moved) == "table" and opts.press_moved or nil
	local final = facts.final_index
	for _, op in ipairs(ops or {}) do
		local e = op.entry and entries and entries[op.entry] or nil
		local kind = type(e) == "table" and e.kind or nil
		-- the destroying_card pass: the jokers' calc that creates (Sixth Sense) and destroys, between the un-highlight and the dissolve
		local destroying_pass = op.entry ~= nil and (final == nil or op.entry < final) and type(e) == "table"
			and e.origin == "JOKER" and e.phase == "FINAL" and (kind == "CREATE" or kind == "DESTROY")
		local o = op
		local text_after
		if kind == "HOOK_DISCARD" and op.p == "discard" then
			if press_moved ~= nil and press_moved[op.uid] then
				o = { p = "none", reason = "hook_press", entry = op.entry }
			else
				o = { p = "hook_discard", uid = op.uid, entry = op.entry, sound = "hook_discard" } -- the style sound (STYLE.sound.hook_discard), voiced by the owner inside the move's event
			end
		elseif kind == "BALANCE" and op.p == "totals" then
			o = { p = "totals", chips = op.chips, mult = op.mult, entry = op.entry, balance = true } -- the event player CALLS vanilla's own step for it (lib/basic_animations.lua balance)
		elseif kind == "BALANCE" and op.p == "text" and balance_totals[op.entry] then
			o = { p = "none", reason = "balance", entry = op.entry } -- vanilla's own step shows this entry's text
		elseif kind == "BALANCE" and op.p == "text" then
			d.warn("[PLAY] BALANCE text op kept: no totals op to rewrite for entry " .. tostring(op.entry)) -- residual, never dropped silently
		elseif kind == "DESTROY" and op.p == "dissolve" and op.uid ~= nil and facts.destroy_of_entry[op.uid] == op.entry and facts.playing[op.uid] then
			o = { p = "none", reason = "played_destroy", entry = op.entry }
		elseif kind == "DESTROY" and op.p == "dissolve" and op.uid ~= nil and facts.pre_glass[op.uid] then
			-- a Glass card destroyed outside the hand's own pass still shatters (vanilla card:shatter()); a render choice only
			o = {}
			for k, v in pairs(op) do o[k] = v end
			o.glass = true
		elseif kind == "LEVELUP" and op.p == "level" and facts.level_rows and facts.level_rows[op.entry] then
			-- the played hand's row after THIS entry is the entries' own (lib/render/play_core.lua level_rows): the step builder's view lookup only
			-- knows the first and the last level of a reply, so a level in between (the Arm's take under Space Joker) had no values
			o = {}
			for k, v in pairs(op) do o[k] = v end
			o.chips, o.mult = facts.level_rows[op.entry].chips, facts.level_rows[op.entry].mult
		elseif kind == "DOLLARS" and op.p == "text" and op.type == "dollars" and type(e) == "table" and e.origin == "JOKER" and d.kind_style(kind).joker_says[e.phase] == true then
			-- a joker's own dollars reply (the kind row's joker_says) eases first and returns a '$n' MESSAGE through the 'jokers' path of
			-- calculate; a per-card reply keeps the 'dollars' popup (coin3); dollars_first leads the ease
			local amt = tonumber(e.amount) or 0
			o = { p = "text", anchor = op.anchor, type = "jokers", pct = op.pct, colour = "MONEY", entry = op.entry,
				msg = (amt < 0 and "-$" or "$") .. tostring(math.abs(amt)) }
		elseif kind == "DOLLARS" and op.carried and type(e) == "table" and e.origin == "JOKER" and d.kind_style(kind).joker_says[e.phase] == true then
			o = { p = "ease", counter = "dollars", by = op.by, to = op.to, entry = op.entry } -- the message above has no dollars key: this op eases
		end
		if kind == "LEVELUP" and o.p == "level" and o.inplay and (o.chips == nil or o.mult == nil) then
			d.warn("[PLAY] level effect animation of entry " .. tostring(op.entry) .. " (" .. tostring(o.hand) .. ") has no row: the hand text will not move") -- residual, never silent
		end
		if kind == "CREATE" and op.p == "materialize" then
			-- the vanilla "+1 Tarot" / "+1 Joker" text on the source card. The play stream queues it AHEAD of the materialize op; vanilla queues the
			-- create first and the popup second where it was measured (Blue Seal, done by effect animations.round_end.shape at the round end).
			-- a joker's own main-phase effect (Superposition) reaches the text through the 'jokers' path of vanilla's calculate step; the
			-- render is the same code as 'extra', the voiced type is the joker's
			local text = { p = "create_text", key = op.key, style = op.style, anchor = op.anchor, entry = op.entry,
				main = (type(e) == "table" and e.origin == "JOKER" and e.phase == "JOKER_MAIN") or nil }
			-- the destroying_card calc queues the create first and the text second (Sixth Sense), as the round end does; a joker's own create
			-- (8 Ball) queues the create inside calculate_joker and returns the message after it
			if destroying_pass or (type(e) == "table" and e.origin == "JOKER") then text_after = text else out[#out + 1] = text end
		end
		if o.p == "text" and type(e) == "table" and e.origin == "JOKER" and type(e.jokerValues) == "table" and (e.slot ~= nil or e.sourceUid ~= nil) then
			-- the acting joker's numbers after this step ride its text op (the outermost copier is the card that shows them)
			local c = {}
			for k, v in pairs(o) do c[k] = v end
			c.jd_values = e.jokerValues
			c.jd_anchor = (e.copierUid ~= nil or e.copierSlot ~= nil) and { uid = e.copierUid, slot = e.copierSlot } or { uid = e.sourceUid, slot = e.slot }
			o = c
		end
		if o.p == "text" then
			local ja = joker_juice_anchor(e, d.kind_style)
			if ja then out[#out + 1] = { p = "juice", anchor = ja, entry = op.entry } end
		end
		out[#out + 1] = o
		if text_after then out[#out + 1] = text_after; text_after = nil end
	end
	return d.dollars_first(out, entries) -- vanilla eases the money before the popup
end

return { rows = rows, groups = GROUPS, order = ORDER, build = build, rewrite = rewrite, joker_juice_anchor = joker_juice_anchor }
