-- Part of lib/hooks/blind.lua: the boss: forced discard / press_play switched off, blind amount, boss pick, boss reroll.
-- Moved as-is from lib/hooks/blind.lua M.install, now W.install_boss() called from it. Loaded through ctx.load_lib; not a module (see bridge_files.parts).
-- Shared state is on W (relink_pending, relink_blocked, pvp_wait, blind_boss_status, start_counts, base_served).
return function(S, F, ctx, M, W)
local BlindCore, ServerDriven, at_state, check_body_marker = W.BlindCore, W.ServerDriven, W.at_state, W.check_body_marker
local messages, needs_patch, waiting = W.messages, W.needs_patch, W.waiting

function W.install_boss()
	local relink_fire = W.relink_fire
	-- Boss-forced discards (The Hook) are blocked INLINE in the discard hook (2b) via the hook=true flag --
	-- a stronger guard than Blind:press_play (which SMODS/other wraps can dispatch around). Registered here
	-- for the coverage report. Native can run its OWN rolled boss while the server holds a different one, so
	-- a native boss discard must never reach the server.
	ServerDriven.register("boss.forced_discard", { kind = "turned_off",
		target = "discard_cards_from_highlighted(hook=true)",
		desc = "native boss-forced discards (The Hook) blocked; server owns all boss effects" })

	-- Boss STATE effects at hand-play: Blind:press_play is where The Hook force-discards from its
	-- own RNG (real hand-state divergence) and money bosses ease dollars (blind.lua:464-509). The
	-- server applies ITS boss rule; ours arrives via hand render / money.render. No wiggle here: vanilla's
	-- press_play never wiggles the blind (blind.lua:498-542 only force-discards / eases dollars / preps), and a
	-- wiggle plays tarot2 twice on EVERY hand (the extra sound heard on a play).
	-- (The Arm/Ox writes inside debuff_hand converge via the hand.levels fill from server + money snaps.)
	-- The RETURN is kept: press_play answers true for The Hook and The Tooth, and play_cards_from_highlighted then juices
	-- the blind and plays tarot2 twice (state_events.lua:489-497). The server's boss decides it (boss_press_play_fires).
	ServerDriven.register("boss.press_play", { kind = "turned_off", target = "Blind:press_play",
		desc = "boss per-hand state effects (Hook discards etc.) blocked; server outcome renders",
		install = function()
		if not (Blind and Blind.press_play) then error("no Blind.press_play") end
		-- no Lua assignment to Blind.press_play. The gate is the first statement of the function in our Steamodded
		-- fork (the retired Steamodded fork src/overrides.lua, `-- Serverlatro:`); this is its one add-on, run only while BB.online().
		BB.round_add_on("press_play", function()
			ServerDriven.hit("boss.press_play")
			local status = (S.VIEW and S.VIEW.bossStatus) or W.blind_boss_status -- the view's own word; the killing hand's view has no boss
			-- A boss the server says runs its press (bossStatus.pressRuns) runs vanilla's own Blind:press_play (its decider is switched off by the named lovely patch); the others stay a bare "fires"
			local fires = M.boss_press_play_fires(status)
			if BlindCore.press_runs(status) then return BB.PASS end
			return fires or nil
		end)
	end })

	-- 6c) BLIND-SELECT SCREEN -- fill from server the server's data BEFORE native builds the screen. The select UIBox is
	-- built ONCE on entry to BLIND_SELECT (game.lua:3282) and reads blind_tags/blind_choices/ante at BUILD
	-- time, so the per-tick fill from server here (idempotent, cheap) guarantees the tables are the server's whenever the
	-- build happens -- and self-heals native's own reset_blinds ordering. Supersedes the old
	-- create_UIBox_blind_tag current-blind-only hook: BOTH tags + the boss now come from VIEW.blindSelect.
	-- the gate is lovely/run.toml run.update_blind_select (open shape, per frame: the offline pre-run frames fill from server too).
	-- The PASS path allocates nothing; native_run is native's per-frame step.
	do
		BB.round_add_on("update_blind_select", function(native_run, self, dt)
			-- The newRun has not answered: the select UIBox is built ONCE on entry (game.lua:3258-3300, while
			-- STATE_COMPLETE is false) and must be built from the server's data, so the build waits for the reply.
			if F.run_start_pending() and not (G and G.STATE_COMPLETE) then F.set_run_lock(true); return end -- (native may have wiped the lock on a stage change)
			if F.run_pack_first_take() then -- the run-start pack closed: build the select screen it displaced, once
				if not (G and G.blind_select) then G.STATE_COMPLETE = false end
			end
			if (S.ONLINE or S.RUN_LIVE) and S.VIEW then pcall(F.write_server_blind_select) end
			local ret = native_run(self, dt)
			pcall(relink_fire) -- relaunched mid-blind: enter the server's blind from the view (no select screen)
			return ret
		end)
	end

	-- 6d) REQUIREMENT NUMBERS -- native displays blind requirements as get_blind_amount(ante) * blind.mult *
	-- ante_scaling using ITS OWN stake curves (misc_functions.lua:931-948), which differ from the server's
	-- BMP tables at scaling 2/3. Return the SERVER's base amount for the current ante instead; native's own
	-- mult x ante_scaling then reproduces the server requirement exactly (Plasma: native ante_scaling x2
	-- mirrors the server's blindSizeMult x2). Also covers the active blind's chip goal (blind.lua:107).
	-- base_served (declared at the top of install, reset on leave and when a run opens fresh): the answer of a miss for the CURRENT ante
	-- (a view that has no baseAmount, a dropped reply, no view at all while live) so the screen keeps showing the number it already shows.
	-- 0 when none was served yet: a number native's mult x ante_scaling can multiply, never nil and never native's own stake curve.
	--   CLASS: native computes a server-owned number and the mod overwrites it (a miss handed the stake curve back to native).
	ctx.on_leave(function() W.base_served = {} end)
	ServerDriven.register("blind.amount", { kind = "generator", target = "get_blind_amount",
		desc = "blind base amount for the current ante from the server (select screen + chip goal)",
		install = needs_patch("run.get_blind_amount"),
		miss_value = function(a) return W.base_served[a] or 0 end })
	-- the gate is lovely/run.toml run.get_blind_amount (open shape; stake.toml's SMODS-after insert runs after it in the
	-- header, see the toml). Three cases. Not live (offline, the main menu's Collection): BB.PASS, vanilla's own body. Live with no view at
	-- all: a miss (the registered miss_value, counted, one DIVERGENCE line), never native's stake curve. Live with a view: the CURRENT ante
	-- (the view's ante) answers the server's base amount, or on a miss the registered miss_value; ANOTHER ante (Run Info's ante table, the
	-- Collection's blind window, the fork's blind window ask for several) answers its row of facts.blindAmounts (the server states 16 antes
	-- on every view), or on a miss (no row for it, an older server) the same registered miss_value: counted, never native's stake curve.
	BB.round_add_on("get_blind_amount", function(_, a)
		if not (S.ONLINE or S.RUN_LIVE) then return BB.PASS end
		local view = S.VIEW
		local sel = view and view.blindSelect
		if view ~= nil and a ~= view.ante then
			local other = messages.blind_amount_for(view, a)
			if other ~= nil then
				ServerDriven.hit("blind.amount")
				W.base_served[a] = other
				return other
			end
			return (ServerDriven.miss_answer("blind.amount", a))
		end
		if sel and sel.baseAmount then
			ServerDriven.hit("blind.amount")
			-- the game's double, as the server holds it
			local amount = messages.base_amount_of(sel)
			W.base_served[a] = amount
			return amount
		end
		-- no view at all, or the current ante's view with no base amount: the miss (counted, one DIVERGENCE line)
		local answer = ServerDriven.miss_answer("blind.amount", a)
		return answer
	end)

	-- 6e) BOSS PICK -- get_new_boss (common_events.lua:2338) is the SINGLE native source of blind_choices.
	-- Boss (the callers online are the reroll_boss rebuild, quiet and full: button_callbacks.lua:2850 / :2875). Return the server's boss.
	-- A miss answers the boss already on the select screen (render target the mod wrote from the view; read back only to keep showing it),
	-- else the Nemesis blind the mod registers itself (a registered blind key, so every get_new_boss caller can index G.P_BLINDS with it).
	-- Never native's pseudoseed('boss') pick.
	--   CLASS: native rolls a server-owned pick and the mod overwrites it (a miss handed the roll back to native).
	local function boss_on_screen()
		local gp = G and G.P_BLINDS
		local resets = G and G.GAME and G.GAME.round_resets
		local shown = resets and resets.blind_choices and resets.blind_choices.Boss
		if shown and gp and gp[shown] then return shown end
		-- deliberately PvP-looking: only reached when no boss was ever written to the screen, and a registered key is the one
		-- render-safe answer (it can never be nil or an unknown index)
		return "bl_bbr_nemesis"
	end
	ServerDriven.register("blind.boss", { kind = "generator", target = "get_new_boss",
		desc = "boss pick from the server (the reroll_boss rebuild, quiet and full, reads this)",
		install = function()
		if type(rawget(_G, "get_new_boss")) ~= "function" then error("no get_new_boss") end
	end,
		miss_value = boss_on_screen })
	-- the gate is the srv5 fork edit in the retired fork's get_new_boss (open shape). Online it never answers BB.PASS: the server's boss, or the
	-- registered miss_value (counted, one DIVERGENCE line). Offline: BB.PASS, vanilla's own pick.
	BB.round_add_on("get_new_boss", function()
		if not (S.ONLINE or S.RUN_LIVE) then return BB.PASS end
		local sel = S.VIEW and S.VIEW.blindSelect
		local b = sel and sel.boss
		if b then
			local key = b.bossKey or (b.pvp and "bl_bbr_nemesis") -- pvp rows -> the registered Nemesis blind
			if key and G.P_BLINDS and G.P_BLINDS[key] then
				ServerDriven.hit("blind.boss")
				return key
			end
		end
		local answer = ServerDriven.miss_answer("blind.boss")
		return answer
	end)

	-- 6f) BOSS REROLL (Director's Cut / Retcon / Boss Tag). G.from_boss_tag = the server ALREADY rerolled
	-- (tag_boss applies on grant server-side) -> visual-only: let native rebuild the boss row; the
	-- get_new_boss wrap returns the server's new boss. Otherwise it's a player-paid reroll: server action
	-- first, block on reject (no voucher / no rerolls left / can't afford).
	-- the gate is lovely/run.toml run.reroll_boss (open shape; tag.toml's SMODS-after insert runs after it in the header).
	do
		-- The view a boss reroll's native run was sent against, set only across that one synchronous call (below): the server's price is read from it.
		local reroll_view = nil
		-- the answer of lovely/run.toml's run.reroll_price (the `ease_dollars(-10)` lines of G.FUNCS.reroll_boss): the server's bossRerollCost
		-- while the reroll runs online, nil otherwise (offline, never registered, no price in the view) so native's own 10 stands
		BB.reroll_price = function()
			if not (S.ONLINE and reroll_view) then return nil end
			local a = messages.actions_of(reroll_view)
			local cost = a and tonumber(a.bossRerollCost)
			if cost == nil then F.logln("[DIVERGENCE] boss reroll: the view carries no bossRerollCost; native's price stands") end
			return cost
		end
		BB.round_add_on("reroll_boss", function(native_run, e)
			if F.run_start_pending() then waiting(e); return end
			if S.ONLINE and S.CONN and not G.from_boss_tag then
				-- Async: native's reroll runs from the action step, once, only on an accepted reply; a refusal re-arms
				-- the button and says why.
				local native_done = false
				local pre_view = S.VIEW -- the view the reroll was sent against
				F.action("rerollBoss", "", function(r)
					if not (r and r.accepted) then
						F.logln("boss reroll REJECTED: " .. F.fail_log(r))
						F.popup("CAN'T REROLL BOSS: " .. string.upper(F.fail_text(r)), G.C.RED)
						if e then e.disable_button = nil end
						return
					end
					F.voice_reply(r, r.view, pre_view, { native_eased = "rerollBoss" })
					F.logln("boss reroll -> server " .. tostring(r.view and r.view.blindSelect
						and r.view.blindSelect.boss and r.view.blindSelect.boss.bossKey))
					if native_done then return end
					native_done = true
					-- native's reroll_boss eases its price on its own lines (lovely run.reroll_price asks BB.reroll_price): the server's
					-- number is the one in the view the press was sent against, held for this one synchronous call and gone after it
					--   CLASS: native charges a price the server owns (a hardcoded 10) and the mod overwrites the money afterwards.
					reroll_view = pre_view
					local ok, res = pcall(native_run, e)
					reroll_view = nil
					if not ok then error(res, 0) end
					-- the marker of the patched price line: a miss shows once the reroll has run (the same deferred check as the shop's)
					pcall(check_body_marker, "run.reroll_price") -- a failed check never breaks the reroll
					return res
				end, { e = e, label = "rerollBoss", still_valid = function() return at_state("BLIND_SELECT") end })
				return
			end
			return BB.PASS
		end)
	end
end


end
