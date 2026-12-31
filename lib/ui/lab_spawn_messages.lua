-- Lab spawn panel wiring: opens the panel (Ctrl+L or the LAB button), sends the create request and shows the reply.
--
-- Technical notes:
-- The Lab spawn panel: during a Lab run the player opens a panel (Ctrl+L or the LAB button), picks something to create, and the server creates it (labSpawn).
-- The Run tab sets money, hands, discards, hand size, ante and boss (labSet); EXPORT writes the setup as scenario JSON (labExport).
-- This module only sends actions and shows the reply through the generic create steps.
--
-- Layout + view-model + payload builders: lib/ui/lab_spawn.lua (pure, specced). This file is the wiring: the overlay, the card areas, the
-- ONE G.FUNCS dispatcher (slatro_ls, the action rides the button's ref_table), the hotkey poll and the export file.
--

return function(S, F, ctx)
	local M = {}

	local STATE = nil -- the panel's state (module-private; the overlay rebuilds from it)
	local PANEL = nil -- the overlay UIBox M.open built; a toast routes to the panel only while G.OVERLAY_MENU is still this one
	local open_ui = nil -- the HUD LAB button's UIBox
	local key_was_down = false
	local three_was_down = false -- the Collection's spawn key (3, as BMP practice mode / DebugPlus)
	local TOAST = nil -- the toast box shown over the native Collection (one at a time)
	local collect_live = false -- a Collection pick was clicked under the overlay now open: the run keeps running behind it (sync_collection)
	local TOAST_SECONDS, TOAST_DY = 3, -5.6 -- real seconds on screen; room units above centre (the top of the screen, clear of the hover box)

	-- kit / lab_run / the plain popup / the view loader are the two Lab wiring modules' shared helpers (lib/ui/lab_messages_common.lua)
	local W = ctx.load_lib("lib/ui/lab_messages_common.lua").new(S, F, ctx)
	local kit, lab_run = W.kit, W.lab_run
	local lib = W.view_lib("lib/ui/lab_spawn.lua")
	local rewind = W.view_lib("lib/ui/lab_rewind.lua") -- the host-only UNDO / REDO / RESTART row under the LAB button
	local rewind_ui = nil -- that row's UIBox
	local LAB_BUTTON_DY, REWIND_DY = 3.1, 3.7 -- room units below the top-right corner: under the consumable slots (G.consumeables spans y 0..0.95*CARD_H ~ 2.6, plus its count label), so the LAB button and the rewind row never cover them
	local logged_missing = {} -- keys already logged as having no native center (once each)
	local function content() return ctx.content and ctx.content.raw() or {} end -- the content store's table in force
	local function state()
		if not STATE then STATE = lib().new_state() end
		return STATE
	end
	function M.test_state() return state() end

	-- The ruleset of the run, as the server named it (S.RULESET): picks the bundle's unavailable lists in generated/content.lua.
	local function ruleset() return S.RULESET end

	-- A toast. While the overlay is open a popup would draw underneath it (game.lua:2823 attention_text before :2859 OVERLAY_MENU), so the
	-- panel shows it as its own status line and rebuilds; with no overlay it is the normal popup. `tone` = "good" | "bad".
	local function drop_toast()
		if TOAST then local t = TOAST; TOAST = nil; pcall(function() t:remove() end) end
	end

	-- A toast over an overlay that is not the panel (the native Collection): its own small box drawn as an ALERT instance, which the game
	-- draws AFTER G.OVERLAY_MENU (game.lua:2876). One at a time; it removes itself after TOAST_SECONDS of real time (an overlay pauses the run).
	local function overlay_toast(text, tone)
		drop_toast()
		local box
		pcall(function()
			box = UIBox({ definition = lib().toast_box(kit(), text, tone),
				config = { align = "cm", offset = { x = 0, y = TOAST_DY }, major = G.ROOM_ATTACH, bond = "Weak", instance_type = "ALERT" } })
		end)
		if not box then return false end
		TOAST = box
		if G.E_MANAGER and Event then
			pcall(function()
				G.E_MANAGER:add_event(Event({ trigger = "after", delay = TOAST_SECONDS, timer = "REAL", blocking = false, blockable = false,
					func = function() if TOAST == box then drop_toast() end; return true end }))
			end)
		end
		return true
	end

	local function notify(text, tone)
		if G and G.OVERLAY_MENU and G.OVERLAY_MENU ~= PANEL and overlay_toast(text, tone) then return end
		if G and STATE and PANEL and G.OVERLAY_MENU == PANEL then
			lib().set_status(STATE, text, tone)
			-- the click that got us here may be on a card the rebuild removes: rebuild on the next event, never inside the click;
			-- a late reply must not reopen the panel over whatever overlay replaced it
			local rebuild = function() if PANEL and G.OVERLAY_MENU == PANEL then M.open() end; return true end
			if G.E_MANAGER and Event then
				pcall(function() G.E_MANAGER:add_event(Event({ func = rebuild })) end)
			else
				pcall(M.open)
			end
			return
		end
		W.popup(text, tone)
	end

	-- ---- the overlay ---------------------------------------------------------------------------------------------
	local function native_center(key)
		local k = ctx.messages and ctx.messages.native_key and ctx.messages.native_key(key) or key
		return G.P_CENTERS[k]
	end

	-- One card area per grid row, each filled with the page's picks as real native cards; a click on a card is the pick.
	-- A pick with no native center is not dropped: it lands in view.missing and the layout shows it as a text button.
	local function build_areas(view, st)
		local areas = {}
		view.missing = {}
		local grid = lib().GRID[view.tab]
		if not grid then return areas end
		for r, width in ipairs(grid) do
			local area = CardArea(G.ROOM.T.x + 0.2 * G.ROOM.T.w / 2, G.ROOM.T.h,
				(grid[1] == 4 and 4.6 or 5.4) * G.CARD_W * 0.8, 0.95 * G.CARD_H * 0.8,
				{ card_limit = width, type = "title", highlight_limit = 0, collection = true })
			areas[r] = area
			for _, it in ipairs(view.rows[r] or {}) do
				local center = native_center(it.key)
				if not center then
					view.missing[#view.missing + 1] = it
					if not logged_missing[it.key] then
						logged_missing[it.key] = true
						if F.logln then F.logln("lab spawn: no native center for " .. tostring(it.key) .. "; shown as a text button") end
					end
				else
					local card = Card(area.T.x + area.T.w / 2, area.T.y, G.CARD_W * 0.8, G.CARD_H * 0.8, nil, center,
						{ bypass_discovery_center = true, bypass_discovery_ui = true })
					card.click = function() M.spawn_pick(it.key, it.name) end
					area:emplace(card)
				end
			end
		end
		return areas
	end

	function M.open()
		if not lab_run() then return false end
		local st = state()
		local L = lib()
		local view = L.view(content(), st, ruleset())
		st.page = view.page
		pcall(function()
			G.FUNCS.overlay_menu({ definition = create_UIBox_generic_options({ back_func = "slatro_ls_back",
				contents = L.menu_content(kit(), view, st, build_areas(view, st), content()) }) })
		end)
		PANEL = G.OVERLAY_MENU
		return true
	end

	-- ---- actions -------------------------------------------------------------------------------------------------
	-- Render the creates of an accepted reply through the generic stream, then the numbers/rows through the view.
	local function render_reply(r, pre_view)
		local L = lib()
		local _, uids = L.create_entries(r.replay)
		if r.view then F.view_take_update(r.view) end
		-- render_discard_steps is used only as the generic create path (hold -> animation -> release); its "discard" stream kind is incidental.
		if #uids > 0 then
			pcall(F.render_discard_steps, r.replay, r.view, pre_view, nil, nil, r.events)
		end
		if r.view then
			pcall(F.apply_view, r.view)
			-- the owner's number / row writers from the reply's view (a labSet money / hands change shows in every phase)
			local rn = F.render.renderer
			if rn and rn.write_view then pcall(rn.write_view, r.view) end
		end
	end

	local function send(typ, extra, on_ok)
		local pre_view = S.VIEW
		local sent = F.action(typ, extra, function(r, why)
			if not (r and r.accepted) then notify(lib().refusal_text(r, why), "bad"); return end
			render_reply(r, pre_view)
			if on_ok then on_ok(r) end
		end, {})
		return sent ~= false
	end

	-- A spawn of one pick (`kind` = the messages kind; the Cards tab passes "card").
	-- `st` = the state the payload is built from (default: the panel's; a Collection click passes the panel's with its enhancement / seal).
	function M.spawn(kind, key, name, st)
		local L = lib()
		st = st or state()
		return M.send_spawn(L.spawn_json(st, kind, key), (kind == "card" and L.card_name(st)) or name or key)
	end

	-- The one labSpawn send (single pick or key list): its reply plays the confirmation sound and toasts `name`.
	function M.send_spawn(json, name)
		return send("labSpawn", ',"spawn":' .. json, function()
			if play_sound then pcall(play_sound, "generic1") end
			notify(lib().toast_spawned(name), "good")
		end)
	end

	-- SPAWN ALL: every item of the current tab, ONE labSpawn carrying the key list and the panel's edition / sticker / force toggles.
	-- The server spawns them in order and answers once (a key it cannot place without force is skipped there); the keys are the tab's
	-- pool as the panel shows it, never looped here.
	function M.spawn_all()
		local L = lib()
		local st = state()
		local kind = L.kind_of_tab(st.tab)
		if not kind then return false end
		local keys = L.pool_keys(content(), st.tab, ruleset())
		if #keys == 0 then return false end
		return M.send_spawn(L.spawn_json(st, kind, nil, keys), "ALL " .. #keys)
	end

	-- ---- the native Collection -------------------------------------------------------------------
	-- During a Lab run a click on a card (or tag) of the native Collection, or the 3 key while hovering it (BMP practice mode's and
	-- DebugPlus's gesture), sends the same labSpawn the panel sends. Nothing is created here: the server creates, the reply renders
	-- through the generic create stream (render_reply). The hook is PER INSTANCE (node.click on the Collection's own cards, the way the
	-- panel's tiles work): no native function is wrapped or patched, and a card that is not a pick keeps its vanilla click. The native
	-- node is read only to learn WHAT was clicked (its center key / seal / tag key), never to decide whether the spawn is allowed.
	local function describe(node)
		if type(node) ~= "table" then return nil end
		local conf = node.config
		if type(conf) ~= "table" then return nil end
		-- a tag of the Tags page (tag.lua Tag:generate_UI: tag_sprite.config.tag); a tag held in the run has its HUD box
		if type(conf.tag) == "table" and type(conf.tag.key) == "string" then
			if conf.tag.HUD_tag then return nil end
			return { tag = conf.tag.key }
		end
		local area = node.area
		if not (type(area) == "table" and type(area.config) == "table" and area.config.collection) then return nil end
		if type(conf.center) ~= "table" then return nil end
		return { set = conf.center.set, key = conf.center.key, seal = node.seal }
	end

	function M.collect(pick, node)
		if not lab_run() then return false end
		if not (G.OVERLAY_MENU and G.OVERLAY_MENU ~= PANEL) then return false end -- a pick is a click in the open Collection, nowhere else
		local L = lib()
		collect_live = true
		if node and node.juice_up then pcall(function() node:juice_up(0.3, 0.3) end) end
		if pick.kind == "edition" then
			state().edition = pick.edition
			if play_sound then pcall(play_sound, "generic1") end
			notify(L.toast_edition(pick.edition), "good")
			return true
		end
		return M.spawn(pick.kind, pick.key, pick.name, L.collection_state(state(), pick))
	end

	-- Make `node` a pick when it is one (once per node; the answer is kept on the node, false = not a pick). true = it is a pick.
	local function arm(node)
		if type(node) ~= "table" then return false end
		local known = rawget(node, "slatro_collect")
		if known ~= nil then return known ~= false end
		local native = ctx.messages and ctx.messages.native_key or nil
		local pick = lib().collection_pick(content(), describe(node), native)
		node.slatro_collect = pick or false
		if not pick then return false end
		node.click = function(self) M.collect(pick, self or node) end
		-- A Lab run spawns anything, so its Collection shows every pick face up, whatever the profile has discovered (a display card
		-- only: the profile's discovery is not touched). As DebugPlus builds its own cards (bypass_discovery_center / _ui).
		if type(node.params) == "table" and type(node.set_sprites) == "function" and pick.kind ~= "card" then
			pcall(function()
				node.params.bypass_discovery_center, node.params.bypass_discovery_ui, node.params.bypass_lock = true, true, true
				node.bypass_discovery_center, node.bypass_discovery_ui, node.bypass_lock = true, true, true
				node:set_sprites(node.config.center)
				if pick.kind == "edition" and pick.edition ~= "NONE" then node:set_edition(node.config.center.key, true, true) end
			end)
		elseif pick.kind == "tag" and type(node.set_sprite_pos) == "function" then
			pcall(function()
				local tag = node.config.tag
				tag.hide_ability = nil
				node:set_sprite_pos(tag.pos)
			end)
		end
		if type(node.states) == "table" and type(node.states.click) == "table" then node.states.click.can = true end
		return true
	end

	local function hovered()
		local c = G.CONTROLLER
		return type(c) == "table" and type(c.hovering) == "table" and c.hovering.target or nil
	end

	-- Per frame while a Lab run shows an overlay that is not the panel: arm the Collection page's cards (G.your_collection, the areas the
	-- native and Steamodded builders fill and re-fill on a page turn) and whatever the cursor is over (the Tags page's tags are not cards).
	local function sync_collection()
		if not (G.OVERLAY_MENU and G.OVERLAY_MENU ~= PANEL) then three_was_down = false; collect_live = false; return end
		-- Options and every Collection page pause the game (button_callbacks.lua:1381-1444), and a held action's reply completes only
		-- when it is not paused (lib/action.lua): after a pick the run runs on behind the overlay, like behind the Lab panel (which never
		-- pauses), so the spawn lands at once and the next click is not refused as "waiting for server". Leaving the overlay ends it.
		if collect_live and type(G.SETTINGS) == "table" then G.SETTINGS.paused = false end
		if type(G.your_collection) == "table" then
			for _, area in ipairs(G.your_collection) do
				for _, card in ipairs(type(area) == "table" and type(area.cards) == "table" and area.cards or {}) do arm(card) end
			end
		end
		-- the Tags page's tags are sprites, not cards (tag.lua Tag:generate_UI)
		for _, sprite in ipairs(type(G.I) == "table" and type(G.I.SPRITE) == "table" and G.I.SPRITE or {}) do
			if rawget(sprite, "slatro_collect") == nil and type(sprite.config) == "table" and sprite.config.tag ~= nil then arm(sprite) end
		end
		local over = hovered()
		local active = over ~= nil and arm(over)
		local three = false
		pcall(function() three = love.keyboard.isDown("3") end)
		if three and not three_was_down and active then over:click() end
		three_was_down = three
	end

	function M.spawn_pick(key, name)
		local kind = lib().kind_of_tab(state().tab)
		if not kind or kind == "card" then return false end
		return M.spawn(kind, key, name)
	end

	function M.apply_run()
		local L = lib()
		local json = L.set_json(state())
		if not json then notify("NOTHING CHANGED", "bad"); return false end
		return send("labSet", ',"set":' .. json, function(r)
			L.seed_run(state(), r.view)
			M.open()
		end)
	end

	function M.export()
		local L = lib()
		F.request("labExport", "", function(line, why)
			local d = line and F.decode(line)
			if not (d and type(d.scenario) == "table") then
				-- a refusal: the same parse as every other reply, so the server's own English (reason.params.message) is shown
				local r = line and F.parse_reply("labExport", line) or nil
				notify(L.refusal_text(r, why or "EXPORT FAILED"), "bad")
				return
			end
			local text = L.pretty_json(d.scenario)
			local path = L.export_path(os.date("%Y%m%d-%H%M%S"))
			local ok = pcall(function()
				love.filesystem.createDirectory("lab")
				assert(love.filesystem.write(path, text))
			end)
			if not ok then notify("EXPORT FAILED: COULD NOT WRITE FILE", "bad"); return end
			notify("EXPORTED " .. path:upper(), "good")
		end)
	end

	-- ---- actions (the dispatcher) ----------------------------------------------------------------------------------
	function M.act(a)
		local L, st = lib(), state()
		if type(a) ~= "table" then return end
		local what = a.act
		st.status = nil -- a toast lasts until the next action
		if what == "tab" then
			st.tab, st.page = a.id, 1
			if a.id == "run" then L.seed_run(st, S.VIEW) end
			M.open()
		elseif what == "page" then st.page = st.page + a.dir; M.open()
		elseif what == "edition" then st.edition = L.cycle(L.EDITIONS, st.edition, a.dir); M.open()
		elseif what == "toggle" then st[a.id] = not st[a.id]; M.open()
		elseif what == "card" then
			local lists = { rank = L.RANKS, suit = L.SUITS, enhancement = L.ENHANCEMENTS, seal = L.SEALS, to = L.TO }
			if lists[a.field] then st.card[a.field] = L.cycle(lists[a.field], st.card[a.field], a.dir) end
			M.open()
		elseif what == "spawn" then M.spawn(a.kind or "tag", a.key, a.name)
		elseif what == "spawn_all" then M.spawn_all()
		elseif what == "spawn_card" then M.spawn("card", nil, nil)
		elseif what == "run" then L.step_run(st, a.id, a.by); M.open()
		elseif what == "boss" then L.step_boss(st, content(), a.dir, ruleset()); M.open()
		elseif what == "apply" then M.apply_run()
		elseif what == "export" then M.export()
		end
	end

	-- ---- the rewind buttons (UNDO / REDO / RESTART; host only) -------------------------------------------------------
	-- A press is one held action; a refusal shows the server's line. Success needs nothing from the reply: the server sends both seats
	-- the new baseline (matchResume + matchStart), which the match module adopts like any match start.
	function M.rewind(which)
		local typ = rewind().intent(which)
		if not typ then return false end
		local sent = F.action(typ, "", function(r, why)
			if not (r and r.accepted) then notify(lib().refusal_text(r, why), "bad") end
		end, {})
		return sent ~= false
	end

	local function hide_rewind()
		if rewind_ui then pcall(function() rewind_ui:remove() end); rewind_ui = nil end
	end

	-- ---- the HUD button and the hotkey -----------------------------------------------------------------------------
	local function hide_button()
		if open_ui then pcall(function() open_ui:remove() end); open_ui = nil end
		hide_rewind()
	end

	local function sync()
		if lab_run() then
			-- shown only while alive on the room in force (W.room_box: a run start removes the old room's boxes)
			open_ui = W.room_box("spawn button", open_ui, function()
				return UIBox({ definition = lib().hud_button(kit()),
					config = { align = "tri", offset = { x = -0.2, y = LAB_BUTTON_DY }, major = G.ROOM_ATTACH } })
			end)
			if rewind().show(S.VIEW, S.MATCH) then
				rewind_ui = W.room_box("rewind buttons", rewind_ui, function()
					return UIBox({ definition = rewind().hud_buttons(kit()),
						config = { align = "tri", offset = { x = -0.2, y = REWIND_DY }, major = G.ROOM_ATTACH } })
				end)
			else
				hide_rewind()
			end
			local down = false
			pcall(function()
				down = love.keyboard.isDown("lctrl", "rctrl") and love.keyboard.isDown("l")
			end)
			if down and not key_was_down and not G.OVERLAY_MENU then M.open() end
			key_was_down = down
			sync_collection()
		else
			hide_button()
			key_was_down = false
			three_was_down = false
		end
	end
	M.sync = sync

	function M.install_funcs()
		local f = G.FUNCS
		f.slatro_ls = function(e)
			local a = e and e.config and e.config.ref_table
			if a then M.act(a) end
		end
		f.slatro_ls_open = function() M.open() end
		f.slatro_ls_back = function() PANEL = nil; pcall(function() G.FUNCS.exit_overlay_menu() end) end
		f.slatro_lab_undo = function() M.rewind("undo") end
		f.slatro_lab_redo = function() M.rewind("redo") end
		f.slatro_lab_restart = function() M.rewind("restart") end
	end

	function M.install()
		F.on_check_messages(sync)
	end

	ctx.on_leave(function()
		STATE = nil
		PANEL = nil
		key_was_down = false
		three_was_down = false
		collect_live = false
		drop_toast()
		hide_button()
	end)

	M.test_exports = { sync = sync, lab_run = lab_run } -- the module convention (modules_spec); the sync spec drives sync through it
	return M
end
