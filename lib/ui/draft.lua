-- The deck draft tile row: a card per deck with stake chip, hover text, Selected tag and Banned look.
--
-- Technical notes:
-- The deck draft's native tile row (BMP API api/ban_pick.lua:299-475 deck_tile / selected_tag_ui; PvP pvp_api/actions/run_lifecycle.lua:150-203
-- decorate_tile): one native Card per pool entry showing the deck's back sprite, the stake chip pinned in its corner, a hover popup with the
-- deck name and description, a raise + "Selected" tag on the picked tiles, a debuffed look + "BANNED" tag on the banned ones.
--
-- Plain chunk, nothing runs at load except locals: the natives (Card, CardArea, ...) come in through `env`, read from the globals only when a
-- screen is built (M.env_from_globals). The pure half (M.tile_specs) is plain data in / plain data out.
--   * Nothing here decides anything. A click calls the existing G.FUNCS.slatro_draft_tile (the selection is a UI choice, the server still
--     decides every ban and pick); which tiles are banned / open comes from the server's draft model.
--   * Which center a tile shows comes from the pool entry's deck key by the generic d_ -> b_ prefix (the same rule the lobby picker uses),
--     never from a per-deck check.
-- env = { G, Card, CardArea, UIBox, DynaText, Back, Node, get_stake_sprite, add_to_drawhash }
--

local M = {}

M.PER_ROW = 9 -- one row of nine tiles (BMP PER_ROW)
M.ROW_SCALE = 1 / 1.75 -- the tile's size against a full card (BMP ROW_SCALE)

-- What each tile shows, in pool order. `draft` = the server's draft model, `deck_name(combo)` / `stake_name(combo)` the name lookups of the
-- caller. A tile is clickable on your turn unless banned. PURE.
function M.tile_specs(draft, deck_name, stake_name)
	local function listed(list, idx)
		for _, v in ipairs(list or {}) do if v == idx then return true end end
		return false
	end
	local specs = {}
	for _, c in ipairs(type(draft) == "table" and draft.pool or {}) do
		local banned = listed(draft.banned, c.index)
		local stake = tostring(c.stake or "")
		specs[#specs + 1] = {
			index = c.index,
			deck = tostring(c.deck or ""),
			deck_name = deck_name(c),
			stake_name = stake_name(c),
			back_key = (tostring(c.deck or ""):gsub("^d_", "b_")), -- "d_red" -> "b_red": the native back centre of the server's deck key
			stake_key = stake ~= "" and ("stake_" .. stake:lower()) or nil,
			banned = banned,
			selected = not banned and listed(draft.selected, c.index),
			clickable = draft.yourTurn == true and not banned,
			picking = draft.phase == "PICK",
		}
	end
	return specs
end

-- The tag under a tile: "BANNED", "Selected", or nil. PURE.
function M.tag_of(spec)
	if spec.banned then return "BANNED" end
	if spec.selected then return "Selected" end
	return nil
end

-- The native centre a tile shows: the back of the deck key, else the back whose name is the tile's deck name, else the first back. nil when
-- the game has no back pool at all.
function M.center_of(g, spec)
	local centers = g and g.P_CENTERS
	local hit = centers and centers[spec.back_key]
	if hit then return hit end
	for _, c in ipairs(g and g.P_CENTER_POOLS and g.P_CENTER_POOLS.Back or {}) do
		if c.name == spec.deck_name then return c end
	end
	return g and g.P_CENTER_POOLS and g.P_CENTER_POOLS.Back and g.P_CENTER_POOLS.Back[1] or nil
end

-- The native stake index (G.P_STAKES[key].order) of a tile, nil when the game has no such stake.
function M.stake_index(g, spec)
	local st = spec.stake_key and g and g.P_STAKES and g.P_STAKES[spec.stake_key]
	return st and tonumber(st.order) or nil
end

-- The natives, looked up at call time. nil when the game's card classes are not up (a spec, a boot-time call): the caller keeps its buttons.
function M.env_from_globals()
	local g = rawget(_G, "G")
	if not (g and rawget(_G, "Card") and rawget(_G, "CardArea") and rawget(_G, "UIBox") and g.P_CENTERS) then return nil end
	return { G = g, Card = rawget(_G, "Card"), CardArea = rawget(_G, "CardArea"), UIBox = rawget(_G, "UIBox"),
		DynaText = rawget(_G, "DynaText"), Back = rawget(_G, "Back"), Node = rawget(_G, "Node"),
		localize = rawget(_G, "localize"), get_stake_sprite = rawget(_G, "get_stake_sprite"), add_to_drawhash = rawget(_G, "add_to_drawhash") }
end

-- The "Selected" / "BANNED" label hung under a tile (BMP selected_tag_ui: a rounded, shadowed row, green on a pick, red on a ban).
local function tag_definition(env, card, spec, text)
	local C = env.G.C
	local colour = spec.banned and C.UI.BACKGROUND_INACTIVE or (spec.picking and C.GREEN or C.RED)
	return {
		n = env.G.UIT.ROOT, config = { padding = 0, colour = C.CLEAR },
		nodes = { { n = env.G.UIT.R, config = { r = 0.08, padding = 0.08, align = "bm", minw = 0.5 * card.T.w - 0.15, shadow = true, colour = colour },
			nodes = { { n = env.G.UIT.T, config = { text = text, colour = C.UI.TEXT_LIGHT, scale = 0.35, shadow = true } } } } },
	}
end

-- The hover popup: the deck's name and its own description box (BMP card:hover), plus the stake line.
-- The effect text never depends on the profile: Back:generate_UI(other) reads `other` instead of its own centre, so hand it a copy marked
-- unlocked and the deck's own loc entry is shown (not "Discover at least 75 items").
function M.effect_center(center)
	local copy = {}
	for k, v in pairs(center) do copy[k] = v end
	copy.unlocked = true
	copy.unlock_condition = nil
	return copy
end

-- The stake's own description rows (the game's text for that stake: descriptions.Stake, what vanilla's stake tooltip prints, G.UIDEF.stake_description
-- UI_definitions.lua:5442), coloured by its {C:} tags. nil when the game has no text for it (the popup then shows the name alone).
function M.stake_rows(env, spec)
	local G = env.G
	if not (env.localize and spec.stake_key) then return nil end
	local stake = G.P_STAKES and G.P_STAKES[spec.stake_key]
	local nodes = {}
	local ok = pcall(env.localize, { type = "descriptions", key = spec.stake_key, set = stake and stake.set or "Stake", nodes = nodes })
	if not (ok and #nodes > 0) then return nil end
	local rows = {}
	for _, v in ipairs(nodes) do rows[#rows + 1] = { n = G.UIT.R, config = { align = "cm", maxw = 4 }, nodes = v } end
	return rows
end

local function popup_of(env, card, center, spec)
	local G = env.G
	local function node(kind, config, nodes) return { n = G.UIT[kind], config = config, nodes = nodes } end
	local white = G.C.WHITE
	local title = env.DynaText({ string = spec.deck_name, maxw = 4, colours = { white }, shadow = true, scale = 0.5, pop_in = 0, silent = true })
	local body = env.UIBox({ definition = env.Back(center):generate_UI(M.effect_center(center)), config = { offset = { x = 0, y = 0 } } })
	local parts = {
		node("R", { align = "cm", minw = 3, maxw = 4, minh = 0.4 }, { node("O", { object = title }) }),
		node("R", { align = "cm", colour = white, minw = 3, maxw = 4, minh = 0.5, maxh = 3, r = 0.1 }, { node("O", { object = body }) }),
		node("R", { align = "cm", padding = 0.05 }, { node("T", { text = spec.stake_name, scale = 0.4, colour = white, shadow = true }) }),
	}
	local rows = M.stake_rows(env, spec)
	if rows then -- the stake's description, in the same white box as the deck's
		parts[#parts + 1] = node("R", { align = "cm", colour = white, minw = 3, maxw = 4, minh = 0.5, r = 0.1, padding = 0.05 }, rows)
	end
	local panel = node("C", { align = "cm", r = 0.1, colour = G.C.L_BLACK, padding = 0.1, outline = 1 }, parts)
	return node("C", { align = "cm", padding = 0.1 }, { panel })
end
M.popup_of = popup_of -- shared: the run select pages' deck cards hover with this popup (spec = { deck_name, stake_name })

-- Pin the stake chip to the tile's lower right corner (BMP decorate_tile): the chip is its own object, a click on it is a click on the tile.
local function pin_chip(env, card, spec, on_click)
	local index = M.stake_index(env.G, spec)
	if not (index and env.get_stake_sprite) then return end
	local size = card.T.w * 0.5
	local old = card.children.bbr_stake_chip -- pinned again (the run select pages follow the chosen stake): the old chip goes, the draw wrap stays
	if old then pcall(function() old:remove() end); card.children.bbr_stake_chip = nil end
	local chip = env.get_stake_sprite(index, size)
	if not card.bbr_chip_hashed then
		card.bbr_chip_hashed = true
		local card_draw = card.draw
		card.draw = function(self, layer) -- the cursor takes the latest hit: hash the chip again after the card so the corner wins
			card_draw(self, layer)
			local now = self.children and self.children.bbr_stake_chip
			if now and env.add_to_drawhash then env.add_to_drawhash(now) end
		end
	end
	chip.states.collide.can = true
	chip.states.drag.can = false
	chip.config = chip.config or {}
	chip:set_role({ major = card, role_type = "Minor", offset = { x = card.T.w - size * 1.05, y = card.T.h - size * 1.05 },
		xy_bond = "Strong", wh_bond = "Weak", r_bond = "Strong", scale_bond = "Strong" })
	card.children.bbr_stake_chip = chip
	chip.click = on_click
end
M.pin_chip = pin_chip -- shared: the run select pages pin the chosen stake's chip on the preview deck the same way

-- One tile.
local function make_tile(env, area, spec)
	local G = env.G
	local center = M.center_of(G, spec)
	if not center then return nil end
	local card = env.Card(area.T.x + area.T.w / 2, area.T.y, G.CARD_W * M.ROW_SCALE, G.CARD_H * M.ROW_SCALE, nil, center,
		{ bypass_discovery_center = true })
	area:emplace(card)
	card.bbr_spec = spec -- what the tile shows now; M.update swaps it, the closures below read it at the moment they run
	if spec.banned then card.debuff = true end
	local function press()
		local now = card.bbr_spec
		if now.clickable and G.FUNCS.slatro_draft_tile then G.FUNCS.slatro_draft_tile({ config = { id = tostring(now.index) } }) end
	end
	card.click = press -- an instance function: no wrap of Card:click
	card.highlight = function(self, on) self.highlighted = on end -- the vanilla highlight would spawn run-context buttons on a tile
	pin_chip(env, card, spec, press)
	card.no_ui = true -- the game's own hover (the juice and the paper sound) runs, but builds no joker-style ability popup for a back
	card.hover = function(self)
		if env.Card.hover then env.Card.hover(self) end
		local ok = pcall(function()
			self.config.h_popup = popup_of(env, self, center, spec)
			self.config.h_popup_config = self:align_h_popup()
		end)
		if ok and env.Node then env.Node.hover(self) end
	end
	M.set_tag(env, card, spec)
	return card
end

-- Hang (or take away) the tag a spec calls for. The old tag box goes first, so a tile that changed from Selected to BANNED shows one tag.
function M.set_tag(env, card, spec)
	local old = card.children.bbr_draft_tag
	if old then
		if old.remove then old:remove() end
		card.children.bbr_draft_tag = nil
	end
	local tag = M.tag_of(spec)
	card.highlighted = spec.selected == true
	if tag then
		card.children.bbr_draft_tag = env.UIBox({ definition = tag_definition(env, card, spec, tag),
			config = { align = "bmi", offset = { x = 0, y = 0.4 }, parent = card } })
	end
end

-- The tiles of the screen on show take the server's new draft IN PLACE: each card keeps its object, its position and its hover; only a
-- tile whose spec changed (banned, selected, clickable) is touched. `cards` = the row's cards in pool order, `specs` from tile_specs for
-- the new draft. Returns how many tiles changed. The cards are matched by pool index (spec.index), never by position.
function M.update(env, cards, specs)
	local by_index = {}
	for _, spec in ipairs(specs) do by_index[spec.index] = spec end
	local changed = 0
	for _, card in ipairs(cards or {}) do
		local old = card.bbr_spec
		local new = old and by_index[old.index]
		if new and (old.banned ~= new.banned or old.selected ~= new.selected or old.clickable ~= new.clickable or old.picking ~= new.picking) then
			card.bbr_spec = new
			card.debuff = new.banned == true
			M.set_tag(env, card, new)
			changed = changed + 1
		elseif new then
			card.bbr_spec = new
		end
	end
	return changed
end

-- The row of tiles as one UI node (an O node holding the CardArea). `specs` from tile_specs. nil when the natives are missing.
function M.row(env, specs)
	if not env then return nil end
	local G = env.G
	local n = math.max(1, math.min(#specs, M.PER_ROW))
	local area = env.CardArea(0, 0, G.CARD_W * M.ROW_SCALE * n, G.CARD_H * M.ROW_SCALE,
		{ type = "joker", highlight_limit = n, card_limit = n })
	area.ARGS.invisible_area_types = { joker = 1 }
	local cards = {}
	for _, spec in ipairs(specs) do
		local card = make_tile(env, area, spec)
		if card then cards[#cards + 1] = card end
	end
	-- tiles are buttons, not hand cards: never draggable. After EVERY emplace (CardArea:emplace re-enables drag on all cards in the area).
	for _, card in ipairs(cards) do card.states.drag.can = false end
	M.last_cards = cards -- the tiles of the screen on show, in pool order (show_draft updates these in place; the screenshot demo hovers one)
	return { n = G.UIT.O, config = { object = area } }
end

return M
