-- The Lab menu wiring: the LAB button, the picker window, and sending the scenario to the server.
--
-- Technical notes:
-- The Lab menu (spec lab/requirements.md): a scenario picker over the server's SRVLATRO_LAB switch.
-- Owns the LAB button on the pre-lobby bar, the picker overlay, the labScenario / labClear actions and the small LAB tag.
-- Layout is lib/ui/lab.lua (pure); the data is generated/lab_index.lua.
--
-- Layout and the view-model are lib/ui/lab.lua (pure; this file is its wiring); the data is generated/lab_index.lua (tools/gen-lab-index.py), loaded on
-- the first open. What the menu shows comes from the generated index and the server's replies, never from a native table.
--
-- Flow: LAB button -> family -> file -> scenario. A pick sends labScenario with that scenario's setup; on the ack the normal
-- solo start runs (the same two steps as the PRACTICE tab's SOLO RUN: arm the run, open the native deck/stake screen), and the
-- staged scenario is consumed by that newRun. A refusal pops its reason and nothing starts. CLEAR LAB sends labClear.
--

return function(S, F, ctx)
	local M = {}

	local shown_on = false -- what the pre-lobby bar was last built with (a render cache; the truth is S.LAB, set from authed.lab)
	local tag_ui = nil -- the LAB tag's UIBox
	local STATE = { level = "family", page = 1 } -- where the picker stands (module-private; the overlay rebuilds from it)
	local hooks = {} -- bound by the bootstrap: start_solo() arms the run and opens the native deck/stake screen
	local index_cache = nil

	-- kit / lab_run / the plain popup / the view loader are the two Lab wiring modules' shared helpers (lib/ui/lab_messages_common.lua)
	local W = ctx.load_lib("lib/ui/lab_messages_common.lua").new(S, F, ctx)
	local kit, lab_run, notify = W.kit, W.lab_run, W.popup
	local lib = W.view_lib("lib/ui/lab.lua")
	local rewind = W.view_lib("lib/ui/lab_rewind.lua") -- scenario_target: the Lab match host's pick loads into the match

	local function index()
		if not index_cache then index_cache = ctx.load_lib("lib/ui/lab_demo.lua").merge(ctx.load_lib("generated/lab_index.lua"), ctx.load_lib("generated/lab_demo.lua")) end
		return index_cache
	end

	function M.bind(h) hooks = h or {} end
	function M.enabled() return S.LAB == true end
	function M.test_state() return STATE end

	-- ---- the LAB tag and the button's gate, both read from S (S.LAB = authed.lab, S.VIEW.lab = ClientView.lab) ----
	local function hide_tag()
		if tag_ui then pcall(function() tag_ui:remove() end); tag_ui = nil end
	end

	local function ui_changed()
		local ui = S.UI_MOD
		if ui and ui.lab_changed then pcall(ui.lab_changed) end
	end

	-- Runs after every check_messages: shows/hides the tag with the view, and rebuilds the pre-lobby bar when authed.lab flips.
	local function sync()
		local on = S.LAB == true
		if on ~= shown_on then shown_on = on; ui_changed() end
		if lab_run() then
			-- shown only while alive on the room in force (W.room_box: a run start removes the old room's boxes)
			tag_ui = W.room_box("tag", tag_ui, function()
				return UIBox({ definition = lib().tag_node(kit()),
					config = { align = "tri", offset = { x = -0.2, y = 0.2 }, major = G.ROOM_ATTACH } })
			end)
		else
			hide_tag()
		end
	end
	M.sync = sync

	-- ---- the picker overlay --------------------------------------------------------------------------------------
	local function open()
		local view = lib().view(index(), STATE)
		STATE.page = view.page
		pcall(function()
			G.FUNCS.overlay_menu({ definition = create_UIBox_generic_options({ back_func = "slatro_lab_back",
				contents = lib().menu_content(kit(), view) }) })
		end)
	end
	M.open = open

	local function item(i) return lib().view(index(), STATE).items[i] end

	-- The reason line of a refused action.
	function M.refusal(r, why)
		local key = r and r.reason and r.reason.key
		local text = lib().refusal_text(key, r and r.reason and r.reason.params)
		if text then return text end
		if r and r.message and r.message ~= "" then return tostring(r.message):upper() end
		return tostring(why or "LAB REQUEST FAILED"):upper()
	end

	-- Pick `entry` (an index scenario): stage it, and on the ack start the solo run the normal way.
	-- The host of a Lab match (the SCENARIOS button): the same labScenario, which the server turns into a restart of the match from the
	-- scenario; both seats then get the new baseline (matchResume + matchStart), so the ack only closes the picker.
	function M.pick(entry)
		if type(entry) ~= "table" or type(entry.setup) ~= "string" then return false end
		if rewind().scenario_target(S.VIEW, S.MATCH) == "match" then
			local sent = F.action("labScenario", ',"scenario":' .. entry.setup, function(r, why)
				if not (r and r.accepted) then notify(M.refusal(r, why)); return end
				pcall(function() G.FUNCS.exit_overlay_menu() end)
			end, {})
			return sent ~= false
		end
		local sent = F.action("labScenario", ',"scenario":' .. entry.setup, function(r, why)
			if not (r and r.accepted) then notify(M.refusal(r, why)); return end
			if hooks.start_solo then hooks.start_solo() end
			pcall(function() G.FUNCS.exit_overlay_menu() end)
			-- the native deck/stake election, exactly as SOLO RUN opens it (the staged scenario rides the newRun that PLAY sends)
			pcall(function()
				G.SETTINGS.paused = true
				G.FUNCS.overlay_menu({ definition = G.UIDEF.run_setup() })
			end)
		end, {})
		return sent ~= false
	end

	function M.clear()
		local sent = F.action("labClear", "", function(r, why)
			if r and r.accepted then notify("LAB CLEARED"); return end
			notify(M.refusal(r, why))
		end, {})
		return sent ~= false
	end

	-- ---- wiring --------------------------------------------------------------------------------------------------
	-- Menu-button insertion: the pre-lobby page gets its LAB button while the server has the Lab on. Returns def.
	function M.attach(def)
		if M.enabled() then pcall(function() lib().attach_button(kit(), def) end) end
		return def
	end

	function M.install_funcs()
		local f = G.FUNCS
		f.slatro_lab_menu = function()
			STATE.level, STATE.family, STATE.file, STATE.page = "family", nil, nil, 1
			open()
		end
		for i = 1, 10 do
			f["slatro_lab_family_" .. i] = function()
				local it = STATE.level == "family" and item(i)
				if not it then return end
				STATE.level, STATE.family, STATE.file, STATE.page = "file", it.raw, nil, 1
				open()
			end
			f["slatro_lab_file_" .. i] = function()
				local it = STATE.level == "file" and item(i)
				if not it then return end
				STATE.level, STATE.file, STATE.page = "scenario", it.raw, 1
				open()
			end
		end
		for i = 1, 6 do
			f["slatro_lab_pick_" .. i] = function()
				local it = STATE.level == "scenario" and item(i)
				if it and it.entry then M.pick(it.entry) end
			end
		end
		f.slatro_lab_prev = function() STATE.page = STATE.page - 1; open() end
		f.slatro_lab_next = function() STATE.page = STATE.page + 1; open() end
		f.slatro_lab_back = function()
			if STATE.level == "scenario" then STATE.level, STATE.file, STATE.page = "file", nil, 1; open()
			elseif STATE.level == "file" then STATE.level, STATE.family, STATE.page = "family", nil, 1; open()
			else pcall(function() G.FUNCS.exit_overlay_menu() end) end
		end
		f.slatro_lab_clear = function() M.clear() end
	end

	-- The per-check_messages sync (no wrap of the socket reader: S.LAB and S.VIEW.lab arrive through transport and messages.view_of).
	function M.install()
		F.on_check_messages(sync)
	end

	ctx.on_leave(function()
		S.LAB = false
		STATE.level, STATE.family, STATE.file, STATE.page = "family", nil, nil, 1
		hide_tag()
		shown_on = false
		ui_changed()
	end)

	M.test_exports = { sync = sync, lab_run = lab_run }
	return M
end
