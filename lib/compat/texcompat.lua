-- Helps texture-pack and Blueprint-style mods work with our jokers, which use their own j_srv_ names.
-- Only answers which art and which vanilla key to use. Used by lib/hooks/compat.lua. Pure; no game access.
--
-- Technical notes:
-- Our jokers are registered as j_srv_<x> while other mods target the vanilla keys; one generic rule maps srv key -> vanilla key.
-- It answers two questions: which art a looks_like copy must wear, and which key a Blueprint-style mod should see.
--
-- Our jokers are re-registered under j_srv_<x> keys while a third-party mod that touches jokers targets the VANILLA keys. Two things
-- follow, and this file answers both with ONE generic rule (srv key -> the vanilla key it plays as), never a per-item list:
--
--  1. ART. A texture mod replaces a vanilla joker's art either by swapping the shared atlas (SMODS.Atlas "Joker": our centers name that
--     atlas too, so it already reaches us) or by writing atlas / pos / soul_pos onto the VANILLA center (Malverk alt textures keyed by
--     center key, take_ownership packs). The second kind never reaches the looks-like copy. art_to_copy() says what the looks-like copy must copy so it wears
--     what the vanilla center wears; a looks-like copy that wears its own art (BMP's bundled one-cell atlases) is never eligible.
--  2. BLUEPRINT. stupxd's Blueprint mod decides "is this Blueprint / Brainstorm" and "may this joker be copied" from
--     card.config.center.key and center.blueprint_compat, both read in its own closures. alias() builds the center such a read must
--     see for a looks-like copy: the vanilla KEY only; blueprint_compat falls through to the real center, which carries the content row's flag from registration (lib/joker_spec.lua).
--
-- Callers: lib/hooks/compat.lua (the shell) and test/texcompat_spec.lua. Nothing here decides an outcome: it only mirrors how a card looks.
--

local PREFIX = "j_srv_"

-- The vanilla key a manifest joker plays as ("j_srv_ride_the_bus" -> "j_ride_the_bus"), or nil for a key outside our namespace.
local function vanilla_key(key)
	if type(key) ~= "string" or key:sub(1, #PREFIX) ~= PREFIX or #key == #PREFIX then return nil end
	return "j_" .. key:sub(#PREFIX + 1)
end

-- srv key -> vanilla key for every row whose vanilla center exists. `rows` = the content's joker rows, `has_center(key)` = the game has it.
local function looks_like_map(rows, has_center)
	local map = {}
	for _, row in ipairs(rows or {}) do
		local k = type(row) == "table" and row.key or nil
		local v = vanilla_key(k)
		if v and has_center(k) and has_center(v) then map[k] = v end
	end
	return map
end

-- A looks-like copy wears the game's default art when its atlas is its set's own (the game names a set's default atlas after the set). Read ONCE,
-- before anything is mirrored onto it: a looks-like copy on its own atlas (BMP's bundled art) never follows a vanilla texture.
local function eligible(looks_like)
	return type(looks_like) == "table" and looks_like.atlas ~= nil and looks_like.atlas == looks_like.set
end

local function same_pos(a, b)
	if not a and not b then return true end
	if type(a) ~= "table" or type(b) ~= "table" then return false end
	return a.x == b.x and a.y == b.y
end

local function copy_pos(p)
	if type(p) ~= "table" then return p end
	return { x = p.x, y = p.y }
end

-- What the looks-like copy must copy to wear what the vanilla center wears, or nil when it already does.
-- -> { atlas = "..", pos = {x,y} | nil, soul_pos = {x,y} | false }
local function art_to_copy(looks_like, vanilla)
	if type(looks_like) ~= "table" or type(vanilla) ~= "table" or vanilla.atlas == nil then return nil end
	if looks_like.atlas == vanilla.atlas and same_pos(looks_like.pos, vanilla.pos) and same_pos(looks_like.soul_pos, vanilla.soul_pos) then return nil end
	return { atlas = vanilla.atlas, pos = copy_pos(vanilla.pos), soul_pos = vanilla.soul_pos and copy_pos(vanilla.soul_pos) or false }
end

local function copy_art(looks_like, art)
	looks_like.atlas, looks_like.pos, looks_like.soul_pos = art.atlas, art.pos, art.soul_pos
end

-- The center a third-party mod must see for a looks-like copy: the vanilla key only; every other read (blueprint_compat included) falls through to the
-- real center (the metatable), so nothing else about the card changes. `vanilla` is the vanilla center of the same joker.
local function alias(center, vanilla)
	return setmetatable({ key = vanilla.key }, { __index = center })
end

return {
	vanilla_key = vanilla_key,
	looks_like_map = looks_like_map,
	eligible = eligible,
	art_to_copy = art_to_copy,
	copy_art = copy_art,
	alias = alias,
}
