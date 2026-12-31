-- Competitive menu part: the Cocktail deck recipe editor (deck grid, mode, sticker flag).
--
-- Technical notes:
-- Part of lib/ui_competitive.lua: the Cocktail recipe editor (deck grid, mode cycling, sticker flag, right-click poll, BACK to the origin).
-- Called from the lobby banner / options, the deck picker and lib/hooks/match.lua. Sends one lobbySettings per press and shows the recipe
-- only when the server's next lobbyState says so; never reads a native table to decide a recipe.
return function(M, W)
local messages_of, menus, text, open_overlay, origin_for = W.messages_of, W.menus, W.text, W.open_overlay, W.origin_for
-- ---------------------------------------------------------------------------------------------------
-- The Cocktail recipe editor (opened from the Cocktail deck on the deck selection screen, kind "cocktail"). The recipe is the server's lobby string
-- (messages.cocktail_*): one mode per deck in BMP's order (0 off, 1 allowed, 2 forced) and a sticker flag. The host presses a deck to
-- cycle its mode (BMP's ZZ_cocktail.lua:279-309 cards toggle the same three states, :333-341 is its "show decks" toggle); the guest sees
-- the same grid read-only. A press only sends one lobbySettings (F.lobby_set); the grid shows the new recipe when the server's next
-- lobbyState says so, and a refusal lands on the status line. Nothing here reads a native table.
-- ---------------------------------------------------------------------------------------------------
-- DeckComposer.BMP_ORDER: the 22 recipe slots, every one drawn. Gradient (slot 20) is
-- a real Cocktail deck: BMP gives it a sticker column (ZZ_cocktail.lua:140) and does not blacklist it (:12-17). test/lobby_settings_spec.lua
-- pins this list to the server's BMP_ORDER.
M.COCKTAIL_DECKS = {
	"d_red", "d_blue", "d_yellow", "d_green", "d_black", "d_magic", "d_nebula", "d_ghost", "d_abandoned", "d_checkered",
	"d_zodiac", "d_painted", "d_anaglyph", "d_plasma", "d_erratic",
	"d_srv_violet", "d_srv_indigo", "d_srv_orange", "d_srv_oracle", "d_srv_gradient", "d_srv_heidelberg", "d_srv_echodeck",
}
-- What a blank recipe plays: the ruleset's own recipe, read only from the generated bundle's `cocktailRecipe` (a list of deck keys, all
-- forced; the bundle's draft().cocktailRecipe()). A bundle without one plays the server's default: every deck allowed
-- (DeckComposer.defaultConfig).

local function generated()
	local gen = M.ctrl and M.ctrl.content and M.ctrl.content.raw() or nil -- the content store's table in force
	return type(gen) == "table" and gen or nil
end

-- The content row of a deck, by its server key (d_*) or its native back key (b_*), or nil. Pure.
local function deck_row(gen, key)
	if type(key) ~= "string" then return nil end
	for _, d in ipairs(type(gen) == "table" and type(gen.decks) == "table" and gen.decks or {}) do
		if d.key == key or d.back == key then return d end
	end
	return nil
end

-- The content row of a deck by server key (d_*) or back key (b_*), or nil. Pure given the content (gen nil = the real one).
function M.cocktail_deck_row(key, gen)
	return deck_row(gen == nil and generated() or gen, key)
end

-- What a deck row says about composing: nil for a deck that is not a Cocktail (its row has neither `compose` nor `slotCopies`), else
-- { advanced = it has slot copies, slot_copies = the most copies one slot holds (1-3) }. The two fields come from the server's DeckType,
-- so the mod never asks which deck it is. Pure.
function M.cocktail_deck_kind(key, gen)
	local d = deck_row(gen == nil and generated() or gen, key)
	if not d then return nil end
	local compose, slot = tonumber(d.compose) or 0, tonumber(d.slotCopies) or 0
	if compose < 1 and slot < 1 then return nil end
	return { advanced = slot > 0, slot_copies = math.min(math.max(slot, 1), messages_of().COCKTAIL_SLOTS) }
end

-- Does the lobby's ruleset offer a Cocktail deck (plain or advanced)? Decided from the generated bundle of that ruleset name. Pure.
function M.ruleset_allows_cocktail(ruleset, gen)
	for _, b in ipairs(type(gen) == "table" and type(gen.bundles) == "table" and gen.bundles or {}) do
		if b.name == ruleset then
			for _, d in ipairs(b.decks or {}) do if M.cocktail_deck_kind(d, gen) then return true end end
			return false
		end
	end
	return false
end

local function bundle_of(ruleset, gen)
	for _, b in ipairs(type(gen) == "table" and type(gen.bundles) == "table" and gen.bundles or {}) do
		if b.name == ruleset then return b end
	end
	return nil
end

-- The forced decks a blank recipe plays on this ruleset (list of deck keys), or nil when it plays "every deck allowed". Pure.
function M.cocktail_own_decks(ruleset, gen)
	local b = bundle_of(ruleset, gen)
	local list = b and type(b.cocktailRecipe) == "table" and b.cocktailRecipe
	if type(list) ~= "table" or #list == 0 then return nil end
	return list
end

-- The recipe string a blank setting plays on this ruleset, in the same format as the messages's. Pure.
function M.cocktail_own_recipe(ruleset, gen)
	local list = M.cocktail_own_decks(ruleset, gen)
	local forced = {}
	for _, k in ipairs(list or {}) do forced[k] = true end
	local modes = {}
	for i, key in ipairs(M.COCKTAIL_DECKS) do modes[i] = list and (forced[key] and 2 or 0) or 1 end
	return messages_of().cocktail_format(modes, false)
end

-- The grid model of the latest lobbyState view. name_of(deck key) -> display name; gen = the generated content (default: the real one).
--   { editable, own, recipe, stickers, rows = { { index, key, name, mode, usable } ... } }
-- one row per slot; own = blank recipe; usable = the ruleset's bundle lists the deck (the server drops the others).
function M.cocktail_model(view, name_of, gen)
	local w = messages_of()
	gen = gen or generated()
	local s = type(view) == "table" and view.settings or {}
	local own = not w.cocktail_valid(s.cocktail)
	local recipe = own and M.cocktail_own_recipe(s.ruleset, gen) or s.cocktail
	local modes, stickers, recipe_cap = w.cocktail_parse(recipe)
	-- Which Cocktail this is: the deck the editor was opened on (M.cocktail_deck_key), else the lobby's deck. Its content row decides
	-- (cocktail_deck_kind): the plain one has no copies (every forced deck is one copy), the advanced one has slots of 1-3 copies.
	local kind = M.cocktail_deck_kind(M.cocktail_deck_key or s.deck, gen)
	local advanced = kind ~= nil and kind.advanced == true
	local b = bundle_of(s.ruleset, gen)
	local has = nil
	if b and type(b.decks) == "table" then
		has = {}
		for _, d in ipairs(b.decks) do has[d] = true end
	end
	local parts = type(view) == "table" and type(view.cocktail_parts) == "table" and view.cocktail_parts or nil -- the offer's parts (refusal text, never a part)
	local rows, forced = {}, 0
	for i, key in ipairs(M.COCKTAIL_DECKS) do
		local n = name_of and name_of(key) or key
		local mode = modes[i] or 0
		local usable = has == nil or has[key] == true
		local tile
		if advanced then
			-- the most copies this deck's slot may hold: the cocktail's slot size, one for a deck that plays once (its row says so)
			local drow = deck_row(gen, key)
			local dcap = (drow and drow.playsOnce == true) and 1 or kind.slot_copies
			local part = parts and parts[key] or nil
			if part and part.max < 1 then dcap = 0 end -- the offer says this deck is never a part
			if mode >= 2 and w.cocktail_copies(mode) > dcap then mode = w.cocktail_mode_for(math.max(dcap, 1), true) end
			local copies = w.cocktail_copies(mode)
			local grey = dcap < 1
			tile = { copies = copies, cap = dcap, can_add = copies < dcap, grey = grey, refusal = grey and part and part.refusal or nil }
		else
			if mode > 2 then mode = 2 end -- the plain Cocktail plays a forced deck once, whatever the string says
			tile = w.cocktail_tile(mode, nil)
		end
		if usable and mode >= 2 then forced = forced + 1 end
		rows[#rows + 1] = { index = i, key = key, name = tostring(n):gsub(" Deck$", ""), mode = mode, usable = usable, tile = tile }
	end
	return { editable = w.cocktail_editable(view), own = own, recipe = recipe, stickers = stickers == true, rows = rows,
		own_decks = own and M.cocktail_own_decks(s.ruleset, gen) or nil, recipe_cap = recipe_cap, advanced = advanced,
		forced_total = forced, slots = w.COCKTAIL_SLOTS }
end

-- The row of deck `index` in the model of `view`, or nil. Pure.
local function row_of_index(m, index)
	for _, r in ipairs(m.rows) do if r.index == index then return r end end
	return nil
end

-- The forced decks among the usable rows: each fills one slot, whatever its copies. Pure.
local function usable_forced(m)
	local n = 0
	for _, r in ipairs(m.rows) do if r.usable and r.mode >= 2 then n = n + 1 end end
	return n
end

-- The recipe that removes one copy of deck `index` (right-click or the minus), or nil when there is none. Pure.
function M.cocktail_remove_click(view, index)
	local m = M.cocktail_model(view)
	local r = row_of_index(m, index)
	local mode = r and r.usable and messages_of().cocktail_remove(r.mode) or nil
	if mode == nil then return nil end
	local modes = messages_of().cocktail_parse(m.recipe)
	modes[index] = mode
	return messages_of().cocktail_format(modes, m.stickers, m.recipe_cap)
end

-- The plain word of an include state, as the panel shows it. Pure.
function M.cocktail_state_word(mode)
	if mode >= 2 then return "Always" end
	if mode == 1 then return "Maybe" end
	return "Out"
end

-- The label on a deck card of the advanced editor: what the deck does in the run, said the same way on every card. Pure.
function M.cocktail_card_label(mode, copies)
	if mode >= 2 then return (copies or 1) > 1 and ("ALWAYS x" .. copies) or "ALWAYS" end
	return mode == 1 and "MAYBE" or "OUT"
end

-- The recipe the include button of deck `index` asks for, or nil when it cannot. Pure.
--   Off -> In the mix -> Always in (while a slot is free; else straight back to Off) -> Off
function M.cocktail_include_click(view, index)
	local m = M.cocktail_model(view)
	local found = row_of_index(m, index)
	if not found or not found.usable then return nil end
	local modes = messages_of().cocktail_parse(m.recipe)
	local mode = found.mode
	if mode == 0 then
		if found.tile.cap < 1 then return nil end -- never a part of this ruleset: the refusal shows as a note
		modes[index] = 1
	elseif mode == 1 then
		modes[index] = usable_forced(m) < messages_of().COCKTAIL_SLOTS and 2 or 0
	else
		modes[index] = 0
	end
	return messages_of().cocktail_format(modes, m.stickers, m.recipe_cap)
end

-- The recipe that gives the forced slot of deck `index` `n` copies (1 Single, 2 Double, 3 Triple). Advanced Cocktail only; the deck must
-- already be Always in (a slot) and `n` within what it may hold (a playsOnce deck: 1). nil when nothing would change. Pure.
function M.cocktail_set_copies(view, index, n)
	local m = M.cocktail_model(view)
	if not m.advanced then return nil end
	local found = row_of_index(m, index)
	if not found or not found.usable or found.mode < 2 then return nil end
	if n < 1 or n > (found.tile.cap or 1) then return nil end
	local w = messages_of()
	local modes = w.cocktail_parse(m.recipe)
	local mode = w.cocktail_mode_for(n, true)
	if modes[index] == mode then return nil end
	modes[index] = mode
	return w.cocktail_format(modes, m.stickers, m.recipe_cap)
end

-- What the focus panel shows for deck `index`. Pure. can_cN says whether the copies button N (Single/Double/Triple) can be pressed;
-- curN marks the one the deck currently has.
function M.cocktail_panel_of(model, index)
	local r = row_of_index(model, index)
	local none = { name = "", state = "", count = "", note = "", can_c1 = false, can_c2 = false, can_c3 = false, cur1 = false, cur2 = false, cur3 = false }
	if not r then return none end
	local live = r.usable and model.editable and model.advanced and r.mode >= 2
	local copies = r.tile.copies or 0
	local out = { name = r.name, state = M.cocktail_state_word(r.mode),
		count = (model.advanced and r.mode >= 2) and ("x" .. copies) or "", note = r.tile.refusal or "" }
	for n = 1, 3 do
		out["can_c" .. n] = live and (r.tile.cap or 1) >= n or false
		out["cur" .. n] = (model.advanced and r.mode >= 2 and copies == n) or false
	end
	return out
end

-- The decks on one page of the editor: 12 a page (two rows of 6) so every card sits in its own slot, none over another.
M.COCKTAIL_PER_PAGE = 12
M.COCKTAIL_SCALE = 0.7 -- card size against vanilla's, so a row of six plus its names fits the screen
-- { rows = the page's rows, page = the page clamped into range, pages = the count }. Pure.
function M.cocktail_page_rows(shown, page)
	local pages = math.max(1, math.ceil(#shown / M.COCKTAIL_PER_PAGE))
	page = math.min(math.max(tonumber(page) or 1, 1), pages)
	local rows = {}
	for i = (page - 1) * M.COCKTAIL_PER_PAGE + 1, math.min(#shown, page * M.COCKTAIL_PER_PAGE) do rows[#rows + 1] = shown[i] end
	return { rows = rows, page = page, pages = pages }
end

-- The label of a deck card's name tag: the deck's name, cut to what fits under a card. Pure.
function M.cocktail_tag_name(name)
	name = tostring(name or "")
	if #name > 11 then name = name:sub(1, 10) .. "." end
	return name
end

-- The recipe a click on a deck card of the PLAIN Cocktail asks for (BMP ZZ_cocktail.lua Card:highlight, :548-571), or nil when it cannot. Pure.
--   plain click: off -> allowed, allowed -> off, forced -> allowed (the foil comes off, the card stays in the mix)
--   shift-click: off/allowed -> forced while a slot is free (else allowed), forced -> off
-- `shift` is a plain boolean the caller read from the keyboard; nothing here reads a native table.
function M.cocktail_next_mode(mode, shift, nforced)
	if mode == 2 then return shift and 0 or 1 end
	if shift then return (nforced or 0) < messages_of().COCKTAIL_SLOTS and 2 or 1 end
	return mode == 0 and 1 or 0
end

function M.cocktail_click(view, index, shift)
	local m = M.cocktail_model(view)
	local found = row_of_index(m, index)
	if not found or not found.usable then return nil end
	local modes = messages_of().cocktail_parse(m.recipe)
	modes[index] = M.cocktail_next_mode(found.mode, shift == true, usable_forced(m))
	return messages_of().cocktail_format(modes, m.stickers, m.recipe_cap)
end

-- How far a deck card of the plain editor rises above its slot: vanilla's G.HIGHLIGHT_H (0.2 card heights) when in the mix, else 0.
function M.cocktail_lift(highlighted)
	if not highlighted then return 0 end
	return (G and G.HIGHLIGHT_H) or 0.2 * ((G and G.CARD_H) or 0)
end

-- The sound of a press: vanilla's select slide when a deck comes into the mix; with `shift` (the plain editor's card click) also BMP's
-- foil chime on a new foil, or the refusal pair when the slots are full. A list of { code, pitch, volume }. Pure.
function M.cocktail_sounds(old_mode, new_mode, shift, nforced)
	local out = {}
	if old_mode == 0 and new_mode >= 1 then out[#out + 1] = { "cardSlide1" } end
	if shift and old_mode ~= 2 and new_mode == 2 then
		out[#out + 1] = { "foil1", 1.5, 0.3 }
	elseif shift and old_mode ~= 2 and new_mode == 1 and (nforced or 0) >= messages_of().COCKTAIL_SLOTS then
		out[#out + 1] = { "timpani", 0.9, 0.7 }
		out[#out + 1] = { "timpani", 1.2, 0.7 }
	end
	return out
end

-- The sounds of a card click in the plain editor, read off the view the press was made on. Pure.
function M.cocktail_card_sounds(view, index, shift)
	local m = M.cocktail_model(view)
	local found = row_of_index(m, index)
	if not found or not found.usable then return {} end
	local n = usable_forced(m)
	return M.cocktail_sounds(found.mode, M.cocktail_next_mode(found.mode, shift == true, n), shift == true, n)
end

function M.cocktail_all_sounds(clearing)
	return clearing and { { "cardSlide2", nil, 0.3 } } or { { "cardSlide1" } }
end

function M.cocktail_click_sounds(view, index)
	local m = M.cocktail_model(view)
	local found = row_of_index(m, index)
	if not found or not found.usable then return {} end
	local after = messages_of().cocktail_parse(M.cocktail_include_click(view, index) or m.recipe)[index] or found.mode
	return M.cocktail_sounds(found.mode, after)
end

function M.cocktail_select_all_sounds(_view)
	return M.cocktail_all_sounds(false)
end

-- Play a sound list through the game's own play_sound (the press's feedback; the grid itself still shows only the server's recipe).
function M.cocktail_say(list)
	if not play_sound then return end
	for _, s in ipairs(list or {}) do pcall(play_sound, s[1], s[2], s[3]) end
end

-- Right-click = select all. BMP (Controller:queue_R_cursor_press, ZZ_cocktail.lua:573-601) toggles: anything in the mix -> everything off.
-- Here the toggle's "everything off" half cannot exist: the server refuses a Cocktail with no usable deck in it (DeckComposer.refusal),
-- so with the usual start (every deck allowed) the old right-click sent a recipe that was always refused and did nothing. So the
-- right-click always puts every deck the ruleset offers in the mix, foils off. Returns the new recipe, or nil when the mix already is that. Pure.
function M.cocktail_select_all(view)
	local m = M.cocktail_model(view)
	local modes = messages_of().cocktail_parse(m.recipe)
	for _, r in ipairs(m.rows) do if r.usable then modes[r.index] = 1 end end
	local out = messages_of().cocktail_format(modes, m.stickers, m.recipe_cap)
	if out == m.recipe then return nil end
	return out
end

-- Right-click on a mix that already holds every deck the ruleset offers = clear it. The server refuses a Cocktail with no usable deck
-- (DeckComposer.refusal: "needs at least one deck"), so "clear" is the smallest recipe it accepts: the first usable deck allowed, every
-- other off, foils off. Returns the new recipe, or nil when the mix already is that. Pure.
function M.cocktail_deselect_all(view)
	local m = M.cocktail_model(view)
	local modes = messages_of().cocktail_parse(m.recipe)
	local first
	for _, r in ipairs(m.rows) do
		if r.usable then
			modes[r.index] = first and 0 or 1
			first = first or r
		end
	end
	local out = messages_of().cocktail_format(modes, m.stickers, m.recipe_cap)
	if out == m.recipe then return nil end
	return out
end

-- True when every usable deck is already in the mix (allowed or forced), so the next right-click clears instead of selecting.
function M.cocktail_all_selected(view)
	local m = M.cocktail_model(view)
	local any = false
	for _, r in ipairs(m.rows) do
		if r.usable then
			any = true
			if r.mode < 1 then return false end
		end
	end
	return any
end

-- The right-click's recipe and sound: select all, or deselect all when everything is already in. Pure.
function M.cocktail_right_click(view)
	if M.cocktail_all_selected(view) then
		return M.cocktail_deselect_all(view), M.cocktail_all_sounds(true)
	end
	return M.cocktail_select_all(view), M.cocktail_all_sounds(false)
end

-- The recipe with its sticker flag flipped. Pure.
function M.cocktail_flip_stickers(view)
	local m = M.cocktail_model(view)
	local modes = messages_of().cocktail_parse(m.recipe)
	return messages_of().cocktail_format(modes, not m.stickers, m.recipe_cap)
end

-- The deck-copies choices the selector cycles, in order: cap 1 (off), 2, 3. Index = cap. Pure.
M.COCKTAIL_CAP_LABELS = { "Off", "x2", "x3" }

-- The recipe for the host choosing `cap` (1-3): every forced digit above it drops to the cap, and the suffix says the choice. nil when
-- the cap is not a choice, or the recipe is not editable. Pure.
function M.cocktail_set_cap(view, cap)
	if cap ~= 1 and cap ~= 2 and cap ~= 3 then return nil end
	local m = M.cocktail_model(view)
	local w = messages_of()
	local modes = w.cocktail_clamp(w.cocktail_parse(m.recipe), cap)
	return w.cocktail_format(modes, m.stickers, cap)
end

local function cocktail_names(key)
	local Menus = menus()
	return Menus.deck_name({ deck = key }, M.names())
end

-- What the lobby says about the mix of Cocktail deck `key`: nil when the deck is no Cocktail; else { advanced, adv = the argument
-- messages.mix_summary wants (advanced only) }. Read from the deck's content row. Pure given the content.
function M.cocktail_mix_info(key, gen)
	local kind = M.cocktail_deck_kind(key, gen)
	if not kind then return nil end
	return { advanced = kind.advanced, adv = kind.advanced and { decks = M.COCKTAIL_DECKS, name_of = cocktail_names } or nil }
end

-- The cards the editor shows: the decks of the ruleset (usable rows), split over two areas the way BMP does (ZZ_cocktail.lua:291).
function M.cocktail_shown_rows(model)
	local shown = {}
	for _, r in ipairs(model.rows) do if r.usable then shown[#shown + 1] = r end end
	return shown
end

function M.cocktail_row_of(i, n) return math.floor((((i - 1) / n) * 2) + 1) end

-- The deck-focus panel of the ADVANCED Cocktail (the plain one has none): one row under the plate for the deck last clicked. Its words
-- are live (M.state.cocktail_panel, refreshed by cocktail_sync from the server's recipe), so a press never rebuilds the screen. The host
-- gets the include button and the Single / Double / Triple buttons (greyed by slatro_cocktail_gate when the press would do nothing);
-- a guest sees the same words without buttons.
function M.cocktail_panel_node(model)
	local UIT = G.UIT
	local p = M.state.cocktail_panel
	local function button(label_node, func, w, colour, flag)
		return { n = UIT.C, config = { align = "cm", minw = w, minh = 0.6, r = 0.1, padding = 0.05, colour = colour, button = func,
			hover = true, shadow = true, func = flag and "slatro_cocktail_gate" or nil, bbr_button = func, bbr_colour = colour, bbr_flag = flag },
			nodes = { label_node } }
	end
	local function box(w, node) return { n = UIT.C, config = { align = "cm", minw = w, minh = 0.6 }, nodes = { node } } end
	local nodes = { box(3.4, W.bound(p, "name", 0.45, G.C.WHITE)) }
	if model.editable then
		nodes[#nodes + 1] = button(W.bound(p, "state", 0.4, G.C.UI.TEXT_LIGHT), "slatro_cocktail_include", 2.4, G.C.BLUE)
		if model.advanced then
			nodes[#nodes + 1] = box(0.2, text("", 0.3))
			local names = { "Single", "Double", "Triple" }
			for n = 1, 3 do
				local b = button(text(names[n], 0.35, G.C.UI.TEXT_LIGHT), "slatro_cocktail_copies" .. n, 1.1, G.C.BLUE, "can_c" .. n)
				b.config.bbr_cur = "cur" .. n
				nodes[#nodes + 1] = b
			end
		end
	else
		nodes[#nodes + 1] = box(2.4, W.bound(p, "state", 0.4, G.C.WHITE))
		if model.advanced then nodes[#nodes + 1] = box(0.9, W.bound(p, "count", 0.45, G.C.WHITE)) end
	end
	return { n = UIT.R, config = { align = "cm", padding = 0.04 }, nodes = {
		{ n = UIT.R, config = { align = "cm", padding = 0.03 }, nodes = nodes },
		{ n = UIT.R, config = { align = "cm", padding = 0, minh = 0.3 }, nodes = { W.bound(p, "note", 0.3, G.C.UI.TEXT_INACTIVE) } } } }
end

-- The host's action row: Select all / Clear (the right-click's two halves as buttons) and, when the decks span pages, a page selector.
function M.cocktail_actions_node(pages)
	local UIT = G.UIT
	local p = M.state.cocktail_panel
	local function button(label, func, w, colour)
		return { n = UIT.C, config = { align = "cm", minw = w, minh = 0.5, r = 0.1, padding = 0.05, colour = colour, button = func,
			hover = true, shadow = true }, nodes = { text(label, 0.35, G.C.UI.TEXT_LIGHT) } }
	end
	local nodes = { button("Select all", "slatro_cocktail_all", 2.2, G.C.BLUE), { n = UIT.C, config = { minw = 0.15 } },
		button("Clear", "slatro_cocktail_clear", 1.6, G.C.RED) }
	if pages > 1 then
		nodes[#nodes + 1] = { n = UIT.C, config = { minw = 0.8 } }
		nodes[#nodes + 1] = button("<", "slatro_cocktail_prev", 0.6, G.C.ORANGE)
		nodes[#nodes + 1] = { n = UIT.C, config = { align = "cm", minw = 1.9 }, nodes = { W.bound(p, "page", 0.4, G.C.WHITE) } }
		nodes[#nodes + 1] = button(">", "slatro_cocktail_next", 0.6, G.C.ORANGE)
	end
	return { n = UIT.R, config = { align = "cm", padding = 0.03 }, nodes = nodes }
end

-- The size a deck card is drawn at in the editor: vanilla's, scaled so a row of six and its names fit one screen. Pure given G.
function M.cocktail_card_size()
	return (G.CARD_W or 2.05) * M.COCKTAIL_SCALE, (G.CARD_H or 2.8) * M.COCKTAIL_SCALE
end

-- The height of one card area: the card, a margin above it for the xN badge and the strip under it for the deck's name. Pure.
function M.cocktail_area_h(ch) return ch + 0.6 end

-- The PLAIN Cocktail's screen, BMP's tree (ZZ_cocktail.lua:322-384): the show-decks toggle row, a spacer row, the black plate with the
-- two card areas holding every usable deck, and the three hint lines. No names, badges, pages or panel. `areas` = the two native
-- CardAreas (nil without natives: a placeholder of the plate's size). A guest sees the toggle as a text row and "Set by the host".
function M.cocktail_plain_contents(model, areas)
	local UIT = G.UIT
	local out = {}
	if model.editable then
		local toggle = rawget(_G, "create_toggle") and create_toggle({ id = "show_cocktail_decks", label = "Show active decks during run",
			ref_table = M.state, ref_value = "cocktail_show", callback = function() G.FUNCS.slatro_cocktail_stickers() end }) or nil
		out[#out + 1] = { n = UIT.R, config = { padding = 0, align = "cl" }, nodes = { toggle or text("Show active decks during run", 0.4) } }
	else
		out[#out + 1] = { n = UIT.R, config = { padding = 0, align = "cl" }, nodes = {
			text("Decks shown in the run: " .. (model.stickers and "YES" or "NO"), 0.4) } }
	end
	out[#out + 1] = { n = UIT.R, config = { align = "cl", padding = 0.4, minh = 0.4 } }
	local plate = {}
	for i = 1, 2 do
		local a = areas and areas[i]
		plate[i] = { n = UIT.R, config = { align = "cm", padding = 0, no_fill = true }, nodes = {
			a and { n = UIT.O, config = { object = a } } or { n = UIT.C, config = { align = "cm", minw = 10.9, minh = 2.1 } } } }
	end
	out[#out + 1] = { n = UIT.R, config = { align = "cm", minw = 2.5, padding = 0.1, r = 0.1, colour = G.C.BLACK, emboss = 0.05 }, nodes = plate }
	if model.editable then
		local function hint(s, scale) return { n = UIT.R, config = { align = "cl", padding = 0 }, nodes = { text(s, scale, G.C.WHITE) } } end
		out[#out + 1] = hint("Select deck cards to include them", 0.48)
		out[#out + 1] = hint("Shift-click to foil, foiled decks will always be selected", 0.32)
		out[#out + 1] = hint("Right-click to select all, again to clear", 0.32)
	else
		out[#out + 1] = { n = UIT.R, config = { align = "cl", padding = 0 }, nodes = { text("Set by the host", 0.4, G.C.WHITE) } }
	end
	return out
end

-- One screenful of the ADVANCED Cocktail: the toggle row (show-decks toggle with its state word), a spacer, the black plate with the two
-- card rows of the current page, the focus panel, the action row and the hint lines. `areas` = the two native CardAreas (nil without
-- natives: a placeholder of the plate's size). A guest sees the toggle as a text row and no buttons.
function M.cocktail_contents(model, areas)
	if not model.advanced then return M.cocktail_plain_contents(model, areas) end
	local UIT = G.UIT
	local out = {}
	local pg = M.cocktail_page_rows(M.cocktail_shown_rows(model), M.cocktail_page)
	M.cocktail_page = pg.page
	local p = M.state.cocktail_panel
	if model.editable then
		local toggle = rawget(_G, "create_toggle") and create_toggle({ id = "show_cocktail_decks", label = "Show active decks during run",
			ref_table = M.state, ref_value = "cocktail_show", active_colour = G.C.GREEN, callback = function() G.FUNCS.slatro_cocktail_stickers() end }) or nil
		out[#out + 1] = { n = UIT.R, config = { padding = 0, align = "cm" }, nodes = { toggle or text("Show active decks during run", 0.4),
			} }
		out[#out + 1] = { n = UIT.R, config = { padding = 0, align = "cm", minh = 0.5 }, nodes = {
			model.advanced and W.bound(p, "slots", 0.45, G.C.ORANGE) or W.bound(p, "shown", 0.4, G.C.WHITE) } }
	else
		out[#out + 1] = { n = UIT.R, config = { padding = 0, align = "cm" }, nodes = {
			text("Decks shown in the run: " .. (model.stickers and "YES" or "NO"), 0.4) } }
	end
	if model.advanced and not model.editable then
		local head = out[#out]
		head.nodes[#head.nodes + 1] = { n = UIT.C, config = { minw = 0.5 } }
		head.nodes[#head.nodes + 1] = W.bound(p, "slots", 0.45, G.C.ORANGE)
	end
	out[#out + 1] = { n = UIT.R, config = { align = "cl", padding = 0.02, minh = 0.05 } }
	local plate = {}
	local aw = 5.3 * (G.CARD_W or 2.05)
	local ah = M.cocktail_area_h(select(2, M.cocktail_card_size()))
	for i = 1, 2 do
		local a = areas and areas[i]
		plate[i] = { n = UIT.R, config = { align = "cm", padding = 0, no_fill = true }, nodes = {
			a and { n = UIT.O, config = { object = a } } or { n = UIT.C, config = { align = "cm", minw = aw, minh = ah } } } }
	end
	out[#out + 1] = { n = UIT.R, config = { align = "cm", minw = 2.5, padding = 0.08, r = 0.1, colour = G.C.BLACK, emboss = 0.05 }, nodes = plate }
	out[#out + 1] = M.cocktail_panel_node(model)
	local function hint(s) return { n = UIT.R, config = { align = "cm", padding = 0 }, nodes = { text(s, 0.3, G.C.WHITE) } } end
	if model.editable then
		out[#out + 1] = M.cocktail_actions_node(pg.pages)
		out[#out + 1] = hint("Click a deck card, then use the buttons to set it. Right-click also selects or clears every deck.")
		out[#out + 1] = hint("ALWAYS: in every run (up to " .. model.slots .. "). MAYBE: can be picked to fill the other slots. OUT: never.")
	else
		out[#out + 1] = hint("Set by the host")
	end
	return out
end

local function cocktail_signature(view)
	local s = view.settings or {}
	-- the deck kind (simple or advanced) decides the buttons, so a change of deck rebuilds the editor
	return tostring(view.is_host) .. "|" .. tostring(s.ruleset) .. "|" .. tostring(s.deck_mode) .. "|" .. tostring(M.cocktail_deck_key or s.deck)
end

-- BMP's foiled card (ZZ_cocktail.lua:454-461): a draw step that foils the back of a card flagged `bbr_cocktail_forced`. Registered on the
-- first screen, never at chunk scope; the step list is re-sorted the way SMODS does after its own registration.
local foil_step
local function ensure_foil_step()
	if foil_step ~= nil then return end
	foil_step = false
	pcall(function()
		if not (SMODS and SMODS.DrawStep) then return end
		SMODS.DrawStep({ key = "slatro_cocktail_forced", order = 5, conditions = { vortex = false, facing = "back" },
			func = function(self)
				if self.bbr_cocktail_forced and self.children.back then self.children.back:draw_shader("foil", nil, self.ARGS.send_to_shader) end
				-- a tile the server will not take another copy of: the debuffed look
				if self.bbr_cocktail_grey and self.children.back then self.children.back:draw_shader("debuff", nil, self.ARGS.send_to_shader)
				-- a deck that is out of the mix: the greyed look of a played card
				elseif self.bbr_cocktail_out and self.children.back then self.children.back:draw_shader("played", nil, self.ARGS.send_to_shader) end
			end })
		if SMODS.DrawStep.post_inject_class then SMODS.DrawStep:post_inject_class() end
		foil_step = true
	end)
end

M.cocktail_page = 1 -- the page of decks on screen (1-based); show_cocktail resets it when the editor opens fresh
local cocktail_cards = {} --{ card, index, center, area, slot } of the screen being shown: refreshed in place from the server's recipe, never a second truth

-- Where the n deck cards of a page sit, from our own numbers only: the two areas (cocktail_row_of) of width area_w x height area_h,
-- cards cw x ch, one slot each with a small gap and never overlapping (the step is a card plus the gap, or less only when the row would
-- not fit), centred in the row. Returns { {row, x, y}... }, x/y relative to the area's top-left. Pure: nothing here reads a native
-- table, so a texture pack (dark mode) cannot move a card. y leaves the strip above for the xN badge; the strip under holds the name.
function M.cocktail_layout(n, area_w, area_h, cw, ch)
	local per, slots = { 0, 0 }, {}
	for i = 1, n do
		local row = M.cocktail_row_of(i, n)
		per[row] = per[row] + 1
		slots[i] = { row = row, col = per[row] }
	end
	for _, s in ipairs(slots) do
		local count = per[s.row]
		local step = count > 1 and math.min(cw + 0.15, (area_w - cw) / (count - 1)) or 0
		local span = step * (count - 1) + cw
		s.x = (area_w - span) / 2 + (s.col - 1) * step
		s.y = (area_h - ch) * 0.2
	end
	return slots
end

-- The PLAIN editor's slots (BMP's grid): the same two areas, cards stepped evenly across the area (at most a card width apart, so a
-- crowded row overlaps) and centred in it. Same shape as cocktail_layout. Pure.
function M.cocktail_plain_layout(n, area_w, area_h, cw, ch)
	local per, slots = { 0, 0 }, {}
	for i = 1, n do
		local row = M.cocktail_row_of(i, n)
		per[row] = per[row] + 1
		slots[i] = { row = row, col = per[row] }
	end
	for _, s in ipairs(slots) do
		local count = per[s.row]
		local step = count > 1 and math.min(cw, (area_w - cw) / (count - 1)) or 0
		local span = step * (count - 1) + cw
		s.x = (area_w - span) / 2 + (s.col - 1) * step
		s.y = (area_h - ch) / 2
	end
	return slots
end

-- Pin every card of the editor to its slot and give it back its own back sprite when something (a texture pack's set_sprites) swapped it.
-- A plain-editor card is vanilla's size and rises by G.HIGHLIGHT_H when picked (cardarea.lua:472-474); an advanced one is the small card.
function M.cocktail_place()
	local cw, ch = M.cocktail_card_size()
	for _, e in ipairs(cocktail_cards) do
		local c, a = e.card, e.area
		if c and a and a.T and c.T and e.slot then
			if e.plain then
				c.T.w, c.T.h = G.CARD_W, G.CARD_H
				c.T.x, c.T.y, c.T.r = a.T.x + e.slot.x, a.T.y + e.slot.y - M.cocktail_lift(c.highlighted), 0
			else
				c.T.w, c.T.h = cw, ch
				c.T.x, c.T.y, c.T.r = a.T.x + e.slot.x, a.T.y + e.slot.y, 0
			end
			if c.children and c.bbr_own_back and c.children.back ~= c.bbr_own_back then pcall(M.own_back_sprite, c, e.center) end
		end
	end
end

-- One small rounded label hung on a card (align "tr" over its top right corner, "bm" under it); `cfg` adds the colour.
local function pill(card, align, ox, oy, label, scale, tcolour, cfg)
	cfg.align, cfg.r = "cm", 0.08
	return UIBox({ definition = { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR },
		nodes = { { n = G.UIT.C, config = cfg, nodes = { text(label, scale, tcolour) } } } },
		config = { align = align, offset = { x = ox, y = oy }, major = card, parent = card } })
end

-- What hangs on a deck card: its name under it (orange plate on the focused card, dim for a deck that is out of the mix) and its
-- label (cocktail_card_label) across the top: green always, blue maybe, grey out. UIBoxes hung on the card, so the card moves them; rebuilt only when the
-- words change. Render only: every word comes from the server's recipe.
function M.cocktail_decorate(card, name, mode, copies, focused)
	if not (rawget(_G, "UIBox") and card.children) then return end
	local key = name .. "|" .. mode .. "|" .. copies .. "|" .. tostring(focused)
	if card.bbr_cocktail_deco_key == key then return end
	card.bbr_cocktail_deco_key = key
	for _, k in ipairs({ "bbr_count", "bbr_name" }) do
		if card.children[k] then card.children[k]:remove(); card.children[k] = nil end
	end
	local tcol = (mode >= 1 or focused) and G.C.WHITE or G.C.UI.TEXT_INACTIVE
	card.children.bbr_name = pill(card, "bm", 0, 0.04, M.cocktail_tag_name(name), 0.27, tcol,
		{ padding = 0.03, colour = focused and G.C.ORANGE or G.C.CLEAR })
	card.children.bbr_count = pill(card, "tm", 0, 0.2, M.cocktail_card_label(mode, copies), 0.3, G.C.WHITE,
		{ padding = 0.05, colour = mode >= 2 and G.C.GREEN or mode == 1 and G.C.BLUE or G.C.UI.BACKGROUND_INACTIVE, emboss = 0.03 })
end

-- Put the cards (and the show toggle) at the server's recipe: foil = forced; each card's label says what it does. Called after every lobbyState.
function M.cocktail_sync(view)
	if type(view) ~= "table" then return end
	local model = M.cocktail_model(view, cocktail_names)
	local by = {}
	for _, r in ipairs(model.rows) do by[r.index] = r end
	M.state.cocktail_show = model.stickers
	for _, e in ipairs(cocktail_cards) do
		local r = by[e.index]
		if r and e.card and e.plain then
			-- plain: picked = in the mix (the card rises), foil = forced
			e.card.highlighted = r.mode >= 1
			e.card.bbr_cocktail_forced = r.mode >= 2
		elseif r and e.card then
			e.card.bbr_cocktail_forced = r.mode >= 2
			e.card.bbr_cocktail_out = r.mode == 0
			e.card.bbr_cocktail_grey = r.tile.grey
			e.card.bbr_cocktail_refusal = r.tile.refusal
		end
	end
	M.cocktail_refresh_panel(model)
end

-- The focused deck (a recipe index): the last card clicked, else the first one on the page. Also the live words of the panel and the
-- decoration of every card on the page.
function M.cocktail_refresh_panel(model)
	if not model.advanced then return end -- the plain editor has no panel, names or badges: the cards themselves show the mix
	local pg = M.cocktail_page_rows(M.cocktail_shown_rows(model), M.cocktail_page)
	local ok = false
	for _, r in ipairs(pg.rows) do if r.index == M.cocktail_focus then ok = true end end
	if not ok then M.cocktail_focus = pg.rows[1] and pg.rows[1].index or nil end
	local p = M.cocktail_panel_of(model, M.cocktail_focus)
	local t = M.state.cocktail_panel
	if type(t) ~= "table" then t = {}; M.state.cocktail_panel = t end
	t.name, t.state, t.count, t.note = p.name, p.state, p.count, p.note
	for n = 1, 3 do t["can_c" .. n], t["cur" .. n] = p["can_c" .. n], p["cur" .. n] end
	t.slots = "SLOTS " .. model.forced_total .. "/" .. model.slots
	t.page = "Page " .. pg.page .. " of " .. pg.pages
	t.shown = model.stickers and "Shown" or "Hidden"
	local by = {}
	for _, r in ipairs(model.rows) do by[r.index] = r end
	for _, e in ipairs(cocktail_cards) do
		if e.card then
			e.card.bbr_cocktail_focus = (e.index == M.cocktail_focus)
			local r = by[e.index]
			if r then M.cocktail_decorate(e.card, r.name, r.mode, model.advanced and r.tile.copies or 0, e.card.bbr_cocktail_focus) end
		end
	end
end

-- The atlas a deck's own card back is cut from (the key Steamodded's Card:set_sprites reads off a Back: the contrast-specific atlas,
-- else the deck's atlas, else vanilla's "centers"). Pure: the deck's center in, a key out.
function M.back_atlas_key(center, colourblind)
	if type(center) ~= "table" then return "centers" end
	return center[colourblind and "hc_atlas" or "lc_atlas"] or center.atlas or "centers"
end

-- Give `card` the back of the deck `center`: its sheet cell on ITS OWN atlas. Card:set_sprites cuts every back from the atlas of the
-- deck the screen behind happens to be viewing (G.GAME.viewed_back, else the selected back) while the cell is the one passed in, so a
-- card built while the picker shows the Cocktail deck got each deck's cell on the Cocktail's sheet: a wrong deck for a few cells, an
-- empty cell for the rest. The editor's cards therefore never take their sheet from what is being viewed.
local own_back_sprite
function own_back_sprite(card, center)
	local key = M.back_atlas_key(center, G.SETTINGS and G.SETTINGS.colourblind_option)
	local atlas = G.ASSET_ATLAS and G.ASSET_ATLAS[key]
	if not atlas then return end
	local back = Sprite(card.T.x, card.T.y, card.T.w, card.T.h, atlas, center.pos)
	back.states.hover = card.states.hover
	back.states.click = card.states.click
	back.states.drag = card.states.drag
	back.states.collide.can = false
	back:set_role({ major = card, role_type = "Glued", draw_major = card })
	if card.children.back then card.children.back:remove() end
	card.children.back = back
	card.bbr_own_back = back
end
M.own_back_sprite = own_back_sprite

-- The two card areas of the editor. Clicks are per-instance (no wrap of Card:click / Card:highlight): a card asks the server for the
-- recipe the click means and the in-place sync shows the answer. nil when the native constructors are missing.
local function cocktail_shift()
	local held = G.CONTROLLER and G.CONTROLLER.held_keys or {}
	return (held.lshift or held.rshift) and true or false
end

local function cocktail_areas(model, editable)
	if not (rawget(_G, "CardArea") and rawget(_G, "Card") and G.CARD_W and G.CARD_H and G.ROOM and G.P_CENTERS and G.P_CARDS) then return nil end
	-- plain: every usable deck at vanilla size in two areas of BMP's size; advanced: the current page of small cards with room for names
	local plain = not model.advanced
	local shown = plain and M.cocktail_shown_rows(model) or M.cocktail_page_rows(M.cocktail_shown_rows(model), M.cocktail_page).rows
	local areas = {}
	cocktail_cards = {}
	local cw, ch = M.cocktail_card_size()
	local aw, ah = 5.3 * G.CARD_W, M.cocktail_area_h(ch)
	if plain then cw, ch, ah = G.CARD_W, G.CARD_H, 1.03 * G.CARD_H end
	local ok = pcall(function()
		for i = 1, 2 do
			areas[i] = CardArea(G.ROOM.T.x + 0.2 * G.ROOM.T.w / 1.5, G.ROOM.T.h, aw, ah,
				{ card_limit = 5, type = "title", highlight_limit = 999, collection = true })
		end
		local slots = (plain and M.cocktail_plain_layout or M.cocktail_layout)(#shown, aw, ah, cw, ch)
		for i, r in ipairs(shown) do
			local center = G.P_CENTERS[(r.key:gsub("^d_", "b_"))]
			-- One card failing (a mod's odd center) never takes the other decks of the grid with it.
			if center and center.pos then pcall(function()
				local card = Card(G.ROOM.T.x + 0.2 * G.ROOM.T.w / 2, G.ROOM.T.h, cw, ch, G.P_CARDS.empty or G.P_CARDS.S_A, G.P_CENTERS.c_base,
					{ playing_card = i, bypass_back = center.pos })
				own_back_sprite(card, center)
				card.no_ui = true
				card.states.drag.can = false
				local index = r.index
				card.click = function()
					if not editable then return end
					if plain then
						-- click = include toggle, shift-click = foil (forced); the sync shows the server's answer
						local shift = cocktail_shift()
						local recipe = M.cocktail_click(M.state.lobby_view, index, shift)
						if recipe and G.FUNCS.slatro_cocktail_send then
							M.cocktail_say(M.cocktail_card_sounds(M.state.lobby_view, index, shift))
							G.FUNCS.slatro_cocktail_send(recipe)
						end
						return
					end
					M.cocktail_focus = index
					M.cocktail_refresh_panel(M.cocktail_model(M.state.lobby_view, cocktail_names))
					M.cocktail_say({ { "cardSlide1" } })
				end
				-- BMP 1.0.8's hover (ZZ_cocktail.lua Card:hover): the deck's own name and full description through the native
				-- card popup (generate_card_ui as a Back, then G.UIDEF.card_h_popup); no text of ours.
				local bkey = r.key:gsub("^d_", "b_")
				card.stop_hover = function(self)
					if M.cocktail_hover == index then M.cocktail_hover = nil end
					Node.stop_hover(self)
				end
				card.hover = function(self)
					self:juice_up(0.05, 0.03)
					M.cocktail_hover = index
					local c = G.P_CENTERS[bkey]
					if self.bbr_cocktail_refusal then
						-- a greyed tile: the server's refusal text as the tooltip, nothing of ours
						pcall(function()
							self.config.h_popup = { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {
								{ n = G.UIT.C, config = { align = "cm", padding = 0.1, r = 0.1, colour = G.C.BLACK, emboss = 0.05 }, nodes = {
									text(self.bbr_cocktail_refusal, 0.3, G.C.WHITE) } } } }
							self.config.h_popup_config = self:align_h_popup()
							Node.hover(self)
						end)
					elseif c and generate_card_ui and G.UIDEF and G.UIDEF.card_h_popup then
						pcall(function()
							local function loc(key, set) return localize({ type = "name_text", key = key, set = set }) end
							local base = type(c.generate_ui) ~= "function"
							local vars = base and menus().deck_desc_vars(c, loc) or nil
							local proxy = base and setmetatable({ vars = vars }, { __index = c }) or c
							local aut = generate_card_ui(proxy, nil, nil, "Back", {}, false, nil, nil, self)
							if base and aut and aut.main and #aut.main == 0 then
								localize({ type = "descriptions", key = c.key, set = "Back", nodes = aut.main, vars = vars })
							end
							self.ability_UIBox_table = aut
							self.config.h_popup = G.UIDEF.card_h_popup(self)
							self.config.h_popup_config = self:align_h_popup()
							Node.hover(self)
						end)
					end
				end
				local area = areas[slots[i].row]
				area:emplace(card)
				card.sprite_facing, card.facing, card.flipping = "back", "back", nil
				cocktail_cards[#cocktail_cards + 1] = { card = card, index = index, center = center, area = area, slot = slots[i], plain = plain }
			end) end
		end
		-- The grid's positions come from M.cocktail_layout, not from CardArea:align_cards (which a texture pack can change): each area
		-- places its own cards from our slots, and cocktail_place re-pins them every frame.
		for _, a in ipairs(areas) do a.align_cards = function() M.cocktail_place() end end
		pcall(M.cocktail_place)
	end)
	if ok then return areas end
	for _, a in ipairs(areas) do pcall(function() a:remove() end) end
	cocktail_cards = {}
	return nil
end

-- Open the editor. opts.origin says where BACK returns to (see open_overlay); a rebuild in place keeps the one on screen.
function M.show_cocktail(opts)
	local view = M.state.lobby_view
	if type(view) ~= "table" then return end
	local origin = origin_for("cocktail", opts)
	-- which Cocktail this is (simple or advanced) is the deck the editor was opened from; a rebuild in place keeps it
	if not M.overlay_is("cocktail") then
		M.cocktail_page = 1
		M.cocktail_deck_key = (opts and opts.origin and opts.origin.deck_key) or nil
	end
	local model = M.cocktail_model(view, cocktail_names)
	M.cocktail_shown = cocktail_signature(view)
	ensure_foil_step()
	M.cocktail_hover = nil
	-- greys a copies / page button the press of which would do nothing (state from the panel's live words, which come from the recipe);
	-- the copies button the deck has now shows green
	G.FUNCS.slatro_cocktail_gate = function(e)
		local c = e.config
		local panel = M.state.cocktail_panel or {}
		local on = panel[c.bbr_flag]
		c.button = on and c.bbr_button or nil
		c.colour = (c.bbr_cur and panel[c.bbr_cur]) and G.C.GREEN or (on and c.bbr_colour or G.C.UI.BACKGROUND_INACTIVE)
	end
	local function page_to(delta)
		local m = M.cocktail_model(M.state.lobby_view, cocktail_names)
		local pages = M.cocktail_page_rows(M.cocktail_shown_rows(m), 1).pages
		M.cocktail_page = ((M.cocktail_page - 1 + delta) % pages) + 1
		M.cocktail_focus = nil
		M.cocktail_say({ { "cardSlide1" } })
		M.show_cocktail()
	end
	G.FUNCS.slatro_cocktail_prev = function() page_to(-1) end
	G.FUNCS.slatro_cocktail_next = function() page_to(1) end
	local function send_all(make)
		return function()
			local view = M.state.lobby_view
			local recipe, sounds = make(view)
			if recipe and G.FUNCS.slatro_cocktail_send then
				M.cocktail_say(sounds)
				G.FUNCS.slatro_cocktail_send(recipe)
			end
		end
	end
	G.FUNCS.slatro_cocktail_all = send_all(function(v) return M.cocktail_select_all(v), M.cocktail_all_sounds(false) end)
	G.FUNCS.slatro_cocktail_clear = send_all(function(v) return M.cocktail_deselect_all(v), M.cocktail_all_sounds(true) end)
	-- the three buttons of the focus panel (made lazily here, never at chunk scope): each asks the server for the recipe of the focused deck
	local function ask(make, sounds)
		return function()
			local recipe = M.cocktail_focus and make(M.state.lobby_view, M.cocktail_focus)
			if recipe and G.FUNCS.slatro_cocktail_send then
				M.cocktail_say(sounds and sounds(M.state.lobby_view, M.cocktail_focus))
				G.FUNCS.slatro_cocktail_send(recipe)
			end
		end
	end
	G.FUNCS.slatro_cocktail_include = ask(M.cocktail_include_click, M.cocktail_click_sounds)
	for n = 1, 3 do
		G.FUNCS["slatro_cocktail_copies" .. n] = ask(function(v, i) return M.cocktail_set_copies(v, i, n) end,
			function() return M.cocktail_all_sounds(n == 1) end)
	end
	M.state.cocktail_show = model.stickers
	pcall(function()
		local areas = cocktail_areas(model, model.editable)
		M.cocktail_refresh_panel(model)
		open_overlay("cocktail", "slatro_cocktail_back", create_UIBox_generic_options({ back_func = "slatro_cocktail_back", snap_back = true,
			contents = M.cocktail_contents(model, areas) }), nil, origin)
		M.cocktail_sync(view)
	end)
end

-- Right-click on the editor (BMP's R-cursor hook): polled once per frame from picker_tick on the mouse button's press edge, so no
-- Controller method is wrapped. Host only.
local right_was_down = false
function M.cocktail_tick()
	local down = false
	if M.overlay_is("cocktail") then
		local lv = rawget(_G, "love")
		down = lv and lv.mouse and lv.mouse.isDown and lv.mouse.isDown(2) or false
		pcall(M.cocktail_place)
	end
	if down and not right_was_down then
		local view = M.state.lobby_view
		local recipe, sounds
		if messages_of().cocktail_editable(view) then
			recipe, sounds = M.cocktail_right_click(view)
		end
		if recipe and G.FUNCS.slatro_cocktail_send then
			M.cocktail_say(sounds)
			G.FUNCS.slatro_cocktail_send(recipe)
		end
	end
	right_was_down = down
end

-- BMP's chip sprite (assets/{1x,2x}/game_mode_chips.png, atlas bbr_mode_chips registered by serverlatro.lua): a plain Sprite on
-- one 34 px cell of `row`, size x size units; nil when the atlas is not registered (the banner then shows the plate without art).
function M.mode_chip(row, size)
	local atlases = G.ANIMATION_ATLAS
	local atlas = atlases and atlases.bbr_mode_chips
	if not (atlas and rawget(_G, "Sprite")) then return nil end
	return Sprite(0, 0, size or 0.8, size or 0.8, atlas, { x = 0, y = row })
end

-- BACK / Escape of RULES, MATCH RULES and COCKTAIL: reopen the screen this one was opened from, as it was left; else close it. The
-- origin is read from the overlay on screen, so every opener and every in-place rebuild shares the one value.
function M.leave_to_origin()
	local o = M.overlay_is() and M.overlay.origin or nil
	if o and o.kind == "picker" then
		if M.open_picker({ deck_key = o.deck_key, stake = o.stake }) then return true end
	end
	pcall(function() G.FUNCS.exit_overlay_menu() end)
	return false
end

W.cocktail_signature, W.generated = cocktail_signature, generated
end
