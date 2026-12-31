-- The BB table's entry points (moved out of the bootstrap, cleanup-b): what the lovely patches and the SMODS-chunk patches call into. The bootstrap
-- creates the global BB and calls this chunk ONCE with (S, F, ServerDriven); it fills BB: the session answers (online / server_run /
-- session), the To Do List hand gate and the ability probe, the quiet SMODS proxy, and the ROUND dispatcher (BB.PASS, BB.NATIVE, BB.own,
-- BB.in_native, BB.round_add_on, one BB.<site> per patched native, the IDLE dispatch). S and F are read live, per call.
return function(S, F, ServerDriven)
	function BB.online() return S.ONLINE end
	-- deckcons (lovely/run.toml run.deck_start_consumables, run.start_voucher, run.start_vouchers): in a competitive run the rows renderer is the one writer of
	-- the deck's start consumables, slot limits and shop size, so native's deferred writes of them are off. ONLINE is not up yet when
	-- the deck's start events are queued, so the mode flag answers.
	function BB.server_run() return S.COMPETITIVE == true end
	-- offgate: "a Serverlatro session is live" = connected (S.ONLINE), in a competitive run (BB.server_run) or in a joined lobby (S.LOBBY). ONLINE is
	-- false in the lobby and at the first blind-select of a match or resume, so the game-speed rule (lovely/run.toml run.gamespeed) and the native unlock check gate (lovely/round.toml round.check_for_unlock) ask this.
	function BB.session() return (S.ONLINE and true) or S.COMPETITIVE == true or S.LOBBY ~= nil end
	-- ns-todo / ns-todo-live (lovely/to_do.toml, the patch right behind card.lua:317): the To Do List hand of a card
	-- the game's constructor builds. The patch asks this and a non-nil answer skips vanilla's pseudoseed('to_do') loop. The answer, in order:
	--   1. while the ability probe builds (BB.probe_card): one fixed hand every ruleset has (the probe's text swaps in the server's target anyway);
	--   2. any other build while a server run is live (S.ONLINE, or S.COMPETITIVE during a run start): the same fixed hand, so native never rolls
	--      a hand while the server owns the run. This is a switched-off roll, not a miss: the only such build is vanilla's own To Do List in the
	--      in-run Collection, where no server value exists by design;
	--   3. offline: nil, vanilla's loop runs unchanged (offline play, the title screen's 'false_to_do').
	-- Server jokers never enter card.lua's To Do block at all: every row is registered as j_srv_<name> with name = key (lib/joker_spec.lua passes
	-- no `name`, pinned by test/joker_spec_spec.lua; SMODS defaults it to the key), so `ability.name == 'To Do List'` never matches a row, shop,
	-- pack, Lab, end-screen or draft build.
	-- (the fixed hand is a chunk local table: this chunk is near its local budget, see F.BOOT above)
	local PROBING_CARD = false
	local TD = { fixed = "High Card" }
	ServerDriven.register("todo.hand", { kind = "turned_off", target = "Card:set_ability to_do_poker_hand",
		desc = "vanilla's To Do List roll (pseudoseed('to_do'), card.lua:438) is skipped while a server run is live; the hand is the fixed one" })
	function BB.to_do_hand()
		if PROBING_CARD then return TD.fixed end
		if S.ONLINE or S.COMPETITIVE == true then
			ServerDriven.hit("todo.hand")
			return TD.fixed
		end
		return nil
	end
	-- Runs build(...) as the probe's one constructor call; the flag is cleared after, on an error too, and restored if a probe nests.
	function BB.probe_card(build, ...)
		local saved = PROBING_CARD
		PROBING_CARD = true
		local ok, a = pcall(build, ...)
		PROBING_CARD = saved
		if not ok then error(a, 0) end
		return a
	end
	-- the no-op and the SMODS proxy (calculate_context / trigger_effects off) a lovely header shadows while online, built ONCE so the
	-- per-call gate allocates nothing (lovely/shop.toml shop.buy_from_shop). A non-table SMODS is handed back unchanged.
	BB.OFF = function() end
	local NO_FLAGS = {} -- trigger_effects' answer is a flags table a caller reads (vanilla play_cards_from_highlighted: flags.remove_from_hand); read-only, shared
	local function quiet_effects() return NO_FLAGS end
	local QUIET_SMODS = {}
	function BB.quiet_smods(real)
		if type(real) ~= "table" then return real end
		local q = QUIET_SMODS[real]
		if not q then q = setmetatable({ calculate_context = BB.OFF, trigger_effects = quiet_effects }, { __index = real }); QUIET_SMODS[real] = q end
		return q
	end

	-- The round handlers (lovely/round.toml). Each patch sits at the header of ONE native round function and calls the ONE
	-- BB.<site> below with (the running native function, its arguments), only while BB.online(). A handler answers with BB.PASS (fall
	-- through to the native body that follows the patch) or with the call's own result (the native is replaced). The handler runs the ADD-ONS
	-- the modules registered for the site (BB.round_add_on, at frame 200 -- before that a site always passes), outermost (registered last: the
	-- renderer) first, each add-on `fn(native_run, ...)` answering BB.PASS to defer to the next inner one. native_run(...) runs the native body
	-- (the passed function, a re-entry of the patch passes by construction: IN_NATIVE) for a add-on that wraps native rather than replaces it.
	BB.PASS = setmetatable({}, { __tostring = function() return "BB.PASS" end })
	-- BB.NATIVE.<site>: the patched native function itself, cached by the patch's first call (BB.own) so the per-frame sites never run
	-- debug.getinfo twice. CUR_NATIVE is the native of the dispatch in flight; native_run (one per site, built once) runs it. Nothing is
	-- allocated on the PASS path (no closure, no table).
	BB.NATIVE = {}
	function BB.own(site, fn) BB.NATIVE[site] = fn; return fn end
	local ROUND_ADD_ONS, IN_NATIVE, CUR_NATIVE, NATIVE_RUN = {}, {}, {}, {}
	-- true while the dispatcher's native_run of `site` is on the stack (a add-on chose to run the native body): the nested head of a native
	-- that body calls (Card:sell_card under G.FUNCS.sell_card) reads it to let that body through
	function BB.in_native(site) return IN_NATIVE[site] == true end
	function BB.round_add_on(site, fn)
		local list = ROUND_ADD_ONS[site]
		if not list then list = {}; ROUND_ADD_ONS[site] = list end
		list[#list + 1] = fn
	end
	local function native_done(site, saved, ok, ...)
		IN_NATIVE[site] = saved
		if not ok then error((...), 0) end -- the message already carries the native's traceback (xpcall handler below)
		return ...
	end
	-- The round-end DECIDER sites: the natives that decide, roll or pay for a round end (end_round and the update_new_round that calls it, the
	-- eval screen's driver and its rows, the cash-out chain). ONLINE the server owns every one of them, so a call that NO screen area claims
	-- (lib/render/screen_areas.lua: the view's phase names no module that lists the site) is answered nil here and never reaches native: a
	-- module answers only the sites it lists, and a gap between two areas can no longer run vanilla's round end.
	--   CLASS: native code decides something the server owns - an unclaimed decider site fell through to vanilla. Removed at the dispatcher:
	--   online, unclaimed = swallowed (one info line per site and label), the module that claims a site is the only one that may PASS it.
	local DECIDERS = { end_round = true, update_new_round = true, update_round_eval = true, evaluate_round = true, cash_out = true }
	local SWALLOWED = {}
	local function swallow_unclaimed(site)
		if not (DECIDERS[site] and S.ONLINE and BB.round_unclaimed(site)) then return false end
		local label = tostring(G and G.STATE) .. "/" .. tostring(S.VIEW and S.VIEW.phase)
		if SWALLOWED[site] ~= label then
			SWALLOWED[site] = label
			F.logln("[ROUNDEND] swallowed native " .. site .. ": no screen area claims it (label " .. tostring(G and G.STATE) .. ", phase "
				.. tostring(S.VIEW and S.VIEW.phase) .. ", area " .. tostring(BB.round_area() or "none") .. ")")
		end
		return true
	end
	local function round_dispatch(site, native, ...)
		local list = ROUND_ADD_ONS[site]
		if IN_NATIVE[site] then return BB.PASS end
		if swallow_unclaimed(site) then return nil end
		if not list then return BB.PASS end
		CUR_NATIVE[site] = native
		local native_run = NATIVE_RUN[site]
		for i = #list, 1, -1 do
			local r = list[i](native_run, ...)
			if r ~= BB.PASS then return r end
		end
		return BB.PASS
	end
	for _, site in ipairs({ "update_draw_to_hand", "parse_highlighted", "shuffle", "play_cards_from_highlighted", "discard_cards_from_highlighted",
		"play_sound", "evaluate_play",
		-- the eight natives W1 left as Lua wraps (round.toml round.update_selecting_hand .. round.can_discard)
		"update_selecting_hand", "update_hand_played", "draw_from_deck_to_hand", "check_for_unlock", "can_play", "can_discard",
		-- shop.toml (the shop natives)
		"calculate_reroll_cost", "can_buy_and_use", "can_reroll", "can_buy", "can_redeem", "can_open", "can_sell_card", "update_shop", "create_card_for_shop", "buy_from_shop", "reroll_shop", "toggle_shop", "sell_card", "apply_to_run",
		"pseudorandom_probability", "handle_card_limit", "stay_flipped", "press_play", -- SMODS-chunk gates: the four SMODS-defined natives, gated by lovely patches on upstream Steamodded (smods_overrides.toml / smods_utils.toml)
		-- roundend.toml (the round-end natives) and the calculate_seal SMODS-chunk gate
		"cash_out", "update_new_round", "evaluate_round", "add_round_eval_row", "draw_from_hand_to_discard", "end_round", "get_end_of_round_effect", "calculate_seal",
		-- packs.toml (the pack / consumable natives) and the set_edition / update_pack SMODS-chunk gates
		"use_card", "can_skip_booster", "can_select_card", "can_use_consumeable", "create_card", "card_open", "skip_booster", "set_seal", "set_edition", "card_update", "update_pack",
		-- run.toml (the run / blind-select natives) and the seven run-lifecycle SMODS-chunk gates (start_run included)
		"reroll_boss_button", "create_UIBox_blind_choice", "start_run", "select_blind", "skip_blind", "win_game", "exit_overlay_menu", "notify_then_setup_run",
		"update_blind_select", "get_blind_amount", "reroll_boss", "view_deck", "ease_ante", "add_tag", "blind_chip_UI_scale", "get_new_boss", "apply_to_run_tag",
		-- round.toml round.ease_round (x106 pvp-hudpop)
		"ease_round",
		-- hand.toml (Node:stop_drag and the two Sort buttons)
		"stop_drag", "sort_hand_value", "sort_hand_suit",
		-- the hand-shape rules native's poker-hand evaluation asks (smearedlabel; lovely/smods_misc.toml): SMODS.four_fingers / shortcut / smeared_check
		"four_fingers", "shortcut", "smeared_check",
		-- pre-landed gates with no add-on yet (roundend.toml roundend.update_round_eval; run.toml run.update_game_over,
		-- run.set_blind, run.drawn_to_hand). The render modules register their add-ons; until then every one of them PASSes to native.
		"update_round_eval", "update_game_over", "set_blind", "drawn_to_hand",
		"create_UIBox_win", "create_UIBox_game_over", -- run.toml (the decided match's end screen definition)
		"tag_pack_key", -- packs.toml (the booster key a pack tag rolls inside tag.lua; BB.tag_pack_key(nil, rolled_key))
		"pack_card", -- packs.toml (the per-slot card inside Card:open's create loop; called BB.pack_card(nil, booster, i))
		"acorn_flip", -- rows.toml (the Amber Acorn flip + shuffle block inside Blind:set_blind; called BB.acorn_flip(nil, blind))
		-- menu.toml (the menu / run-setup natives; the gates are offline -- the menu exists before a session)
		"start_setup_run", "can_start_run", "funcs_start_run", "go_to_menu", "back_init", "back_change_to", "back_get_name", "back_generate_UI",
		}) do
		NATIVE_RUN[site] = function(...)
			local saved = IN_NATIVE[site]
			IN_NATIVE[site] = true
			return native_done(site, saved, xpcall(CUR_NATIVE[site], debug.traceback, ...))
		end
		BB[site] = function(native, ...) return round_dispatch(site, native, ...) end
	end
	-- The IDLE dispatch (update_selecting_hand only): the patch's `elseif` branch runs it while NOT online. Only add-ons registered through
	-- BB.idle_add_on(site, fn) run there (fn(...) without a native_run): match.lua's latched server-blind-end retry, which the old Lua wrap
	-- ran on every frame whether or not S.ONLINE (an take_update_* window has S.VIEW with ONLINE false). Nothing is allocated when none is registered.
	local IDLE_ADD_ONS = {}
	function BB.idle_add_on(site, fn)
		local list = IDLE_ADD_ONS[site]
		if not list then list = {}; IDLE_ADD_ONS[site] = list end
		list[#list + 1] = fn
	end
	function BB.idle_update_selecting_hand(...)
		local list = IDLE_ADD_ONS.update_selecting_hand
		if not list then return BB.PASS end
		for i = #list, 1, -1 do
			local r = list[i](...)
			if r ~= BB.PASS then return r end
		end
		return BB.PASS
	end
end
