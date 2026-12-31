-- Part of lib/render/shop.lua: builds one shelf card from one server row. Never rolls anything.
--
-- Technical notes:
-- Covers one shelf card made from one view row (a Card built straight from the row's key, plus SMODS' voucher and booster builders). Loaded by
-- shop.lua (called with S, F, ctx, M, W); the shelf sync and the reroll's create_card_for_shop add-on call it. Never rolls anything and never reads
-- native state: the row is the truth. No native create_card / create_card_for_shop runs for a row (spec: render_shop_press_spec.lua section 11).
return function(S, F, ctx, M, W)
local log = ctx.log
local messages, lay = W.messages, W.lay

-- ---- fresh builds ------------------------------------------------------------------------------------------------------------------

local SHOP_SUIT = { s = "S", h = "H", c = "C", d = "D" }
-- a PLAYING_CARD row's key (rank char, lowercase suit char, optional [ENHANCEMENT] and {EDITION}) -> the native pieces; pure
local function shop_card_parts(row)
	local key = row and row.key
	if type(key) ~= "string" then return nil end
	local r, su, rest = key:match("^([2-9TJQKA])([shcd])(.*)$")
	if not r then return nil end
	local enh, ed = rest:match("%[(%u+)%]"), rest:match("{(%u+)}")
	return { front = SHOP_SUIT[su] .. "_" .. r, center = messages.enhancement_center(enh), edition = ed or row.edition }
end

-- ---- the main shelf: a Card built from the server's row ----------------------------------------------------------------------------
-- The row IS the card: its key picks the center, its face (a playing card) the front, its stickers + edition are applied once, the price is the
-- server's. Nothing is polled: vanilla's create_card_for_shop / create_card (type poll, soul / pool roll, sticker and edition polls, the Illusion
-- rolls, the tutorial's forced shop, the create_shop_card / modify_shop_card contexts) never runs, so no native code decides what a shelf holds.
-- What vanilla's build adds around the roll stays (create_card common_events.lua:2111-2131, create_card_for_shop UI_definitions.lua:795): the Card's
-- params (F.card_params = the deck back), a consumable's materialize, the price + buy buttons (create_shop_card_ui).
--   CLASS: native code decides something the server owns -- a shelf built by vanilla's rolling function fed the row through patches, so every
--   cash out / reroll still ran a native create_card (12 rows in the cue8 corpus); the rolling function is not called at all now.

local function apply_row_edition(card, f)
	if not (f and f.ed and card and card.set_edition) or f.held or f.applied then return end
	f.applied = true
	-- a card the shop CREATES (a reroll's, the entrance's) is dressed as vanilla's create_card does; a row laid by anything else (a re-taken in
	-- view) was already shown (messages.dress, the one dress rule)
	messages.dress(card, f.created and "created" or "laid", nil, f.ed)
end

-- the row's Joker stickers (the server's, never polled)
local function apply_row_stickers(card, row)
	if row.eternal and card.set_eternal then card:set_eternal(true) end
	if row.perishable and card.set_perishable then card:set_perishable(true) end
	if row.rental and card.set_rental then card:set_rental(true) end
end

-- how a shelf card arrives: a reroll juices every new card (button_callbacks.lua:2896-2900); create_card already materialized what it
-- materializes (a consumable, common_events.lua:2131), everything arrives in one frame, no stagger
local function arrive(card, opts)
	if card and opts and opts.juice and card.juice_up then pcall(function() card:juice_up() end) end
end


-- the row's build parts (set, key, front, edition), nil when the row cannot be built (a missing center / front / area)
local function main_parts(row)
	local area = G.shop_jokers
	local set, key, front, edition
	if row.kind == "PLAYING_CARD" then
		local p = shop_card_parts(row)
		if not p then return nil end
		key, front, edition = p.center, G.P_CARDS[p.front], p.edition
		set = (G.P_CENTERS[key] and G.P_CENTERS[key].set) == "Enhanced" and "Enhanced" or "Base"
		if not front then return nil end
	else
		key, edition = row.key, row.edition
		set = G.P_CENTERS[key] and G.P_CENTERS[key].set
	end
	if not (G.P_CENTERS[key] and set and area and Card) then return nil end
	return set, key, front, edition
end

-- make_main(row, index, opts) -> card, made: a Card built from the row, stamped with the server's numbers, NOT laid (the caller emplaces it:
-- build_main, or vanilla's own reroll loop through the create_card_for_shop add-on)
local function make_main(row, index, opts)
	local area = G.shop_jokers
	local set, key, front, edition = main_parts(row)
	if not set then return nil end
	local card, made
	local ok, err = pcall(function()
		local ed = messages.edition_table(edition)
		-- a row the server marked with a pending shop tag (row.tag, claimed in sync_area) shows what vanilla shows before the tag's pop
		-- (run.lua F.pop_shop_tags): an edition tag's joker plain at its full price, a Rare / Uncommon joker invisible
		made = W.HELD[row.uid]
		made = F.shop_tag_pending and F.shop_tag_pending(made) and made or nil
		local edited = W.HELD_ED[row.uid]
		edited = F.shop_tag_pending and F.shop_tag_pending(edited) and edited or nil
		local edition_held = edited and ed and row.kind ~= "PLAYING_CARD" -- row.editTag IS the server saying a pending tag changes this row
		card = Card(area.T.x + area.T.w / 2, area.T.y, G.CARD_W, G.CARD_H, front, G.P_CENTERS[key],
			F.card_params({ bypass_discovery_center = true, bypass_discovery_ui = true }))
		if not card then error("Card returned no card", 0) end
		-- a consumable arrives materialized (create_card common_events.lua:2131)
		if card.ability and card.ability.consumeable and card.start_materialize then card:start_materialize() end
		if set == "Joker" then apply_row_stickers(card, row) end
		-- the row's edition (a Joker's, a consumable's, an Illusion playing card's): held back while a pending edition tag changes it
		if not edition_held then
			local f = { ed = ed, created = opts and opts.created }
			apply_row_edition(card, f)
		end
		if create_shop_card_ui then create_shop_card_ui(card, set, area) end
		if made or edited then card.slatro_tag, card.slatro_edit_tag, card.slatro_tag_ed, card.slatro_tag_cost = made, edited, ed, row.cost end
		-- the server's numbers go in LAST (set_edition / set_rental recompute the cost); an edition-only row (no made tag) keeps its full price to the pop; a made row takes the price at the made pop
		if not edition_held then card.cost = row.cost end
		if row.sellValue then card.sell_cost = row.sellValue end
		card.slatro_uid, card.slatro_shop_key = row.uid, row.key
		card.slatro_shop_index = index - 1
	end)
	if not ok then log.warn("[SHOP] main card build failed: " .. tostring(err)); return nil end
	return card, made
end

local function build_main(row, index, opts)
	local card, made = make_main(row, index, opts)
	if not card then return nil end
	lay(G.shop_jokers, card)
	if made then card.states.visible = false -- Rare / Uncommon: materializes at the pop
	else arrive(card, opts) end
	return card
end

local function build_voucher(row, index, opts)
	local area = G.shop_vouchers
	local center = G.P_CENTERS[row.key]
	if not (center and area and SMODS and SMODS.add_voucher_to_shop) then return nil end
	local card
	local ok, err = pcall(function()
		-- SMODS' own shelf builder (utils.lua add_voucher_to_shop): Card + shop_voucher + create_shop_card_ui + start_materialize + emplace.
		-- The key is the server's row (a given key rolls nothing); dont_save keeps it out of G.GAME.current_round.voucher. The price is the
		-- server's, set before create_shop_card_ui's event reads it.
		card = SMODS.add_voucher_to_shop(row.key, true)
		card.cost = row.cost
		card.slatro_uid, card.slatro_voucher_index = row.uid, index - 1
	end)
	if not ok then log.warn("[SHOP] voucher build failed: " .. tostring(err)); return nil end
	return card
end

local function build_pack(row, index, opts)
	local area = G.shop_booster
	local key = row.key or messages.pack_center_key(row)
	local center = key and G.P_CENTERS[key]
	if not (center and area and SMODS and SMODS.add_booster_to_shop) then return nil end
	local card
	local ok, err = pcall(function()
		-- SMODS' own shelf builder (utils.lua add_booster_to_shop): the server's key rolls nothing; the price and slot are the server's
		card = SMODS.add_booster_to_shop(key)
		card.cost = row.cost
		card.slatro_uid, card.slatro_pack_index = row.uid, index - 1
		if card.ability then card.ability.booster_pos = index end
	end)
	if not ok then log.warn("[SHOP] pack build failed: " .. tostring(err)); return nil end
	return card
end

W.shop_card_parts, W.main_parts, W.make_main = shop_card_parts, main_parts, make_main
W.build_main, W.build_voucher, W.build_pack = build_main, build_voucher, build_pack
end
