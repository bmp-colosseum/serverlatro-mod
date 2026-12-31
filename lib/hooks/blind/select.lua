-- Part of lib/hooks/blind.lua: the Select press: the select_blind add-on, the entry from a reply or a relink, the PvP ready handshake.
-- Moved as-is from lib/hooks/blind.lua M.install, now W.install_select() called from it. Loaded through ctx.load_lib; not a module (see bridge_files.parts).
-- Shared state is on W (relink_pending, relink_blocked, pvp_wait, blind_boss_status, start_counts, base_served).
return function(S, F, ctx, M, W)
local BUSY, FixScreenAll, Link, STALE = W.BUSY, W.FixScreenAll, W.Link, W.STALE
local ServerDriven, at_state, log, messages = W.ServerDriven, W.at_state, W.log, W.messages
local relink_entry_wanted, waiting = W.relink_entry_wanted, W.waiting

function W.install_select()

	-- 1) select_blind: drive the SAME server run across blinds. If a run is live and we just proceed()ed
	-- out of the shop (server phase BLIND_SELECT), CONTINUE it (selectBlind) so jokers/economy persist.
	-- Otherwise (no run / run over / fresh Balatro run) open a new authoritative run. Either way, queue
	-- the dealt hand for the deal.
	-- the gate is lovely/run.toml run.select_blind (open shape: a competitive run is online from its open, the game's screens link at the first Select). The relink
	-- entry runs native's select from OUTSIDE the add-on (the automatic entry, a pushed view): it raises sel_passthrough and calls the gated
	-- function, whose add-on answers BB.PASS at once, so native's own body runs -- the native is never reached through a stored reference.
	local sel_passthrough = false
	local function _sel(e)
		local fn = G.FUNCS.select_blind
		-- ONE-SHOT: the add-on below clears the flag as its first action when it fires, so a select_blind call made from INSIDE native's body
		-- (a nested call) goes through the gate like any other; the clear after the call covers a gate that never dispatched. xpcall keeps
		-- native's own traceback in the rethrown message (the dispatcher's NATIVE_RUN does the same).
		sel_passthrough = true
		local ok, res = xpcall(fn, debug.traceback, e)
		sel_passthrough = false
		if not ok then error(res, 0) end
		return res
	end
	-- Async (lib/action.lua): the Select press sends selectBlind and RETURNS; native's select runs from the action step,
	-- once, with this same `e`, only on an accepted reply. A refusal never reaches native: reason popup, button active
	-- again. G.STATE is read only to ask whether native can still take the step (still_valid), never to decide what the
	-- run is -- "is the server in the blind?" is answered from S.VIEW.
	local function take_update_selected(r, e, fresh, pre_view)
		if r.view then F.view_take_update(r.view) end; S.ONLINE, S.NATIVE_LINKED = true, true
		if F.clear_round_end then F.clear_round_end() end -- a new blind: drop any unplayed round-end animation steps
		W.blind_boss_status = r.view and r.view.bossStatus or nil
		W.start_counts = messages.blind_start_counts(r.view)
		F.arm_hand_steps(r.replay) -- the hand size each tag this reply consumed left behind: written when that tag is applied at the draw
		if fresh then
			S.RUN_LIVE = true
			F.logln("ONLINE: server run open, " .. #r.hand .. "-card hand queued.")
			log.dev("BLIND", "server requirement=" .. tostring(r.view and r.view.requirement) ..
				" phase=" .. tostring(r.view and r.view.phase))
			return
		end
		-- Boss blind: face the SERVER's boss. select_blind faces e.config.ref_table (the UI's
		-- baked blind), so swap it to the server's boss center here (key is already bl_xxx). On a
		-- non-boss blind / missing key this is a no-op -> native's own blind (current behavior).
		local facingKey = r.view and (r.view.bossKey
			or (r.view.inPvpBlind and "bl_bbr_nemesis")) -- PvP blind -> the registered Nemesis
		if facingKey and G.P_BLINDS and G.P_BLINDS[facingKey] and e and e.config then
			e.config.ref_table = G.P_BLINDS[facingKey]
			F.logln("boss blind -> facing server boss " .. facingKey)
		end
		F.logln("CONTINUE: next blind, " .. #r.hand .. "-card hand queued (same run).")
		-- FULL view application at blind start: the server's setting_blind effects (Riff-raff/
		-- Cartomancer/Marble grants) land in THIS reply's view, and the grant renderer only
		-- runs on apply_view paths -- without this, blind-start grants stayed invisible until
		-- the next shop ("Riff-raff did not generate two jokers"). Safe moment: nothing is
		-- animating yet (the deal primes after). The reply's blind-start stream (a Riff-raff / Cartomancer / Marble grant) plays
		-- through the event player and the view applies at its drain; a reply with no stream applies the view now, as before.
		-- The reactions to the blind being set (Riff-raff / Marble / Cartomancer ...) are vanilla's own setting_blind walk (state_events.lua new_round),
		-- answered by the generic calculate from this reply (lib/calc.lua): active here, behind the native select that runs it, ended by the lovely
		-- calc.setting_blind_done gate. The player skips these entries (Core.context_owned), so arm BEFORE voicing the reply.
		local active = F.joker_calc and select(2, pcall(F.joker_calc.arm_native, "setting_blind", r.replay, r.view, pre_view, r.events)) or 0
		-- the player is handed the reply WITHOUT the entries the walk voices (it would hold and release their creates behind its own stream)
		local voiced = r
		if type(active) == "number" and active > 0 then voiced = F.joker_calc.without_owned(r)  end
		-- what the jokers make at first_hand_drawn is the opening deal's own follow-up (the renderer raises it behind the flip), not the player's
		local fh
		if F.render then
			voiced, fh = F.joker_calc.split_first_hand(voiced)
			if fh then F.render.renderer.wait_for_animation_first_hand(fh, r.view, pre_view) end
		end
		F.voice_reply(voiced, r.view, pre_view)
		log.dev("BLIND", "server requirement=" .. tostring(r.view and r.view.requirement) ..
			" phase=" .. tostring(r.view and r.view.phase) ..
			(r.view and r.view.bossKey and (" boss=" .. r.view.bossKey) or "") ..
			(r.view and r.view.offeredTag and (" skip-tag=" .. tostring(r.view.offeredTag)) or ""))
	end

	-- RELINK: the server is already inside a blind (a relaunch + reconnect). Select the server's blind on the native
	-- screen: LINK FIRST (take_update_selected: NATIVE_LINKED, the counters), then
	-- native's own select, so its deal shows the server's cards. The decision is Full screen fix.relink(S.VIEW); `e` is the
	-- clicked element, or nil for the automatic entry (then the native blind is the server's, by Full screen fix.blind_key).
	-- `push` (the PvP entry's pushed update, nil for a relaunch) carries the blind's stream (the Asteroid launch on entering a PvP blind);
	-- it goes through take_update_selected's one voice_reply, exactly as the second presser's accepted reply does, never dropped here.
	--   CLASS: the first presser's pushed stream was dropped by a second entry path instead of going through the one stream player.
	-- Vanilla's select_blind chain (button_callbacks.lua:2513-2555) minus the select screen it removes: the same bookkeeping (facing_blind,
	-- ease_round, the blind and its Current state; vanilla's c_rounds career stat is a profile write and is off in a server run, lovely/profile.toml) and the same new_round(), in the same two events. Nothing here builds,
	-- slides or removes a screen, so there is no slide and no cancel sound (that sound is the select screen's build, game.lua:3281).
	--   CLASS: relink depended on a native screen it does not need; the entry now comes from the view-derived relink animation steps alone.
	local function enter_direct(blind)
		stop_use()
		local gg = G.GAME
		gg.facing_blind = true
		F.bb_event(Event({ trigger = "immediate", func = function()
			ease_round(1)
			gg.round_resets.blind = blind
			gg.round_resets.blind_states[gg.blind_on_deck] = "Current"
			delay(0.2)
			return true
		end }))
		F.bb_event(Event({ trigger = "immediate", func = function() new_round(); return true end }))
	end

	local function relink_enter(e, push, pre_view, opts)
		local v = S.VIEW
		local animation_steps = FixScreenAll and FixScreenAll.relink(v)
		W.relink_pending = false
		if not (animation_steps and animation_steps.kind == "blind") then
			W.relink_blocked = (animation_steps and animation_steps.say) or "NOT SYNCED WITH THE SERVER YET"
			F.logln("[RELINK] enter blocked: " .. tostring(animation_steps and animation_steps.reason))
			pcall(F.popup, W.relink_blocked, G and G.C and G.C.RED or nil)
			if e then e.disable_button = nil end
			return false
		end
		-- the automatic entry (a relaunch into a live blind) has no clicked element and no select screen: it enters straight from the view
		-- ONLY relink_fire asks for it (opts.direct); every other nil-e entry (a PvP entry after a reconnect while ready) has its select
		-- screen up and keeps the synthesized element + native's own select, which removes the screen
		local direct = opts and opts.direct == true
		if not e then
			local key = FixScreenAll.blind_key(v)
			-- the installed game's select_blind also reads e.UIBox:get_UIE_by_ID('tag_container') (button_callbacks.lua, the 'immediate'
			-- event); with no clicked element, give it a UIBox that answers from the select screen or with nil (vanilla's "no tag container")
			e = { config = { ref_table = key and G.P_BLINDS and G.P_BLINDS[key] or nil },
				UIBox = { get_UIE_by_ID = function(_, id)
					local bs = G and G.blind_select
					if bs and bs.get_UIE_by_ID then
						local ok, found = pcall(bs.get_UIE_by_ID, bs, id)
						if ok then return found end
					end
					return nil
				end } }
		end
		local r = { hand = v.hand or {}, view = v }
		if type(push) == "table" then
			r.replay = type(push.replay) == "table" and push.replay or nil
			r.events = type(push.events) == "table" and push.events or nil
		end
		local okp, perr = pcall(take_update_selected, r, e, false, pre_view)
		if not okp then log.warn("relink: taking in the view threw: " .. tostring(perr)) end
		S.ONLINE, S.NATIVE_LINKED = true, true
		ServerDriven.hit("blind.relink_enter")
		F.logln("[RELINK] entering the server's blind: " .. #(v.hand or {}) .. "-card hand queued, score " .. tostring(v.roundScore) ..
			", hands " .. tostring(v.handsLeft) .. ", discards " .. tostring(v.discardsLeft))
		if direct then enter_direct(e.config.ref_table) else _sel(e) end
		-- hands / discards: the backstop asserts the server's counters once native's new_round has run
		pcall(F.queue_counter_sync, v, { after_set_blind = true })
		-- round score: native's new_round zeroes it; write the server's once that has run (render only)
		pcall(function()
			if not (G and G.E_MANAGER and Event and type(v.roundScore) == "number") then return end
			local marker = G.GAME and G.GAME.current_round and G.GAME.current_round.used_packs
			local clock = function() return (G and G.TIMERS and G.TIMERS.REAL) or os.clock() end
			local started = clock()
			F.bb_event(Event({ trigger = "immediate", blocking = false, blockable = false, func = function()
				local now = G.GAME and G.GAME.current_round
				if now and now.used_packs == marker and clock() - started < 5 then return false end
				F.bb_event(Event({ trigger = "immediate", blocking = false, func = function()
					if S.VIEW ~= v or not G.GAME then return true end -- a newer server view owns the score
					G.GAME.chips = v.roundScore
					local nf = rawget(_G, "number_format")
					G.GAME.chips_text = nf and nf(v.roundScore) or tostring(v.roundScore)
					return true
				end }))
				return true
			end }))
		end)
		return true
	end

	-- ---- C8: the PvP blind's ready handshake ---------------------------------------------------------------------------------
	-- Pressing the Nemesis blind sends selectBlind; the server answers accepted with the view still at BLIND_SELECT while the other
	-- side has not readied. We show the WAITING FOR OPPONENT plate (UNREADY button) and do NOT enter the blind. When both are ready
	-- the server pushes a view with the blind active: pvp_entry_take runs the same entry a relink does (take in the view's hand, then
	-- native's select). All of it is server-vs-server: the reply's phase, the pushed view's phase, the pvpReady flags.
	-- the card's own button carries the state (a green UNREADY from the server's pvpReady.you, see "blind.pvp_card");
	-- there is no separate WAITING plate any more.
	-- The accepted reply's view is taken in HERE: it carries pvpReady.you, which the card's button reads (READY -> UNREADY). This branch
	-- returns before take_update_selected, and a selectBlind press is not a notify action, so nothing else taken in it.
	--   CLASS: an accepted reply's view was taken in per-continuation, and one continuation branch (the PvP wait) taken in nothing.
	function F.pvp_wait_begin(e, view)
		if type(view) == "table" then F.view_take_update(view) end
		if view and view.openPack ~= nil then return false end
		W.pvp_wait = { e = e }
		F.logln("[PVP] ready sent -> waiting for the opponent")
		return true
	end
	-- the pvpReady push: { you, opponent }. Nothing to show: the ready state is the view's pvpReady (the boss card's READY / UNREADY
	-- button), and we dropped the "Opponent ready" popup (2026-12-17). It decides nothing: a push can be OLDER than the reply of our
	-- press (routed after it), so no local "we are ready" flag may be written from it. Kept as the routing target of match_push.
	function F.pvp_ready_push(_d) end
	-- A pushed (or snapshot) view: true = it was the PvP blind's entry (the caller must not apply it again).
	-- The decision is server-vs-server: the view S.VIEW holds BEFORE it is the select screen and it is the PvP blind, active or pending. pvp_wait
	-- carries only the pressed Select element, a render handle for relink_enter, and decides nothing.
	--   CLASS: a local copy of server truth (our ready) written by both a reply and pushes whose order against the reply is not the
	--   server's; the entry now reads the two server views, no flag.
	-- `push` is the whole pushed update (its stream plays through take_update_selected's voice_reply); the view before it is the player's baseline.
	function F.pvp_entry_take(v, push)
		if type(v) ~= "table" then return false end
		local e = W.pvp_wait and W.pvp_wait.e
		if v.phase ~= "BLIND_SELECT" then W.pvp_wait = nil end -- the handle is single-use
		local pre_view = S.VIEW
		if not (pre_view and pre_view.phase == "BLIND_SELECT") then return false end
		if v.phase ~= "BLIND_ACTIVE" and v.phase ~= "PVP_PENDING" then return false end
		if v.inPvpBlind ~= true then return false end
		F.view_take_update(v)
		F.logln("[PVP] both ready -> entering the blind")
		relink_enter(e, push, pre_view)
		return true
	end

	-- The automatic entry: native is at its select state (no screen is built for it); the server is in a blind -> enter it (once).
	local function relink_fire()
		if not relink_entry_wanted() then return end -- also drops a flag the view has outgrown (a push left the blind phase)
		if not (at_state("BLIND_SELECT") and G and G.GAME) then return end
		relink_enter(nil, nil, nil, { direct = true })
	end
	W.relink_fire = relink_fire

	-- the run.new_round_wait gate (lovely/run.toml:344-366) on new_round's inner event, the first event of a select that needs a hidden fact: true = go,
	-- false = the reply is not in (the event is polled again), "cancel" = the select was refused (the event does nothing). No held press = go.
	-- On go the reply's round base is fed (F.write_server_blind_start_counts): the next line of the event is native's assignment from it.
	BB.new_round_wait = function()
		local jc = F.joker_calc
		local go = true
		if jc then go = jc.press_hold("select_blind") end
		if go == false then return false end
		if go ~= true then F.logln("[SELECT] new_round's held event answered " .. tostring(go) .. ": the deal does not run") end
		local counts = W.start_counts
		W.start_counts = nil
		if go == true and counts then F.write_server_blind_start_counts(counts) end
		return go
	end

	BB.round_add_on("select_blind", function(native_run, e)
		if sel_passthrough then sel_passthrough = false; return BB.PASS end -- one-shot: cleared first, a nested call is a normal call
		-- vanilla runs never open a server run (mode split): fully native
		if not (S.COMPETITIVE or (S.RUN_LIVE and S.CONN and S.VIEW)) then return BB.PASS end
		if F.run_start_pending() then waiting(e); return end -- the run's newRun has not answered: nothing is selectable yet
		if W.relink_blocked then -- a relaunch into a phase this build cannot resume: never native play
			F.popup(W.relink_blocked, G.C.RED)
			if e then e.disable_button = nil end
			return
		end
		local native_done = false
		-- Vanilla's select_blind runs AT THE PRESS (opts.start, below), in its own events, when the server's verdict is already known from
		-- the view (select_guard): the prompt pops out, the panel slides, ease_round, new_round and its delays are vanilla's, at vanilla's times.
		-- The first event that needs a hidden fact is new_round's inner event (the setting_blind walk the jokers answer, then the deal of the
		-- server's hand): lovely run.new_round_wait holds THAT event in vanilla's queue until the reply lands (lib/calc.lua press_hold).
		-- The reply takes in and releases the wait; it never runs the chain. A refusal unwinds what the press started (M.select_unwind).
		--   CLASS: a press whose native chain was driven by the reply (a static screen, then the whole chain behind the round trip) instead of
		--   by the press with only the hidden-fact event waiting.
		-- native() below is the UNHELD select: the entries that have no verdict to start from (the PvP Nemesis, whose accepted reply can mean
		-- "wait for the opponent", a server with no verdict, the relink entry, a re-fired press, the unreachable fallback). Taken at most once.
		local press -- the guarded press's record (nil = the press started nothing)
		local function native()
			if native_done then return end
			native_done = true
			local q = G and G.E_MANAGER and G.E_MANAGER.queues and G.E_MANAGER.queues.base
			local n0 = q and #q or 0
			local res = native_run(e)
			-- native's first event is a `before` 0.2 s lead that only slides the same two boxes (button_callbacks.lua:2525): on these paths
			-- the reply was already waited for, so its lead is dropped (LATENCY G1); only the events THIS call queued
			if q then
				for i = n0 + 1, #q do -- only the FIRST match: native's slide is the first event select_blind queues
					local ev = q[i]
					if type(ev) == "table" and ev.trigger == "before" and ev.delay == 0.2 then ev.delay = 0; break end
				end
			end
			return res
		end
		local stage0, game0 = G and G.STAGE, G and G.GAME
		local function same_screen() -- the connect continuation outlives a stage change: it must not act on another screen
			return S.COMPETITIVE == true and (G and G.STAGE) == stage0 and (G and G.GAME) == game0 and at_state("BLIND_SELECT")
		end
		local fresh_run
		local function send_select(fresh)
			local pre_view = S.VIEW -- the view the select was sent against (the player's baseline), captured before the send
			local opts = { e = e, label = "selectBlind", still_valid = function() return at_state("BLIND_SELECT") end }
			if M.select_guard(S.VIEW) then opts.guard = M.select_guard end -- the VIEW-only precondition; never optimistic (G1)
			local held_press = M.select_prelude(S.VIEW)
			local bs = S.VIEW and S.VIEW.blindSelect
			F.logln("[SELECT] press prelude=" .. tostring(held_press) .. " view boss pvp=" .. tostring(type(bs) == "table" and type(bs.boss) == "table" and bs.boss.pvp))
			if held_press then
				opts.start = function() press = M.select_press(native_run, e) end
				opts.still_valid_started = function() return at_state("BLIND_SELECT") end
				-- an ACCEPTED select the screen moved on from (action.lua calls this, k never runs): the server took it, so no refusal is shown
				-- and no run-start pack is active; what the press started is unwound (the held wait released, the queued events switched off), the
				-- button re-activated, and the view renders when the action clears
				opts.moved_on = function(r, rec)
					M.select_unwind(press)
					if e then e.disable_button = nil end
					F.moved_on_take_update(r, rec)
				end
				opts.undo_press = function(r) -- refused / lost (never an accepted reply): what the press started is unwound, then the refusal is shown
					M.select_unwind(press)
					if not fresh and r and Link.run_is_gone(r) then
						F.logln("selectBlind: the server has no run for us -- opening a fresh run")
						return fresh_run()
					end
					F.logln("[RESYNC] select_blind BLOCKED: selectBlind failed: " .. F.fail_log(r))
					F.arm_run_start_pack(S.VIEW)
					F.popup("CAN'T SELECT: " .. string.upper(F.fail_text(r)), G.C.RED)
					if e then e.disable_button = nil end
				end
			end
			F.action("selectBlind", "", function(r)
					-- C8: accepted, but the server's view is still at BLIND_SELECT = the PvP blind is waiting for the opponent's ready.
					-- Server-vs-server (the reply's own phase); native does NOT enter the blind until a pushed view says it is active.
					if r and r.accepted and not fresh and r.view and r.view.phase == "BLIND_SELECT" and pre_view and pre_view.phase == "BLIND_SELECT" then
						M.select_unwind(press)
						F.pvp_wait_begin(e, r.view)
						return
					end
				if r and r.accepted and r.hand then
					local okp, perr = pcall(take_update_selected, r, e, fresh, pre_view)
					if not okp then log.warn("select_blind: taking in the reply threw: " .. tostring(perr)) end
					-- the guarded press's chain is already queued (opts.start): the reply releases its held event; every other entry runs native now
					local res
					if press then
						local jc = F.joker_calc
						if jc then jc.press_release("select_blind") end
					else
						res = native()
					end
					-- Pre-boss fill from server (view.preBossCounts): native's select chain (before 0.2, new_round, delay 0.4, counter
					-- assignment + boss set_blind queuing its ease) is now on the queue. The backstop waits for that assignment
					-- to have run (order, not a timer) and asserts from the end of the queue, behind the boss's ease.
					-- A reply whose walk eases the counters (Burglar) asserts from the walk's own event instead (lib/calc.lua counter_effect):
					-- an assert queued here would land before vanilla's ease events and clip them (no -N attention, +3 on top of the server's count).
					if r.view and r.view.preBossCounts and not (F.joker_calc.owns_counters(r.replay)) then
						pcall(F.queue_counter_sync, r.view, { after_set_blind = true })
					end
					return res
				end
				M.select_unwind(press)
				if not fresh and r and Link.run_is_gone(r) then
					-- Stale RUN_LIVE (the server dropped the run): the ONLY case that falls through to a fresh run.
					F.logln("selectBlind: the server has no run for us -- opening a fresh run")
					return fresh_run()
				end
				-- A selectBlind the server did not take (no reply, or a refusal) must NEVER silently open
				-- a fresh run (mod-fidelity-audit G3: that restarts the player at the Small blind).
				F.logln("[RESYNC] select_blind BLOCKED: selectBlind failed: " .. F.fail_log(r))
				-- A server pack is still open (a run-start deck pack, a tag pack): show it instead of stalling.
				F.arm_run_start_pack(S.VIEW)
				F.popup("CAN'T SELECT: " .. string.upper(F.fail_text(r)), G.C.RED)
				if e then e.disable_button = nil end
			end, opts)
		end
		fresh_run = function()
			S.ONLINE, S.RUN_LIVE = false, false; F.view_clear()
			W.base_served = {} -- a fresh run: the old run's served base amounts are not this run's
			local tok = {}
			F.run_start_set(tok)
			F.set_run_lock(true) -- a second Select / Skip / Reroll while the run opens would open it twice
			F.start_run_async(function(v, err)
				if not F.run_start_is(tok) then return end -- left / restarted since
				F.end_run_start(tok)
				if err == STALE then return end
				if err == BUSY then waiting(e); return end -- busy is not unreachable: no native blind, the player presses again
				if not v then
					-- NEVER silently degrade to vanilla: a competitive run that isn't server-driven is a
					-- trap. Make it impossible to miss that this blind is NOT connected to the server.
					F.logln("select_blind: server UNREACHABLE (" .. tostring(err) .. ") -> NOT server-driven.")
					F.popup("NOT CONNECTED \226\128\148 competitive server unreachable", G.C.RED)
					return native()
				end
				F.view_clear(); F.view_take_update(v); S.RUN_LIVE, S.ONLINE = true, true -- the run is the server's from this reply on
				send_select(true)
			end, function() return F.run_start_is(tok) and same_screen() end)
		end
		-- Continue the SAME run across blinds; NEVER nuke a live run. Re-opening restarts the server at the
		-- Small blind (300) -- which, when select_blind re-fires mid-blind, is exactly the "450 then back to
		-- 300" bug. A fresh run is opened ONLY when there is no live run, or one the server has dropped.
		if S.RUN_LIVE and S.CONN and S.VIEW then
			log.dev("BLIND", "select_blind: live run, server phase=" .. tostring(S.VIEW.phase))
			-- The blind-select screen is only up while the view says BLIND_SELECT (the renderer owns the phase), so the server is here.
			if S.VIEW.phase == "BLIND_SELECT" then
				send_select(false)
			elseif S.VIEW.phase ~= "BLIND_ACTIVE" and S.VIEW.phase ~= "PVP_PENDING" then
				-- Any other phase (a SHOP whose proceed was lost, an unknown phase): the server is NOT in a blind, so native never
				-- starts one. Refuse with a reason and arm the button again (mod class 4: the client never moves on without the server).
				log.dev("BLIND", "select_blind refused: server phase=" .. tostring(S.VIEW.phase) .. " is not a blind")
				F.popup("NOT SYNCED WITH THE SERVER YET", G.C.RED)
				if e then e.disable_button = nil end
			else
				-- The server is already inside this blind (a re-fired Select): nothing to send, nothing to
				-- re-open -- re-opening here is exactly the 450->300 bug.
				log.dev("BLIND", "server already in the blind (phase=" .. tostring(S.VIEW.phase) .. ") -> nothing to send")
				if S.NATIVE_LINKED then
					native() -- a re-fired Select in a run the game's own screens already follow
				else
					-- A relaunched game that is not linked to the run: never native() with no server hand (it would deal its own
					-- hand). Link it: take in the server view, then select (or block with a message).
					relink_enter(e)
				end
			end
			return
		end
		fresh_run()
	end)

end


end
