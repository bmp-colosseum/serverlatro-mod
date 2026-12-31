-- Starting and ending a run: the Start Run press, the run-start pack, opening fills from the server, and cash out.
-- Related files: lib/hooks/blind.lua, tags.lua and win.lua.
--
-- Technical notes:
-- Split by area: the blind lifecycle is in lib/hooks/blind.lua, tags in lib/hooks/tags.lua, the win screen in lib/hooks/win.lua.
-- Owns the run open (the start_run press and the Game:start_run add-ons, the newRun in flight and its input lock, the run-start pack), the
-- opening-state and ranked-rework values copied from the server, and the cash_out add-on. The Select / Skip fallbacks that open a run
-- (blind.lua, tags.lua) go through this module's F functions; the run start's own state never leaves this file.
-- Written as a function that receives (S, F, ctx) and returns its table; see lib/transport.lua.

return function(S, F, ctx) --@wrap
local log, ServerDriven, messages = ctx.log, ctx.ServerDriven, ctx.messages --@wrap
local M = {} --@wrap
local Common = ctx.load_lib("lib/run_common.lua").new(F, messages) -- the helpers the run-family modules share
local at_state, waiting, STALE, BUSY = Common.at_state, Common.waiting, Common.STALE, Common.BUSY

-- an accepted reply's stream plays through the event player (F.voice_reply, lib/hooks/shop.lua owns it); the view applies
-- at the player's drain. voice_reply returns true when the player voiced the reply (it is then the one money author).

-- The server run being opened for the native run that just started (Game:start_run). Until its newRun reply lands the
-- select screen is not built (Game:update_blind_select waits), nothing is clickable (a controller lock of its own: the
-- runner's lock only exists while an action is held, and the connect before newRun is not one) and Select / Skip /
-- Reroll refuse. Module-private: reset by the next start_run and on leave.
local run_start = nil
-- The newRun sent at the New Run PRESS (G.FUNCS.start_run), before native's Game:start_run: { tok, game0 = the run the press was made on,
-- ran = Game:start_run has returned, game_run = the new run, reply = the answer that came in first (stashed until start_run has built the
-- new G.GAME) }. Module-private, reset on leave.
local press_open = nil
-- The deck-build gate's answers for the start_run call in progress (lovely/run.toml run.deck_build): the pile was built from a count (apply_open
-- then has nothing to fill), the press had no usable answer (pile_refused = { why, kind }; the start tail refuses the run), or the pile is
-- to be filled from the opening view (pile_fill: "late" = the press found the line busy and sent nothing, a queued send brings the view;
-- "none" = a start with no press, said as a DIVERGENCE by the gate). Module-private, reset on leave.
local pile_built, pile_refused, pile_fill = false, false, nil
local RUN_LOCK = "slatro_run_start"
-- The hold's caps (start_hold): once the newRun has gone out, Link.REPLY_TIMEOUT plus a margin; while the connect that carries it is still
-- being made (login owns up to its own 15 s, transport.lua LOGIN_TIMEOUT, before it answers with a failure), a hard cap counted from the press.
-- Both only free the queue when no answer comes at all: a failure answer ends the hold at once.
local HOLD_REPLY_MARGIN = 2
local HOLD_CONNECT_CAP = 20
local HOLD_REPLY_FALLBACK = 7 -- Link.REPLY_TIMEOUT's fallback, for a ctx that carries no Link

function F.set_run_lock(on)
	local locks = G and G.CONTROLLER and G.CONTROLLER.locks
	if locks then locks[RUN_LOCK] = on and true or nil end
end

function F.run_start_pending()
	return run_start ~= nil and S.COMPETITIVE == true
end

function F.end_run_start(tok)
	if run_start == tok then run_start = nil; F.set_run_lock(false) end
end

-- The run start in flight, for the presses that open a run as a fallback (the Select press in lib/hooks/blind.lua, the Skip press in
-- lib/hooks/tags.lua): they mark their own token and ask whether it is still the one. The state stays this module's.
function F.run_start_set(tok) run_start = tok end
function F.run_start_is(tok) return run_start == tok end

-- Open the server run: login + connect if the line is not up, then newRun. done(view) | done(nil, err) from the action
-- step. `guard()` is asked when a connect finishes: F.connect's continuation is the one the runner does not drop on a
-- stage or run change, so it must not begin an action on a screen the player left -- done(nil, STALE) instead.
function F.start_run_async(done, guard, params)
	local function send()
		-- F.start_server_run answers k(nil, why, true) for a line that is only BUSY (it is the one place that knows): that is this add-on's BUSY
		local began = F.start_server_run(params or S.PENDING_RUN, function(v, err, busy, kind)
			if busy then done(nil, BUSY) else done(v, err, kind) end
		end)
		if began == false then done(nil, BUSY) end -- (it did not begin, so done is not owed by it)
	end
	local L = S.LINK
	if S.CONN and S.AUTHED and not S.RUN_LOST and L and (L.phase == "IDLE" or L.phase == "IN_FLIGHT") then return send() end
	local began = F.connect(function(ok, err)
		if not guard() then done(nil, STALE); return end
		if not ok then done(nil, err); return end
		send()
	end)
	if began == false then done(nil, BUSY) end
end

-- PURE. Does the queued start_run event still wait for its press's reply (lovely/menu.toml menu.start_run_hold)? `po` is the press the event
-- was queued for (captured at the press, never read back from the module at check time); it holds only while that press is still the current
-- one (press_cur == po, run_tok == po.tok), no answer is in (po.reply == nil), the press did not find the line busy (po.busy: nothing was sent,
-- the start_run add-on sends once it has run, as before) and the cap has not run out. The cap counts from the moment the newRun went out
-- (po.sent_at; caps.reply seconds), or from the press while the connect that will carry it is still being made (caps.connect). `now` is
-- seconds on the injected clock (F.link_clock); the predicate reads no clock of its own.
--   CLASS: the run's deck was built before the server's answer, from native data, and overwritten afterwards.
function M.start_hold(po, press_cur, run_tok, now, caps)
	if type(po) ~= "table" or press_cur ~= po or run_tok ~= po.tok or po.reply ~= nil or po.busy == true then return false end
	if po.sent_at ~= nil then return now - po.sent_at < caps.reply end
	return now - (po.t0 or now) < caps.connect
end

-- PURE. How far vanilla's screen-wipe curtain may age this frame (lovely/menu.toml menu.wipe_hold, in Particles:move). The curtain is ONE
-- particle that lives `lifespan` seconds: it grows to its fullest at half of that (button_callbacks.lua G.FUNCS.wipe_on, engine/particles.lua),
-- then shrinks away, and a new one starts when it is gone (max = 1). Vanilla's start_run event never waits, so that curtain always outlives
-- the work behind it; while the start waits for the server's reply it would shrink to a bare black screen and come back as a second wipe.
-- Held, the curtain may age only up to its fullest and then stands still (a step of 0: no growth, no turning, no drift); not held, vanilla's
-- own step. `held` is the start hold's answer (M.start_hold), `age` the oldest curtain particle's age, `dt` vanilla's step for this frame.
--   CLASS: native Balatro decided how long the wipe lives while the start waits for the server, and the wait showed as a glitch.
function M.wipe_step(held, age, lifespan, dt)
	if held ~= true or type(age) ~= "number" or type(lifespan) ~= "number" then return dt end
	local room = lifespan / 2 - age
	if room <= 0 then return 0 end
	return dt < room and dt or room
end

-- How many deck cards a view carries (0 when it names no composition).
local function deck_count(v)
	return type(v) == "table" and type(v.deckCards) == "table" and #v.deckCards or 0
end

-- PURE. Is this start a Challenge run? args is the table vanilla's G.FUNCS.start_run / Game:start_run receive: a new or restarted challenge
-- carries args.challenge, a continued save of one carries it in the saved game (args.savetext.GAME.challenge, game.lua:2077). The ask is
-- about the START REQUEST (and the save file's own text), never about a native G.* table.
function M.is_challenge_start(args)
	if type(args) ~= "table" then return false end
	if args.challenge ~= nil then return true end
	local saved = args.savetext
	return type(saved) == "table" and type(saved.GAME) == "table" and saved.GAME.challenge ~= nil
end

-- PURE. The ONE decision on what a start request may be while competitive, asked by the press add-on (before anything is sent), the
-- start_run add-on (before native's Game:start_run runs) and the deck-build plan below. `args` is what vanilla's G.FUNCS.start_run /
-- Game:start_run receive. Returns nil (nothing to say against it) or why, kind: the plain reason the player is shown and the refusal kind
-- ("local" = nothing is wrong with the link). Challenges are not supported in server runs (the server owns the deck; a Challenge deck is the
-- game's own list), and a saved run is not either (the server owns the run; no save file ever carries it). Offline asks nothing.
--   CLASS: a start only the native game could classify (a Challenge, a save) reached a server run, caught after native had begun it.
function M.local_start_refusal(competitive, args)
	if not competitive then return nil end
	if M.is_challenge_start(args) then return "challenges are not available in online play", "local" end
	if type(args) == "table" and args.savetext ~= nil then return "saved runs are not available in online play", "local" end
	return nil
end

-- The online run setup screen: vanilla's G.UIDEF.run_setup with the New Run tab only (BMP 1.0.6 lib/practice_mode.lua:131-155 and its lobby
-- picker do the same): Continue would load a saved run and a Challenge has its own deck and rules, neither is a server run. The same frame as
-- native (generic options, no Back / Esc from the game-over screen, one tab row) and the New Run page the fork shows by default (its run
-- select page, Steamodded lovely/run_select.toml; vanilla's G.UIDEF.run_setup_option where the fork has none), so the page the player
-- knows is the page they get. (A player who switched the fork's "vanilla run select" option on sees the fork's page online: the tab list is
-- what is decided here, never the page style.) Builds a UI definition only.
function M.run_setup_new_run_only(from_game_over)
	G.run_setup_seed = nil -- (native's first line)
	local over = from_game_over ~= nil and from_game_over ~= false and from_game_over ~= "challenge_list"
	local tab = G.UIDEF.run_select_galdur or G.UIDEF.run_setup_option
	return create_UIBox_generic_options({ no_back = over, no_esc = over, contents = {
		{ n = G.UIT.R, config = { align = "cm", padding = 0, draw_layer = 1 }, nodes = {
			create_tabs({ tabs = { {
				label = localize("b_new_run"), chosen = true,
				tab_definition_function = tab, tab_definition_function_args = "New Run",
			} }, snap_to_nav = true }),
		} },
	} })
end

-- PURE. What the deck-build gate (lovely/run.toml run.deck_build) does at the head of vanilla's deck build. `po` is the press the held event
-- was queued for; `view` the taken in view (the opening view of a match / resume start); `args` the start request (M.local_start_refusal):
--   "vanilla"       not a competitive start (offline, or the mod is inert): every line is vanilla's. A Challenge deck is vanilla's ONLY offline
--   "refused", why, kind   a start the server run does not take (M.local_start_refusal; the press add-on and the start_run add-on have already
--                   refused it, so the gate is the last line behind them), or no deck to build from, below
--   "pile", n       the answer (the press reply, or the view of a taken in run) carries n deck cards: n count-only pile cards, protos skipped
--   "late"          the press found the line busy and sent nothing: the pile is filled from the opening view the queued send brings (expected)
--   "none"          a competitive start with no press at all (said as a DIVERGENCE; the opening view fills the pile)
--   "refused", why, kind   no deck to build from: an error / STALE reply, a connect failure, the start replaced, the cap, an answer with no
--                   deckCards, a taken in run whose view has none. Never a native deck online; why is the plain reason the player is shown;
--                   kind = "divergence" (a server answer that broke the protocol: said as a DIVERGENCE), "local" (nothing is wrong with the
--                   link: this start was replaced), "server" (it said no: why is its own words), nil (the link / the server: shown as not connected).
function M.deck_build_plan(competitive, adopting, args, po, run_tok, view)
	if not competitive then return "vanilla" end -- (offline: a Challenge deck, a continued save, every start is vanilla's own)
	local why, kind = M.local_start_refusal(competitive, args)
	if why then return "refused", why, kind end
	if adopting then
		local n = deck_count(view)
		if n >= 1 then return "pile", n end
		return "refused", "the run's view carries no deck", "divergence"
	end
	if type(po) ~= "table" then return "none" end
	if run_tok ~= po.tok then return "refused", "replaced by a newer start", "local" end
	local r = po.reply
	if r == nil then
		if po.busy == true then return "late" end
		return "refused", "no answer in time"
	end
	if type(r.v) ~= "table" then return "refused", r.err or "no answer", r.kind end
	local n = deck_count(r.v)
	if n >= 1 then return "pile", n end
	return "refused", "the answer carries no deck", "divergence"
end

-- A deck that opens a free booster at run start (BMP Orange Deck: a Giga Standard Pack, 02_orange.lua:25-31) hands back
-- VIEW.openPack at BLIND_SELECT, exactly like a pack tag after a skip -- on newRun and on a matchStart adoption alike.
-- The server holding an open pack means it IS driving (the run is already online) and start the
-- blind-select pack watcher, or selectBlind is refused (packOpen) with no pack ever shown.
-- PURE. Does a run-start pack open BEFORE the select screen is built (BMP Orange Deck: 02_orange.lua opens it inside the
-- deck's apply, so the pack owns the screen and its background and blind select only appears when it closes)? Yes while
-- native sits at BLIND_SELECT with neither the select UI nor a booster up; otherwise the watcher opens it as a tag pack.
function M.run_start_pack_first(openPack, atSelect, selectBuilt, boosterUp)
	return openPack ~= nil and atSelect == true and not selectBuilt and not boosterUp
end

-- PURE. The native stake index (G.GAME.stake, an index into G.P_CENTER_POOLS.Stake) of the stake the SERVER's run is on, from the
-- view's stakeKey (the Stake enum name: WHITE ... GOLD, PLANET, SPECTRAL, SPECTRAL_PLUS -> center key "stake_<lower>"). nil when the
-- view names none or the pool has no such center (native keeps what it built). An taken in run (matchStart, resume) starts native on
-- stake 1, so the chip on the select screen (UI_definitions.lua:1504 get_stake_sprite(G.GAME.stake)) wore White Stake.
function M.native_stake(stakeKey, pool)
	if type(stakeKey) ~= "string" or stakeKey == "" or type(pool) ~= "table" then return nil end
	local want = "stake_" .. stakeKey:lower()
	for i, center in ipairs(pool) do
		if type(center) == "table" and center.key == want then return i end
	end
	return nil
end

-- The stake an taken in run (matchStart, resume) starts native on: the server's (view.stakeKey), else 1. Native then builds every
-- stake-reading piece (the round HUD chip create_UIBox_HUD_blind, the select screen, cash out) from one value; a later write of
-- G.GAME.stake missed what start_run had already built (the round chip wore White on a Gold match).
function F.take_update_stake(v)
	local g = rawget(_G, "G")
	return M.native_stake(type(v) == "table" and v.stakeKey or nil, g and g.P_CENTER_POOLS and g.P_CENTER_POOLS.Stake) or 1
end

-- Set when the run-start pack was opened ahead of the select screen: native then returns to BLIND_SELECT with
-- STATE_COMPLETE already true (the pack's own update set it, game.lua:3447-3448) and no G.blind_select, so the select
-- screen would never be built; Game:update_blind_select re-arms the one-shot build (game.lua:3262) once. Reset on leave.
local run_pack_first = false

-- The select screen's build step (lib/hooks/blind.lua update_blind_select) asks once: true = the run-start pack displaced the build.
function F.run_pack_first_take()
	if not run_pack_first then return false end
	run_pack_first = false
	return true
end

-- THE run-open ante writer (relink and run start share it; D6a2): native's fresh-run ante is replaced by the VIEW's, in whatever phase
-- the run opens. A run being opened has no ease to play, so this is a plain write; the eased follows (shop ante_follow, the round-end
-- scene) are the only writers once the run is open.
function F.write_server_run_ante(view)
	local rr = G and G.GAME and G.GAME.round_resets
	if rr and type(view) == "table" and type(view.ante) == "number" then rr.ante = view.ante; rr.blind_ante = view.ante end
end

function F.arm_run_start_pack(view, atRunStart)
	if not (view and view.openPack and view.phase == "BLIND_SELECT") then return false end
	F.logln("run start: the server opened a " .. tostring(view.openPack.kind) .. " pack -> opening it natively")
	if atRunStart and M.run_start_pack_first(view.openPack, at_state("BLIND_SELECT"), G and G.blind_select, G and G.booster_pack) then
		-- Card:open -> state_events pack state before update_blind_select builds anything (button_callbacks.lua:2179-2186,
		-- card.lua:1681-1707); the pack's update eases its own background (game.lua:3443+).
		local ok, opened = pcall(F.open_tag_pack_now)
		run_pack_first = ok and opened == true
	end
	pcall(F.fix_screen_tag_pack)
	-- the held tags the server named (the other packs of a chain) are drawn now, not left for a fix the screen after the reply at the first pick
	pcall(F.fix_screen_tags_to_server)
	return true
end

-- RANKED REWORKS: while the server's view says jokerVariant == "multiplayer", each changed joker (the
-- generated `differs` table, kind "changed": ranked text, rarity, cost) wears its ranked badge / cost / description, then the vanilla
-- values return when the view says "default" or the competitive session is left. Only S.VIEW.jokerVariant decides
-- (native G.* is a render target, never a decision input); G.P_CENTERS[key].rarity/.cost (the badge reads
-- center.rarity, UI_definitions.lua:1089) and G.localization.descriptions.Joker[key] are WRITTEN, never read to decide.
-- The info box reads text_parsed, which vanilla builds once in init_localization (misc_functions.lua:1558-1561) from
-- .text; Steamodded only copies loc_txt into .text (utils.lua:181 SMODS.process_loc_text), so apply re-parses the
-- line(s) with loc_parse_string (misc_functions.lua:1634) and restore puts the saved vanilla tables back.
-- Idempotent both ways; module-private saved state resets through ctx.on_leave.
local RARITY_N = { COMMON = 1, UNCOMMON = 2, RARE = 3, LEGENDARY = 4 } --@wrap
local reworks_saved = nil -- key -> { rarity, cost, text, text_parsed } of the vanilla values while a patch is live --@wrap

local function restore_reworks()
	if not reworks_saved then return end
	local saved = reworks_saved
	reworks_saved = nil
	local n = 0
	for key, v in pairs(saved) do
		local center = G.P_CENTERS and G.P_CENTERS[key]
		if center then center.rarity, center.cost = v.rarity, v.cost end
		local loc = G.localization and G.localization.descriptions and G.localization.descriptions.Joker
		local entry = loc and loc[key]
		if entry then entry.text, entry.text_parsed = v.text, v.text_parsed end
		n = n + 1
	end
	F.logln("reworks: restored vanilla rarity/cost/text for " .. n .. " joker(s)")
end

function F.write_server_reworks(view)
	pcall(function()
		view = view or S.VIEW
		-- ONE lookup (messages.differs, shared with the joker description's vanilla-looks-like copy decision and the Balanced sticker): ranked view
		-- only, a match with an unknown ruleset name shows vanilla, a named ruleset reads its own table (standard: Turtle Bean and
		-- Seltzer have no entry, they stay vanilla). Only a CHANGED JOKER is patched: the table also holds our own jokers, the
		-- unavailable ones and the changed non-joker cards, none of which has a native joker center to rewrite.
		local active = ctx.content.differs(view, S.RULESET, S.MATCH)
		if not active then
			if not (view and view.jokerVariant == "multiplayer") then return restore_reworks() end
			return
		end
		if reworks_saved or not (G and G.P_CENTERS) then return end
		local saved, n = {}, 0
		reworks_saved = saved -- assigned first: a partial apply can never save patched values as vanilla
		local loc = G.localization and G.localization.descriptions and G.localization.descriptions.Joker
		for key, r in pairs(active) do
			local center = key:sub(1, 2) == "j_" and messages.is_changed(active, key) and G.P_CENTERS[key] or nil
			if center then
				local entry = loc and loc[key]
				saved[key] = { rarity = center.rarity, cost = center.cost, -- saved before any write to this key
					text = entry and entry.text, text_parsed = entry and entry.text_parsed }
				local done = pcall(function()
					center.rarity = RARITY_N[r.rarity] or center.rarity
					center.cost = r.cost or center.cost
					if entry and r.text then
						local lines = messages.loc_lines(r.text) -- one entry per wrapped line, like a registered joker
						local parsed = messages.loc_parsed(lines, rawget(_G, "loc_parse_string"))
						if parsed then entry.text, entry.text_parsed = lines, parsed end -- both or neither: the box reads the parsed one
					end
				end)
				if done then n = n + 1 end
			end
		end
		F.logln("reworks: ranked run -> applied ranked rarity/cost/text to " .. n .. " joker(s)")
	end)
end
ServerDriven.register("run.opening_state", { kind = "write_server_value", target = "G.GAME.dollars; G.jokers (run start)",
	desc = "the opening view's bankroll and owned jokers (a staged Lab / dev scenario; a deck's start bankroll) reach native when the run opens, not by a later fix the screen after the reply" })
-- F.write_server_opening_state(view): the server's newRun view can carry state native's own start_run did not build -- a staged scenario's dollars
-- and jokers, a deck's start bankroll. Write the VIEW's money and render its joker row now, before the select screen and the first step,
-- (j_burglar native 0 jokers vs view 2 at step 1). A fill from server from the view
-- (nothing is read from native to decide), idempotent. The row writers ask the live-run predicate (online, or a live competitive run), so nothing is raised.
function F.write_server_opening_state(view)
	if type(view) ~= "table" or not (G and G.GAME) then return end
	-- the ante, in EVERY phase the run can open in (a staged Lab / dev run opens in the shop at ante 2; native's fresh run is at 1)
	F.write_server_run_ante(view)
	-- The run start's native deciders are off in a competitive run (lovely/run.toml run.start_*), and each field they would have rolled keeps a
	-- neutral value until the opening view is taken in. This fill is the ONE writer of each, from this view and nothing native:
	--   Idol / Mail-In / Ancient / Castle targets   F.render_target_slots(view) (the joker rows' target.nativeSlot)
	--   the boss and the two skip tags              blind_select.write_server_offers, in EVERY phase (below; render/blind_select.lua)
	--   the first shop's voucher                    the shop arrival lays the shelf from the view's row (shop.arrive), never current_round.voucher
	--   the deck's faces and order                  the view's deck (site 11, a later leaf), the Erratic flag and the start shuffle are off
	F.render_target_slots(view) -- sync.lua's writer (a module rig that loads run.lua alone stubs it)
	-- the boss and the two skip tags, whatever phase the run opens in: a run adopted into a live blind (a relaunch, a reconnect) never builds
	-- the select screen, and the run-info Blinds tab reads these tables all the same; the select screen's own fill (take_update, below) writes
	-- them again from the same view with the same writer
	local bs = F.render and F.render.blind_select
	if bs and bs.write_server_offers then bs.write_server_offers(view) end
	if type(view.money) == "number" then
		G.GAME.dollars = view.money
		ServerDriven.hit("run.opening_state")
	end
	-- the hands and discards on the select screen: the deck's own (a Triple Blue opens with 7), where native's fresh run has its own idea
	--   CLASS: the counts were taken from the server only when a blind started, so the select screen showed native's until then
	if view.phase == "BLIND_SELECT" and G.GAME.round_resets then
		local cur = G.GAME.current_round or {}
		G.GAME.current_round = cur
		if type(view.handsLeft) == "number" then G.GAME.round_resets.hands, cur.hands_left = view.handsLeft, view.handsLeft end
		if type(view.discardsLeft) == "number" then G.GAME.round_resets.discards, cur.discards_left = view.discardsLeft, view.discardsLeft end
	end
	-- the joker and consumable rows: the rows renderer is their one writer; it asks S.ONLINE
	-- (ONLINE is raised when the run opens or is adopted, before the select screen is built; the first Select links the game's screens)
	local rows = F.render and F.render.rows
	-- the slot limits ride the same fill from server: the deck-start vouchers (Overstock, Crystal Ball) no longer run natively (lovely/run.toml run.start_voucher)
	local has_slots = type(view.jokerSlots) == "number" or type(view.consumableSlots) == "number" or type(view.shopSlots) == "number"
	if rows and rows.apply and (has_slots or (type(view.jokers) == "table" and #view.jokers > 0) or (type(view.consumables) == "table" and #view.consumables > 0)) then
		local okr, err = pcall(rows.apply, view)
		if not okr then F.logln("write_server_opening_state: row render failed: " .. tostring(err)) end
		ServerDriven.hit("run.opening_state")
	end
	-- the held-tag row, the same way (D6fix B): a staged run opens holding tags (a Lab / dev scenario's `tags`, a deck's start tag), and no
	-- apply_server_writes runs before the first Select links the game's screens, so the row writer (lib/render/tags.lua, gated on the live-run predicate like the rows) had not
	-- drawn them when the first idle check compared the row with view.heldTags
	local tags = F.render and F.render.tags
	if tags and tags.take_update and type(view.heldTags) == "table" and #view.heldTags > 0 then
		local okr, err = pcall(tags.take_update, view)
		if not okr then F.logln("write_server_opening_state: tag row render failed: " .. tostring(err)) end
		ServerDriven.hit("run.opening_state")
	end
	-- the select screen's tables (blind on deck, panel states, boss, tags), the same way: the screen is built after this fill from server, and a
	-- staged run that opens at the Big or Boss blind must not be built from native's fresh-run Small (the renderer gates on the live-run predicate)
	if bs and bs.take_update and type(view.blindSelect) == "table" then
		-- no flag raise: the select renderer's ownership is its own live-run predicate (RUN_LIVE and COMPETITIVE, set before this fill)
		local okr, err = pcall(bs.take_update, view)
		if not okr then F.logln("write_server_opening_state: blind select fill from server failed: " .. tostring(err)) end
		ServerDriven.hit("run.opening_state")
	end
end

ctx.on_leave(function() --@wrap
	pcall(restore_reworks)
	run_start, press_open = nil, nil -- a run start in flight belongs to the run being left
	pile_built, pile_refused, pile_fill = false, false, nil
	run_pack_first = false
	F.set_run_lock(false)
end) --@wrap

-- The native cash-out body is about to run for a press the mod let through (the roundend.cash_out gate calls this on its way into
-- the body, lovely/roundend.toml): the press is taken off the button here. It is what the body itself does first while the eval is up
-- (button_callbacks.lua:2915), done one step earlier: ahead of any guard another mod put at the top of that body.
--   CLASS: state set by an attempt and cleared only by its success. A cash-out the server refuses never reaches the line that clears
--   it, so a guard that reads it ("already cashing out, and this press still has its button") turned away every later press, and the
--   run stood on the eval screen for good. The mod cannot clear another mod's state; it makes the stale state unable to stop the body.
function F.cash_press_taken(e)
	if G and G.round_eval and type(e) == "table" and type(e.config) == "table" then e.config.button = nil end
end

function M.install() --@wrap
	-- The run setup screen (G.UIDEF.run_setup), asked at its head (lovely/menu.toml menu.run_setup, the one place the screen is built, so
	-- every opener gets it: Competitive > Solo Run, the Lab pick, in-run Options > New Run, the win and game-over New Run). nil = native's
	-- own screen (offline, untouched); while competitive, the New Run tab only (M.run_setup_new_run_only).
	-- (S.COMPETITIVE, not "a live run": in a lobby that is not yet competitive an offline challenge never reaches the server, and the press
	-- refuses a Challenge whenever competitive is on, so a screen built a moment early cannot start one.)
	BB.run_setup = function(from_game_over)
		if S.COMPETITIVE ~= true then return nil end
		return M.run_setup_new_run_only(from_game_over)
	end
	-- the Run Info gate's question (lovely/run.toml run.run_info_wait): until the newRun reply is in, the run-info tabs have nothing to read
	BB.run_start_pending = F.run_start_pending
	-- The New Run press's queued start_run event waits for its press's reply (lovely/menu.toml menu.start_run_hold): the event answers `true` to
	-- stay queued. The press is the one the event's args table carries (args.slatro_press, written at the press, which is when the event
	-- closes over it): a newer press's state never decides an older event. The reply itself is pumped per frame (BB.tick, before the event
	-- queue updates), never through the held queue.
	local function hold_caps()
		local L = ctx.Link
		return { reply = ((L and L.REPLY_TIMEOUT) or HOLD_REPLY_FALLBACK) + HOLD_REPLY_MARGIN, connect = HOLD_CONNECT_CAP }
	end
	BB.run_start_hold = function(args)
		return M.start_hold(type(args) == "table" and args.slatro_press or nil, press_open, run_start, F.link_clock(), hold_caps())
	end
	-- The screen wipe's curtain stands still while that hold lasts (lovely/menu.toml menu.wipe_hold, asked in Particles:move for the wipe's own
	-- particle system only). Same hold, same caps, same clock as the event above, asked of the CURRENT press: the wipe belongs to the latest
	-- press (G.FUNCS.start_run clears the queue and wipes again), and the caps free it, so the curtain can never stand for good.
	BB.wipe_step = function(particles, dt)
		if press_open == nil then return dt end -- no start press in flight: nothing can be held (every offline wipe ends here)
		local age = 0
		for _, p in ipairs(particles.particles or {}) do
			if type(p.age) == "number" and p.age > age then age = p.age end
		end
		local held = M.start_hold(press_open, press_open, run_start, F.link_clock(), hold_caps())
		return M.wipe_step(held, age, particles.lifespan, dt)
	end
	-- The deck-build gate (lovely/run.toml run.deck_build), asked at the head of vanilla's deck build in Game:start_run: true = the mod owns
	-- the deck (the protos, the Erratic roll, the sort and card_from_control are skipped), false = vanilla's lines run.
	BB.run_deck_build = function(game, args)
		local plan, n, kind = M.deck_build_plan(S.COMPETITIVE == true, S.TAKE_UPDATE_RUN and true or false, args,
			type(args) == "table" and args.slatro_press or nil, run_start, S.VIEW)
		if plan == "vanilla" then return false end
		pile_built, pile_refused, pile_fill = false, false, nil
		if plan == "refused" then
			pile_refused = { why = n, kind = kind } -- (the plain reason the player is shown)
			if kind == "divergence" then log.warn("DIVERGENCE run start: " .. tostring(n) .. " -> the run is refused, never a native deck") end
			F.logln("run start: no draw pile to build (" .. tostring(n) .. ")")
			return true
		end
		if plan == "none" then
			pile_fill = "none"
			log.warn("DIVERGENCE run start: a competitive start with no press and no taken in run: no pile is built; the opening view fills it")
		elseif plan == "late" then
			pile_fill = "late"
			F.logln("run start: the press's send waits behind a busy line: the pile is filled from its answer")
		elseif plan == "pile" then
			local made = F.render.renderer.build_pile(n)
			pile_built = made == n
			if game and game.GAME then game.GAME.starting_deck_size = made end -- the view's count (vanilla's next line counts the same cards)
			F.logln("run start: draw pile built from the " .. (S.TAKE_UPDATE_RUN and "taken in run" or "press reply") .. ": " .. made .. " of " .. n .. " cards")
		end
		return true
	end
	-- 0) start_run (the New Run "Play", deck/stake chosen): OPEN the server run NOW, so it's live at
	-- BLIND_SELECT before the first blind. This is the correct go online point -- lazily going online at the first
	-- select_blind left the server behind (fresh run at Small=300, first-blind skip did nothing). Native
	-- Game:start_run initializes G.GAME (deck/stake/seed + first blind select); we then newRun with them.
	-- the gate is a FORK gate (open shape: a competitive run opens before it is online), the first statement of SMODS's
	-- Game:start_run (upstream Steamodded src/utils.lua), so native_run is the whole SMODS body (vanilla + SMODS's tail). This add-on's logic runs
	-- after the tail, exactly as the old Lua wrap (installed after SMODS, outside its wrapper) did; test/update_taken_deck_start_spec.lua pins it.
	do
		-- The run start's native deciders are off in a competitive run (lovely/run.toml run.start_*), so a run the server did not open has no
		-- boss, no tags, no voucher: native's select screen would be built from nothing. Such a run is LEFT, the way every other exit from a
		-- competitive session is (F.leave_competitive, then the main menu -- match_actions.lua leave_to_menu); native's roll is never the
		-- fallback. STATE_COMPLETE is native's own "the screen is built" flag (Game:update_blind_select builds only without it): it is set first
		-- so the frames between this call and the menu's wipe build nothing.
		--   CLASS: a competitive run standing with no view (its reads of server-written fields hit the neutral values the patches left).
		local function leave_unopened_run()
			if G then G.STATE_COMPLETE = true end
			local watching = S.WATCH
			F.leave_competitive()
			if not watching then pcall(function() G.FUNCS.go_to_menu() end) end -- (a watch's leave is its close, which reaches the menu itself)
		end

		-- The run-start patches' markers (lovely_check RUNTIME_IDS) sit in Game:start_run / Back:apply_to_run: a run start that has just been
		-- taken in has passed them all, so a missing one means the patch did not apply (another mod changed the text) and is said, not run past.
		local function report_start_markers()
			local chk = ctx.load_lib("lib/lovely_check.lua")
			local seen = {}
			-- (a saved run is refused before native runs while competitive, M.local_start_refusal, so this is always a fresh-build start)
			for _, id in ipairs(chk.start_seen_ids(false)) do seen[id] = true end
			local missing = chk.runtime_missing(rawget(_G, "BBR_LOVELY"), seen, F.lovely_rt_done)
			for id in pairs(seen) do F.lovely_rt_done[id] = true end
			local msg = chk.message(missing)
			if msg then F.logln(msg); F.popup(msg, G.C.RED, 12) end
		end

		-- A run start the server did not open: say why, then leave (leave_unopened_run). `po` = the press record whose start this ends (nil when
		-- the caller already ended it). `why` = the plain reason every caller passes ("no answer in time", "replaced by a newer start", the
		-- server's own error text, ...), shown in the notice and the log; BUSY and STALE are answers with their own words.
		local function refuse_start(po, why, kind)
			if po then F.end_run_start(po.tok) end
			why = (type(why) == "string" and why ~= "") and why or "no answer"
			if why == BUSY then
				F.logln("run start: the line is busy (" .. why .. ") -> not opened")
				F.wait_notice()
			elseif why == STALE then
				F.logln("run start: the press's answer was for another run (" .. why .. ") -> not opened")
			elseif kind then -- a start that was replaced, or an answer with no deck: the link is not what failed
				F.logln("run start: refused (" .. why .. ") -> not opened")
				F.popup("RUN NOT OPENED \226\128\148 " .. why, G.C.RED)
			else
				F.logln("run start: server UNREACHABLE (" .. why .. ") -> NOT server-driven.")
				F.popup("NOT CONNECTED \226\128\148 " .. why, G.C.RED)
			end
			leave_unopened_run()
		end

		-- The deck the run starts with, when the deck-build gate did not build the pile from a count (a start whose press found the line busy,
		-- a fallback start with no press, a build that came up short): the pile is filled from this opening view and starting_deck_size is its
		-- count. A late fill after a busy press is expected and said plainly; any other is a DIVERGENCE (the normal start builds the pile from
		-- the count at the one line, before any view is taken in). Returns false when the view has no deck to fill from (the caller refuses).
		local function settle_pile(v)
			local built, fill = pile_built, pile_fill
			pile_built, pile_fill = false, nil
			if built then return true end
			local n = deck_count(v)
			if n < 1 then
				-- (a start with no press was already said by the gate: one DIVERGENCE per start; refuse_start logs the refusal itself)
				if fill ~= "none" then log.warn("DIVERGENCE run start: the opening view carries no deck -> the run is refused, never a native deck") end
				return false
			end
			-- (a late fill is expected, and a start with no press was already said by the gate: one DIVERGENCE per cause)
			if fill == "late" then F.logln("run start: the pile is filled to " .. n .. " from the opening view (the press's send was queued)")
			elseif fill == "none" then F.logln("run start: the pile is filled to " .. n .. " from the opening view (a start with no press)")
			else log.warn("DIVERGENCE run start: the draw pile was not built from a count -> filled to " .. n .. " from the opening view") end
			if G and G.GAME then G.GAME.starting_deck_size = n end
			pcall(function() F.render.renderer.sync_pile(v) end)
			return true
		end

		-- The server's answer to the run start, applied once native's Game:start_run has built the new G.GAME. Called by the reply's
		-- continuation (the action step) or, when the reply came in first, by the start_run add-on.
		local function apply_open(tok, v, err, kind)
			if run_start ~= tok then return end -- left / restarted since: not ours any more
			F.end_run_start(tok)
			if v then
				F.view_clear(); F.view_take_update(v); S.RUN_LIVE, S.ONLINE = true, true -- the run is the server's from this reply on
				if not settle_pile(v) then refuse_start(nil, "the answer carries no deck", "divergence"); return end
				if F.resume_mark then F.resume_mark("solo") end -- a relaunch finds this run again (lib/resume.lua)
				F.logln("RUN STARTED: server run open at blind-select (ruleset=" ..
					tostring(S.PENDING_RUN and S.PENDING_RUN.ruleset) .. ").")
				log.dev("BLIND", "run start: server phase=" .. tostring(v and v.phase) ..
					" requirement=" .. tostring(v and v.requirement))
				-- The deck's start consumables (Orange: 2 Hanged Man, Magic: 2 Fool) ride on this first view; native's own deferred
				-- block is off in a competitive run (lovely/run.toml run.deck_start_consumables), so this fill from server is the one writer.
				local okw, werr = pcall(F.write_server_opening_state, v) -- the staged / deck-start bankroll and jokers, from the same view
				if not okw then F.logln("run start: the opening fill failed: " .. tostring(werr)) end
				report_start_markers()
				F.arm_run_start_pack(v, true)
			elseif err ~= STALE then
				refuse_start(nil, err, kind)
			end
		end

		-- The New Run press's choice: THE ONE place that decides which deck and stake the run starts on. It follows the order of the fork's
		-- Game:start_run (Steamodded lovely/run_select.toml: args.deck_choice.name, then the viewed deck -- never on a Restart, which
		-- clears it, button_callbacks.lua:2960 --, then the selected deck, then the Red Deck; stake = args.stake_choice, args.stake, 1), the
		-- add-on writes the answer back into args (args.deck_choice / args.stake_choice, which native reads FIRST), so the newRun and native's
		-- build read one value; the seed is args.seed (native seeds the run from it, game.lua:2163), else the pending run's.
		-- nil = a press the press-time send does not cover (a deck name no center carries; a Challenge and a saved run are refused before this):
		-- the start_run add-on sends as before.
		local function run_choice(e, args)
			if type(args) ~= "table" then return nil end
			local by_name = rawget(_G, "get_deck_from_name") -- native's own name -> center lookup (common_events.lua:1895)
			if type(by_name) ~= "function" then return nil end
			local gg = G and G.GAME
			local restart = e and e.config and e.config.id == "restart_button"
			local name = (type(args.deck_choice) == "table" and args.deck_choice.name)
				or (not restart and gg and gg.viewed_back and gg.viewed_back.name)
				or (gg and gg.selected_back and gg.selected_back.name) or "Red Deck"
			local center = by_name(name)
			local key = center and center.key
			if type(key) ~= "string" then return nil end
			local seed = type(args.seed) == "string" and args.seed ~= "" and args.seed or nil
			return { deck = key, name = name, stake = tonumber(args.stake_choice) or tonumber(args.stake) or 1, seed = seed }
		end

		-- The newRun's options: the pending run's, with the press's choice. The survive mark is a function asked when the record is SENT:
		-- only a send that leaves before Game:start_run runs outlives its stage change.
		local function press_params(choice, po)
			local o = {}
			for k, v in pairs(S.PENDING_RUN or {}) do o[k] = v end
			o.deck, o.stake = choice.deck, choice.stake
			if choice.seed then o.seed = choice.seed end
			-- (asked at the moment the record is SENT: that moment starts the hold's reply cap, so a connect still being made is not counted)
			o.survive_start_run = function()
				if not po.ran then po.sent_at = po.sent_at or F.link_clock() end
				return not po.ran
			end
			o.guard = function() return run_start == po.tok end -- (a send after start_run may queue on a busy line while this start is pending)
			po.params = o -- the ONE unsent record: start_run rewrites it from native's built run, newrun_extra reads it when it is SENT
			return o
		end

		-- What native built, against what was sent: false when the run is not on the deck / stake the newRun asked for.
		local function built_as_sent(choice)
			local gg = G and G.GAME
			local center = gg and gg.selected_back and gg.selected_back.effect and gg.selected_back.effect.center
			return center ~= nil and center.key == choice.deck and gg.stake == choice.stake
		end

		-- the newRun goes out at the PRESS (vanilla's G.FUNCS.start_run, lovely/menu.toml menu.funcs_start_run), so its
		-- reply is in (or on its way) while native wipes to the run; the start_run add-on below takes in it. The select screen still waits for
		-- it (update_blind_select): a slow link holds the build, it never builds from native's data.
		BB.round_add_on("funcs_start_run", function(_, e, args)
			if not S.COMPETITIVE then return BB.PASS end
			-- A start the server run does not take (a Challenge, a saved run) is refused HERE, the earliest moment, by the one decision the
			-- start_run add-on and the deck-build gate ask too (M.local_start_refusal): nothing is sent, no deck is built, the run is not
			-- live, no view is applied. true = the press is swallowed (native's pause + wipe never starts); the player lands on the menu.
			-- It runs BEFORE the taken-in-run early-out below: a start made while a taken in run is waiting is refused just the same.
			local why, kind = M.local_start_refusal(true, args)
			if why then
				F.logln("run start: " .. why .. " -> refused, nothing sent")
				refuse_start(nil, why, kind)
				return true
			end
			if S.TAKE_UPDATE_RUN then return BB.PASS end
			-- ONE press in flight: until Game:start_run has run, a second press is the same press (native's pause + wipe is already under
			-- way and its start_run event is already queued), so it is swallowed -- never a second record, a second start_run event, or a
			-- reply cancelled as stale by the second press's run_start.
			local flying = press_open
			if flying and run_start == flying.tok then return true end
			local choice = run_choice(e, args)
			if not choice then return BB.PASS end
			args.deck_choice, args.stake_choice = { name = choice.name }, choice.stake -- native reads the very choice that is sent
			local tok = {}
			local po = { tok = tok, game0 = G and G.GAME, ran = false, choice = choice, t0 = F.link_clock() }
			local params = press_params(choice, po)
			press_open = po
			args.slatro_press = po -- the queued start_run event closes over args: it holds and builds for THIS press, never a newer one's
			run_start = tok
			F.set_run_lock(true)
			F.start_run_async(function(v, err, kind)
				if run_start ~= tok then return end
				if po.ran then apply_open(tok, v, err, kind)
				elseif err == BUSY and not v then po.busy = true -- nothing went out (the line is busy): no hold; start_run sends it, queued
				elseif po.reply == nil then po.reply = { v = v, err = err, kind = kind } end -- the first answer stands: the held start_run reads it once
			end, function()
				local game = G and G.GAME
				return run_start == tok and S.COMPETITIVE == true and game == (po.ran and po.game_run or po.game0)
			end, params)
			return BB.PASS
		end)

		BB.round_add_on("start_run", function(native_run, self, args)
			-- A start queued by a taken-in game (take_update_*) carries that game's token. When the flag no longer holds it, the game was left or
			-- replaced by a newer one: the start does nothing (the leaver reaches the menu itself; a newer game's own start follows).
			local take = type(args) == "table" and args.slatro_take or nil
			if take ~= nil and S.TAKE_UPDATE_RUN ~= take then
				F.logln("run start: the game this start was queued for is gone -> nothing started")
				return
			end
			local po = (type(args) == "table" and args.slatro_press) or press_open -- the press THIS start_run was queued for
			-- A start the server run does not take (a Challenge, a saved run: M.local_start_refusal) never reaches native: not a deck, not a
			-- G.GAME, not a flag. A start that did not come through the press add-on (a direct Game:start_run) is stopped here, the press
			-- add-on having refused the pressed ones already. Nothing is sent; the press it was queued for, if any, is closed.
			local why, kind = M.local_start_refusal(S.COMPETITIVE == true, args)
			if why then
				if press_open == po then press_open = nil end
				F.logln("run start: " .. why .. " -> refused before native ran, nothing sent")
				refuse_start(po, why, kind)
				return
			end
			local ret = native_run(self, args) -- native builds the run (deck/stake/seed, first blind select)
			local pressed = po -- (po is nilled below when the press is no longer this start's; the refusal still names it)
			if press_open == po then press_open = nil end
			-- the deck-build gate's answer for this start_run: no deck to build the pile from (it built nothing and said the plain reason)
			local refused = pile_refused
			pile_refused = false
			local resend = false -- the press's record was on the line for the WRONG run and is gone: one fresh newRun, from po.params
			if po and run_start == po.tok then
				po.ran, po.game_run = true, G and G.GAME
				if built_as_sent(po.choice) then
					F.action_start_run_began() -- the press-time newRun record outlives this one stage/run change
				else
					-- native built another deck / stake than the newRun carried (a native that does not read args.deck_choice /
					-- stake_choice): never silent. The press's ONE record is REWRITTEN from the run native built: a record that has not
					-- left yet (the connect is still pending) goes out carrying native's deck / stake when it does (newrun_extra reads
					-- po.params at send time), one already on the line is dropped and re-sent once from the same options. The seed is
					-- the one native seeded from (args.seed), which po.params already carries.
					local gg = G and G.GAME
					local c = gg and gg.selected_back and gg.selected_back.effect and gg.selected_back.effect.center
					F.logln("RUN CHOICE MISMATCH: newRun sent deck=" .. tostring(po.choice.deck) .. " stake=" .. tostring(po.choice.stake) ..
						", native built deck=" .. tostring(c and c.key) .. " stake=" .. tostring(gg and gg.stake) .. " -> newRun carries native's run")
					log.warn("run start: the press-time newRun does not match native's run; carrying native's")
					po.params.deck, po.params.stake = c and c.key, gg and gg.stake
					local dropped = F.action_start_run_began(false, true) == true
					local stale = po.reply ~= nil -- any answer to the pressed choice (a view, a refusal) is for the wrong run
					if stale then po.reply = nil end
					pile_built = false -- the pile was counted from that answer: the fresh one's opening fill sets it right (settle_pile)
					resend = dropped or stale
				end
			else
				po = nil
			end
			-- record the in-game pairs() order of G.GAME.hands once per run (the To Do List pool order, card.lua:313-321)
			-- so it can be compared with the recorded vanilla order. Render-only: logged, never decided on.
			pcall(function()
				local keys = {}
				for k in pairs(G.GAME.hands) do keys[#keys + 1] = tostring(k) end
				log.debug("G.GAME.hands pairs() order: " .. table.concat(keys, " | "))
			end)
			-- MODE SPLIT: only a COMPETITIVE-opted run goes online the server. Vanilla Play = fully native
			-- (no socket, no popup, no state).
			if S.COMPETITIVE and S.TAKE_UPDATE_RUN and refused then
				-- a taken in run whose view names no deck (the gate built nothing, the DIVERGENCE is logged): left, never given a native deck
				S.TAKE_UPDATE_RUN = false
				run_start = nil; F.set_run_lock(false)
				pcall(refuse_start, nil, refused.why, refused.kind)
			elseif S.COMPETITIVE and S.TAKE_UPDATE_RUN then
				-- MATCH ADOPTION: the server already built our run (matchStart carried its view, at
				-- BLIND_SELECT). Keep the connection + VIEW; ONLINE was raised at the adoption, the first Select links the game's screens.
				S.TAKE_UPDATE_RUN = false
				pcall(F.clear_round_end) -- a dead run's stream may not keep a card held (every hold released)
				run_start = nil; F.set_run_lock(false) -- the taken in run owns the screen: no earlier newRun may keep the select unbuilt
				F.logln("RUN UPDATE_TAKEN: playing the " .. (S.MATCH and ("match run (vs " .. tostring((messages.match_opponent(S.MATCH) or {}).name) .. ")") or "resumed solo run"))
				-- The drafted deck's starting bankroll (Yellow +$10 ...) is on the matchStart view; native started at
				-- its own deck's. A fill from server from the VIEW, before the select screen shows it.
				if S.VIEW and type(S.VIEW.money) == "number" and G.GAME then G.GAME.dollars = S.VIEW.money end
				-- Likewise its start consumables (Magic: 2 Fools) and vouchers (Crystal Ball, Telescope, Tarot/Planet Merchant ...):
				-- the row owners' fills from server from the VIEW.
				if S.VIEW then
					pcall(F.write_server_opening_state, S.VIEW) -- the start consumables / jokers rows, rendered by the rows renderer
					pcall(F.render_owned_vouchers, S.VIEW) -- adoption: ONLINE is already up
				end
				F.arm_run_start_pack(S.VIEW, true) -- a deck's run-start pack rides on the matchStart view too
				F.relink_begin(S.VIEW) -- a view that is already under way (relaunch mid-blind): fill from server the select screen / enter / block
			elseif S.COMPETITIVE then pcall(function()
				S.ONLINE, S.RUN_LIVE = false, false; F.view_clear()
				-- Async: the newRun goes out now, the reply lands in a later frame. Until then the select screen is
				-- not built (update_blind_select waits) and the input lock is held: no Select is clickable.
				if refused then
					-- the held start_run was released with no usable answer (an error, STALE, no connect, the start replaced, the cap, an answer
					-- with no deck): the deck-build gate built nothing, and a run with no deck is left, never given a native one. `refused` is
					-- the gate's plain reason, shown as it is. (A BUSY press is not refused: it sends below, queued, as it always did.)
					refuse_start(pressed, refused.why, refused.kind)
					return
				end
				if po then
					-- sent at the press: take in the answer that is already in (stepped now, after the resets above); one still on its way
					-- is applied by its continuation
					F.action_start_run_began(true)
					local r = po.reply
					po.reply = nil
					if not resend and not po.busy then
						if r then apply_open(po.tok, r.v, r.err, r.kind) end
						return
					end
					-- (its record was dropped for the wrong run, or the press found the line busy and sent nothing: the send below is the only
					-- one, from the press's own options, queued behind the busy line)
				end
				-- ONE record, from the press's own options (po.params; its survive mark answers false now that start_run has run). A line that
				-- is BUSY here (another action held) QUEUES the send (F.action QUEUE, guarded by this run start): the run start stays pending,
				-- the select build keeps waiting for the one reply, and the record leaves when the line frees.
				local tok, game0 = {}, G and G.GAME -- (a fresh token: the pressed record's own late reply must not match it)
				local p = po and po.params or {}
				if not po then for k, v in pairs(S.PENDING_RUN or {}) do p[k] = v end end
				p.guard = function() return run_start == tok end
				run_start = tok
				F.set_run_lock(true)
				F.start_run_async(function(v, err, kind) apply_open(tok, v, err, kind) end,
					function() return run_start == tok and S.COMPETITIVE == true and (G and G.GAME) == game0 end, p)
			end) end
			return ret
		end)
	end

	-- 5l) cash_out: drive the round cash-out amount from the SERVER (reward + interest), since money is
	-- added when the player clicks Cash Out. Set G.GAME.current_round.dollars before native eases it; with
	-- mid-blind money already rendering the server's pre-reward value, the ease lands on view.money. The
	-- shop snap is the exact backstop for any native end_round joker-$ remainder (none on a base run).
	-- lovely-w2 (lovely/roundend.toml roundend.cash_out): G.FUNCS.cash_out is gated at its header; this is the ADD-ON the gate's
	-- BB.cash_out runs while online. `_cashout` is the add-on's native_run: it runs the native body (the gate does not re-enter).
	-- Offline the gate is inert, exactly as F.render_money (an S.ONLINE guard) was in the old wrap.
	do
		BB.cash_press_taken = F.cash_press_taken -- the gate's second call (lovely/roundend.toml roundend.cash_out), on the way into the native body
		BB.round_add_on("cash_out", function(_cashout, e)
			-- Only a server that advertises the flag knows the cashOut action (an older one answers UNKNOWN_TYPE and would
			-- strand the player on this screen): server-vs-server, from the view's ActionsView.
			local a = S.VIEW and S.VIEW.actions
			if not (S.ONLINE and S.RUN_LIVE and type(a) == "table" and type(a.canCashOut) == "boolean") then
				F.render_money("cash_out") -- itemized server figures into current_round.dollars; native eases them in
				return BB.PASS -- the native body runs (its own return value is the call's)
			end
			-- Online: the server's cash-out (credit + the shop stock) happens on this action; native's cash-out runs only
			-- from the reply, so update_shop's first frame already sees the stocked VIEW.shop. A refusal leaves the player on
			-- the round-eval screen with the button active again.
			-- The win screen answers first: the server refuses every other action until Endless / End run (WIN_CHOICE_PENDING),
			-- so no cash-out goes out (and none of its money rendering runs) while the choice is open.
			if F.win_pending() then
				if e then e.disable_button = nil end
				if not F.win_screen_up() and not G.OVERLAY_MENU then F.raise_win_screen() end
				return
			end
			-- C6/M3: the match is decided (the view says matchOver, or the result is in), or inside a match the server says the cash-out
			-- is not open (the survivor of a pending death, waiting for the other side): send NOTHING -- the server would refuse and the
			-- stale button read as a bug. Show "waiting for opponent" or raise the result screen instead. Server word only (view + result).
			if (F.match_is_over and F.match_is_over()) or S.VIEW.matchOver == true or (S.MATCH ~= nil and a.canCashOut == false) then
				if e then e.disable_button = nil end
				if F.match_cashout_blocked then F.match_cashout_blocked() else F.popup("WAITING FOR OPPONENT", G.C.ORANGE) end
				return
			end
			local pre_view = S.VIEW -- the view the cash-out was sent against
			local opts = { e = e, label = "cash_out", still_valid = function() return at_state("ROUND_EVAL") end }
			F.action("cashOut", "", function(r)
				if not (r and r.accepted) then
					F.logln("cash_out REJECTED: " .. F.fail_log(r))
					F.popup("CAN'T CASH OUT: " .. string.upper(F.fail_text(r)), G.C.RED)
					if e then e.disable_button = nil end
					return
				end
				if r.view then F.view_take_update(r.view) end
				-- The reply stocks the shop, which is where the server spends a shop-start tag (Voucher, Foil, Coupon, D6 ...),
				-- pays an eval tag (Investment) and grants the Anaglyph Double Tag: render the tags row now so the spent tag
				-- triggers natively (active for the first shop tick / popped) instead of a later row fix the screen removing it.
				pcall(F.fix_screen_tags_to_server, r.view or S.VIEW, pre_view) -- the transition: the cash-out screen -> the reply
				F.render_money("cash_out") -- the reply's cashCredited (after the deck money cap) into current_round.dollars
				local res = _cashout(e)
				pcall(F.bb_sentinel) -- native's cash_out body eases the money in unmarked events
				-- the shop-entry stream (a shop-start tag's grant) plays behind native's cash-out; money stays native's own ease
				-- (render_money above), so the baseline is the view's money less the stream's DOLLARS entries
				F.voice_reply(r, r.view, pre_view, { native_eased = "cashOut", only_stream = true })
				return res
			end, opts)
		end)
	end
end --@wrap

return M --@wrap
end --@wrap
