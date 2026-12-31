-- Shared behaviour for jokers, consumables and booster packs: using a consumable, saving joker order, hand levels, the active-joker shake.
-- Still called by the screens in lib/render and by other hooks.
--
-- Technical notes:
-- The old native-pack add-ons are gone (open, pick, skip, the pack fill from the server, dressing cards, the tag-pack open, turning off
-- seals, the row screen repairs, the Acorn stand-ins). Packs, rows, round end and the round are now owned by lib/render. One piece is
-- KEPT: the tag-pack open at run start / blind select (F.open_tag_pack_now, F.fix_screen_tag_pack), which lib/hooks/run.lua and lib/sync.lua
-- still call.
-- What remains is the shared part the renderer and the other hooks call: the consumable use stream (F.build_consumable_use_animation,
-- F.render_use), holding and spawning created cards (F.wait_for_animation_creates, spawn_created, release_creates), sending the joker
-- order, the phantom row, render_hand_levels and the active-joker shake.
-- Written as a function that receives (S, F, ctx) and returns its table; see lib/transport.lua.

return function(S, F, ctx) --@wrap
local log, ServerDriven, messages = ctx.log, ctx.ServerDriven, ctx.messages --@wrap
local M = {} --@wrap

-- a gated source installs only when the lovely patch(es) it rides on matched (BBR_LOVELY markers set at chunk load);
-- the install closure raises ([INSTALL FAILED] in the report) when a marker is missing. Read at install only.
local needs_patch = ctx.load_lib("lib/lovely_check.lua").needs_patch

-- Every start_materialize in this module goes through F.materialize (the bootstrap: one emitter per card). A bare spec ctx
-- without it starts the materialize directly.
local function start_materialize_effect(card)
	if F.materialize then return F.materialize(card) end
	if card and card.start_materialize then card:start_materialize() end
end

-- the generic use effect animation and its closing hold (effect animations.use) are flow rows built through present.fill, never hand-built calls.
-- Pure files: ctx.load_lib (a bare spec ctx gets it from test/support/spec_load.lua).
local Present = ctx.load_lib("lib/present.lua")
local USE_FLOW = ctx.load_lib("lib/effect_animations/use.lua")
local ASTEROID_FLOW = ctx.load_lib("lib/effect_animations/asteroid.lua")

local PENDING_ORDER, REORDERS_OUT = nil, 0 -- the joker reorder in flight (see send_joker_order)
local HELD_CREATES = {} -- uid -> true: cards (consumable or joker) a steps stream is about to create (the row fixes the screen leave them to it)
-- The Nemesis's phantom jokers (VIEW.phantoms, a pure render of the server's list): uid -> the pulses last rendered
-- (PHANTOM_SHOWN) and the card showing it (PHANTOM_CARDS), in a small area of their own that is never a scoring area.
-- Bookkeeping of what THIS module drew, never a question put to native state.
local PHANTOM_SHOWN, PHANTOM_CARDS, PHANTOM_AREA = {}, {}, nil
local function phantom_clear()
	pcall(function() for _, c in pairs(PHANTOM_CARDS) do if c.remove then c:remove() end end end)
	pcall(function() if PHANTOM_AREA and PHANTOM_AREA.remove then PHANTOM_AREA:remove() end end)
	PHANTOM_SHOWN, PHANTOM_CARDS, PHANTOM_AREA = {}, {}, nil
end

local opening_pack = nil -- the server pack whose opening waits in a tag pop's func (F.open_tag_pack_now asks once); reset on leave
ctx.on_leave(function() phantom_clear(); PENDING_ORDER, REORDERS_OUT = nil, 0; HELD_CREATES = {}; opening_pack = nil end)

-- What a view's phantom list asks of the phantom row (pure). `shown` maps uid -> pulses last rendered; `rows` is
-- VIEW.phantoms ({uid, key, pulses}). add = rows not shown yet; remove = shown uids the list dropped (sorted, so the
-- order is deterministic); juice = uids whose pulses rose past what was last rendered (the phantom paid us again).
local function phantom_changes(shown, rows)
	local animation_steps, want = { add = {}, remove = {}, juice = {} }, {}
	for _, r in ipairs(type(rows) == "table" and rows or {}) do
		if type(r) == "table" and r.uid ~= nil and r.key ~= nil then
			want[r.uid] = true
			local seen = shown[r.uid]
			if seen == nil then
				animation_steps.add[#animation_steps.add + 1] = r
			elseif (tonumber(r.pulses) or 0) > seen then
				animation_steps.juice[#animation_steps.juice + 1] = r.uid
			end
		end
	end
	for uid in pairs(shown) do
		if not want[uid] then animation_steps.remove[#animation_steps.remove + 1] = uid end
	end
	table.sort(animation_steps.remove, function(a, b) return tostring(a) < tostring(b) end)
	return animation_steps
end

-- True while the player holds a joker in a drag (the controller's dragging target sits in G.jokers). A render guard
-- only: the joker row is the player's to arrange until release, so the render
-- may not fight it. Nothing semantic is decided from it (the order that matters is compared server-vs-server on release).
function F.joker_drag_live()
	return G ~= nil and F.drag_live(G.jokers) -- (lib/hooks/hand.lua: the one reading of the drag)
end


-- Render the OWNED joker row (G.jokers) to match the server's VIEW.jokers: identity (center) + EDITION
-- (Foil/Holo/Poly/Negative -- e.g. a Hex/Wheel polychrome), creating missing ones and dropping extras
-- (Hex destroys others). Display only -- the server stays authoritative for scoring. Safe to call both in
-- the shop and mid-blind (after a consumable changes the jokers), which is why it's its own function now.
-- reorderJokers is a NOTIFY action: native already shows the player's order while the reply is out. PENDING_ORDER is the
-- last uid order SENT (nil when nothing is in flight) and REORDERS_OUT counts the sends not yet answered. While one is out the
-- row the render shows is the VIEW's rows in that order, so it does not snap native back to the stale pre-drag order,
-- and a drag back to the pre-drag order is still a change worth sending.

-- The VIEW's joker rows in the order the player has arranged (the pending order) when it is the same set, else as the VIEW has them.
local function view_joker_rows(view)
	local rows = view and view.jokers
	if not (rows and PENDING_ORDER and view == S.VIEW and #PENDING_ORDER == #rows) then return rows end
	local by_uid = {}
	for _, jk in ipairs(rows) do by_uid[jk.uid or false] = jk end
	local out = {}
	for i, u in ipairs(PENDING_ORDER) do
		local jk = by_uid[u]
		if not jk then return rows end -- a different set (a buy/sell landed): the server's order stands
		out[i] = jk
	end
	return out
end

-- A joker reorder is out (reorderJokers is a notify action whose reply has not landed): sellJoker names a slot INDEX, and
-- the server's order is whatever that reply cleanups on (a refusal keeps the old one), so the sell hook waits instead of
-- guessing an index against an order that may never exist.
function F.joker_reorder_out() return REORDERS_OUT > 0 end

-- The joker order the server holds, or will hold once the reorder that is out has landed (first in, first out), as uids by position. The
-- preview keys follow it: a request sent now is answered for this order, not for the row under a card that is still being dragged.
function F.joker_server_order()
	local out = {}
	for i, jk in ipairs(view_joker_rows(S.VIEW) or {}) do out[i] = jk.uid or false end
	return out
end


-- Active jokers shake (DNA, Trading Card, Invisible, Loyalty Card): vanilla's own juice_card_until loop (common_events.lua:1156) started
-- for every owned joker the SERVER view says is active (lib/active.lua), once per card (slatro_active_loop), and it ends by itself the
-- moment the view stops saying so (the eval reads S.VIEW, never native). Render only: nothing here decides anything.
local Active = ctx.load_lib("lib/active.lua")
-- the loop's eval reads the view PRESENTED at the last effect_animation (F.active_set_view: the opening deal, then each play / discard / round-end
-- stream's first effect_animation), never S.VIEW, which the reply takes in long before vanilla's counters move (a DNA loop ended a period early; a Loyalty loop
-- ended before its x4 hand showed). The start is ONE path, F.start_active_loop, called from the juice_until game call (the stream's effect animation for Loyalty /
-- Invisible, planned by lib/player.lua from the generated juice_card_until site) and from the opening deal below (DNA / Trading Card).
local ACTIVE_SHOWN
function F.active_set_view(view) ACTIVE_SHOWN = view end
if ctx.on_leave then ctx.on_leave(function() ACTIVE_SHOWN = nil end) end
function F.start_active_loop(c, view)
	if view ~= nil then ACTIVE_SHOWN = view end -- a start names the reply that arms it: the loop begins active
	if not (S.ONLINE and c and not c.REMOVED and not c.slatro_active_loop and c.slatro_uid ~= nil and rawget(_G, "juice_card_until")) then return false end
	c.slatro_active_loop = true
	ServerDriven.hit("jokers.active_juice")
	juice_card_until(c, function(card)
		local on = S.ONLINE and not card.REMOVED and card.slatro_uid ~= nil and Active.active(ACTIVE_SHOWN or S.VIEW, card.slatro_uid)
		if not on then card.slatro_active_loop = nil end
		return on and true or false
	end, true)
	return true
end
-- The opening deal's first_hand_drawn (DNA, Trading Card): the jokers the view arms whose loop starts in that context.
-- view: the view the deal landed (lib/render/deal.lua); S.VIEW only when no caller view is given.
--   CLASS: second copy of server truth drifts -- the deal decided "first hand drawn" from its own view, then this started the
--   loops from S.VIEW, which a later reply or push may already have replaced, so the start saw no armed joker and DNA never shook.
function F.render_active_jokers(view)
	view = view or S.VIEW
	if not (S.ONLINE and view and G and G.jokers and G.jokers.cards) then return 0 end
	F.active_set_view(view)
	local want = {}
	for _, uid in ipairs(Active.starts(view, nil, "first_hand_drawn")) do want[uid] = true end
	local started = 0
	for _, c in ipairs(G.jokers.cards) do
		if c.slatro_uid ~= nil and want[c.slatro_uid] and F.start_active_loop(c) then started = started + 1 end
	end
	return started
end

-- The joker row the player just arranged (a card released from a drag in G.jokers, lib/hooks/hand.lua's stop_drag
-- wrap calls this): when native's uid order differs from the order the VIEW holds, send reorderJokers with the full
-- order. Server-vs-server -- native is read only for what the player just arranged. Accepted: the reply is the new
-- view (positions already match). Refused: native's cards go back to the server's order and it says why.
function F.send_joker_order()
	if not (S.ONLINE and S.CONN and S.VIEW and S.VIEW.jokers and G.jokers and G.jokers.cards) then return end
	local native, server = {}, {}
	for i, c in ipairs(G.jokers.cards) do native[i] = c.slatro_uid or false end
	-- the last order SENT is what the server will hold once its replies land (FIFO), so that is what native is compared to
	for i, jk in ipairs(view_joker_rows(S.VIEW)) do server[i] = jk.uid or false end
	if F.order_verdict(native, server) ~= "send" then return end
	local quoted = {}
	for i, u in ipairs(native) do quoted[i] = '"' .. u .. '"' end
	-- A NOTIFY action (lib/action.lua): native has already reordered, so there is nothing to hold and no lock; the reply
	-- runs from the step, FIFO behind any earlier send. Accepted: the reply is the new view. Refused: the row goes back to
	-- the order the REPLY says the server holds -- unless a later reorder is still out, which is then the row's truth.
	PENDING_ORDER, REORDERS_OUT = native, REORDERS_OUT + 1
	F.action("reorderJokers", ',"order":[' .. table.concat(quoted, ",") .. "]", function(r)
		REORDERS_OUT = math.max(REORDERS_OUT - 1, 0)
		if REORDERS_OUT == 0 then PENDING_ORDER = nil end
		if r and r.accepted then
			F.logln("reorderJokers -> server holds the new joker order (" .. #native .. " jokers)")
			return
		end
		F.logln("reorderJokers REFUSED: " .. F.fail_log(r))
		F.popup("CAN'T REORDER: " .. string.upper(F.fail_text(r)), G.C.RED)
		if REORDERS_OUT > 0 then return end
		local held = {}
		local reply_rows = r and r.view and r.view.jokers
		for i, jk in ipairs((reply_rows and #reply_rows > 0 and reply_rows) or S.VIEW.jokers or {}) do held[i] = jk.uid or false end
		if G.jokers and G.jokers.cards and F.order_sort(G.jokers.cards, held, function(c) return c.slatro_uid end) and G.jokers.set_ranks then
			G.jokers:set_ranks()
		end
	end, { notify = true, label = "reorderJokers" })
end

-- THE HOLD (every card a server steps creates, either row): the cards the stream is about to make on their own effect_animation
-- (lib/hooks/scoring.lua: play, discard, round end; the consumable use effect animations below). The row fixes the screen skip these uids (and
-- every row after one: rows are positional) until the stream spawns them (F.spawn_created) or lets go (F.release_creates).
-- Holds are PER STREAM: a play's tail and a round end may both be holding at once, and each stream's release lets go of its own
-- uids only (F.release_creates(uids)); the clear (release_creates() with no list) lets go of every hold.
function F.wait_for_animation_creates(uids)
	for _, u in ipairs(uids or {}) do HELD_CREATES[u] = true end
end

-- True while any stream still holds a card back (the unconditional release at a blind change / adoption asks this).
function F.creates_held()
	return next(HELD_CREATES) ~= nil
end

-- The card `uid` is already on its native area (a joker by its live slatro_uid, a consumable by the stamp rows.lua build_consumable
-- leaves): the effect animation that finds it there makes nothing (no double spawn after a fix the screen drew it first).
local function created_rendered(uid)
	for _, area in ipairs({ G.jokers, G.consumeables }) do
		for _, c in ipairs((area and area.cards) or {}) do if c.slatro_uid == uid then return true, area == G.jokers end end
	end
	return false
end

-- The grant cue of a card a consumable creates (timpani, then the card, then the used card's juice) is effect animations.create's rows, played by the event
-- player's create effect animation at vanilla's `after 0.4` (lib/effect_animations/create.lua, lib/player.lua BASIC ANIMATION.materialize): nothing here sounds it. Whether the
-- card ENTERS with a start_materialize is not decided here: the create op (lib/player.lua create_card) reads it from the creating site's rows
-- (effect animations.create animation steps) and passes `nofx` when the site has none.

-- Make the held card `uid` now, from the server's row for it in VIEW (key/edition): a consumable from VIEW.consumables, a
-- joker from VIEW.jokers (the row decides the area, never the stream's key, never native). Only while it is still held: a
-- fix the screen that already made it (the hold was released) is never doubled. No VIEW row, or a spawn that failed: the uid STAYS
-- held (false) and the release fix the screen renders it from the server's row; every failure is logged.
function F.spawn_created(uid, key, nofx, from)
	if not HELD_CREATES[uid] then return false end
	local rows = F.render.rows
	if not (G and G.P_CENTERS and rows and rows.spawn) then return false end
	-- a fix the screen already drew it: never a second one (the effect animation's own rows still play: the timpani and the juice are not the spawn's)
	local drawn = created_rendered(uid)
	if drawn then HELD_CREATES[uid] = nil; return false end
	local row, joker
	for _, it in ipairs((S.VIEW and S.VIEW.consumables) or {}) do if it.uid == uid then row = it end end
	if not row then
		for _, jk in ipairs((S.VIEW and S.VIEW.jokers) and view_joker_rows(S.VIEW) or {}) do if jk.uid == uid then row, joker = jk, true end end
	end
	if not (row and row.key and G.P_CENTERS[row.key]) then
		F.logln("held create " .. tostring(uid) .. " (" .. tostring(key) .. "): no server row to spawn; left to the release fix the screen")
		return false
	end
	if joker and not (G.jokers and G.jokers.cards) then return false end
	if not joker and not (G.consumeables and G.consumeables.cards) then return false end
	-- the rows renderer's own builder (constructor only, no create_card / add_to_deck); the effect animation's own create stamps the edition un-silenced
	local pok, made = pcall(rows.spawn, joker and "jokers" or "consumables",
		joker and view_joker_rows(S.VIEW) or S.VIEW.consumables, uid, true, nofx, from)
	if not (pok and made) then
		F.logln("held create " .. tostring(uid) .. " spawn FAILED: " .. tostring(pok and "no card" or made) .. "; left to the release fix the screen")
		return false
	end
	ServerDriven.hit(joker and "jokers.grant" or "consumables.grant")
	HELD_CREATES[uid] = nil
	return true
end

-- Let go of the holds of the caller's `uids` (nil = every hold) and render whatever the stream did not make, from the server's
-- rows (both areas). Always fixes the screen: the positional spawn stopped at a held row, so rows after an already-spawned one may
-- still be waiting. Another stream's still-held uids stay held (and unrendered) through it.
-- GATED ON THE PLAYER'S HOLD like apply_view: a stream's release is normally queued BEHIND the player's
-- drain, but another stream still voicing (or a release from an earlier action) must not swap rows under it. The holds are let go of
-- now; the render is the drain's apply_view's (the rows renderer's claim runs once the last stream has played). The unconditional clear
-- (uids == nil: a blind change, leave, resume) always fixes the screen.
function F.release_creates(uids)
	if uids == nil then
		HELD_CREATES = {}
	else
		for _, u in ipairs(uids) do HELD_CREATES[u] = nil end
		if F.player ~= nil and F.player.active() then
			-- the drain applies the view once (apply_view), which renders the rows then
			F.logln("release_creates: the event player is voicing a stream; the rows render at its drain")
			return
		end
	end
	-- the rows renderer deferred a held CREATE (it waits while F.creates_held()); the holds are let go of now, so it runs once
	-- here, called direct: the view was taken in already, so no apply_view is coming for it.
	if S.VIEW and S.ONLINE then pcall(F.render.rows.apply, S.VIEW) end
end

-- Tag-pack open (live callers in lib/hooks/run.lua: the tag-pack fix the screen and the run-start pack-first path): the server
-- ALREADY opened the pack, so the booster card made here only triggers native's use_card; lib/render/packs.lua's use_card add-on builds the
-- screen from the view (no PACK_FILL_FROM_SERVER, no native roll, no pack-hand staging: those legacy halves are deleted).
local TAG_PACK_KIND = { ARCANA = "arcana", CELESTIAL = "celestial", SPECTRAL = "spectral", BUFFOON = "buffoon", STANDARD = "standard" }
local TAG_PACK_SIZE = { NORMAL = "normal", JUMBO = "jumbo", MEGA = "mega", GIGA = "mega" }
function F.tag_pack_center(kind, size)
	local k, s = TAG_PACK_KIND[kind or ""], TAG_PACK_SIZE[size or ""]
	if not (k and s) then return nil end
	local key = "p_" .. k .. "_" .. s .. "_1"
	return (G.P_CENTERS and G.P_CENTERS[key]) and key or nil
end
-- A pack the server opened on the select screen opens behind the pop of the tag the server spent for it, when one is still in the row
-- (F.pop_spent_tag, lib/hooks/tags.lua: the tag style, the opening in the pop's func as tag.lua:206-275 does); with none, it just opens.
--   CLASS: a second open path per pack tag (vanilla's own tag body let through for the tag whose KIND matches the pack) -> one opening,
--   behind whichever pop the server's steps left; the mod never asks which tag opens which pack.
-- Has the pack screen already opened the pack this view carries (it may have closed it since: a skip's reply is in flight and the view is
-- stale)? The server's pack identity (key + item uids), asked of the screen module; never native's G.booster_pack.
--   CLASS: a pack opened because "the view has one and native shows none" (a level on native state) instead of because the server opened a
--   NEW one: a skip pressed right behind a pick closed the screen, and this watcher opened the stale view's pack again.
local function pack_opened_already(view)
	local P = F.render and F.render.packs
	return P ~= nil and P.opened_already ~= nil and P.opened_already(view) == true
end
function F.open_tag_pack_now()
	if not (S.VIEW and S.VIEW.openPack and G.play and Card and G.P_CARDS and G.FUNCS) then return false end
	if pack_opened_already(S.VIEW) then return false end
	if opening_pack == S.VIEW.openPack then return true end
	local key = F.tag_pack_center(S.VIEW.openPack.kind, S.VIEW.openPack.size)
	if not key then return false end
	local function open_card()
		opening_pack = nil
		return (pcall(function()
			local card = Card(G.play.T.x + G.play.T.w / 2 - G.CARD_W * 1.27 / 2,
				G.play.T.y + G.play.T.h / 2 - G.CARD_H * 1.27 / 2, G.CARD_W * 1.27, G.CARD_H * 1.27,
				G.P_CARDS.empty, G.P_CENTERS[key],
				F.card_params({ bypass_discovery_center = true, bypass_discovery_ui = true }))
			card.from_tag = true
			G.FUNCS.use_card({ config = { ref_table = card } })
			start_materialize_effect(card)
		end))
	end
	local pack = S.VIEW.openPack
	if F.pop_spent_tag and F.pop_spent_tag(open_card) then opening_pack = pack
	elseif not open_card() then return false end
	ServerDriven.hit("pack.tag_open")
	return true
end
-- the watch: opens the server's tag pack once native sits at the plain select screen; clears itself on any error or when the pack is gone
ServerDriven.register("pack.tag_open", { kind = "generator", target = "blind-select free booster (pack tags)",
	desc = "Charm/Meteor/Ethereal/Standard/Buffoon open their pack ON the blind-select screen" })
function F.fix_screen_tag_pack()
	if S.TAG_PACK_WATCH then return end
	if not (S.ONLINE and S.VIEW and S.VIEW.openPack and S.VIEW.phase == "BLIND_SELECT") then return end
	if not (G.E_MANAGER and Event) then return end
	S.TAG_PACK_WATCH = true
	local fails, retry_at = 0, 0
	local function now() return (G.TIMERS and G.TIMERS.REAL) or os.clock() end
	local function close() S.TAG_PACK_WATCH = false; return true end
	G.E_MANAGER:add_event(Event({ trigger = "after", delay = 0.2, blocking = false, func = function()
		local ran, done = pcall(function()
			if not (S.ONLINE and S.VIEW and S.VIEW.openPack and S.VIEW.phase == "BLIND_SELECT") then return close() end
			if retry_at > now() then return false end
			if pack_opened_already(S.VIEW) then return false end -- the screen already had this pack: the view is waiting for its reply
			if G.STATES and G.STATE == G.STATES.BLIND_SELECT and not G.booster_pack then
				local pok, opened = pcall(F.open_tag_pack_now)
				if pok and opened then fails = 0
				else
					fails = fails + 1; retry_at = now() + 0.5
					if fails >= 20 then return close() end
				end
			end
			return false
		end)
		if not ran then return close() end
		return done
	end }))
end

-- The phantom row (BMP's MP.shared area): one eternal, sell-less joker card per VIEW.phantoms row, under the consumable
-- row, never part of G.jokers (no slot, never scored, never sold). Add on appear, dissolve on disappear, juice when the
-- row's pulses rise. Idempotent per view; every native call is pcall'd (a missing piece leaves that phantom undrawn,
-- the next view retries).
local function phantom_area()
	if not (rawget(_G, "CardArea") and G.consumeables and G.consumeables.T) then return nil end
	local t = G.consumeables.T
	if not PHANTOM_AREA then
		local ok, area = pcall(CardArea, t.x + t.w / 2, t.y + t.h + 0.4, t.w / 2, t.h,
			{ card_limit = 0, type = "joker", highlight_limit = 0, fixed_limit = true })
		if not (ok and area) then return nil end
		-- A display-only area: a click must never reach vanilla's highlight machinery. The area is type "joker" with a highlight
		-- limit of 0, so vanilla's CardArea:add_to_highlighted (cardarea.lua:141-144) finds `#highlighted >= limit` on the first
		-- click and calls remove_from_highlighted(nil), which indexes nil (cardarea.lua:195): the click crashed the game. The area
		-- itself says "nothing here can be highlighted" (the instance replaces the class method; Card:click asks it first, card.lua:4611).
		area.can_highlight = function() return false end
		PHANTOM_AREA = area
	end
	pcall(function() -- follow the consumable row if the layout moved it
		PHANTOM_AREA:hard_set_T(t.x + t.w / 2, t.y + t.h + 0.4) -- vanilla's own placer (cardarea.lua:595: T, VT, parallax, the cards re-aligned)
	end)
	return PHANTOM_AREA
end

local function phantom_badge(card)
	if not (UIBox and G.UIT and G.C) then return end
	card.children.slatro_phantom_badge = UIBox{
		definition = { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {
			{ n = G.UIT.R, config = { align = "cm", r = 0.1, padding = 0.04, colour = G.C.PURPLE }, nodes = {
				{ n = G.UIT.T, config = { text = "PHANTOM", scale = 0.28, colour = G.C.WHITE, shadow = true } } } } } },
		config = { align = "bm", offset = { x = 0, y = 0.12 }, major = card, parent = card },
	}
end

function F.render_phantoms(view)
	if not (S.ONLINE and view) then return end
	-- A native run restart inside a match (a rematch) deletes every stage object, our area and cards with it, with no
	-- on_leave: forget the dead area and what was drawn in it so the list is drawn afresh.
	if PHANTOM_AREA and PHANTOM_AREA.REMOVED then PHANTOM_SHOWN, PHANTOM_CARDS, PHANTOM_AREA = {}, {}, nil end
	local animation_steps = phantom_changes(PHANTOM_SHOWN, view.phantoms)
	for _, uid in ipairs(animation_steps.remove) do
		local c = PHANTOM_CARDS[uid]
		pcall(function()
			-- no area:remove_card of our own: Card:start_dissolve queues the card's own `remove`, and vanilla's Card:remove runs
			-- `self.area:remove_card(self)` (pinned card.lua:5137), the same line every vanilla dissolve of a row card ends on
			if c then c:start_dissolve({ G.C.RED }, nil, 1.6) end
		end)
		PHANTOM_SHOWN[uid], PHANTOM_CARDS[uid] = nil, nil
	end
	if #animation_steps.add > 0 then
		local area = phantom_area()
		if area and rawget(_G, "Card") then
			for _, r in ipairs(animation_steps.add) do
				local key = messages.native_key(r.key)
				if G.P_CENTERS and G.P_CENTERS[key] then
					-- BMP's spoof (action_handlers.lua:639-645): with an overlay up, set_ability does not mark used_jokers
					local menu = G.OVERLAY_MENU
					G.OVERLAY_MENU = G.OVERLAY_MENU or true
					local ok, nc = pcall(Card, area.T.x + area.T.w / 2, area.T.y, G.CARD_W, G.CARD_H, G.P_CARDS.empty,
							G.P_CENTERS[key], { bypass_discovery_center = true, bypass_discovery_ui = true }) -- constructor only: no create_card (it rolls an edition and polls pools)
					G.OVERLAY_MENU = menu
					if ok and nc then
						pcall(function()
							nc.ability.eternal = true       -- BMP: the phantom is eternal (and sells for nothing)
							nc.sell_cost = 0
							if nc.states and nc.states.drag then nc.states.drag.can = false end
							area:emplace(nc)
							start_materialize_effect(nc)
							phantom_badge(nc)
						end)
						PHANTOM_SHOWN[r.uid], PHANTOM_CARDS[r.uid] = tonumber(r.pulses) or 0, nc
						ServerDriven.hit("phantoms.row")
					end
				end
			end
		end
	end
	local by_uid = {}
	for _, r in ipairs(type(view.phantoms) == "table" and view.phantoms or {}) do if r.uid ~= nil then by_uid[r.uid] = r end end
	for _, uid in ipairs(animation_steps.juice) do
		local c = PHANTOM_CARDS[uid]
		if c then pcall(function() c:juice_up(0.6, 0.6) end) end
		PHANTOM_SHOWN[uid] = tonumber(by_uid[uid].pulses) or PHANTOM_SHOWN[uid]
	end
end

-- Drive native's poker-hand LEVELS from the server (full-state L6b): every row of VIEW.handLevelRows
-- ({hand, display, level, chips, mult}) is written into G.GAME.hands[row.display] -- level, chips and mult are the
-- SERVER's numbers, nothing is recomputed from a local table or a formula. Native's level-1 bases (s_chips / s_mult) and
-- per-level steps (l_chips / l_mult) are left alone: no level-up the player sees is computed from them while a server run is
-- live, because the game's level function is HANDED the server's after-numbers (BB.level_value: the animation steps' own call in
-- serverlatro.lua F.upgrade_hand, or the joker walk's queue in lib/calc.lua) and an unannounced level-up keeps the shown
-- value, counted and logged as a DIVERGENCE (lib/calc.lua M.walk_level_value). Fixes the poker-hands page AND native's pre-play
-- chipsxmult preview after server-side levels native never saw (Blue Seal, Space Joker, Burnt, Orbital tag, The Arm's delevel;
-- a planet's per-level values come from the server's one global hand table, pinned by HandTableAuditTest, not from a ruleset).
-- Idempotent: each field is written on a diff only.
function F.render_hand_levels(view)
	pcall(function()
		view = view or S.VIEW
		if not (S.ONLINE and view and view.handLevelRows and G and G.GAME and G.GAME.hands) then return end
		ServerDriven.hit("hand.levels")
		for _, row in ipairs(view.handLevelRows) do
			local h = G.GAME.hands[row.display]
			-- a hand whose level-down effect animation is parked behind our own Asteroid launch (hooks/shop.lua HOLD): that effect_animation writes the level
			if h and type(row.level) == "number" and type(row.chips) == "number" and type(row.mult) == "number"
				and not (F.held_level_hand(row)) then
				if h.level ~= row.level then h.level = row.level end
				if h.chips ~= row.chips then h.chips = row.chips end
				if h.mult ~= row.mult then h.mult = row.mult end
			end
		end
	end)
end


-- L6c fill from server actions.pack: the open pack and the held consumables follow the server. Skip <- actions.canSkipPack (and
-- every pick button <- actions.canPick AND its item's `pickable`), a held consumable's Use <- its `usable`. All three
-- are func-driven (can_skip_booster :2124-2133, can_select_card :2108-2117, can_use_consumeable :2098-2106 of
-- button_callbacks.lua), so each is gated at its header (lovely/packs.toml: the old Lua wraps are gone) and the ONE shared
-- add-on below runs native first, then a server "no" greys the result with native's own two assignments;
-- there is nothing to write from apply_view because the callbacks re-run every frame against the cached view.
-- Disable-only: a server "yes" leaves native's own check (slot room, selection counts) in charge. What native's check reads is fed from
-- the server (sync.lua consumables.last_tarot writes G.GAME.last_tarot_planet), so no card needs a yes of its own here.
function M.install() --@wrap
	ServerDriven.register("actions.pack", { kind = "write_server_value", target = "FUNCS.can_skip_booster / can_select_card / can_use_consumeable",
		desc = "pack Skip / pick buttons and held-consumable Use grey from canSkipPack/canPick/pickable/usable",
		install = needs_patch("packs.can_skip_booster", "packs.can_select_card", "packs.can_use_consumeable") })
	do
		-- The can_* add-ons answer while online only (the gate). The old wraps' inputs F.actions_now / F.row_flag_now read nil offline,
		-- but pack_pick_refused below also read S.VIEW.openPack.items without checking ONLINE, so an old wrap could grey a pack card
		-- while offline with a stale VIEW still held. That is intentionally dropped: offline, native is the truth. Each runs native FIRST (native_run, never the gate again) and always answers (nil: the callback returns nothing),
		-- so the native body that follows the gate never runs twice.
		local function wrap(name, refused)
			BB.round_add_on(name, function(native_run, e)
				native_run(e)
				local ok, no = pcall(refused, e) -- a fill from server must never throw inside a per-frame native callback
				if ok and no then F.button_grey(e); ServerDriven.hit("actions.pack"); return nil end
				return nil
			end)
		end
		wrap("can_skip_booster", function() local a = F.actions_now(); return a and a.canSkipPack == false end)
		-- A pack item's pick button: Buffoon / Standard items use can_select_card, Arcana / Celestial / Spectral items
		-- are consumables whose button is can_use_consumeable (UI_definitions.lua:258-272, :360-364), so both wraps ask
		-- this. True when the server refuses the pick (canPick false, or the item's pickable false).
		local function pack_pick_refused(c)
			if not (c and G.pack_cards and c.area == G.pack_cards and c.slatro_pack_slot ~= nil) then return false end
			local a = F.actions_now()
			if a and a.canPick == false then return true end
			for _, it in ipairs(S.VIEW and S.VIEW.openPack and S.VIEW.openPack.items or {}) do
				if it.slot == c.slatro_pack_slot then return it.pickable == false end
			end
			return false
		end
		wrap("can_select_card", function(e) return pack_pick_refused(e and e.config and e.config.ref_table) end)
		-- The 0-based row index of a HELD consumable (nil when the card is not held).
		local function held_index(c)
			if not (c and G.consumeables and c.area == G.consumeables and G.consumeables.cards) then return nil end
			-- the row is found by the card's uid (the server index the use sends), positional only for a card the rows do not name
			local rows = S.VIEW and S.VIEW.consumables
			if c.slatro_uid ~= nil and rows then
				for j, r in ipairs(rows) do
					if r.uid == c.slatro_uid then return j - 1 end
				end
			end
			for i, cc in ipairs(G.consumeables.cards) do
				if cc == c then return i - 1 end
			end
			return nil
		end
		-- The `usable` flag of a HELD consumable's row (nil when the card is not held or the flag is not on the messages).
		local function held_usable(c)
			local i = held_index(c)
			if i == nil then return nil end
			return F.row_flag_now("consumables", i, "usable")
		end
		-- a held row vanilla keeps live and refuses at the press (pressRefusal: Ankh on a full joker row, Card:check_use)
		local function held_press_refused(c)
			local i = held_index(c)
			if i == nil or not (S.ONLINE and S.VIEW and S.VIEW.consumables) then return false end
			local row = S.VIEW.consumables[i + 1]
			return type(row) == "table" and row.pressRefusal ~= nil
		end
		-- The player's pending selection against the row's server bounds: a card that takes hand cards is greyed until the count fits
		-- (G.hand.highlighted is the player's own pick, not server truth; the bounds are the server's minTargets / maxTargets).
		local function selection_unfit(c)
			local i = held_index(c)
			local row = i ~= nil and S.ONLINE and S.VIEW and S.VIEW.consumables and S.VIEW.consumables[i + 1] or nil
			if type(row) ~= "table" then return false end
			local n = #((G.hand and G.hand.highlighted) or {})
			return not messages.selection_fits(row, n)
		end
		wrap("can_use_consumeable", function(e)
			local c = e and e.config and e.config.ref_table
			if pack_pick_refused(c) then return true end
			if held_press_refused(c) then return false end
			return held_usable(c) == false or selection_unfit(c)
		end)
	end

	-- THE USE STREAM. A consumable's reply carries `steps`: the consumable's own effect entries (Origin CONSUMABLE: level,
	-- mutate, destroy, create, dollars, nope) and then the joker reactions to it. The event player animation step lists it (pure) from the reply's own
	-- view and the view the use was sent against, and it is emitted from inside native's use_consumeable call, i.e. AFTER native's flight
	-- of the card into G.play. No native effect runs while the player voices the stream (the card's own dissolve stays native's).
	-- One money author: the stream's DOLLARS effect animations and its cleanup to the reply's money; the queued money render is dropped.
	-- No presentation table (or no steps / no baseline): FALLBACK = today's path, level rows from pre_view vs view handLevelRows (a Planet / Black Hole), else one generic effect animation, and
	-- the reply's view with the queued money render. Said once in the log.
	-- A re-auth releases every hold (the player dropped its tagged events and snapped the view): no card stays held back from a row.
	local function on_auth_change()
		pcall(F.release_creates)
	end
	if ctx.on_reauth then ctx.on_reauth(on_auth_change) end
	local use_fallback_logged = false
	local function use_fallback_note(why)
		if use_fallback_logged then return end
		use_fallback_logged = true
		F.logln("consumable use: the event player is not voicing it (" .. tostring(why) .. "); native display + the view's render own it")
	end

	-- BMP's Asteroid count effect animations (effect animations.asteroid) from the server's ASTEROIDS entry. The planner has no row for it (the generated table
	-- says primitive NONE, reason ASTEROIDS); each such none op becomes a text op that carries the effect animation's game call rows, which the player
	-- plays like any other row set. amount > 0 = a use (the readout counts up, anchored on the used card: anchor_levels_on_used stamps
	-- it), amount < 0 = the launch at the first draw of a PvP blind. Every number is the entry's; `entries` indexes by op.entry.
	function F.asteroid_ops(ops, entries)
		local out = {}
		-- The receiving side: a level LOST to another player's consumable (a CONSUMABLE LEVELUP of a negative amount, on a push) is
		-- the sender's broadcast, which BMP queues after the sender's whole count-down (game_state.lua:38-46). One wait before the
		-- first of them, sized by how many arrived; the level-ups themselves stay the ordinary cadence.
		--   CLASS: two screens' effect animations of one cause started together; the cause's order is the sender's screen first, then the receiver's.
		local lost = 0
		for _, op in ipairs(ops or {}) do
			local le = op.p == "level" and type(entries) == "table" and entries[op.entry] or nil
			if le and le.kind == "LEVELUP" and le.origin == "CONSUMABLE" and (tonumber(le.amount) or 0) < 0 then lost = lost + 1 end
		end
		if lost > 0 then out[#out + 1] = ASTEROID_FLOW.lead_op(lost, Present.fill) end
		for _, op in ipairs(ops or {}) do
			local e = op.p == "none" and op.reason == "ASTEROIDS" and type(entries) == "table" and entries[op.entry] or nil
			local amount = e and tonumber(e.amount) or 0
			if amount == 0 then
				out[#out + 1] = op
			elseif amount < 0 then
				out[#out + 1] = { p = "text", asteroid = "launch", entry = op.entry, rows = ASTEROID_FLOW.from_op({ launch = -amount }, Present.fill) }
			else
				local to = tonumber(e.toLevel) or amount
				local anchor = {}
				out[#out + 1] = { p = "text", asteroid = "use", anchor = anchor, entry = op.entry,
					rows = ASTEROID_FLOW.from_op({ from = to - amount, to = to, anchor = anchor }, Present.fill) }
			end
		end
		return out
	end

	-- Animation steps one use reply into { ops, uids }, or nil + the reason. Pure apart from F.player.
	function F.build_consumable_use_animation(server_steps, view, pre_view, events)
		local pl = F.player
		if not (pl and pl.animation_steps and pl.emit and pl.has_present and pl.has_present()) then return nil, "no presentation table" end
		if type(server_steps) ~= "table" or #server_steps == 0 then return nil, "empty replay" end
		if type(pre_view) ~= "table" or tonumber(pre_view.money) == nil then return nil, "no baseline money" end
		local entries, uids = {}, {}
		-- ALL-HANDS RUN: several CONSUMABLE level-ups of one source with one delta (Black Hole: every hand) are ONE display, like
		-- native's "All Hands" effect animation; the group is found by shape, never by card name. A single level-up (a Planet) is untouched.
		local group_of, group_n = {}, {}
		for i, e in ipairs(server_steps) do
			if e.kind == "LEVELUP" and e.origin == "CONSUMABLE" then
				local gk = tostring(e.source or e.sourceUid) .. "|" .. tostring(e.amount)
				group_of[i] = gk
				group_n[gk] = (group_n[gk] or 0) + 1
			end
		end
		for i, e in ipairs(server_steps) do
			entries[i] = e
			if (e.kind == "CREATE" or e.kind == "COPY") and e.targetUid ~= nil and e.targetKey ~= nil then uids[#uids + 1] = e.targetUid end
		end
		-- the used consumable's own dissolve is native's (use_card's start_dissolve): its DESTROYED(USED) event animation step lists nothing
		local evs = {}
		for _, ev in ipairs(type(events) == "table" and events or {}) do
			if not (ev.kind == "DESTROYED" and ev.cause == "USED") then evs[#evs + 1] = ev end
		end
		local ops = F.asteroid_ops(((pl.animation_steps_carried or pl.animation_steps)({ kind = "consumable", entries = entries, events = evs }, view, pre_view)), entries)
		local out, seen = {}, {}
		for _, op in ipairs(ops) do
			local gk = op.p == "level" and op.entry ~= nil and group_of[op.entry] or nil
			if gk ~= nil and group_n[gk] > 1 then
				if not seen[gk] then
					seen[gk] = true
					op.hand, op.name, op.from, op.to, op.from_chips, op.from_mult, op.chips, op.mult = "All Hands", "All Hands", "", "", nil, nil, nil, nil
					out[#out + 1] = op
				end
			else
				out[#out + 1] = op
			end
		end
		return { ops = out, uids = uids }
	end

	-- Emit the planned stream (entry point 3, from inside native's use_consumeable). The cards it creates are held back from the row
	-- fixes the screen until their effect animation (F.wait_for_animation_creates, taken at the reply by the caller); the release, the hand render and the
	-- unhighlight are queued behind the player's drain.
	local function emit_use_stream(stream, playing)
		-- no hand-off frame: vanilla's use body queues its events straight ahead of the tail (button_callbacks.lua:2258), nothing sits between
		local n = F.player.emit(stream.ops, { no_handoff = true })
		local function tail()
			if #stream.uids > 0 then F.release_creates(stream.uids) end
			if playing then pcall(F.render_hand) end
			-- no unhighlight_all here: vanilla unhighlights only inside the conversion Tarots and the seal Spectrals (card.lua:1150, :1190; the stream's own game call) and a destroyed card leaves
			-- G.hand.highlighted through CardArea:remove_card (cardarea.lua:102); a tail call raised a Hanged Man's survivors 0.4 s before the card was removed
		end
		if G.E_MANAGER and Event then
			-- NOT tagged "player" (a re-auth drops those and the holds would stick) and no_delete: the release always runs.
			-- Not blocking: a blocking event costs the queue a pass, and vanilla has no event here (the exit's tail follows the stream's last effect_animation)
			F.bb_event(Event({ trigger = "immediate", blocking = false, no_delete = true, slatro_tag = "use_tail", func = function() tail(); return true end }))
		else
			tail()
		end
		return n
	end

	-- A Planet's level-up juices the used card at each effect_animation (common_events.lua:471-483), but a consumable entry carries no
	-- sourceUid and the used card may have no server uid (a natively dealt card), so the player's level effect animations had no anchor and never
	-- juiced. Stamp such a card with a use-local uid (an existing server uid is kept) and anchor the stream's level ops
	-- on it. The stamp stays: the player resolves the anchor when its (later) effect animation runs, and the card only lives on in G.play, where
	-- native dissolves it; no row screen fixer matches against it.
	local use_anchor_n = 0
	local function anchor_levels_on_used(ops, used)
		for _, op in ipairs(ops or {}) do
			if (op.p == "level" or op.asteroid == "use") and (op.anchor == nil or (op.anchor.uid == nil and op.anchor.slot == nil)) then
				if used.slatro_uid == nil then
					use_anchor_n = use_anchor_n + 1
					used.slatro_uid = "use-anchor-" .. use_anchor_n
				end
				if F.player and F.player.pin_use_card then F.player.pin_use_card(used.slatro_uid, used) end
				if op.asteroid then
					op.anchor.uid = used.slatro_uid -- IN PLACE: the built rows hold this very table as their juice_up card
				else
					op.anchor = { uid = used.slatro_uid }
				end
			end
		end
	end

	-- A use the server answered with no step has no stream: the FALLBACK plays the generic use effect animation and then the use's closing hold
	-- (effect animations.use with `hold`: the `after 0.4` event row, then vanilla's delay(0.6)) through the row player (lib/basic_animations.lua
	-- play_queued: the one event-row handler, the anchor is the used card itself). ONE style for every such use, never a list of which
	-- consumables: vanilla closes each use that can do nothing on that same delay (a create with full slots card.lua:1413, a money use
	-- that moved $0 :1384 / :1393). This module interprets no row: with no player loaded the rows go to F.game_call, the bootstrap's one
	-- adapter per row (serverlatro.lua def_game_call; the event row's adapter is F.game_call.event).
	local function play_use_fallback(used)
		local P = F.player
		if P and P.play_queued then return P.play_queued(USE_FLOW.build(nil, { anchor = { native = used }, hold = true }, Present.fill)) end
		for _, row in ipairs(USE_FLOW.build(nil, { anchor = used, hold = true }, Present.fill)) do
			local fn = F.game_call[row.game_call]
			if fn then fn(row) end
		end
	end

	-- The FALLBACK's level rows (no stream): the hands whose level rose between the baseline view and the reply's, as the SAME planned
	-- {p="level"} ops a stream carries (effect animations.level rows; Black Hole's all-hands run groups in the planner like a stream's). Server-vs-server
	-- (pre_view vs view): native is never asked what the card levels and native's level-up and use effect suite are never called. Nil when
	-- there is no baseline, no view, no presentation table or no level rose; the caller then plays the generic effect animation and apply_view lands
	-- the levels.
	local function fallback_level_ops(pre_view, view)
		if type(pre_view) ~= "table" or type(view) ~= "table" then return nil end
		local before = {}
		for _, r in ipairs(pre_view.handLevelRows or {}) do before[r.hand] = tonumber(r.level) end
		local server_steps = {}
		for _, r in ipairs(view.handLevelRows or {}) do
			local from, to = before[r.hand], tonumber(r.level)
			if from ~= nil and to ~= nil and to > from then
				server_steps[#server_steps + 1] = { kind = "LEVELUP", origin = "CONSUMABLE", targetKey = r.hand, amount = to - from, toLevel = to }
			end
		end
		if #server_steps == 0 then return nil end
		local okp, stream = pcall(F.build_consumable_use_animation, server_steps, view, pre_view, nil)
		if not (okp and stream) then return nil end
		local ops = {}
		for _, op in ipairs(stream.ops) do if op.p == "level" then ops[#ops + 1] = op end end
		return #ops > 0 and ops or nil
	end

	-- RENDERER-OWNED USE (lib/render/renderer.lua press_use): the server already used the consumable, the renderer has moved the card into
	-- G.play, and this voices the outcome from the reply WITHOUT native's use_card / use_consumeable body (the same stream / fallback
	-- body, run directly; the native use_with_server_outcome wrapper is deleted). SAFE TO CALL SYNCHRONOUSLY (from the press continuation,
	-- outside any queued event): it only animation step lists and queues (the stream, its drain and the use tail), reads no event-time state, and a
	-- caller that queues a blocking exit-lock AFTER it keeps every effect_animation ahead of that lock (a blocking event never waits on events
	-- queued behind it). `r` is the accepted reply, `before` the view the use was sent against.
	function F.render_use(card, r, before)
		local stream, why = F.build_consumable_use_animation(r.replay, r.view, before, r.events)
		if stream then
			if #stream.uids > 0 then F.wait_for_animation_creates(stream.uids) end
			if F.player and F.player.pin_used then F.player.pin_used(card) end
			anchor_levels_on_used(stream.ops, card)
			return emit_use_stream(stream, false) -- the renderer's own hand sync follows the stream (no F.render_hand here)
		end
		use_fallback_note(why)
		local lops = fallback_level_ops(before, r.view)
		if lops then
			anchor_levels_on_used(lops, card)
			pcall(F.player.emit, lops, { no_apply = true })
		else
			play_use_fallback(card)
		end
		return 0
	end

	ServerDriven.register("phantoms.row", { kind = "write_server_value", target = "CardArea (phantom row)",
		desc = "the Nemesis's phantom jokers rendered from VIEW.phantoms (add, dissolve, juice), outside G.jokers" })
	ServerDriven.register("jokers.active_juice", { kind = "write_server_value", target = "juice_card_until",
		desc = "an active DNA / Trading Card / Invisible / Loyalty Card keeps shaking, decided from the server view (lib/active.lua)" })
end --@wrap

M.test_exports = { --@wrap
	render_hand_levels = F.render_hand_levels,
	phantom_changes = phantom_changes,
} --@wrap

return M --@wrap
end --@wrap
