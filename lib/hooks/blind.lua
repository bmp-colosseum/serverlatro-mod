-- The blind screen's behaviour: pressing Select, the PvP ready handshake, boss reroll, boss switch-off, and showing the server's blinds.
-- Part of the run family of files (see lib/hooks/run.lua). Set up once at frame 200 by the bootstrap.
--
-- Technical notes:
-- Split out of lib/hooks/run.lua, moved as-is. Covers the Select press and its guards, relinking after a relaunch, the PvP blind's
-- ready handshake (target and card), the blind-select values copied from the server (write_server_blind_select, update_blind_select,
-- get_blind_amount, get_new_boss), the boss reroll, and the places where the boss is turned off or only drawn (press_play, the disable,
-- the hand rule). The fallback that opens a run from a Select press belongs to lib/hooks/run.lua (F.run_start_*).
-- Written as a function that receives (S, F, ctx) and returns its table; see lib/transport.lua.

return function(S, F, ctx) --@wrap
local log, ServerDriven, Link, messages = ctx.log, ctx.ServerDriven, ctx.Link, ctx.messages --@wrap
local M = {} --@wrap
local BlindCore = ctx.load_lib("lib/render/blind_core.lua") --@wrap
-- the tag / blind presentation classes: lib/present.lua, never typed here
local Common = ctx.load_lib("lib/run_common.lua").new(F, messages) -- the helpers the run-family modules share
local at_state, waiting, verdict, STALE, BUSY = Common.at_state, Common.waiting, Common.verdict, Common.STALE, Common.BUSY
-- shared with the parts in lib/hooks/blind/: the state the blind screen keeps (module-private, reset on leave) and the shared helpers
local W = { relink_pending = false, relink_blocked = nil, pvp_wait = nil, blind_boss_status = nil, start_counts = nil }

-- ---- relink after a relaunch (crash-reconnect M1a) --------------------------------------------------------------------
-- The server still holds a run that is under way; the relaunched native game knows nothing of it. After the take in
-- start_run the decision is Full screen fix.relink(S.VIEW) -- the server view alone; native is only asked which screen is up.
--   relink_pending  the server is inside a blind: enter it straight from the view once native is at its select state (no screen built)
--   relink_blocked  the player-facing line for a phase this build cannot resume (Select / Skip refuse with it)
-- Module-private, reset on leave and by the next take in.
local FixScreenAll = ctx.FixScreenAll --@wrap
-- C8: the PvP blind's ready handshake. pvp_wait = { e = the Select button's element } is only the render handle of OUR accepted
-- selectBlind for relink_enter; it decides nothing (F.pvp_entry_take decides from the two server views). Module-private.

-- Fill from server: the select screen shows the server's blind on deck and each blind's state (Defeated / Skipped / Select /
-- Upcoming). Written before native builds the screen; idempotent.
local function relink_show_blind_on_deck(animation_steps)
	local gg = G and G.GAME
	if not (gg and animation_steps and animation_steps.on_deck and animation_steps.states) then return end
	gg.round_resets = gg.round_resets or {}
	local st = {}
	for k, v in pairs(animation_steps.states) do st[k] = v end
	gg.blind_on_deck = animation_steps.on_deck
	gg.round_resets.blind_states = st
	ServerDriven.hit("blind.relink_deck")
end

function F.relink_begin(view)
	W.relink_pending, W.relink_blocked = false, nil
	local scenes = F.render_scene or {}
	local animation_steps = FixScreenAll and FixScreenAll.relink(view, scenes)
	if not animation_steps then return animation_steps end
	-- whichever kind answers (select / blind / a scene), the view's ante is written before any screen is built
	F.write_server_run_ante(view)
	-- ONE dispatch point: a kind with a registered reconnect scene is answered by that scene, decided from the
	-- view alone. The select / blind kinds are run.lua's own (below); anything else with no scene is blocked.
	local scene = (animation_steps.kind ~= "block" and animation_steps.kind ~= "select" and animation_steps.kind ~= "blind") and scenes[animation_steps.kind] or nil
	if scene then
		F.logln("[RELINK] scene " .. animation_steps.kind)
		local ok, err = pcall(scene, view, animation_steps)
		if not ok then
			W.relink_blocked = "NOT SYNCED WITH THE SERVER YET"
			F.logln("[RELINK] scene " .. animation_steps.kind .. " failed: " .. tostring(err))
			pcall(F.popup, W.relink_blocked, G and G.C and G.C.RED or nil)
		elseif err == "block" then
			-- the scene has no screen for this view and said so itself: Select / Skip still refuse (never native play)
			W.relink_blocked = animation_steps.say or "NOT SYNCED WITH THE SERVER YET"
			F.logln("[RELINK] scene " .. animation_steps.kind .. " blocked: " .. tostring(animation_steps.reason))
		elseif err == false and animation_steps.kind == "shop" then
			W.relink_blocked = "NOT SYNCED WITH THE SERVER YET"
			F.logln("[RELINK] scene " .. animation_steps.kind .. " could not run")
			pcall(F.popup, W.relink_blocked, G and G.C and G.C.RED or nil)
		end
		-- the game's screens follow the run only when the scene was built: a scene that threw, blocked or could not run leaves it unlinked
		-- (Next Round from a shop that was never drawn must not send `proceed`; the probe in M.install reads this)
		S.NATIVE_LINKED = ok and err ~= "block" and err ~= false
		return animation_steps
	end
	if animation_steps.kind ~= "select" and animation_steps.kind ~= "blind" then
		-- the unscened block (and a scene kind whose module is not loaded): Select / Skip refuse, never native play
		W.relink_blocked = animation_steps.say
		F.logln("[RELINK] blocked: " .. tostring(animation_steps.reason))
		pcall(F.popup, animation_steps.say, G and G.C and G.C.RED or nil)
		return animation_steps
	end
	relink_show_blind_on_deck(animation_steps)
	W.relink_pending = (animation_steps.kind == "blind")
	F.logln("[RELINK] server phase " .. tostring(animation_steps.phase) .. " -> " .. (W.relink_pending and "entering the blind directly" or "select screen") ..
		" (blind on deck " .. tostring(animation_steps.on_deck) .. ")")
	return animation_steps
end

-- The guards read the VIEW only (never native). Exactly `true` vouches; an older server with no verdict never takes the optimistic path.
function M.select_guard(view) return verdict(view, "canSelectBlind") == true end

-- PURE. Does the Select press show vanilla's press-frame leave (the prompt pops out, the panel slides away, button_callbacks.lua:2513)
-- before the reply? It decides nothing the server owns, so only the PvP Nemesis blind opts out (its accepted reply can be "wait for the
-- opponent", with the select screen staying up). Decided from the VIEW alone: the blind on deck is the Boss row and that row is the PvP one.
--   CLASS: native state (the pressed element's ref_table.boss) answered a semantic question the server's rows answer.
function M.select_prelude(view)
	if not M.select_guard(view) then return false end
	local nb = FixScreenAll and FixScreenAll.native_blinds(view)
	local boss = type(view.blindSelect) == "table" and view.blindSelect.boss or nil
	if nb and nb.on_deck == "Boss" and type(boss) == "table" and boss.pvp then return false end
	return true
end

-- The Select press of a held server select (select_guard true): vanilla's OWN G.FUNCS.select_blind, run in the press frame. It queues, in
-- order: the prompt's pop_out (immediate), a `before 0.2` slide, ease_round + the blind bookkeeping + removing the select screen (E1),
-- new_round() (E2: delay 0.4, then E3 = the setting_blind walk and the deal). Nothing in E1/E2 is a hidden fact; E3 is held by lovely
-- run.new_round_wait on the one press helper (lib/calc.lua press_open / press_hold) until the reply lands. Returns the press record the
-- refusal unwinds from: what the press snapshot, and the events native queued.
local PROMPT_TEXTS = { "prompt_dynatext1", "prompt_dynatext2" }
-- PURE. The blind a guarded press faces, from the VIEW before the press: the boss the server announced when the boss is on deck (vanilla's
-- E1 writes round_resets.blind = e.config.ref_table when it RUNS, after the press, so the server's boss must already be in the ref then).
-- nil = native's own blind (Small / Big, or no verdict). The PvP Nemesis never reaches a guarded press (select_prelude).
function M.press_facing_key(view)
	local nb = FixScreenAll and type(view) == "table" and FixScreenAll.native_blinds(view)
	local boss = nb and nb.on_deck == "Boss" and type(view.blindSelect) == "table" and view.blindSelect.boss or nil
	return type(boss) == "table" and boss.bossKey or nil
end

function M.select_press(native_run, e)
	local gg = G and G.GAME
	local rr = gg and gg.round_resets
	local box, panel = G and G.blind_prompt_box, G and G.blind_select
	local p = { e = e, box = box, panel = panel, events = {}, texts = {},
		facing = gg and gg.facing_blind, round = gg and gg.round, blind = rr and rr.blind, blind_tag = rr and rr.blind_tag,
		on_deck = gg and gg.blind_on_deck }
	if rr and rr.blind_states and p.on_deck then p.state = rr.blind_states[p.on_deck] end
	if box and panel and box.alignment and panel.alignment then
		p.box_y, p.panel_y, p.panel_x = box.alignment.offset.y, panel.alignment.offset.y, panel.alignment.offset.x
		for _, id in ipairs(PROMPT_TEXTS) do
			local ok, obj = pcall(function() return box:get_UIE_by_ID(id).config.object end)
			if ok and obj then p.texts[#p.texts + 1] = obj end
		end
	end
	local facing = M.press_facing_key(S.VIEW)
	if facing and G.P_BLINDS and G.P_BLINDS[facing] and e and e.config then
		p.ref, e.config.ref_table = e.config.ref_table, G.P_BLINDS[facing]
		F.logln("boss blind -> facing server boss " .. facing)
	end
	local jc = F.joker_calc
	if jc then jc.press_open("select_blind") end
	local q = G and G.E_MANAGER and G.E_MANAGER.queues and G.E_MANAGER.queues.base
	local n0 = q and #q or 0
	local ok, err = pcall(native_run, e)
	if not ok then log.warn("[SELECT] native select_blind threw at the press: " .. tostring(err)) end
	if q then for i = n0 + 1, #q do p.events[#p.events + 1] = q[i] end end
	return p
end

-- A refused / lost / moved-on select: everything the press started goes back. The held event is cancelled (it does nothing), native's
-- events that have not run are made no-ops, and the round bookkeeping E1 wrote is restored. The screen: E1 not run = the panel and prompt
-- are still there (offsets and texts back); E1 run = the screen was removed, so it is rebuilt by native's own update_blind_select
-- (STATE_COMPLETE = false), from the blinds the bookkeeping now shows. Idempotent; nil = the press started nothing.
function M.select_unwind(p)
	if not p or p.unwound then return end
	p.unwound = true
	-- the LAST event native queued at the press is the one that calls new_round (E2), which queues the held event (E3): E3 exists iff E2 ran.
	-- E2 not run -> it is switched off below and no E3 will ever be queued, so the press's record dies here; E2 run -> E3 is live and takes the cancel.
	local last = p.events[#p.events]
	local held_event_exists = type(last) == "table" and last.complete == true
	local jc = F.joker_calc
	if jc then jc.press_refused("select_blind", held_event_exists) end
	local e1_ran = (G and G.blind_select) ~= p.panel
	for _, ev in ipairs(p.events) do
		if type(ev) == "table" and not ev.complete then ev.func = function() return true end end
	end
	local gg = G and G.GAME
	if gg then gg.facing_blind = p.facing end
	if p.ref and p.e and p.e.config then p.e.config.ref_table = p.ref end
	if e1_ran then
		local rr = gg and gg.round_resets
		if gg then gg.round = p.round end
		if rr then
			rr.blind, rr.blind_tag = p.blind, p.blind_tag
			if rr.blind_states and p.on_deck then rr.blind_states[p.on_deck] = p.state end
		end
		if G then G.STATE_COMPLETE = false end
		return
	end
	if p.box and p.panel and p.box.alignment and p.panel.alignment and p.box_y ~= nil then
		p.box.alignment.offset.y = p.box_y
		p.panel.alignment.offset.y = p.panel_y
		p.panel.alignment.offset.x = p.panel_x
		for _, obj in ipairs(p.texts) do pcall(obj.pop_in, obj, 0.2) end
	end
end

-- PURE. Blind:press_play returns true for a boss that acts at the press (blind.lua:526/:529 and :540/:544/:546) and the caller then juices
-- the blind and plays tarot2 twice (state_events.lua:489-497). The server says so on the view's boss status (bossStatus.pressFires: the
-- boss has a rule at the press and is not disabled); nothing here knows which boss it is.
function M.boss_press_play_fires(status)
	return type(status) == "table" and status.pressFires == true
end

-- PURE. What the native blind must do to show the server's boss-disabled flag (Chicot at blind start, Luchador sold):
-- "disable" | "enable" | nil. `server_disabled` is bossStatus.disabled (nil when the view carries no boss: touch nothing);
-- `native_disabled` is Blind.disabled, READ only to find out whether a fix the screen after the reply is needed (never to decide what the boss is).
function M.boss_disable_animation_steps(server_disabled, native_disabled)
	if server_disabled == nil then return nil end
	if server_disabled == true and native_disabled ~= true then return "disable" end
	if server_disabled == false and native_disabled == true then return "enable" end
	return nil
end

-- The server's boss status for the blind in progress, latched at Select: a play reply can already be a beaten blind (no boss on it).
-- The round base of the blind being entered (messages.blind_start_counts of the select's reply), latched at take in and fed once, at the
-- run.new_round_wait gate: the line before native's new_round assigns the counters from it (source blind.counts).

-- THE BOSS HAND RULE (full-state L6b). The Eye and The Mouth remember the hands played this blind: native keeps that
-- memory in Blind.hands[<display name>] = true (The Eye, blind.lua:157-171, read at :535-541) and Blind.only_hand =
-- <display name> (The Mouth, :173-174, read at :542-547 and in the debuff text, :272). Native fills them from ITS OWN
-- plays (Blind:debuff_hand, state_events.lua:614), so after a reconnect, a fix the screen after the reply or a play the server resolved alone
-- they drift from the server's, and the boss text / "not allowed" preview lies. VIEW.bossStatus.handRule is the server's
-- memory already resolved into refusals: the hand types it refuses (NO_REPEAT: the ones already played) or the single
-- one it allows (SAME_AS_FIRST). Render-only: the display name of each hand type comes from VIEW.handLevelRows
-- ({hand, display}), the server decides every refusal and native decides nothing from these tables. A disabled boss
-- (Luchador, Chicot) refuses nothing. No handRule (any other boss) leaves the blind alone: native derives everything
-- else about those bosses from the blind's own data and that already matches the server's boss key.
-- BOSS DISABLED (Chicot at blind start, Luchador sold). Native never disables the boss by itself here (the mod's jokers
-- have no native calculate, so Card:calculate_joker's Chicot branch and Luchador's sell branch never run): the server's
-- bossStatus.disabled is the only truth. Render Blind:disable's VISUALS (blind.lua:356-415) and nothing numeric: the
-- counters, hand size and requirement are the server's already (counter sync / hand.size / round.decision fills from server), and the
-- hand's facing and debuff flags ride the server rows (hand.lua restamp), so only the flag, the stale wheel marks, the
-- playing cards' debuff verdict (now disabled -> clear), the blind text and the wiggle remain. "enable" is the mirror for a
-- blind that native holds disabled while the server does not (a stale flag): flag off, verdict re-run, text rebuilt.
local function render_boss_disabled(view, silent, effect_animation)
	local status = view and view.bossStatus
	local blind = G and G.GAME and G.GAME.blind
	if not (S.ONLINE and status and blind) then return end
	-- Only inside a live blind: with Chicot held the server's flag stays true outside it, while Blind:defeat's
	-- set_blind(nil, nil, true) (blind.lua:336) resets native's, so the render would steps on cash-out, shop and select.
	if view.phase ~= "BLIND_ACTIVE" then return end
	local animation_steps = M.boss_disable_animation_steps(status.disabled == true, blind.disabled == true)
	if not animation_steps then return end
	-- The WHOLE disable (flag, text, verdict, wiggle) belongs to the entry that carries it: a setting_blind DISABLED the generic calculate owns is
	-- played by that walk at vanilla's queue position (lib/calc.lua, F.boss_disable_effect_animation), and a Chicot arriving mid-boss (card.lua :783-786) by the
	-- player's arrival walk (calc.arrive). Until that beat the blind stands as Blind:set_blind built it (blind.lua:88 disabled = false, the boss text
	-- on the HUD panel at its full height), exactly as vanilla's does until Chicot's Blind:disable; a view render that merely carries the flag
	-- (the set_blind fill from server, apply_view) leaves it alone. `effect animation` = the caller IS that entry.
	--   CLASS: a consequence of a joker's trigger rendered from the view's flag at the blind fill from server instead of at the trigger's own entry.
	local jc = F.joker_calc
	local walked = jc and ((jc.pending and jc.pending("setting_blind", "DISABLED")) or (jc.arrival_pending and jc.arrival_pending()))
	if animation_steps == "disable" and walked and not effect_animation then return end
	blind.disabled = (animation_steps == "disable")
	-- the debuff flags ride the server rows (hand.lua restamp): "disable" clears the stale wheel marks and the verdict,
	-- "enable" only clears the flag; native's own verdict is never re-run to decide what a card shows
	for _, c in ipairs(G.playing_cards or {}) do
		if animation_steps == "disable" then
			if c.ability then c.ability.wheel_flipped = nil end
			if blind.debuff_card then blind:debuff_card(c) end
		end
	end
	if blind.set_text then blind:set_text() end
	-- a walk's effect animation wiggles itself (F.boss_disable_effect_animation passes "walk": its event can run after the walk closed); the timpani is never this render's
	if animation_steps == "disable" and not walked and effect_animation ~= "walk" then
		if blind.wiggle then blind:wiggle() end -- a joker's own disable (Luchador) is vanilla's wiggle alone
	end
	ServerDriven.hit("boss.disabled")
end

-- The disable's visual effect animation, called from the walk's nested event (vanilla's Chicot branch calls Blind:disable there): state first, then the wiggle.
function F.boss_disable_effect_animation()
	local blind = G and G.GAME and G.GAME.blind
	if not (S.ONLINE and blind) then return end
	render_boss_disabled(S.VIEW, true, "walk")
	if blind.wiggle then blind:wiggle() end
end

function F.render_boss_hand_rule(view, silent, effect_animation)
	pcall(function() render_boss_disabled(view or S.VIEW, silent, effect_animation) end)
	pcall(function()
		view = view or S.VIEW
		local status = view and view.bossStatus
		local rule = status and status.handRule
		local blind = G and G.GAME and G.GAME.blind
		if not (S.ONLINE and rule and blind and type(view.handLevelRows) == "table") then return end
		-- Held while a play is in flight: an unsequenced update push can land between the Play reply and native
		-- evaluate_play, and a rule that already lists the hand just played would debuff its count-up. The post-play
		-- apply_view (queued after native evaluates) renders it.
		if S.PENDING_PLAY ~= nil then return end
		local display = {}
		for _, row in ipairs(view.handLevelRows) do display[row.hand] = row.display end
		if rule.rule == "NO_REPEAT" then
			local refused = {}
			if not status.disabled then
				for _, t in ipairs(rule.refusedHandTypes or {}) do refused[display[t] or t] = true end
			end
			blind.hands = blind.hands or {}
			for _, name in pairs(display) do
				local want = refused[name] == true
				if blind.hands[name] ~= want then blind.hands[name] = want end
			end
		elseif rule.rule == "SAME_AS_FIRST" then
			local first = (not status.disabled) and (rule.allowedHandTypes or {})[1] or nil
			local want = first and (display[first] or first) or false
			if blind.only_hand ~= want then blind.only_hand = want end
		end
	end)
end

-- Fill from server native the SERVER's blind-select data (drive-it "correct input"): both skip tags, the boss row and
-- the ante, written into the exact tables native's build-once select screen reads (blind_tags.Small/Big at
-- UI_definitions.lua:1463, blind_choices.Boss at :1495, ante ref-bound in the HUD). Native then constructs
-- its own UI from the server's values -- nothing to fix the screen after. Idempotent; every write gated on the
-- content actually existing natively (P_TAGS/P_BLINDS), so unknown keys degrade to native's own roll.
-- Fill from server native the SERVER's blind-size factor: starting_params.ante_scaling is what blind.lua:107 multiplies in
-- (baseAmount x blind mult x ante_scaling), so writing facts.blindScaling there makes every native blind number
-- (select screen, chip goal) equal the server's requirement, including Plasma's x2 and a deck that grows it
-- (Echo +0.2 per boss). The server value is the only input; an older server without the field leaves native alone.
function F.write_server_blind_scaling(view)
	pcall(function()
		view = view or S.VIEW
		if not ((S.ONLINE or S.RUN_LIVE) and view) then return end
		local v = view.facts and view.facts.blindScaling
		if type(v) ~= "number" then return end
		local sp = G and G.GAME and G.GAME.starting_params
		if not sp then return end
		sp.ante_scaling = v
		ServerDriven.hit("blind.scaling")
	end)
end

function F.write_server_blind_select(view)
	F.write_server_reworks(view) -- the ranked joker rarity/cost/text ride the same per-view + per-tick fill from server
	F.write_server_blind_scaling(view) -- before native computes any blind amount from this view
	pcall(function()
		view = view or S.VIEW
		-- Gate on RUN_LIVE, not ONLINE: the server run exists from start_run, so the FIRST select
		-- screen (before any blind is dealt/online) must already show the server's tags/boss.
		if not ((S.ONLINE or S.RUN_LIVE) and view and G and G.GAME and G.GAME.round_resets) then return end
		local rr = G.GAME.round_resets
		-- The ante is fed only at BLIND_SELECT (the view's phase): native's end_round ease_ante(1) (state_events.lua:248) is a DELTA onto
		-- whatever round_resets.ante holds, and the server advances the ante the moment a Boss is beaten, so a fill from server from any earlier
		-- phase lands one ahead (and reads win_ante one early, state_events.lua:111). The round-end renderer writes view.ante itself.
		if view.ante and view.phase == "BLIND_SELECT" then rr.ante = view.ante; rr.blind_ante = view.ante end
		local bs = view.blindSelect
		if not bs then return end
		ServerDriven.hit("blind.select")
		-- The skip tags and the boss row are NOT written here: their one writer is lib/render/blind_select.lua write_resets (once per
		-- taken in view, only while the view is at BLIND_SELECT). A second per-tick writer fed them from any phase's view.
	end)
end

-- L6c fill from server actions.blind: the blind-select screen follows the server. Select <- actions.canSelectBlind, Skip Blind <-
-- actions.canSkipBlind, Reroll Boss <- actions.canRerollBoss. Select and Skip have no can_* callback
-- (UI_definitions.lua:1559 `button = 'select_blind'`, :1476 `button = 'skip_blind'`), so apply_view writes those
-- elements once (button_follow: grey = `colour = BACKGROUND_INACTIVE; button = nil`, the idiom of
-- button_callbacks.lua:2051-2056); Reroll Boss is func-driven (`reroll_boss_button`, button_callbacks.lua:2784-2798)
-- and is wrapped. bossRerollCost / bossRerollsLeft are the server's numbers behind canRerollBoss: the widget only
-- needs the verdict, and the action hook still sends the reroll for the server to price.
function F.render_actions_blind(view)
	local a = messages.actions_of(view)
	local opts = G and G.blind_select_opts
	if not (a and type(opts) == "table") then return end
	for _, box in pairs(opts) do
		for _, e in ipairs(F.find_buttons(box, "select_blind")) do F.button_follow(e, a.canSelectBlind) end
		for _, e in ipairs(F.find_buttons(box, "skip_blind")) do F.button_follow(e, a.canSkipBlind) end
	end
	ServerDriven.hit("actions.blind")
end

-- The line a relaunch into a phase this build cannot resume refuses with (nil = not blocked); the Skip press (lib/hooks/tags.lua) asks.
function F.relink_block_line() return W.relink_blocked end
-- True from the relink animation steps (Full screen fix.relink(view).kind == "blind") until the entry runs; a flag the view has outgrown drops itself.
local function relink_entry_wanted()
	if W.relink_pending ~= true then return false end
	local animation_steps = FixScreenAll and FixScreenAll.relink(S.VIEW)
	if animation_steps and animation_steps.kind == "blind" then return true end
	W.relink_pending = false -- the view left the blind before the entry fired: the flag is stale
	return false
end

ctx.on_leave(function() --@wrap
	W.blind_boss_status = nil
	W.start_counts = nil
	W.relink_pending, W.relink_blocked = false, nil
	W.pvp_wait = nil
end) --@wrap

-- a gated source is installed only when the lovely patch it rides on matched (the BBR_LOVELY marker set at chunk load); same
-- helper as shop.lua's. Returns the ServerDriven install closure: it raises (the report shows [INSTALL FAILED]) when the marker is missing.
local LovelyCheck = ctx.load_lib("lib/lovely_check.lua")
local needs_patch = LovelyCheck.needs_patch

-- the deferred patch-miss check of a marker that sits inside a function body (a RUNTIME_ID): said once, after the call has run
-- (the same shape as packs_support.lua check_markers / shop_support.lua)
local function check_body_marker(id)
	local msg = LovelyCheck.message(LovelyCheck.runtime_missing(rawget(_G, "BBR_LOVELY"), { [id] = true }, F.lovely_rt_done))
	F.lovely_rt_done[id] = true
	if msg then F.logln(msg); F.popup(msg, G.C.RED, 12) end
end

W.ServerDriven, W.log, W.messages, W.Link, W.BlindCore, W.FixScreenAll = ServerDriven, log, messages, Link, BlindCore, FixScreenAll
W.at_state, W.waiting, W.STALE, W.BUSY = at_state, waiting, STALE, BUSY
W.needs_patch, W.check_body_marker, W.relink_entry_wanted = needs_patch, check_body_marker, relink_entry_wanted
ctx.load_lib("lib/hooks/blind/pvp_card.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/hooks/blind/select.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/hooks/blind/boss.lua")(S, F, ctx, M, W)

function M.install() --@wrap
	-- The base amount this module last served for each ante (blind.amount, 6d below): a miss for the CURRENT ante answers it. Declared here so a
	-- run that opens fresh (fresh_run) forgets the old run's numbers as well as a leave does.
	W.base_served = {}
	-- relink: Full screen fix.decide refuses to leave / skip a SHOP the native game is not linked to (S.NATIVE_LINKED false), whoever asks.
	-- S.ONLINE ("the server owns this run") is true from the run's open, so it cannot answer this.
	if FixScreenAll then FixScreenAll.online_probe = function() return S.NATIVE_LINKED == true end end
	ServerDriven.register("blind.relink_deck", { kind = "write_server_value", target = "G.GAME.blind_on_deck; round_resets.blind_states",
		desc = "after a relaunch the select screen shows the server's blind on deck and each blind's state (view.blindSelect rows)" })
	ServerDriven.register("blind.relink_enter", { kind = "prime", target = "G.GAME blind bookkeeping + new_round (direct entry); G.FUNCS.select_blind (PvP entry)",
		desc = "after a relaunch mid-blind the server's blind is entered straight from the view (no select screen), online first" })
	ServerDriven.register("blind.scaling", { kind = "write_server_value", target = "G.GAME.starting_params.ante_scaling",
		desc = "native blind-size factor = the server's facts.blindScaling (deck size mult x run factor), no deck-key branching" })
	ServerDriven.register("actions.blind", { kind = "write_server_value", target = "FUNCS.reroll_boss_button; select_blind / skip_blind elements",
		desc = "Select / Skip Blind / Reroll Boss grey from the server's canSelectBlind/canSkipBlind/canRerollBoss",
		install = needs_patch("run.reroll_boss_button") })
	-- the gate sits in lovely/run.toml (online only, as the old wrap's decision was); native first, then the grey
	BB.round_add_on("reroll_boss_button", function(native_run, e)
		native_run(e)
		local a = F.actions_now()
		if a and a.canRerollBoss == false then F.button_grey(e); ServerDriven.hit("actions.blind") end
		return nil
	end)

	W.install_pvp_card()
	W.install_select()
	W.install_boss()
end --@wrap

M.test_exports = { --@wrap
	relink_state = function() return { pending = W.relink_pending, blocked = W.relink_blocked } end,
	write_server_blind_select = F.write_server_blind_select,
	relink_begin = F.relink_begin,
} --@wrap

return M --@wrap
end --@wrap
