-- The hand of cards: keeping the hand in step with the server, drag and sort, discard handling, and the deck view.
-- Set up once at frame 200 by the bootstrap.
--
-- Technical notes:
-- Owns: the hand model (hand_restamp, order animation steps and sort), the hand row fingerprints, the drag and sort add-ons (enabled by
-- lovely/hand.toml), the leftover discard add-on, and the deck-view override. The renderer deals and discards from the server's view,
-- so no draw queue exists. M.install registers the add-ons at frame 200 (called from install_hooks); nothing touches G while the file loads.
-- Written as a function that receives (S, F, ctx) and returns its table; see lib/transport.lua.

return function(S, F, ctx) --@wrap
local log, ServerDriven, messages = ctx.log, ctx.ServerDriven, ctx.messages --@wrap
local card_key, edition_table = messages.card_key, messages.edition_table --@wrap
local M = {} --@wrap

-- In-flight play/discard uids are dropped on leave (the specs' bare ctx has no on_leave).
-- reorderHand (a drag) is a NOTIFY action: the row already stands in the order sent while the reply is out. PENDING_ORDER is the last
-- uid order SENT (nil when nothing is in flight), REORDERS_OUT counts the sends not yet answered; until the reply that order is the one
-- the server will hold (FIFO), so the row and the play / discard indices follow it.
local PENDING_ORDER, REORDERS_OUT = nil, 0
-- ROW_SEEN: each row's uid order as F.row_order_check last saw it (see F.row_rearranged).
local ROW_SEEN = { hand = { n = 0 }, jokers = { n = 0 } }
if ctx.on_leave then ctx.on_leave(function()
	S.INFLIGHT_UIDS = {}; PENDING_ORDER, REORDERS_OUT = nil, 0
	ROW_SEEN.hand, ROW_SEEN.jokers = { n = 0 }, { n = 0 }
end) end


-- card_key/edition_table/pack_center_key are aliased to messages.* at the top (pure, spec-tested).

-- Is this card currently one of the native hand's cards? (A pool card still in the draw pile is not: facing and
-- highlight only mean something once the card is in the hand.)
local function in_native_hand(card)
	if not (G.hand and G.hand.cards) then return false end
	for _, c in ipairs(G.hand.cards) do if c == card then return true end end
	return false
end

-- Native may also change a card's debuff behind our stamp (set_base re-runs the blind's debuff verdict, a blind change
-- re-runs it on every card), and a forced card that arrived by draw was stamped while still in the pile and so was
-- never highlighted. Both are READS used only to decide what to fix the screen after the reply, never to decide what the server holds.
local function forced_unlit(c, sc)
	if not (sc.forcedSelected == true and in_native_hand(c)) then return false end
	for _, h in ipairs(G.hand.highlighted or {}) do if h == c then return false end end
	return true
end

-- Drive a Balatro card to a server card's FULL identity: rank/suit (set_base), enhancement (native center, c_base
-- when plain), seal, edition, debuffed, forced-select, and tag the server uid + the stamped
-- row (so the renderer sync can detect a mid-blind mutation and avoid needless re-stamps). Only the fields that differ
-- from the card's previous stamp are re-applied (a never-stamped card gets every field), so a change in one field
-- never re-juices the others. A FACE-DOWN row carries no identity: the card keeps whatever pool identity it was
-- taken with (never read for rendering, never invented) and only its debuffed / forced state are driven. Facing is never written here: the deciders
-- that could turn a card the other way are switched off at their source (lovely/round.toml's flipped_cards roll, the renderer's stay_flipped add-on
-- answering Blind:stay_flipped from the server row), so the deal's draw_card and the flip effect animations are the only writers of a card's facing.
-- While the RENDERER owns the round (lib/render/renderer.lua) a card in the native hand is never restamped in place (no set_base /
-- set_ability / set_seal / set_edition on a live card: SMODS announces those): a changed identity is a fresh card of the same uid
-- built from the row (the Card:load way), swapped in at the same slot. Returns the card now in the hand (the fresh one), else the card.
local function renderer_owns(card)
	local rr = F.render and F.render.renderer
	return rr ~= nil and rr.active ~= nil and rr.active() and in_native_hand(card)
end

-- The bookkeeping half of a stamp, shared by F.hand_restamp (after it has driven the identity) and F.hand_create (the card was BUILT with
-- the identity, so none is driven): the server's permanent bonuses, the debuff verdict, the forced-select flag, and the uid + row tags
-- the renderer sync reads. No identity setter is called here (no set_base / set_ability / set_seal / set_edition). `repair` is true only
-- for a restamp of a card already on the table: it also moves the forced card's HIGHLIGHT (a live hand's selection). A created card is
-- never highlighted from here: its forced flag is data on the ability (what the renderer's build does), and the hand's own selection
-- logic reads it when the card is dealt in.
local function stamp_state(card, sc, fd, repair)
	-- the server's permanent bonuses (Hiker's chips) go onto the native ability the tooltip reads, after any set_ability the caller ran
	local rr = F.render and F.render.renderer
	if rr and rr.write_perma_row then rr.write_perma_row(card, sc) end
	-- After set_base: native re-runs the blind's debuff verdict there, so the server's word is applied last.
	local want_debuff = sc.debuffed == true
	if card.set_debuff and (card.debuff == true) ~= want_debuff then
		pcall(function() card:set_debuff(want_debuff) end)
	end
	local want_forced = sc.forcedSelected == true
	-- Native picked its OWN Cerulean Bell card (blind.lua drawn_to_hand: random, flagged and highlighted); the
	-- server's pick is the truth, so a flag native set on a card the server did not choose is dropped with its highlight.
	local native_forced = card.ability and card.ability.forced_selection == true
	if card.ability and native_forced ~= want_forced then
		card.ability.forced_selection = want_forced or nil
	end
	if repair then
		if forced_unlit(card, sc) and G.hand.add_to_highlighted then
			pcall(function() G.hand:add_to_highlighted(card, true) end)
		elseif (card.slatro_forced or native_forced) and not want_forced and in_native_hand(card) and G.hand.remove_from_highlighted then
			pcall(function() G.hand:remove_from_highlighted(card, true) end) -- no longer forced: let it go
		end
	end
	card.slatro_uid = sc.uid
	card.slatro_rank, card.slatro_suit = sc.rank, sc.suit
	card.slatro_enh, card.slatro_seal, card.slatro_edition = sc.enhancement, sc.seal, sc.edition
	card.slatro_fd, card.slatro_forced, card.slatro_debuff = fd, want_forced, want_debuff
	-- A face-down stamp records no identity while the physical card keeps its old one: the next face-up row must
	-- apply every field again, so such a card counts as never stamped.
	card.slatro_stamped = not fd
	return card
end

function F.hand_restamp(card, sc)
	if not (card and sc and card.set_base) then return end
	if renderer_owns(card) then return F.render.renderer.rebuild(card, sc) or card end
	local fresh = not card.slatro_stamped
	local fd = sc.faceDown == true
	if not fd then
		local key = card_key(sc)
		if key and G.P_CARDS and G.P_CARDS[key]
			and (fresh or card.slatro_rank ~= sc.rank or card.slatro_suit ~= sc.suit) then
			card:set_base(G.P_CARDS[key])
		end
		local want_center = messages.enhancement_center(sc.enhancement)
		if (fresh or messages.enhancement_center(card.slatro_enh) ~= want_center) and card.set_ability
			and G.P_CENTERS and G.P_CENTERS[want_center] then
			-- set_ability runs remove_from_deck on the old center, and smods queues a blocking in-blind
			-- set_blind(nil, true) event per call (vanilla card.lua:641/:698, gated on from_quantum by smods
			-- lovely/fixes.toml:427) unless the card is from_quantum. Restamping is not a
			-- card leaving, and one such event per dealt card stalls the deal's delay(0.3) and the 0.1 s chain behind it.
			local was_quantum = card.from_quantum
			card.from_quantum = true
			pcall(function() card:set_ability(G.P_CENTERS[want_center], true) end)
			card.from_quantum = was_quantum
		end
		local want_seal = messages.seal_name(sc.seal)
		if (fresh or messages.seal_name(card.slatro_seal) ~= want_seal) and card.set_seal
			and (want_seal or card.seal) then
			pcall(function() card:set_seal(want_seal, true, true) end)
		end
		-- Render a card edition (a Foil card dealt from the deck, or a mid-blind edition change); clear one a
		-- changed row no longer has. A base card already has none.
		local want_ed = edition_table(sc.edition)
		if (fresh or (card.slatro_edition or "NONE") ~= (sc.edition or "NONE")) and card.set_edition
			and (want_ed or card.edition) then
			pcall(function() card:set_edition(want_ed, true, true) end)
		end
	end
	return stamp_state(card, sc, fd, true)
end

-- Remove a native hand card the SERVER no longer has (destroyed by a consumable, e.g. Immolate). Animate
-- it out with the native dissolve, then drop it. Idempotent via slatro_dissolving so the renderer never
-- double-dissolves a card already on its way out.
function F.hand_remove(card, reason)
	if not (card and not card.slatro_dissolving) then return end
	card.slatro_dissolving = true
	-- a card leaving while the renderer owns the round is not a real removal: Card:remove's remove_from_deck would queue native's in-blind
	-- Blind:set_blind(nil,true) re-decision (the server owns the debuffs)
	local rr = F.render and F.render.renderer
	if rr and rr.active and rr.active() and not card.slatro_view_owned then card.from_quantum = true end
	-- Trace (debug log only, never the info log): the playtest-2 whoosh2+crumple on a play comes from a dissolve; this
	-- line names who asked for it, and the traceback names the call path.
	pcall(function()
		log.debug(string.format("hand_remove uid=%s state=%s inflight=%d reason=%s\n%s",
			tostring(card.slatro_uid), tostring(G and G.STATE),
			(card.slatro_uid and S.INFLIGHT_UIDS[card.slatro_uid]) and 1 or 0, tostring(reason or "?"), debug.traceback()))
	end)
	-- The native dissolve is the only exit: start_dissolve animates the shatter/fade and removes the card from its area
	-- when the animation finishes (so the card LINGERS in G.hand.cards mid-dissolve -- slatro_dissolving keeps
	-- a re-run from dissolving it twice). No second hand-typed removal beside it (Card:start_dissolve queues the card's own `remove`).
	if card.start_dissolve then pcall(function() card:start_dissolve() end) end
end

-- Create ONE native hand card for a server hand row the native hand has no card for. The card is built ONCE as the server's card:
-- vanilla's create_playing_card (common_events.lua:1927-1942: the Card constructor, the playing-card count, the emplace, the
-- materialize) is handed the row's whole identity, `front` = the pool card of the row's rank and suit, `center` = the row's enhancement
-- centre (c_base when plain), so the constructor itself sets rank, suit and enhancement and nothing rewrites them afterwards. What
-- follows is bookkeeping and display state only: the seal and edition (vanilla's own create sets them after the build too, card.lua:2470),
-- the debuff / forced state, the uid + row tags, and the renderer's record.
-- A FACE-DOWN row carries no identity (the server hides it), so there is nothing to build: the card is made from the same arbitrary pool
-- face as always (S_A on c_base) and turned to its back (as the deal and the draw pile build theirs, lib/render/deal.lua, draw_pile.lua),
-- so that face is NEVER shown (a created card starts face up); it is stamped as carrying no identity (slatro_stamped false). That is not
-- a restamp: no identity is ever written over it.
-- The debuff verdict and the forced flag are written as DATA on the new card (card.debuff, ability.forced_selection): no set_debuff, and no
-- highlight call (the forced card's highlight is the restamp's repair of a live hand, not part of building a card).
-- A row naming something native has no card for (an unknown rank or suit, an enhancement missing from the table or the pool) or a dress
-- that throws is built from the plain fallback, logged ONCE as a DIVERGENCE with what was missing, and left unstamped, never silently wrong.
-- Returns the card, or nil when native refused.
function F.hand_create(sc)
	local made
	local ok = pcall(function()
		local mk = rawget(_G, "create_playing_card")
		if not (mk and G.hand and G.P_CARDS and G.P_CENTERS) then return end
		local face_down = sc.faceDown == true
		local missing = {}
		local front, center = G.P_CARDS.S_A, G.P_CENTERS.c_base
		if not face_down then
			local key = card_key(sc)
			if key and G.P_CARDS[key] then front = G.P_CARDS[key]
			else missing[#missing + 1] = "no pool card for rank " .. tostring(sc.rank) .. " suit " .. tostring(sc.suit) end
			local enh = sc.enhancement
			if enh ~= nil and enh ~= "NONE" then
				local ck = messages.ENHANCEMENT_CENTER[enh]
				if ck and G.P_CENTERS[ck] then center = G.P_CENTERS[ck]
				else missing[#missing + 1] = "no centre for enhancement " .. tostring(enh) end
			end
		end
		made = mk({ front = front, center = center }, G.hand, nil, false)
		if made then
			if face_down then
				made.facing, made.sprite_facing = "back", "back"
			else
				local dok, derr = pcall(messages.dress, made, "laid", messages.seal_name(sc.seal), edition_table(sc.edition))
				if not dok then missing[#missing + 1] = "dress failed: " .. tostring(derr) end
				F.card_dressed(made) -- the create style's one place that clears the setters' draw-delay flags (renderer.lua)
			end
			made.debuff = sc.debuffed == true
			stamp_state(made, sc, face_down, false)
			if #missing > 0 then
				made.slatro_stamped = false
				log.warn("DIVERGENCE hand_create " .. tostring(sc.uid) .. ": " .. table.concat(missing, "; "))
			end
			local rr = F.render.renderer -- a stream-created hand card is the hand renderer's to cleanup too
			if rr and rr.record_drawn then rr.record_drawn(made) end
		end
	end)
	if ok and made then return made end
	return nil
end

-- The counter write: the HUD counters (discards_left, hands_left) are written by the renderer (lib/render/renderer.lua queue_counters)
-- from the server's view, behind native's own ease. This name is only the hooks' hook point to it (D6a moved the writer out of lib/sync.lua).
function F.queue_counter_sync(view, opts)
	local rr = F.render.renderer
	if rr and rr.queue_counters then rr.queue_counters(view, opts) end
end

-- The hand entry for callers outside the renderer: the renderer owns G.hand (it syncs the native hand to the VIEW's rows by uid),
-- so this only forwards to it. The held cards of a stood PvP blind are lib/render/pvp_wait.lua M.take_update's.
function F.render_hand()
	local rr = F.render and F.render.renderer
	if not rr then return end
	if rr.active and rr.active() then
		-- the renderer syncs the native hand to the VIEW's rows by uid (fresh-card rebuild, drop, add)
		if S.VIEW and S.VIEW.phase == "BLIND_ACTIVE" then rr.sync_hand(S.VIEW.hand) end
	end
end

-- 0-based index of a server uid in the current server hand (nil if gone). The hand is the view in force (S.VIEW.hand), read
-- live: there is no second copy of it to drift.
--   CLASS: a second copy of server truth drifts (a cached hand list beside VIEW.hand, rewritten by seven sites, one of which derived it
--   in Lua from the play reply) -> the copy is gone; every reply's view carries the hand and lib/action.lua / the sites take it in.
-- While a hand reorder is out (a notify action: no hold) the server applies it BEFORE it reads a play / discard's indices
-- (FIFO), so the indices must address the order it will hold then: the last order SENT, when it is the same set.
function F.uid_to_index(uid)
	local hand = S.VIEW and S.VIEW.hand
	if type(hand) ~= "table" then return nil end
	if PENDING_ORDER and #PENDING_ORDER == #hand then
		for i, u in ipairs(PENDING_ORDER) do if u == uid then return i - 1 end end
		return nil
	end
	for i, sc in ipairs(hand) do if sc.uid == uid then return i - 1 end end
	return nil
end

-- ---- the hand's order: the server's, always --------------------------------------------------------------------------
-- The order is real state (Death copies the rightmost selected card, card.lua:1112-1117; a play and a discard name cards by their
-- index; a played hand scores left to right), so there is ONE order: the one the view's hand rows stand in. The server sorts the hand
-- after every draw with the method the player chose and the row is laid out in the view's order by the one
-- function below, F.hand_sort, which REPLACES native's CardArea:sort for the hand (lovely/hand.toml hand.sort): every vanilla call
-- that sorts the hand (a landing draw, common_events.lua:418-420; G.hand:sort() in a joker's body) puts it in the view's order.
--   * a Sort button is the sortHand action (the server sorts and keeps the method); the reply's order is shown.
--   * a drag is the reorderHand action with the order the row shows; a drag that cannot be sent is undone in the same call.
--   CLASS: two orders of one hand. Native sorted the row itself and the server learned that order only when a best-effort send went
--   through (not while cards were in flight, never for a pack's hand), so the card standing rightmost on screen was not always the
--   server's rightmost. Native no longer orders the hand at all.
-- The pure pieces below decide; F.hand_sort / F.send_hand_order / F.send_hand_sort / F.send_joker_order gather the uid lists and act.

-- What to do with the order native shows ("native", uids by position, `false` for a card with no uid) against the
-- order the server last said ("server", uids by position): "none" = already the same, "send" = a different
-- permutation of the same cards (send native's order), "skip" = not comparable (a card with no uid, a different
-- count, a uid the server does not hold, a repeat: a deal or a destroy is mid-flight and the screen fixers own it).
function F.order_verdict(native, server)
	if type(native) ~= "table" or type(server) ~= "table" or #native ~= #server or #server == 0 then return "skip" end
	local held, seen = {}, {}
	for _, u in ipairs(server) do held[u] = true end
	for _, u in ipairs(native) do
		if not u or not held[u] or seen[u] then return "skip" end
		seen[u] = true
	end
	for i = 1, #server do
		if native[i] ~= server[i] then return "send" end
	end
	return "none"
end

-- Put `cards` (a native array of cards) into the server's order, in place. `uid_of(card)` names a card. Only acts
-- when the cards and the server list are the same set (order_verdict is not "skip"); returns whether it reordered.
function F.order_sort(cards, server, uid_of)
	local native = {}
	for i, c in ipairs(cards) do native[i] = uid_of(c) or false end
	if F.order_verdict(native, server) ~= "send" then return false end
	local rank = {}
	for i, u in ipairs(server) do rank[u] = i end
	table.sort(cards, function(a, b) return rank[uid_of(a)] < rank[uid_of(b)] end)
	return true
end

-- The view's order laid over a row. Pure: `native` = the row's uids by position (`false` for a card with no uid), `view` = the server's
-- uids by position. The cards the view lists take the slots those cards hold now, in the view's order; a card the view does not list (it
-- is leaving, or its reply is not in yet) keeps its own slot. Returns the new row as a list of OLD positions, or nil when nothing moves.
function F.order_to_view(native, view)
	if type(native) ~= "table" or type(view) ~= "table" then return nil end
	local rank = {}
	for i, u in ipairs(view) do if rank[u] == nil then rank[u] = i end end
	local slots, listed = {}, {}
	for i, u in ipairs(native) do
		if u and rank[u] then slots[#slots + 1] = i; listed[#listed + 1] = i end
	end
	table.sort(listed, function(a, b)
		local ra, rb = rank[native[a]], rank[native[b]]
		if ra ~= rb then return ra < rb end
		return a < b
	end)
	local out, moved = {}, false
	for i = 1, #native do out[i] = i end
	for k, slot in ipairs(slots) do
		out[slot] = listed[k]
		if listed[k] ~= slot then moved = true end
	end
	return moved and out or nil
end

-- The JSON array of quoted uids for a reorder action (an unquoted uuid is not JSON).
local function uid_json(list)
	local q = {}
	for i, u in ipairs(list) do q[i] = '"' .. u .. '"' end
	return "[" .. table.concat(q, ",") .. "]"
end

-- The order the server holds (or will hold once the reorder that is out has landed: FIFO), as uids by position.
local function server_order()
	if REORDERS_OUT > 0 and PENDING_ORDER then return PENDING_ORDER end
	local out = {}
	local rows = S.VIEW and S.VIEW.hand
	if type(rows) == "table" then
		for i, sc in ipairs(rows) do out[i] = sc.uid end
	end
	return out
end
F.hand_server_order = server_order -- the Score Preview key follows the hand order (card order changes the score)

-- THE hand sort (the body of CardArea:sort for the hand while online, lovely/hand.toml hand.sort; also called by the handlers below):
-- the row takes the server's order. Render only: the order is read from the view, the row is only rearranged. Returns whether a card moved.
function F.hand_sort(area)
	area = area or (G and G.hand)
	if not (area and area.cards) then return false end
	local native = {}
	for i, c in ipairs(area.cards) do native[i] = c.slatro_uid or false end
	local out = F.order_to_view(native, server_order())
	if not out then return false end
	local cards = {}
	for i, from in ipairs(out) do cards[i] = area.cards[from] end
	for i, c in ipairs(cards) do area.cards[i] = c end
	if area.set_ranks then area:set_ranks() end
	return true
end

-- A hand reorder the player made is still out (a notify action): the row shows the order sent, the view holds the old one until its reply.
function F.hand_reorder_out() return REORDERS_OUT > 0 end

-- The hand row was rearranged (F.row_order_check is the one caller in the mod: a drag's release, or the frame's check): the order the
-- row shows goes to the server, or the row goes back to the server's order NOW. Never neither: an order that is not sent (no line,
-- cards in flight so the row and the view do not hold the same cards) does not stay on screen.
-- `only_send` (the frame check's look after a card entered or left, F.row_order_check): an order that cannot be sent is left as it stands.
-- Returns "sent", "undone" or nil (nothing moved).
function F.send_hand_order(only_send)
	if not (S.ONLINE and G.hand and G.hand.cards) then return nil end
	local native = {}
	for _, c in ipairs(G.hand.cards) do
		if not c.slatro_dissolving then native[#native + 1] = c.slatro_uid or false end
	end
	local animation_steps = F.order_verdict(native, server_order())
	if animation_steps == "none" then return nil end
	if animation_steps ~= "send" or not (S.CONN and S.VIEW) then
		if only_send then return nil end
		return F.hand_sort() and "undone" or nil
	end
	-- A notify action (lib/action.lua): FIFO on the line behind whatever is in flight, no input lock and no hold, so a
	-- drag never waits and never blocks a button. The reply is handled from the frame step.
	PENDING_ORDER, REORDERS_OUT = native, REORDERS_OUT + 1
	F.action("reorderHand", ',"order":' .. uid_json(native), function(r)
		REORDERS_OUT = math.max(REORDERS_OUT - 1, 0)
		if REORDERS_OUT == 0 then PENDING_ORDER = nil end
		if r and r.accepted then
			-- the runner took in the reply's view (and so its hand) before this ran
			F.logln("reorderHand -> server holds the new hand order (" .. #native .. " cards)")
		else
			F.logln("reorderHand REFUSED: " .. F.fail_log(r))
			F.popup("CAN'T REORDER: " .. string.upper(F.fail_text(r)), G.C.RED)
		end
		F.hand_sort() -- the row is the server's order again (a later reorder still out: that one, until its own reply)
	end, { notify = true, label = "reorderHand" })
	return "sent"
end

-- The frame-to-frame memory of F.row_order_check: `seen` is the row's uid order on the last frame it was looked at (`false` for a card
-- with no uid; seen.n = the count). Brings it up to date with `cards` and returns true only when the same cards now stand in another
-- order. The second answer is true when a card entered or left since the last look: what moved along with it cannot be told from the
-- frame before, so the caller compares the row with the view instead (F.row_order_check). Pure but for the update of `seen`; builds
-- nothing on a frame where nothing moved.
function F.row_rearranged(seen, cards)
	local n = #cards
	local moved = false
	if seen.n ~= n then
		moved = nil -- a card entered or left
	else
		for i = 1, n do
			if (cards[i].slatro_uid or false) ~= seen[i] then moved = true; break end
		end
	end
	if moved == false then return false, false end
	if moved then -- another order: of the same cards?
		local had = {}
		for i = 1, n do had[seen[i]] = (had[seen[i]] or 0) + 1 end
		for i = 1, n do
			local u = cards[i].slatro_uid or false
			if not u or not had[u] or had[u] == 0 then moved = nil; break end
			had[u] = had[u] - 1
		end
	end
	for i = 1, n do seen[i] = cards[i].slatro_uid or false end
	for i = n + 1, seen.n or 0 do seen[i] = nil end
	seen.n = n
	return moved == true, moved == nil
end

-- True while the player holds a card of `area` in a drag (the controller's dragging target). A guard only: native re-sorts a row by
-- position every frame while a card is dragged across it, so the row is the player's until release and its order is not read meanwhile.
-- The one reading of the drag in the mod (F.joker_drag_live asks it for the joker row).
function F.drag_live(area)
	local d = G and G.CONTROLLER and G.CONTROLLER.dragging
	local t = d and d.target
	return area ~= nil and t ~= nil and t ~= false and t.area == area
end

-- One row's look (F.row_order_check). The same cards in another order than the frame before: sent. A card entered or left on this
-- frame: whatever else moved with it (a swap in the same frame) cannot be read from the frame before, so the row is compared with the
-- view on the first later frame on which the row holds still and nothing of the mod's is in flight (an action held, a mod event
-- queued: until then the row is still being rendered); the senders send only the view's own cards standing in another order.
local function row_look(seen, area, send)
	if F.drag_live(area) then return end
	local moved, changed = F.row_rearranged(seen, area.cards)
	if moved then seen.recheck = nil; return send() end
	if changed then seen.recheck = true; return end
	if not seen.recheck then return end
	if (F.action_held()) or (F.bridge_events_pending()) then return end
	seen.recheck = nil
	return send(true)
end

-- THE row-order check: the ONE way a reorder reaches the server, whoever moved the cards. A row (the hand, the jokers) whose uid order
-- differs from the last order the server confirmed (or was sent) is a reorder the player made: by a drag, or by anything else that
-- rearranges area.cards (another mod's move / swap keys, a sort of the row). It runs every frame from the tick, and once more at the
-- moment a drag is let go (`released` = the card, from the stop_drag add-on below), which only spares the drag the one-frame wait.
-- Server-vs-server: the order is compared with the view (or the order still out), native is read only for what the player arranged.
-- A row with a card held in a drag is skipped until the release. The consumable row has no reorder action on the server: its order is
-- not server state, so there is nothing to send.
-- What reads as "the player rearranged it" on a frame: the SAME cards stand in another order than they did on the frame before (pure,
-- F.row_rearranged), or, after a card entered or left, the view's own cards stand in another order once the row is at rest (row_look).
-- A row that only lags behind an order the server changed (a sort reply, a refill the server sorted in) is still being rendered, is not
-- a rearrangement and is never sent back to the server as one.
-- It also runs at the head of a sell and of a play press (the bootstrap's add-ons): a swap made in the same input check_messages goes out first.
--   CLASS (the one this guard keeps closed): two orders of one row, the server's and one learned from a best-effort send.
function F.row_order_check(released)
	if not (S.ONLINE and G) then return end
	local from = released and released.area or nil
	if from ~= nil then
		if G.hand and from == G.hand then F.send_hand_order() elseif G.jokers and from == G.jokers then F.send_joker_order() end
		return
	end
	if G.hand and G.hand.cards then row_look(ROW_SEEN.hand, G.hand, F.send_hand_order) end
	if G.jokers and G.jokers.cards then row_look(ROW_SEEN.jokers, G.jokers, F.send_joker_order) end
end

-- The head of a press that names cards by their place in a row (a sell: the pressed card's row; a play: the hand). The row is read
-- first, so a swap made in the same input check_messages is on the line ahead of the press. Then, server-vs-server: while a reorder of that row
-- is out, the place the press would name is a place in an order the server has not answered yet (it may refuse it), so the press
-- waits and says so; the player presses again once the order is answered. True = the press is held (nothing more runs for it).
--   CLASS: an index read against one order and applied by the server to another (the view's rows while a reorder is in flight).
function F.row_order_press(area, e)
	if not (S.ONLINE and G) then return false end
	F.row_order_check()
	local out = false
	if area ~= nil and area == G.hand then out = REORDERS_OUT > 0
	elseif area ~= nil and area == G.jokers then out = F.joker_reorder_out ~= nil and F.joker_reorder_out() end
	if not out then return false end
	F.popup("SYNCING - TRY AGAIN", G.C.RED)
	if e then e.disable_button = nil end
	return true
end

-- A Sort button: the server sorts the hand with `mode` ("rank" | "suit"), keeps it as the method of every later draw, and the reply's
-- order is shown. A held action (input waits for the reply): a play or discard names cards by index, so none may be sent between the
-- press and the order it produced. Returns F.action's answer, or false when there is no line.
-- The method name native's CardArea:sort keeps for each server mode (cardarea.lua:578; the Sort buttons, button_callbacks.lua:36-47).
-- Native's body never runs for the hand while online (lovely/hand.toml hand.sort), so nothing else would ever write it, and anything
-- that asks "which way is the hand sorted" (another mod's toggle, e.g. Handy's get_sorting, which reads the hand's config.sort) would
-- read the value from before the first press and flip to the same method every time.
--   CLASS: a native field the mod stopped writing when it took the hand's sort away still read by others; it now mirrors the
--   server's confirmed mode (written only from an accepted reply: render of server truth, never a decision input here).
local NATIVE_SORT = { rank = "desc", suit = "suit desc" }
function F.mirror_sort_method(area, mode)
	local method = NATIVE_SORT[mode]
	if method and area and area.config then area.config.sort = method end
	return method
end

function F.send_hand_sort(mode)
	if not (S.ONLINE and S.CONN and S.VIEW) then return false end
	return F.action("sortHand", ',"mode":"' .. mode .. '"', function(r)
		if r and r.accepted then
			F.mirror_sort_method(G and G.hand, mode)
			if r.view then F.view_take_update(r.view) end
		else
			F.logln("sortHand REFUSED: " .. F.fail_log(r))
			F.popup("CAN'T SORT: " .. string.upper(F.fail_text(r)), G.C.RED)
		end
		F.hand_sort()
	end, { label = "sortHand" })
end

-- L6c fill from server actions.play_discard: the Play / Discard buttons follow the server's canPlay / canDiscard and the hand's
-- highlight limit follows maxSelect. Disable-only: a server "yes" leaves native's own can_play / can_discard in
-- charge, because they also need a highlighted card and the server's flag does not know the selection. The
-- callbacks run every frame (button_callbacks.lua:2049-2056 can_play, :2087-2094 can_discard), so a wrap is the
-- only place a grey survives; the wrap reads the SERVER's view, never a native table.
function F.render_actions_hand(view)
	local a = messages.actions_of(view)
	if not (a and G and G.hand and G.hand.config) then return end
	-- the limit: native sets it in CardArea:init (cardarea.lua:18) and only the hand-size mods touch it afterwards
	if type(a.maxSelect) == "number" and a.maxSelect > 0 and G.hand.config.highlighted_limit ~= a.maxSelect then
		G.hand.config.highlighted_limit = a.maxSelect
	end
	ServerDriven.hit("actions.play_discard")
end

-- The hand card the SERVER stamped forcedSelected (slatro_forced, written from the view row when the card was built) that no native flag
-- has lit yet: the decider of the lovely patch run.bell_forced (Blind:drawn_to_hand's Cerulean Bell branch, which then flags and highlights
-- it, vanilla's own calls). `probe` asks without the patch's marker (the add-on that decides whether the native body runs at all).
local bell_seen = false
function F.bell_forced(cards, probe)
	for _, c in ipairs(cards or {}) do
		if c.slatro_forced == true and not (c.ability and c.ability.forced_selection) then
			if not probe then bell_seen = true end
			return c
		end
	end
	return nil
end
function F.bell_forced_seen() return bell_seen end

function M.install() --@wrap
	BB.bell_forced = F.bell_forced -- the decider of the lovely patch run.bell_forced (blind.lua Blind:drawn_to_hand)
	-- Playtest-2 tracer (DEV only, debug log only): the card-removal sound is native's Card:start_dissolve (whoosh2 +
	-- crumple1-5). Timing only: the sound plays from a queued event, so the traceback shows the event manager; the
	-- hand_remove trace is what attributes the dissolve. Pass-through always; inert outside an online run, so vanilla play is untouched
	-- and re-entering competitive needs no re-wrap. hand.lua owns hand removal and is the ONLY module that wraps play_sound:
	-- (no module holds a sound back any more).
	-- (a add-on of the BB.play_sound handler, lovely/round.toml round.play_sound: the sound always plays natively)
	BB.round_add_on("play_sound", function(_, code)
		if ctx.DEV and (code == "whoosh2" or (type(code) == "string" and code:find("^crumple"))) then
			-- the call path only on request (SLATRO_LOG_TRACE=1): a traceback in an ordinary play log reads as an error
			pcall(function() log.debug("sound=" .. tostring(code) .. (F.TRACE_STACKS and ("\n" .. debug.traceback()) or "")) end)
		end
		return BB.PASS
	end)
	-- HAND-SHAPE RULES (smearedlabel): the label shown while cards are selected comes from native's poker-hand evaluation, which asks
	-- four_fingers / shortcut / smeared_check for the rules; native answers from the vanilla joker keys, which no j_srv_* joker has. The rules are
	-- the server's (view.facts.handMods = ScoringEngine.activeMods), so while online the answer is read from the view and from nothing else.
	-- The gates are the fork's (the retired Steamodded fork src/utils.lua, revision 14); without a view the native answer stands.
	local HandMods -- lib/hand_mods.lua (pure), loaded on the first ask: the specs' bare ctx has no load_lib
	local function mods_now()
		if not S.ONLINE then return nil end
		HandMods = HandMods or ctx.load_lib("lib/hand_mods.lua")
		return HandMods.now(S.VIEW)
	end
	ServerDriven.register("hand.mods", { kind = "generator", target = "four_fingers / shortcut / smeared_check",
		desc = "the hand-shape rules (Four Fingers, Shortcut, Smeared Joker) come from the server's view.facts.handMods",
		install = function()
		BB.round_add_on("four_fingers", function(_, _hand_type)
			local set = mods_now()
			if not set then return BB.PASS end
			ServerDriven.hit("hand.mods")
			return HandMods.four_fingers(set)
		end)
		BB.round_add_on("shortcut", function()
			local set = mods_now()
			if not set then return BB.PASS end
			ServerDriven.hit("hand.mods")
			return HandMods.shortcut(set)
		end)
		BB.round_add_on("smeared_check", function(_, card, suit)
			local set = mods_now()
			if not set then return BB.PASS end
			ServerDriven.hit("hand.mods")
			return HandMods.smeared(set, card and card.base and card.base.suit, suit)
		end)
	end })
	ServerDriven.register("actions.play_discard", { kind = "write_server_value", target = "FUNCS.can_play / FUNCS.can_discard",
		desc = "Play/Discard buttons grey from the server's canPlay/canDiscard; highlight limit = maxSelect",
		install = function()
		if not (G.FUNCS.can_play and G.FUNCS.can_discard) then error("no G.FUNCS.can_play / can_discard") end
		-- add-ons of the BB.can_play / BB.can_discard handlers (lovely/round.toml round.can_play, round.can_discard): the native body runs
		-- first, then the server's grey (F.actions_now is nil unless S.ONLINE and S.VIEW, and a add-on runs only while BB.online())
		BB.round_add_on("can_play", function(native_run, e)
			native_run(e)
			local a = F.actions_now()
			if a and a.canPlay == false then F.button_grey(e); ServerDriven.hit("actions.play_discard") end
		end)
		BB.round_add_on("can_discard", function(native_run, e)
			native_run(e)
			local a = F.actions_now()
			if a and a.canDiscard == false then F.button_grey(e); ServerDriven.hit("actions.play_discard") end
		end)
	end })

	-- 2b) discard: the renderer answers every discard press while it owns the round (lib/render/renderer.lua press_discard, the outermost
	-- add-on: it maps the highlighted cards by uid, sends the action and deals the reply). What reaches THIS add-on is an online call outside
	-- the round: a press while a PvP hand is stood, or a boss-forced native call (hook=true: the server owns every boss effect). Both are
	-- the server's to decide, so the call is answered with nothing -- native's discard never runs.
	-- (a add-on of the BB.discard_cards_from_highlighted handler, lovely/round.toml round.discard_cards; it runs only while BB.online())
	BB.round_add_on("discard_cards_from_highlighted", function(_, _, hook)
		if hook then
			ServerDriven.hit("boss.forced_discard")
			F.logln("boss-forced discard BLOCKED (native boss effect; server owns all boss effects)")
		elseif S.VIEW and S.VIEW.phase == "PVP_PENDING" then
			F.popup("WAITING FOR OPPONENT...", G.C.ORANGE) -- stood/out of hands: no more actions
		end
		return nil
	end)

	-- 2c) reorder: a card released from a drag (Node:stop_drag, engine/controller.lua:333-337 -- it also runs on a plain
	-- click, which changes no order and so sends nothing) and the Sort buttons (button_callbacks.lua:30-48).
	-- A drag: native has already moved the card in its own array; F.row_order_check (the one reorder mechanism, also on every frame) is
	-- run at the release, so the server is told (or the row is put back) without waiting for the next frame.
	-- A Sort button: native's body runs for its press sound; its G.hand:sort call is F.hand_sort (the view's order, nothing moves), and
	-- the press is the sortHand action: the row moves when the server's sorted order comes back. The joker row belongs to lib/hooks/consumables.lua (F.send_joker_order); this is the
	-- ONE add-on of stop_drag. Add-ons of the BB.stop_drag / BB.sort_hand_value / BB.sort_hand_suit handlers (lovely/hand.toml: the gate
	-- is at the native's header, it runs these only while BB.online(), so S.ONLINE is true throughout).
	BB.hand_sort = F.hand_sort -- the body of CardArea:sort for the hand (lovely/hand.toml hand.sort)
	BB.round_add_on("stop_drag", function(native_run, self, ...)
		local ret = native_run(self, ...)
		if self.area ~= nil then
			local ok_r, err_r = pcall(F.row_order_check, self)
			if not ok_r then log.warn("reorder after drag threw: " .. tostring(err_r)) end
		end
		return ret
	end)
	for name, mode in pairs({ sort_hand_value = "rank", sort_hand_suit = "suit" }) do
		BB.round_add_on(name, function(native_run, e)
			local ret = native_run(e) -- vanilla's press: its sound, and its G.hand:sort call, which is F.hand_sort (the order does not move yet)
			local ok_r, err_r = pcall(F.send_hand_sort, mode)
			if not ok_r then log.warn(name .. " threw: " .. tostring(err_r)) end
			return ret
		end)
	end

	-- 6a) DECK HOVER -- G.UIDEF.deck_preview (smods overrides it: the retired Steamodded fork src/overrides.lua) tallies native G.playing_cards on
	-- area == G.deck, which under the renderer are pool cards (their identities are not the server's). The fork's gate (`-- Serverlatro:`,
	-- always asked; this function decides) swaps the list its tally loop iterates for this one: stand-ins built from the SAME view rows the
	-- View Deck overlay draws (messages.deck_peek). A stand-in carries what the loop and smods' has_no_rank / has_no_suit read: base.suit / base.value,
	-- ability.set + config.center.key (Stone / Wild), ability.effect + name, wheel_flipped, area (G.deck = still in the pile), is_suit (native Card.is_suit: Wild any
	-- suit, Smeared Joker honoured).
	-- nil -> vanilla's list, ONLY when no server run is live (offline play). While a server run is live a view with no deck composition
	-- answers the registered miss value: an EMPTY list (nothing to tally), counted and logged as a DIVERGENCE, never native's cards.
	--   CLASS: a native panel answering "what is in my deck" from native G.* instead of the server's deck view.
	ServerDriven.register("deck.peek", { kind = "generator", target = "G.UIDEF.deck_preview",
		desc = "deck hover tally built from the server's deck composition (the fork gate in the retired fork overrides.lua calls BB.deck_peek)",
		miss_value = function() return {} end })
	function BB.deck_peek()
		if not (G and S.ONLINE) then return nil end
		local peek = G.deck and messages.deck_peek(S.VIEW)
		if not peek then return ServerDriven.miss_answer("deck.peek") end

		if peek.skipped > 0 then F.logln("deck.peek: dropped " .. peek.skipped .. " deck rows with an unmapped rank or suit") end
		local out = {}
		for i, p in ipairs(peek.cards) do
			local enhanced = p.stone or p.wild
			out[i] = {
				base = { suit = p.suit, id = p.id, value = p.value },
				ability = { effect = p.stone and "Stone Card" or nil, name = p.wild and "Wild Card" or nil, wheel_flipped = p.wheel or nil,
					set = enhanced and "Enhanced" or "Default" },
				config = { center = { key = p.stone and "m_stone" or p.wild and "m_wild" or "c_base" } },
				area = (p.in_deck and not p.wheel) and G.deck or nil, -- a hidden card counts in the tally through wheel_flipped (smods counts the "?" for those off the pile)
				is_suit = Card.is_suit, -- native: Stone none, Wild every suit, else base.suit (Smeared Joker included)
			}
		end
		ServerDriven.hit("deck.peek")
		return out
	end

	-- 6b) VIEW DECK -- render the SERVER's deck. Native G.UIDEF.view_deck iterates G.playing_cards, which our
	-- identity-override restamps (native's deck != the server's) -> a corrupted, non-standard grid. Instead,
	-- build the server's authoritative deck COMPOSITION (VIEW.deckCards -- sorted, NO draw order, so the
	-- info-hiding invariant holds), temporarily swap it in for G.playing_cards, let native draw the grid +
	-- tallies, then restore the real deck (draw mechanics untouched). Raw Card(...) does NOT auto-register to
	-- G.playing_cards (verified card.lua), so the swap is clean. Offline (no server run live) native's own view runs untouched. While a
	-- server run is live, a miss (no composition yet, a build that failed, native's grid that threw) answers the registered miss value: native's
	-- view drawn over an EMPTY card list (it draws an empty deck without error), counted and logged as a DIVERGENCE, never over native's cards.
	local function empty_deck_view(native_view, unplayed_only)
		local real = G.playing_cards
		G.playing_cards = {}
		local ok_view, res = pcall(native_view, unplayed_only)
		G.playing_cards = real
		if ok_view and res ~= nil then return res end
		return { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {} } -- native could not draw even an empty deck: a blank panel
	end
	ServerDriven.register("deck.view", { kind = "generator", target = "G.UIDEF.view_deck",
		desc = "deck-view grid rendered from the server's composition (order stays hidden)",
		miss_value = empty_deck_view,
		install = function()
		if not (G.UIDEF and G.UIDEF.view_deck) then error("no G.UIDEF.view_deck") end
		local ENH_CENTER, SEAL_NAME = messages.ENHANCEMENT_CENTER, messages.SEAL_NAME
		-- the gate is the fork edit in the retired fork's G.UIDEF.view_deck (asked online or not, fork revision 16); `_view_deck` is native_run
		BB.round_add_on("view_deck", function(_view_deck, unplayed_only)
			if S.UI_MOD and S.UI_MOD.end_deck_building and S.UI_MOD.end_deck_building() then return BB.PASS end -- the match-end deck tab swaps G.playing_cards itself (ui_comp_end.lua)
			if not S.ONLINE then return BB.PASS end -- no server run: native's own view_deck, as upstream
			if not (S.VIEW and S.VIEW.deckCards and #S.VIEW.deckCards > 0 and Card and G.P_CARDS and G.deck) then
				return ServerDriven.miss_answer("deck.view", _view_deck, unplayed_only)
			end
			local real, built = G.playing_cards, {}
			local ok_build = pcall(function()
				for _, dc in ipairs(S.VIEW.deckCards) do
					local key = card_key(dc)
					if key and G.P_CARDS[key] then
						local center = (dc.enhancement and ENH_CENTER[dc.enhancement] and G.P_CENTERS[ENH_CENTER[dc.enhancement]])
							or G.P_CENTERS.c_base
						local c = Card(G.deck.T.x, G.deck.T.y, G.CARD_W, G.CARD_H, G.P_CARDS[key], center,
							{ bypass_discovery_center = true, bypass_discovery_ui = true })
						if dc.edition and dc.edition ~= "NONE" and c.set_edition then
							pcall(function() c:set_edition(edition_table(dc.edition), true, true) end)
						end
						if dc.seal and SEAL_NAME[dc.seal] and c.set_seal then
							pcall(function() c:set_seal(SEAL_NAME[dc.seal], true) end)
						end
						-- the deck row's permanent bonuses (Hiker's chips) on the native ability, as every hand row gets them
						local rr = F.render.renderer
						if rr and rr.write_perma_row then rr.write_perma_row(c, dc) end
						-- the server's boss-debuff verdict on the row (RunLoopRules.refreshAllDebuffs), so the grid draws the debuff cross like
						-- vanilla's View Deck; never computed here from the blind (native G.* is a render target, not a decision input)
						c.debuff = dc.debuffed == true
						-- Set the area so the "remaining/unplayed" view greys drawn/played cards: native greys any
						-- card whose area ~= G.deck. inDeck (from the server) = still in the draw pile this round.
						c.area = (dc.inDeck ~= false) and G.deck or nil
						built[#built + 1] = c
					end
				end
			end)
			-- A stand-in's `area` was only a label for the grey-out above. It is cleared before the stand-in is removed: Card:remove calls
			-- `self.area:remove_card(self)`, and for the real draw pile that runs CardArea:remove_card's check_for_unlock{modify_deck}, which
			-- counted the mod's own pile cards and unlocked a joker in the player's profile (the "Joker Unlocked!" toast).
			local function drop_stand_ins()
				for _, c in ipairs(built) do
					local ok_rm, err_rm = pcall(function() c.area = nil; if c.remove then c:remove() end end)
					if not ok_rm then log.warn("view deck: a stand-in card failed to remove: " .. tostring(err_rm)) end
				end
			end
			if not (ok_build and #built > 0) then
				drop_stand_ins()
				return ServerDriven.miss_answer("deck.view", _view_deck, unplayed_only)
			end
			G.playing_cards = built
			local ok_view, res = pcall(_view_deck, unplayed_only)
			G.playing_cards = real -- restore the real deck for the draw mechanics
			drop_stand_ins()
			if ok_view then ServerDriven.hit("deck.view"); return res end
			return ServerDriven.miss_answer("deck.view", _view_deck, unplayed_only)
		end)
		F.logln("deck-view override installed (renders the server's deck composition, not native's)")
	end })
end --@wrap

M.test_exports = { --@wrap
	hand_restamp = F.hand_restamp,
	hand_remove = F.hand_remove,
	render_hand = F.render_hand,
	uid_to_index = F.uid_to_index,
} --@wrap

return M --@wrap
end --@wrap
