-- The Almanac draft overlay: choose 1 of the offered deck backs (BMP's almanac_draft layout: three columns, a hint row, buttons).
--
-- Technical notes:
-- Plain file (loaded with ctx.load_lib, no S/F/ctx): the model is pure (the server's offer + a name lookup + the highlighted deck in,
-- the ordered choices out); definition() builds the UIBox tree and needs G at call time only. The deck back art is the deck's own
-- centre (its atlas + pos), the same cell the deck picker cuts; no per-deck branch exists. The description is vanilla's own
-- Back:generate_UI(centre) (the deck picker's hover path, lib/ui/draft.lua), so every "#1#" is filled by the game's loc_vars/config for
-- every deck alike. The status line is live text (ref_table/ref_value), so a refusal's reason shows without rebuilding the overlay.
-- A click highlights (PURPLE column, hint with the deck's name); CONFIRM (only with a highlight) sends. lib/hooks/almanac.lua owns
-- open / close / the click funcs.

local M = {}

M.PICK_FUNC = "slatro_almanac_pick"
M.CONFIRM_FUNC = "slatro_almanac_confirm"
M.PASS_FUNC = "slatro_almanac_pass"

-- "d_abandoned" -> "b_abandoned": the native centre key of a content deck key (the same mapping the cocktail editor uses)
function M.back_key(key) return (tostring(key):gsub("^d_", "b_")) end

-- A stable text for one offer: the overlay is rebuilt only when this changes (a new ante or different choices).
function M.signature(offer)
	if type(offer) ~= "table" then return nil end
	return tostring(offer.ante) .. ":" .. table.concat(offer.choices or {}, ",")
end

-- model(offer, lookup, selected) -> nil | { ante, choices = { { key, back, name, selected } ... }, selected = key|nil, status }
-- lookup(back_key) -> { name = string } or nil; an unknown deck still lists (its key as the name). The caller owns model.status.
function M.model(offer, lookup, selected)
	if type(offer) ~= "table" or type(offer.choices) ~= "table" then return nil end
	local choices = {}
	for _, key in ipairs(offer.choices) do
		local back = M.back_key(key)
		local info = lookup and lookup(back) or nil
		choices[#choices + 1] = { key = key, back = back, name = string.upper(tostring(info and info.name or key)), selected = key == selected }
	end
	return { ante = offer.ante, choices = choices, selected = selected, can_pass = offer.canPass == true, status = { value = "" } }
end

-- the localized deck name: the game's own table (G.localization.descriptions.Back[key].name), else the centre's name; `g` = the game table
function M.lookup_from(g)
	return function(back)
		local center = g and g.P_CENTERS and g.P_CENTERS[back]
		if not center then return nil end
		local loc = g.localization and g.localization.descriptions and g.localization.descriptions.Back
		local entry = loc and loc[back]
		return { name = entry and entry.name or center.name or back }
	end
end

-- the centre as the description reads it: unlocked, so the deck's own loc entry shows (not "Discover at least 75 items")
local function effect_center(center)
	local copy = {}
	for k, v in pairs(center) do copy[k] = v end
	copy.unlocked = true
	copy.unlock_condition = nil
	return copy
end

local function sprite_for(choice)
	local center = G.P_CENTERS and G.P_CENTERS[choice.back]
	if not (center and G.ASSET_ATLAS) then return nil end
	local atlas = G.ASSET_ATLAS[(G.SETTINGS and G.SETTINGS.colourblind_option and center.hc_atlas or center.lc_atlas) or center.atlas or "centers"]
	if not atlas then return nil end
	local s = Sprite(0, 0, G.CARD_W * 0.65, G.CARD_H * 0.65, atlas, center.pos)
	s.states.drag.can = false
	return s
end

-- vanilla's description box of the deck (its name-less body), or nil when the game cannot build it
local function description(choice)
	local center = G.P_CENTERS and G.P_CENTERS[choice.back]
	if not (center and rawget(_G, "Back") and rawget(_G, "UIBox")) then return nil end
	local ok, def = pcall(function() return Back(center):generate_UI(effect_center(center)) end)
	if not (ok and def) then return nil end
	local ok2, ui = pcall(UIBox, { definition = def, config = { offset = { x = 0, y = 0 } } })
	return ok2 and ui or nil
end

local function column(choice)
	local nodes = {}
	local sprite = sprite_for(choice)
	if sprite then
		nodes[#nodes + 1] = { n = G.UIT.R, config = { align = "cm", padding = 0.05 }, nodes = {
			{ n = G.UIT.O, config = { object = sprite } } } }
	end
	nodes[#nodes + 1] = { n = G.UIT.R, config = { align = "cm", padding = 0.05 }, nodes = {
		{ n = G.UIT.T, config = { text = choice.name, scale = 0.34, colour = G.C.WHITE, shadow = true } } } }
	local desc = description(choice)
	if desc then
		nodes[#nodes + 1] = { n = G.UIT.R, config = { align = "cm" }, nodes = { { n = G.UIT.O, config = { object = desc } } } }
	end
	return { n = G.UIT.C, config = { id = "almanac_offer_" .. choice.key, align = "tm", padding = 0.15, minw = 3.7, minh = 3.4, r = 0.12,
		colour = choice.selected and G.C.PURPLE or G.C.BLACK, button = M.PICK_FUNC, ref_table = { key = choice.key }, hover = true, shadow = true }, nodes = nodes }
end

-- The hint under the columns: what a click does, or which deck CONFIRM would add.
function M.hint(model)
	if not model.selected then return "Click a deck to select it." end
	for _, c in ipairs(model.choices) do
		if c.key == model.selected then return "Selected: " .. c.name .. ". Press CONFIRM to add it." end
	end
	return "Click a deck to select it."
end

-- The overlay definition (create_UIBox_generic_options: the standard frame, no BACK and no Esc: the draft must be answered).
function M.definition(model)
	local cols = {}
	for _, c in ipairs(model.choices) do cols[#cols + 1] = column(c) end
	local function row(pad, node) return { n = G.UIT.R, config = { align = "cm", padding = pad }, nodes = { node } } end
	local function words(text, scale, colour, shadow)
		return { n = G.UIT.T, config = { text = text, scale = scale, colour = colour, shadow = shadow } }
	end
	local buttons = {}
	if model.selected then
		buttons[#buttons + 1] = UIBox_button({ button = M.CONFIRM_FUNC, label = { "CONFIRM" }, minw = 3, scale = 0.4, colour = G.C.GREEN, col = true })
	end
	if model.can_pass then buttons[#buttons + 1] = UIBox_button({ button = M.PASS_FUNC, label = { "CONTINUE WITHOUT A DECK" }, minw = 5, scale = 0.4, colour = G.C.ORANGE, col = true }) end
	local stack = {
		row(0.1, words("ADD A DECK - ANTE " .. tostring(model.ante), 0.48, G.C.WHITE, true)),
		{ n = G.UIT.R, config = { align = "cm", padding = 0.1 }, nodes = cols },
		row(0.05, words(M.hint(model), 0.3, G.C.UI.TEXT_LIGHT)),
		row(0.05, { n = G.UIT.T, config = { ref_table = model.status, ref_value = "value", scale = 0.3, colour = G.C.RED } }),
		{ n = G.UIT.R, config = { align = "cm", padding = 0.05 }, nodes = buttons },
	}
	return create_UIBox_generic_options({ no_back = true, no_esc = true,
		contents = { { n = G.UIT.C, config = { align = "cm", padding = 0.1 }, nodes = stack } } })
end

return M
