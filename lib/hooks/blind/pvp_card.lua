-- Part of lib/hooks/blind.lua: the PvP blind's target text and its blind card / ready button.
-- Moved as-is from lib/hooks/blind.lua M.install, now W.install_pvp_card() called from it. Loaded through ctx.load_lib; not a module (see bridge_files.parts).
-- Shared state is on W (relink_pending, relink_blocked, pvp_wait, blind_boss_status, start_counts, base_served).
return function(S, F, ctx, M, W)
local ServerDriven, log, messages, needs_patch = W.ServerDriven, W.log, W.messages, W.needs_patch

function W.install_pvp_card()
	-- PvP BLIND TARGET (display only). the retired pvp_decision_inputs forced blind.chips = 1e18 in a PvP blind so native never ends
	-- the round itself, and SMODS's G.FUNCS.blind_chip_UI_scale (smods/src/overrides.lua) rewrites blind.chip_text from
	-- that number EVERY FRAME, so the HUD target read 1e18. Show the opponent's score instead ("???" until a hand has been
	-- played), as BMP does. Wrapped here at frame 200, after SMODS assigned its version at load; the HUD node names the
	-- func by string ('blind_chip_UI_scale'), so the lookup is live and this wrap is what every frame calls. Chips (the
	-- decision input) are untouched; the phase and the score are server fields (S.VIEW / S.MATCH), never native state.
	ServerDriven.register("blind.pvp_target", { kind = "write_server_value", target = "FUNCS.blind_chip_UI_scale",
		desc = "PvP blind HUD target shows the opponent's score (??? until a hand is played), not the forced 1e18",
		install = function()
		if not (G.FUNCS and G.FUNCS.blind_chip_UI_scale) then error("no G.FUNCS.blind_chip_UI_scale") end
	end })
	-- the gate is the srv5 fork edit in the retired fork's G.FUNCS.blind_chip_UI_scale (open shape, per frame): the offline
	-- branch below (the count-up reset) runs while not online, as the old wrap's did.
	do
		BB.round_add_on("blind_chip_UI_scale", function(native_run, e, ...)
			local v = S.VIEW
			local ui = S.UI_MOD
			-- the PvP panel ended at the blind's own defeat (hooks/match_hud.lua F.match_hud_defeated, BMP blind_hud.lua:217-221): no writer touches
			-- the count's text any more, so it keeps the cash-out row's enemy score until vanilla's set_blind(nil) writes "0"
			if F.match_hud_panel_over(S.ONLINE and v and ui and ui.pvp_panel_shown(v) or false) then return nil end
			local ret = native_run(e, ...)
			if S.ONLINE and v and ui and ui.pvp_panel_shown(v) and G.GAME and G.GAME.blind then
				local score = ui and ui.opp_score_value(S.MATCH, v)
				-- hooks/match_hud.lua: opponent name, enemy label, enemy hands (once per panel); returns the score EASED (BMP's count-up,
				-- count-up toward the server's value, nil stays "???") and juices the panel on an opponent update
				if F.match_hud_blind then
					local okk, shown = pcall(F.match_hud_blind, e, score)
					if okk then score = shown end
				end
				local fmt = rawget(_G, "number_format") or tostring
				G.GAME.blind.chip_text = score and fmt(score) or "???"
				if e and e.config then
					local sn = rawget(_G, "scale_number")
					e.config.scale = (sn and score) and sn(score, 0.7, 100000) or 0.7
				end
				ServerDriven.hit("blind.pvp_target")
			elseif S.ONLINE and v and G.GAME and G.GAME.blind and messages.score(v.requirement) == math.huge then
				-- an unreachable (+infinity) requirement (the Lab demo): plain words, not "naneinf"; decided by the server's value only
				G.GAME.blind.chip_text = messages.UNREACHABLE_TEXT
				if e and e.config then e.config.scale = 0.3 end
			elseif S.ONLINE and v and G.GAME and G.GAME.blind and (v.roundOutcome == "FAILED" or v.phase == "BLIND_FAILED") then
				-- A failed blind: native's chip_text can read -1 on the cash-out ("Score at least"). Show the blind's own
				-- requirement (the server field).
				local req = messages.requirement_of(v)
				if req then
					G.GAME.blind.chip_text = messages.requirement_text(req)
					ServerDriven.hit("blind.pvp_target")
				end
			else
				pcall(F.match_hud_blind, nil) -- not in a PvP blind: the count-up and juice start over
			end
			return ret
		end)
	end

	-- the PvP Boss card on the blind-select screen (lib/ui/blind_card.lua, BMP 1.0.6 blind_choice.lua). One wrap of
	-- create_UIBox_blind_choice post-patches the node tree vanilla returns, ONLY when the server's Boss row is the PvP blind
	-- (S.VIEW.blindSelect.boss.pvp, never native's blind_choices). Name = the target seat's name; avatar = nemesis.key (BMP default colour) from
	-- name and the two server lives; the button reads READY (red) / UNREADY (green) from the server's pvpReady.you via the fill from server.
	local ready_model = { text = "Ready" }
	local function card_lib() return ctx.load_lib("lib/ui/blind_card.lua") end
	local function card_kit()
		return { UIT = G.UIT, C = G.C,
			dyna = function(spec) return DynaText(spec) end,
			sprite = function(pos)
				local sp = AnimatedSprite(0, 0, 1.4, 1.4, G.ANIMATION_ATLAS["blind_chips"], pos)
				sp:define_draw_steps({ { shader = "dissolve", shadow_height = 0.05 }, { shader = "dissolve" } })
				return sp
			end,
			avatar = function(key, size) -- BMP's blind_col atlas (nil when the game has no such blind: the chip fallback applies)
				return (ctx.load_lib("lib/ui/nemesis.lua").sprite({ G = G, AnimatedSprite = rawget(_G, "AnimatedSprite") }, key, size))
			end,
			blind_pos = function(key)
				local b = G.P_BLINDS and (G.P_BLINDS[key] or G.P_BLINDS.bl_bbr_nemesis)
				return b and b.pos or { x = 0, y = 4 }
			end,
			blind_colour = function(key)
				local fn = rawget(_G, "get_blind_main_colour")
				if not fn then return nil end
				local ok2, col = pcall(fn, key)
				return ok2 and col or nil
			end,
			darken = function(col, amt) local d = rawget(_G, "darken"); return d and d(col, amt) or col end,
		}
	end
	local function pvp_card_info(view, match)
		local nemesis = ctx.load_lib("lib/ui/nemesis.lua")
		local mhl = ctx.load_lib("lib/ui/match_hud.lua")
		local name = messages.opponent_display(view, match)
		local nem = messages.match_nemesis(match) -- the seat the server named my Nemesis (never the live target)
		local opp_lives = mhl.opp_lives(view, nem)
		local you = messages.pvp_ready(view) -- our Ready is the view's (pvpReady): a reconnect view that cleared it shows UNREADY with no push
		local a = messages.actions_of(view)
		local bs = type(view) == "table" and view.blindSelect
		local boss_row = type(bs) == "table" and bs.boss
		return { name = name, key = nemesis.key(mhl.my_lives(view, match), opp_lives, nem and nem.col), model = ready_model,
			state = card_lib().button_state(you, not (a and a.canSelectBlind == false), boss_row and boss_row.state, mhl.is_solo(match)) }
	end
	ServerDriven.register("blind.pvp_card", { kind = "write_server_value", target = "create_UIBox_blind_choice; FUNCS.slatro_pvp_ready_button",
		desc = "the PvP Boss card: opponent name, nemesis avatar, ???? score, Life or Death, READY/UNREADY from pvpReady.you",
		install = function()
		needs_patch("run.create_UIBox_blind_choice")()
		-- the gate is lovely/run.toml (open shape: applies() reads the server view, online or not)
		BB.round_add_on("create_UIBox_blind_choice", function(native_run, kind, run_info, ...)
			local t = native_run(kind, run_info, ...)
			-- the Run Info Blinds tab's Boss panel is the same PvP card: opponent name, nemesis avatar, "????" (BMP blind_choice.lua:155-159)
			if kind == "Boss" and card_lib().applies(S.VIEW) then
				local okp, errp = pcall(function()
					local info = pvp_card_info(S.VIEW, S.MATCH)
					info.run_info = run_info and true or nil
					card_lib().patch(t, card_kit(), info)
				end)
				if okp then ServerDriven.hit("blind.pvp_card") else log.warn("DIVERGENCE pvp boss card: the patch failed (" .. tostring(errp) .. "), vanilla's card shows") end
			end
			return t
		end)
		-- per frame: the server's pvpReady.you drives the label, colour and the press (never a local toggle)
		G.FUNCS.slatro_pvp_ready_button = function(e)
			local info = pvp_card_info(S.VIEW, S.MATCH)
			card_lib().frame(e, info.state, ready_model, G.C) -- nil state (not the blind on deck): vanilla's button stays
		end
	end })
end


end
