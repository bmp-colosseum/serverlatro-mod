-- The in-round screen. While the server says a blind is active, the game's own round logic is switched off.
-- The hand is dealt and shown from the server's data; the game is only used to draw. Its parts: deal, draw_pile, hand_cards, render_state, round_actions, sell_action, use_action, view_writes.
--
-- Technical notes:
-- While the server says a blind is active, the game's round logic never runs. Game.update_draw_to_hand / update_selecting_hand /
-- update_hand_played become display-only (the vanilla G.STATE values stay, as screen labels: cardarea layout, buttons and JokerDisplay read
-- them). The inline auto-draw (game.lua:2544) and SMODS' handle_card_limit draw are answered here (both end in G.FUNCS.draw_from_deck_to_hand).
-- A hand is dealt FROM THE SERVER'S VIEW:
--   * deal: every view hand row with no native card becomes a FRESH card built from the row (Card constructor + data writes, the way
--     Card:load does it: build_card). The draw pile's end card is only popped and removed as the pile's count (its identity is never read
--     and it is never re-stamped). The deal calls no set_base / set_ability / add_to_deck on a live card, so SMODS' change_rank /
--     change_suit never fire from a deal, and there is no pseudorandom, no stay_flipped roll and no check_for_unlock. (A CONVERSION is the
--     one allowed in-place change: convert_in_place runs vanilla's own mutators on purpose, firing those contexts as vanilla does.)
--   * play / discard: the action is built from S.VIEW.hand uids only (action_indices in lib/render/core.lua); the cards move after the
--     ACCEPTED reply. A play is driven by F.play_accepted_render (play_frame in scoring.lua, display-only): the reply stream plays through
--     lib/player.lua only, with no G.FUNCS.evaluate_play host and no draw_from_play_to_discard. A missing presentation table or a player
--     failure is a LOUD refusal (log + popup), never the game's own scoring. The renderer's own sink and discard use move_card (a thin
--     call to vanilla draw_card when it exists).
--   * hand identities: a CONVERSION the server answered (Strength, Sigil, Ouija, Death, Aura, a seal Spectral...) is applied to the SAME
--     card through vanilla's own mutators (M.convert_in_place, called by lib/player.lua inside the flip's face-down window): the card
--     keeps its object, highlight and flip state, as in vanilla. A held uid whose identity differs from the view with NO conversion in
--     flight (the divergence repair, a PvP full screen repair) is REPLACED by a fresh card built from the row (M.rebuild). M.sync_hand is
--     the one hand repair (the old F.render_hand / restamp paths hand over to it while the round is parked).
--   * a held consumable used in ANY online phase (press_use; screen_areas.lua decides by the card's uid, packs keep their own cards):
--     the action, then the card's flight to G.play at the press, then the reply's stream (F.render_use) FIRST, then a straight-line exit
--     (dissolve, sync_hand, lock release as the last event). The game's use_card body never runs, so the former stay_flipped / set_blind /
--     using_consumeable suppressions are gone.
--   * after a play the NEXT state comes from the reply's phase: BLIND_ACTIVE deals the next hand from reply.view; anything else hands the
--     screen to the game (NEW_ROUND: end_round / cash-out / shop stay native in phase 0).
--   * the round is owned from S.VIEW.phase == BLIND_ACTIVE (PLAY_TAROT counts as the round); a PVP_PENDING / SHOP view is the game's.
-- Everything decided here is a function of S.VIEW (server-vs-server); native tables are written, and read only to find the cards to move.
-- Installed LAST (outermost) by serverlatro.lua. Written as a function that receives (S, F, ctx) and returns its table.
-- What the replaced state handlers drop (vanilla game.lua update_draw_to_hand 3395 / update_selecting_hand 3009 / update_hand_played 3171):
--   update_draw_to_hand: the first-hand context, Blind:drawn_to_hand (a boss's draw-time effect: the server owns it), and the
--     G.hand.config.card_limits.old_slots bookkeeping (the SMODS hand-size popup).
--   update_selecting_hand: NOT replaced; the game's step runs. Its two end_round tests are turned off at their source (lovely/handstep.toml)
--     and save_run does nothing while online (lovely run.save_run).
--   update_hand_played: the chips-vs-blind win test and the hands_left lose test (the server's phase decides), and save_run.
-- Display-only exceptions (game calls the renderer keeps because the view has no field for them):
--   get_poker_hand_info / evaluate_poker_hand, inside the replacement for CardArea:parse_highlighted: the hand-name / level / chips / mult
--     label shown for the CURRENT highlight. The view carries no selection preview. A server answer "handType + level + chips + mult for
--     these uids" (a preview action) is needed so the label is read, not computed. Blind:debuff_hand is NOT called (the Play button's
--     verdict comes from view.actions.canPlay / maxSelect).
--     Disclosure: SMODS' evaluate_poker_hand override runs SMODS.calculate_context / eval_card / calculate_joker inside this scope
--     (hand-shape jokers: Four Fingers, Shortcut, Smeared). It is read-only, but it is the game's own joker code; the same preview field
--     would remove it.
--   (G.FUNCS.can_sell_card is no longer one: lib/render/shop.lua answers it from the view row's `sellable` in every `sell` phase.)

return function(S, F, ctx)
local log = ctx.log
local Core = ctx.load_lib("lib/render/core.lua")
local ScreenAreas = ctx.load_lib("lib/render/screen_areas.lua")
local messages = ctx.messages or ctx.load_lib("lib/messages.lua")
local Active = ctx.load_lib("lib/active.lua")

local M = { press_seen = false, stats = { deals = 0, dealt = {}, plays = 0, discards = 0, suppressed_draws = 0, handoffs = 0, uid_checks = 0, suppressed_unlocks = 0, uid_mismatch = 0, last_deal_view = nil, cleaned_up_skips = {} } }

-- The state the parts share (the parts take their collaborators from here at load; the fields below are the only shared mutable ones).
-- Loaded in dependency order by the block below; each part adds its functions to M and its helpers to W.
local W = { Core = Core, ScreenAreas = ScreenAreas, messages = messages, Active = Active, drawing = {}, hands_tick_pending = false, native_press = false, resets = {} }

-- Module-private round state, reset through ctx.on_leave: the uids between a row's setup and its arrival (W.drawing), and whether a
-- press's hands tick is still queued (W.hands_tick_pending). The parts keep their own privates and reset them the same way.
-- The shop presses' view-fed counter ticks (lib/render/core.lua counter_ticks: a redeem, a joker buy, a sale). Mod bookkeeping only.
local ticks = Core.counter_ticks({
	queue = function(func) return F.bb_event(Event({ trigger = "immediate", blocking = false, func = func })) end,
	counters = function() return G and G.GAME and G.GAME.current_round end,
	ease = function(name) return rawget(_G, name) end,
	latest = function() return S.VIEW end,
})
W.ticks = ticks
if ctx.on_leave then ctx.on_leave(function() ticks.reset(); W.drawing = {}; W.hands_tick_pending = false; for _, reset in ipairs(W.resets) do reset() end end) end
-- Would the boss refuse a selection of `selected` cards making the native hand name `hand_name`? A pure read of the view's
-- bossStatus.handRule (BossStatus.HandRule.refuses is its Java looks-like copy, pinned equal to the engine's verdict by BossHandRuleViewTest):
-- fewer than minCards cards (The Psychic), or a hand type in refusedHandTypes (The Eye / The Mouth; the type's display name is the
-- native hand name, view.handLevelRows). No rule on the view (any other boss, a disabled boss) refuses nothing.
function M.hand_refused(view, selected, hand_name)
	local rule = view and view.bossStatus and view.bossStatus.handRule
	if not rule then return false end
	if selected < (tonumber(rule.minCards) or 0) then return true end
	local refused = rule.refusedHandTypes
	if type(refused) ~= "table" or #refused == 0 then return false end
	for _, row in ipairs(view.handLevelRows or {}) do
		if row.display == hand_name then
			for _, t in ipairs(refused) do if t == row.hand then return true end end
		end
	end
	return false
end
-- The renderer owns the round right now for `site`: lib/render/screen_areas.lua's ONE decision (server-vs-server; no native state, no
-- second copy of the phase test). `site` is the native site being answered (screen_areas.lua filters by it); nil for a helper that is not a
-- native site (the card mover, the unlock poll, use_card whose screen area is decided by its subject and whose press_use checks the view's
-- own action flags) = the phase screen area alone.
function M.active(site)
	if not (S.ONLINE == true and S.VIEW ~= nil) then return false end
	if site == nil then return ScreenAreas.phase_screen_area(S.VIEW) == "round" end
	return ScreenAreas.screen_area(site, S.VIEW, true) == "round"
end


-- ---- native hand reads (to find cards, never to decide) ----------------------------------------------------------------------
local function native_uids()
	local out = {}
	for _, c in ipairs((G.hand and G.hand.cards) or {}) do
		if not c.slatro_dissolving then out[#out + 1] = c.slatro_uid or false end
	end
	return out
end
M.native_uids = native_uids

local function find_hand_card(uid)
	for _, c in ipairs((G.hand and G.hand.cards) or {}) do if c.slatro_uid == uid then return c end end
	return nil
end
W.native_uids, W.find_hand_card = native_uids, find_hand_card

-- The ONE rule for the hand's order, run after every card that enters the hand (a deal, a refill, a card a joker makes): the row
-- stands in the order the view's hand rows stand in (F.hand_sort, lib/hooks/hand.lua; the same function is the body of native's
-- CardArea:sort for the hand, lovely/hand.toml hand.sort, so vanilla's own sort calls land on it too). Nothing is sent from here: the
-- server already holds this order, it sorted the hand itself with the method the player chose (the sortHand action).
--   CLASS: two orders of one hand (native's sort of the row, and the server's order learned from a best-effort send).
function M.cleanup_hand()
	if not (G.hand and G.hand.cards and F.hand_sort) then return false end
	return F.hand_sort(G.hand)
end

-- The mod's idle fact for the headless harness (tools/headless idle_probe): nil = no render screen area for this view (nothing to wait for),
-- false = the mod still has its own deferred events queued (a deal, a counter write, a row move), true = the screen area's scene is built.
-- Mod-side bookkeeping only (F.bridge_events_pending); native is never read and nothing decides from it.
if F.render then
	F.render.scene_built = function(view)
		local screen_area = ScreenAreas.phase_screen_area(view)
		if screen_area == nil then return nil end
		if screen_area == "run_end" then return true end -- the game-over screen is native's modal: its blocking events never drain, nothing more animates
		-- the win overlay the mod opened pauses the game (win_game sets G.SETTINGS.paused, as in vanilla): the cash-out rows behind it
		-- play once the player answers, so they are not work in flight. The mod's own flag, never the native overlay.
		--   CLASS: the idle report counts effect animations a modal the mod itself opened is holding back (the same as the game-over screen).
		if F.win_screen_up() then return true end
		-- a reorder the player made is still out (a notify action): native shows the new order, the VIEW the old one until its reply
		if F.joker_reorder_out() then return false end
		if F.hand_reorder_out() then return false end
		return not (F.bridge_events_pending())
	end
end

local function at_hand_state()
	return G.STATE == G.STATES.SELECTING_HAND
end

local ev = Core.ev_by(function(e) return F.bb_event(Event(e)) end)
W.at_hand_state, W.ev = at_hand_state, ev

-- Card construction params, ONE place: the caller's `extra` merged with the run's deck back (vanilla common_events.lua:375 / :2130 pass
-- bypass_back = G.GAME.selected_back.pos), so a card built outside the deck still wears the deck's back. Published as F.card_params.
local function card_params(extra)
	local t = {}
	for k, v in pairs(extra or {}) do t[k] = v end
	local sb = G and G.GAME and G.GAME.selected_back
	if t.bypass_back == nil and sb and sb.pos then t.bypass_back = sb.pos end
	return t
end
M.card_params = card_params
F.card_params = card_params

-- THE CREATE STYLE's dress rule, ONE place: a card the mod builds is drawn fully dressed from its first frame, so its seal and edition
-- materialize WITH it and only the setter's own juice + sound follow. SMODS holds a seal's drawing back until set_seal's pulse
-- (ability.delay_seal, read by the 'seal' draw step, smods src/card_draw.lua) and an edition's until its event (delay_edition); SMODS's own
-- create clears the seal flag right behind the setter (SMODS.create_card, src/utils.lua: set_seal then delay_seal = false), which is what a
-- vanilla Standard pack card goes through. Every card build calls this once, after its setters, before the card is placed or shown.
--   CLASS: a card dressed after it is visible (a draw-delay flag of a setter left on a card that is being CREATED: the card showed bare
--   and its seal popped on with the pulse, 1.3 s later in a Standard pack). The flags are cleared by the build, whatever the dress.
local function card_dressed(card)
	if type(card) ~= "table" then return card end
	if type(card.ability) == "table" and card.ability.delay_seal then card.ability.delay_seal = false end
	if card.delay_edition ~= nil then card.delay_edition = nil end
	return card
end
M.card_dressed = card_dressed
F.card_dressed = card_dressed

-- The parts, in dependency order.
ctx.load_lib("lib/render/draw_pile.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/hand_cards.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/deal.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/render_state.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/view_writes.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/round_actions.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/use_action.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/render/sell_action.lua")(S, F, ctx, M, W)
ctx.load_lib("lib/ui/buffer_tag.lua")(S, F, ctx, M, W) -- the BUFFER button + BUFFERED tags (Nightmare Buffer L6); M.buffer_ui, M.buffer_pending

local update_draw_to_hand, update_selecting_hand, update_hand_played, hand_step_owned = W.update_draw_to_hand, W.update_selecting_hand, W.update_hand_played, W.hand_step_owned
local answer_deck_total, press_play, press_discard = W.answer_deck_total, M.press_play, M.press_discard

-- The stay_flipped decider's answer while the renderer owns the round (the install-time add-on below documents it): true only for a card
-- entering the hand whose server row said face-down; every other move is face-up. Not the renderer's round: native's own answer.
function M.stay_flipped_add_on(_, to_area, card)
	if not M.active("stay_flipped") then return BB.PASS end
	return to_area == G.hand and card ~= nil and card.slatro_fd == true
end

-- ---- install ---------------------------------------------------------------------------------------------------------------

function M.install()
	if M.did then return end
	M.did = true
	if not (G and G.FUNCS and Game) then log.warn("[RENDERER] no G/Game: not installed"); return end
	M.buffer_ui.install()
	-- the round handlers (lovely/round.toml): the renderer's add-on is registered LAST = outermost, answered before the hooks' own
	local function add_on(site, fn) BB.round_add_on(site, function(_, ...) return fn(...) end) end
	add_on("update_draw_to_hand", function(self, dt) return (update_draw_to_hand(self, dt)) end)
	add_on("update_selecting_hand", update_selecting_hand)
	add_on("update_hand_played", update_hand_played)

	-- SMODS' CardArea:handle_card_limit (utils.lua:3936-3967) runs on every emplace / remove of the hand (the renderer's own deal and
	-- retirements included) and QUEUES a native draw when the hand holds fewer cards than its slots (DRAW_TO_HAND: the draw_queued event;
	-- SELECTING_HAND: a hand-size increase, old_slots < total_slots). The deal is the server's: the native draw is switched off at its
	-- source here (draw_queued held true, old_slots held out of reach for the call, both put back), not answered after the fact below.
	-- no Lua assignment to CardArea.handle_card_limit. The gate is the first statement of the function in our Steamodded
	-- fork (the retired Steamodded fork src/utils.lua, `-- Serverlatro:`) and runs this add-on only while BB.online() (M.active() implies it); native_run runs the
	-- native body (the gate's re-entry guard passes a nested call straight through, still inside this hold).
	BB.hand_step_owned = hand_step_owned -- called by lovely/handstep.toml (the two round-end tests of the native selecting-hand step)
	BB.answer_deck_total = answer_deck_total -- called by lovely/deck.toml deck.total_follow (CardArea:emplace into the deck)
	BB.round_add_on("handle_card_limit", function(native_run, self, ...)
		if self == G.deck and S.ONLINE == true then
			local ok, res = pcall(native_run, self, ...)
			answer_deck_total(self)
			if not ok then error(res, 0) end
			return res
		end
		if not (self == G.hand and M.active()) then return BB.PASS end
		local sm = rawget(_G, "SMODS")
		local cl = self.config and self.config.card_limits
		local saved_q, saved_old = sm and sm.draw_queued, cl and cl.old_slots
		if sm then sm.draw_queued = true end
		if cl then cl.old_slots = math.huge end
		local ok, res = pcall(native_run, self, ...)
		if sm then sm.draw_queued = saved_q end
		if cl and cl.old_slots == math.huge then cl.old_slots = saved_old end
		if not ok then error(res, 0) end
		return res
	end)

	-- the inline auto-draw (game.lua:2544 flips to DRAW_TO_HAND, answered by update_draw_to_hand above): while the renderer owns the
	-- round the native draw never runs; a call that still gets here is logged (a bug)
	-- (a add-on of the BB.draw_from_deck_to_hand handler, lovely/round.toml round.draw_from_deck_to_hand: outermost, so an answered call
	-- never reaches the hooks' add-on)
	add_on("draw_from_deck_to_hand", function()
		if not M.active("draw_from_deck_to_hand") then return BB.PASS end
		M.stats.suppressed_draws = M.stats.suppressed_draws + 1
		local tb = debug.traceback("", 2):gsub("\n%s+", " <- ")
		log.warn("[RENDERER] native draw answered in the round (state " .. tostring(G.STATE) .. "): " .. tb:sub(1, 700))
		return nil
	end)

	-- native unlock/achievement polling (SMODS' per-frame min_hand_size poll, and the modify_jokers / money / modify_deck polls the
	-- render's own emplace / remove / ease_dollars run) only writes the profile's unlock state: it decides no game outcome. It is answered
	-- with nothing for the whole server session, not only while the renderer owns the round (perffix, 2026-11-29): the server owns the run,
	-- so native unlock checks are answered with nothing (other native profile writes in a server run, such as the high score and the career
	-- round count, are not covered by this gate), and on blind select, in the shop and in a pack the native body was still walking its
	-- unlock tables about once a frame (0.056-0.067 ms a frame on one core). The lovely gate only calls this add-on while BB.session()
	-- (connected, in a competitive run, or in a joined lobby), NOT while BB.online(): S.ONLINE is still false from the lobby until the
	-- first blind-select press, and in that window the native check counted the mod's own placeholder pile cards (all one suit) and
	-- unlocked a joker (ns-unlock-toast, 2026-12-09).
	-- (a add-on of the BB.check_for_unlock handler, lovely/round.toml round.check_for_unlock: it allocates nothing)
	add_on("check_for_unlock", function()
		M.stats.suppressed_unlocks = M.stats.suppressed_unlocks + 1
		return nil
	end)

	-- CardArea:parse_highlighted (run on every highlight change) calls Blind:debuff_hand (SMODS runs a calculate_context over every joker
	-- there) and the poker-hand evaluation. While the renderer owns the round the hand label is rebuilt WITHOUT debuff_hand: the Play
	-- verdict is view.actions' (can_play below). The label's get_poker_hand_info stays native (header).
	do
		add_on("parse_highlighted", function(self)
			if not (self == G.hand and M.active("parse_highlighted")) then return BB.PASS end
			G.boss_throw_hand = nil
			local info = G.FUNCS.get_poker_hand_info
			local text, disp_text = info(self.highlighted)
			-- the boss warning (cardarea.lua:168-169 sets the flag from Blind:debuff_hand; game.lua:2512-2536 draws the text + chips1 from it):
			-- the flag is the server's rule on the view applied to this highlight, the same data its verdict uses (BossStatus.HandRule.refuses)
			if text ~= "NULL" and M.hand_refused(S.VIEW, #self.highlighted, text) then G.boss_throw_hand = true end
			-- the hand text: the same update_hand_text calls in the same order as CardArea:parse_highlighted makes (text first for no hand / a face-down
			-- card, the SMODS scoring parameters first for a named hand), written once per shape
			local params = SMODS.Scoring_Parameters or {}
			local function show(vals, quiet) update_hand_text({ immediate = true, nopulse = quiet, delay = 0 }, vals) end
			local function show_params(quiet, value_of) for name, p in pairs(params) do show({ [name] = value_of(p, name) }, quiet) end end
			local hand = text ~= "NULL" and G.GAME and G.GAME.hands and G.GAME.hands[text] or nil
			if not hand then
				show({ mult = 0, chips = 0, level = "", handname = "" }, true)
				show_params(true, function(p) return p.default_value end)
				return
			end
			local hidden = false
			for _, c in pairs(self.highlighted) do hidden = hidden or c.facing == "back" end
			if hidden then
				show({ handname = "????", level = "?", mult = "?", chips = "?" })
				show_params(nil, function() return "?" end)
			else
				show_params(nil, function(p, name) p.current = hand[name] or p.default_value; return p.current end)
				show({ handname = disp_text, level = hand.level, mult = hand.mult, chips = hand.chips })
			end
			return nil
		end)
	end

	-- The Play / Discard buttons are decided from the VIEW's actions (canPlay / canDiscard / maxSelect), not from native's can_play /
	-- can_discard (which read G.GAME.blind.block_play and native limits). With no actions in the view native's callback stands (counted).
	local function button_from_view(e, can_key, button, colour)
		local a = F.actions_now()
		if not a then return false end
		local n = #((G.hand and G.hand.highlighted) or {})
		local lim = tonumber(a.maxSelect)
		-- a pending buffer greys both (presentation only: the server refuses a play / discard while one is pending)
		local ok = M.buffer_ui.hand_button_ok(a, can_key, n, lim, M.buffer_pending())
		if ok then e.config.colour = colour; e.config.button = button
		else e.config.colour = G.C.UI.BACKGROUND_INACTIVE; e.config.button = nil end
		return true
	end
	-- (add-ons of the BB.can_play / BB.can_discard handlers, lovely/round.toml: the hooks' grey add-on and the native body run when the
	-- view cannot answer; every frame, so the PASS path allocates nothing)
	add_on("can_play", function(e)
		if M.active("can_play") and button_from_view(e, "canPlay", "play_cards_from_highlighted", G.C.BLUE) then return nil end
		return BB.PASS
	end)
	add_on("can_discard", function(e)
		if M.active("can_discard") and button_from_view(e, "canDiscard", "discard_cards_from_highlighted", G.C.RED) then return nil end
		return BB.PASS
	end)

	-- The blind start's native shuffle of the draw pile (state_events.lua:292, one line after the state flips to DRAW_TO_HAND) decides
	-- the pile's order, which the server owns and the renderer never reads (every dealt card is built from the view). Answered here: a
	-- HANDOFF step (the blind start), counted but not a round hit.
	-- There is no suppression of stay_flipped / set_blind / using_consumeable any more: a consumable use never runs native's use_card body
	-- (press_use above), and the renderer's own card retirements set from_quantum, so nothing in the round reaches those natives.
	add_on("shuffle", function(self)
		if M.active("shuffle") and self == G.deck then
			return nil
		end
		return BB.PASS
	end)

	-- Blind:stay_flipped (the fork gate in the retired Steamodded fork overrides.lua) is a DECIDER native's draw_card asks for every card it moves
	-- (common_events.lua:402): The Wheel / The House / The Mark / Verdant Leaf and SMODS' stay_flipped context answer it from native state.
	-- While the renderer owns the round the answer is the server's: a card entering the hand faces the way its row's faceDown flag says
	-- (build_card stamps slatro_fd), every other move is face-up. The flipped_cards roll (the Wheel deck / stake roll) is switched off in
	-- lovely/round.toml (round.flip_roll_draw_card / round.flip_roll_draw_card_from).
	add_on("stay_flipped", M.stay_flipped_add_on)

	-- The seal calculate (Card:calculate_seal, the fork gate in overrides.lua) is the server's while online: a Blue / Purple Seal's Tarot or
	-- Planet is the reply's CREATE entry (ServerDriven seals.native_create), a held Red Seal's repetition its own entry. The context walks now run
	-- the native calculate over the cards (the discard walk raises "discard" per card), so the native seal answer is switched off at its
	-- source here: it would create the same Tarot a second time, at the walk's effect animation.
	BB.round_add_on("calculate_seal", function()
		if S.ONLINE ~= true then return BB.PASS end
		return nil
	end)

	-- A consumable used mid-blind is the renderer's (press_use): the native use_card body never runs while the round is parked.
	-- G.FUNCS.use_card is gated at its header (lovely/packs.toml packs.use_card); this is the OUTERMOST add-on (registered
	-- last), asked before consumables.lua's own use_card add-on, which it falls through to with BB.PASS.
	add_on("use_card", M.use_add_on)

	BB.use_press, BB.use_body = M.use_press, M.use_body -- the answers of lovely/use.toml (defined with press_use)
	BB.use_change = function(used, card) return F.player.use_change(used, card) end -- lovely use.show_change (the event player's)
	BB.presenting = function() return (S.PRESENTING or 0) > 0 end -- the fork switch in the SMODS dollars key (the retired fork src/utils.lua, revision 11)
	BB.view_remove_from_deck = M.view_remove_from_deck -- the answer of lovely/run.toml run.view_remove_from_deck
	BB.sell_gate = M.sell_gate -- the answer of lovely/render.toml (defined with press_sell)

	-- A joker or consumable sold in a phase screen_areas.lua gives to `sell` (every owned phase but the run-end overlay) is the renderer's
	-- press_sell: the action carries the pressed card's own uid, the reply's stream voices it, the card plays its exit. A press the
	-- legacy add-on must hold (a held view, a reorder in flight) and a card with no stamp fall through to hooks/shop.lua's sell_card add-on.
	add_on("sell_card", M.sell_add_on)

	-- In a server run native play / discard / scoring NEVER run: a press that lands when the round no longer owns the screen (the
	-- opponent ended the PvP blind in the same frame, a round end already taken in) is dropped. BB.PASS (native) is the offline game only.
	local function not_ours(e)
		if S.ONLINE ~= true then return BB.PASS end
		if e then e.disable_button = nil end
		F.logln("[RENDER] press dropped: the round does not own the screen (view phase " .. tostring(S.VIEW and S.VIEW.phase) .. ")")
		return nil
	end
	add_on("play_cards_from_highlighted", function(e)
		if W.native_press then return BB.PASS end
		if M.active("play_cards_from_highlighted") then return press_play(e) end
		return not_ours(e)
	end)
	add_on("discard_cards_from_highlighted", function(e, hook)
		if M.active("discard_cards_from_highlighted") then return press_discard(e, hook) end
		return BB.PASS -- (hooks/hand.lua's add-on answers it: native discard never runs while online)
	end)
	-- the mod's own active call (hooks/scoring.lua M.native_play) runs the game's body; any other call is dropped
	add_on("evaluate_play", function()
		if F.play_call_active() then return BB.PASS end
		return not_ours(nil)
	end)
	F.logln("[RENDERER] installed: parked round (render-only deal/play/discard; round end / cash-out render from roundend.lua; shop and blind-select stay native until their modules load)")
end

-- the one-line counts for the log and the headless result line
function M.report()
	local s = M.stats
	local sk = {}
	for k, v in pairs(s.cleaned_up_skips) do sk[#sk + 1] = k .. "=" .. v end
	table.sort(sk)
	return string.format("deals=%d dealt=%d plays=%d discards=%d suppressed_draws=%d handoffs=%d uid_checks=%d (reply checks=%d skipped[%s]) uid_mismatch=%d uses=%d rebuilds=%d",
		s.deals, #s.dealt, s.plays, s.discards, s.suppressed_draws, s.handoffs, s.uid_checks, s.reply_checks or 0, table.concat(sk, " "), s.uid_mismatch, s.uses or 0, s.rebuilds or 0)
end

return M
end
