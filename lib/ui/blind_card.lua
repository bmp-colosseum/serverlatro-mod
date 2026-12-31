-- Draws the PvP blind card on the blind-select screen: opponent name, avatar, hidden score, and the READY button.
-- Pure; uses only what the caller passes in.
--
-- Technical notes:
-- The PvP blind card on the blind-select screen, BMP 1.0.6 shape (ui/game/blind_choice.lua): the opponent's name in the banner, a
-- nemesis avatar, "????" for the score, the Life or Death panel, and a red READY / green UNREADY button. This file is PURE: it
-- post-patches the node tree vanilla's create_UIBox_blind_choice returned, through a kit the caller supplies
-- (kit = { UIT, C, dyna(spec), sprite(pos), blind_pos(key), blind_colour(key), darken(col, amt) }). It reads no G and no server
-- state itself; hooks/run.lua passes it server fields only (S.VIEW.blindSelect.boss.pvp, the target seat's name, the pvpReady flag).

local M = {}

M.NAME = "Your Nemesis"
M.SCORE = "????"
M.CARD_BLIND = "bl_bbr_nemesis" -- the blind whose boss_colour (G.C.MULTIPLAYER) the banner wears; same as nemesis.CARD_BLIND
M.LABEL = "Ready"-- both states read from the same bound text; the state decides the label

-- the card is the PvP card only when the SERVER says the Boss row is the PvP blind
function M.applies(view)
	local bs = type(view) == "table" and view.blindSelect
	local boss = type(bs) == "table" and bs.boss
	return type(boss) == "table" and boss.pvp == true
end


-- The button: not ready -> a red READY that sends the select; ready (the server's pvpReady.you) -> a green UNREADY that withdraws it.
-- can_select = the server's actions.canSelectBlind (false greys a READY, never an UNREADY).
-- boss_state = the server's blindSelect.boss.state; only CURRENT is the blind on deck. Any other state returns nil: the
-- button is vanilla's (blind_choice_handler greys an Upcoming/Defeated card) and this module leaves it alone.
-- solo (match.solo): the same Ready / Unready as a 2-player match (solo mirrors 2-player; the server decides what the press does).
function M.button_state(you, can_select, boss_state, solo)
	if boss_state ~= "CURRENT" then return nil end
	if you == true then return { label = "Unready", colour = "GREEN", button = "slatro_unready_blind" } end
	if can_select == false then return { label = "Ready", colour = "INACTIVE", button = nil } end
	return { label = "Ready", colour = "RED", button = "select_blind" }
end

function M.colour_of(C, st)
	if st.colour == "INACTIVE" then return C.UI and C.UI.BACKGROUND_INACTIVE or C.GREY end
	return C[st.colour]
end

-- BMP's blind_extras content (blind_choice.lua:53-117): Life / or / Death, vanilla's three-row layout (UI_definitions.lua:1528)
function M.life_or_death(kit)
	local UIT, C = kit.UIT, kit.C
	local function row(text, colour, scale, bump, pop)
		return { n = UIT.R, config = { align = "cm" }, nodes = {
			{ n = UIT.O, config = { object = kit.dyna({ string = text, colours = { colour }, scale = scale, silent = true, pop_delay = pop,
				shadow = true, bump = bump, maxw = 3 }) } },
		} }
	end
	return { n = UIT.R, config = { align = "cm" }, nodes = {
		{ n = UIT.R, config = { align = "cm", padding = 0.07, r = 0.1, colour = { 0, 0, 0, 0.12 }, minw = 2.9 }, nodes = {
			row("Life", C.FILTER, 0.55, true, 4.5),
			row("or", C.WHITE, 0.35, false, 4.5),
			row("Death", C.FILTER, 0.55, true, 4.5),
		} },
	} }
end

-- One frame of the button's func. e = the button element (e.config, e.children[1] = its text node); st = M.button_state(...).
-- st == nil (not the blind on deck): the button is vanilla's again (its own text binding; colour/press are blind_choice_handler's).
function M.label_of(st, model)
	if st then return st.label end
	local v = model.vanilla
	if v and type(v.ref_table) == "table" then return v.ref_table[v.ref_value] end
	return model.text
end

function M.frame(e, st, model, C)
	local cfg = e.config
	model.text = M.label_of(st, model)
	if not st then return end
	local col = M.colour_of(C, st)
	if cfg.colour ~= col then cfg.colour = col end
	if cfg.button ~= st.button then cfg.button = st.button end
	cfg.one_press = false -- reusable: READY and UNREADY are the same button
end

-- depth-first search of a node tree
local function find(node, pred)
	if type(node) ~= "table" then return nil end
	if pred(node) then return node end
	for _, child in ipairs(node.nodes or {}) do
		local hit = find(child, pred)
		if hit then return hit end
	end
	return nil
end
M.find = find

-- Remove the render objects (DynaText / Sprite) a node tree holds in config.object. A replaced node's objects were already created by vanilla
-- (Moveables in G.MOVEABLES, updated every frame) and nothing else will ever remove them once the tree no longer holds them.
--   CLASS: a render object replaced in a node tree with the old one never removed.
local function release(node, UIT)
	if type(node) ~= "table" then return end
	if node.n == UIT.O and type(node.config) == "table" then
		local old = node.config.object
		node.config.object = nil
		if type(old) == "table" and type(old.remove) == "function" then pcall(old.remove, old) end
	end
	for _, child in ipairs(node.nodes or {}) do release(child, UIT) end
end
M.release = release

local function by_id(id) return function(n) return n.config and n.config.id == id end end

-- Post-patch vanilla's Boss card (the tree create_UIBox_blind_choice("Boss") returned). info = { name, key, state, model, UIT... }:
--   name  = the opponent's server name, key = nemesis.key(...), state = M.button_state(...), model = the table the button text binds to.
-- Returns true when the card was patched. Missing pieces are skipped one by one (a changed vanilla layout never throws here).
function M.patch(card, kit, info)
	if type(card) ~= "table" then return false end
	local UIT, C = kit.UIT, kit.C
	-- the select / ready button
	-- The per-frame func is installed whatever the build-time state is (BMP does the same, ui/game/functions.lua pvp_ready_button):
	-- vanilla builds the Boss card while Small is still on deck, and blind_choice_handler recolours it later, so a decision made
	-- here would be stale by the time the boss is current. M.frame decides every frame from the server's state.
	-- info.run_info: the Run Info Blinds tab's panel (create_UIBox_blind_choice(kind, true)). It wears the opponent's name, the avatar and
	-- the hidden score and the Life or Death panel like the select card (BMP shows both); only the state label stays vanilla's.
	local btn = (not info.run_info) and find(card, by_id("select_blind_button")) or nil
	if btn then
		btn.config.func = "slatro_pvp_ready_button"
		-- the label node is bound to the model ONCE, here, and never rebound at runtime (rebinding a live T node crashed
		-- engine/ui.lua update_text); vanilla's own label rides in model.vanilla and M.frame copies it while the card is not on deck
		local t = find(btn, function(n) return n.n == UIT.T end)
		if t then
			local rt, rv = t.config.ref_table, t.config.ref_value
			info.model.vanilla = { ref_table = rt, ref_value = rv }
			info.model.text = M.label_of(info.state, info.model)
			t.config.ref_table, t.config.ref_value, t.config.text = info.model, "text", nil
		end
		if info.state then
			btn.config.one_press = false
			btn.config.colour = M.colour_of(C, info.state)
			btn.config.button = info.state.button
		end
	end
	-- the name banner: the opponent, over the nemesis colour
	local name = find(card, by_id("blind_name"))
	local banner = name and name.nodes and name.nodes[1]
	if banner then
		local col = kit.blind_colour and kit.blind_colour(M.CARD_BLIND) -- BMP: the NEMESIS blind's colour (G.C.MULTIPLAYER red), whatever the avatar
		if col then banner.config.outline_colour, banner.config.colour = col, kit.darken(col, 0.3) end
		local o = find(banner, function(n) return n.n == UIT.O end)
		if o and info.name ~= nil then
			release(o, UIT) -- vanilla's own name text: created, now replaced
			o.config.object = kit.dyna({ string = info.name, colours = { C.WHITE }, shadow = true, float = true, y_offset = -4, scale = 0.45, maxw = 2.8 })
		end
	end
	-- the avatar: the nemesis blind's chip art
	local art = find(card, function(n) return n.config and n.config.minh == 1.5 and n.nodes and n.nodes[1] and n.nodes[1].n == UIT.O end)
	if art then
		local o = art.nodes[1]
		local old = o.config.object
		if type(old) == "table" and type(old.remove) == "function" then pcall(old.remove, old) end
		o.config.object = (kit.avatar and kit.avatar(info.key, 1.4)) or kit.sprite(kit.blind_pos(info.key))
	end
	-- the score: hidden, like BMP's "????"
	local score_row = find(card, function(n) return n.config and n.config.minh == 0.6 and n.config.align == "cm" and n.nodes and #n.nodes >= 3 end)
	local st = score_row and find(score_row, function(n) return n.n == UIT.T end)
	if st then
		st.config.text, st.config.colour, st.config.scale = M.SCORE, C.RED, 0.9
	end
	-- the Life or Death panel replaces the Boss row's "Up the ante" extras
	local extras = find(card, by_id("blind_extras"))
	if extras then
		release(extras, UIT) -- vanilla's three "Up the ante" texts: created, now replaced
		extras.nodes = { M.life_or_death(kit) }
	end
	return true
end

return M
