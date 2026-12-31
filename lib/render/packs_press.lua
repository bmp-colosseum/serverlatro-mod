-- Part of lib/render/packs.lua: your presses on a pack: pick a card, skip the pack, open a pack from the shop.
-- Each press sends the action, then follows the server's reply.
--
-- Technical notes:
-- Covers press_pick, press_skip and press_open (a shelf pack). Called from the use_card / skip_booster gates in packs.lua. Each press sends
-- the action, then runs the reply's steps (packs_ops); the screen repair after the reply undoes exactly what the press's vanilla call
-- wrote. Exports on W. Never moves on without the reply: a close the server has not answered is parked.
return function(S, F, ctx, M, W)
local log, Core, ShopDiff = ctx.log, W.Core, W.ShopDiff
local ev, renderer, take_update, live_item, refuse, follow_view = W.ev, W.renderer, W.take_update, W.live_item, W.refuse, W.follow_view
local run_ops, voice, vanilla_use, new_exit = W.run_ops, W.voice, W.vanilla_use, W.new_exit
local open_screen, close_screen, reopen = W.open_screen, W.close_screen, W.reopen

-- ---- presses -----------------------------------------------------------------------------------------------------------------------
local function target_uids()
	local out = {}
	local by = {}
	for _, row in ipairs((S.VIEW and S.VIEW.hand) or {}) do if row.uid ~= nil then by[row.uid] = true end end
	for _, hc in ipairs((G.hand and G.hand.highlighted) or {}) do
		local u = hc.slatro_uid
		if u ~= nil and by[u] then out[#out + 1] = '"' .. tostring(u) .. '"' end
	end
	return out
end

-- the reply is in: the wait vanilla's call queued (renderer queue_use_wait) stops blocking
local land_press = ctx.load_lib("lib/render/use_wait.lua")

-- a pack card picked: the action goes out, the reply decides. A pick the server flagged pickNeedsReply = false moves at the press; the
-- reply confirms it, a refusal puts the same card back by uid.
local function press_pick(e, card)
	if F.action_held() then F.wait_notice(); if e then e.disable_button = nil end; return end
	if not S.CONN then return refuse(e, "pick", nil) end
	local it = card.slatro_pack_item
	local sc = W.SCREEN
	if not (it and sc) then return refuse(e, "pick", nil) end
	local rn = renderer()
	local targets = target_uids()
	local extra = ',"index":' .. tostring(it.slot)
	if #targets > 0 then extra = extra .. ',"targets":[' .. table.concat(targets, ",") .. "]" end
	-- a card taken to the deck is optimistic (the server can only confirm it). A consumable's pick is the player's own act, like a held
	-- consumable's Use press (renderer.lua press_use): vanilla's use_card is CALLED AT THE PRESS (flight, delay, prefix, tail queued now), its
	-- effect body is the one blocking wait the reply lands behind (lovely/use.toml), the effect itself is the reply's stream (F.render_use)
	--   CLASS: a vanilla call made at the reply's arrival instead of at the press: every effect_animation of the pick shifted by the round trip.
	--   A joker the server flagged pickNeedsReply = false takes this same path (PackPickReply: it is accepted by the server's own slot rule and
	--   nothing about it is hidden); the flag is read from the CURRENT view at the press, so a Mega pack's second pick never acts on the flag
	--   its card was built with. A second press while the first reply is outstanding is bounced by F.action_held above.
	--   CLASS: a pick sequenced after the reply although its whole result was on the messages, and a hold flag read from a copy taken at build.
	-- A pack card vanilla keeps live and refuses at the press (the item's pressRefusal: Ankh with a full joker row, Card:check_use,
	-- card.lua:1581-1588, which use_card asks BEFORE it moves anything, button_callbacks.lua:2163): the pick is sent with NO start, so the
	-- card never leaves the pack; the refusal is shown by the reply hook point (lib/refusals.lua) over this card. Read from the CURRENT view's
	-- item (by uid), like the hold flag below.
	local no_start = F.press_refused_row ~= nil and F.press_refused_row(live_item(card))
	local optimistic = not no_start and Core.takes_at_press(S.VIEW, it.uid, it.type)
	local pressed = not no_start and it.type == "CONSUMABLE"
	local dest_area, pre_exit, saved
	F.action("pickPackBySlot", extra, function(r, why, pre)
		if not (r and r.accepted) then
			if sc.optimistic[it.uid] then return end -- the fix the screen after the reply put it back
			return refuse(e, "pick", r)
		end
		local before = pre or S.VIEW
		F.logln("pack pick -> picked slot " .. tostring(it.slot) .. " targets=" .. #targets)
		local ops = Core.animation_steps_pick(before, r.view, it.uid)
		-- the take (vanilla's use_card, which claims the card's row) BEFORE the view is applied: the view lists the picked joker, and the
		-- row writer takes in the CLAIMED card for it; with no claim it would build a fresh one beside the card the pick just moved
		--   CLASS: a second drawing of a card the player already saw, from applying the view ahead of the pick that moved it
		local used, exited, st = run_ops(ops, r, before, card, pre_exit)
		take_update(r.view)
		voice(r, before, used, exited, ops)
		-- the rows follow the reply's view HERE, where it is taken in (never from the pack's tail timer), then the claim is cleaned up: the
		-- picked card is the row's own from this line on. Behind voice(): the cards the reply's stream creates are held for their effect animations
		-- by then (F.voice_reply), so this apply builds none of them early. A consumable USED from the pack is the one exception to
		-- "here": what its effect creates is drawn on the effect's effect animations, which play behind this reply (BB.pack_use), so its rows follow
		-- at its tail (which vanilla's wait holds behind this reply: BB.pack_tail).
		if not used then follow_view(r.view) end
		local rows = F.render.rows
		if st.claimed ~= nil and rows and rows.cleanup then rows.cleanup(st.claimed, true); st.claimed = nil end
		sc.optimistic[it.uid] = nil
		if pressed and pre_exit then
			-- the reply lands behind vanilla's wait (renderer queue_use_wait): the stream plays, the tail follows
			pre_exit.reply, pre_exit.accepted = r, true
			pre_exit.before = before
			land_press(pre_exit)
		end
	end, { e = e, card = card, label = "pickPackBySlot", optimistic = optimistic or nil,
		before = function(v) return v end,
		still_valid = function() return card.area == G.pack_cards or sc.optimistic[it.uid] ~= nil end,
		still_valid_started = function() return sc.optimistic[it.uid] ~= nil end, moved_on = function(r, rec) return F.moved_on_take_update(r, rec) end,
		start = optimistic and function()
			-- a take the server can only confirm: vanilla's use_card runs at the press (the flight and sounds), its tail events run
			-- behind it and ask the exit state for the stay-or-close answer (the pre view's: the last pick closes), which the reply
			-- only confirms (run_ops writes the same state).
			dest_area = it.type == "JOKER" and G.jokers or G.deck
			sc.optimistic[it.uid] = it.type == "JOKER" and "jokers" or "deck"
			M.stats.optimistic = M.stats.optimistic + 1
			pre_exit = new_exit(S.VIEW)
			if Core.closes_with_pick(S.VIEW) then pre_exit.close = 0.2 end
			-- what the call writes outside the card's own move, kept for a refusal (press_open's `saved`): the pack's slide-off offsets
			-- and vanilla's playing-card counter bump
			local bp = G.booster_pack and G.booster_pack.alignment and G.booster_pack.alignment.offset
			saved = { booster_pack = G.booster_pack, y = bp and bp.y, py = bp and bp.py, playing_card = G.playing_card }
			vanilla_use(card, pre_exit, it.uid, it.type == "JOKER" and "jokers" or nil)
		end or (pressed and function()
			dest_area = G.pack_cards
			sc.optimistic[it.uid] = "use"
			pre_exit = new_exit(S.VIEW)
			pre_exit.press, pre_exit.landed, pre_exit.accepted, pre_exit.refused, pre_exit.e = true, false, false, false, e
			local bp = G.booster_pack and G.booster_pack.alignment and G.booster_pack.alignment.offset
			saved = { booster_pack = G.booster_pack, y = bp and bp.y, py = bp and bp.py, playing_card = G.playing_card }
			vanilla_use(card, pre_exit, it.uid, nil)
		end) or nil,
		-- the ONE release of a consumable pick's wait on every way the record ends (action.lua cleanup; see render/use_action.lua): a pick
		-- accepted after native moved on (k never runs), a throw inside k, a stage / run drop, leaving
		-- The outcome is the REPLY's (cleaned_up(accepted, reply)): an accepted reply whose k never ran or was cut finishes as accepted
		-- (cut: the card dissolves, no stream, S.VIEW is the reply's); no reply (drop, leave) keeps the refused look.
		cleaned_up = function(accepted, r)
			if not (pre_exit and pressed) then return end
			if not pre_exit.accepted then
				if accepted then
					pre_exit.accepted, pre_exit.cut = true, true
					sc.optimistic[it.uid] = nil
					if type(r) == "table" and r.view then pcall(F.view_take_update, r.view) end
				else
					pre_exit.refused = true
				end
			end
			land_press(pre_exit)
		end,
		undo_press = function(r, why)
			if pre_exit and pressed then
				pre_exit.refused = true
				land_press(pre_exit)
			end
			if pre_exit then
				-- a refusal behind the tail is an ordinary state: the close was parked (BB.pack_close), so the pack is still open and the
				-- card goes back into it
				if pre_exit.ran then F.logln("[PACK] refused after the tail uid=" .. tostring(it.uid) .. " parked=" .. tostring(pre_exit.parked ~= nil)) end
				pre_exit.cancelled = true
				pre_exit.parked = nil
				-- the row writer's claim ends: the card is handed back for the move home below (no record, no rebuild)
				local rows = F.render.rows
				if pre_exit.claimed ~= nil and rows and rows.cleanup then rows.cleanup(pre_exit.claimed, false); pre_exit.claimed = nil end
			end
			if saved then
				-- the cancelled exit skips the close that would have brought the pack back: put its position and the counter back
				local off = saved.booster_pack and saved.booster_pack.alignment and saved.booster_pack.alignment.offset
				if off then off.y, off.py = saved.y, saved.py end
				G.playing_card = saved.playing_card
			end
			sc.optimistic[it.uid] = nil
			M.stats.reverts = M.stats.reverts + 1
			-- the card is back in the pack: the screen owns it again (the press released it when the card left)
			if W.SCREEN == sc then W.own(sc, card, it.uid, it.key or (tostring(it.rank) .. " of " .. tostring(it.suit))) end
			if pressed then
				-- vanilla's call took the card out of the pack row (card.area nil, no flight): it goes back in its slot
				card.from_area = nil
				if card.area == nil and G.pack_cards and G.pack_cards.emplace then pcall(G.pack_cards.emplace, G.pack_cards, card) end
			elseif rn and rn.move_card and dest_area then rn.move_card(dest_area, G.pack_cards, 100, "up", card) end
			refuse(e, "pick", r)
		end })
end

-- A skip is vanilla's own G.FUNCS.skip_booster AT THE PRESS (the player knows they skipped: the close is not a hidden result): it raises
-- skipping_booster (Red Card's words wait in vanilla's queue for the reply: lib/calc.lua press walk), then end_consumeable. The reply only
-- confirms it and lays what the reply adds (money, a chained pack). A refusal rebuilds the pack screen from the view.
--   CLASS: a close driven by the reply (the walk and the removals raised behind the reply's latency) instead of by the press.
local function press_skip(e, native)
	if F.action_held() then F.wait_notice(); if e then e.disable_button = nil end; return end
	if not S.CONN then return refuse(e, "skip", nil) end
	local jc = F.joker_calc
	local press_view = S.VIEW -- the view this press animates: the close and a refusal's rebuild are steps of this sequence
	F.action("skipPack", "", function(r, why, pre)
		local before = pre or S.VIEW
		if jc then jc.press_landed("skipping_booster", r.replay, r.view, before, r.events) end
		take_update(r.view)
		F.logln("skip pack -> server skipPack")
		F.logln("[PACK] skip " .. tostring(before and before.openPack and before.openPack.key))
		M.stats.skips = M.stats.skips + 1
		-- the close already ran at the press: only the ops the reply adds (a chained pack) are laid
		local ops = {}
		for _, o in ipairs(Core.animation_steps_skip(before, r.view)) do if o.op ~= "close" then ops[#ops + 1] = o end end
		run_ops(ops, r, before, nil)
		local rep = r
		local rest = jc and jc.without_owned(r)
		if rest then rep = setmetatable({ replay = rest.replay, events = rest.events }, { __index = r }) end
		voice(rep, before, false, nil, nil, true) -- the close ran at the press (vanilla's end_consumeable queued its hand return then): no blocking hand-off frame ahead of it
	end, { e = e, label = "skipPack", optimistic = true, before = function(v) return v end,
		start = function()
			if jc then jc.press_open("skipping_booster") end
			close_screen(1, function() native(e) end, nil, press_view)
			if jc then jc.press_closed("skipping_booster") end
		end,
		undo_press = function(r, why)
			-- refused (or no reply): the waiters say nothing; the screen the press tore down is rebuilt from the view the server holds
			if jc then jc.press_refused("skipping_booster") end
			if r and r.view then take_update(r.view) end
			local view = (r and r.view) or press_view
			ev("immediate", nil, function()
				if view and view.openPack ~= nil and S.VIEW == view and W.SCREEN == nil then reopen(view) end -- a newer view renders itself (sync.lua:153)
				return true
			end)
			refuse(e, "skip", r)
		end })
end

-- a shelf pack's open press: the action goes out with the pack's uid, the pack card flies to the table, the screen is built from the
-- reply's openPack. The price is eased by native's Card:open (fed Core.open_cost of the PRE view: its juice + ease_dollars effect animation), so the
-- player's cleanup is measured from the pre view less that price (Animation steps.pre_eased): one ease for one open.
--   CLASS: a second money author for the open (a mod ease beside native's effect animation): the cleanup baseline already holds the price.
-- Native's use_card never runs, so the two counters it writes for a shelf pack (button_callbacks.lua:2285-2288 used_packs,
-- cards_purchased) are written here, once, from the same press.
-- W.open_pend = { card, cost?, picks?, run?, opened?, paid? }: a shelf open between its press and the screen (see BB.pack_open); the state is packs.lua's
local function press_open(e, card)
	if F.action_held() then F.wait_notice(); if e then e.disable_button = nil end; return end
	if not S.CONN then return refuse(e, "open", nil) end
	local idx = card.slatro_pack_index
	local row = S.VIEW and S.VIEW.packs and S.VIEW.packs[idx + 1]
	local extra = ',"index":' .. tostring(idx)
	if row and row.uid ~= nil then extra = extra .. ',"uid":"' .. tostring(row.uid) .. '"' end
	local rn = renderer()
	local saved
	W.open_pend = nil
	F.action("openPack", extra, function(r, why, pre)
		if not (r and r.accepted and r.view and r.view.openPack) then
			pcall(F.revive_shop_buttons, card)
			return refuse(e, "open", r)
		end
		local before = pre or S.VIEW
		take_update(r.view)
		F.logln("openPack -> server opened " .. tostring(r.view.openPack.key))
		local cost = Core.open_cost(before, idx)
		-- the jokers that react to the open (Hallucination) answer from vanilla's own walk inside Card:open: the player leaves their entries
		-- (claimed BEFORE the screen is built: the explode event that raises the walk is waiting for exactly this)
		local rep = r
		local jc = F.joker_calc
		local made = jc and jc.claim and jc.claim("open_booster", r.replay) or {}
		if #made > 0 then
			W.OPEN_WALK = { replay = r.replay, view = r.view, before = before, events = r.events }
			F.wait_for_animation_creates(made)
			local rest = jc.without_owned(r)
			rep = setmetatable({ replay = rest.replay, events = rest.events }, { __index = r })
		end
		-- vanilla's use_card ran Card:open at the PRESS (BB.pack_open, the use_open gate); its explode event waits for this reply (HOLD), so
		-- the screen is built now and the wait released. An open the press did not start (its gate never ran) opens here, once.
		local pend = W.open_pend ~= nil and W.open_pend.card == card and W.open_pend or nil
		local early = pend ~= nil and pend.opened == true
		local paid_at_press = pend ~= nil and pend.paid == true -- native's charge line already ran at the press (even if that open then raised)
		W.open_pend = nil
		-- The price is eased by native's own charge line (Card:open asks BB.charge, lovely packs.charge); the reply is then voiced from the
		-- pre view less that price (Animation steps.pre_eased). When native's line did not run (no screen was opened, the open raised
		-- before it) the baseline is the pre view, so the reply's normal money voicing eases the price: once, never twice, never missing.
		--   CLASS: a second money author for the open (a mod ease beside native's effect animation).
		local function voice_after(paid)
			voice(rep, paid and ShopDiff.pre_eased(before, -cost) or before, false, nil, nil, early)
		end
		-- Returns whether native's charge line ran, or nil when the open waits behind a close in flight: its waiter calls voice_after itself,
		-- with what the open really did (open_screen's on_paid), so the price is voiced once whatever the deferred open then does.
		local function run()
			local _, paid = open_screen(r.view, card, paid_at_press and 0 or cost, (not paid_at_press) and voice_after or nil)
			if early and W.HOLD and W.HOLD.card == card and W.HOLD.state == "wait" then W.HOLD.state = "go" end -- the screen was already up: let the pack explode
			if paid_at_press then return true end
			if paid == nil then return nil end
			return paid == true
		end
		local function voice_run() local paid = run(); if paid ~= nil then voice_after(paid) end end
		if early then voice_run() else ev("immediate", nil, function() voice_run(); return true end) end
	end, { e = e, label = "openPack", before = function(v) return v end,
		-- no press frame: the pack's juice is native Card:open's own effect_animation (0.2 after the open, with the money ease), played once
		-- vanilla's shelf open IS G.FUNCS.use_card (its Booster branch: delay(0.1), the used_packs / cards_purchased counters, draw_card to the
		-- table MUTED, then Card:open), CALLED AT THE PRESS: the pack's departure AND its Card:open (sounds, state change, money effect animation, the
		-- pack UI) are vanilla's, in the press frame; lovely packs.use_open runs Card:open through BB.pack_open, and packs.open_wait holds
		-- only the explode event (the contents) for the reply (open_screen builds the screen then).
		--   CLASS: an open that waited for the reply before its native start, adding the network time to an effect_animation vanilla plays at once.
		start = function()
			local gg = G.GAME
			local pos = card.ability and card.ability.booster_pos
			local used = gg and gg.current_round and gg.current_round.used_packs
			local cp = gg and gg.round_scores and gg.round_scores.cards_purchased
			W.open_pend = { card = card, cost = Core.open_cost(S.VIEW, idx), picks = row and row.choose ~= nil and Core.choices(row.choose) or nil }
			saved = { state = G.STATE, pos = pos, used = used and pos and used[pos], amt = cp and cp.amt }
			vanilla_use(card, nil)
		end,
		still_valid = function() return card.area == G.shop_booster end,
		-- the open is still this press's while its pending record stands; where the card sits is vanilla's animation (delay(0.1), then the
		-- draw to the table), which a fast reply effect animations
		--   CLASS: native state as decision input (the card's area asked whether the press is still live): the module's own record answers.
		still_valid_started = function() return S.ONLINE == true and W.open_pend ~= nil and W.open_pend.card == card end, moved_on = function(r, rec) return F.moved_on_take_update(r, rec) end,
		-- a refused open puts back what vanilla's call wrote: the state, the shelf slot, the purchase tally and the shop slide, then the pack
		-- returns to its shelf (the same move back an optimistic pick makes)
		undo_press = function(r, why)
			local gg = G.GAME
			local started = W.open_pend ~= nil and W.open_pend.card == card and W.open_pend.opened == true
			local cost = W.open_pend and W.open_pend.cost or 0
			W.open_pend = nil
			if started then
				-- native's Card:open ran at the press. It has started: stop_use, the opening / hover flags, SMODS.OPENED_BOOSTER, the state
				-- change, the price's juice + ease effect animation, the pack UI (built by update_pack one frame on) and the explode event waiting on this
				-- reply. The explode is cancelled (the pack never opens: no create loop, no walk), the deal waiter is released the same way
				-- (HOLD), the flags go back, the price is given back (native's ease ran or will run: +cost nets it out, and the view's money
				-- is written when it is over), and a pack UI that was built leaves by vanilla's own end_consumeable.
				--   CLASS: a native start with no way back: every thing Card:open starts has its undo here, from the refusal's own view.
				if W.HOLD and W.HOLD.card == card then W.HOLD.state = "cancel" end
				W.OPEN_WALK = nil
				card.opening = nil
				if card.states and card.states.hover then card.states.hover.can = true end
				if SMODS then SMODS.OPENED_BOOSTER = nil end
				if gg then gg.pack_choices = nil end
				if cost > 0 and rawget(_G, "ease_dollars") ~= nil then pcall(ease_dollars, cost) end
				local want = (r and r.view and tonumber(r.view.money)) or (S.VIEW and tonumber(S.VIEW.money))
				if want ~= nil then
					ev("immediate", nil, function()
						if G.GAME and G.GAME.dollars ~= want then G.GAME.dollars = want end
						return true
					end, { blocking = false, blockable = false })
				end
				if G.booster_pack ~= nil and not W.CLOSING then
					-- the UI is up: vanilla's close takes it down and slides the screen behind back (state from the view's phase)
					if r and r.view then F.view_take_update(r.view) end
					close_screen(1, nil, r ~= nil, (r and r.view) or S.VIEW)
					saved = nil
				else
					G.STATE_COMPLETE = true
				end
			end
			if saved then
				G.STATE = saved.state
				G.TAROT_INTERRUPT = nil
				if gg then gg.PACK_INTERRUPT = nil end
				local used = gg and gg.current_round and gg.current_round.used_packs
				if used and saved.pos then used[saved.pos] = saved.used end
				local cp = gg and gg.round_scores and gg.round_scores.cards_purchased
				if cp and saved.amt ~= nil then cp.amt = saved.amt end
				if G.shop and G.shop.alignment.offset.py then G.shop.alignment.offset.y = G.shop.alignment.offset.py; G.shop.alignment.offset.py = nil end
			end
			if rn and rn.move_card and (card.area == G.play or card.area == nil) then rn.move_card(G.play, G.shop_booster, 100, "up", card, { mute = true }) end
			pcall(F.revive_shop_buttons, card)
			refuse(e, "open", r)
		end })
end

W.press_pick, W.press_skip, W.press_open = press_pick, press_skip, press_open
end
