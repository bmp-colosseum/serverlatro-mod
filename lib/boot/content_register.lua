-- Mod-load content registration (moved out of the bootstrap, cleanup-b): the server's generated content registered with SMODS at mod
-- load (the SMODS contract). A plain chunk the bootstrap calls ONCE with SMODS and its deps; returns the registration result:
--   gen_counts (owned / registered / failed), text_failed (joker key -> why its text could not render), probe_new_ability (the ability
--   probe, read by the test seam only) and a `log` slot the bootstrap fills once F.logln exists.
-- deps: messages, content (the ONE content store), joker_spec (lib/joker_spec.lua), joker_art (the bootstrap's MP joker art table), state() (the live S), load_file(path) (a loaded chunk).
return function(SMODS, deps)
	local messages, content, JokerSpec = deps.messages, deps.content, deps.joker_spec
	local OUT = {}
	local GEN_COUNTS = { owned = 0, registered = 0, failed = 0 }
	-- A joker that ships no sentence of ours and could not render the game's (messages.looks_like_failed): key -> reason, each logged once.
	-- The card shows its name and messages.TEXT_UNAVAILABLE. The logger is assigned once F.logln exists (below).
	local TEXT_FAILED = {}
	local function text_failed(key, why)
		if TEXT_FAILED[key] == why then return end
		TEXT_FAILED[key] = why
		if OUT.log then pcall(OUT.log, "joker text unavailable: " .. tostring(key) .. " (" .. tostring(why) .. ")") end
	end
	if content.boot() and content.jokers() and SMODS and SMODS.Joker then
		local MP_JOKER_ART = deps.joker_art -- the bootstrap's art table (BMP's bundled PNG per MP joker)
		if SMODS.Atlas then
			for key, png in pairs(MP_JOKER_ART) do
				pcall(function() SMODS.Atlas{ key = "bbr_" .. key, prefix_config = false, path = png, px = 71, py = 95 } end)
			end
		end
		-- The deps joker_spec reads live (lib/joker_spec.lua): the static native content a description renders from, never a decision input.
		-- The ability a fresh card of `center` holds, taken from a card the GAME'S OWN constructor builds (Card:set_ability, card.lua:223),
		-- so every field its loc_vars read exists (Yorick's yorick_discards, Caino's caino_xmult, ...) with no copy of that code and no
		-- per-joker list here. Built once per center (nothing in it depends on the run: To Do List's hand is replaced by the server's
		-- target in the text). G.OVERLAY_MENU is raised while the card is built (set_ability then skips marking the center in
		-- G.GAME.used_jokers). Nothing rolls: while BB.probe_card runs the build, the fork's lovely patch (lovely/poker_hand.toml, behind
		-- card.lua:317) takes the To Do List hand from BB.to_do_hand, a fixed hand, so vanilla's pseudoseed('to_do') roll is skipped and no RNG
		-- state is saved or restored. nil when the game could not build it.
		local ability_cache = {}
		local function new_ability(center)
			local cached = ability_cache[center]
			if cached == false then return nil end -- a failure is remembered: not retried on every render
			if cached then return copy_table(cached) end
			if not (G.GAME and type(G.GAME.hands) == "table" and next(G.GAME.hands)) then return nil end
			local overlay = G.OVERLAY_MENU
			G.OVERLAY_MENU = true
			local ok, card = pcall(function() return BB.probe_card(Card, 0, 0, G.CARD_W, G.CARD_H, nil, center, { bypass_discovery_center = true, bypass_discovery_ui = true, bypass_lock = true }) end)
			local ability = ok and type(card) == "table" and type(card.ability) == "table" and copy_table(card.ability) or nil
			-- removed while the guards are still up: SMODS Card:remove writes G.GAME.used_jokers
			if ok and type(card) == "table" then pcall(card.remove, card) end
			G.OVERLAY_MENU = overlay
			ability_cache[center] = ability or false
			return ability and copy_table(ability) or nil
		end
		OUT.probe_new_ability = new_ability
		local joker_deps = {
			messages = messages, content = content, art = MP_JOKER_ART, failed = text_failed,
			state = deps.state, -- the live S; the specs read it per call
			calc = function(card, context) return BB and BB.calc_joker and BB.calc_joker(card, context) or nil end,
			native = function()
				local env = {}
				if G and G.P_CENTERS and G.localization and G.localization.descriptions and Card then
					env.looks_like = { centers = G.P_CENTERS, loc = G.localization.descriptions.Joker, copy_table = copy_table,
						generate = Card.generate_UIBox_ability_table, new_ability = new_ability }
				end
				if G and G.UIT and G.C and G.C.UI and G.C.UI.TEXT_INACTIVE then env.uit, env.inactive = G.UIT, G.C.UI.TEXT_INACTIVE end
				if G and G.C then env.suits = G.C.SUITS end
				-- vanilla's Blueprint / Brainstorm box (card.lua:812-818 + G.FUNCS.blueprint_compat): the same nodes and colours, the word
				-- from the server's answer; static text, so no per-frame callback and no native ability field is read
				if G and G.UIT and G.C and G.C.GREEN and G.C.RED and G.C.JOKER_GREY and G.C.UI and mix_colours and localize then
					env.compat = function(kind)
						local colour = mix_colours(kind == "compatible" and G.C.GREEN or G.C.RED, G.C.JOKER_GREY, 0.8)
						return { n = G.UIT.C, config = { align = "bm", minh = 0.4 }, nodes = {
							{ n = G.UIT.C, config = { align = "m", colour = colour, r = 0.05, padding = 0.06 }, nodes = {
								{ n = G.UIT.T, config = { text = " " .. localize("k_" .. kind) .. " ", colour = G.C.UI.TEXT_LIGHT, scale = 0.32 * 0.8 } } } } } }
					end
				end
				return env
			end,
		}
		for _, j in ipairs(content.jokers()) do
			-- ART: a BMP joker wears its bundled one-cell PNG; every other joker points at its cell on the vanilla
			-- "Joker" atlas (ax/ay from the generated content). An mp key with no bundled PNG falls back to the plain
			-- Joker cell (0,0) rather than a blank out-of-bounds one.
			-- KNOWN COST (review): no `name` is passed (lib/joker_spec.lua never sets one), so SMODS defaults ability.name to the
			-- key and native's by-name joker logic (calculate_joker's name chain, find_joker('Four Fingers'|'Shortcut'|'Smeared Joker'|
			-- 'Splash')) no longer matches. That is deliberate: passing the vanilla name would revive native
			-- spawn/destroy effects (there is no key-based switch off any more: no registered key is a vanilla one). The server owns every
			-- outcome; the lost native count-up pops and find_joker hand detection return with the steps-driven
			-- count-up / hand-label fill from server.
			local ok = pcall(function() SMODS.Joker(JokerSpec.joker_spec(j, joker_deps)) end)
			if ok then
				GEN_COUNTS.registered = GEN_COUNTS.registered + 1
			else
				GEN_COUNTS.failed = GEN_COUNTS.failed + 1
			end
		end
		-- G2: ownership markers for the remaining content types (all vanilla-shaped keys today).
		local function own_all(cls, list, keyfn)
			local n = 0
			for _, e in ipairs(list or {}) do
				local k = keyfn and keyfn(e) or messages.native_key(e.key)
				if cls and k and pcall(function() cls:take_ownership(k, messages.unbadged({ slatro_generated = true }), true) end) then
					n = n + 1
				end
			end
			return n
		end
		-- Decks: vanilla backs are owned; a manifest deck whose back the native game lacks (d_srv_* -> b_srv_*)
		-- is registered fresh with no behaviour so the native deck picker lists it (messages.register_decks).
		-- `owned` now counts only backs SMODS actually resolved (the old own_all overcounted), so a lower boot-log count is not a regression.
		-- The BMP deck art atlases (messages.DECK_ART names them); registered BEFORE the backs so the keys resolve.
		if SMODS.Atlas then
			for key, png in pairs(messages.DECK_ATLAS_PNG) do
				pcall(function() SMODS.Atlas{ key = key, prefix_config = false, path = png, px = 71, py = 95 } end)
			end
		end
		local decks_owned, decks_fresh = messages.register_decks(SMODS.Back, content.decks())
		GEN_COUNTS.registered = GEN_COUNTS.registered + decks_fresh
		GEN_COUNTS.owned = GEN_COUNTS.owned + decks_owned
		-- Consumables: owned when native has the center; BMP's Asteroid (no native center) is registered fresh with
		-- its bundled atlas (registered first so the key resolves), see messages.register_consumables.
		if SMODS.Atlas then
			for key, png in pairs(messages.CONSUMABLE_ATLAS_PNG) do
				pcall(function() SMODS.Atlas{ key = key, prefix_config = false, path = png, px = 71, py = 95 } end)
			end
		end
		local cons_owned, cons_fresh = messages.register_consumables(SMODS.Consumable, content.consumables(), function() return BB.server_run() end)
		GEN_COUNTS.registered = GEN_COUNTS.registered + cons_fresh
		GEN_COUNTS.owned = GEN_COUNTS.owned + cons_owned
			+ own_all(SMODS.Voucher, content.vouchers())
			+ own_all(SMODS.Tag, content.tags())
			+ own_all(SMODS.Blind, content.blinds()) -- vanilla boss blinds (bl_*): mark ours; Nemesis is fresh below
		-- G2: stakes. The 8 vanilla (stake_white..stake_gold) are taken ownership of; the 3 BMP stakes
		-- (mp = true) have NO native center, so the deck/stake election can't list them -- register them
		-- fresh (like the MP jokers) so they become selectable. Server owns ALL stake behavior (the real
		-- modifiers are applied server-side via Stake.mods()), so these carry no `modifiers` fn and empty
		-- applied_stakes; `above_stake` chains their order after the previous stake (gold -> planet -> ...).
		-- ART: the bundled BMP stake atlas (assets/{1x,2x}/stakes-chips.png, 29x29 grid). Art is a RENDER
		-- concern and the PNG is a mod asset, so the sprite table lives HERE, not in the generated content --
		-- the server has no business knowing a PNG's grid layout. An unmapped mp key falls back to the
		-- gold-chip placeholder in the default `chips` atlas.
		local MP_STAKE_ART = {
			stake_planet        = { x = 0, y = 0 },
			stake_spectral      = { x = 1, y = 0 },
			stake_spectral_plus = { x = 2, y = 0 },
		}
		-- prefix_config = false: the stakes below reference "bbr_stakes" unprefixed (their own prefix_config
		-- is off), and SMODS would otherwise register this atlas under the mod-prefixed key -- a mismatch.
		pcall(function() SMODS.Atlas{ key = "bbr_stakes", prefix_config = false, path = "stakes-chips.png", px = 29, py = 29 } end)
		-- mod-coexistence L8 (lazy registration): these MP stakes join the native stake pool at boot and so are visible offline. SMODS.Stake has
		-- no omit / in_pool, and moving entries in or out of G.P_CENTER_POOLS.Stake at runtime races start_run and shifts other mods' stakes,
		-- so they are NOT gated here; they register lazily (when a lobby or server run first opens) in L8.
		if content.stakes() and SMODS.Stake then
			local prev = nil
			for _, s in ipairs(content.stakes()) do
				if s.mp then
					local above, art = prev, MP_STAKE_ART[s.key]
					local ok = pcall(function()
						SMODS.Stake(messages.unbadged{
							key = s.key, prefix_config = false,
							name = s.name, unlocked = true, applied_stakes = {},
							-- native G.GAME.modifiers is a RENDER input here (the select screen's reward line, UI_definitions.lua:1552): fill from server it the
							-- server stake's rules (generated from the Stake enum), as SMODS.setup_stake does for the 8 vanilla ones. Native never decides from
							-- them only because of gates elsewhere: the sticker polls are dead while a shelf row is fed (shop_build make_main builds shelf rows with Card()), pack
							-- jokers are built with Card() (packs_build.lua), and scaling reaches native only on the pass path (hooks/blind.lua get_blind_amount).
							modifiers = function()
								local m = G.GAME.modifiers
								if s.noSmallReward then m.no_blind_reward = m.no_blind_reward or {}; m.no_blind_reward.Small = true end
								m.scaling = s.scaling
								if s.eternals then m.enable_eternals_in_shop = true end
								if s.perishables then m.enable_perishables_in_shop = true end
								if s.rentals then m.enable_rentals_in_shop = true end
							end,
							above_stake = above,
							atlas = art and "bbr_stakes" or nil,
							pos = art or { x = 2, y = 1 },
							sticker_pos = art and { x = 3, y = 1 } or nil,
							loc_txt = messages.stake_loc(s.name, s.text, art ~= nil),
						})
					end)
					GEN_COUNTS[ok and "registered" or "failed"] = GEN_COUNTS[ok and "registered" or "failed"] + 1
				elseif pcall(function() SMODS.Stake:take_ownership(s.key, messages.unbadged({ slatro_generated = true }), true) end) then
					GEN_COUNTS.owned = GEN_COUNTS.owned + 1
				end
				prev = s.key
			end
		end
		-- BMP's PvP avatar atlas (assets/{1x,2x}/blind_col.png, GPL-3.0, see assets/NOTICE.md): an animation atlas, 21 frames of 34 x 34,
		-- rows in blind_chips' order. Drawn by lib/ui/nemesis.lua (sprite); a missing atlas falls back to the vanilla chip there.
		pcall(function() SMODS.Atlas{ key = "bbr_nemesis_col", prefix_config = false, path = "blind_col.png", atlas_table = "ANIMATION_ATLAS", frames = 21, px = 34, py = 34 } end)
		-- BMP's lobby banner chips (assets/{1x,2x}/game_mode_chips.png, GPL-3.0, see assets/NOTICE.md): 21 frames of 34 x 34, one row per mode.
		pcall(function() SMODS.Atlas{ key = "bbr_mode_chips", prefix_config = false, path = "game_mode_chips.png", atlas_table = "ANIMATION_ATLAS", frames = 21, px = 34, py = 34 } end)
		-- G2: the NEMESIS blind -- PvP blind rows had no native center (bl_ key), so the boss row wore
		-- native's own rolled boss during PvP antes. Registered fresh; never rolled naturally (our
		-- get_new_boss wrap + blind_choices fill from server select it deliberately for pvp rows).
		pcall(function()
			SMODS.Blind(messages.session_only(messages.unbadged{
				key = "bl_bbr_nemesis", prefix_config = false,
				name = "Your Nemesis", dollars = 5, mult = 1, discovered = true, -- mult 1 is what every BMP version registers (BMP 1.0.6 objects/blinds/nemesis.lua:22); the goal number is the server's (BlindRow.reference) -- (no_mod_badges comes from messages.unbadged: BMP's card has no mod badge, SMODS ui.lua blind_choice adds one per fresh blind)
				boss = { min = 100, max = 100 }, -- out of natural roll range
				boss_colour = rawget(_G, "HEX") and HEX("AC3232") or nil,
				atlas = "blind_chips", pos = { x = 0, y = 4 }, -- placeholder chip art
				no_collection = true, -- never in the vanilla blind collection; in_pool is false (no in_session): only get_new_boss's add-on picks it, by key
				loc_txt = { name = "Your Nemesis", text = deps.load_file("lib/ui/nemesis.lua")().DESC }, -- BMP 1.0.6 wording
			}))
			GEN_COUNTS.registered = GEN_COUNTS.registered + 1
		end)
	end
	OUT.gen_counts, OUT.text_failed = GEN_COUNTS, TEXT_FAILED
	return OUT
end
