-- Part of lib/render/packs.lua: runs the steps of one accepted pick or skip (take the item, close or open the pack, show money).
--
-- Technical notes:
-- Covers vanilla's use_card CALLED for a pick (vanilla_use), the exit chain's close / open, run_ops (take / picks / close / open), and
-- voice (the reply's stream through lib/player.lua, the one money author). Exports on W. Called from packs_press and the BB.pack_* gates
-- in packs.lua. Never eases money itself and never applies a row from a native timer.
return function(S, F, ctx, M, W)
local log, Core = ctx.log, W.Core
local ev, renderer, check_markers, sync_view, follow_view, real_now = W.ev, W.renderer, W.check_markers, W.sync_view, W.follow_view, W.real_now
local open_screen, close_screen = W.open_screen, W.close_screen

-- ---- the ops of one accepted reply -------------------------------------------------------------------------------------------------
local function card_of(uid) return W.SCREEN and W.SCREEN.cards and W.SCREEN.cards[uid] or nil end

-- A pick (a consumable used from the pack, a card taken to the deck or a row) and a shelf pack's open ARE vanilla's G.FUNCS.use_card, CALLED
-- with e.config.slatro_pack_call (lovely/packs.toml, packs.use_*): its flight, sounds, delays and tail events are the presentation, and its
-- deciders are switched off at the source (add_to_deck, the consumable's effect, career stats, the pack_choices count, the stay-or-close
-- decision, the Card:open of a shelf pack). What stays the mod's is plain data, `st` (new_exit): `close` = the pack closes behind this pick
-- (nil = it stays open), `open` = a pack chained behind the close, `r` / `before` = the reply a used consumable voices. The gates ask it:
--   BB.pack_use   the consumable's effect: the reply's stream voices it (F.render_use), where vanilla would call use_consumeable
--   BB.pack_tail  the tail's first line: the pack hand / fills from server follow the view behind the pick's effect animations (a used consumable's rows too: its
--                 tail runs behind its reply, see BB.pack_tail)
--   BB.pack_close the close: vanilla's end_consumeable through close_screen, then the chained pack. PARKED while the pick is unanswered
--                 (`replied` false): a pack screen never closes on a pick the server has not answered; the reply runs it (exit_close)
--   CLASS: hand-typed copies of use_card's pack branch (take_to_deck's generic1, leave_for_use's flight, the shelf open's delay and flight, an
--   exit chain queued beside the pick): the function is called, so its order is vanilla's by construction (the draw_card crash of a chain
--   queued before the move cannot be written: the move is inside the call).
-- `replied` = the accepted reply is in (run_ops); `uid` = the picked item; `claimed` = the uid the row writer holds a claim for (vanilla_use);
-- `parked` = { fac, t }: the close vanilla's tail asked for before the reply.
-- `view` = the view this exit's sequence animates (the press's view; run_ops replaces it with the reply's): every deferred step of the chain
-- (tail sync, close, chained open) reads it, never S.VIEW.
--   CLASS: a deferred step reads the newer S.VIEW instead of the view its sequence is animating.
local function new_exit(view)
	return { pending = false, queued = false, ran = false, closed = false, cancelled = false, close = nil, open = false, replied = false, view = view }
end
-- `uid` = the picked item's server uid; `row` = the server-owned row vanilla's call emplaces the card in ("jokers": use_card's Joker branch),
-- nil for a card that goes to no row (a playing card to the deck, a consumable to its use, a shelf pack).
local function vanilla_use(card, st, uid, row)
	local use = G and G.FUNCS and G.FUNCS.use_card
	if not use then log.warn("[PACKS] no G.FUNCS.use_card to call"); return false end
	if st then st.pending, st.queued = true, true end
	if st and uid ~= nil then st.uid = uid end
	-- a pick leaves the pack HERE (the card flies to its row / the deck / its use): it is no longer this screen's to tear down, whether or not
	-- the reply's continuation ever runs (a moved-on or epoch-dropped action never runs it). A refusal's fix the screen after the reply re-owns it (packs_press).
	if uid ~= nil then W.disown(card) end
	-- the card is on a server-owned row from this call on: the row writer is told FIRST (rows.claim), so no apply between here and the reply
	-- takes it for a stray or builds a second card for its uid. The reply (or the fix the screen after the reply) cleanups the claim.
	--   CLASS: a press puts a card on a server-owned row before its reply with no owner record.
	local rows = F.render.rows
	if st and row and uid ~= nil and rows and rows.claim and rows.claim(row, uid, card, "pack") then st.claimed = uid end
	local e = { config = { ref_table = card, button = "use_card", slatro_pack_call = true, slatro_pack_exit = st } }
	-- Card:add_to_deck is the view's for this card for the CALL only (lovely packs.use_add_to_deck): it runs synchronously inside use_card,
	-- so the flag is gone before any later debuff / undebuff cycle of the card reaches add_to_deck
	--   CLASS: a per-call decider gate left on as a card-lifetime switch.
	card.slatro_pack_pick = true
	-- a consumable pick made at the press (st.press): the exit state also answers the renderer's use gates (lovely/use.toml use.body), for the call only
	if st and st.press then card.slatro_use_press = st; st.home = card.area end -- home = the pack row (a refused use returns here, use_action.lua)
	local ok, err = pcall(use, e)
	card.slatro_pack_pick = nil
	card.slatro_use_press = nil
	if not ok then log.warn("[PACKS] native use_card failed: " .. tostring(err)) end
	local seen = { ["packs.use_check"] = true }
	local set = card.ability and card.ability.set
	if set == "Enhanced" or set == "Default" then seen["packs.use_playing_card_id"], seen["packs.use_playing_cards"] = true, true end
	check_markers(seen)
	return ok
end

-- the reply's close / open op against an exit chain: written into the chain while it has not run, applied now when it already has (an
-- optimistic exit that ran before the reply came back), or applied at once when there is no chain
local function exit_close(st, delayfac)
	if st.pending and not st.ran then st.close = delayfac
	elseif st.ran then
		if not st.closed then
			st.closed = true
			if st.parked then
				-- the close vanilla's tail asked for before the reply (BB.pack_close parked it): the reply is in, it runs now
				local t = real_now()
				F.logln("[PACK] close resumed uid=" .. tostring(st.uid) .. " waited="
					.. ((t and st.parked.t) and string.format("%.3f", t - st.parked.t) or "?") .. "s")
				st.parked = nil
			end
			local view = st.view
			ev("immediate", nil, function() close_screen(delayfac, nil, true, view); return true end)
		end
	else
		local view = st.view
		ev("immediate", nil, function() close_screen(delayfac, nil, true, view); return true end)
	end
end
local function exit_open(st)
	if st.pending and not st.ran then st.open = true
	else
		local view = st.view
		ev("immediate", nil, function() open_screen(view, nil); return true end) -- a pack chained behind a close waits for it (open_screen)
	end
end

-- returns used (a consumable took the exit through its effect), exited (an exit chain owns the pack-screen sync), the exit state
local function run_ops(ops, r, before, picked, pre_exit)
	local rn = renderer()
	local delayfac = Core.delay_fac(ops)
	local used = false
	local st = pre_exit or new_exit(S.VIEW)
	if type(r) == "table" and r.view ~= nil then st.view = r.view end -- the reply's view is the one this chain animates from here on
	st.replied = true -- these are an ACCEPTED reply's ops: every gate this state answers from here on is answered behind the reply
	for _, o in ipairs(ops) do
		if o.op == "take" then
			local card = picked or card_of(o.uid)
			F.logln("[PACK] take uid=" .. tostring(o.uid) .. " -> " .. tostring(o.to) .. (card and "" or " (no pack card)"))
			if card then
				card.slatro_retired = true
				if rn and rn.retire then rn.retire(card) end
				if o.to == "use" then used = true; st.used = true; st.r, st.before = r, before end
				-- an optimistic take already called vanilla at the press (and claimed its row there): the reply only confirms it. A pick
				-- that waited for its reply calls vanilla now; a joker is claimed for its row the same way (the caller applies the view and
				-- cleanups the claim right behind this loop).
				if not pre_exit then vanilla_use(card, st, o.uid, o.to == "jokers" and "jokers" or nil) end
				-- a card taken to the deck: vanilla's call bumped G.playing_card; the deck id and the G.playing_cards entry are the view's
				-- (lovely packs.use_playing_card_id / packs.use_playing_cards), so this loop writes nothing for it.
				-- a card taken to a row: the row writer owns it from the reply's view (rows.lua locate / cleanup, one adoption path); there
				-- is no second adoption and no rebuild fallback here.
			end
			if W.SCREEN and W.SCREEN.cards then
				-- the card leaves this screen's ownership with the pick (its new owner / its dissolve is not this teardown's)
				W.SCREEN.cards[o.uid] = nil
			end
			if card then W.disown(card) end -- keyed by the card itself, never by a W.SCREEN.cards lookup
			M.stats.picks = M.stats.picks + 1
		elseif o.op == "picks" then
			ev("immediate", nil, function() if G.GAME then G.GAME.pack_choices = Core.choices(o.left) end; return true end)
		elseif o.op == "close" then
			exit_close(st, delayfac) -- a pick's own exit queues the close behind its effect and dissolve
		elseif o.op == "open" then
			exit_open(st)
		end
	end
	if st.parked and not st.closed then
		-- the press read "this pick closes the pack" from its view and the reply says the pack stays: the parked close is dropped and the
		-- pack comes back the way vanilla's stay branch brings it (the server's answer, never a native count)
		log.warn("[PACKS] a parked close the reply did not confirm: the pack stays open uid=" .. tostring(st.uid))
		st.parked = nil
		local off = G.booster_pack and G.booster_pack.alignment and G.booster_pack.alignment.offset
		if off and off.py then off.y, off.py = off.py, nil end
	end
	return used, st.queued, st
end

-- an accepted reply's money / stream: the event player (lib/player.lua) is the ONE money author. This module eases nothing: a reply that
-- moved money and that the player has no op for is a missing player op, counted and logged (never answered with a native ease).
--   CLASS: a renderer as a second money author (a fallback ease when the stream was empty): the fallback is gone, the gap is reported.
-- The server's CREATED for a card the player just took from the pack is the take itself (vanilla's use_card moved the very card), not a
-- second card to draw: the player would materialize it again (whoosh, crumple) beside the one on the row. The taken card keeps the uid
-- it was offered with, so the shop buy's rule (F.without_moved, hooks/shop.lua) drops it by uid: one rule, not a copy of it.
--   CLASS: one server fact voiced twice, as the pick's own move and as a create effect animation.
local function without_taken(r, ops)
	local taken = {}
	for _, o in ipairs(ops or {}) do if o.op == "take" and (o.to == "jokers" or o.to == "consumables") then taken[o.uid] = true end end
	if next(taken) == nil or type(r) ~= "table" or type(r.events) ~= "table" or not F.without_moved then return r end
	local copy = {}
	for k, v in pairs(r) do copy[k] = v end
	copy.events = F.without_moved(r.events, taken)
	return copy
end
M.without_taken = without_taken -- the pure filter, for the spec
-- `early` = the reply of a press whose native close or open already ran at the press (a skip: end_consumeable's hand return; a shelf open: Card:open): its build event (SMODS update_pack, queued a frame
-- after the press) sits behind this reply's events in vanilla's queue, and vanilla has nothing there. A BLOCKING drain / sync costs one
-- hand-off frame each (engine/event.lua:185) in front of the pack header's build, so both are non-blocking here (still blockable: they
-- wait behind the walk and the explode, and cost nothing).
--   CLASS: mod-only blocking events queued ahead of a vanilla event, each adding a hand-off frame to an effect_animation vanilla plays at once.
local function voice(r, before, used, exited, ops, early)
	local voiced = false
	r = without_taken(r, ops)
	if not used and F.voice_reply then voiced = F.voice_reply(r, r.view, before, { deferred = true, kind = "pack", no_handoff = early == true }) end
	if not (used or voiced) and type(before) == "table" and type(r.view) == "table" and before.money ~= r.view.money then
		M.stats.unvoiced = M.stats.unvoiced + 1
		log.warn("[PACKS] MISSING PLAYER OP: the reply moved money " .. tostring(before.money) .. " -> " .. tostring(r.view.money)
			.. " and the player voiced nothing")
	end
	-- a pick's tail syncs the pack screen itself (BB.pack_tail), once, behind the pick's effect animations. A reply with no exit chain (a skip, a pick
	-- with no pack card) syncs here, behind what the reply queued; its rows follow the taken in view through the one entry.
	if not (used or exited) then
		local view = r.view
		ev("immediate", nil, function() sync_view(false, view); follow_view(view); return true end, early and { blocking = false } or nil)
	end
end

W.new_exit, W.vanilla_use, W.run_ops, W.voice = new_exit, vanilla_use, run_ops, voice
end
