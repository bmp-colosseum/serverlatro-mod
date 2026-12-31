-- The lovely patch self-checks (moved out of the bootstrap, cleanup-b): F.lovely_selfcheck (frame 200), F.lovely_runtime_tick (every
-- frame, the deferred markers) and F.go_online_refusal (asked at connect). The bootstrap calls this chunk ONCE with (S, F, ctx); it returns the
-- lovely_check loader (one table per process) for the bootstrap's load-time fail-closed check.
-- S and F are read live, per call.
return function(S, F, ctx)
	-- lib/lovely_check.lua, loaded ONCE: ctx.load_lib reads, compiles and runs its file on every call, and the runtime check
	-- below asks on every frame. The file is pure data + pure functions, so one table serves every caller in this file.
	local lovely_chk_lib
	local function lovely_chk()
		if not lovely_chk_lib then lovely_chk_lib = ctx.load_lib("lib/lovely_check.lua") end
		return lovely_chk_lib
	end

	-- The lovely patch self-check (lovely/README.md): every patch in lovely/*.toml sets BBR_LOVELY[<id>] = true when it applied; an id
	-- lib/lovely_check.lua expects that is absent means a patch found no match (SMODS / Balatro moved the line) -- logged and shown on screen,
	-- never silent. Returns the missing ids.
	function F.lovely_selfcheck()
		local chk = lovely_chk()
		local missing = chk.missing(rawget(_G, "BBR_LOVELY"))
		local msg = chk.message(missing)
		-- LOG ONLY: no session is requested at boot, so an offline player gets no red plate; the connect refusal (F.go_online_refusal) says it
		if msg then F.logln(msg) end
		local smods_g = rawget(_G, "SMODS")
		-- a Steamodded mismatch (old fork, untested release, an SMODS patch header that did not apply) is LOG ONLY: offline play runs on any
		-- Steamodded; the refusal text reaches the player only through F.go_online_refusal at connect
		local smods = chk.smods_problem(smods_g)
		if smods then F.logln(smods) end
		local smods_ids = chk.smods_missing(rawget(_G, "BBR_LOVELY"))
		if #smods_ids > 0 then F.logln("SMODS PATCH NOT APPLIED: " .. table.concat(smods_ids, ", ")) end
		return missing
	end

	-- The deferred half of the self-check (lib/lovely_check.lua RUNTIME_IDS): the two menu body patches set their marker when the builder runs, so
	-- each is checked once its builder is known to have run: menu.main_menu_buttons on the first tick where G.STAGE is the main menu and
	-- G.MAIN_MENU_UI exists, menu.options_menu on the first tick an Options overlay (a UIBox holding the settings + high_scores buttons) is up.
	-- A miss goes out through the same log line / plate as the frame-200 check. Returns the ids reported this tick. Called every frame from
	-- F.picker_tick, so a frame with nothing new to decide allocates nothing and loads nothing: only the ids THIS tick can
	-- decide (F.LOVELY_RT_WATCH; the other RUNTIME_IDS are decided by their own modules' checks) keep it awake, each piece of evidence is
	-- read only while its id is undecided, and an overlay is searched once, not on every frame it stays up.
	F.lovely_rt_done = {} -- ids already decided (a spec resets it)
	-- The ids the evidence below can mark seen, i.e. every id this tick can ever decide. test/load_spec.lua pins the list against the body.
	F.LOVELY_RT_WATCH = { "menu.main_menu_buttons", "menu.options_menu", "rows.acorn_flip", "round.flip_roll_draw_card", "run.new_round_wait",
		"calc.setting_blind_done", "press.shadow", "press.times_played", "press.round_scores", "press.blind", "press.tail", "press.sink_filter",
		"round.hook_target", "press.hook_wait", "round.tooth_dollars", "press.tooth_wait", "run.bell_forced", "run.crimson_heart", "round.panel_target" }
	local RT_PRESS = { "press.shadow", "press.times_played", "press.round_scores", "press.blind", "press.tail" }
	local RT_NONE = {} -- the answer of a tick that decided nothing (never written to)
	local rt_overlay = setmetatable({}, { __mode = "k" }) -- overlay UIBox -> the done table it was searched under (a spec's fresh done table searches again)
	function F.lovely_runtime_tick()
		if not (G and G.STAGES) then return RT_NONE end
		local done, watch = F.lovely_rt_done, F.LOVELY_RT_WATCH
		local pending = false
		for i = 1, #watch do
			if not done[watch[i]] then pending = true; break end
		end
		if not pending then return RT_NONE end
		local seen -- { [id] = true } for the undecided ids whose evidence is in; built only on a frame that has one
		if not done["menu.main_menu_buttons"] and G.STAGE == G.STAGES.MAIN_MENU and G.MAIN_MENU_UI then seen = seen or {}; seen["menu.main_menu_buttons"] = true end
		local ov = G.OVERLAY_MENU
		if not done["menu.options_menu"] and type(ov) == "table" and type(ov.definition) == "table" and rt_overlay[ov] ~= done then
			rt_overlay[ov] = done
			local chk = lovely_chk()
			if chk.has_button(ov.definition, "settings") and chk.has_button(ov.definition, "high_scores") then
				seen = seen or {}; seen["menu.options_menu"] = true
			end
		end
		-- rows.acorn_flip: its marker is set inside the Acorn branch of Blind:set_blind; the set_blind add-on (lib/render/blind_select.lua) says when
		-- that branch has run. The reply naming the boss arrives BEFORE set_blind runs, so the view alone is never the evidence.
		local bsel = F.render and F.render.blind_select
		if not done["rows.acorn_flip"] and type(bsel) == "table" and bsel.acorn_turn then seen = seen or {}; seen["rows.acorn_flip"] = true end
		local sv = S.VIEW
		local dealt = G.hand and G.hand.cards and #G.hand.cards > 0
		local active = type(sv) == "table" and sv.phase == "BLIND_ACTIVE"
		-- round.flip_roll_draw_card: the marker sits in draw_card's explicit-card branch, which the renderer's deal runs for every dealt card
		if not done["round.flip_roll_draw_card"] and active and type(sv.hand) == "table" and #sv.hand > 0 and dealt then
			seen = seen or {}; seen["round.flip_roll_draw_card"] = true
		end
		-- run.new_round_wait: its marker sits in new_round's inner event, which runs before the deal; a dealt hand proves the select's chain ran
		if not done["run.new_round_wait"] and active and dealt then seen = seen or {}; seen["run.new_round_wait"] = true end --@glue
		-- round.hook_target: its marker is set where Blind:press_play's Hook event picks; hook_press (scoring.lua) sets this flag behind that event
		-- calc.setting_blind_done: its marker sits on the shuffle line of the new_round event, BEFORE the deal. A walk was active for the reply (the
		-- reply alone proves nothing: it lands before the walk runs) and the hand has been dealt since = that line has run.
		local jc = F.joker_calc
		if not done["calc.setting_blind_done"] and type(jc) == "table" and jc.setting_blind_active and dealt then seen = seen or {}; seen["calc.setting_blind_done"] = true end
		-- press.*: the markers sit in vanilla play_cards_from_highlighted's body; the renderer's press runs it (renderer.press_seen)
		if F.render and F.render.renderer and F.render.renderer.press_seen then
			for i = 1, #RT_PRESS do
				if not done[RT_PRESS[i]] then seen = seen or {}; seen[RT_PRESS[i]] = true end
			end
		end
		-- press.sink_filter: its marker sits in vanilla's draw_from_play_to_discard, which runs AFTER the press (behind the stream); its decider says when it ran
		if not done["press.sink_filter"] and F.sink_press_seen() then seen = seen or {}; seen["press.sink_filter"] = true end
		if not (done["round.hook_target"] and done["press.hook_wait"]) and F.hook_press_seen() then
			seen = seen or {}; seen["round.hook_target"] = true; seen["press.hook_wait"] = true
		end
		if not (done["round.tooth_dollars"] and done["press.tooth_wait"]) and F.tooth_press_seen() then
			seen = seen or {}; seen["round.tooth_dollars"] = true; seen["press.tooth_wait"] = true
		end
		if not done["run.bell_forced"] and F.bell_forced_seen() then seen = seen or {}; seen["run.bell_forced"] = true end
		-- roundend.eval_grant_*: the gate marker sits on the branch line of Back:trigger_effect, the add marker in its event (run.lua says when each ran)
		if not (done["roundend.eval_grant_gate"] and done["roundend.eval_grant_add"]) then
			local called, ran = F.eval_grant_seen()
			if called then seen = seen or {}; seen["roundend.eval_grant_gate"] = true end
			if ran then seen = seen or {}; seen["roundend.eval_grant_add"] = true end
		end
		-- run.crimson_heart: BB.crimson_pick (lib/render/blind_select.lua) runs only from that patched line and marks the module when it picks
		if not done["run.crimson_heart"] and type(bsel) == "table" and bsel.crimson_seen then seen = seen or {}; seen["run.crimson_heart"] = true end
		-- round.panel_target: its marker sits in create_UIBox_blind_choice's body; a select screen built under a live run (BB.blind_select_build
		-- answered true, lib/render/blind_select.lua) has run that body
		if not done["round.panel_target"] and type(bsel) == "table" and bsel.panel_built then seen = seen or {}; seen["round.panel_target"] = true end
		if not seen then return RT_NONE end
		local chk = lovely_chk()
		local missing = chk.runtime_missing(rawget(_G, "BBR_LOVELY"), seen, done)
		for id in pairs(seen) do done[id] = true end
		local msg = chk.message(missing)
		if msg then
			F.logln(msg) -- recorded so F.go_online_refusal refuses the next connect
			-- the red plate stays while a session is open (most runtime ids only show inside a live blind); offline it is log-only
			if S.CONN or S.AUTHED or S.VIEW ~= nil then F.popup(msg, G.C.RED, 12) end
			F.lovely_rt_missing = F.lovely_rt_missing or {}
			for _, id in ipairs(missing) do F.lovely_rt_missing[#F.lovely_rt_missing + 1] = id end
		end
		return missing
	end

	-- The reason the mod must not open a server session (nil = fine), first hit wins: an old copy of this mod; the loaded Steamodded is
	-- our old fork or not a tested release (lib/lovely_check.lua smods_problem); an SMODS patch header did not apply (smods_ids_problem), so
	-- the SMODS natives the patches gate would be decided by native. Or a round-end gate was found missing in play (F.lovely_gate_missed, set by lib/render/roundend.lua check_gates): native decided a
	-- line the server owns. Or BMP, loaded beside us, has a live lobby / practice run (lib/lovely_check.lua bmp_problem).
	-- lib/transport.lua F.connect, the one entry every server session opens through, asks this and refuses. Checked at connect ONLY: a
	-- session already open is never torn down by it.
	F.lovely_gate_missed = nil -- the message of a runtime gate miss (a spec resets it)
	function F.go_online_refusal()
		local chk = lovely_chk()
		local smods = rawget(_G, "SMODS")
		local markers = rawget(_G, "BBR_LOVELY")
		local viewer = rawget(F, "viewer_boot")
		if type(viewer) == "table" and viewer.on == true then return "this is a replay window: it does not log in" end -- the second window holds a seat ticket, never a login
		return chk.smods_problem(smods)
			or chk.smods_ids_problem(markers) or F.lovely_gate_missed
			or chk.scoring_mod_problem(type(smods) == "table" and smods.Mods or nil)
			or chk.marker_problem(markers, F.lovely_rt_missing)
			or chk.bmp_problem(rawget(_G, "PVP"))
	end
	return lovely_chk -- the bootstrap's load-time fail-closed check reads the same one table
end
