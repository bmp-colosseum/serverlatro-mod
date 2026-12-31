-- Part 2 of the animation player: plays the list built by lib/animation_steps.lua, one small animation per kind of step
-- (text popup, joker shake, score totals, money, new card appears, card dissolves, discard, and so on).
-- This is the half that calls the game. lib/player.lua loads it.
--
-- Technical notes:
-- One basic animation per kind of step: text, juice, totals, walk, ease, materialize, dissolve, discard, restamp, level, none. This half
-- touches G: every native call of the player is here. Loaded by lib/player.lua after lib/animation_steps.lua; not a module of its own
-- (listed under `parts` in test/support/bridge_files.lua).
--
-- P (in): what lib/animation_steps.lua published. P (out): P.op_rows (animation_steps reads it for a queued reply), and for the runner
-- P.g, P.queue_event, P.BASIC_ANIMATION, P.release_dissolve_marks, P.reset_creates.
--

return function(S, F, ctx, M, P) --@wrap
local log = ctx.log --@wrap
local Present, Core, FLOWS, CV, NAME_OF_KEY = P.Present, P.Core, P.FLOWS, P.CV, P.NAME_OF_KEY --@wrap
local use_create_effect_animation, PERCENT_STEP = P.use_create_effect_animation, P.PERCENT_STEP --@wrap

-- ---- the emitter (the only G-toucher) -------------------------------------------------------------------------------

local function g() return rawget(_G, "G") end

local AREAS = { "hand", "play", "jokers", "consumeables", "discard", "deck" }
-- uid -> card resolution: the stamped slatro_uid in a native area; a uid-less anchor falls back to the joker row position
-- (a face-down joker has a slot and no uid).
local USE_CARDS = setmetatable({}, { __mode = "v" }) -- "use-anchor-N" -> the consumable being used (see M.pin_use_card)
function M.pin_use_card(uid, card) if uid ~= nil and card ~= nil then USE_CARDS[uid] = card end end
local function resolve(uid, slot)
	local G = g()
	if not G then return nil end
	if uid ~= nil then
		for _, name in ipairs(AREAS) do
			local area = G[name]
			for _, c in ipairs((area and area.cards) or {}) do
				if c.slatro_uid == uid then return c end
			end
		end
		-- a pack pick's consumable is in no area while it is used (pack_cards -> nowhere -> dissolve); the card the use stamped is the anchor
		return USE_CARDS[uid]
	end
	if slot ~= nil and G.jokers and G.jokers.cards then return G.jokers.cards[slot + 1] end
	return nil
end
M.resolve = resolve

-- Every mod start_materialize goes through here (F.materialize in the bootstrap): one emitter per card, never a second on top of
-- create_card's own. A bare spec ctx without F.materialize starts it directly.
function M.materialize_card(card)
	if not card then return false end
	if F.materialize then return F.materialize(card) end
	if card.start_materialize then card:start_materialize(); return true end
	return false
end

-- THE create op: for every server CREATE / COPY the card's ENTRANCE (is there a start_materialize at all) and the ORDER of its two native
-- calls are the presenter's create style (lib/present.lua create_entrance), never the op's own rule or a table here.
-- `info` = { origin = "JOKER"|"CONSUMABLE"|"TAG"|..., source = the entry's key, context = the vanilla context (a joker's), area =
-- "jokers"|"consumeables", from = the uid of the card a COPY copies (the entry's cardId; the copy starts on it, copy_card common_events.lua:2157) }. The site names its entrance (Riff-raff, Ankh's copy), or create_card's own consumable entrance applies
-- (common_events.lua:2131, unless skip_materialize), or neither: Judgement / The Soul / Wraith / Top-up (create_card of a joker),
-- Invisible Joker / Perkeo (copy_card) emplace the card with NO entrance, exactly like vanilla.
--   CLASS: the one create op decided by its own rule WHETHER a created card gets an entrance (and in which order), instead of reading it
--   from the creating site in the game source.
function M.create_entrance(info) return CV.create_entrance(info) end
function M.create_card(uid, key, info, nofx)
	local animation_steps = M.create_entrance(info)
	if animation_steps and animation_steps.entrance == false then nofx = true end -- the site has no start_materialize: the card is emplaced with no entrance
	if animation_steps and animation_steps.order and animation_steps.order[1] == "emplace" and not nofx then
		local made = F.spawn_created(uid, key, true, info.from)
		if made then M.materialize_card(M.resolve(uid)) end
		return made
	end
	return F.spawn_created(uid, key, nofx, type(info) == "table" and info.from or nil)
end

local function queue_event(ev)
	local G = g()
	ev.slatro_tag = "player"
	ev.handy_never_modify = true -- a plain field an event-rewriting mod's add_event wrap honours: the player's steps keep their queue, blocking and delay
	if F.bb_event then return F.bb_event(ev) end
	return G.E_MANAGER:add_event(ev)
end

local function palette(name)
	local G = g()
	if not (G and G.C and type(name) == "string") then return nil end
	local t = G.C -- dotted paths ("SECONDARY_SET.Planet") walk nested colour tables
	for part in name:gmatch("[^.]+") do t = type(t) == "table" and t[part] or nil end
	return t
end
M.palette = palette

local BASIC_ANIMATION = {}
-- uid -> count of materialize effect animations queued but not yet run. A follow-up op on such a uid (restamp, juice, text, dissolve, discard)
-- is queued behind the materialize and resolves its card WHEN ITS OWN BEAT RUNS (the card exists by then); see defer_if_pending.
local PENDING_MAT = {}
local LEAD_GROUP = nil -- the creates of one consumable's `after create_lead` event (card.lua:1311): { fired, source, create_effect_animation... }
-- True while a create effect animation queued for `uid` has not played yet (it resolves the card and starts its materialize itself).
function M.materializing(uid) return uid ~= nil and PENDING_MAT[uid] ~= nil end
local IN_DEFERRED = false
local IN_EVENT_ROW = false
-- ---- row playback through F.game_call -------------------------------------------------------------------------------------
-- text / juice / totals no longer hold native calls of their own: an op carries the game call rows present.effect_animations built (op.rows) and the
-- three primitives play them through the bootstrap's F.game_call adapters (serverlatro.lua; each raises S.PRESENTING for its native call).
-- An op without rows (a kind not yet migrated, or an op the scoring.lua post-passes synthesise: held_juice, create text) gets the rows
-- op_rows derives from its own fields. With no F.game_call (a bare spec ctx) DIRECT plays the same row through the same native.
local DIRECT = {
	cest = function(r)
		local f = rawget(_G, "card_eval_status_text")
		if f then f(r.card, r.type, r.amount, r.percent, nil, r.extra) end
	end,
	hand_text = function(r)
		local f = rawget(_G, "update_hand_text")
		if f then f(r.config or {}, r.vals or {}) end
	end,
	play_area_status_text = function(r)
		local f = rawget(_G, "play_area_status_text")
		if f then f(r.text, r.silent) end
	end,
	play_sound = function(r) if P.sound then P.sound(r.code, r.pitch, r.volume) end end, -- a BARE SPEC's executor only (in game the rows reach the bootstrap adapter F.game_call.play_sound); P.sound is the family's one play_sound call
	juice_up = function(r) if r.card and r.card.juice_up then r.card:juice_up(r.scale, r.rot_amount) end end,
	delay = function(r)
		local f = rawget(_G, "delay")
		if f then f(r[1]) end
	end,
	ease_dollars = function(r)
		local f = rawget(_G, "ease_dollars")
		if f then f(r.amount, r.instant) end
	end,
	juice_card = function(r)
		local card, Event = r.card, rawget(_G, "Event")
		if Event and g() and g().E_MANAGER then
			queue_event(Event({ trigger = "immediate", func = function() card:juice_up(0.7); return true end }))
		else
			card:juice_up(0.7)
		end
	end,
}
DIRECT.effect = ctx.load_lib("lib/render/effect.lua")(S) -- one native effect key with the server values
local function game_call_fn(name) return (F.game_call and F.game_call[name]) or DIRECT[name] end

-- a vanilla loc string row message { key, amount } -> its text (a plain string passes through)
local function message_of(m)
	if type(m) ~= "table" then return m end
	local loc = rawget(_G, "localize")
	if m.plain then return loc and loc(m.key) or m.key end
	return loc and loc({ type = "variable", key = m.key, vars = { m.amount } }) or tostring(m.amount)
end

-- The rows of an op that carries none: one cest / juice_card / hand_text row from the op's own fields.
local function op_rows(op, p)
	p = p or op.p
	if p == "juice" then
		return P.effect_key_rows(op.anchor)
	end
	if p == "totals" then
		local vals = { chips = op.chips, mult = op.mult }
		if op.only == "chips" then vals = { chips = op.chips } elseif op.only == "mult" then vals = { mult = op.mult } end
		return { { game_call = "hand_text", config = { delay = 0 }, vals = vals, cite = "GO:4010-4014" } }
	end
	if op.msg ~= nil then
		return { { game_call = "cest", card = op.anchor, type = op.type == "jokers" and "jokers" or "extra", percent = op.pct,
			extra = { message = op.msg, colour = op.colour, delay = op.delay }, cite = "CE:779" } }
	end
	return { { game_call = "cest", card = op.anchor, type = op.type, amount = op.amt, percent = op.pct, cite = "CE:809-858" } }
end

-- The rows whose `card` is an anchor resolved when the row plays (a created card, a converted hand card, the eaten joker).
local CARD_GAME_CALLS = { flip_card = true, tilt = true, pinch = true, remove_card = true, set_seal = true, juice_until = true, dissolve = true, start_materialize = true }
-- the active shake (lib/hooks/consumables.lua F.start_active_loop / F.active_set_view): a start row's card is the joker the loop shakes
DIRECT.juice_until = function(r) if F.start_active_loop then F.start_active_loop(r.card, r.view) end end
DIRECT.active_view = function(r) if F.active_set_view then F.active_set_view(r.view) end end
DIRECT.flip_card = function(r) if r.card.flip then r.card:flip() end end
DIRECT.tilt = function(r) if r.card.T then r.card.T.r = -0.2 end end
DIRECT.pinch = function(r)
	if r.card.states and r.card.states.drag and r.card.children and r.card.children.center and r.card.children.center.pinch then
		r.card.states.drag.is = true
		r.card.children.center.pinch.x = true
	end
end
-- a target another card destroys: the renderer lets go of it, then Card:start_dissolve in the default colours over the row's time
-- How a destroyed card leaves: a Glass break shatters (vanilla card:shatter()), anything else dissolves. ONE choice for every destroy
-- (dissolve_now below and the dissolve row): `glass` is the pre-view's read when the op has it, else vanilla's own decider ctx.shatters.
local function leave_card(card, glass, silent, time)
	if glass == nil then glass = ctx.shatters and ctx.shatters(card) end
	if glass and card.shatter then card:shatter()
	elseif card.start_dissolve then card:start_dissolve(nil, silent, time) end
end
DIRECT.dissolve = function(r)
	local rr = F.render and F.render.renderer
	if rr and rr.active and rr.active() and rr.retire then pcall(rr.retire, r.card) end
	r.card.slatro_dissolving = true -- leaving natively: the hand fixer and the settle leave it be
	leave_card(r.card, nil, nil, r.time)
end
DIRECT.boss_disable = function() if F.boss_disable_effect_animation then pcall(F.boss_disable_effect_animation) end end
-- a joker's round-start counter move (lib/effect_animations/counter.lua): vanilla's own eases, fed the server's amounts
DIRECT.ease_discard = function(r)
	local f = rawget(_G, "ease_discard")
	if f then f(r.amount, r.instant, r.silent) end
end
DIRECT.ease_hands = function(r)
	local f = rawget(_G, "ease_hands_played")
	if f then f(r.amount, r.instant) end
end
-- the server's counters, from the END of the queue: behind vanilla's own ease events (which the row's event queued) and the boss's
-- r.view: the view the stream started with (lib/calc.lua stamps it on the row); never the latest S.VIEW, which a push may have replaced
DIRECT.queue_counters = function(r)
	local rr = F.render.renderer
	if rr and rr.queue_counters and r and r.view then pcall(rr.queue_counters, r.view, nil) end
end
-- A playing card a joker makes into the hand: built from the SERVER's hand row (never a native copy_card / pool roll), then vanilla's own
-- calls in vanilla's order: add_to_deck, the hand emplace, the card hidden until its materialize row. `unsealed`: the card is laid without
-- the row's seal, which a set_seal row lands audibly. The built card is handed to the later rows through the `into` anchor.
DIRECT.hand_card = function(r)
	local rr, G = F.render.renderer, g()
	if not (rr and rr.build_card and G and G.hand and type(r.row) == "table") then return end
	local row = r.row
	if r.unsealed then
		row = {}
		for k, v in pairs(r.row) do row[k] = v end
		row.seal = nil
	end
	local card = rr.build_card(row)
	if not card then return end
	-- `made_in = "hand"`: the card is MADE in the hand, so it starts where create_playing_card constructs it, on the hand area's own corner
	-- (common_events.lua:2210, Card(_area.T.x, _area.T.y)), and glides from there to its seat. The pile (G.deck.T, where build_card
	-- constructs a DEALT card) is the wrong start for it: the flight length then depended on which seat the random rank sorted into.
	-- Placed here, while the card is hidden and not yet in any area: the one build, never a move after it is visible.
	if r.made_in == "hand" and G.hand.T and card.hard_set_T then
		card:hard_set_T(G.hand.T.x, G.hand.T.y, card.T.w, card.T.h)
	end
	card.slatro_seal = r.row.seal
	card:add_to_deck()
	G.hand:emplace(card)
	card.states.visible = nil
	if type(r.into) == "table" then r.into.native = card end
end
DIRECT.start_materialize = function(r)
	local colour = r.colour ~= nil and palette(r.colour) or nil
	r.card:start_materialize(colour ~= nil and { colour } or nil)
end
DIRECT.set_seal = function(r)
	local w = ctx.messages or ctx.load_lib("lib/messages.lua")
	local seal = w.seal_name(r.sc and r.sc.seal or r.card.slatro_seal)
	if seal and r.card.set_seal then r.card:set_seal(seal, nil, true) end
end
-- the hand takes the view's order (the one cleanup every entry into the hand takes; vanilla sorts the hand at the same place)
DIRECT.cleanup_hand = function()
	local rr = F.render.renderer
	if rr and rr.cleanup_hand then rr.cleanup_hand() end
end
-- a joker / consumable copy: the ONE create op (M.create_card), the server's uid and key, the creating site in `info`
DIRECT.create_card = function(r) M.create_card(r.uid, r.key, r.info) end
DIRECT.remove_card = function(r)
	-- the card leaves its area by Card:remove's own first line (card.lua:4730 `self.area:remove_card(self)`): no hand-typed copy ahead of it
	-- Card:remove's remove_from_deck queues an in-blind Blind:set_blind(nil,true) (native re-deciding the debuffs) unless the card is
	-- from_quantum; while the renderer owns the round that re-decision is the server's
	local rr = F.render.renderer
	if rr and rr.active and rr.active() and not r.card.slatro_view_owned then r.card.from_quantum = true end
	if r.card.remove then r.card:remove() end
end
-- A held card the renderer owns takes a conversion in place (renderer.convert_in_place: vanilla's mutators on the same object); the
-- renderer's rebuild (a fresh card) stays the hand reconciler's tool for a view-vs-native identity diff, never a conversion's.
local function renderer_in_place(card)
	local rr = F.render and F.render.renderer
	local G = g()
	if not (rr ~= nil and rr.convert_in_place ~= nil and rr.active ~= nil and rr.active() and G ~= nil and G.hand ~= nil
		and G.hand.cards ~= nil and card ~= nil) then return false end
	-- the same membership test as hooks/hand.lua renderer_owns (one answer to "the renderer owns this held card")
	for _, c in ipairs(G.hand.cards) do if c == card then return true end end
	return false
end
DIRECT.restamp_card = function(r)
	if renderer_in_place(r.card) then F.render.renderer.convert_in_place(r.card, r.sc); return end
	F.hand_restamp(r.card, r.sc)
end
local materialize_now
-- An anchor { uid, slot } or { used = true } (the consumable being used) -> the native card, resolved when the row plays.
local function card_of(a)
	if a.used then return M.used_consumable() end
	if a.native then return a.native end -- a walk answer's card (lib/calc.lua): the walk already holds the native card
	return resolve(a.uid, a.slot)
end

-- A walk answer's event is vanilla's own shape on vanilla's own queue: no mod mark, no player tag (the walk is native's).
local function walk_event(ev) return g().E_MANAGER:add_event(ev) end


-- Play one op's rows in order. A row's `card` is the animation steps's anchor { uid, slot }; it is resolved to the native card when the row plays.
-- `op.inline` (a conversion): with no event queue (a bare spec) an event row runs its nested rows at once, as vanilla's cadence would have.
local function play_rows(op, rows)
	for _, row in ipairs(rows) do
		local r = CV.resolve_row(row) -- a copy; a row built through Present.fill is already resolved (the resolver is idempotent)
		local a = type(r.card) == "table" and r.card or {}
		if r.needs ~= nil and not (type(r.needs) == "table" and card_of(r.needs)) then
			-- the row hangs on a card an earlier row of the flow was to make, and none was made: it does not play
		elseif r.game_call == "cest" or r.game_call == "effect" then
			local card = card_of(a)
			local msg = r.extra and r.extra.message
			if not card and (r.running ~= nil or r.key == "dollars") then
				-- a key with no card to speak on still moves the readout / eases the money: SMODS's own switch drops the key's popup
				r.card, r.extra = nil, { remove_default_message = true, instant = r.extra and r.extra.instant }
				game_call_fn("effect")(r)
			elseif not card then
				-- no card to anchor on (Not Allowed!, Balanced!): vanilla's play-area text, silent so the row's sound is the only one
				local pas = type(msg) == "string" and game_call_fn("play_area_status_text") or nil
				if pas then pas({ game_call = "play_area_status_text", text = msg, silent = op.sound ~= nil, cite = "CE:445" }) end
			elseif game_call_fn(r.game_call) then
				r.card, r.percent = card, op.pct or r.percent
				if r.extra then
					local extra = {}
					for k, v in pairs(r.extra) do extra[k] = v end
					extra.message = message_of(extra.message)
					if type(extra.colour) == "string" then extra.colour = palette(extra.colour) end
					r.extra = extra
				end
				game_call_fn(r.game_call)(r)
			end
		elseif r.game_call == "juice_card" then
			local card = resolve(a.uid, a.slot)
			if card and card.juice_up then
				if IN_DEFERRED or IN_EVENT_ROW then card:juice_up(0.7) else r.card = card; game_call_fn("juice_card")(r) end
			end
		elseif r.game_call == "juice_up" then
			-- the anchor resolves WHEN THE ROW PLAYS (the card may be created by an earlier effect animation of the stream)
			local card = card_of(a)
			local fn = game_call_fn("juice_up")
			if card and card.juice_up and fn then r.card = card; fn(r) end
		elseif r.game_call == "materialize" then
			-- the created card enters its area on this effect animation: an existing card starts materializing (card.lua:1418-1420); a card the
			-- server made that native has not (the creation owner, materialize_now) is built first
			local card = resolve(op.uid)
			if card then
				M.materialize_card(card)
			else
				local pok, err = pcall(materialize_now, op, op.row)
				if not pok then log.warn("PLAYER materialize " .. tostring(op.uid) .. " failed: " .. tostring(err)) end
			end
		elseif r.game_call == "restamp_card" then
			-- r.sc is the server's DELTA (the changed fields); the full stamp is the card's own current identity under it, taken when the
			-- effect animation runs. The card is face down mid-flip here: hand_restamp would flip it up again (its facing repair), which the flip-back
			-- effect animation owns, so it sees a face-up card for this one call.
			local card, delta = resolve(a.uid, a.slot), r.sc
			local fn = game_call_fn("restamp_card")
			if card and fn and type(delta) == "table" and next(delta) ~= nil then
				local sc
				if delta.uid ~= nil then
					-- the server's whole hand row (a conversion's animation steps carries it): stamped as is
					sc = {}
					for k, v in pairs(delta) do sc[k] = v end
				else
					sc = { uid = a.uid, rank = card.slatro_rank, suit = card.slatro_suit, enhancement = card.slatro_enh,
						edition = card.slatro_edition, seal = card.slatro_seal }
					for k, v in pairs(delta) do sc[k] = v end
				end
				if renderer_in_place(card) then
					-- the renderer owns the hand: the conversion is vanilla's own mutators on THIS card (no new object, no highlight drop,
					-- no facing write: the flip effect animations own it)
					local pok, err = pcall(F.render.renderer.convert_in_place, card, sc)
					if not pok then log.warn("PLAYER tarot restamp " .. tostring(a.uid) .. " failed: " .. tostring(err)) end
				else
					local was = card.facing
					if was == "back" then card.facing = "front" end
					r.card, r.sc = card, sc
					local pok, err = pcall(fn, r)
					if was == "back" then card.facing = was end
					if not pok then log.warn("PLAYER tarot restamp " .. tostring(a.uid) .. " failed: " .. tostring(err)) end
				end
			end
		elseif r.game_call == "attention_text" and r.major == "used" then
			-- a use style's words sit ON the used card (card.lua:1821-1830), resolved when the row plays; while a pack is open they sit
			-- where the style's in_pack says (a placement read, never a decision)
			local card, G, fn = M.used_consumable(), g(), game_call_fn("attention_text")
			if card and fn then
				r.major = card
				if type(r.backdrop) == "string" then r.backdrop = palette(r.backdrop) end
				local st = G and G.STATES or {}
				if type(r.in_pack) == "table" and G.STATE ~= nil and (G.STATE == st.TAROT_PACK or G.STATE == st.SPECTRAL_PACK or G.STATE == st.SMODS_BOOSTER_OPENED) then
					r.align, r.offset = r.in_pack.align, r.in_pack.offset
				end
				r.in_pack = nil
				fn(r)
			end
		elseif CARD_GAME_CALLS[r.game_call] then
			local card = card_of(a)
			local fn = game_call_fn(r.game_call)
			if card and fn then r.card = card; fn(r) end
		elseif r.game_call == "event" and r.at_once then
			-- `at_once`: the nested rows are part of the event the flow is already playing in (vanilla runs them in the SAME function, e.g.
			-- create_playing_card's start_materialize beside its emplace), so they play here, in order, and queue nothing behind the events
			-- already waiting. As an event of their own they played AFTER the rows below them and after whatever the queue held: the card
			-- showed 1-4 frames late, part-way along its glide.
			local pok, err = pcall(play_rows, op, r.rows or {})
			if not pok then log.warn("PLAYER at-once rows failed: " .. tostring(err)) end
		elseif r.game_call == "event" then
			-- an event row: one effect_animation of its own (trigger / delay), its nested rows play inside it with anchors resolved then
			local Event, G = rawget(_G, "Event"), g()
			local sub = r.rows or {}
			if Event and G and G.E_MANAGER then
				-- `real`: the delay is real seconds whatever the game speed (vanilla's `0.06*G.SETTINGS.GAMESPEED`, card.lua:1831)
				local dly = r.delay
				if r.real and dly and G.SETTINGS and tonumber(G.SETTINGS.GAMESPEED) then dly = dly * G.SETTINGS.GAMESPEED end
				(op.walk and walk_event or queue_event)(Event({ trigger = r.trigger, delay = dly, blocking = r.blocking, blockable = r.blockable, no_delete = r.no_delete,
					func = function()
						IN_EVENT_ROW = true; local pok, err = pcall(play_rows, op, sub); IN_EVENT_ROW = false
						if not pok then log.warn("PLAYER effect animation row failed: " .. tostring(err)) end
						return true
					end }))
			elseif op.inline then
				pcall(play_rows, op, sub)
			end
		elseif r.game_call == "delay" and op.inline and not (rawget(_G, "Event") and g() and g().E_MANAGER) then
			-- a bare spec has no queue to hold: the hold is the queue's, so it is skipped
		else
			local fn = game_call_fn(r.game_call)
			if fn then fn(r) end
		end
	end
end
local function play_op(p) return function(op) play_rows(op, op.rows or op_rows(op, p)) end end
-- The balance step (back.lua Back:trigger_effect, 'final_scoring_step') is vanilla's own function, CALLED on the run's back: lovely
-- press.balance_gate / press.balance_totals switch its name test and its halved sum off for this call (the totals shown are the op's).
local function balance(op)
	local back = G.GAME and G.GAME.selected_back
	if not (back and back.trigger_effect) then return log.warn("PLAYER balance: no back to call") end
	local pok, err = pcall(back.trigger_effect, back, { context = "final_scoring_step", chips = 0, mult = 0, slatro_balance = op })
	if not pok then log.warn("PLAYER balance failed: " .. tostring(err)) end
end
local totals = play_op("totals")
-- A joker's own step carries that joker's numbers AFTER the step (the server stamps jokerValues on every step a joker's turn emits; play.lua rewrite
-- copies them onto the text op as jd_values + jd_anchor). They are written through the row writer in an event queued right behind the step's text,
-- so the JokerDisplay number ticks at the joker's own effect_animation whatever kind the step is (the same writer a scaling message uses, lib/calc.lua).
local text_op = play_op("text")
local function text_with_values(op)
	text_op(op)
	if type(op.jd_values) ~= "table" or type(op.jd_anchor) ~= "table" then return end
	local Event, G = rawget(_G, "Event"), g()
	local function write()
		local card = resolve(op.jd_anchor.uid, op.jd_anchor.slot)
		if card then F.rows_write_values(card, op.jd_values) end
	end
	if Event and G and G.E_MANAGER then
		queue_event(Event({ trigger = "immediate", func = function() write(); return true end }))
	else
		write()
	end
end
BASIC_ANIMATION.text, BASIC_ANIMATION.juice, BASIC_ANIMATION.totals = text_with_values, play_op("juice"), function(op) return (op.balance and balance or totals)(op) end
-- A per-card context's owned entry (the context row's walk = "card"): vanilla's own walk is raised for the card the entry names, here at the entry's place in
-- the stream, and the jokers' generic calculate (lib/calc.lua) answers that entry. No op of the player's own voices it.
-- A walk voices its popups through vanilla's card_eval_status_text at SMODS's GLOBAL `percent` (lovely better_calc.toml:1446-1451 makes
-- state_events.lua:607's local a global; utils.lua:293-295, :1575 read and step it). Native evaluate_play never runs here, so that global
-- is written from the planner's running percent at the walk's place (op.pct, nil = native's nil): the planner is its one owner.
local function walk_percent(op)
	if op.pct_set then rawset(_G, "percent", op.pct); if rawget(_G, "percent_delta") == nil then rawset(_G, "percent_delta", PERCENT_STEP) end end
end
M.walk_percent = walk_percent
function BASIC_ANIMATION.walk(op)
	local jc = F.joker_calc
	walk_percent(op)
	if op.context == "remove_playing_cards" then
		-- the destroyed cards are taken NOW, while their objects are still on screen: context.removed is what Canio / Glass Joker count
		-- vanilla raises it SYNCHRONOUSLY at its call site (state_events.lua:830-832 before the shatter events are queued, :455-457 for a discard,
		-- card.lua:1688 for a consumable), so the jokers' callouts are queued at this op's place, ahead of the leave events behind it
		if not (jc and jc.raise and g() and g().E_MANAGER) then
			log.warn("DIVERGENCE player walk: the remove_playing_cards entries were not walked (no joker calculate)")
			return
		end
		local want = {}
		for _, u in ipairs(op.removed or {}) do want[u] = true end
		local removed = {}
		for _, area in ipairs({ g().hand, g().play, g().discard, g().deck }) do
			for _, c in ipairs((area and area.cards) or {}) do
				if c.slatro_uid ~= nil and want[c.slatro_uid] then removed[#removed + 1] = c end
			end
		end
		jc.raise("remove_playing_cards", { removed = removed })
		return
	end
	if op.uid == nil and Core.context(op.context).walk == "once" then
		if jc and jc.raise_context then jc.raise_context(op.context)
		else log.warn("DIVERGENCE player walk: the " .. tostring(op.context) .. " entries were not walked (no joker calculate)") end
		return
	end
	local card = resolve(op.uid)
	if not (jc and jc.raise_card and card) then
		log.warn("DIVERGENCE player walk: the " .. tostring(op.context) .. " entry for " .. tostring(op.uid) .. " was not walked ("
			.. (card and "no joker calculate" or "its card is not on screen") .. ")")
		return
	end
	jc.raise_card(op.context, card, op.ref)
end
-- Every native ease queues its own event at call time (vanilla ease_dollars without `instant` updates G.GAME.dollars in a TAIL
-- event), so the call order here is the effect animation order and the argument must be the PLANNED delta (op.by), never a delta read off a
-- live counter: that counter has not moved yet when the next ease is called. ease_chips is the exception that proves it: it
-- eases TO its argument, which the planner made the round score the reply view shows.
function BASIC_ANIMATION.ease(op)
	local by = tonumber(op.by)
	local fn
	if op.counter == "chips" then
		return -- the round score's ease is the game's own line in evaluate_play; a played hand's op never reaches here
	elseif op.counter == "dollars" then
		if op.carried then return end -- the entry's text op played the dollars key (effect animations.money): its ease is this amount
		-- an ease row (vanilla's own ease_dollars call) through F.game_call.ease_dollars; the amount is the PLANNED delta, never the entry's raw field
		if by and op.rows then
			local rr = {}
			for i, row in ipairs(op.rows) do
				rr[i] = {}
				for k, v in pairs(row) do rr[i][k] = v end
				if rr[i].game_call == "ease_dollars" then rr[i].amount = by end
			end
			-- a money consumable's use effect animation (op.use) holds its event row; with no queue (a bare spec) its nested rows run at once
			play_rows(op.use and { inline = true } or op, rr)
			return
		end
		-- no rows (a cleanup remainder, a synthesised op): still the game call, so the 3a count gate sees it and SMODS money_altered
		-- is reached only through the adapter
		if by then game_call_fn("ease_dollars")({ game_call = "ease_dollars", amount = by, cite = "U:1314" }) end
		return
	elseif op.counter == "discards" then fn = rawget(_G, "ease_discard")
	elseif op.counter == "hands" then fn = rawget(_G, "ease_hands_played")
	end
	if fn and by then fn(by) end
end
-- A created card spawns on ITS OWN effect_animation: inside an event queued at emit time, so it lands in entry order behind the scoring effect animations
-- (and texts) the stream queued before it, never at emit time ahead of them. No event queue (a bare spec): spawns now.
-- The rows are effect animations.create's: materialize, the used card's juice (a consumable's own creation) and the closing delay(0.6). The
-- creation itself (a card native has not made) stays materialize_now's, reached from the materialize row (play_rows).
-- The row a created HAND card is made from: the identity on the create op itself (the CREATED event's `card`, the server's truth for
-- the card it named, carried with the uid), never a second lookup in the reply's view (a pick that spends the last pick closes the
-- pack, so that view holds no hand row for the card). Only an op with no identity falls back to the view's row for its uid.
-- CLASS: a create made only when the reply's VIEW still holds a row for it, disagreeing with the event that named the card.
local function created_row(op)
	if type(op.card) == "table" and op.card.rank ~= nil then
		local row = { uid = op.uid }
		for k, v in pairs(op.card) do row[k] = v end
		row.uid = op.uid
		return row
	end
	for _, sc in ipairs((S.VIEW and S.VIEW.hand) or {}) do if sc.uid == op.uid then return sc end end
	return nil
end
-- What the same use does inside a create's event (its money, card.lua:1781): the planner's rows, in order behind the create. Played on
-- every path the create takes, so the money the planner handed to this op is never lost.
local function play_rider(op)
	if not op.rider then return end
	local rok, rerr = pcall(play_rows, { inline = true }, op.rider)
	if not rok then log.warn("PLAYER materialize " .. tostring(op.uid) .. " rider failed: " .. tostring(rerr)) end
end
function BASIC_ANIMATION.materialize(op)
	local jc = F.joker_calc
	-- a discarded card's create (Purple Seal): that card's jokers were asked first (its pending `discard` walk runs now, ahead of the create)
	local src = op.anchor and op.anchor.uid ~= nil and resolve(op.anchor.uid) or nil
	local rr = src and F.render and F.render.renderer
	if rr and rr.run_discard_walk then rr.run_discard_walk(src) end
	if op.arrival then
		if jc and jc.arrival_expect then jc.arrival_expect() else op.arrival = nil; log.warn("DIVERGENCE player: the arrival of " .. tostring(op.uid) .. " was not walked (no joker calculate)") end
	end
	if resolve(op.uid) then
		M.materialize_card(resolve(op.uid))
		if op.arrival then
			-- the card is already there (nothing creates it): add_to_deck's effect animation is one event behind the materialize
			local Event = rawget(_G, "Event")
			if Event and g() and g().E_MANAGER then
				queue_event(Event({ trigger = "immediate", func = function() jc.arrive(resolve(op.uid)); return true end }))
			end
		end
		play_rider(op)
		return
	end
	local Event, G = rawget(_G, "Event"), g()
	if Event and G and G.E_MANAGER then
		-- the server row is captured NOW (emit time), not read off S.VIEW when the effect animation runs
		local row = created_row(op)
		PENDING_MAT[op.uid] = (PENDING_MAT[op.uid] or 0) + 1
		-- A consumable's own creation (The Fool, Emperor, High Priestess) is vanilla's blocking `after 0.4` effect animation that creates the card
		-- and juices the used consumable, with delay(0.6) after the last one (card.lua:1401-1414); any other create is 'before' 0.
		local vanilla_effect_animation = use_create_effect_animation(op)
		local copy_effect_animation = op.style == "USE_COPY" -- a use's copy of a joker: its own `before` event, nothing but the card (effect animations.create)
		local all = FLOWS.create.build(nil, { vanilla = vanilla_effect_animation, copy = copy_effect_animation,
			last = vanilla_effect_animation and op.last or nil, card = { uid = op.uid }, anchor = { used = true } }, Present.fill)
		-- the flow's ONE event row carries the effect animation (its nested rows) and that event's trigger / delay; the other rows are the holds behind it
		local ev_row, holds = nil, {}
		for _, r in ipairs(all) do if r.game_call == "event" then ev_row = r else holds[#holds + 1] = r end end
		if not ev_row then
			-- the create flow always builds exactly one event row (test/effect_animations_create_spec.lua); none = the flow and this player disagree
			log.warn("DIVERGENCE player materialize " .. tostring(op.uid) .. ": the create flow built no event row; the card enters with no effect animation")
			local n = (PENDING_MAT[op.uid] or 1) - 1
			PENDING_MAT[op.uid] = n > 0 and n or nil
			materialize_now(op, nil); return play_rider(op)
		end
		local effect_animation = ev_row.rows or {}
		local mop = { uid = op.uid, zone = op.zone, key = op.key, origin = op.origin, source = op.source, context = op.context, style = op.style, row = row }
		-- a consumable's playing-card creates are ONE vanilla event (card.lua:1311, Cryptid :1196): each created card after the first adds no queue frame
		local one_event = op.origin == "CONSUMABLE" and tostring(op.zone):upper() == "HAND"
		local function create_effect_animation()
			local pok, err = pcall(play_rows, mop, effect_animation)
			if not pok then log.warn("PLAYER materialize " .. tostring(op.uid) .. " failed: " .. tostring(err)) end
			play_rider(op)
			-- add_to_deck of a Chicot made here (card.lua :783-786): the disable effect animation, the timpani and the words, in this same event
			if op.arrival then pcall(jc.arrive, resolve(op.uid)) end
			local n = (PENDING_MAT[op.uid] or 1) - 1
			PENDING_MAT[op.uid] = n > 0 and n or nil
			return true
		end
		if op.create_lead then
			-- vanilla's `after create_lead` event CREATES every card inside its own func (card.lua:1311), so the create effect animations run in that
			-- same event: no separate event behind an empty lead, no queue pass between one card and the next
			local group = { source = op.source, create_effect_animation }
			LEAD_GROUP = group
			queue_event(Event({ trigger = "after", delay = op.create_lead, func = function()
				group.fired = true
				for _, effect_animation_fn in ipairs(group) do effect_animation_fn() end
				return true
			end }))
		elseif one_event and LEAD_GROUP and not LEAD_GROUP.fired and LEAD_GROUP.source == op.source then
			LEAD_GROUP[#LEAD_GROUP + 1] = create_effect_animation
		else
			queue_event(Event({ trigger = ev_row.trigger, delay = ev_row.delay, blocking = not one_event, func = create_effect_animation }))
		end
		play_rows(mop, holds)
		if op.create_tail then queue_event(Event({ trigger = "after", delay = op.create_tail, func = function() return true end })) end -- delay(0.3) card.lua:1366
		return
	end
	materialize_now(op, nil)
	play_rider(op)
end
function materialize_now(op, captured_row)
	local zone = op.zone ~= nil and tostring(op.zone):upper() or nil
	if zone == "HAND" then
		-- a playing card created into the hand (Familiar, Grim, Incantation, DNA, ...): made on its own effect_animation from the server's
		-- row for it; no row or a refused create leaves it to the drain's render_hand (which claims by uid, never a duplicate)
		local row = captured_row or created_row(op)
		if not row then
			log.info("PLAYER materialize " .. tostring(op.uid) .. " (HAND): no server row")
			return
		end
		local made = F.hand_create(row)
		if not made then log.warn("PLAYER materialize " .. tostring(op.uid) .. " (HAND): native refused; left to the drain") end
		return
	end
	if zone == "DECK" then
		-- a card created straight into the deck pile (Marble Joker, a bought/pack playing card): there is no hand/joker/consumable
		-- card to build; the pile count and the next draw read the server's deck view. Its uid sits in the stream's held creates
		-- (scoring.lua create_entrance holds every CREATE uid, DECK included) and the per-stream release frees it; the old "unrouted"
		-- fallthrough only logged "no server row to spawn", so this explicit no-op is equivalent.
		return
	end
	if zone ~= "JOKER" and zone ~= "CONSUMABLE" then
		log.info("PLAYER materialize " .. tostring(op.uid) .. ": zone " .. tostring(op.zone) .. " is unrouted; row spawn as before")
	end
	if F.spawn_created then
		M.create_card(op.uid, op.key, { origin = op.origin, source = op.source, context = op.context, style = op.style, copy = op.copy, area = zone == "JOKER" and "jokers" or "consumeables" })
	end
end
-- A destroyed card leaves on ITS OWN effect_animation: inside an event queued at emit time, so it goes in entry order behind the scoring effect animations the
-- stream queued before it. slatro_dissolving is set at EMIT (the hand repair must not dissolve the card a second time while the
-- effect animation is pending); a re-auth drops the tagged effect animation, so every mark still waiting is released there (DISSOLVE_MARKS).
-- A Glass break shatters (vanilla: card:shatter()); whether the card is destroyed at all is the server's entry, the Glass read only
-- picks the visual (op.glass from the pre-view, else the card's own name).
local DISSOLVE_MARKS = {}
local function dissolve_now(op, card, silent)
	if not card then
		log.info("PLAYER dissolve " .. tostring(op.uid) .. ": the card is gone when its effect animation runs")
		return
	end
	card.slatro_dissolving = true
	-- a card the server destroyed leaves without native's remove_from_deck (an in-blind set_blind re-decision, h_size / d_size writes):
	-- the renderer retires it, the server's numbers come from the view
	local rr = F.render and F.render.renderer
	-- a view-owned joker keeps its remove_from_deck shim (the in-blind set_blind event vanilla queues when the card leaves, card.lua:698)
	if rr and rr.active and rr.active() and rr.retire and not card.slatro_view_owned then rr.retire(card) end
	if op.eaten then
		-- Turtle Bean eats itself (card.lua:2904-2916): tarot1, tilt, juice, pinch, then the joker is removed, as effect animations.eaten's rows
		play_rows({ uid = op.uid, inline = true }, FLOWS.eaten.build(nil, { anchor = { uid = op.uid } }, Present.fill))
		return
	end
	leave_card(card, op.glass or nil, silent) -- vanilla's own decider, never a hand-typed enhancement name
end
-- A consumable's destroys as ONE effect_animation (vanilla use_consumeable): the use effect animation (`after 0.4`, tarot1 + juice the used card) unless the
-- entry owns it, then ONE event (`after use.delay`) that dissolves every card, the silent flag by iteration order. Nothing here depends
-- on running inside a queued event: it only queues, so a synchronous caller is fine. The marks are set at emit like a lone dissolve.
local function dissolve_batch(batch)
	local Event, G = rawget(_G, "Event"), g()
	local use = batch[1].use_destroy
	local ops, marked = {}, {}
	for i, op in ipairs(batch) do
		ops[i] = op
		local c = resolve(op.uid, op.slot)
		if c then c.slatro_dissolving = true; DISSOLVE_MARKS[#DISSOLVE_MARKS + 1] = c end
		marked[i] = c or false -- an index per op even when the card does not resolve (a nil would shift every later card)
	end
	local function run()
		for i, op in ipairs(ops) do
			local c = marked[i]
			for j = #DISSOLVE_MARKS, 1, -1 do if DISSOLVE_MARKS[j] == c then table.remove(DISSOLVE_MARKS, j) end end
			local card = op.uid ~= nil and resolve(op.uid) or c
			local silent = (use.silent == "first") == (i == 1)
			local pok, err = pcall(dissolve_now, op, card, silent)
			if not pok then log.warn("PLAYER dissolve " .. tostring(op.uid) .. " failed: " .. tostring(err)) end
		end
	end
	if IN_DEFERRED or not (Event and G and G.E_MANAGER) then run(); return end
	if use.effect_animation ~= false then
		-- the use effect animation is effect animations.use's one event row (vanilla's `after 0.4`, card.lua:1102-1105)
		play_rows({ inline = true }, FLOWS.use.build(nil, { anchor = { used = true } }, Present.fill))
	end
	queue_event(Event({ trigger = use.trigger or "after", delay = use.delay, func = function() run(); return true end }))
	if use.tail and not use.creates and use.with ~= "money" then queue_event(Event({ trigger = "after", delay = use.tail, func = function() return true end })) end -- delay(0.3) card.lua:1366
end
function BASIC_ANIMATION.dissolve(op)
	if op.batch then return dissolve_batch(op.batch) end
	local Event, G = rawget(_G, "Event"), g()
	local emit_card = resolve(op.uid, op.slot)
	if IN_DEFERRED or not (Event and G and G.E_MANAGER) then
		dissolve_now(op, emit_card)
		return
	end
	if (op.sync or op.eaten) and emit_card then
		-- vanilla's discard function starts the dissolve synchronously (after the joker's money and popup were queued), its own
		-- `remove` event is queued by start_dissolve behind them. A joker that destroys ITSELF (Ice Cream card.lua:3989, Turtle Bean :2904)
		-- queues its pinch event at the call, ahead of the message it returns, so the eaten rows are queued here, not from inside a later event
		local pok, err = pcall(dissolve_now, op, emit_card)
		if not pok then log.warn("PLAYER dissolve " .. tostring(op.uid) .. " failed: " .. tostring(err)) end
		return
	end
	if emit_card then
		emit_card.slatro_dissolving = true
		DISSOLVE_MARKS[#DISSOLVE_MARKS + 1] = emit_card
	end
	queue_event(Event({ trigger = "immediate", delay = 0, func = function()
		for i = #DISSOLVE_MARKS, 1, -1 do
			if DISSOLVE_MARKS[i] == emit_card then table.remove(DISSOLVE_MARKS, i) end
		end
		local card
		if op.uid ~= nil then card = resolve(op.uid) else card = emit_card end
		local pok, err = pcall(dissolve_now, op, card)
		if not pok then log.warn("PLAYER dissolve " .. tostring(op.uid) .. " failed: " .. tostring(err)) end
		return true
	end }))
end
local function release_dissolve_marks()
	for _, c in ipairs(DISSOLVE_MARKS) do c.slatro_dissolving = nil end
	DISSOLVE_MARKS = {}
end
function BASIC_ANIMATION.discard(op)
	local card = resolve(op.uid)
	local rr = F.render and F.render.renderer
	if card and rr and rr.discard_card then rr.discard_card(card, op.pct or 100) end
end
-- The consumable being used: the card the native use flight left in G.play (a READ to pick what to animate, never a decision).
local USED = setmetatable({}, { __mode = "v" })
-- The use hook pins the card it is using: a pack pick's consumable is in no area while it is used (pack_cards -> nowhere), so the
-- G.play scan below cannot find it, and its opening juice (card.lua:1104 / :1183) had no card to land on.
function M.pin_used(card) USED.card = card end
function M.used_consumable()
	local G = g()
	for _, c in ipairs((G and G.play and G.play.cards) or {}) do
		if c.ability and c.ability.consumeable ~= nil then return c end
	end
	return USED.card
end

-- The highlighted-card chain (card.lua:1101-1151) and the seal block (:1178-1191) are vanilla's own Card:use_consumeable, CALLED for the used card
-- with the server's result fed in: its targets become the highlighted cards, and lovely use.show_* / use.seal_* switch the deciders off for a card
-- carrying `flag` (the change branch, what each card becomes, every effect branch behind). The flips, delays and sounds are vanilla's lines.
local function use_show(uids, scs, flag)
	local G, used = g(), M.used_consumable()
	if not (G and G.hand and used and used.use_consumeable) then return log.warn("PLAYER use chain: no used card to call") end
	local cards, stamps, keep = {}, {}, {}
	for i, uid in ipairs(uids) do
		local c = resolve(uid)
		if c then cards[#cards + 1] = c; keep[c] = true; stamps[c] = scs[i]; stamps[#cards] = c end
	end
	for _, c in ipairs(G.hand.highlighted or {}) do if not keep[c] and c.highlight then c:highlight(false) end end
	for _, c in ipairs(cards) do if not c.highlighted and c.highlight then c:highlight(true) end end
	G.hand.highlighted, used[flag] = cards, stamps -- the flag outlives the call: the block's change events read it
	S.PRESENTING = (S.PRESENTING or 0) + 1 -- bracketed like a game call: the chain's events run inside the presenting depth
	local pok, err = pcall(used.use_consumeable, used, used.area, used) -- copier = the card: the usage count was the press's
	S.PRESENTING = S.PRESENTING - 1
	if not pok then log.warn("PLAYER use chain failed: " .. tostring(err)) end
end
-- The all-hands level block (card.lua:1153-1176) is the same call: lovely use.show_end enters it for a card carrying slatro_use_all, and
-- use.all_level / use.all_end switch its level writes and every branch behind it off (the reply's view lands the levels).
local function use_all()
	local used = M.used_consumable()
	if not (used and used.use_consumeable) then return log.warn("PLAYER all-hands level: no used card to call") end
	used.slatro_use_all = true
	S.PRESENTING = (S.PRESENTING or 0) + 1
	local pok, err = pcall(used.use_consumeable, used, used.area, used)
	S.PRESENTING, used.slatro_use_all = S.PRESENTING - 1, nil -- the block reads the flag while it queues, never from its events
	if not pok then log.warn("PLAYER all-hands level failed: " .. tostring(err)) end
end
-- lovely use.show_change / use.seal_change: the change step asks what THIS card becomes (the server's row; an unchanged target takes the effect animation
-- only). The seal block changes one card in vanilla (card.lua:1186): every fed target lands on that effect_animation, each with vanilla's own audible set_seal.
function M.use_change(used, card)
	local seal = used.slatro_use_seal
	local stamps = seal or used.slatro_use_show
	if type(stamps) ~= "table" then return end
	for _, c in ipairs(seal and stamps or { card }) do
		local sc, at = stamps[c], { uid = c.slatro_uid }
		if sc then play_rows({ inline = true }, { { game_call = "restamp_card", card = at, sc = sc, cite = "card.lua:1113-1143" }, seal and { game_call = "set_seal", card = at, sc = sc, cite = "card.lua:1187" } or nil }) end
	end
end
-- A conversion's cadence. `ops` are the restamp ops the planner tagged `tarot` (one or more per card).
local function tarot_conversion(ops)
	local order, by_uid = {}, {}
	for _, op in ipairs(ops) do
		if by_uid[op.uid] == nil then by_uid[op.uid] = {}; order[#order + 1] = op.uid end
		local list = by_uid[op.uid]
		list[#list + 1] = op
	end
	-- the server's identity per card as a DELTA (only the changed fields; an unchanged target still flips and takes its effect animation, with nothing
	-- to restamp); the full stamp is built from the card's own identity under it when the restamp row plays (play_rows)
	local cards, scs, gone = {}, {}, {}
	for i, uid in ipairs(order) do
		cards[i] = { uid = uid }
		local delta = {}
		local full
		for _, op in ipairs(by_uid[uid]) do
			if not op.noop then delta[op.field] = op.to; full = full or op.row end
			if op.gone then gone[i] = true end -- the use destroys this card between the flips (the MP Ouija's victims)
		end
		-- the reply view's whole hand row (identity + debuffed / forcedSelected / faceDown) when the animation steps carried it: the restamp effect animation then
		-- stamps exactly what the server shows, never the delta over the card's own stamp (which dropped debuff and forced state)
		if full ~= nil then
			delta = {}
			for k, v in pairs(full) do delta[k] = v end
		end
		scs[i] = delta
	end
	local cadence = ops[1] ~= nil and ops[1].cadence
	if cadence == "tarot" then return use_show(order, scs, "slatro_use_show") end
	if cadence == "seal" then return use_show(order, scs, "slatro_use_seal") end -- card.lua:1178-1191, the same call
	-- Sigil / Ouija (the chain is the loader fork's use function, no lovely target): rows
	play_rows({ inline = true }, FLOWS.conversion.build(nil, { anchor = { used = true }, cards = cards, scs = scs, gone = gone }, Present.fill))
end

-- A played card's enhancement change, vanilla's own call (Midas Mask card.lua:3845: set_ability(center, nil, true), then a queued juice_up).
-- Returns true when handled; any other field of a played card takes the shared stamp path.
local function play_restamp(card, op)
	if op.field ~= "enhancement" or not card.set_ability then return false end
	local G = g()
	local center = ctx.messages and ctx.messages.enhancement_center and ctx.messages.enhancement_center(op.to)
	if not (G and G.P_CENTERS and center and G.P_CENTERS[center]) then return false end
	card:set_ability(G.P_CENTERS[center], nil, true)
	card.slatro_enh = op.to
	local Event = rawget(_G, "Event")
	if Event and G.E_MANAGER then
		queue_event(Event({ func = function() if card.juice_up then card:juice_up() end return true end }))
	elseif card.juice_up then card:juice_up() end
	return true
end

-- THE EDITION STYLE (any card, any source): the game's own Card:set_edition, not silent, so the sound and the juice are the edition's own.
local function edition_restamp(card, op)
	local to = op.to ~= nil and tostring(op.to):lower() or nil
	local et = ctx.messages and ctx.messages.edition_table
	local ed = et and et(op.to) or ((to and to ~= "none") and { [to] = true } or nil)
	-- a failure here is the lost edition sound: never swallowed without a trace
	local pok, err = pcall(function() card:set_edition(ed, true) end)
	if not pok then log.warn("PLAYER edition style " .. tostring(op.uid) .. " set_edition failed: " .. tostring(err)) end
end
-- a row card the stream changed in place is the row writer's from the reply's own row for it (rows.take_update: no rebuild of a card already right)
local ROW_OF_ZONE = { JOKER = "jokers", CONSUMABLE = "consumables" }
local function take_update_row(card, zone, uid)
	local kind = ROW_OF_ZONE[zone]
	if not (kind and uid ~= nil) then return end
	for _, r in ipairs((S.VIEW and S.VIEW[kind]) or {}) do
		if type(r) == "table" and r.uid == uid then pcall(F.rows_take_update, card, kind, r); return end
	end
end

local restamp_now
-- A restamp with a use effect animation (op.effect_animation, a use style's stamp: card.lua:1789-1818) lands INSIDE that one event, with the effect animation's rows (the
-- used card's shake) behind it; with no event queue (a bare spec) it lands at once.
function BASIC_ANIMATION.restamp(op)
	local Event, G = rawget(_G, "Event"), g()
	if op.effect_animation and not op.batch and Event and G and G.E_MANAGER then
		queue_event(Event({ trigger = op.effect_animation.trigger, delay = op.effect_animation.delay, func = function()
			local pok, err = pcall(restamp_now, op)
			if not pok then log.warn("PLAYER use stamp " .. tostring(op.uid) .. " failed: " .. tostring(err)) end
			IN_EVENT_ROW = true; pok, err = pcall(play_rows, op, op.effect_animation.rows or {}); IN_EVENT_ROW = false
			if not pok then log.warn("PLAYER use stamp row failed: " .. tostring(err)) end
			return true
		end }))
		return
	end
	return restamp_now(op)
end
restamp_now = function(op)
	if op.batch then return tarot_conversion(op.batch) end
	local card = resolve(op.uid)
	if not card then return end
	if op.field == "debuffed" then
		local rr = F.render.renderer
		if rr and rr.active and rr.active() and card.area == g().hand then
			-- the renderer owns the hand: the flag is the server's word written as data (Card:set_debuff would re-run native's verdict:
			-- SMODS mod.set_debuff / debuff_sources), the same write sync_hand makes
			card.debuff = op.to == "true"
			card.slatro_debuff = card.debuff
			return
		end
		if card.set_debuff then card:set_debuff(op.to == "true") end
		return
	end
	if op.field == "stickers" then return end -- the drain's repair owns stickers
	local zone = op.zone ~= nil and tostring(op.zone):upper() or nil
	if zone == "JOKER" or zone == "CONSUMABLE" then
		-- a joker / consumable row: only its edition is restamped here (a playing-card field means nothing on it); the drain's
		-- repair lands every other field
		if op.field == "edition" and card.set_edition then
			edition_restamp(card, op)
			take_update_row(card, zone, op.uid)
		end
		return
	end
	if zone == "PLAY" then
		-- A played card (a joker's before-phase change: Midas Mask card.lua:3845-3851, Vampire :3862-3875): set in place the way vanilla
		-- does it, the juice_up queued as an event; never the hand's restamp
		if play_restamp(card, op) then return end
	elseif zone ~= "HAND" then
		log.warn("PLAYER restamp " .. tostring(op.uid) .. ": zone " .. tostring(op.zone) .. " names no restamp route; nothing restamped")
		return
	end
	if not F.hand_restamp and not renderer_in_place(card) then return end
	-- The edition step's style owns the sound: every HAND-zone edition op (only Aura gives a held card one; Wheel / Hex / Ectoplasm target
	-- jokers, card.lua:1470-1486) plays set_edition(ed, true) once, renderer or not. The silent stamp below then finds the edition already
	-- recorded (need.edition false) and writes no second sound; Death's copy (a FLIP conversion, no edition op) stays silent.
	local loud_edition = op.field == "edition" and card.set_edition ~= nil
	if loud_edition then edition_restamp(card, op); card.slatro_edition = (op.to ~= "NONE") and op.to or nil end
	local sc ={ uid = op.uid, rank = card.slatro_rank, suit = card.slatro_suit, enhancement = card.slatro_enh,
		edition = card.slatro_edition, seal = card.slatro_seal }
	sc[op.field] = op.to
	local now = renderer_in_place(card) and (F.render.renderer.convert_in_place(card, sc) or card) or F.hand_restamp(card, sc) or card -- the renderer's hand takes it in place (the same object)
	if op.queue_juice and Event and g() and g().E_MANAGER then
		queue_event(Event({ func = function() if now.juice_up then now:juice_up() end return true end }))
	elseif now.juice_up and not loud_edition then now:juice_up(0.7) end
end
function BASIC_ANIMATION.level(op)
	-- A level-up is the game's own: SMODS.upgrade_poker_hands (through F.upgrade_hand) queues vanilla's cadence (common_events.lua:464-487),
	-- and the level function it is handed returns the SERVER's chips / mult / level from the animation steps (the reply view's handLevelRows and
	-- the entry's toLevel), so nothing is decided from native tables (the drain's apply_view lands the real levels). The all-hands op is vanilla's own block of Card:use_consumeable, called.
	if op.hand == "All Hands" and op.from == "" and op.to == "" then return use_all() end
	-- a joker's in-play level-up voices its own 'Level Up!' message first (card.lua:3423-3424; state_events.lua:629-633)
	if op.message ~= nil then play_rows(op, FLOWS.level.message_rows(op)) end
	local anchor = card_of(op.anchor or {})
	local levels = (tonumber(op.to) and tonumber(op.from)) and (tonumber(op.to) - tonumber(op.from)) or 1
	if op.frame then play_rows({ inline = true }, FLOWS.hand_frame.build(nil, { open = true, name = op.name or op.hand, chips = op.from_chips, mult = op.from_mult, level = op.from }, Present.fill)) end
	F.upgrade_hand(anchor, op.name or op.hand, levels, op.chips, op.mult, op.inplay == true, tonumber(op.to))
	if op.frame then play_rows({ inline = true }, FLOWS.hand_frame.build(nil, {}, Present.fill)) end
end
function BASIC_ANIMATION.none() end

-- Follow-up ops naming a uid whose materialize effect animation is still queued: queue them behind it and run the ORIGINAL primitive when their
-- own effect_animation runs, when the card exists. A card still missing then is logged, never silently dropped.
local function defer_if_pending(name, uid_of)
	local orig = BASIC_ANIMATION[name]
	BASIC_ANIMATION[name] = function(op)
		local uid = uid_of(op)
		local Event, G = rawget(_G, "Event"), g()
		if uid == nil or not PENDING_MAT[uid] or not (Event and G and G.E_MANAGER) then return orig(op) end
		queue_event(Event({ trigger = "immediate", delay = 0, func = function()
			if not resolve(uid) then
				log.info("PLAYER " .. name .. " " .. tostring(uid) .. ": the created card is still not found when its effect animation runs")
				return true
			end
			IN_DEFERRED = true
			local pok, err = pcall(orig, op)
			IN_DEFERRED = false
			if not pok then log.warn("PLAYER " .. name .. " " .. tostring(uid) .. " failed: " .. tostring(err)) end
			return true
		end }))
	end
end
defer_if_pending("text", function(op) return op.anchor and op.anchor.uid end)
defer_if_pending("juice", function(op) return op.anchor and op.anchor.uid end)
defer_if_pending("restamp", function(op) return op.uid end)
defer_if_pending("dissolve", function(op) return op.uid end)
defer_if_pending("discard", function(op) return op.uid end)
-- The rows of a walk answer (lib/calc.lua: a joker's reaction inside vanilla's own context walk), played where the answer's func runs.
function M.play_flow(rows) play_rows({ walk = true }, rows) end
-- A flow played outside a stream (the stream-less use, lib/hooks/consumables.lua F.render_use): the same row player, its event rows
-- queued as the mod's own events (queue_event: the player tag and F.bb_event's mark).
function M.play_queued(rows) play_rows({ inline = true }, rows) end
M.primitives = BASIC_ANIMATION -- spec hook point: the executor reads this table at call time

-- Another module's primitive (the play frame's ops): added to the closed set through here, never by writing into M.primitives.
-- Refuses a name that already exists (a duplicate would silently replace a voice) and a name the server did not declare in the
-- generated closed list (PRESENT.primitives); returns ok.
function M.register_primitive(name, fn)
	if type(name) ~= "string" or type(fn) ~= "function" or BASIC_ANIMATION[name] ~= nil then return false end
	local PRESENT = P.present()
	local declared = type(PRESENT) == "table" and PRESENT.primitives or nil
	local found = false
	for _, n in ipairs(type(declared) == "table" and declared or {}) do
		if n == name then found = true; break end
	end
	if not found then
		log.warn("PLAYER register_primitive: '" .. name .. "' is not in the server's declared primitive set")
		return false
	end
	BASIC_ANIMATION[name] = fn
	return true
end

-- ---- what the other parts read (P) ---------------------------------------------------------------------------------------
P.op_rows = op_rows
P.g, P.queue_event, P.BASIC_ANIMATION, P.release_dissolve_marks = g, queue_event, BASIC_ANIMATION, release_dissolve_marks
-- a reset (re-auth, leave, a native run start) forgets the creates still queued
function P.reset_creates()
	PENDING_MAT = {}
	LEAD_GROUP = nil
end
end --@wrap
