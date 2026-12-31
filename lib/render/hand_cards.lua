-- Part of lib/render/renderer.lua: builds, moves and rebuilds the cards in your hand from the server's rows.
-- The only code that writes card identities into the hand.
--
-- Technical notes:
-- Covers build_card, move_card, the discard walk, and M.rebuild / M.convert_in_place / M.sync_hand: the only writers of the native hand's
-- card identities. Loaded by renderer.lua (called with S, F, ctx, M, W). Never decides from native state; the view's rows are the truth.
return function(S, F, ctx, M, W)
local log = ctx.log
local Core, messages = W.Core, W.messages
local native_uids, find_hand_card, at_hand_state = W.native_uids, W.find_hand_card, W.at_hand_state

-- The hand renderer's RECORD of the playing cards it drew (build_card), taken in (convert_in_place) or had made for it (F.hand_create): a weak set, so a freed card
-- leaves it by itself. It holds no uid (F.hand_restamp rewrites slatro_uid): the owner (deal.lua M.cleanup_full) reads the card's own stamp and judges only a card this record holds, by uid against the
-- view's hand, never from the card's centre / edition / base. A card the record does not hold is not this renderer's to clean.
local DRAWN = setmetatable({}, { __mode = "k" })
function M.record_drawn(card) if type(card) == "table" then DRAWN[card] = true end end
function M.is_drawn(card) return DRAWN[card] == true end
function M.forget_drawn(card) DRAWN[card] = nil end

-- The server's permanent bonuses written into the native render fields the tooltip reads (ability.perma_bonus / perma_mult), for ANY card
-- the view states them on. Render target only: the score count-up is the server steps's. The values are also stamped on the card
-- (slatro_perma_*) so a rebuild from a partial row keeps them. `f` = Core.stamp_fields output.
local function write_perma(card, f)
	if not (card and card.ability and f) then return end
	for field, v in pairs(Core.perma_writes(f)) do card.ability[field] = v end
	if f.perma_chips ~= nil then card.slatro_perma_chips = f.perma_chips end
	if f.perma_mult ~= nil then card.slatro_perma_mult = f.perma_mult end
end
M.write_perma = write_perma
function M.write_perma_row(card, row) write_perma(card, Core.stamp_fields(row)) end

-- A FRESH native card from one server hand row (the Card:load way: constructor + data, nothing applied to a live card). The constructor
-- runs set_base / set_ability with initial=true on a card with no base yet, which SMODS does not announce (overrides.lua set_base fires
-- change_rank only for a card that already has a base). Seal and edition go through their setters BEFORE the card is in any area
-- (silent, no area, so no calculate); debuff / forced / facing are data. Returns the card or nil.
local function build_card(sc, opts)
	local f = Core.stamp_fields(sc)
	if not (Card and G and G.P_CARDS and G.P_CENTERS and G.deck) then return nil end
	local key = (not f.face_down and messages.card_key({ rank = f.rank, suit = f.suit })) or "S_A"
	local front = G.P_CARDS[key] or G.P_CARDS.S_A
	local center = G.P_CENTERS[messages.enhancement_center(f.enhancement)] or G.P_CENTERS.c_base
	local made
	local ok, err = pcall(function()
		G.playing_card = (G.playing_card and G.playing_card + 1) or 1
		made = Card(G.deck.T.x, G.deck.T.y, G.CARD_W, G.CARD_H, front, center, F.card_params({ playing_card = G.playing_card }))
		if G.playing_cards then table.insert(G.playing_cards, made) end
		-- a deck card (dealt, or made by a joker / consumable): vanilla has no create path that dresses a playing card audibly outside a pack
		-- (create_playing_card sets none; copy_card's setters are silent, common_events.lua:2157). Certificate's seal is its own effect_animation (lib/calc.lua).
		messages.dress(made, "laid", messages.seal_name(f.seal), messages.edition_table(f.edition))
		F.card_dressed(made)
		write_perma(made, f)
		if f.debuffed then made.debuff = true end
		-- a DEALT card is stamped forced (slatro_forced, below) but not flagged: vanilla flags and lights its Bell card once, at the end of the
		-- deal, in Blind:drawn_to_hand (blind.lua:626-633, the lovely patch run.bell_forced picks the server's card)
		if f.forced and made.ability and not (opts and opts.dealt) then made.ability.forced_selection = true end
	end)
	if not ok then log.warn("[RENDERER] build_card failed: " .. tostring(err)); return nil end
	made.slatro_uid = f.uid
	M.record_drawn(made)
	made.slatro_rank, made.slatro_suit = f.rank, f.suit
	made.slatro_enh, made.slatro_seal, made.slatro_edition = f.enhancement, f.seal, f.edition
	made.slatro_fd, made.slatro_forced, made.slatro_debuff = f.face_down, f.forced, f.debuffed
	made.slatro_stamped = not f.face_down
	return made
end
M.build_card = build_card

-- one card from an area to another through VANILLA draw_card (common_events.lua:386: the event cadence, the card1 sound, the vibration, the
-- flip on arrival). draw_card's two deciders are switched off at their source while the mod is online (the Blind:stay_flipped fork
-- gate answered by the stay_flipped add-on below, and the flipped_cards roll in lovely/round.toml): a card faces the way the server's row
-- says. `opts` = { delay, mute, vol, stay_flipped }. Returns false when there is no draw_card (a bare spec rig that installs none): the move is
-- vanilla's alone, there is no second hand-written one (the old fallback re-typed remove_card + emplace in one event: no vanilla counterpart).
local function move_card(from, to, pct, dir, card, opts)
	opts = opts or {}
	if not draw_card then return false end -- the global itself (nil on a bare spec rig): no local alias of it, the line below is the one call
	draw_card(from, to, pct, dir, opts.sort == true, card, opts.delay, opts.mute, opts.stay_flipped, opts.vol)
	return true
end

M.move_card = move_card

-- The ONE hand -> discard mover for a discard the server decided (the player's discard steps, The Hook's targets): move_card while
-- the renderer owns the round (no Blind:stay_flipped query, no SMODS stay_flipped context, no flip roll), native draw_card otherwise.
-- The per-card discard walk (vanilla's loop, state_events.lua:399-428: that card's jokers are asked, then its draw_card is queued). A card with a
-- walk pending raises vanilla's `discard` context for it just BEFORE its own move, so its callouts sit between the cards' trips exactly as in vanilla.
local PENDING_WALK = setmetatable({}, { __mode = "k" })
-- A card's pending walk runs ONCE, at the first of its ops in the stream: the jokers' `discard` callouts for it come ahead of the card's own seal
-- create (the measured SMODS vanilla queue: Hit the Road's effect animation, then Purple Seal's create and "+1 Tarot"), the player's materialize op asks for it.
function M.run_discard_walk(card)
	local walk = card and PENDING_WALK[card]
	if walk then PENDING_WALK[card] = nil; walk() end
end
function M.discard_card(card, pct)
	if not (card and G and G.hand and G.discard) then return false end
	M.run_discard_walk(card)
	return move_card(G.hand, G.discard, pct or 100, "down", card) -- the same vanilla draw_card call whether or not the renderer owns the round: its deciders are gated at their source (online only)
end

-- ---- fresh-card rebuild + the hand sync (the only writers of the native hand's identities) ------------------------------------

-- A held card whose identity the server changed (Strength / Sigil / Ouija / Death / a Tarot conversion, an edition or seal change) is
-- REPLACED by a fresh card of the same uid built from the row (build_card, the Card:load way), at the same slot: the hand screen fixer's
-- tool for a view-vs-native identity diff (a conversion goes through convert_in_place instead), never a positional assignment. `sc` may be a partial row (a restamp op's delta
-- over the card's stamp); the debuff / forced state it does not mention is the old card's. The fresh card takes the old one's place and
-- facing (a conversion's flip effect animation is mid-flight). Returns the new card, or nil (the old card stays) when it cannot be built.
function M.rebuild(old, sc)
	if not (old and sc and G.hand and G.hand.cards) then return nil end
	local row = Core.rebuild_row(sc, { debuffed = old.slatro_debuff, forced = old.slatro_forced, faceDown = old.slatro_fd,
		permaChips = old.slatro_perma_chips, permaMult = old.slatro_perma_mult })
	row.uid = row.uid or old.slatro_uid
	local idx
	for i, c in ipairs(G.hand.cards) do if c == old then idx = i; break end end
	if not idx then return nil end
	local new = build_card(row)
	if not new then log.warn("[RENDERER] rebuild: could not build the card for " .. tostring(row.uid)); return nil end
	if new.states then new.states.visible = true end
	-- the fresh card starts where the old one stands: vanilla's Card:hard_set_T (card.lua:4625) sets T and the sprites' T, the VT follows
	if old.T and new.hard_set_T then pcall(new.hard_set_T, new, old.T.x, old.T.y) end
	if old.VT and new.VT then new.VT.x, new.VT.y = old.VT.x, old.VT.y end
	pcall(function() if old.highlighted and G.hand.remove_from_highlighted then G.hand:remove_from_highlighted(old, true) end end)
	old.from_quantum = true -- a retired copy, not a real removal: no in-blind set_blind re-decision
	pcall(function() old:remove() end) -- vanilla's Card:remove takes the card out of its own area first (card.lua:5137 self.area:remove_card(self))
	G.hand:emplace(new)
	local cards = G.hand.cards
	if cards[#cards] == new and idx < #cards then table.remove(cards); table.insert(cards, idx, new) end
	if old.facing ~= nil then new.facing = old.facing end
	if old.sprite_facing ~= nil then new.sprite_facing = old.sprite_facing end
	if G.hand.set_ranks then pcall(function() G.hand:set_ranks() end) end
	if G.hand.align_cards then pcall(function() G.hand:align_cards() end) end
	M.stats.rebuilds = (M.stats.rebuilds or 0) + 1
	return new
end

-- A CONVERSION of a held card (a Tarot / Aura / seal Spectral the server answered: Chariot, Death, Strength, Sun...): the server's row is applied
-- to the SAME native card through vanilla's own mutators, as use_consumeable does inside its face-down event (card.lua:1427-1470):
-- set_base for a rank / suit change (Strength's call; change_suit and Death's copy_card end in the same one), set_ability with the row's
-- enhancement center, set_seal, set_edition. The card keeps its object, its highlight, its flip pinch and its shader time, so nothing pops
-- when it flips back. `sc` is the row the conversion animation steps carries (a whole hand row, or the delta over the card's own stamp merged by the
-- caller). The debuff flag is the server's word written last as data (set_base re-runs native's verdict; set_debuff would too). Facing is
-- never written: the flip effect animations own it. Returns the card, or nil when it is not a live native card.
function M.convert_in_place(card, sc)
	if not (card and sc and card.set_base and G and G.P_CARDS and G.P_CENTERS) then return nil end
	local row = Core.rebuild_row(sc, { debuffed = card.slatro_debuff, forced = card.slatro_forced, faceDown = card.slatro_fd,
		permaChips = card.slatro_perma_chips, permaMult = card.slatro_perma_mult })
	row.uid = row.uid or card.slatro_uid
	local f = Core.stamp_fields(row)
	local need = Core.conversion_changes({ rank = card.slatro_rank, suit = card.slatro_suit, enhancement = card.slatro_enh,
		edition = card.slatro_edition, seal = card.slatro_seal, stamped = card.slatro_stamped }, f)
	local keep_base, keep_enh = false, false
	if need.base then
		local key = messages.card_key({ rank = f.rank, suit = f.suit })
		if key and G.P_CARDS[key] then card:set_base(G.P_CARDS[key])
		else
			keep_base = true
			log.warn("[RENDERER] convert_in_place: no G.P_CARDS front for " .. tostring(f.rank) .. "/" .. tostring(f.suit) .. " (" .. tostring(f.uid) .. "); rank/suit stamp kept")
		end
	end
	if need.ability and card.set_ability then
		local center = G.P_CENTERS[messages.enhancement_center(f.enhancement)]
		if center then
			-- set_ability queues an in-blind set_blind(nil, true) re-decision per call (card.lua:641/:698) unless the card is from_quantum
			-- (smods lovely/fixes.toml:427): the server owns the debuffs, and a conversion is not a card leaving
			local was_quantum = card.from_quantum
			card.from_quantum = true
			card:set_ability(center)
			card.from_quantum = was_quantum
		else
			keep_enh = true
			log.warn("[RENDERER] convert_in_place: no G.P_CENTERS center for " .. tostring(f.enhancement) .. " (" .. tostring(f.uid) .. "); enhancement stamp kept")
		end
	end
	if need.seal and card.set_seal then
		local want = messages.seal_name(f.seal)
		if want or card.seal then card:set_seal(want, true, true) end
	end
	if need.edition and card.set_edition then
		local want = messages.edition_table(f.edition)
		if want or card.edition then card:set_edition(want, true, true) end
	end
	if (card.debuff == true) ~= f.debuffed then card.debuff = f.debuffed end
	write_perma(card, f) -- written after the mutators so the server's value is the last word and wins whatever they did to ability (SMODS' set_ability keeps perma_bonus; a bare one may not)
	-- the forced state is the row's too (Death copying the Cerulean Bell card: the server ORs the source's forcedSelected;
	-- vanilla's copy_card copies ability.forced_selection, common_events.lua:2526-2532), written as data so unhighlight_all keeps it raised
	if card.ability and (card.ability.forced_selection == true) ~= (f.forced == true) then card.ability.forced_selection = f.forced or nil end
	card.slatro_uid = f.uid
	M.record_drawn(card)
	if not keep_base then card.slatro_rank, card.slatro_suit = f.rank, f.suit end
	if not keep_enh then card.slatro_enh = f.enhancement end
	card.slatro_seal, card.slatro_edition = f.seal, f.edition
	card.slatro_fd, card.slatro_forced, card.slatro_debuff = f.face_down, f.forced, f.debuffed
	card.slatro_stamped = not f.face_down
	M.stats.in_place = (M.stats.in_place or 0) + 1
	return card
end

-- The native hand follows the VIEW's rows by uid (the one hand screen fixer while the renderer owns the round; hooks/hand.lua
-- F.render_hand hands over to it): a held uid whose identity differs is rebuilt, a uid the view dropped dissolves, a debuff flag is
-- the row's, and a row the native hand lacks is added ONLY when the screen is at rest (no play in flight: the deal owns that case).
function M.sync_hand(rows)
	if not (G.hand and G.hand.cards) then return end
	rows = rows or {}
	local inflight = S.INFLIGHT_UIDS or {}
	local nat = {}
	for _, c in ipairs(G.hand.cards) do
		if c.slatro_uid ~= nil and not c.slatro_dissolving then
			nat[#nat + 1] = { uid = c.slatro_uid, rank = c.slatro_rank, suit = c.slatro_suit, enhancement = c.slatro_enh,
				edition = c.slatro_edition, seal = c.slatro_seal }
		end
	end
	for _, row in ipairs(Core.rebuild_rows(rows, nat, inflight)) do
		local c = find_hand_card(row.uid)
		if c then M.rebuild(c, row) end
	end
	for _, row in ipairs(rows) do
		local c = row.uid ~= nil and not inflight[row.uid] and find_hand_card(row.uid) or nil
		if c then write_perma(c, Core.stamp_fields(row)) end -- every held card shows the view's permanent bonuses (Hiker's chips)
		if c and (c.debuff == true) ~= (row.debuffed == true) then
			c.debuff = row.debuffed == true -- a render-target write of the server's word (no set_debuff: it re-runs native's verdict)
			c.slatro_debuff = row.debuffed == true
		end
	end
	local at_rest = at_hand_state() and not S.PENDING_PLAY and next(inflight) == nil
	-- the rows the pile does not give a card for (in flight, and the cards the blind's entry creates into the hand): the ONE set the deal and
	-- the pile's target read (deal.lua undrawn_uids), never a third reading
	--   CLASS: a third reader of "which hand rows are drawn from the pile": a resting-hand sync drew the Certificate card from the pile as an
	--   ordinary draw before the walk made it, so it popped in as if dealt.
	local animation_steps = Core.deal_diff(rows, native_uids(), W.undrawn_uids())
	for _, uid in ipairs(animation_steps.drop) do
		local c = find_hand_card(uid)
		if c then F.hand_remove(c, "renderer: the server's hand no longer holds it") end
	end
	if at_rest then
		-- a refill of the resting hand draws like the deal does (vanilla draw_card: pile -> hand, face-down out, flip in): every row staged
		-- and queued at once by the same M.queue_draws (a row already drawing is skipped: a second sync never queues it twice)
		local todo = {}
		for _, sc in ipairs(animation_steps.add) do
			if not find_hand_card(sc.uid) and not W.drawing[sc.uid] then todo[#todo + 1] = sc end
		end
		if #todo > 0 then M.queue_draws(todo, {}, nil, nil) end
	end
end

W.build_card, W.move_card, W.PENDING_WALK = build_card, move_card, PENDING_WALK
end
