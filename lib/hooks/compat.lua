-- Connects texture and Blueprint-style mods to our jokers. Does nothing unless such a mod is loaded.
-- The decisions are in lib/compat/texcompat.lua; this file does the actual patching.
--
-- Technical notes:
-- This file is the thin layer that touches the game; every decision is in lib/compat/texcompat.lua (plain Lua, no game access).
-- Nothing is wrapped or written unless the other mod is loaded. Our jokers have keys like j_srv_<x>, and mods written for the vanilla
-- keys do not see them, so we copy the art and the key onto the looks-like copy. Both parts use one map from our keys to vanilla keys,
-- built once from the content.
--   * Art (plain texture packs and Malverk): the looks-like copy takes the atlas / pos / soul_pos of the vanilla center, once at install
--     and again after every Malverk.update_atlas (Malverk writes the vanilla center, then refreshes the cards it knows about). A shared
--     atlas replacement (SMODS.Atlas "Joker") already reaches us, because our centers name that atlas.
--   * Blueprint (stupxd's mod): it decides Blueprint / Brainstorm and "copyable" from card.config.center.key and .blueprint_compat inside
--     its own CardArea:align_cards wrap. For the length of that one call our looks-like copies show the vanilla KEY (texcompat.alias).
--     The copyability flag comes from the content row, was set on the real center at registration, and passes through. Afterwards the
--     real center is put back, unless the call itself replaced it. The joker order it walks is G.jokers.cards, which the renderer keeps
--     in the server's order, so the copy target and the art come from that order. Native G.* is read only to draw, never to decide.
--     Why a wrap and not a lovely patch on Blueprint's core.lua: that file belongs to a third-party mod we neither ship nor pin, and its
--     checks are closure locals. A wrap needs nothing from its source and does nothing when the mod is absent.
-- No game decision is moved here; this only changes how a card LOOKS under another mod.

return function(S, F, ctx)
	local M = {}
	local Tex = ctx.load_lib("lib/compat/texcompat.lua")

	local looks_likes -- srv key -> vanilla key (built once, at install)
	local eligible = {} -- srv key -> true when the looks-like copy wears the default art (read once, before any mirror)
	local aliases = {} -- real center -> the center a third-party mod sees

	local function centers() return G and G.P_CENTERS end

	local function build_looks_likes()
		local pc = centers()
		if type(pc) ~= "table" or not (ctx.content and ctx.content.jokers) then return {} end
		local ok, rows = pcall(ctx.content.jokers)
		return Tex.looks_like_map(ok and rows or {}, function(k) return pc[k] ~= nil end)
	end

	-- Mirror the vanilla art onto every eligible looks-like copy; refresh the cards that wear a changed one. Returns the number of looks-like copies changed.
	local function sync_art()
		local pc = centers()
		if not (looks_likes and type(pc) == "table") then return 0 end
		local changed, n = {}, 0
		for key, vkey in pairs(looks_likes) do
			local looks_like = pc[key]
			if eligible[key] == nil then eligible[key] = Tex.eligible(looks_like) end
			if eligible[key] then
				local animation_steps = Tex.art_to_copy(looks_like, pc[vkey])
				if animation_steps then Tex.copy_art(looks_like, animation_steps); changed[key] = true; n = n + 1 end
			end
		end
		if n > 0 and G.I and type(G.I.CARD) == "table" then
			for _, card in pairs(G.I.CARD) do
				local conf = card.config
				local center = conf and conf.center
				if center and changed[center.key] and card.set_sprites then
					local atlas = G.ASSET_ATLAS and G.ASSET_ATLAS[center.atlas]
					if atlas and card.children and card.children.center then card.children.center.scale = { x = atlas.px, y = atlas.py } end
					pcall(card.set_sprites, card, center)
				end
			end
		end
		return n
	end

	local function alias_for(center)
		if type(center) ~= "table" then return nil end
		local hit = aliases[center]
		if hit ~= nil then return hit or nil end
		local vkey = looks_likes and looks_likes[center.key]
		local vanilla = vkey and centers()[vkey]
		aliases[center] = vanilla and Tex.alias(center, vanilla) or false
		return aliases[center] or nil
	end

	local function restore(swapped, ok, ...)
		-- put the real center back only where the alias is still the card's center: a center the call itself set stays
		for i = 1, #swapped do
			local s = swapped[i]
			if s[1].center == s[3] then s[1].center = s[2] end
		end
		if not ok then error((...), 0) end
		return ...
	end

	local function install_blueprint()
		local bp = rawget(_G, "Blueprint")
		if not (type(bp) == "table" and type(bp.SETTINGS) == "table" and CardArea and type(CardArea.align_cards) == "function") then return false end
		local orig = CardArea.align_cards
		CardArea.align_cards = function(self, ...)
			if self ~= G.jokers or type(self.cards) ~= "table" then return orig(self, ...) end
			local swapped = {}
			for _, card in ipairs(self.cards) do
				local conf = card.config
				local a = conf and alias_for(conf.center)
				if a then swapped[#swapped + 1] = { conf, conf.center, a }; conf.center = a end
			end
			return restore(swapped, pcall(orig, self, ...))
		end
		return true
	end

	local function install_malverk()
		local mv = rawget(_G, "Malverk")
		if not (type(mv) == "table" and type(mv.update_atlas) == "function") then return false end
		local orig = mv.update_atlas
		local function after(...) pcall(sync_art); return ... end
		mv.update_atlas = function(...) return after(orig(...)) end
		return true
	end

	local installed = false
	function M.install()
		if installed then return end -- one wrap per native, whatever calls install again
		installed = true
		looks_likes = build_looks_likes()
		local mv = install_malverk()
		local bp = install_blueprint()
		pcall(sync_art) -- a pack that wrote the vanilla centers at load (take_ownership), or Malverk's first apply, came before us
		if mv or bp then F.logln("compat: malverk=" .. tostring(mv) .. " blueprint=" .. tostring(bp)) end
	end

	return M
end
