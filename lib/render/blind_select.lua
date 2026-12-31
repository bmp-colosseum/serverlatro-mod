-- Draws the blind-select screen (Small, Big, Boss, tags) from the server's data.
-- The decisions are lib/render/blind_core.lua; this file writes the result into Balatro's own tables.
--
-- Technical notes:
-- Reads the server's BlindSelectView and writes the result into Balatro's own tables. The decisions are lib/render/blind_core.lua's (pure).
-- Native G.* is only a place to draw into, never a source of decisions. The on-deck blind, the panel states, the Orbital hand and the tag
-- row are the server's (BlindSelectView / heldTags), never what the game's reset_blinds / blind_on_deck / orbital roll decided. The blind's
-- chip goal, a panel's score and the Orbital hands are asked of this module's handlers by lovely patches before the native lines run
-- (BB.blind_target / BB.panel_target / BB.orbital_panel / BB.orbital_tag_hand, in M.install).
-- Owned while Screen areas.screen_area(site, S.VIEW, S.ONLINE) == "blind_select" (view.phase BLIND_SELECT, online).
-- M.take_update(view) (called by apply_server_writes in lib/sync.lua) writes the round_resets values from the server
-- (select_screen). The held-tag row belongs to lib/render/tags.lua (every phase); the money on this screen is the player's
-- (lib/player.lua) and is never written here. No F.* function is defined; the module is F.render.blind_select.
-- The select / skip / reroll actions, the full screen repair and the PvP ready card stay in lib/hooks/run.lua (its add-ons sit inside this
-- one and keep their order). This module's add-ons only write the animation steps and answer BB.PASS.
-- The file body is a chunk that F.load_render_modules calls with (S, F, ctx); it returns the module table (M.install registers).

local S, F, ctx = ...
local log = ctx.log
local Core = ctx.load_lib("lib/render/blind_core.lua")
local ScreenAreas = ctx.load_lib("lib/render/screen_areas.lua")

local M = { core = Core, stats = { takes_update = 0, resets = 0, coalesced = 0 } }

local needs_patch = ctx.load_lib("lib/lovely_check.lua").needs_patch

local taken = { taken = false } -- Core.take state: the one log line + the one apply_server_writes per take of the screen
local written = nil             -- the { view, game } the animation steps was last written for: ONE write per taken in view (never per frame), so
                               -- native's own predicted skip (L5, run.lua) is not overwritten from the pre-skip view while the reply is out

-- Is the blind-select screen this module's for `view`? One answer, server-vs-server (the view's phase + the online flag).
-- THE predicate for "a competitive server run is live": online, or opened but not online yet (the first Select goes online). The select
-- screen is the renderer's under it from the moment the view arrives, so the first select and every later one are taken at the same time.
--   CLASS: the first select started in another state (ownership began at the press, when the run goes online) than every later one.
local function owned(view, site)
	return ScreenAreas.screen_area(site or "update_blind_select", view, S.ONLINE) == "blind_select"
end
M.owned = owned

-- ---- the round_resets fill from server (claim row `blind_select`) -------------------------------------------------------------------
-- The two skip tags and the boss the server offers for the coming ante: the tables native's select screen AND its run-info "Blinds" tab read.
-- A key the game has no center for (or a boss row with no key) is not written, and it is NOT silent: the screen would then be built from
-- nothing (a competitive run has no native boss to fall back on, lovely/run.toml run.start_boss), so the miss is counted and logged.
local function offer_missed(what, key)
	M.stats.offer_misses = (M.stats.offer_misses or 0) + 1
	log.warn("DIVERGENCE blind offers: the server's " .. what .. " " .. tostring(key) .. " is not a registered center; not written")
end
local function write_offers(rr, res)
	rr.blind_tags = rr.blind_tags or {}
	for kind, key in pairs(res.blind_tags) do
		if G.P_TAGS and G.P_TAGS[key] then rr.blind_tags[kind] = key else offer_missed("skip tag (" .. tostring(kind) .. ")", key) end
	end
	local boss = res.blind_choices.Boss
	if boss and G.P_BLINDS and G.P_BLINDS[boss] then
		rr.blind_choices = rr.blind_choices or {}
		rr.blind_choices.Boss = boss
	else
		offer_missed("boss", boss)
	end
end

-- The offers of a view in ANY phase: the one writer of the boss and the two skip tags, the opening fill (lib/hooks/run.lua) and the shop call it.
-- A run adopted into a live blind (a relaunch, a reconnect) never builds the select screen, yet the run-info Blinds tab reads these tables.
-- Returns true when the view carried a select table and the game has its round_resets.
function M.write_server_offers(view)
	local screen = Core.select_screen(view)
	if not screen or not (G and G.GAME and G.GAME.round_resets) then return false end
	write_offers(G.GAME.round_resets, Core.resets_of(screen))
	return true
end

-- The shop right after a boss: the server already shows the NEXT ante's offers there (its view carries them from the cash-out), and native's
-- own reset_blinds at cash-out is switched off online, so without this the run-info Blinds tab keeps the ante just finished.
-- Only the offers are written (the ante is the round-end renderer's; the panel states and on-deck blind stay as the shop left them).
--   CLASS: a native table the server owns was filled only at one screen (blind select) while another screen reads it too.
local function write_shop_offers(view)
	if type(view) ~= "table" or view.phase ~= "SHOP" or ScreenAreas.phase_screen_area(view) == "roundend" then return false end
	return M.write_server_offers(view)
end

local function write_resets(view)
	local screen = Core.select_screen(view)
	if not screen or not (G and G.GAME and G.GAME.round_resets) then return false end
	if written and written.view == view and written.game == G.GAME then return true end
	written = { view = view, game = G.GAME }
	local rr, res = G.GAME.round_resets, Core.resets_of(screen)
	for kind, p in pairs(screen.panels) do
		if p.unknown_state then log.warn("[BLIND_SELECT] unknown messages state " .. tostring(p.unknown_state) .. " for " .. kind .. ": shown Upcoming") end
	end
	pcall(F.write_server_reworks, view) -- the ranked rarity/cost/text rides the same per-view fill from server
	pcall(F.write_server_blind_scaling, view) -- before native computes a blind amount from this view
	-- the ante: this screen is only up once native end_round has run, so the server ante is written unconditionally
	if res.ante then rr.ante = res.ante; rr.blind_ante = res.ante end
	write_offers(rr, res)
	-- the panel states and the on-deck blind: the server's rows, not what native's skip / reset_blinds advanced
	if next(res.blind_states) ~= nil then
		rr.blind_states = rr.blind_states or {}
		for kind, st in pairs(res.blind_states) do rr.blind_states[kind] = st end
	end
	if res.blind_on_deck then G.GAME.blind_on_deck = res.blind_on_deck end
	-- (the Orbital hand is NOT written here: native asks BB.orbital_panel at its roll line, see M.install)
	M.stats.resets = M.stats.resets + 1
	return true
end

-- Write the animation steps for the CURRENT view once more: the per-view guard is released first. For a view that did not change but whose native
-- state moved off it (a skip native predicted and the server refused or never answered: native's _skip advanced the blind on deck and the
-- panel states, button_callbacks.lua:2755-2762, and the view object is the same one).
function M.rerender()
	written = nil
	local view = S.VIEW
	if view and owned(view) then return write_resets(view) end
	return false
end

-- ---- install ------------------------------------------------------------------------------------------------------------
-- the view adoption (lib/sync.lua apply_server_writes): the select tables, when this screen owns the view
function M.take_update(view)
	if not owned(view) then
		if S.ONLINE then write_shop_offers(view) end
		return
	end
	write_resets(view)
end

-- PURE. Does the server's joker row hold a face-down joker (a blind turned the row over)?
function M.row_face_down(view)
	for _, r in ipairs(type(view) == "table" and view.jokers or {}) do
		if type(r) == "table" and r.faceDown == true then return true end
	end
	return false
end

function M.install()
	if M.did then return end
	M.did = true
	ctx.on_leave(function() taken = { taken = false }; written = nil; M.panel_built = nil end)
	if not (BB and BB.round_add_on) then return end

	-- The Blind gates (lovely/run.toml run.set_blind / run.drawn_to_hand; online only), moved here from lib/hooks/run.lua's Lua wraps.
	-- Boss on-draw state effects: Cerulean Bell force-selects a card, Crimson Heart debuffs a random joker (blind.lua:572-604), both
	-- from native RNG; the server's boss rules own these and the result arrives through the hand / joker renderers, so the native body
	-- never runs while online.
	ctx.ServerDriven.register("boss.drawn_to_hand", { kind = "turned_off", target = "Blind:drawn_to_hand",
		desc = "boss on-draw state effects blocked unless the view names the Bell card / the Crimson Heart joker",
		install = needs_patch("run.drawn_to_hand") })
	-- The two effects the server's view names for this moment, each a vanilla branch of Blind:drawn_to_hand run with its decider switched
	-- off by a lovely patch (the flag, the highlight / debuff, the sound and the moment stay vanilla's own):
	--   * The Cerulean Bell's forced card: a hand card carries the server's forcedSelected stamp (lovely run.bell_forced, BB.bell_forced,
	--     lib/hooks/hand.lua: the server's card); non-silent add_to_highlighted = cardSlide1 at the end of the deal, game.lua:3423.
	--   * Crimson Heart's joker debuff: an owned-joker row carries state.bossDisabled (disableRandomJoker, the server's pick);
	--     lovely run.crimson_heart replaces pseudorandom_element(jokers, pseudoseed('crimson_heart')) with BB.crimson_pick (below), and
	--     vanilla's body unflags the previous pick, flags this one, SMODS.recalc_debuff, juice_up, wiggle (blind.lua:588-598).
	-- Server-vs-server: the stamp / the state is the view's row, no boss name is read. Anything else stays blocked.
	local function view_pick_uid()
		local v = S.VIEW
		for _, r in ipairs((v and v.jokers) or {}) do
			if type(r) == "table" and type(r.state) == "table" and r.state.bossDisabled == true then return r.uid end
		end
		return nil
	end
	-- the decider of lovely run.crimson_heart: the native joker stamped with the uid of the view row that carries the pick
	BB.crimson_pick = function(cards)
		local uid = view_pick_uid()
		if uid == nil then return nil end
		for _, c in ipairs(cards or {}) do
			if c.slatro_uid == uid then M.crimson_seen = true; return c end
		end
		return nil
	end
	BB.round_add_on("drawn_to_hand", function()
		if F.bell_forced and F.bell_forced(G.hand and G.hand.cards, true) then return BB.PASS end
		if view_pick_uid() ~= nil then return BB.PASS end
		ctx.ServerDriven.hit("boss.drawn_to_hand")
		return nil
	end)

	-- BOSS DISABLED, at blind start: Blind:set_blind resets `disabled` to false (blind.lua:88), so the server's flag (Chicot disables the
	-- boss the moment it is set) can only be rendered AFTER native's set_blind. Native runs, then render_boss_hand_rule is queued
	-- behind it; the same renderer also runs from apply_view for a Luchador sold mid-blind (it stays the one writer).
	ctx.ServerDriven.register("boss.disabled", { kind = "write_server_value", target = "Blind:set_blind / Blind.disabled",
		desc = "native boss shows disabled (flag, debuffs, text, wiggle) when the server's bossStatus.disabled says so",
		install = needs_patch("run.set_blind") })
	-- The in-blind re-decision a joker's add_to_deck / remove_from_deck queues (card.lua:641 / :698: set_blind(nil, true)) only runs debuff_card
	-- over the playing cards (blind.lua:208-210); the server owns every debuff, so the event is queued (vanilla's queue, vanilla's frame) and does nothing.
	ctx.ServerDriven.register("boss.reset_redecide", { kind = "turned_off", target = "Blind:set_blind(nil, true)",
		desc = "the joker add/remove debuff re-decision (reset-mode set_blind) is the server's; the event keeps its place in vanilla's queue",
		install = needs_patch("run.set_blind") })
	-- The take / ease markers of counters.toml (lib/lovely_check.lua RUNTIME_IDS) sit in set_blind's Water / Needle branches. The SERVER's view
	-- says whether a blind took a counter at its start (a non-zero BB.boss_share), and then those branches have run: each id is asked once
	-- (the deferred check the other modules' markers use), so a patch that did not apply is reported, not run past. Data only, never the boss.
	local TAKE_IDS = { discards = { "counters.water_take", "counters.water_ease" }, hands = { "counters.needle_take", "counters.needle_ease" } }
	local function check_take_markers()
		if S.WATCH then return end -- a watched game lands in the middle of a blind (a seek): boss_share (start counts minus live counts) is then the hands already played, not a take, and the check would cry "patch missing" on every seek
		local chk = ctx.load_lib and ctx.load_lib("lib/lovely_check.lua")
		if not chk then return end
		local messages = ctx.messages or ctx.load_lib("lib/messages.lua")
		local seen
		for counter, ids in pairs(TAKE_IDS) do
			if messages.boss_share(S.VIEW, counter) ~= 0 then
				seen = seen or {}
				for _, id in ipairs(ids) do seen[id] = true end
			end
		end
		-- round.blind_target (the chip goal's line) sits in the same set_blind body and has run whenever a blind started under a live run
		if S.ONLINE then seen = seen or {}; seen["round.blind_target"] = true end
		if not seen then return end
		local missing = chk.runtime_missing(rawget(_G, "BBR_LOVELY"), seen, F.lovely_rt_done)
		for id in pairs(seen) do F.lovely_rt_done[id] = true end
		local msg = chk.message(missing)
		if msg then F.logln(msg); F.popup(msg, G.C.RED, 12) end
	end
	BB.round_add_on("set_blind", function(native_run, self, blind, reset, ...)
		if blind == nil and reset == true then
			ctx.ServerDriven.hit("boss.reset_redecide")
			return nil
		end
		local r = native_run(self, blind, reset, ...)
		if blind ~= nil and not reset then
			local checked, err = pcall(check_take_markers) -- a failed check must never break the blind; it is said in the log
			if not checked then F.logln("take marker check failed: " .. tostring(err)) end
		end
		-- the hand size the blind sets (The Manacle's change_size(-1), blind.lua:187-189, off at its source): the server's number, in this call
		if blind ~= nil and not reset then pcall(F.blind_set_hand_total) end
		-- rows.acorn_flip (lovely/rows.toml) sits in the branch of the body that just ran that turns the joker row face down. The SERVER's row
		-- says whether a blind did that (a face-down joker in the view this blind started on): the runtime check asks only then, never by boss.
		if blind ~= nil and not reset and M.row_face_down(S.VIEW) then M.acorn_turn = true end
		-- set_blind(nil, ...) is Blind:defeat's reset (blind.lua:336), not a blind starting: nothing to render
		if blind ~= nil and Event then
			F.bb_event(Event({ trigger = "immediate", blocking = false, blockable = false,
				func = function() pcall(F.render_boss_hand_rule); return true end }))
		end
		return r
	end)

	-- The amount The Water / The Needle take at the start of their blind (lovely/counters.toml counters.water_take / counters.needle_take: the
	-- assignment of vanilla's discards_sub / hands_sub asks here instead of computing its own; vanilla's ease lines stay, so the tick at blind
	-- start is vanilla's). The view the blind starts on (messages.boss_share: its blind-start count minus the live count, which is the boss's
	-- take unless something already gave it back), never native's own subtraction and never a question of which boss this is.
	-- `counter` = "discards" | "hands".
	--   CLASS: native decided an amount on a server-owned path (its own subtraction from numbers the mod fed it); the decision is switched off at its source.
	BB.boss_share = function(counter)
		return (ctx.messages or ctx.load_lib("lib/messages.lua")).boss_share(S.VIEW, counter)
	end

	-- ONE builder of the select screen. Vanilla's Game:update_blind_select builds it (the UIBox, the sound, the tags' new_blind_choice) in an
	-- event two events behind the request; every `STATE_COMPLETE = false` write is a request (the run-start pack's one-shot in run.lua, the
	-- last pack's close in packs.lua finish_close, an unwound select), so two requests inside that window built TWO screens (int-73 n84a;
	-- repeatable at HEADLESS_LATENCY 1:200:200). Vanilla's decider is the request; the build event now asks THIS handler at the moment it
	-- assigns (lovely round.blind_select_build, online only), where check and set are one event: a screen is built only when none is up.
	--   CLASS: two screen areas request the same native screen, each guarded by a check of native state that lags the request (the screen exists
	--   two events later); the guard moved to the one builder, the requesters are unchanged.
	-- the builder also asks the SERVER whether a select screen is wanted (the view's phase). The patch no longer waits for
	--   S.ONLINE: a run that opens in the shop is not online at its first frame, vanilla built a select screen there that nothing removes,
	--   and the stale handle made the real build at the shop's exit read "a screen is up". No off-phase build, no stale screen to read.
	--   CLASS: a builder's dedupe answered from native state that a skipped path leaves stale (native state as a decision input).
	-- (The patch's presence is lib/lovely_check.lua's: id round.blind_select_build, a runtime id.)
	BB.blind_select_build = function()
		local view = S.VIEW
		local want, why = Core.select_build_wanted(S.COMPETITIVE == true and type(view) == "table", type(view) == "table" and view.phase or nil,
			G ~= nil and G.blind_select ~= nil)
		if want then return true end
		if why == "off_phase" then
			M.stats.off_phase = (M.stats.off_phase or 0) + 1
			F.logln("[RENDER] blind_select: the server's view is at " .. tostring(view and view.phase) .. ", no select screen is built")
			return false
		end
		M.stats.coalesced = M.stats.coalesced + 1
		F.logln("[RENDER] blind_select: a screen is already up, the second build request is dropped")
		return false
	end

	-- The per-frame step: take the screen once (one log line, one apply_server_writes), then write the animation steps ONCE per taken in view, before native
	-- builds (write_resets' guard): between a press and its reply the view is unchanged, so an optimistic native skip is left alone.
	-- Answers BB.PASS: native's build and the legacy add-ons (run-start wait, run-start pack, relink) run after it, unchanged.
	BB.round_add_on("update_blind_select", function()
		local view = S.VIEW
		-- owned() is true from the moment the live run's BLIND_SELECT view is in (see live): the take never waits for the press, where it
		-- would land inside the select's own animation.
		local own = owned(view, "update_blind_select")
		local nxt, now = Core.take(taken, own)
		taken = nxt
		if not own then return BB.PASS end
		if now then
			M.stats.takes_update = M.stats.takes_update + 1
			local screen = Core.select_screen(view)
			F.logln("[RENDER] phase owned: blind_select (view phase " .. tostring(view.phase) .. ", ante " .. tostring(view.ante)
				.. ", on deck " .. tostring(screen and screen.on_deck) .. ")")
			pcall(F.apply_server_writes, view)
		end
		pcall(write_resets, view)
		-- the built select screen is up (its panels were built by create_UIBox_blind_choice before the UIBox was assigned): evidence for the
		-- runtime check of round.panel_target (F.lovely_runtime_tick); never a decision input
		if G and G.blind_select then M.panel_built = true end
		return BB.PASS
	end)

	-- ---- the server's numbers and Orbital hands, asked BEFORE the native line runs (x106 ns-blind-target) -----------------------------------
	-- Four native lines used to work these out themselves (a product of the base amount, the blind's mult and the deck's scaling; two rolls of
	-- pseudoseed('orbital')) and the mod then wrote the server's value over them. Each line now asks a handler below first (lovely/round.toml
	-- round.blind_target / round.panel_target / round.orbital_panel / round.orbital_tag). A handler answers nil / false while no server run is
	-- live, so offline every line is vanilla's. While one is live it answers from the view's own rows (never a native table); a view that
	-- lacks the value is a MISS: ServerDriven.miss_answer counts it, logs one DIVERGENCE line and hands back the render-safe value.
	--   CLASS: native decides / rolls on a server-owned path and the mod then overwrites it.
	local messages = ctx.messages or ctx.load_lib("lib/messages.lua")
	local SD = ctx.ServerDriven
	-- The markers of these patches sit inside function bodies (lib/lovely_check.lua RUNTIME_IDS), so a source cannot install on them at load:
	-- they register for coverage and the deferred check below asks once the body has run.
	SD.register("blind.target", { kind = "generator", target = "Blind:set_blind chip goal (blind.lua:136)",
		desc = "the chip goal of the blind in play is the server's requirement, native's base x mult x scaling product never runs while a run is live",
		miss_value = 0 })
	SD.register("blind.panel_target", { kind = "generator", target = "create_UIBox_blind_choice score (UI_definitions.lua:1743)",
		desc = "the score a select panel / run-info blind shows is that panel's requirement from the server's blind-select rows",
		miss_value = 0 })
	SD.register("orbital.panel", { kind = "generator", target = "create_UIBox_blind_choice Orbital roll (UI_definitions.lua:1698)",
		desc = "a select panel's Orbital hand is the server's (BlindRow.orbitalHand); native's pseudoseed('orbital') roll never runs while a run is live; a missing panel is counted and writes nothing",
		miss_value = false })
	SD.register("orbital.tag", { kind = "generator", target = "Tag:set_ability Orbital roll (tag.lua:122)",
		desc = "an Orbital constructor the mod builds (the held row, a calc or eval grant, one tag builder) takes the next entry of the server's list (counters.heldOrbitalHands) before native's roll, one hit per hand taken (an entry \"\" keeps the placeholder text and is neither a hit nor a miss); one built with no entry (no list, none left, an unknown text, a build with no list armed) is counted as a miss and keeps the \"[Poker Hand]\" placeholder: native's roll never runs while a run is live" })

	-- the goal number of the PvP (Nemesis) row of `screen`: the server's own requirement for that ante (BlindRow.reference), as the game's
	-- double; nil when the row is not the PvP row or carries none. The row's `requirement` stays 0 (a head-to-head blind has no clear goal),
	-- so this is its only number. Decided from the row's own flag (boss.pvp), never a blind key or name.
	local function pvp_reference(screen)
		local p = screen and screen.panels.Boss
		if p == nil or not p.pvp then return nil end
		return messages.score(p.reference)
	end

	-- the goal of the blind that is starting. The view is the select reply's: the new_round event that runs set_blind is held until it landed
	-- (lovely run.new_round_wait), so view.requirement is the blind in play. set_blind(nil) is Blind:defeat's reset: vanilla's own next line
	-- (`if not blind then self.chips = 0 end`) zeroes it, nothing for the server to say.
	-- The PvP Nemesis blind: the server sends requirement 0 and states the goal in the PvP row's `reference` instead (a chip goal of 0 would
	-- kill the score flames, the fire sound and the one-shot checks of every PvP hand). A view that says a PvP blind is in play but has no
	-- reference is a miss (counted, the render-safe answer); native's base x mult x scaling product never stands online.
	BB.blind_target = function(blind)
		if not S.ONLINE then return nil end
		if blind == nil then return 0 end
		if messages.pvp_started(S.VIEW) then
			local ref = pvp_reference(Core.select_screen(S.VIEW))
			if ref ~= nil then SD.hit("blind.target"); return ref end
			return (SD.miss_answer("blind.target"))
		end
		local req = messages.requirement_of(S.VIEW)
		if req ~= nil then SD.hit("blind.target"); return req end
		return (SD.miss_answer("blind.target"))
	end

	-- the score on the select panel `kind` ("Small" / "Big" / "Boss"; run_info panels ask the same way). The Nemesis row carries requirement 0
	-- and states its number in `reference`: that is its answer (a missing reference is the counted miss), as for the chip goal. A view with no
	-- blindSelect at all (RunView sends it on every run view, in every phase, so this is a non-run view) has nothing to answer from: PASS
	-- quietly, no miss per panel.
	BB.panel_target = function(kind)
		if not S.ONLINE then return nil end
		local screen = Core.select_screen(S.VIEW)
		if screen == nil then return nil end
		local p = screen.panels[kind]
		if p and p.pvp then
			local ref = pvp_reference(screen)
			if ref ~= nil then SD.hit("blind.panel_target"); return ref end
			return (SD.miss_answer("blind.panel_target", kind))
		end
		local req = p and messages.score(p.requirement)
		if req ~= nil then SD.hit("blind.panel_target"); return req end
		return (SD.miss_answer("blind.panel_target", kind))
	end

	-- the "$$$+" reward row of the panel `kind` (x106 blind-reward-ox): (live, dollars). The server's own number for the row (BlindRow / BossRow
	-- `reward`, RunRound.rowReward: stakes that pay the Small Blind nothing say 0), never native's config.dollars or modifiers.no_blind_reward.
	-- live = false only when no server run is live (offline: vanilla's gate and dollars). A view with no blindSelect at all is a non-run view:
	-- not live, quiet. A panel row that carries no reward is the counted miss, answered 0 (no row).
	--   CLASS: native state (a blind's config.dollars, the modifiers table) shown where the server's rule owns the number.
	SD.register("blind.panel_reward", { kind = "generator", target = "create_UIBox_blind_choice reward row (UI_definitions.lua:1552, :1598)",
		desc = "the reward row of a select panel / run-info blind is that row's reward from the server's blind-select rows; native's config.dollars and no_blind_reward are read offline only",
		miss_value = 0 })
	BB.panel_reward = function(kind)
		if not S.ONLINE then return false, nil end
		local screen = Core.select_screen(S.VIEW)
		if screen == nil then return false, nil end
		local p = screen.panels[kind]
		if p and p.reward ~= nil then SD.hit("blind.panel_reward"); return true, p.reward end
		return true, (SD.miss_answer("blind.panel_reward", kind))
	end

	-- the hand a boss panel's description names as its argument 1 (the Ox's most-played hand), as the native hand name: the boss row's `textHand`
	-- (the server's stored most-played hand, RunState.storedMostPlayedHand). nil offline (vanilla reads current_round.most_played_poker_hand) and
	-- for a view with no blindSelect; a boss row that carries none is the counted miss, answered with the registered render-safe hand.
	-- The slot is the argument of the description, never a question of which boss this is (SMODS's own gate decides which text asks).
	SD.register("blind.panel_text_hand", { kind = "generator", target = "create_UIBox_blind_choice boss text argument (UI_definitions.lua:1544)",
		desc = "the poker hand a boss panel's description names is the boss row's textHand; native's current_round.most_played_poker_hand is read offline only",
		miss_value = "High Card" })
	BB.panel_text_hand = function(kind)
		if not S.ONLINE then return nil end
		local screen = Core.select_screen(S.VIEW)
		if screen == nil then return nil end
		local p = screen.panels[kind]
		if p and p.textHand then SD.hit("blind.panel_text_hand"); return p.textHand end
		return (SD.miss_answer("blind.panel_text_hand", kind))
	end

	-- the Orbital hand of the panel `kind`: (live, hand). live = false only when no server run is live (offline: the payload's else branch,
	-- vanilla's own roll, is reached offline only). Native's roll line is reached for EVERY panel (UI_definitions.lua:1692-1699, not only Orbital
	-- ones), so online the roll NEVER runs and the answer is `true, hand`:
	--   * the panel row carries orbitalHand: the server's hand (a hit);
	--   * the panel row carries none: the server offers no Orbital tag there, nothing reads the entry (tag.lua:113 is nil-guarded, the
	--     panel shows no hand), so `true, nil` and the payload writes nothing: quiet, not a miss;
	--   * the view has no such panel (or no blindSelect at all): the miss, counted + one DIVERGENCE line, and `true, nil`: nothing is written.
	--     A made-up hand written into orbital_choices would be sticky (write_offers never rewrites it and vanilla's `if not ...[type]` never
	--     asks again), so the entry stays empty; a tag built later reads it nil-guarded (tag.lua:113-114) and round.orbital_tag answers it.
	--   CLASS: native rolls a server-owned pick and the mod overwrites it (a missing panel handed the roll back to native).
	BB.orbital_panel = function(kind)
		if not S.ONLINE then return false, nil end
		local screen = Core.select_screen(S.VIEW)
		local p = screen and screen.panels[kind]
		if p == nil then
			ctx.ServerDriven.miss_answer("orbital.panel", kind) -- counted + logged; the answer is not written anywhere
			return true, nil
		end
		if p.orbitalHand then SD.hit("orbital.panel"); return true, p.orbitalHand end
		return true, nil
	end

	-- Asked at the top of vanilla's Orbital block in Tag:set_ability (lovely round.orbital_tag), which only an Orbital constructor reaches and
	-- only when no G.orbital_hand stamp and no panel choice came with it. Answers (finish, hand):
	--   * while the held row builds its tags, the constructor takes the NEXT entry of heldOrbitalHands (lib/hooks/tags.lua, F.orbital_take_entry):
	--     - a hand name: (false, that hand), one hit counted now; the payload gives it to vanilla's own G.orbital_hand input, so no roll runs;
	--     - "" : (true, nil), neither a hit nor a miss. "" does NOT mean the server has no hand: the hand is chosen when the tag fires
	--       (on the select screen the Orbital choice of the box before the one on deck, else the most played hand,
	--       else High Card), and until then the tag shows vanilla's own "[Poker Hand]" placeholder, so the roll is switched off;
	--   * everything else the server gave no entry (no list, no entry left, a hand text the mod has no name for, a build with no list armed):
	--     a counted MISS (one DIVERGENCE line) while a run is live, (true, nil): the roll is switched off here too and the tag keeps vanilla's
	--     "[Poker Hand]" placeholder, never a made-up hand. Every tag the mod builds goes through the one builder (lib/hooks/tags.lua build_tag:
	--     the held row, lib/calc.lua's tag grant, cleanup_eval_grant, the skip press), so a miss is a real server/mod disagreement.
	-- Offline it answers (false, nil) and the roll is vanilla's.
	--   CLASS: native rolls a server-owned pick (the Orbital hand) on a build path of its own and the mod overwrites it afterwards.
	BB.orbital_tag_hand = function()
		if not S.ONLINE then return false, nil end
		local kind, hand = F.orbital_take_entry()
		if kind == "stamp" then SD.hit("orbital.tag"); return false, hand end
		if kind == "blank" then return true, nil end
		ctx.ServerDriven.miss_answer("orbital.tag")
		return true, nil
	end

	-- (The deferred check of round.panel_target's marker is F.lovely_runtime_tick's: M.panel_built, set by the per-frame add-on once the built screen is up, is its evidence. This site has NO add-on
	-- of this module's: an add-on that returns native's result hides every add-on inside it, and one did hide the PvP Boss card's.)
end

return M
