-- The match HUD (lives, timer, opponent location, lobby info) built into Balatro's own HUD.
-- lib/ui/match_hud.lua draws the pieces; this file puts them in and keeps the live data.
--
-- Technical notes:
-- This file owns the native hook point and the live data model; lib/ui/match_hud.lua holds the pure builders.
--   * create_UIBox_HUD wrap (this file is its only owner): in a live match the Ante box becomes LIVES, the Round box becomes the TIMER
--     (a button), the round-score box shows the ENEMY LOCATION between blinds, Run Info / Options shrink to make room for LOBBY INFO, and
--     the hand block gains the CALCULATE SCORE line and button.
--   * The PvP blind panel (lib/hooks/run.lua calls F.match_hud_blind from its blind_chip_UI_scale wrap): opponent name, "Current Enemy
--     score", "Enemy hands left".
--   * The G.FUNCS behind those nodes: per-frame refresh of the data, timer colour, calculate, lobby info.
-- Everything shown is a server field: S.VIEW (lives, actions, facts), S.MATCH (opponent, opponentUpdate), and the controller's hud_data on
-- S.UI_MOD.hud_data (clock rows, pvpReady). Native G.* is only drawn into. The one exception is the highlighted hand, which is read as INPUT
-- (which cards the player picked) for the preview request, exactly as the joker badges do.

return function(S, F, ctx)
	local M = {}
	local messages = ctx.messages

	local mh_lib
	local function mh()
		mh_lib = mh_lib or ctx.load_lib("lib/ui/match_hud.lua")
		return mh_lib
	end
	local function kit() return { UIT = G.UIT, C = G.C, button = UIBox_button, dyna = function(spec) return DynaText(spec) end } end
	local Present = ctx.load_lib("lib/present.lua") -- loaded once (the style table: STYLE.opp_score)
	local ov_lib
	local function ov() ov_lib = ov_lib or ctx.load_lib("lib/ui/stream_overlay.lua"); return ov_lib end -- cached: the HUD runs every frame
	local stream_box -- the small "on stream" line under the PvP panel (its own UIBox; the name's DynaText is never touched)
	local function remove_stream_box() if stream_box then pcall(function() stream_box:remove() end); stream_box = nil end end
	local nem_lib
	local function nemesis() -- read-only avatar key (pure: both lives, BMP default colour)
		nem_lib = nem_lib or ctx.load_lib("lib/ui/nemesis.lua")
		return nem_lib
	end
	local standings_lib
	local function Standings() -- the Royale board's pure side (lib/ui/standings.lua): the "Beat:" / "Leading:" label here
		standings_lib = standings_lib or ctx.load_lib("lib/ui/standings.lua")
		return standings_lib
	end

	-- the model the bound texts read (refreshed once per frame from the server fields)
	local hm = { lives_me = "-", lives_opp = "-", timer_text = "-", timer_label = "Your timer", opp_clock_text = "-", timer_tip1 = "", timer_tip2 = "",
		loc_text = "Selecting", row_l1 = "Round", row_l2 = "score",
		calc_text = "", calc_text_max = "", enemy_hands = "?", opp_name = ctx.messages.OPPONENT_FALLBACK, opp_stream_text = "", blind_label = "Current Enemy score" }
	local derived_keys = {} -- the keys the last refresh copied from the derived model (mh().derive) onto hm
	local cs = nil -- the Calculate Score state (lib/ui/match_hud.lua calc_*): press / pending / held reply / shown number
	local function calc_state() cs = cs or mh().calc_new(); return cs end
	local frames = 0
	-- effect state (see "presentation effects" below), all reset when the match ends
	local pending_lives = {} -- "+N"/"-N" cues the lives push handed over (F.hud_lives_cue), waiting behind my showing hand (mh().lives_drain)
	local enemy = nil      -- the enemy score count-up state (lib/ui/match_hud.lua ease_*); nil = fresh
	local last_opp = nil   -- what the panel showed of the target seat last (match_hud.lua panel_key)
	local prev_bonus = nil -- my ante clock as the last view read it ({ ante, budget, why }): a budget that grew on a skip pops "+Ns" (mh().timer_bonus_step)
	local pending_cues = {} -- opponentCue kinds received while my hand was showing, in arrival order (a life waits behind my score)
	local loc_ctl = { popup = nil } -- the open enemy-location hover popup (BMP ctrl.popup)
	local icon_err = nil -- the last enemy-icon sync error logged (slatro_chips_or_loc), so a per-frame failure is logged once, not swallowed
	local panel_over = false -- the PvP panel ended at the blind's defeat (F.match_hud_defeated below); reset when the match ends
	ctx.on_leave(function()
		cs, enemy, last_opp, prev_bonus = nil, nil, nil, nil
		panel_over = false
		pending_cues, pending_lives = {}, {}
		hm.show_loc = nil
		icon_err = nil
		remove_stream_box()
		pcall(function() if S.UI_MOD and S.UI_MOD.hide_standings then S.UI_MOD.hide_standings() end end) -- the Royale board goes, collapsed state with it
		if loc_ctl.popup then pcall(function() loc_ctl.popup:remove() end); loc_ctl.popup = nil end
	end)

	local function hud_data() local ui = S.UI_MOD; return ui and ui.hud_data or nil end

	-- ---- presentation effects (BMP 1.0.6), all triggered by a change in a SERVER value ---------------------------------------

	local function now_real() return (G and G.TIMERS and G.TIMERS.REAL) or 0 end

	-- BMP ease_lives: "+N" / "-N" over the lives box (IMPORTANT for a gain, RED for a loss) with its two sounds
	local function play_cues(list) local say = F.game_call.play_sound; if not say then return end; for _, s in ipairs(list) do say({ code = s[1], pitch = s[2], volume = s[3] }) end end -- the bootstrap's sound game call (serverlatro.lua def_game_call), not a copy of play_sound

	-- blockable = false: BMP ease_lives (ui/game/functions.lua) queues it non-blockable, so the popup + sounds fire at once and are not held
	-- behind the queue's blocking events (a scoring count-up, the round-end cash-out) that would put the life-loss cue seconds late.
	-- One popup over a HUD box (`area` = the key of its G.hand_text_area text row): the lives box's "-N" and the timer box's "+Ns" are the same
	-- style, differing only in the box and the fx the pure side hands over.
	local function box_popup(area, fx)
		if not (G and G.HUD and G.hand_text_area and G.E_MANAGER and rawget(_G, "attention_text") and rawget(_G, "Event")) then return end
		G.E_MANAGER:add_event(Event({ trigger = "immediate", blockable = false, func = function()
			local box_ui = G.hand_text_area and G.hand_text_area[area]
			if box_ui and box_ui.parent then
				attention_text({ text = fx.text, scale = fx.scale, hold = fx.hold, cover = box_ui.parent,
					cover_colour = G.C[fx.colour], align = "cm" })
				play_cues(fx.sounds)
			end
			return true
		end }))
	end
	local function lives_popup(fx) box_popup("ante", fx) end
	-- The skip bonus: "+60s" / "-60s" over the Timer box (mh().timer_bonus_step builds the fx from the view's own ante clock)
	local function timer_popup(fx) box_popup("round", fx) end

	-- The opponent's cues are SERVER EVENTS (the opponentCue push, routed here by lib/hooks/match_push.lua): the opponent lost a life (holo1 +
	-- gong, then BMP's score/hands row jiggle) or skipped a blind (negative + gong). Nothing here compares numbers, so a resent view or a
	-- reconnect replays nothing. The sounds are the sound owner's (F.player.voice_cue, STYLE.opp_cue).
	-- A cue whose style says after_hand waits while my own hand's count-up is on screen (the opponent's life falling to MY hand is not heard
	-- before that hand's score is); the others are heard at once. The style says which (juice, after_hand), never the kind.
	local juice_hud -- assigned with the PvP panel code below
	local function voice_opp_cue(kind)
		local pl = F.player
		if not (pl and pl.voice_cue) then return end
		local ok, cue = pcall(pl.voice_cue, kind)
		if ok and cue and cue.juice and juice_hud then pcall(juice_hud) end
		F.logln("[CUE] the opponent cue " .. tostring(kind) .. ": sound played")
	end
	local function drain_cues(showing)
		if showing or #pending_cues == 0 then return end
		local list = pending_cues
		pending_cues = {}
		for _, kind in ipairs(list) do voice_opp_cue(kind) end
	end
	function F.opp_cue(kind)
		if S.MATCH == nil then return end
		local pl = F.player
		local cue = pl and pl.cue_of and pl.cue_of(kind)
		if not (cue and cue.after_hand) then voice_opp_cue(kind); return end -- only a cue the style holds waits behind my hand's score
		pending_cues[#pending_cues + 1] = kind
		drain_cues(F.hand_showing ~= nil and F.hand_showing() == true)
	end
	-- The decisive push (pvpResult, matchResult) is routed and show_end_now hides the HUD in the same drain: the end screen plays what is
	-- still waiting once, with no hand showing (the gate waited for it), before it hides the HUD.
	-- A new match (matchStart, a rematch included): cues of the old one (the opponent's and my lives') never play into it, and the clock
	-- baseline starts over (the new HUD's first read seeds it).
	function F.opp_cues_reset() pending_cues, pending_lives = {}, {}; prev_bonus = nil end
	-- MY lives moved: the push that wrote the number hands over its cue (mh().life_delta of the number before vs after it, server-vs-server);
	-- the HUD's refresh plays it once my hand's count-up has ended (mh().lives_drain).
	function F.hud_lives_cue(fx)
		if S.MATCH == nil or type(fx) ~= "table" then return end
		pending_lives[#pending_lives + 1] = fx
	end
	function F.hud_flush_cues()
		if S.MATCH ~= nil then drain_cues(false) end
	end

	-- the hud_data as the pure derive wants it: the controller's rows + the server view / match read now. silent = no effects (HUD build)
	local function refresh(silent)
		local f = hud_data()
		if not f then return end
		local play
		-- BMP's loseGame / winGame show no life popup: the number may still move while the decided match's screen is pending or up
		local ui = S.UI_MOD
		local screen = ui and ui.match_end_active and ui.match_end_active()
		-- my own hand's count-up is still running: the lives box (numbers, "-N", the opponent's sounds) waits for it to end
		local showing = (not silent) and F.hand_showing ~= nil and F.hand_showing() == true
		pending_lives, play = mh().lives_drain(pending_lives, showing, screen, silent)
		for _, fx in ipairs(play) do pcall(lives_popup, fx) end -- the only life-loss cue (BMP ease_lives), handed over by the lives push
		-- the opponent's cues (server events, queued behind my showing hand) play here once that hand has ended
		-- (match_end's show_end_now flushes them through F.hud_flush_cues before the HUD goes)
		if not silent then drain_cues(showing) end
		if not silent then
			local okc, c = false, nil
			okc, c = pcall(F.ante_clock)
			local bonus
			prev_bonus, bonus = mh().timer_bonus_step(prev_bonus, S.VIEW and S.VIEW.ante, okc and c or nil)
			if bonus then pcall(timer_popup, bonus) end
		end
		local m = mh().derive({ view = S.VIEW, match = S.MATCH, ante_row = f.ante_row, pvp_row = f.pvp_row, opp_clock = f.opp_clock,
			timer_ms = f.timer_ms, messages = messages,
			-- the screen being drawn (a render fact: where BMP swaps the round-score row, game_state.lua:319-340 / functions.lua:80)
			screen = mh().screen_of(G and G.STATES, G and G.STATE, G and G.GAME and G.GAME.facing_blind), prev_loc = hm.show_loc })
		-- every derived field goes onto the model, a field the derive no longer sets (nil this frame) is cleared, so a new derived field
		-- (pair: "you vs them" or own lives only) can never be left out of the HUD.
		--   CLASS: a hand-copied field list drifted from its source (hm.pair was missing); the copy is now total.
		-- While my hand is still shown, both drawn lives numbers wait for its count-up (a render hold, mh().apply_model; never a decision input).
		mh().apply_model(hm, m, derived_keys, showing)
		local nem = messages.match_nemesis(S.MATCH) -- the seat the server named my Nemesis (never the live target)
		hm.nemesis_key = nemesis().key(mh().my_lives(S.VIEW, S.MATCH),
			mh().opp_lives(S.VIEW, nem), nem and nem.col) -- the Nemesis wears the Nemesis seat's colour
		hm.blind_label = Standings().target_label(S.MATCH) or "Current Enemy score" -- Royale: "Beat:" / "Leading:" (BMP blind_hud.lua:20-27)
		hm.latency_text = mh().latency_marker(F.sim_latency_ms and F.sim_latency_ms() or 0)
		hm.row_l1 = m.show_loc and "Enemy" or hm.orig_l1 or "Round"
		hm.row_l2 = m.show_loc and "location" or hm.orig_l2 or "score"
	end

	-- ---- the selection key of the highlighted hand (server indices, left to right): the preview request's `cards` ---------------
	local SelectionKey = ctx.load_lib("lib/render/selection_key.lua") -- pure, shared with joker_badges and the Play verdict
	local function selection_key()
		local hl = G and G.hand and G.hand.highlighted
		if type(hl) ~= "table" or hl[1] == nil or type(F.uid_to_index) ~= "function" then return "" end
		local uids = {}
		for _, c in ipairs(hl) do uids[#uids + 1] = c.slatro_uid end
		return SelectionKey.of(uids, F.uid_to_index)
	end
	M.selection_key = selection_key

	-- ---- tree helpers ---------------------------------------------------------------------------------------------------------------
	-- depth-first search of a plain node table: the node whose config satisfies pred, and its parent + index
	local function find(node, pred, parent, idx)
		if type(node) ~= "table" then return nil end
		if type(node.config) == "table" and pred(node) then return node, parent, idx end
		if type(node.nodes) == "table" then
			for i = 1, table.maxn(node.nodes) do
				local a, b, c = find(node.nodes[i], pred, node, i)
				if a then return a, b, c end
			end
		end
		return nil
	end
	local function by_id(id) return function(n) return n.config.id == id end end
	local function text_of(node) -- first T of a subtree
		return find(node, function(n) return n.n == G.UIT.T end)
	end

	-- a vanilla DynaText re-pointed at a model field (BMP does the same): string, size, letter colour
	local function retarget(obj, field, scale, colour)
		obj.config.string = { { ref_table = hm, ref_value = field } }
		obj.config.scale, obj.scale = scale, scale
		obj.colours = { colour }
		if obj.config.colours then obj.config.colours = obj.colours end
		if obj.update_text then obj:update_text(true) end
	end

	-- Point an enemy-icon sprite at what the server's blindKey names and show/hide it (the row's icon and the hover popup's share this).
	-- `want` = whether the icon may show at all. Returns whether it is visible.
	-- what the server's blind names for the icon: tgt (key/atlas/avatar, nil when none) and def (the game's P_BLINDS row, nil when it cannot draw)
	local function icon_state()
		local tgt = mh().icon_target(hm.opp_blind_key, hm.nemesis_key, G.P_BLINDS, hm.opp_pvp_blind)
		local def = tgt and G.P_BLINDS and G.P_BLINDS[tgt.key]
		if def == false then def = nil end
		return tgt, def
	end
	local function sync_icon(spr, want)
		local tgt, def = icon_state()
		local vis = mh().icon_visible(want, tgt and tgt.key, def ~= nil)
		if vis then
			-- BMP draws the blind's own atlas (def.atlas or blind_chips); the Nemesis is the avatar atlas
			local atlases = G.ANIMATION_ATLAS or {}
			local atlas = (tgt.avatar and atlases[nemesis().ATLAS]) or atlases[tgt.atlas or "blind_chips"] or atlases.blind_chips
			local stamp = tgt.key .. "|" .. tostring(atlas)
			if spr.slatro_key ~= stamp then
				nemesis().repoint(spr, atlas, def.pos)
				spr.slatro_key = stamp
			end
		end
		if spr.states.visible ~= vis then spr.states.visible = vis end
		return vis
	end

	-- BMP's icon sprite (PvP ui/game/enemy_location.lua :7-37) on the blind's atlas (the Nemesis: the avatar atlas) with its two draw
	-- steps, a dissolve with a drop shadow then a plain dissolve. BMP builds it through the smods sprite factory; for an animation atlas
	-- (blind_chips, the avatar atlas) that factory is exactly AnimatedSprite(x, y, w, h, atlas, pos), which is called directly here
	-- because a module never references the loader/smods globals (test/modules_spec.lua).
	local function new_icon_sprite(tgt, def)
		local atlases = G.ANIMATION_ATLAS or {}
		local atlas = (tgt.avatar and atlases[nemesis().ATLAS]) or atlases[tgt.atlas or "blind_chips"] or atlases.blind_chips
		local spr = AnimatedSprite(0, 0, 0.4, 0.4, atlas, def.pos)
		spr:define_draw_steps({ { shader = "dissolve", shadow_height = 0.05 * 0.4 * 0.75 }, { shader = "dissolve" } })
		return spr
	end

	-- The popup's icon slot, as BMP: the blind sprite; the key as a 0.35 white DynaText when the game has no such blind; an empty
	-- Moveable when the server names none. `made.spr` is the sprite to remove if the build fails after it was constructed.
	local function loc_icon_slot(M2, k, made)
		local tgt, def = icon_state()
		if tgt and def and rawget(_G, "AnimatedSprite") and G.ANIMATION_ATLAS and G.ANIMATION_ATLAS.blind_chips then
			made.spr = new_icon_sprite(tgt, def)
			local icon = M2.icon_node(k, made.spr)
			icon.config.id = "slatro_popup_blind_icon"
			return icon
		elseif tgt and not def and rawget(_G, "DynaText") then
			return { n = k.UIT.O, config = { object = DynaText({ string = { tostring(tgt.key) }, colours = { G.C.WHITE }, scale = 0.35, shadow = true }) } }
		end
		return { n = k.UIT.O, config = { object = Moveable() } }
	end
	local function loc_stamp() local tgt, def = icon_state(); return tgt and (tgt.key .. (def and "" or "!")) or "none" end

	-- BMP build_popup (API ui/enemy_location.lua :115-121) fed by the model: the opponent's name and the same location swatch + icon,
	-- opened above the hovered node. A solo match has no opponent, so no popup (BMP popup_disabled, checked per hover, API :137); nor
	-- does a game whose opponent location the server hides (Major League).
	local function build_loc_popup(major)
		if not mh().loc_popup_allowed(hm.solo, hm.loc_hidden) then return nil end
		local M2, k, made = mh(), kit(), {}
		local okb, box = pcall(function()
			local icon = loc_icon_slot(M2, k, made)
			local rows = M2.popup_rows(k, { name = hm.opp_name, ref = hm, icon = icon })
			return UIBox({ definition = M2.popup_definition(k, rows), config = M2.popup_placement(major) })
		end)
		if not okb then
			if made.spr then pcall(function() made.spr:remove() end) end -- no sprite left registered on the error path
			error(box, 0)
		end
		loc_ctl.major, loc_ctl.stamp = major, loc_stamp()
		return box
	end

	-- An open popup follows the server's blind like the row icon does (BMP update_enemy_location_render, PvP :143-164): when the
	-- drawable target changes while it is open, it is rebuilt in place (the icon slot is a different node kind per case).
	local function follow_popup()
		if not (loc_ctl.popup and loc_ctl.major) or loc_stamp() == loc_ctl.stamp then return end
		local old = loc_ctl.popup
		loc_ctl.popup = nil
		pcall(function() old:remove() end)
		local okb, fresh = pcall(build_loc_popup, loc_ctl.major)
		if okb and fresh then loc_ctl.popup = fresh end
	end

	-- The TIMER box's hover (like the enemy-location row): the same popup box and row style, the opponent's name and THEIR clock, live
	-- while open (the value reads hm.opp_clock_text each frame). It shows the PUBLISHED clock: the server withholds their clock push while
	-- their last hand is still counting up here (MatchClocks.sendPvpClock), and no view field says so, so a running clock keeps counting
	-- from its last push and cleanups on the next one. A dash until their clock has been pushed. A solo match has no opponent: no popup.
	local timer_ctl = { popup = nil }
	local function build_timer_popup(major)
		local M2, k = mh(), kit()
		-- BMP's hint lines first (shown alone too: a solo match has no opponent row), then the opponent's name and clock
		local rows = M2.timer_hover_rows(k, hm, hm.opp_name, hm.solo)
		return UIBox({ definition = M2.popup_definition(k, rows), config = M2.popup_placement(major) })
	end

	local log = ctx.log
	-- Add or remove the enemy icon slot in the round-score value box (e = the chips text node; its parent C{maxw 2.2} sits in the
	-- value box) to match the state, then point the sprite at the server's blind. Recalculates the box only on a flip.
	local function place_icon(e)
		local box = e.UIBox
		if not (box and box.get_UIE_by_ID) then return end
		local valuebox = e.parent and e.parent.parent
		if not valuebox then return end
		local M2 = mh()
		local tgt, def = icon_state()
		local vis = M2.icon_visible(hm.show_loc, tgt and tgt.key, def ~= nil)
		local icon = box:get_UIE_by_ID("slatro_enemy_blind_icon")
		if vis and not icon then
			if not (rawget(_G, "AnimatedSprite") and G.ANIMATION_ATLAS) then return end
			-- the sprite first: if it throws, nothing was added, so no lone gap piles up frame after frame
			local node = M2.icon_node(kit(), new_icon_sprite(tgt, def))
			box:set_parent_child({ n = G.UIT.B, config = { w = M2.SLOT_GAP_W, h = 0.1, id = M2.GAP_ID } }, valuebox)
			node.config.w, node.config.h = M2.SLOT_ICON_W, M2.SLOT_ICON_W
			box:add_child(node, valuebox)
			icon = box:get_UIE_by_ID("slatro_enemy_blind_icon")
		elseif icon and not vis then
			local gap = box:get_UIE_by_ID(M2.GAP_ID)
			local kids = valuebox.children
			for i = #kids, 1, -1 do
				if kids[i] == icon or kids[i] == gap then table.remove(kids, i) end
			end
			if gap then gap:remove() end
			icon:remove()
			box:recalculate()
			return
		end
		local spr = icon and icon.config.object
		if spr and spr.states then sync_icon(spr, hm.show_loc) end
	end
	local function step(fn) local okk, err = pcall(fn); if not okk then log.warn("match HUD patch step failed: " .. tostring(err)) end end
	-- The native HUD definition, in place. Pure tree edits; each piece is guarded so a vanilla layout drift loses one box, not the HUD.
	local lat_box = nil -- the floating "Simulated latency" label (nil while the option is Off)
	local function patch_hud(def)
		local k = kit()
		local M2 = mh()
		refresh(true)
		-- LIVES: the Ante box's label and number row
		step(function()
			local ante = find(def, by_id("hud_ante"))
			ante.config.func = "slatro_hud_tick"
			local label = text_of(ante.nodes[1])
			if label then label.config.text = "Lives" end
			-- the original ante_UI_count DynaText stays (vanilla's ease_ante looks it up by id); it now shows MY lives
			local row = ante.nodes[2]
			local orig = find(row, by_id("ante_UI_count"))
			if orig and orig.config.object then
				retarget(orig.config.object, "lives_me", 0.64, G.C.IMPORTANT)
				orig.config.object.config.maxw = 0.5
				row.nodes = { M2.lives_row(k, hm, orig) }
			else
				row.nodes = { M2.lives_row(k, hm) }
			end
		end)
		-- TIMER: the Round box, its number row is the button
		step(function()
			local inner, box = find(def, by_id("row_round_text"))
			local label = text_of(box.nodes[1])
			if label then label.config.ref_table, label.config.ref_value, label.config.text, label.config.scale = hm, "timer_label", nil, 0.3 end
			inner.config.button, inner.config.hover, inner.config.func = "slatro_pvp_timer", true, "slatro_timer_box"
			local orig = find(inner, by_id("round_UI_count")) -- kept: vanilla's ease_round looks it up by id; it now shows the timer
			if orig and orig.config.object then
				retarget(orig.config.object, "timer_text", 0.8, G.C.UI.TEXT_DARK)
			else
				inner.nodes = { { n = G.UIT.T, config = { ref_table = hm, ref_value = "timer_text", scale = 0.8, colour = G.C.UI.TEXT_DARK, shadow = true } } }
			end
		end)
		-- ENEMY LOCATION: the round-score box's two label lines and its value follow the model between blinds
		step(function()
			local row = find(def, by_id("row_dollars_chips"))
			local chips = find(row, function(n) return n.config.id == "chip_UI_count" end)
			chips.config.func = "slatro_chips_or_loc"
			local r1, lines = find(row, function(n) return n.config.maxw == 1.3 end)
			local l1 = text_of(r1)
			hm.orig_l1 = l1 and l1.config.text or "Round"
			hm.row_l1 = hm.orig_l1
			if l1 then l1.config.ref_table, l1.config.ref_value, l1.config.text = hm, "row_l1", nil end
			local second = lines.nodes[2] and text_of(lines.nodes[2])
			hm.orig_l2 = second and second.config.text or "score"
			hm.row_l2 = hm.orig_l2
			if second then second.config.ref_table, second.config.ref_value, second.config.text = hm, "row_l2", nil end
			-- BMP's shape: stake chip LEFT of the labels, value box minw 2.8 / minh 0.7. The enemy's blind icon (gap + 0.4 icon) is
			-- added into the value box by slatro_chips_or_loc when there is a blind to show and removed when there is none.
			local stake = find(row, function(n) return n.n == G.UIT.O end)
			assert(r1 and second and l1 and stake, "round-score row shape drifted")
			row.nodes[1] = M2.location_row(k, { stake = stake, l1 = l1, l2 = second, chips = chips })
		end)
		-- the simulated-latency marker: a floating label of its own (no HUD height), only while the option is on; it removes itself per frame
		step(function()
			if lat_box then pcall(function() lat_box:remove() end); lat_box = nil end
			if hm.latency_text then
				lat_box = UIBox({ definition = M2.latency_label(k, hm, "slatro_latency_label"), config = M2.latency_placement(G.ROOM_ATTACH) })
			end
		end)
		-- LOBBY INFO between Run Info and Options; both shrink to 1.2 high
		step(function()
			local info, parent, i = find(def, by_id("run_info_button"))
			local opts = find(def, function(n) return n.config.button == "options" end)
			info.config.minh = 1.2
			if opts then opts.config.minh = 1.2 end
			table.insert(parent.nodes, i + 1, M2.lobby_button(k))
		end)
		return def
	end

	-- CALCULATE SCORE under the chips x mult row, in EVERY competitive run (solo or PvP): BMP's block appended to the vanilla HUD's hand block
	-- (the node its InterfacePreview.lua path reaches). Built whenever the player's Score Preview setting is on (a local setting, known at the
	-- build; off = the vanilla HUD, lib/ui/match_hud.lua calc_append): a solo run's HUD is built by Game:start_run BEFORE the server's view
	-- exists, so no server fact can gate the build; the per-frame func (slatro_calc_block) shows it by the server's phase, the server's
	-- previewEnabled flag and the setting.
	local function add_calc(def)
		local nodes = mh().calc_parent(def, find, by_id)
		assert(nodes, "hand block not found: no calculate block")
		mh().calc_append(nodes, F.config_flag("score_preview") or false, function() return mh().calc_block(kit(), hm) end)
	end

	-- A match (server state: S.MATCH) is live: the HUD is the match HUD.
	local function live() return S.MATCH ~= nil end

	-- ---- the PvP blind panel ---------------------------------------------------------------------------------------------------
	-- Called by hooks/run.lua's blind_chip_UI_scale wrap (e = the HUD_blind_count node) while the server view is in a PvP blind. Patches
	-- the panel once per HUD_blind instance: the opponent's name replaces the blind's, the label reads "Current Enemy score", the reward
	-- row reads "Enemy hands left: N". The enemy score itself is fed by that wrap (chip_text).
	-- BMP juice_up_pvp_hud: an opponent update arrived in the PvP blind -> the score and the hands rows jump
	function juice_hud()
		local hb = G and G.HUD_blind
		if not hb then return end
		for _, id in ipairs({ "HUD_blind_count", "dollars_to_be_earned" }) do
			local n = hb:get_UIE_by_ID(id)
			if n and n.juice_up then n:juice_up() end
		end
	end

	-- The enemy score as the HUD shows it this frame (BMP ease_enemy_score). raw = the server's score (opp_score_value: nil = "???").
	local function enemy_score(raw)
		local M2 = mh()
		local target = messages.match_opponent(S.MATCH)
		local o = M2.panel_key(target)
		local fresh = o ~= nil and o ~= last_opp
		local seen = last_opp ~= nil -- the first one seen on entering the blind is the stale one: no juice for it
		last_opp = o
		local now = now_real()
		enemy = M2.ease_feed(enemy or M2.ease_new(), raw, now, Present.STYLE.opp_score.seconds) -- the style table's count-up length
		if fresh and seen then pcall(juice_hud) end
		return M2.ease_value(enemy, now)
	end

	local patch_panel
	-- The undo paired with patch_panel (BMP PVP.UI.reset_blind_HUD): every binding patch_panel rebinds is saved on the HUD_blind instance
	-- (hb.slatro_pvp_saved: the nodes and their ORIGINAL values) and put back here, then the flag is cleared. Idempotent (no flag = nothing
	-- to do) and safe when the HUD was rebuilt (the flag and the saved nodes live on the old instance; a new HUD_blind starts unpatched).
	local function unpatch_panel()
		local hb = G and G.HUD_blind
		local sv = hb and hb.slatro_pvp_panel and hb.slatro_pvp_saved
		if not hb or not hb.slatro_pvp_panel then return end
		hb.slatro_pvp_panel, hb.slatro_pvp_saved = nil, nil
		remove_stream_box()
		if not sv then return end
		pcall(function()
			local obj = sv.name_obj
			if obj then
				obj.config.string = sv.name_string
				obj.config.maxw = sv.name_maxw
				obj.scale = obj.config.scale or obj.scale
				obj:update_text(true)
				if obj.config.maxw and obj.config.W and obj.config.W > 0 then obj.scale = obj.scale * math.min(1, obj.config.maxw / obj.config.W) end
				obj:update_text(true)
			end
		end)
		pcall(function()
			local label = sv.label
			if label then
				label.config.ref_table, label.config.ref_value, label.config.text = sv.label_ref_table, sv.label_ref_value, sv.label_text
				label.config.prev_value = nil
			end
			local reward = sv.reward
			if reward then reward.config.func = sv.reward_func end
			local t = sv.reward_text_node
			if t then
				t.config.text = sv.reward_text
				if t.config.text_drawable then t.config.text_drawable:set(t.config.text) end
			end
			local dyn = sv.dollars_obj
			if dyn then
				dyn.config.string = sv.dollars_string
				dyn:update_text(true)
			end
			hb:recalculate()
		end)
	end
	-- THE PANEL'S END (BMP blind_hud.lua:217-221). BMP overrides Blind:defeat: right after vanilla's defeat it calls reset_blind_HUD (the panel's
	-- name, labels, reward and count go back to the blind's own bindings), and from then on NOTHING writes the count's text: it keeps the text the
	-- cash-out row left (the enemy's final score, blind_hud.lua:197-199) until vanilla's own set_blind(nil) inside the defeat sets it to "0"
	-- (blind.lua:337-343, 0.95 of the 1.3 s dissolve), while the panel slides out. The panel is over from that defeat, not from the server's
	-- next blind (the view's inPvpBlind lingers until then), and the per-frame writers (the blind_chip_UI_scale wrap, native's own rewrite from
	-- blind.chips) stay off for it: a writer that still ran never let the number reach "0".
	--   CLASS: the end of the panel was decided by the server's blind flag (a second clock) instead of the one native event it ends on.
	-- `final` is the cash-out row's own text, the opponent's FINAL score of the blind (view.pvpEnemyScore through ui.eval_blind_text): BMP sets
	-- chip_text to it at the row (blind_hud.lua:197-199) and the reset rebinds the count to chip_text, so the ended panel reads that final score
	-- (never the last live count the per-frame writer left, never the blind's "Score at least" target) until vanilla's 0.
	--   CLASS: the ended panel's number had a second producer (the per-frame writer's last live value) next to the cash-out row's final score.
	function F.match_hud_defeated(final)
		if not (G and G.HUD_blind and G.HUD_blind.slatro_pvp_panel) then return end -- no PvP panel up: nothing to end (a plain blind's defeat)
		unpatch_panel()
		panel_over = true
		if final ~= nil and G.GAME and G.GAME.blind then G.GAME.blind.chip_text = final end
	end
	-- true while the panel is over and the blind's view is still the PvP one (shown = the server says the panel's blind is still the live one); the
	-- first frame with the view past it (the next blind) lifts the flag
	function F.match_hud_panel_over(shown)
		if not panel_over then return false end
		if not shown then panel_over = false; return false end
		return true
	end
	-- e == nil: not in a PvP blind -> the effects start over next blind. Otherwise returns the score to SHOW (eased; nil = "???").
	function F.match_hud_blind(e, raw)
		if e == nil then
			enemy, last_opp, hm.shown_enemy_score = nil, nil, nil
			panel_over = false
			unpatch_panel()
			return nil
		end
		-- A solo lobby wears the same panel (the Nemesis is named "Robot" by the server, its score stays "???"): the blind box shows the
		-- PvP content and never a normal boss blind's "Score at least". Only a run with no match at all (no opponent named) keeps native's.
		--   CLASS: "alone" was read as "no PvP panel", so a solo Nemesis blind kept vanilla's name + requirement label.
		if not live() then return raw end
		local shown = enemy_score(raw)
		-- the small marker line under the panel: the server's opponentOverlay flag (the target seat's overlay), read every frame
		local target = messages.match_opponent(S.MATCH)
		hm.opp_stream_text = ov().hud_tag(target ~= nil and target.overlay == true)
		hm.shown_enemy_score = shown ~= nil and messages.score_text(shown) or "???" -- the hover's opponent score is the one the blind panel shows, never the raw push
		patch_panel(e)
		return shown
	end

	function patch_panel(e)
		local hb = G and G.HUD_blind
		if not hb or not (e and e.parent and e.parent.parent) then return end
		-- the avatar: the opponent's nemesis chip (vanilla boss sprite by server name + both lives), a render-only sprite swap.
		-- Vanilla Blind:set_blind restores the blind's own pos every blind (blind.lua:735, and an event at :137), so the pos is
		-- applied from every frame of the PvP blind and written only when the sprite is not already on it.
		local okp, errp = pcall(function()
			-- BMP blind_hud.lua:87-89: the sprite's atlas becomes the avatar atlas, then its pos the nemesis key's row
			local def = hm.nemesis_key and G.P_BLINDS and G.P_BLINDS[hm.nemesis_key]
			local spr = G.GAME and G.GAME.blind and G.GAME.blind.children and G.GAME.blind.children.animatedSprite
			if def and spr and spr.set_sprite_pos and nemesis().needs_repoint(G, spr, hm.nemesis_key) then
				nemesis().repoint(spr, G.ANIMATION_ATLAS and G.ANIMATION_ATLAS[nemesis().ATLAS], def.pos)
			end
		end)
		if not okp then log.warn("nemesis avatar repoint failed: " .. tostring(errp)) end
		-- No mod plate under this panel (BMP shows none): lovely/match_hud.toml "match_hud.no_blind_badge" makes SMODS'
		-- HUD_blind_badge func skip bl_bbr_nemesis, so there is nothing to undo here.
		if hb.slatro_pvp_panel then return end
		hb.slatro_pvp_panel = true
		remove_stream_box()
		pcall(function() -- a small line under the panel, bound to hm.opp_stream_text (empty = nothing drawn); the name is not touched
			stream_box = UIBox({
				definition = { n = G.UIT.ROOT, config = { align = "cm", padding = 0.02, colour = G.C.CLEAR }, nodes = {
					{ n = G.UIT.T, config = { ref_table = hm, ref_value = "opp_stream_text", scale = 0.3, colour = G.C.ORANGE, shadow = true } } } },
				config = { align = "bm", offset = { x = 0, y = 0.05 }, major = hb },
			})
		end)
		local sv = {}
		hb.slatro_pvp_saved = sv
		refresh()
		pcall(function()
			local name = hb:get_UIE_by_ID("HUD_blind_name")
			local obj = name and name.config.object
			if obj then
				sv.name_obj, sv.name_string, sv.name_maxw = obj, obj.config.string, obj.config.maxw
				obj.config.string = { { ref_table = hm, ref_value = "opp_name" } }
				-- BMP blind_hud.lua:41-47: maxw 4.5, the scale back to the DynaText's own config.scale, then shrunk only when the
				-- name is wider than maxw (vanilla scales at init only, so a scale left shrunk by a longer earlier name would stay)
				obj.config.maxw = 4.5
				obj.scale = obj.config.scale or obj.scale
				obj:update_text(true)
				if obj.config.W and obj.config.W > 0 then obj.scale = obj.scale * math.min(1, obj.config.maxw / obj.config.W) end
				obj:update_text(true)
			end
		end)
		pcall(function()
			local panel = e.parent.parent
			local label = panel.children[1].children[1]
			label.config.prev_value = label.config.text
			sv.label, sv.label_ref_table, sv.label_ref_value, sv.label_text = label, label.config.ref_table, label.config.ref_value, label.config.text
			label.config.ref_table, label.config.ref_value = hm, "blind_label"
			local reward = panel.children[3]
			sv.reward, sv.reward_func = reward, reward.config.func
			reward.config.func = nil
			reward.states.visible = true
			local t = reward.children[1]
			sv.reward_text_node, sv.reward_text = t, t.config.text
			t.config.text = "Enemy hands left: "
			if t.config.text_drawable then t.config.text_drawable:set(t.config.text) end
			local dyn = hb:get_UIE_by_ID("dollars_to_be_earned")
			if dyn and dyn.config.object then
				sv.dollars_obj, sv.dollars_string = dyn.config.object, dyn.config.object.config.string
				dyn.config.object.config.string = { { ref_table = hm, ref_value = "enemy_hands" } }
				dyn.config.object:update_text(true)
			end
			hb:recalculate()
		end)
	end

	-- ---- Lobby Info ---------------------------------------------------------------------------------------------------------------
	local function lobby_players()
		local c = F.cfg() or {}
		local players = mh().players(S.VIEW, S.MATCH, c.username, messages, messages.best_pvp_score(S.VIEW))
		-- each card's avatar joker is the one the server sent for that seat (MatchStart.yourJoker / oppJoker / SeatSummary.joker)
		local match = type(S.MATCH) == "table" and S.MATCH or {}
		if players[1] then players[1].joker = messages.avatar_joker(rawget(match, "your_joker")) end
		local target = messages.match_opponent(S.MATCH)
		if players[2] then players[2].joker = messages.avatar_joker(target and target.joker) end
		return players
	end
	M.lobby_players = lobby_players

	-- ---- the native hook point + the G.FUNCS --------------------------------------------------------------------------------------------
	function M.install() --@wrap
		-- the Score Preview setting (default on, lib/ui/config_tab.lua): BMP's "Enable Score Preview"
		if F.config_row then F.config_row({ key = "score_preview", label = "Score Preview", default = true }) end
		-- ease_ante in a match: the Ante box IS the lives box, so native's "+N" popup (common_events.lua:191-219, attention_text over
		-- G.hand_text_area.ante + two sounds) would draw over lives_popup's "-N". BMP lets nothing but ease_lives draw there (lovely/end_round.toml:145-157
		-- suppress_next_event, ui/game/round.lua:5-42), so the ante is written here WITHOUT the popup; outside a match native runs untouched.
		-- Like BMP's own body, this skips SMODS's modify_ante / ante_change contexts (upstream Steamodded src/overrides.lua:2696-2699) in a match.
		BB.round_add_on("ease_ante", function(_, mod)
			if not live() then return BB.PASS end
			G.E_MANAGER:add_event(Event({ trigger = "immediate", func = function()
				mod = mod or 0
				G.GAME.round_resets.ante = G.GAME.round_resets.ante + mod
				if rawget(_G, "check_and_set_high_score") then check_and_set_high_score("furthest_ante", G.GAME.round_resets.ante) end
				local ante_ui = G.hand_text_area and G.hand_text_area.ante
				if ante_ui and ante_ui.config and ante_ui.config.object then ante_ui.config.object:update() end
				if G.HUD then G.HUD:recalculate() end
				return true
			end }))
			return nil
		end)
		-- ease_round in a match: the Round cell IS the Timer (patch_hud), so native's "+1" popup (common_events.lua:224-250, attention_text
		-- covering G.hand_text_area.round.parent) would pop over the Timer at every blind start. BMP 0.5.5 answers the same call with the counter and
		-- the two sounds only (ui/game/round.lua:36-51); so does this. Out of a match native runs untouched.
		BB.round_add_on("ease_round", function(_, mod)
			if not live() then return BB.PASS end
			G.E_MANAGER:add_event(Event({ trigger = "immediate", func = function()
				G.GAME.round = G.GAME.round + (mod or 0)
				play_cues({ { "timpani", 0.8 }, { "generic1" } }) -- the two sounds vanilla plays, through the bootstrap's sound game call
				return true
			end }))
			return nil
		end)
		-- Run Info through our own waits (lib/ui/match_hud.lua run_info_press_opens): a left press on the HUD button while only our soft locks
		-- are held opens the native overlay (G.FUNCS.run_info, which keeps its own run-start gate). It reads the view's render, sends nothing.
		local run_info_was_down = false
		-- the seats redraw (lib/hooks/match_push.lua F.seats_redraw): pushes only mark the roster dirty, this frame hook redraws it once
		if F.on_check_messages then F.on_check_messages(F.seats_redraw)
			F.on_check_messages(function() if S.UI_MOD and S.UI_MOD.ensure_standings then S.UI_MOD.ensure_standings(S.VIEW) end end) -- a new run clears the stage: put the panel back
			F.on_check_messages(function()
			local down = false
			pcall(function() down = love.mouse.isDown(1) end)
			local pressed = down and not run_info_was_down
			run_info_was_down = down
			if not (pressed and G and G.HUD and G.CONTROLLER and G.CURSOR) then return end
			local btn = G.HUD:get_UIE_by_ID("run_info_button")
			local over = btn ~= nil and btn.collides_with_point ~= nil and btn:collides_with_point(G.CURSOR.T) and true or false
			if mh().run_info_press_opens({ locked = G.CONTROLLER.locked, locks = G.CONTROLLER.locks, paused = G.SETTINGS.paused,
				overlay = G.OVERLAY_MENU ~= nil, wipe = G.screenwipe ~= nil, pressed = pressed, over = over }) then
				G.FUNCS.run_info(btn)
			end
		end) end
		G.FUNCS.slatro_latency_label = function(e)
			if not mh().latency_label_alive(G.HUD ~= nil, hm.latency_text) then
				if e.UIBox then e.UIBox:remove() end
				lat_box = nil
			end
		end
		G.FUNCS.slatro_hud_tick = function() frames = frames + 1; refresh(); follow_popup() end
		-- the location row's hover, wired by the row's own config.func on its first frame (BMP G.FUNCS[hover_func_name]; messages_hover clears the func)
		G.FUNCS.slatro_loc_hover = function(e) mh().messages_hover(e, loc_ctl, build_loc_popup) end
		-- the TIMER row: colour state (BMP timer.lua), and the press only while the server would take it
		G.FUNCS.slatro_timer_box = function(e)
			if not e.slatro_hover_wired then -- messages_hover clears config.func (the self-clearing BMP idiom); this func keeps running, so put it back
				e.slatro_hover_wired = true
				mh().messages_hover(e, timer_ctl, build_timer_popup)
				e.config.func = "slatro_timer_box"
			end
			local box, text = mh().timer_colours(G.C, hm.timer_state)
			if e.config.colour ~= box then e.config.colour = box end
			local t = e.children and e.children[1]
			local obj = t and t.config and t.config.object
			if obj then
				local c = text
				if hm.timer_state == "run" and rawget(_G, "mix_colours") and G.TIMERS then
					c = mh().timer_run_colour(G.C, mix_colours, G.TIMERS.REAL, hm.timer_over)
				end
				obj.colours[1] = c
			end
			local btn = hm.timer_pressable and "slatro_pvp_timer" or nil
			if e.config.button ~= btn then e.config.button = btn end
		end
		-- the round-score box: the opponent's location between blinds, the round score in a blind
		G.FUNCS.slatro_chips_or_loc = function(e)
			-- the enemy's blind icon: in the row between blinds while the server names a blind we can draw (vanilla pos on blind_chips).
			-- BMP's MPAPI shape: the slot (gap + 0.4 icon) is ADDED to the value box when the icon turns on and REMOVED when it turns
			-- off, one layout pass per flip, built at its real size from the server's blind; the steady state only repoints the sprite.
			-- The icon is found in this node's own box, not G.HUD, which is nil or the old HUD while start_run builds the new one.
			--   CLASS: an icon slot sized or shown per frame instead of following the state (a 0-wide slot draws NaN = nothing).
			local okv, errv = pcall(place_icon, e)
			if okv then icon_err = nil
			elseif icon_err ~= tostring(errv) then icon_err = tostring(errv); log.warn("enemy blind icon sync failed: " .. icon_err) end
			if hm.show_loc then
				mh().rebind_value(e, hm, "loc_text", 0.35, G.C.WHITE)
			else
				-- back to the chips: vanilla's chip_UI_set sets the scale only when the text changed, so chips_text is cleared for the
				-- rebind (chip_UI_set re-sets it) and the node has the chips scale before its layout is recalculated
				mh().rebind_value(e, G.GAME, "chips_text", nil, nil, function(n)
					G.GAME.chips_text = nil
					if G.FUNCS.chip_UI_set then G.FUNCS.chip_UI_set(n) end
				end)
				if G.FUNCS.chip_UI_set then G.FUNCS.chip_UI_set(e) end
			end
		end
		-- the Calculate Score block: hidden when the server turned the preview off; the shown score drops with the selection
		-- the preview request of the hand selected now; its reply is held by the state machine until the display delay ends
		-- press = the player clicked Calculate Score (the server counts it against the ruleset's presses per game); a pending press
		-- that follows the selection asks again uncounted
		local function calc_ask(st, key, sel, press)
			local lib = mh()
			if type(F.request) ~= "function" then lib.calc_fail(st, key); return end
			F.request("preview", ',"cards":[' .. sel .. ']' .. (press and ',"press":true' or ''), function(line)
				local d = line and F.decode(line)
				if type(d) == "table" and d.type == "preview" then lib.calc_reply(st, key, messages.score(d.score), messages.score(d.scoreMin), messages.score(d.scoreMax)) else lib.calc_fail(st, key) end
			end)
		end
		G.FUNCS.slatro_calc_block = function(e)
			if not live() then pcall(refresh, true) end -- a solo run has no HUD tick: the model (phase, flag) refreshes here
			local st, lib = calc_state(), mh()
			local sel = selection_key()
			local key = lib.calc_key(sel, S.VIEW, F.hand_server_order())
			if lib.calc_step(st, key, now_real()) == "ask" then calc_ask(st, key, sel) end -- a pending press follows the selection (BMP)
			local nf = rawget(_G, "number_format")
			hm.calc_text, hm.calc_text_max = lib.calc_text(st, nf), lib.calc_text_max(st, nf)
			local vis = lib.calc_visible(hm.preview_enabled, F.config_flag("score_preview") or false, hm.show_calc, st.key ~= nil)
			if e.states.visible ~= vis then e.states.visible = vis end
			local by_id = e.UIBox and e.UIBox.get_UIE_by_ID and function(id) return e.UIBox:get_UIE_by_ID(id) end
			local t, tmax = by_id and by_id("slatro_calc_line"), by_id and by_id("slatro_calc_line_max")
			-- gold = this hand clears the target: the server's preview ends + the server's round score against the server's requirement,
			-- or in a PvP blind against the opponent's shown score (BMP is_enough_to_win: there the blind's chips ARE the enemy score);
			-- a hidden opponent score ("???") has no target, so no gold
			local v = S.VIEW or {}
			local opp = v.inPvpBlind and S.UI_MOD and S.UI_MOD.opp_score_value(S.MATCH, v) or nil
			local req = lib.calc_target(v.inPvpBlind == true, messages.requirement_of(v), opp)
			local left, right = lib.calc_colours(st, req, messages.score(v.roundScore))
			local gold, light = G.C.MONEY, G.C.UI.TEXT_LIGHT
			local env = { gold = gold, light = light, pulse_blocked = G.TAROT_INTERRUPT_PULSE, juice = G.FUNCS.text_super_juice }
			local wl, wr = lib.calc_maxw(st)
			lib.calc_redraw(t, hm.calc_text, left, vis, env, wl) -- the memory of what was drawn lives on the drawn object (obj.slatro_drawn)
			lib.calc_redraw(tmax, hm.calc_text_max, right, vis, env, wr)
		end
		-- BMP's press: " CALCULATING " now, the server's number after the display delay; the request goes out at the press
		-- the Standings panel's HIDE / SHOW button (lib/ui/standings.lua names it); the panel itself is drawn by lib/ui_comp_match_hud.lua
		G.FUNCS.slatro_standings_toggle = function()
			if S.UI_MOD and S.UI_MOD.toggle_standings then S.UI_MOD.toggle_standings() end
		end
		-- the dev autopilot's screens of the Standings panel on canned pushes (menushots only; a normal launch defines none of these)
		if os.getenv("SRVLATRO_AUTOPILOT") == "menushots" then
			for kind, demo in pairs({ standings8 = { "standings8", false }, standings8_collapsed = { "standings8", true }, standings16 = { "standings16", false },
				royale_header = { "royale_header", false }, standings_rest = { "standings_rest", false } }) do
				G.FUNCS["slatro_demo_" .. kind] = function()
					if S.UI_MOD and S.UI_MOD.show_standings_demo then S.UI_MOD.show_standings_demo(demo[1], demo[2]) end
				end
			end
		end
		G.FUNCS.slatro_calc_score = function()
			if type(F.request) ~= "function" or not (S.CONN and S.ONLINE) then return end
			if hm.preview_enabled == false then return end -- the server says this game's presses are used up
			local lib, st = mh(), calc_state()
			local sel = selection_key()
			local key = lib.calc_key(sel, S.VIEW, F.hand_server_order())
			local delay = lib.calc_delay(S.MATCH ~= nil, lib.calc_timed(hud_data()), S.VIEW ~= nil and S.VIEW.inPvpBlind == true)
			if not lib.calc_press(st, key, now_real(), delay) then return end
			calc_ask(st, key, sel, true)
		end
		G.FUNCS.slatro_lobby_info = function()
			if S.UI_MOD and S.UI_MOD.show_lobby_info then S.UI_MOD.show_lobby_info(lobby_players()) end
		end
		if type(rawget(_G, "create_UIBox_HUD")) == "function" then
			local _hud = create_UIBox_HUD
			function create_UIBox_HUD(...)
				local def = _hud(...)
				if live() then pcall(patch_hud, def) end
				pcall(add_calc, def)
				return def
			end
		end
	end

	M.hm = hm
	M.patch_hud = patch_hud
	M.refresh = refresh
	return M
end
