-- Works out the opponent's nemesis blind key and text from the server's data. Pure.
--
-- Technical notes:
-- The PvP opponent's "nemesis" blind key and description (BMP 1.0.6 lib/ui.lua:50-97, ui/game/blind_choice.lua). BMP keys the
-- avatar off the opponent's BMP blind_col (1..25). The colour is the OPPONENT's choice, carried by the server push (matchStart.oppCol,
-- the target seat's col): the key comes from server fields only (both lives + that colour), never from native state. When both players are
-- on their last life, BMP swaps to a showdown key by the same index.
-- Pure: no G, no globals. Loaded read-only by the HUD, the blind-select card and the end screen through ctx.load_lib.

local M = {}

-- BMP's blind_col 1..25 order (PVP.UTILS.blind_col_numtokey)
M.ORDER = {
	"bl_tooth", "bl_small", "bl_big", "bl_hook", "bl_ox", "bl_house", "bl_wall", "bl_wheel", "bl_arm", "bl_club",
	"bl_fish", "bl_psychic", "bl_goad", "bl_water", "bl_window", "bl_manacle", "bl_eye", "bl_mouth", "bl_plant",
	"bl_serpent", "bl_pillar", "bl_needle", "bl_head", "bl_flint", "bl_mark",
}

-- BMP's showdown mapping by the same index (lib/ui.lua:66-92)
M.FINALS = {
	"heart", "bell", "acorn", "heart", "heart", "bell", "vessel", "leaf", "vessel", "leaf", "bell", "acorn", "vessel",
	"bell", "acorn", "heart", "bell", "vessel", "leaf", "leaf", "acorn", "leaf", "vessel", "acorn", "heart",
}

M.DESC = { "Face another player,", "most chips wins" }

-- BMP's avatar atlas (assets/{1x,2x}/blind_col.png, `player_blind_col`): an animation atlas, 21 frames of 34 x 34 per row, one row
-- per vanilla blind in blind_chips' own row order, so G.P_BLINDS[key].pos selects the player-silhouette in that blind's colour.
M.ATLAS = "bbr_nemesis_col"
M.ATLAS_FRAMES, M.ATLAS_PX = 21, 34
M.CARD_BLIND = "bl_bbr_nemesis" -- the registered blind centre every PvP surface takes its colour from (boss_colour AC3232)

-- The avatar sprite for a nemesis key. env = { G, AnimatedSprite } (the natives, injected so this file stays pure). The sprite
-- reads from the avatar atlas when the game loaded it, else from vanilla's blind_chips (the chip of that blind). nil when the key
-- names no blind the game knows. Returns sprite, atlas_key_used.
function M.sprite(env, key, size)
	local g = env and env.G
	if not (g and env.AnimatedSprite and g.P_BLINDS and g.ANIMATION_ATLAS) then return nil end
	local def = g.P_BLINDS[key]
	if not (def and def.pos) then return nil end
	local used = g.ANIMATION_ATLAS[M.ATLAS] and M.ATLAS or "blind_chips"
	local atlas = g.ANIMATION_ATLAS[used]
	if not atlas then return nil end
	local sprite = env.AnimatedSprite(0, 0, size, size, atlas, def.pos)
	if sprite.define_draw_steps then
		sprite:define_draw_steps({ { shader = "dissolve", shadow_height = 0.05 }, { shader = "dissolve" } })
	end
	return sprite, used
end

-- True when a live sprite (the HUD's blind chip) is not yet on the avatar atlas + pos for `key` (render-only re-point).
function M.needs_repoint(g, spr, key)
	local def = g and g.P_BLINDS and g.P_BLINDS[key]
	if not (def and def.pos and type(spr) == "table") then return false end
	local want = g.ANIMATION_ATLAS and (g.ANIMATION_ATLAS[M.ATLAS] or g.ANIMATION_ATLAS.blind_chips)
	local a = type(spr.animation) == "table" and spr.animation or {}
	return (want ~= nil and spr.atlas ~= want) or (a.x or 0) ~= (def.pos.x or 0) or (a.y or 0) ~= (def.pos.y or 0)
end

-- Points a live AnimatedSprite at (atlas, pos). Steamodded replaces AnimatedSprite:animate (smods src/overrides.lua:3011) with one
-- that reads the frame row from sprite_args.start_pos, which is captured only by load_sprite_args; set_sprite_pos alone moves
-- the quad once and the next animation frame snaps back to the creation row. So with Steamodded the pos goes through
-- load_sprite_args (it ends in set_sprite_pos); without it (vanilla animate reads animation.y) set_sprite_pos is enough.
function M.repoint(spr, atlas, pos)
	if atlas and spr.atlas ~= atlas then spr.atlas = atlas end
	if type(spr.load_sprite_args) == "function" then
		spr.sprite_pos = { x = pos.x or 0, y = pos.y or 0 }
		spr:load_sprite_args()
	else
		spr:set_sprite_pos(pos)
	end
end

-- BMP's blind_col 1..25 (config.lua:3 default 1 = bl_tooth, the red silhouette). The opponent's colour is the server push's
-- (matchStart.oppCol); anything outside 1..25 falls back to the default.
M.DEFAULT_COL = 1
function M.colour(col)
	if type(col) == "number" and col >= 1 and col <= #M.ORDER and col % 1 == 0 then return col end
	return M.DEFAULT_COL
end

-- The picker (BMP 1.0.6 ui/... blind_col option cycle): the 25 colours as cycle labels, the key/label of the one shown, and the
-- cycle step -> colour. name_of(key) is injected (the shell passes the game's localized blind name); without it a label is the key
-- made readable. PURE.
function M.label(col, name_of)
	local key = M.ORDER[M.colour(col)]
	local n = type(name_of) == "function" and name_of(key) or nil
	if type(n) == "string" and n ~= "" and n ~= "ERROR" then return n end
	return (key:gsub("^bl_", ""):gsub("^%l", string.upper))
end
function M.options(name_of)
	local out = {}
	for i = 1, #M.ORDER do out[i] = M.label(i, name_of) end
	return out
end
-- The colour a cycle step lands on (to_key is the 1-based option index the native cycle reports): nil when it names no colour.
function M.col_from_step(to_key)
	if type(to_key) == "number" and to_key >= 1 and to_key <= #M.ORDER and to_key % 1 == 0 then return to_key end
	return nil
end

local function last_life(n) return type(n) == "number" and n <= 1 end

-- the opponent's nemesis blind key; my_lives / opp_lives are the server's lives (nil = unknown, never a showdown); col = the
-- opponent's BMP blind_col (nil = BMP's default)
function M.key(my_lives, opp_lives, col)
	local i = M.colour(col)
	if last_life(my_lives) and last_life(opp_lives) then return "bl_final_" .. M.FINALS[i] end
	return M.ORDER[i]
end

return M
