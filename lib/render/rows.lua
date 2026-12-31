-- Draws the joker and consumable rows and their slot limits from the server's data.
-- lib/render/rows_core.lua plans the changes; this file carries them out. Called from lib/sync.lua.
--
-- Technical notes:
-- lib/sync.lua calls M.apply (through apply_server_writes) on every view taken in. lib/render/rows_core.lua (pure) plans; this file
-- executes.
--   * What is drawn is decided by lib/render/rows_core.lua: the view's rows against what THIS writer drew (BUILT) give ordered
--     DESTROY / CREATE / MOVE / CHANGE / SLOTS steps, and this file only runs them.
--   * Every row change is remove + a FRESH build, as one ordered create step (in the style of build_card in renderer.lua): key, edition and
--     stickers go in through setters on a card that is in no area yet. No set_ability / set_base / set_edition on a live card, no
--     add_to_deck, no money easing (lib/player.lua owns money). Sell value and live values are re-stamped in place (CHANGE), and every
--     frame through the card_update add-on below.
--   * Amber Acorn: a faceDown row (key nil) is a CREATE of an identity-free stand-in (the neutral base center, face down, with the
--     make_hidden_stand_in behaviours). A reveal is DESTROY + CREATE at the slot. Hiding the whole owned row is done IN PLACE (hide_row_without_rebuild): the
--     cards are kept and turned over by vanilla's own Blind:set_blind flip and its three shuffle beats (which roll nothing: lovely/shuffle.toml), with no re-creation.
--   * A card the stream holds (F.creates_held()) is not built here: its CREATE (and the DESTROY of the card it replaces) wait for the next
--     apply. There is no retry in this writer; the release hook point belongs to whoever holds the card.
-- Server truth only: BUILT is what this writer drew; the areas are read only to find those cards (never to decide anything).
-- A chunk run as chunk(S, F, ctx) (F.load_render_modules): `local S, F, ctx = ...` ... `return M`; it defines no F.* function.

local S, F, ctx = ...
local log = ctx.log
local Core = ctx.load_lib("lib/render/rows_core.lua")
local messages = ctx.messages or ctx.load_lib("lib/messages.lua")

local M = { stats = { applies = 0, creates = 0, destroys = 0, moves = 0, changes = 0, deferred = 0, strays = 0 } }

local ROWS = { "jokers", "consumables" }
local first_logged = false
-- BUILT[row][id] = { card = <the card this writer drew or taken in by its server uid>, item = <its rows_core item> }
local BUILT = { jokers = {}, consumables = {} }
-- CLAIMS[uid] = { row, card, src }: a card a press put on a row AHEAD of its reply (a pack pick: vanilla's use_card emplaces it at the press).
-- Every card on a row has ONE record, in one of two states: CLAIMED (here: the press's, until its action ends) or OWNED (BUILT: a view
-- listed it). A claimed card is never a stray and its uid is never built a second time; the view that lists it turns the claim into
-- ownership of that same card (locate), the action's end cleanups it (M.cleanup).
--   CLASS: a card on a server-owned row with no owner record, removed as a stray by whichever apply ran before its reply.
local CLAIMS = {}

ctx.on_leave(function()
	first_logged = false
	BUILT = { jokers = {}, consumables = {} }
	CLAIMS = {}
end)

local function area_of(row) return row == "jokers" and G.jokers or G.consumeables end

local function game_is_removing(c)
	return c ~= nil and (c.slatro_selling == true or c.removed == true or c.slatro_dissolving == true)
end

local function start_materialize_effect(card)
	if F.materialize then return F.materialize(card) end
	if card and card.start_materialize then card:start_materialize() end
end


-- ---- Amber Acorn stand-in (no popup, "?" price, refuses to turn face up) ----
local function make_hidden_stand_in(nc, keep_face)
	nc.slatro_hidden = true
	nc.sell_cost_label = "?"
	nc.highlight = function(self, is_highlighted)
		self.highlighted = is_highlighted
		if self.children and self.children.use_button then
			self.children.use_button:remove()
			self.children.use_button = nil
		end
		if is_highlighted and self.area and self.area.config and self.area.config.type ~= "shop" and UIBox
			and G.UIDEF and G.UIDEF.use_and_sell_buttons then
			self.children = self.children or {}
			self.children.use_button = UIBox{
				definition = G.UIDEF.use_and_sell_buttons(self),
				config = { align = "cr", offset = { x = -0.4, y = 0 }, parent = self } }
		end
	end
	-- keep_face: an owned card hidden in place turns over through vanilla's own flip (Blind:set_blind), not by being re-created face down
	if not keep_face then nc.facing, nc.sprite_facing = "back", "back" end
	nc.flip = function(self, ...)
		if self.slatro_hidden and self.facing == "back" then return end
		return Card.flip(self, ...)
	end
end

-- ---- fresh builds ----
-- THE one place this writer lays a card it built from a view row into a row's area (build_joker and build_consumable both call it).
-- No vanilla counterpart to call instead: vanilla lays a card at each of its ~50 create sites (create_card + add_to_deck + area:emplace,
-- e.g. card.lua:2418 Perkeo, :1693 / :1722 / :1734 the consumable creates), every one fed by its own pool roll; a row card built from a
-- server uid has none of those rolls (one ordered create op for every server CREATE, no per-source creation path).
local function lay(area, nc, hidden)
	area:emplace(nc, nil, hidden or nil)
end
-- `from` = the card a COPY copies: the copy starts ON it, as vanilla's copy_card builds it (common_events.lua:2157 Card(other.T.x, other.T.y, ...));
-- every other make starts at the area's centre, as create_card does (common_events.lua:2090).
--   CLASS: a server COPY was built where a CREATE is (the row's centre), so the copy slid in from the wrong place.
local function new_card(area, center, from)
	local x, y = area.T.x + area.T.w / 2, area.T.y
	if type(from) == "table" and type(from.T) == "table" and from.T.x ~= nil and from.T.y ~= nil then x, y = from.T.x, from.T.y end
	return Card(x, y, G.CARD_W, G.CARD_H, G.P_CARDS.empty, center,
		F.card_params({ bypass_discovery_center = true, bypass_discovery_ui = true }))
end

-- Does a stream effect animation own this card's materialize? (lib/player.lua: the create effect animation queued for the uid resolves the card and starts it.)
-- Then the build does not start a second one on top of the effect animation's. `force` (the stream's own spawn, whose effect animation has nothing to resolve) always does.
local function stream_owns_fx(uid)
	local pl = F.player
	return pl ~= nil and pl.materializing ~= nil and uid ~= nil and pl.materializing(uid) == true
end

local function build_joker(r, hidden, force, nofx, from)
	local area = G.jokers
	local center = hidden and G.P_CENTERS.c_base or G.P_CENTERS[r.key]
	if not (center and Card and area) then return nil end
	local nc
	local ok, err = pcall(function()
		nc = new_card(area, center, from)
		if hidden then
			make_hidden_stand_in(nc)
		else
			if r.eternal and nc.set_eternal then nc:set_eternal(true) end
			if r.perishable and nc.set_perishable then nc:set_perishable(true) end
			if r.rental and nc.set_rental then nc:set_rental(true) end
			-- `force` = the stream's create op makes this joker now: vanilla's create_card dress (messages.dress). A view row laid by apply is silent.
			messages.dress(nc, force and "created" or "laid", nil, messages.edition_table(r.edition))
			nc.slatro_owned = true
			nc.slatro_uid = r.uid
			nc.slatro_jk_key, nc.slatro_jk_edition = r.key, r.edition
			-- set_rental recomputes the cost: the server's sell value is written after every setter
			Core.stamp_values(nc, r)
			if r.sellValue then nc.sell_cost, nc.slatro_sell = r.sellValue, r.sellValue end
			-- vanilla's create_card path ends in add_to_deck, whose closing in-blind set_blind event is a blocking event in the base queue that
			-- the deal waits behind (card.lua:641). The view-owned shim (lovely/run.toml run.view_add_to_deck) queues that event and nothing else.
			nc.slatro_view_owned = true
			if nc.add_to_deck then nc:add_to_deck() end
		end
		if not nofx and (force or hidden or not stream_owns_fx(r.uid)) then start_materialize_effect(nc) end
		lay(area, nc, hidden)
	end)
	if not ok then log.warn("[ROWS] joker build failed: " .. tostring(err)); return nil end
	return nc
end

-- loud: a stream create effect animation stamps the edition un-silenced, as vanilla's Perkeo copy does (card.lua:2418: the Negative chime)
local function build_consumable(r, loud, force, nofx, from)
	local area = G.consumeables
	local center = G.P_CENTERS[r.key]
	if not (center and Card and area) then return nil end
	local nc
	local ok, err = pcall(function()
		nc = new_card(area, center, from)
		messages.dress(nc, loud == true and "copied" or "laid", nil, messages.edition_table(r.edition))
		nc.slatro_uid = r.uid
		if r.sellValue then nc.sell_cost, nc.slatro_sell = r.sellValue, r.sellValue end -- the server's sell value, as a joker row's
		-- the same closing add_to_deck as build_joker: vanilla's create_card path queues the in-blind set_blind event (card.lua:641) the deal waits behind
		nc.slatro_view_owned = true
		if nc.add_to_deck then nc:add_to_deck() end
		if not nofx and (force or not stream_owns_fx(r.uid)) then start_materialize_effect(nc) end
		lay(area, nc)
	end)
	if not ok then log.warn("[ROWS] consumable build failed: " .. tostring(err)); return nil end
	return nc
end

local function rows_by_uid(rows)
	local by = {}
	for _, r in ipairs(type(rows) == "table" and rows or {}) do
		if type(r) == "table" and r.uid ~= nil and r.key ~= nil then by[r.uid] = r end
	end
	return by
end

-- A removed card leaves with vanilla's start_dissolve when it is visible (a built card of the run); only a stray (a card this writer
-- did not draw: a fresh run's native leftovers) or a card with no dissolve leaves instantly. The card is detached from the area first,
-- so the row is already the server's; start_dissolve's own tail event removes the card.
-- THE one remove path of a row card the server no longer has (apply's DESTROY and stray ops, and M.release for a pack card no row took).
-- No vanilla counterpart to call: every vanilla removal of a row card is its own effect_animation (Card:sell_card card.lua:1928-1945, a joker's destroy,
-- the pack's use_card dissolve button_callbacks.lua:2304) and those run natively (game_is_removing skips them, see the judged destroy-* /
-- sell-* cases: zero calls here). What reaches this is a card NO effect animation took -- a fix the screen of a row the server owns -- so it leaves by the
-- native Card:start_dissolve METHOD itself (the same kind of call as hooks/hand.lua's dissolve), or instantly for a stray / a rebuild / a stand-in.
local function remove_card(area, c, instant)
	if game_is_removing(c) then return end
	pcall(function()
		area:remove_card(c)
		if not instant and not c.slatro_hidden and c.start_dissolve then
			c.slatro_dissolving = true
			c:start_dissolve()
		elseif c.remove then
			c:remove()
		end
	end)
end

-- release(card) -- a card another renderer put on a row (a pack pick vanilla emplaced) that no row owner taken in: it plays its exit through the
-- one remove path and the next apply builds the row's own card from the view.
function M.release(card)
	if card and card.area then remove_card(card.area, card, false) end
end

-- put `c` at slot `index` of the row's LIVE cards (cards leaving natively keep their place and are not counted)
local function place(area, c, index)
	local cards = area.cards
	for i, x in ipairs(cards) do if x == c then table.remove(cards, i); break end end
	local pos, seen = #cards + 1, 0
	if index <= 1 then
		pos = 1
	else
		for i, x in ipairs(cards) do
			if not game_is_removing(x) then seen = seen + 1 end
			if seen >= index - 1 then pos = i + 1; break end
		end
	end
	table.insert(cards, pos, c)
	if area.set_ranks then area:set_ranks() end
end

-- Only an area SMODS counts card_limit / extra_slots_used on (joker, hand: SMODS.should_handle_limit, the retired fork src/utils.lua:3935) carries
-- those sums in its limit. A shop shelf is not counted: folding a shelved Negative's +1 into its extra_slots here made the next
-- handle_card_limit (utils.lua:3982, total = base + mod) leave the shelf one slot short per Negative, so the row laid out for fewer slots
-- and shifted. The area's own class decides; the shelf's limit is the view's number as written.
--   CLASS: native area bookkeeping applied to an area native does not count; one rule (SMODS's own), no per-area special case.
local function counts_card_slots(area)
	local sm = rawget(_G, "SMODS")
	return sm ~= nil and type(sm.should_handle_limit) == "function" and sm.should_handle_limit(area) and true or false
end

local function set_area_limit(area, n)
	if not (area and area.config and type(n) == "number") then return false end
	local before = area.config.card_limit
	local cl = area.config.card_limits
	if cl and area.count_property and counts_card_slots(area) then
		pcall(function()
			cl.extra_slots = area:count_property("card_limit")
			cl.extra_slots_used = area:count_property("extra_slots_used")
		end)
	end
	area.config.card_limit = n
	if cl and cl.mod then cl.total_slots = (cl.base or 0) + cl.mod + (counts_card_slots(area) and cl.extra_slots or 0) end
	return before ~= n
end

-- the planner's SLOTS op: only the limits it names
local function apply_slots(o)
	if not G then return end
	if o.jokers ~= nil then set_area_limit(G.jokers, o.jokers) end
	if o.consumables ~= nil then set_area_limit(G.consumeables, o.consumables) end
	if type(o.shop) == "number" then
		if G.GAME and G.GAME.shop then G.GAME.shop.joker_max = o.shop end
		if set_area_limit(G.shop_jokers, o.shop) then
			pcall(function()
				if G.shop_jokers.T and G.CARD_W then G.shop_jokers.T.w = o.shop * 1.02 * G.CARD_W end
				if G.shop and G.shop.recalculate then G.shop:recalculate() end
			end)
		end
	end
end

-- Amber Acorn hides the row IN PLACE: the owned cards are kept, marked as identity-free stand-ins (their server slot is their place in the
-- area, so a rearrangement needs no bookkeeping), and vanilla's own Blind:set_blind flip + its three beats turn them over at their own times
-- (the beats move the cards by BB.shuffle_off below, never by a game roll). Only when
-- the view hides the whole row and this writer's cards are exactly that many visible, non-hidden jokers; anything else (a stand-in
-- already there, a mixed row) is the ordinary DESTROY + CREATE.
local function hide_row_without_rebuild(view_jokers)
	local rows = type(view_jokers) == "table" and view_jokers or {}
	local n = #rows
	if n == 0 then return end
	for _, r in ipairs(rows) do
		if not (type(r) == "table" and r.key == nil and r.faceDown == true) then return end
	end
	local order = {}
	for _, c in ipairs(G.jokers.cards) do
		if not game_is_removing(c) then order[#order + 1] = c end
	end
	if #order ~= n then return end
	local by_card = {}
	for id, b in pairs(BUILT.jokers) do by_card[b.card] = id end
	for _, c in ipairs(order) do
		if not by_card[c] or c.slatro_hidden then return end
	end
	BUILT.jokers = {}
	for k, c in ipairs(order) do
		make_hidden_stand_in(c, true)
		BUILT.jokers["?" .. k] = { card = c, item = { id = "?" .. k, sig = "hidden" } }
	end
end

-- a stand-in's id is its place among the row's stand-ins: after a beat of the Acorn rearrangement the cards are renumbered, never moved back
local function renumber_hidden()
	local k, ids = 0, {}
	for _, c in ipairs(G.jokers.cards) do
		for id, b in pairs(BUILT.jokers) do
			if b.card == c and b.item and b.item.sig == "hidden" then
				k = k + 1
				ids[#ids + 1] = { old = id, new = "?" .. k, b = b }
			end
		end
	end
	if #ids == 0 then return end
	for _, e in ipairs(ids) do BUILT.jokers[e.old] = nil end
	for _, e in ipairs(ids) do e.b.item = { id = e.new, sig = "hidden" }; BUILT.jokers[e.new] = e.b end
end

-- Amber Acorn: native's set_blind flip of the joker row runs only when the server's row says it happened (lovely/rows.toml, BB.acorn_flip,
-- answered by acorn_flip_add_on below), and its three shuffle beats keep vanilla's sounds and delays but roll nothing (lovely/shuffle.toml,
-- BB.shuffle_off below); the row order and which jokers are face down come only from the server view, built here (hidden stand-ins).

-- BB.shuffle_off (lovely/shuffle.toml shuffle.roll): the answer at the ONE line of CardArea:shuffle that rolls the game's seeded stream.
-- True = the roll is skipped (the line does not run), false = native rolls as vanilla wrote it. Live test: S.ONLINE (the server owns the run from the moment it opens):
-- the shuffle of a run the server owns is skipped from the run's first frame,
-- and `BB.server_run` (COMPETITIVE alone) would also count a run the server does not own.
--   * the draw pile (G.deck): nothing to place, the pile's order is the server's deal (every card takes its identity by uid) -> skipped.
--   * the joker row (G.jokers, the Amber Acorn beats): the row holds identity-free stand-ins while it is hidden, so the beat is a fixed
--     looks-only rearrangement, no game stream: the last card moves to the front. Every beat moves every card of a row of 2 or more, and
--     the stand-ins are renumbered after it (renumber_hidden), so the end state needs no second move whatever the beat count.
--   * every other area: left in the order it has. While the run is live the game's roll line cannot run for ANY caller (the default is
--     "skipped", so a future caller on another area cannot bring the roll back).
--   Not live: false for every area, native rolls as vanilla wrote it.
--   CLASS: native rolled a stream on a path the server owns and the mod accepted or overwrote the result.
function M.shuffle_off(area)
	if not S.ONLINE then return false end
	if G and area ~= nil and area == G.jokers then
		local cards = area.cards
		if type(cards) == "table" and #cards > 1 then table.insert(cards, 1, table.remove(cards)) end
	end
	return true
end

local function dragging(row)
	if row == "jokers" then return F.joker_drag_live and F.joker_drag_live() end
	local d = G.CONTROLLER and G.CONTROLLER.dragging
	return d and d.target and d.target.area == G.consumeables
end

local function same_edition(card, ed)
	local have = card.edition
	if type(have) ~= "table" or type(ed) ~= "table" then return false end
	for k, v in pairs(ed) do if have[k] ~= v then return false end end
	return true
end

-- is `card` on the row's area? (the adoption's precondition: this writer keeps a record only for a card that is ON its row)
local function on_row(row, card)
	local area = BUILT[row] and area_of(row) or nil
	for _, c in ipairs((area and area.cards) or {}) do if c == card then return true end end
	return false
end

-- own(row, card, r) -> card | nil. THE adoption: a card another renderer already drew and showed (a pack pick, a shop buy, a use's
-- created joker) becomes this row's card WITHOUT a rebuild. It gets the stamps build_joker / build_consumable write (uid, owned, sell
-- value, stickers, edition, live values) from the view's row `r` and its record becomes OWNED (BUILT), ending any claim on that uid.
--   CLASS: a second drawing of a card the player already saw (remove + fresh build) flickered it; one adoption path, no rebuild.
-- An edition the card already carries is not set again (Card:set_edition nils it first and a Negative card re-adds +1 card_limit).
local function own(row, card, r)
	local ok, err = pcall(function()
		if row == "jokers" then
			if r.eternal and card.set_eternal then card:set_eternal(true) end
			if r.perishable and card.set_perishable then card:set_perishable(true) end
			if r.rental and card.set_rental then card:set_rental(true) end
			local ed = messages.edition_table(r.edition)
			if not same_edition(card, ed) then messages.dress(card, "laid", nil, ed) end
			card.slatro_owned = true
			card.slatro_jk_key, card.slatro_jk_edition = r.key, r.edition
			Core.stamp_values(card, r)
			if r.sellValue then card.sell_cost, card.slatro_sell = r.sellValue, r.sellValue end
		else
			local ed = messages.edition_table(r.edition)
			if not same_edition(card, ed) then messages.dress(card, "laid", nil, ed) end
			if r.sellValue then card.sell_cost, card.slatro_sell = r.sellValue, r.sellValue end
		end
		card.slatro_uid = r.uid
		BUILT[row][r.uid] = { card = card, item = Core.items({ r })[1], key = r.key }
	end)
	if not ok then log.warn("[ROWS] take in failed: " .. tostring(err)); return nil end
	CLAIMS[r.uid] = nil
	return card
end

-- ---- what is on an area, as the writer's own record: BUILT cards in area order, the cards it did not build, the rest ----
-- A card this writer did not draw is taken in only by its server uid, when the applied view lists it (own: the one adoption path). A
-- CLAIMED card the view does not list yet (the view from before its press) stays where the press put it, outside the animation steps. Anything
-- else has no record: a stray.
local function locate(row, want_by)
	local area = area_of(row)
	local on, by_card, shown, strays = {}, {}, {}, {}
	for _, c in ipairs((area and area.cards) or {}) do on[c] = true end
	for id, b in pairs(BUILT[row]) do
		if not on[b.card] or game_is_removing(b.card) then BUILT[row][id] = nil end
	end
	for id, b in pairs(BUILT[row]) do by_card[b.card] = id end
	for _, c in ipairs((area and area.cards) or {}) do
		if not by_card[c] and not game_is_removing(c) then
			local uid = (not c.slatro_hidden) and c.slatro_uid or nil
			local r = uid ~= nil and want_by[uid] or nil
			local claim = uid ~= nil and CLAIMS[uid] or nil
			if r and not BUILT[row][uid] and own(row, c, r) then
				by_card[c] = uid
			elseif not (claim and claim.card == c) then
				strays[#strays + 1] = c
			end
		end
	end
	for _, c in ipairs((area and area.cards) or {}) do
		local id = by_card[c]
		if id then shown[#shown + 1] = BUILT[row][id].item end
	end
	return shown, strays
end

-- spawn(row, rows, uid, loud, nofx, from) -> the card | nil. `from` = the uid of the card this one COPIES (the entry names it; same row): the copy starts on it. `nofx` leaves the entrance effects (materialize) to the caller (Top-up: vanilla emplaces with none). The stream's create effect animation (lib/hooks/consumables.lua F.spawn_created) for a card the
-- hold kept out of apply: the SAME builder and the same bookkeeping as the CREATE op (constructor only, no create_card, no
-- add_to_deck), the card from the server's row `uid` in `rows` (a view row list), at that row's view slot. The limits are the view's.
--   CLASS: native create_card + add_to_deck decided server-owned state (poll pools, rolled an edition, hand size / slots on add); a
--   server CREATE has one path, this writer's builder, and every number it shows is written from the view.
function M.spawn(row, rows, uid, loud, nofx, from)
	if not (G and G.jokers and G.consumeables and Card and G.P_CENTERS) then return nil end
	local r, index
	for i, it in ipairs(Core.items(rows)) do
		if it.id == uid then index = i; break end
	end
	for _, x in ipairs(type(rows) == "table" and rows or {}) do
		if type(x) == "table" and x.uid == uid and x.key ~= nil then r = x; break end
	end
	if not (r and index) then return nil end
	if BUILT[row][uid] and not game_is_removing(BUILT[row][uid].card) then return BUILT[row][uid].card end
	local src = nil -- the copied card: this writer's own build of that uid, else the row's native card stamped with it (a bought or taken in card)
	if from ~= nil then
		src = BUILT[row][from] and BUILT[row][from].card or nil
		if not src then
			for _, x in ipairs(area_of(row).cards or {}) do
				if x.slatro_uid == from then src = x; break end
			end
		end
	end
	local c
	if row == "jokers" then c = build_joker(r, false, true, nofx, src) else c = build_consumable(r, loud, true, nofx, src) end
	if not c then return nil end
	BUILT[row][uid] = { card = c, item = Core.items({ r })[1], key = r.key }
	place(area_of(row), c, index)
	M.stats.creates = M.stats.creates + 1
	return c
end

-- take_update(card, kind, row) -> card | nil (F.rows_take_update). A card vanilla's own use already put on the row (a use's created joker, an edition
-- written on a row joker: the restamp basic animation) is owned from the reply's row for it (own, the one adoption path). A card that is NOT on
-- its row is refused: this writer keeps no record of a card it cannot find, and the caller is told so (nil).
function M.take_update(card, kind, r)
	if not (card and type(r) == "table" and r.uid ~= nil and BUILT[kind]) then return nil end
	if not on_row(kind, card) then
		log.warn("[ROWS] take in refused: card not on the row uid=" .. tostring(r.uid))
		return nil
	end
	return own(kind, card, r)
end

-- claim(row, uid, card, src) -> bool. AT THE PRESS, before the vanilla call that moves `card` to `row`: the press's record of a card the
-- reply has not confirmed yet. Until M.cleanup no apply removes the card or builds a second one for `uid`.
function M.claim(row, uid, card, src)
	if not (BUILT[row] and uid ~= nil and card) then return false end
	CLAIMS[uid] = { row = row, card = card, src = src }
	log.info("[ROWS] claim row=" .. tostring(row) .. " uid=" .. tostring(uid) .. " src=" .. tostring(src))
	return true
end

-- cleanup(uid, accepted) -> card | nil. The action ended.
--   accepted: the reply's view was taken in. The card is OWNED when that view lists the uid (an apply already did it, or it is done here
--     from the view in force: the fills from server wait while a stream plays); a listed card that is not on the row yet keeps its claim and the
--     next apply takes in it where it lands. A view that does not list it: the card leaves through M.release, with a WARN.
--   refused / no reply: the record is dropped and the card is handed back to the caller for its own move home.
function M.cleanup(uid, accepted)
	local cl = uid ~= nil and CLAIMS[uid] or nil
	if uid ~= nil then CLAIMS[uid] = nil end
	if not accepted then
		if cl then log.info("[ROWS] claim dropped uid=" .. tostring(uid)) end
		return cl and cl.card or nil
	end
	for _, row in ipairs(ROWS) do
		local b = BUILT[row][uid]
		if b and not game_is_removing(b.card) then return b.card end
	end
	if not cl then return nil end
	local r = rows_by_uid(S.VIEW and S.VIEW[cl.row])[uid]
	if r and on_row(cl.row, cl.card) then return own(cl.row, cl.card, r) end
	if r then
		CLAIMS[uid] = cl
		return cl.card
	end
	log.warn("[ROWS] an accepted claim the view does not list: released row=" .. tostring(cl.row) .. " uid=" .. tostring(uid))
	M.release(cl.card)
	return nil
end

-- The uids the reply's own entry stream destroys and has not played yet (the DESTROY entries' targetUid of the round-end stream the play's
-- reply staged; a play reply's stream marks its targets at emit, lib/player.lua BASIC ANIMATION.dissolve). A card in this set leaves on ITS effect animation
-- (vanilla's own presentation, lib/effect_animations), never by this fix the screen: the view already lacks it, and removing it here starts the native
-- dissolve ahead of the effect animation (the effect animation then finds the card gone and every cue behind it comes early).
--   CLASS: two owners of one card's removal -- the fix the screen answered a removal the entry stream owns. One rule keyed by the entry's kind.
local function stream_destroys()
	local RE = F.render.roundend
	local entries = RE and RE.after_animations_entries and RE.after_animations_entries() or nil
	local out
	for _, e in ipairs(type(entries) == "table" and entries or {}) do
		if type(e) == "table" and e.kind == "DESTROY" and e.targetUid ~= nil then out = out or {}; out[e.targetUid] = true end
	end
	return out
end

-- apply(view) -> nothing; one taken in view reaches this once (the claim add-on dedupes by render_fn)
function M.apply(view)
	if not (S.ONLINE and view and G and G.jokers and G.jokers.cards and G.consumeables and G.consumeables.cards and Card and G.P_CENTERS) then return end
	M.stats.applies = M.stats.applies + 1
	if not first_logged then
		first_logged = true
		log.info("[RENDER] phase owned: rows (" .. tostring(view.phase) .. ")")
	end
	local held = F.creates_held and F.creates_held() or false
	hide_row_without_rebuild(view.jokers)
	renumber_hidden()
	local slots = { jokers = view.jokerSlots, consumables = view.consumableSlots, shop = view.shopSlots }
	local want = { jokers = rows_by_uid(view.jokers), consumables = rows_by_uid(view.consumables) }
	local shown = { jokers = {}, consumables = {}, slots = {} } -- the limits are re-asserted every apply: native writes them too (Negative)
	local ops
	local owed = stream_destroys()
	for _, row in ipairs(ROWS) do
		local strays
		shown[row], strays = locate(row, want[row])
		for _, c in ipairs(strays) do
			if not (owed and c.slatro_uid ~= nil and owed[c.slatro_uid]) then
				-- a card with no record (not claimed, not owned, not the stream's target): a uid-stamped one is always a bug, so it is said
				log.warn("[ROWS] stray removed row=" .. row .. " uid=" .. tostring(c.slatro_uid) .. " key="
					.. tostring(c.config and c.config.center and c.config.center.key) .. " view_rev=" .. tostring(view.rev))
				remove_card(area_of(row), c, true)
				M.stats.strays = M.stats.strays + 1
			end
		end
		if owed then
			-- the stream's target stays on the row, outside the animation steps: no DESTROY op, no MOVE of the cards beside it
			local kept = {}
			for _, it in ipairs(shown[row]) do
				if not owed[it.id] then kept[#kept + 1] = it end
			end
			shown[row] = kept
		end
	end
	ops = Core.animation_steps(shown, view.jokers, view.consumables, slots)
	-- a held CREATE keeps the card it replaces (a sig change is DESTROY + CREATE in one step: no hole while it waits)
	local creating = {}
	for _, o in ipairs(ops) do if o.op == "CREATE" then creating[o.row .. "|" .. tostring(o.id)] = true end end
	for _, o in ipairs(ops) do
		if o.op == "DESTROY" then
			if not (held and creating[o.row .. "|" .. tostring(o.id)]) then
				local b = BUILT[o.row][o.id]
				-- a rebuild (the same id is re-created: sig change) swaps the card in place, instantly; a real removal dissolves
				if b then remove_card(area_of(o.row), b.card, creating[o.row .. "|" .. tostring(o.id)] == true) end
				BUILT[o.row][o.id] = nil
				M.stats.destroys = M.stats.destroys + 1
			end
		elseif o.op == "CREATE" then
			local hidden = o.item.sig == "hidden"
			local r = hidden and { faceDown = true } or want[o.row][o.id]
			-- a CLAIMED uid is never built: its card is the one the press moved (in flight, or on the row behind a held stream); the
			-- next apply takes in it
			local claimed = CLAIMS[o.id] ~= nil
			if held or claimed or not r then
				M.stats.deferred = M.stats.deferred + 1
				if r then log.info("[ROWS] create deferred uid=" .. tostring(o.id) .. " held=" .. tostring(held) .. (claimed and " claimed=true" or "")) end
			else
				local c
				if o.row == "jokers" then c = build_joker(r, hidden) else c = build_consumable(r) end
				if c then
					BUILT[o.row][o.id] = { card = c, item = o.item, key = r.key }
					place(area_of(o.row), c, o.index)
					M.stats.creates = M.stats.creates + 1
				end
			end
		elseif o.op == "MOVE" then
			local b = BUILT[o.row][o.id]
			if b and not dragging(o.row) then
				place(area_of(o.row), b.card, o.index)
				M.stats.moves = M.stats.moves + 1
			end
		elseif o.op == "CHANGE" then
			local b = BUILT[o.row][o.id]
			local r = want[o.row][o.id]
			if b and r then
				if o.row == "jokers" then
					Core.stamp_values(b.card, r)
				end
				-- a sell value that moved mid-shop (Gift Card, Egg, a Clearance Sale / Liquidation redeem) is a CHANGE on either row
				b.card.slatro_sell = r.sellValue
				if r.sellValue then b.card.sell_cost = r.sellValue end
				b.item = { id = b.item.id, sig = b.item.sig, vals = o.vals, sell = o.sell }
				M.stats.changes = M.stats.changes + 1
			end
		elseif o.op == "SLOTS" then
			apply_slots(o)
		end
	end
end

-- rows.acorn_flip (lovely/rows.toml): while this renderer owns the jokers row, native's Amber Acorn flip and its three beats run only when
-- the server's row says the flip happened (server truth: the view's face-down rows). The beats keep vanilla's sounds and delays and roll
-- nothing (BB.shuffle_off above). This add-on is only reached when BB.online() is already true (the lovely gate asks it first), so asking the
-- same flag here only keeps one reader in this file.
local function acorn_flip_add_on(_, _blind)
	if not S.ONLINE then return BB.PASS end
	for _, r in ipairs((S.VIEW and S.VIEW.jokers) or {}) do
		if type(r) == "table" and r.key == nil and r.faceDown == true then return BB.PASS end
	end
	return true
end

-- Write the row's live numbers onto the native ability slots (ONLY fields the card already has; t_chips needs a typed joker, native indexes
-- the hand by ability.type). The one place the numbers reach `ability`: the card_update add-on re-asserts through it every frame, and a
-- scaling step of the steps writes through it at its effect animation.
local function assert_vals(v, a)
	if v and a then
		if v.mult and a.mult ~= nil then a.mult = v.mult end
		if v.x_mult and a.x_mult ~= nil then a.x_mult = v.x_mult end
		if v.chips and a.t_chips ~= nil and a.type ~= nil and a.type ~= "" then a.t_chips = v.chips end
		local x = a.extra
		if type(x) == "table" then
			if v.mult and x.mult ~= nil then x.mult = v.mult end
			if v.x_mult and x.Xmult ~= nil then x.Xmult = v.x_mult end
			if v.x_mult and x.x_mult ~= nil then x.x_mult = v.x_mult end
			if v.chips and x.chips ~= nil then x.chips = v.chips end
		end
	end
end

-- card_update (lovely/packs.toml packs.card_update): while the jokers row is claimed, a stamped joker's live values and sell price come
-- from the row (the stamps this writer's CREATE / CHANGE wrote from the view), re-asserted after native's own update.
local function card_update_add_on(_cu, self, dt)
	if not (S.ONLINE and (self.slatro_vals or self.slatro_sell or self.slatro_perish or self.slatro_counters or self.slatro_debuff)) then return BB.PASS end
	_cu(self, dt)
	-- blueprint_compat is NOT fed here: lib/joker_spec.lua sets it on each center at registration from the content row (row.bp)
	local v, a = self.slatro_vals, self.ability
	-- the native counters the tooltip / JokerDisplay read (loyalty_remaining, invis_rounds ..): the server's numbers, written as the fill from server;
	-- the field names come from the row, never from a joker key
	if self.slatro_counters and a then Core.write_counters(a, self.slatro_counters) end
	-- the sticker's "(N remaining)" reads ability.perish_tally: the server's count, written as the fill from server (native never counts it down)
	if self.slatro_perish and a then a.perish_tally = self.slatro_perish end
	-- a perished joker wears the server's debuff look: a render-target write of its word (no set_debuff: it runs remove_from_deck on its own timing)
	if self.slatro_debuff == true and self.debuff ~= true then self.debuff = true end
	assert_vals(v, a)
	if self.slatro_sell then self.sell_cost = self.slatro_sell end
	return nil
end

-- The server slot (0-based) of a face-down stand-in this module built: its item id ("?k") against the view's rows. nil for a card
-- this module did not build as a stand-in.
function M.hidden_slot_of(card, view)
	for id, b in pairs(BUILT.jokers) do
		if b.card == card then return Core.hidden_slot(view and view.jokers, id) end
	end
	return nil
end

-- A joker's scaling step (a ReplayEntry carrying jokerValues): the acting joker's numbers AFTER the step land at the step's effect animation. They go
-- through the same stamp + writer the row sync uses (slatro_vals / assert_vals), so the next row adoption and the card_update add-on agree with
-- the step, and JokerDisplay is told to read them now: its box ticks up mid-scoring instead of at the end of the hand. Generic: the rows say
-- which numbers, never a joker key.
function M.write_values(card, values)
	local v = Core.live_vals({ liveValues = values })
	if not (card and v) then return false end
	card.slatro_vals = v
	assert_vals(v, card.ability)
	local jd = rawget(_G, "JokerDisplay")
	if type(jd) == "table" and type(jd.update_all_joker_display) == "function" then pcall(jd.update_all_joker_display, false, false, "slatro_step") end
	return true
end

-- The screen-clean cleanup's rows owner: this writer's own ledger (BUILT: the cards it drew or taken in, by uid) against the view's row uids.
-- A ledger card whose uid the view no longer lists is removed and reported once ({ area, uid, key, why }); a held card is never touched.
-- The decision is ledger-vs-VIEW only (never a native read of the card's centre / edition / base). A card in a hand-off is spared: leaving
-- natively (sold / dissolving / removed), claimed by a press, the stream's own target, in flight, mid-drag, or while a create is held.
-- A view that carries no list for a row decides nothing for it. Removal is by uid (the ledger's card), never by position.
--   CLASS: a row card the server no longer holds stayed drawn; the row's own ledger vs VIEW resolves it at a break point.
function M.cleanup_full(view)
	local out = {}
	if not (S.ONLINE and type(view) == "table" and G and G.jokers and G.consumeables) then return out end
	if F.creates_held and F.creates_held() then return out end
	local owed = stream_destroys()
	local inflight = type(S.INFLIGHT_UIDS) == "table" and S.INFLIGHT_UIDS or {}
	for _, row in ipairs(ROWS) do
		if type(view[row]) == "table" then
			local want = rows_by_uid(view[row])
			local faceDown = false
			for _, r in ipairs(view[row]) do if type(r) == "table" and r.key == nil and r.faceDown == true then faceDown = true end end
			local gone = {}
			for id, b in pairs(BUILT[row]) do
				if not on_row(row, b.card) then
					-- off the row (a used consumable dissolving in G.play, a card another effect animation moved): not this owner's, dropped as locate does
					BUILT[row][id] = nil
				elseif not (want[id] or CLAIMS[id] or (owed and owed[id]) or inflight[id] or game_is_removing(b.card)) then
					gone[#gone + 1] = id
				end
			end
			if not (faceDown or dragging(row)) then
				table.sort(gone, function(a, b) return tostring(a) < tostring(b) end)
				for _, id in ipairs(gone) do
					local b = BUILT[row][id]
					BUILT[row][id] = nil
					remove_card(area_of(row), b.card, true)
					M.stats.strays = M.stats.strays + 1
					out[#out + 1] = { area = row, uid = id, key = b.key, why = "the row drew it and the view no longer lists it" }
				end
			end
		end
	end
	return out
end

function M.install()
	log.debug("[ROWS] install: the one writer of jokers, consumables, slots")
	local cleanup = F.render.cleanup
	if cleanup and cleanup.register then cleanup.register("rows", M.cleanup_full) end
	F.rows_take_update = M.take_update
	F.rows_write_values = M.write_values
	if BB then BB.shuffle_off = M.shuffle_off end -- lovely/shuffle.toml's plain handler (no native to re-enter, no dispatcher)
	if BB and BB.round_add_on then
		BB.round_add_on("card_update", card_update_add_on)
		BB.round_add_on("acorn_flip", acorn_flip_add_on)
	end
end

M.test_exports = { card_update_add_on = card_update_add_on, built = function() return BUILT end, claims = function() return CLAIMS end }

return M
