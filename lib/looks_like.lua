-- Says which vanilla joker art and name a j_srv_ joker should be drawn as.
-- Our jokers carry no vanilla name on purpose so the game's own name-based logic stays off them. Pure.
--
-- Technical notes:
-- Pure: plain data in, plain data out; no game global. The looks_like copy carries `render_name`, the vanilla center's own name; the draw
-- code reads it. Nothing decides an outcome from it.
--
-- Our jokers register as j_srv_<x> and carry no vanilla `name` on purpose: the game's by-name logic must never DECIDE on them (the server
-- owns every outcome). Vanilla also keys a few DRAW branches on that name -- Hologram's `hologram` soul shader, Invisible Joker's `voucher`
-- shader (card.lua:4439, :4516, copied into the SMODS DrawSteps), plus the four by-name sizes (Half / Photograph / Square / Wee, the row's
-- pixel_size / display_size) -- so none of them could match. ONE generic rule fixes the class for every joker, never a per-item list: the
-- looks-like copy carries `render_name`, the vanilla center's own name, and the fork's draw branches read
-- `(center.render_name or ability.name)` (the retired Steamodded fork PROVENANCE, rev 13). It only says which vanilla look the card wears.
--
-- Callers: serverlatro.lua (registration) and test/looks_like_spec.lua.
--

local PREFIX = "j_srv_"

-- The vanilla key a manifest joker plays as ("j_srv_ride_the_bus" -> "j_ride_the_bus"), or nil for a key outside our namespace.
local function vanilla_key(key)
	if type(key) ~= "string" or key:sub(1, #PREFIX) ~= PREFIX or #key == #PREFIX then return nil end
	return "j_" .. key:sub(#PREFIX + 1)
end

-- The vanilla name a looks-like copy draws as, or nil when it has no vanilla looks-like copy (an MP-exclusive joker) or the game lacks the center.
-- `centers` = the game's center table (G.P_CENTERS), read by the caller at registration.
local function render_name(key, centers)
	local vk = vanilla_key(key)
	local vanilla = vk and type(centers) == "table" and centers[vk] or nil
	if type(vanilla) ~= "table" or type(vanilla.name) ~= "string" or vanilla.name == "" then return nil end
	return vanilla.name
end

-- The render fields a registered looks-like copy must carry to look like its vanilla center: the draw name, the soul add-on, the sprite / card size.
-- `shape` = the content row's { pixel_size, display_size } (any table carrying them). Returns the fields as a plain table (no nil holes), the spec compares it with what registration wrote.
local function expected_fields(key, centers, shape)
	local out = { render_name = render_name(key, centers) }
	local vk = vanilla_key(key)
	local vanilla = vk and type(centers) == "table" and centers[vk] or nil
	if type(vanilla) == "table" and vanilla.soul_pos then out.soul_pos = { x = vanilla.soul_pos.x, y = vanilla.soul_pos.y } end
	if shape then out.pixel_size, out.display_size = shape.pixel_size, shape.display_size end
	return out
end

-- Writes render_name onto every registered looks-like copy center of `rows` (the content's joker rows) that has a vanilla looks-like copy; returns how many.
-- Idempotent. A center that already carries a render_name keeps it (another mod's, or an earlier run).
local function apply(centers, rows)
	local n = 0
	if type(centers) ~= "table" then return n end
	for _, row in ipairs(rows or {}) do
		local key = type(row) == "table" and row.key or nil
		local looks_like = key and centers[key] or nil
		local name = key and render_name(key, centers) or nil
		if type(looks_like) == "table" and name then
			if looks_like.render_name == nil then looks_like.render_name = name end
			n = n + 1
		end
	end
	return n
end

return { vanilla_key = vanilla_key, render_name = render_name, expected_fields = expected_fields, apply = apply }
