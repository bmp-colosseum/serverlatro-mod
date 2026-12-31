-- Part of lib/render/renderer.lua: the draw pile count and the cards still arriving on it.
return function(S, F, ctx, M, W)
local log = ctx.log
local Core, ScreenAreas = W.Core, W.ScreenAreas
local native_uids = W.native_uids

-- Module-private pile state, reset on leave through the renderer's one ctx.on_leave (W.resets).
local deck_arriving = {}
local pile_total = nil -- the view's deck size, the one source of the deck HUD total (M.set_pile_total; reset on leave)
W.resets[#W.resets + 1] = function() deck_arriving = {}; pile_total = nil end

-- The draw pile's end card, popped as the pile's COUNT only (CardArea:remove_card would call check_for_unlock{modify_deck}). Its
-- identity is never read and it is never restamped: it is retired from the game without Card:remove (whose remove_from_deck can
-- run an in-blind set_blind). Returns true when a pool card was spent.
local function spend_pool_card()
	local d = G.deck
	if not (d and d.cards and #d.cards > 0) then return false end
	-- the pile's end card that is not a row built for a queued draw (a refill queues all its rows at once, so a later row's setup runs
	-- while an earlier built card still waits on the pile for its draw event). The skip keys on drawing[uid], a module table that
	-- resets on leave and at the start of a deal, so a cleared event queue never strands a pile card as unspendable.
	local n
	for i = #d.cards, 1, -1 do
		local mark = d.cards[i].slatro_drawing
		if not (mark and W.drawing[mark]) then n = i; break end
	end
	if not n then return false end
	local card = d.cards[n]
	pcall(function() card:remove_from_area() end)
	table.remove(d.cards, n)
	if d.set_ranks then d:set_ranks() end
	-- Card:remove's body minus remove_from_deck (a spent pool card was never "in the deck" as a decision: nothing to undo)
	pcall(function()
		card.removed = true
		if G.playing_cards then
			for k, v in ipairs(G.playing_cards) do if v == card then table.remove(G.playing_cards, k); break end end
			for k, v in ipairs(G.playing_cards) do v.playing_card = k end
		end
		if card.children then remove_all(card.children) end
		for k, v in pairs(G.I.CARD) do if v == card then table.remove(G.I.CARD, k) end end
		Moveable.remove(card)
	end)
	return true
end

-- A plain pool card for the draw pile's COUNT (the Card constructor, like build_card; never create_playing_card, so no unlock
-- check, no materialize roll; never emplace, whose check_for_unlock{modify_deck} is not a render). It carries no identity: every
-- card the player sees is built from a view row at the deal. Returns true when a card was added.
local function pile_ready(d)
	return Card and G.P_CARDS and G.P_CENTERS and d and d.cards and d.T
end

-- One pool card onto the pile's far end, no re-ranking and no align: the shared body of the one-card add and the run start's batch.
-- The mark `slatro_pile` says "built from a count" (no identity of its own: Ace of Spades is only the constructor's blank).
local function make_pool_card(d)
	G.playing_card = (G.playing_card and G.playing_card + 1) or 1
	local made = Card(d.T.x, d.T.y, G.CARD_W, G.CARD_H, G.P_CARDS.S_A, G.P_CENTERS.c_base, F.card_params({ playing_card = G.playing_card }))
	made.slatro_pile = true
	if G.playing_cards then table.insert(G.playing_cards, made) end
	made.facing, made.sprite_facing = "back", "back"
	table.insert(d.cards, 1, made)
	made:set_card_area(d)
	return made
end

local function add_pool_card()
	local d = G.deck
	if not pile_ready(d) then return false end
	local made
	local ok = pcall(function()
		made = make_pool_card(d)
		if d.set_ranks then d:set_ranks() end
		if d.align_cards then d:align_cards() end
	end)
	return ok and made ~= nil
end

-- THE DRAW PILE'S COUNT, the one writer (D6a2). A function of the taken in VIEW
-- alone, with no timer and no native stage:
--   round (BLIND_ACTIVE)  pile = view.remaining + the view's hand rows the native hand has no card for yet. Those rows are dealt by
--                         M.deal, one pool card spent per dealt card, so the pile is already "remaining" once the deal has run and
--                         still the full count before it: the same target at every moment of the deal, whatever order the view and
--                         the deal arrive in.
--   shop / blind select   pile = the deck the server holds (#view.deckCards): the round returned its cards, a bought playing card or a
--                         pack pick grew the deck; minus the cards of that deck a pack's hand still holds (vanilla's close returns them).
--   anything else         left alone: the round-end and run-end scenes and an open pack own their own piles, PvP waits hold a hand.
--   a card on its way     a card a joker made into the deck (M.deck_arriving) is in the round view's count but not on the pile until
--                         vanilla's draw lands it: the round target leaves its place free (the select-screen view before the reply never
--                         counted it; a shop view comes after every landing, so a mark stranded by a cleared queue dies there).
-- The HUD total ("#pile / display_slots", cardarea.lua:326-328) is the deck size in every owned phase, written HERE and nowhere else: vanilla's
-- own per-frame write (CardArea:update, cardarea.lua:302-305: card_limit = #G.playing_cards, from native card objects) is switched off at its
-- source while the mod is online (lovely/deck.toml deck.total_writer). It wrote a second copy of the number a frame behind the pile this
-- function grows, so a pile that grew in a frame showed more cards than the total ("63/62"). The write goes through the setter (the mod the
-- SMODS handle_card_limit folds into the total) AND the two fields the HUD and the getter read, so it holds in the same frame the pile moves.
--   CLASS: the deck counter's numbers had two writers (vanilla's from native card objects, the mod's from the view); the view is the only one.

function M.set_pile_total(n)
	local cfg = G and G.deck and G.deck.config
	if not (cfg and type(n) == "number") then return false end
	pile_total = n
	cfg.card_limit = n
	local lim = cfg.card_limits
	if type(lim) == "table" then lim.total_slots, lim.display_slots = n, n end
	return true
end

-- THE RUN START'S PILE (lovely/run.toml run.deck_build): vanilla's Game:start_run builds its deck here from the server's count, n pool cards
-- on the empty draw pile, instead of 52 native cards the view would then override. The batch is ranked and aligned once; the HUD total is the
-- count. Returns how many cards stand on the pile (n when every card was built).
--   CLASS: native built a deck (identities, Erratic roll, sort) on a path the server owns, and the mod overwrote it afterwards.
function M.build_pile(n)
	local d = G and G.deck
	if not (pile_ready(d) and type(n) == "number" and n >= 1) then return 0 end
	local made = 0
	for _ = 1, n do
		local ok = pcall(make_pool_card, d)
		if not ok then break end
		made = made + 1
	end
	if d.set_ranks then pcall(d.set_ranks, d) end
	if d.align_cards then pcall(d.align_cards, d) end
	M.set_pile_total(made)
	return made
end

-- The HUD total as SMODS' handle_card_limit leaves it for the deck (base + mod), answered from the view's size. A card the player's press
-- already moved onto the pile (an optimistic pack pick: vanilla's use_card flies it at the press, the reply confirms it) is on the pile
-- before the view that counts it is taken in: the total counts it from the frame it lands, so the pile never shows past it.
local function answer_deck_total(deck)
	local lim = deck.config and deck.config.card_limits
	if not (pile_total and type(lim) == "table") then return end
	local n = math.max(pile_total, #deck.cards)
	lim.total_slots, lim.display_slots = n, n
end

-- Reading #G.deck.cards and the hand's uids is a fix the screen after the reply read (how many pool cards to spend or add), never a decision about whether or when.
-- Returns true when the pile matches its target.
function M.sync_pile(view)
	view = view or S.VIEW
	-- a live run, not only an online one: the opening view fills a pile the run start could not build (lib/hooks/run.lua apply_open)
	if not (S.ONLINE and type(view) == "table" and G and G.deck and G.deck.cards) then return false end
	local who = ScreenAreas.phase_screen_area(view)
	local comp = view.deckCards
	local full = type(comp) == "table" and #comp > 0 and #comp or nil
	local target
	if who == "round" then
		if type(view.remaining) ~= "number" then return false end
		local animation_steps = Core.deal_diff(type(view.hand) == "table" and view.hand or {}, native_uids(), W.undrawn_uids())
		local arriving = 0
		for _ in pairs(deck_arriving) do arriving = arriving + 1 end
		target = view.remaining + #animation_steps.add - arriving
	elseif who == "shop" or who == "blind_select" then
		if who == "shop" then deck_arriving = {} end
		-- a pack that showed the hand (Arcana / Spectral) holds cards of this deck in the hand until vanilla's own close (end_consumeable)
		-- flies them back onto the pile. The view counts them in the deck from the reply of the last pick, which is taken in BEFORE that
		-- close starts, so the pile's share of the deck is the deck minus the cards still standing in the hand: the same number before,
		-- during and after the close (draw_card moves a card from the hand to the pile in one event), with no "is a pack closing" question.
		-- With no hand (every other shop / select moment) this is the full deck. A fix the screen after the reply read of how many, like the round's native_uids().
		--   CLASS: the pile was filled to the view's count while cards the view already counts stood elsewhere (the hand) and were then
		--   returned to it: two writers of the pile's count ("61/61" at the close, then "60, back to 52" at the last pick's reply). Second
		--   bite: the first fix held the pile only while the close was in flight (a flag), and the reply lands before the close begins.
		if full then target = math.max(0, full - #native_uids()) end
	end
	if full and who ~= nil and who ~= "roundend" and who ~= "run_end" and G.deck.config then
		M.set_pile_total(full)
	end
	if target == nil then return false end
	local have = #G.deck.cards
	if have > target then
		for _ = 1, have - target do if not spend_pool_card() then break end end
	elseif have < target then
		for _ = 1, target - have do if not add_pool_card() then break end end
	end
	return #G.deck.cards == target
end

-- A card made into the deck is on its way (called by lib/calc.lua when it stands in G.play): the pile gives up its place now, against the
-- view of the reply that made it (the taken in view may still be the select screen's while that reply's stream plays).
function M.deck_arriving(uid, view)
	if uid == nil then return false end
	deck_arriving[uid] = true
	return M.sync_pile(view)
end

-- ...and it has landed on the pile (queued behind vanilla's draw_card): the pile holds it, nothing to add or spend.
function M.deck_arrived(uid)
	if uid ~= nil then deck_arriving[uid] = nil end
end

W.spend_pool_card = spend_pool_card
W.answer_deck_total = answer_deck_total
end
