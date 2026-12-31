-- Decides which render file is in charge of the screen right now (blind select, shop, packs, round end, ...).
-- Pure: reads the server's phase only; nothing from the game.
--
-- Technical notes:
-- Inputs are the S.VIEW already taken in, S.ONLINE and, for use_card only, the uid of the pressed card; nothing native is ever read.
-- Loaded through ctx.load_lib in the game, loadfile in a bare spec.
-- phase_screen_area(view) is the first match of:
--   1 openPack ~= nil                                   -> packs
--   2 BLIND_SELECT                                       -> blind_select
--   3 BLIND_ACTIVE                                       -> round
--   4 PVP_PENDING                                        -> pvp_wait
--   5 SHOP and (canSettleRound or canCashOut)            -> roundend
--     SHOP and atRoundEnd                                -> roundend (a player who is out of the game: nothing is offered there)
--   6 SHOP                                               -> shop
--   7 BLIND_FAILED                                       -> roundend
--   8 RUN_WON / RUN_LOST                                 -> run_end
-- screen_area(site, view, online, subject_uid) = phase_screen_area(view) (nil when not online or no view), with three site-level
-- exceptions: round-end sites at run_end go to roundend; use_card is decided by its subject, by uid in the view; sell_card is `sell` in
-- every owned phase but run_end. The result is then filtered through MODULE_SITES: a module only ever answers a site it lists, so two
-- modules can never answer one site for the same view.

local M = {}

local function nonempty(t) return type(t) == "table" end

function M.phase_screen_area(view)
	if not nonempty(view) then return nil end
	if view.openPack ~= nil then return "packs" end
	local phase = view.phase
	if phase == "BLIND_SELECT" then return "blind_select" end
	if phase == "BLIND_ACTIVE" then return "round" end
	if phase == "PVP_PENDING" then return "pvp_wait" end
	if phase == "SHOP" then
		local a = view.actions
		if nonempty(a) and (a.canSettleRound == true or a.canCashOut == true or a.canContinueEndless == true) then return "roundend" end
		-- The round end is not left just because nothing on it is offered: the server names it for a player who is out of the game.
		--   CLASS: "which screen is this?" answered from "is this button allowed?", which differ once nothing is allowed.
		if nonempty(a) and a.atRoundEnd == true then return "roundend" end
		return "shop"
	end
	if phase == "BLIND_FAILED" then return "roundend" end
	if phase == "RUN_WON" or phase == "RUN_LOST" then return "run_end" end
	return nil
end

-- The round-end natives: they play the stream of the won or lost hand, even when the run-end overlay is already the phase.
local ROUND_END_SITES = { "end_round", "evaluate_round", "add_round_eval_row", "get_end_of_round_effect", "draw_from_hand_to_discard",
	"update_round_eval" }

local ROUND_SITES = { "update_draw_to_hand", "parse_highlighted", "shuffle", "play_cards_from_highlighted", "discard_cards_from_highlighted",
	"play_sound", "evaluate_play", "update_selecting_hand", "update_hand_played", "draw_from_deck_to_hand", "can_play", "can_discard",
	"press_play", "stay_flipped", "calculate_seal", "use_card" }
local ROUNDEND_SITES = { "cash_out", "update_new_round", "use_card", "update_game_over" }
for _, s in ipairs(ROUND_END_SITES) do ROUNDEND_SITES[#ROUNDEND_SITES + 1] = s end
-- (sell_card and can_sell_card are not listed here: a sale and its button verdict are the `sell` site screen area's in every phase that has jokers, so one module answers it)
local SHOP_SITES = { "calculate_reroll_cost", "can_buy_and_use", "can_reroll", "can_buy", "can_redeem", "can_open",
	"update_shop", "create_card_for_shop", "buy_from_shop", "reroll_shop", "toggle_shop", "use_card" }
local PACKS_SITES = { "can_skip_booster", "can_select_card", "card_open", "skip_booster", "update_pack", "use_card" }
local BLIND_SELECT_SITES = { "reroll_boss_button", "create_UIBox_blind_choice", "select_blind", "skip_blind", "update_blind_select",
	"get_new_boss", "reroll_boss", "use_card" }
local PVP_WAIT_SITES = { "update_new_round", "end_round", "update_round_eval", "use_card" }
local RUN_END_SITES = { "update_game_over", "use_card" }

-- `use` and `sell` are site screen areas only (renderer.lua's press_use / press_sell), never phase screen areas.
local MODULE_SITES_LIST = {
	round = ROUND_SITES, roundend = ROUNDEND_SITES, shop = SHOP_SITES, packs = PACKS_SITES, blind_select = BLIND_SELECT_SITES,
	pvp_wait = PVP_WAIT_SITES, run_end = RUN_END_SITES, use = { "use_card" }, sell = { "sell_card", "can_sell_card" },
}

-- MODULE_SITES[module][site] = true
M.MODULE_SITES = {}
for m, list in pairs(MODULE_SITES_LIST) do
	local set = {}
	for _, s in ipairs(list) do set[s] = true end
	M.MODULE_SITES[m] = set
end

local ROUND_END_SET = {}
for _, s in ipairs(ROUND_END_SITES) do ROUND_END_SET[s] = true end

local function in_list(list, uid)
	if type(list) ~= "table" then return false end
	for _, it in ipairs(list) do
		if type(it) == "table" and it.uid == uid then return true end
	end
	return false
end

local function row_of(list, uid)
	if type(list) ~= "table" then return nil end
	for _, it in ipairs(list) do
		if type(it) == "table" and it.uid == uid then return it end
	end
	return nil
end

-- use_card's subject, by uid in the view (never by native area), first match wins. A held consumable is the one the view's own row
-- says is usable (HeldConsumable.usable), or the one vanilla keeps live and refuses at the press (pressRefusal: Ankh on a full joker
-- row, Card:check_use): its press is the renderer's too, sent and refused with nothing moved.
function M.use_subject(view, subject_uid)
	if subject_uid == nil or not nonempty(view) then return "other" end
	if nonempty(view.openPack) and in_list(view.openPack.items, subject_uid) then return "pack_item" end
	local row = row_of(view.consumables, subject_uid)
	if row ~= nil and (row.usable == true or row.pressRefusal ~= nil) then return "held" end
	return "other"
end

function M.screen_area(site, view, online, subject_uid)
	if not online or not nonempty(view) then return nil end
	local who = M.phase_screen_area(view)
	if site == "update_game_over" and who ~= "run_end" then
		-- the game-over driver at a decided match whose phase is not a run end (a PvP round lost on the way out): the round end's
		-- silence of the native lost pair; with no decided match nobody answers it. At RUN_WON / RUN_LOST it is run_end's alone.
		who = view.matchOver == true and "roundend" or nil
	elseif who == "run_end" and (ROUND_END_SET[site] or site == "update_new_round") then -- update_new_round is the step that calls end_round: roundend's at a run end too, never native's
		who = "roundend"
	elseif site == "sell_card" or site == "can_sell_card" then -- the button's verdict has the screen area of the press it arms
		if who ~= nil and who ~= "run_end" then who = "sell" end -- every phase that has jokers; the run-end overlay has none to sell
	elseif site == "use_card" then
		local subject = M.use_subject(view, subject_uid)
		if subject == "pack_item" then who = "packs"
		elseif subject == "held" then who = "use" end
	end
	if who == nil then return nil end
	local set = M.MODULE_SITES[who]
	if set and set[site] then return who end
	return nil
end

-- A render module's "is this site mine right now?" for the TAKEN IN view: owned(site, subject_uid) is true when the mod is online, a
-- view is taken in and screen_area() names `name`. `state` is the shared state table (S); VIEW and ONLINE are read from it at every call,
-- never copied. The modules whose question takes an explicit view (blind_select, packs, run_end) keep their own.
function M.owned_by(name, state)
	return function(site, subject_uid)
		return state.ONLINE == true and state.VIEW ~= nil and M.screen_area(site, state.VIEW, state.ONLINE, subject_uid) == name
	end
end

return M
