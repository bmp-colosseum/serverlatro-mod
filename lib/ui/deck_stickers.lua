-- Draws the small deck stickers for a Cocktail run (which decks the run plays as). The server decides which.
--
-- Technical notes:
-- The Cocktail's deck-back stickers in the run (BMP objects/decks/ZZ_cocktail.lua:719-760).
-- One sticker per Cocktail deck on the draw pile, so the player sees which decks the run plays as; the server decides which.
--
--   * WHICH decks wear a sticker is decided ONLY by the server: the view's `facts.cocktailStickers` (deck keys, slot order; forced decks always,
--     the rest only under the recipe's "Show active decks during run" flag, DeckComposer.stickered). The roll is server-random, so the mod
--     cannot work it out and never asks a native table (BMP's `G.GAME.modifiers.mp_cocktail_sticker` is never read or written here).
--   * M.cells is the pure answer (view in, draw cells out); the draw step only draws what it says. M.register runs at LOAD (SMODS injects
--     atlases and draw steps once, before frame 200); there is no tick and no wrap.
-- Shape: `return function(S, F, ctx) ... return M end`.
--

return function(S, F, ctx) --@wrap
local log = ctx.log --@wrap
local M = {} --@wrap

M.ATLAS_KEY, M.STEP_KEY = "bbr_cocktail_deck_stickers", "slatro_cocktail_deck_stickers"

-- The sheet column of each deck's sticker: BMP's sticker_x_pos (ZZ_cocktail.lua:119-143) under our deck keys. Presentation data only (which
-- cell of the art sheet), not a decision about any deck.
M.COLUMN = {
	d_red = 0, d_blue = 1, d_yellow = 2, d_green = 3, d_black = 4, d_magic = 5, d_nebula = 6, d_ghost = 7, d_abandoned = 8,
	d_checkered = 9, d_zodiac = 10, d_painted = 11, d_anaglyph = 12, d_plasma = 13, d_erratic = 14,
	d_srv_orange = 15, d_srv_indigo = 16, d_srv_violet = 17, d_srv_oracle = 19, d_srv_gradient = 20, d_srv_heidelberg = 21,
	d_srv_echodeck = 22,
}

-- The stickers to draw for a server view: { { key, x, y } ... } in slot order (y = the slot row 0..2, BMP's min(slot, 3)). Pure. A deck with no
-- sheet column draws nothing (never another deck's art); the first such key is debug-logged once. Cached by the view table's identity, so a
-- frame with an unchanged view allocates nothing.
local cached_view, cached_cells, warned = nil, nil, {}
local function sticker_list(view)
	local facts = type(view) == "table" and view.facts or nil
	local list = type(facts) == "table" and facts.cocktailStickers or nil
	return type(list) == "table" and list or {}
end

-- The active decks with their copies: { { key, count } ... } distinct, first-seen order, from the server's facts.cocktailStickers (which
-- repeats a deck key once per copy). Pure.
function M.counts(view)
	local out, at = {}, {}
	for _, key in ipairs(sticker_list(view)) do
		if type(key) == "string" then
			local i = at[key]
			if i then out[i].count = out[i].count + 1 else out[#out + 1] = { key = key, count = 1 }; at[key] = #out end
		end
	end
	return out
end

-- The decks a drafting deck (the Almanac) has picked so far, oldest first; {} for every other deck. "Does it draft" is the server's flag on
-- the content row of the view's deckKey, never a key. Pure given the content.
function M.drafted(view)
	local list = sticker_list(view)
	if #list == 0 then return {} end
	for _, d in ipairs(ctx.content and ctx.content.decks and ctx.content.decks() or {}) do
		if d.key == view.deckKey then return d.drafts == true and list or {} end
	end
	return {}
end

-- Where drafted back `i` of `n` sits over the pile's top card: the newest on it, each older one further up and left behind it. fan 0..1 =
-- spread while hovered, arrival 0..1 = the newest dropping in. Returns x, y, rotation. Looks of BMP 1.0.9 ui/almanac_backs.lua. Pure.
function M.fan_offset(i, n, w, h, fan, arrival)
	local depth = n - i
	local x, y, r = -depth * w * (0.08 + 0.16 * fan), -depth * h * (0.035 + 0.025 * fan), -depth * (0.045 + 0.065 * fan)
	if depth == 0 and arrival < 1 then
		y = y - h * 0.3 * (1 - arrival) ^ 2
		r = r + 0.1 * (1 - arrival)
	end
	return x, y, r
end

-- The decks the hover names: the active decks (M.counts), or for a Double / Triple deck played by itself (the content row's `stackOf`), which
-- wears no stickers, the server's `deckStack`. A Cocktail whose host hides its decks is no `stackOf` row, so its hover stays empty. Pure.
local function held_decks(view)
	local out = M.counts(view)
	if #out > 0 or type(view) ~= "table" or type(view.deckStack) ~= "table" then return out end
	for _, d in ipairs(ctx.content and ctx.content.decks and ctx.content.decks() or {}) do
		if d.key == view.deckKey then return d.stackOf and view.deckStack or out end
	end
	return out
end

-- The hover lines of the draw pile: "Orange x3", one per active deck, in sticker order. name_of(key) is the deck's display name (nil falls
-- back to the key). ASCII "x": the game font has no multiplication sign. Pure.
function M.hover_lines(view, name_of)
	local out, drafted = {}, #M.drafted(view) > 0
	for _, e in ipairs(held_decks(view)) do
		local name = name_of and name_of(e.key) or e.key
		out[#out + 1] = tostring(name) .. ((drafted and e.count == 1) and "" or " x" .. e.count)
	end
	return out
end

function M.cells(view)
	if view ~= nil and view == cached_view then return cached_cells end
	local out = {}
	if #M.drafted(view) == 0 then -- a drafting deck shows the picked decks' own backs instead (M.draw_fan)
		-- one sticker per DISTINCT deck: the list repeats a key once per copy (a triple), the copies show on the pile's hover (M.hover_lines)
		local slot = 0
		for _, entry in ipairs(M.counts(view)) do
			local key = entry.key
			local x = M.COLUMN[key]
			slot = slot + 1
			if x == nil then
				if not warned[key] then warned[key] = true; log.debug("deck_stickers: no sticker column for " .. tostring(key)) end
			else
				out[#out + 1] = { key = "bbr_cocktail_" .. tostring(key) .. math.min(slot, 3), x = x, y = math.min(slot, 3) - 1 }
			end
		end
	end
	cached_view, cached_cells = view, out
	return out
end

local shared = {} -- the sprites built so far, by cell key (BMP keeps them in G.shared_stickers)

local function sprite_for(cell)
	local s = shared[cell.key]
	if s then return s end
	local atlas = G.ASSET_ATLAS and G.ASSET_ATLAS[M.ATLAS_KEY]
	if not atlas then return nil end
	s = Sprite(0, 0, G.CARD_W, G.CARD_H, atlas, { x = cell.x, y = cell.y })
	shared[cell.key] = s
	return s
end

-- The hover list: ONE UIBox, built when the pile's hover panel (vanilla's deck preview) is up, removed when it goes. What it lists is
-- M.hover_lines(S.VIEW); the panel being up is only a render fact (when to draw), never a decision about the decks.
local hover_box = nil -- { box, text }

local function hover_clear()
	if hover_box and hover_box.box then pcall(function() hover_box.box:remove() end) end
	hover_box = nil
end

-- The deck's name: the server's own name from the content table first (a fresh srv back's centre name is its raw key),
-- then the game's localized back name.
local function deck_name(key)
	local decks = ctx.content and ctx.content.decks and ctx.content.decks()
	for _, d in ipairs(decks or {}) do
		if d.key == key and type(d.name) == "string" and #d.name > 0 then return d.name end
	end
	local bkey = tostring(key):gsub("^d_", "b_") -- the server key d_x is the game's back b_x (as the Cocktail editor reads it)
	local center = G.P_CENTERS and G.P_CENTERS[bkey]
	local ok, name = center and pcall(function() return localize { type = "name_text", set = "Back", key = bkey } end)
	if ok and type(name) == "string" and #name > 0 then return name end
	return center and center.name or key
end

function M.hover(card, view)
	local lines = G.deck_preview and M.hover_lines(view, deck_name) or {}
	if #lines == 0 then hover_clear(); return end
	local text = table.concat(lines, "\n")
	if hover_box and hover_box.text == text then return end
	hover_clear()
	local rows = {}
	for _, line in ipairs(lines) do
		rows[#rows + 1] = { n = G.UIT.R, config = { align = "cm" }, nodes = {
			{ n = G.UIT.T, config = { text = line, scale = 0.3, colour = G.C.WHITE, shadow = true } } } }
	end
	hover_box = { text = text, box = UIBox{
		definition = { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {
			{ n = G.UIT.C, config = { align = "cm", padding = 0.1, r = 0.1, colour = G.C.BLACK, emboss = 0.05 }, nodes = rows } } },
		config = { align = "tm", offset = { x = 0, y = -0.1 }, major = G.deck_preview, bond = "Weak" },
	} }
end

-- The drafted decks' own card backs, laid over the pile's top card. fan_state: { sig, backs, fan, arrival }, rebuilt when the picks change.
local fan_state = nil

local function fan_clear()
	for _, s in ipairs(fan_state and fan_state.backs or {}) do pcall(function() s:remove() end) end
	fan_state = nil
end

local function back_sprite(key)
	local center = G.P_CENTERS and G.P_CENTERS[(tostring(key):gsub("^d_", "b_"))]
	if not (center and center.pos) then return nil end
	local atlas = center[G.SETTINGS and G.SETTINGS.colourblind_option and "hc_atlas" or "lc_atlas"] or center.atlas or "centers"
	atlas = G.ASSET_ATLAS and G.ASSET_ATLAS[atlas]
	if not atlas then return nil end
	local s = Sprite(0, 0, G.CARD_W, G.CARD_H, atlas, center.pos)
	for _, k in ipairs({ "collide", "hover", "drag" }) do if s.states and s.states[k] then s.states[k].can = false end end
	return s
end

function M.draw_fan(card)
	local keys = M.drafted(S.VIEW)
	if #keys == 0 then if fan_state then fan_clear() end; return end
	if card.area.cards[1] ~= card or not (card.children and card.children.back) then return end -- a pile draws its first card on top
	local sig = table.concat(keys, ",")
	if not (fan_state and fan_state.sig == sig) then
		local grew = fan_state ~= nil or #keys == 1
		fan_clear()
		fan_state = { sig = sig, backs = {}, fan = 0, arrival = grew and 0 or 1 }
		for _, key in ipairs(keys) do fan_state.backs[#fan_state.backs + 1] = back_sprite(key) end
	end
	local st, dt = fan_state, G.real_dt or 0
	if G.SETTINGS and G.SETTINGS.reduced_motion then
		st.fan, st.arrival = 0, 1
	else
		local hovered = G.deck_preview and not G.OVERLAY_MENU
		st.fan = st.fan + ((hovered and 1 or 0) - st.fan) * (1 - math.exp(-12 * dt))
		st.arrival = math.min(1, st.arrival + dt / 0.45)
	end
	for i, s in ipairs(st.backs) do
		s.role.draw_major = card
		local x, y, r = M.fan_offset(i, #st.backs, card.T.w, card.T.h, st.fan, st.arrival)
		s:draw_shader("dissolve", 0.05, nil, true, card.children.back, nil, r, x, y)
		s:draw_shader("dissolve", nil, nil, true, card.children.back, nil, r, x, y)
	end
end

-- The draw step body, for one card back: only the cards of the draw pile wear the stickers (the area of type "deck").
function M.draw(card)
	if not (G and G.STAGES and G.STAGE == G.STAGES.RUN) then return end
	if not (card and card.area and card.area.config and card.area.config.type == "deck") then return end
	M.hover(card, S.VIEW)
	M.draw_fan(card)
	for _, cell in ipairs(M.cells(S.VIEW)) do
		local s = sprite_for(cell)
		if s then
			s.role.draw_major = card
			local off = card.sticker_offset or {}
			s:draw_shader("dissolve", nil, nil, true, card.children.center, nil, card.sticker_rotation, off.x, off.y)
		end
	end
end

-- Screenshot entry points (dev autopilot menushots only; a normal launch defines none): a vanilla run on the menu's own start_run with a
-- canned view of a triple plus a single Cocktail deck, then the same run with the draw pile held "hovered". Never talks to a server.
local function install_demos()
	if os.getenv("SRVLATRO_AUTOPILOT") ~= "menushots" or not (G and G.FUNCS) then return end
	G.FUNCS.slatro_demo_cocktail_stickers = function()
		if S.VIEW == nil then F.view_take_update({ revision = 1, facts = { cocktailStickers = { "d_srv_orange", "d_red", "d_srv_orange", "d_srv_orange" } },
			deckStack = { { key = "d_srv_orange", count = 3 }, { key = "d_red", count = 1 } } }) end
		if G.STAGE ~= G.STAGES.RUN and not G.demo_run_started then
			G.demo_run_started = true
			G.FUNCS.start_run(nil, { stake = 1, seed = "DEMOSTK" })
		end
	end
	G.FUNCS.slatro_demo_almanac_fan = function() -- a drafting deck with three picks: their backs over the pile
		if S.VIEW == nil then F.view_take_update({ revision = 1, deckKey = "d_srv_almanac",
			facts = { cocktailStickers = { "d_srv_orange", "d_painted", "d_ghost" } } }) end
		G.FUNCS.slatro_demo_cocktail_stickers()
	end
	G.FUNCS.slatro_demo_almanac_fan_hover = function()
		G.FUNCS.slatro_demo_almanac_fan()
		-- the pile's hover panel (and so the spread) only exists while a hand is up: press Select once the run reaches the blind
		-- screen (the autopilot calls an entry once per shot; listing the kind twice gives the hand time to deal)
		G.FUNCS.slatro_demo_cocktail_stickers_play()
		G.FUNCS.slatro_demo_cocktail_stickers_hover()
	end
	-- A big Standard pack opened the way a tag opens one (tag.lua:218-219), on native's own Card:open (offline: no server, no view): a vanilla
	-- run, then once it reaches the blind screen a Mega Standard center sized to `extra` cards / `choose` picks.
	-- The pointer held over a card the way a mouse is: the game reads its cursor from love.mouse.getPosition every frame
	-- (controller.lua set_cursor_position) and derives the hover from it; the capture window's own cursor is parked off screen, so the
	-- demo answers that one call with the card's screen position (game units * TILESIZE * TILESCALE, as the card's own tilt code reads it).
	local pointer_card = nil
	local function hold_pointer(card)
		local lv = rawget(_G, "love")
		if not (lv and lv.mouse) then return end
		pointer_card = card
		G.CONTROLLER.HID.mouse = true
		lv.mouse.getPosition = function()
			local c = pointer_card
			if not (c and c.VT and G.ROOM) then return -1000, -1000 end
			return (c.VT.x + c.VT.w / 2 + G.ROOM.T.x) * G.TILESIZE * G.TILESCALE, (c.VT.y + c.VT.h / 2 + G.ROOM.T.y) * G.TILESIZE * G.TILESCALE
		end
	end
	local function demo_big_pack(extra, choose, opts)
		return function() -- called again for each shot of the kind: the run's start clears the event queue, so the open is polled, not queued
			G.FUNCS.slatro_demo_cocktail_stickers()
			-- online, the pack's first card (packs_build slot_card) lays the area out; this native open has no view, so the demo does it
			if G.demo_pack_opened then
				if G.pack_cards and F.pack_layout_area then F.pack_layout_area(G.pack_cards, extra) end
				-- the variants: select the card at `opts.at` like a click does (highlight, its SELECT button), and/or put the pointer on it
				local c = opts and G.pack_cards and G.pack_cards.cards[opts.at]
				if c and not G.demo_pack_selected then
					G.demo_pack_selected = true
					if opts.select then G.pack_cards:add_to_highlighted(c) end
					if opts.hover then hold_pointer(c) end
				end
				return
			end
			if not (G.STATE == G.STATES.BLIND_SELECT and G.play and G.blind_select and G.STATE_COMPLETE) then return end
			G.demo_pack_opened = true
			local pack = Card(G.play.T.x + G.play.T.w / 2 - G.CARD_W * 1.27 / 2, G.play.T.y + G.play.T.h / 2 - G.CARD_H * 1.27 / 2,
				G.CARD_W * 1.27, G.CARD_H * 1.27, G.P_CARDS.empty, G.P_CENTERS.p_standard_mega_1, { bypass_discovery_center = true, bypass_discovery_ui = true })
			pack.cost, pack.from_tag = 0, true
			pack.ability.extra, pack.ability.choose = extra, choose
			G.FUNCS.use_card({ config = { ref_table = pack } })
			pack:start_materialize()
		end
	end
	G.FUNCS.slatro_demo_pack_30 = demo_big_pack(30, 12) -- Triple Orange's run-start pack
	G.FUNCS.slatro_demo_pack_30_select = demo_big_pack(30, 12, { at = 15, select = true }) -- a middle card selected, no pointer on it
	G.FUNCS.slatro_demo_pack_30_hover_select = demo_big_pack(30, 12, { at = 15, select = true, hover = true }) -- selected with the pointer on it
	G.FUNCS.slatro_demo_pack_30_hover = demo_big_pack(30, 12, { at = 15, hover = true }) -- the pointer on it only
	G.FUNCS.slatro_demo_pack_20 = demo_big_pack(20, 8) -- Double Orange's
	G.FUNCS.slatro_demo_pack_10 = demo_big_pack(10, 4) -- a Giga pack: the layout that must stay as it is
	G.FUNCS.slatro_demo_cocktail_stickers_play = function() -- press the Small Blind's Select (once) so the hand is dealt
		G.FUNCS.slatro_demo_cocktail_stickers()
		local opts = G.blind_select_opts and G.blind_select_opts.small
		local btn = opts and opts.get_UIE_by_ID and opts:get_UIE_by_ID("select_blind_button")
		if btn and G.STATE == G.STATES.BLIND_SELECT and not G.demo_blind_selected then
			G.demo_blind_selected = true
			G.FUNCS.select_blind(btn)
		end
	end
	G.FUNCS.slatro_demo_cocktail_stickers_hover = function()
		G.FUNCS.slatro_demo_cocktail_stickers()
		if G.demo_hover_held then return end
		G.demo_hover_held = true -- the idle cursor never hovers the pile: hold the pile's collide flag every frame, as a pointer would
		G.E_MANAGER:add_event(Event({ blocking = false, blockable = false, func = function()
			local top = G.deck and G.deck.cards and G.deck.cards[1]
			if top and top.states and top.states.collide then top.states.collide.is = true end
			return false
		end }))
	end
end

function M.register(smods) -- the bootstrap passes the mod API table
	if not (smods and smods.Atlas and smods.DrawStep) then return end
	local ok, err = pcall(function()
		smods.Atlas{ key = M.ATLAS_KEY, prefix_config = false, path = "deck_stickers.png", px = 71, py = 95 }
		smods.DrawStep{ key = M.STEP_KEY, prefix_config = false, order = 11, conditions = { vortex = false, facing = "back" },
			func = function(self) M.draw(self) end }
	end)
	if not ok then log.warn("deck_stickers: register failed: " .. tostring(err)) end
	pcall(install_demos)
end

ctx.on_leave(function() hover_clear(); fan_clear(); shared, cached_view, cached_cells, warned = {}, nil, nil, {} end) -- the sprites are cut from the atlas of the session: a new session builds its own

return M --@wrap
end --@wrap
