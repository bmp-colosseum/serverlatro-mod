-- Builds the pieces of the match HUD (lives, timer, enemy location, lobby info button, score line). Pure.
-- lib/hooks/match_hud.lua puts them into the game.
--
-- Technical notes:
-- Pure builders for the BMP-style match HUD (BMP 1.0.6: Lives box, Timer box, Enemy location box, Lobby Info button, Calculate
-- Score line, the PvP blind panel text). Data in, plain data / node tables out: nothing here touches G, a global or a native.
-- The native constructors come in through `kit` ({ UIT, C, button }); lib/hooks/match_hud.lua owns the live model, the tree
-- wraps and the G.FUNCS; lib/ui_competitive.lua owns the hud_data (the controller's pushes) and the Lobby Info overlay.
-- What the HUD SHOWS comes from the server view / match pushes only (never G.GAME).

local M = {}

M.LOCATION = { selecting = "Selecting", shopping = "Shopping before", ready = "Ready for PvP", playing = "Playing" }
M.MULTIPLAYER_HEX = "AC3232" -- BMP's G.C.MULTIPLAYER (core.lua:107): every PvP panel and name wears it, whatever the avatar

-- The blind centre key for the enemy-location icon: the opponent push's `blindKey` (a bl_* key or "bl_bbr_nemesis"; read raw, it is
-- not in generated/wire_types.lua). Anything else (absent, empty, a display label) is no icon: the row is text only, as BMP's
-- is when it is told no blind.
function M.blind_key(key)
	if type(key) ~= "string" or key:sub(1, 3) ~= "bl_" then return nil end
	return key
end

-- The CLAIM WIN plate (the lasting entry point after KEEP WAITING) is built only while no overlay is up: over the offer's own
-- modal it covered the title, and built while a menu pauses the game a controller cannot reach it.
function M.claim_plate_visible(overlay_up) return not overlay_up end

-- ---- text ---------------------------------------------------------------------------------------------------------------------

-- The timer's text, mine and the opponent's alike: m:ss above 9.95 s, one decimal at or under it (BMP's rule, ui/game/timer.lua). nil -> "-".
function M.timer_text(ms)
	if type(ms) ~= "number" or ms ~= ms then return "-" end
	local s = ms / 1000
	if s < 0 then s = 0 end
	if s > 9.95 then return string.format("%d:%02d", math.floor(s / 60), math.floor(s) % 60) end
	return string.format("%.1f", s)
end

function M.count_text(n)
	if type(n) ~= "number" then return "-" end
	return string.format("%d", n)
end

-- The opponent's location line from their run phase (the opponentUpdate `phase`) and the pvpReady push.
function M.location_text(phase, opp_ready)
	if opp_ready == true then return M.LOCATION.ready end
	if phase == "BLIND_SELECT" then return M.LOCATION.selecting end
	-- BMP switches to "Shopping before" only when the shop opens (update_shop, game_state.lua:322); on the cash-out screen the
	-- opponent still reads "Playing" (set at blind select, functions.lua:79). CLASS: a label switched at our phase instead of the
	-- reference's moment.
	if phase == "SHOP" then return M.LOCATION.shopping end
	if phase == "ROUND_EVAL" then return M.LOCATION.playing end
	if phase == "PVP_PENDING" then return M.LOCATION.ready end
	if phase == "BLIND_ACTIVE" then return M.LOCATION.playing end
	-- no phase yet (a match's start, before the first opponentUpdate): BMP's initial value, enemy.location = localize("loc_selecting")
	-- (PvP core.lua:271), never a dash. CLASS: a UI default invented by the mod instead of the reference's initial value.
	if phase == nil then return M.LOCATION.selecting end
	return "-"
end

-- Where the Enemy location box stands in for the round-score box: the SCREENS between blinds, read at the moment the screen
-- changes, never the server's phase (which flips at the reply, seconds before the screen does). BMP 1.0.6 splices the box in on
-- the first frame of Game:update_blind_select / update_shop (P/ui/game/game_state.lua:319-340 -> PVP.UI.show_enemy_location) and
-- puts the round-score row back only when the blind is selected (P/ui/game/functions.lua:61-81 select_blind -> hide_enemy_location);
-- the row then stays through the hands, the win and the round-eval screen. screen = { state = the G.STATES name now drawn,
-- facing_blind = vanilla's own flag: true from the Select press (button_callbacks.lua:2516) to the round-eval screen
-- (game.lua:3310-3312) }. Render facts about the screen, not a decision about the match.
-- The screen descriptor from the two native facts (G.STATES, G.STATE, G.GAME.facing_blind passed in as plain values).
function M.screen_of(states, state, facing_blind)
	local name
	if type(states) == "table" then for k, v in pairs(states) do if v == state then name = k end end end
	return { state = name, facing_blind = facing_blind == true }
end
M.LOCATION_SCREENS ={ BLIND_SELECT = true, SHOP = true }
-- A LATCH, as in BMP: on at the shop / blind-select screen, off at the Select press, unchanged on every screen in between (a pack
-- opened from the shop, a Tarot being used: the box stays). prev = the last answer.
--   CLASS: a latch in the reference rebuilt as a list of screens; every screen left off the list (pack states, PLAY_TAROT) flipped it.
function M.show_location(screen, prev)
	if type(screen) ~= "table" or screen.facing_blind == true then return false end
	if M.LOCATION_SCREENS[screen.state] == true then return true end
	return prev == true
end

-- Major League (BMP 1.0.9 enemy_location_disabled; API ui/enemy_location.lua :118/:131): the server says the opponent's location is
-- hidden (RunFacts.opponentLocationHidden) and sends none, so the row stays the round score, with no icon and no hover popup.
-- hidden = the server's flag, never the ruleset's name.
function M.location_row_shown(hidden, screen, prev)
	if hidden == true then return false end
	return M.show_location(screen, prev)
end

-- The location hover popup opens only with an opponent (not solo) whose location the server shows.
function M.loc_popup_allowed(solo, hidden)
	return solo ~= true and hidden ~= true
end

-- What the location icon draws for the server's blindKey: the PvP blind (the server's opponentUpdate.pvpBlind flag, never the key)
-- is drawn as the opponent's avatar (BMP draws its own nemesis chip), any other key as that blind's own chip. -> { key = P_BLINDS key, avatar = bool, atlas = def.atlas override }.
function M.icon_target(blind_key, nemesis_key, defs, pvp_blind)
	if pvp_blind == true then
		if nemesis_key == nil then return nil end
		return { key = nemesis_key, avatar = true }
	end
	if blind_key == nil then return nil end
	local def = type(defs) == "table" and defs[blind_key] or nil
	return { key = blind_key, avatar = false, atlas = type(def) == "table" and def.atlas or nil }
end

-- The enemy's blind icon on the location row: shown between blinds while the server names a blind the game can draw.
function M.icon_visible(show_loc, key, has_def)
	return show_loc == true and key ~= nil and has_def == true
end

-- ---- timer colour state (BMP timer.lua) ---------------------------------------------------------------------------------------
-- st = { can = bool (the server lets us start the opponent's clock), mine = bool (our clock runs), opp = bool (the view says theirs runs) }
-- -> "can" (inner box IMPORTANT, text light), "run" (dark box, pulsing text), "idle" (dark box, full-colour white text: never dimmed, only whether it can be pressed changes).
function M.timer_state(st)
	st = st or {}
	if st.mine or st.opp then return "run" end
	if st.can then return "can" end
	return "idle"
end

-- The TIMER box's hover hint, BMP 1.0.6 ui/game/timer.lua:255-273 (texts: localization k_timer_tip_*). st = { over, mine, can, opp }, all
-- from the view / the pushed clock row (colour state's own inputs). Order is BMP's timer_tooltip_state. -> { line1, line2 or "" }
function M.timer_tip(st)
	st = st or {}
	if st.over then return { "The timer has run out", "" } end
	if st.mine then return { "Your Nemesis started your timer!", "Finish before it hits 0" } end
	if st.can then
		if st.opp then return { "Your Nemesis's timer is running", "Click to pause it" } end
		return { "Click to start your Nemesis's timer", "Click again to pause it" }
	end
	if st.opp then return { "Your Nemesis's timer is running", "" } end
	return { "Starts your Nemesis's timer", "Available once you're waiting on them" }
end

M.TIMER_LABEL_MINE = "Your timer"
M.TIMER_LABEL_THEIRS = "Their timer" -- while the clock I started on them runs: the one countdown both of us read

-- The skip bonus as the player SEES it (a skip adds to the timer): my own ante clock at rest changed budget on the
-- same ante, view against view (server numbers only -- the lead rule that moved it, ante-timer-expiry's skip-lead, is the server's).
-- prev = { ante, budget, why } of the last view read (nil at the first); c = my anchored ante clock (nil when none is shown).
-- Returns the new `prev` and the popup { text, colour, scale, hold, sounds } or nil. A new ante, a restart after an expiry and a running
-- clock (its budget only moves with a carried skip, which the server states as paused) are not a bonus.
function M.timer_bonus_step(prev, ante, c)
	if type(c) ~= "table" or type(c.budgetMillis) ~= "number" then return nil, nil end
	-- `prev` is updated in place and returned (one table for the whole match: this runs every frame); the popup fx is built only on a change
	local fx
	if type(prev) == "table" and prev.ante == ante and prev.why ~= "expired" and not c.running and prev.budget ~= c.budgetMillis then
		local d = math.floor((c.budgetMillis - prev.budget) / 1000 + 0.5)
		if d ~= 0 then
			fx = { delta = d, text = (d < 0 and "-" or "+") .. string.format("%d", math.abs(d)) .. "s", colour = d < 0 and "RED" or "IMPORTANT",
				-- SILENT, always: a skip's sound is the press (STYLE.sound.skip_press) and, for the opponent's skip, the opponent cue
				-- (STYLE.opp_cue.skipped). This popup follows the clock's budget, which moves only for the one who leads on skips, so any sound
				-- here made the skip sound depend on the lead: the first skip of a game (a new lead) heard a second generic1 + highlight2 a round
				-- trip late and the opponent's catch-up skip heard one too, while every other skip heard none.
				scale = 0.8, hold = 1.2, sounds = {} }
		end
	end
	if type(prev) ~= "table" then prev = {} end
	prev.ante, prev.budget, prev.why = ante, c.budgetMillis, c.stoppedBy
	return prev, fx
end

function M.timer_colours(C, state)
	if state == "can" then return C.IMPORTANT, C.UI.TEXT_LIGHT end
	if state == "run" then return C.DYN_UI and C.DYN_UI.BOSS_DARK or C.BLACK, C.WHITE end
	return C.DYN_UI and C.DYN_UI.BOSS_DARK or C.BLACK, C.UI.TEXT_DARK
end

-- The running clock's text colour: BMP's mp_timer_accelerated gradient (ui/game/timer.lua:181-213 + :291-299) read at G.TIMERS.REAL
-- (speedup 1 while a clock runs): cycle 1 s over { WHITE/IMPORTANT 0.55 mix, IMPORTANT x4 }, trig interpolation; a spent clock
-- (<= 0) is plain IMPORTANT. `mix` = mix_colours; returns a fresh { r, g, b, a }.
function M.timer_run_colour(C, mix, real, over)
	if over then return C.IMPORTANT end
	local cols = { mix(C.WHITE, C.IMPORTANT, 0.55), C.IMPORTANT, C.IMPORTANT, C.IMPORTANT, C.IMPORTANT }
	local t = real % 1
	local s = math.ceil(t * #cols)
	if s == 0 then s = 1 end
	local e = s == #cols and 1 or s + 1
	local part = (t % (1 / #cols)) * #cols
	local k = 0.5 * (1 - math.cos(part * math.pi))
	local out = {}
	for i = 1, 4 do out[i] = cols[s][i] + k * (cols[e][i] - cols[s][i]) end
	return out
end

-- The press is always live: the server decides whether a start / pause is allowed (PvpClockRules.mayStart) and a refusal comes
-- back as a toast. No client copy of that rule gates the action; the button is never hidden or disabled.
function M.timer_pressable() return true end

-- ---- Calculate Score (BMP compatibility/Preview): the press / delay / drop state machine, pure ----------------------------------
-- BMP's press shows " CALCULATING " (CorePreview.lua:156) and the number after `timer_delay` REAL seconds (InitPreview.lua:25-66): 0 outside a
-- timed lobby, 5 s in a timed lobby off the PvP blind. A second press while one is pending does nothing. A SHOWN number is dropped when the
-- selection, the joker order, or the hand/discard counters change (CorePreview.lua:41-57, :100-146). A PENDING press survives a new
-- selection or joker order (BMP stop_current_coroutine(true) returns while lock_updates, InitPreview.lua:71) and shows, when its wait
-- ends, the hand selected THEN (the timer's func simulates at that moment, :43); only a play or a discard ends it (CorePreview.lua:120-146).
-- st = { key, asked_at, ready_at, reply, score, min, max }: key = the selection key the press / number belongs to (nil = idle).
-- A hand whose score depends on a roll shows its range, BMP's "min - max" (CorePreview.lua:161-172); otherwise the one number (:174-181).
-- min / max are the server's scoreMin / scoreMax; the mod never works out which card or joker made the range.
M.CALCULATING = " CALCULATING "
M.CALC_LOBBY_DELAY = 5 -- BMP's default `timer_delay` in a timed lobby off the PvP blind (a DISPLAY wait only; the server has no such fact yet)

M.CALC_RANGE_SEP = " - " -- BMP CorePreview.lua:167

function M.calc_new() return { key = nil, asked_at = nil, ready_at = nil, reply = nil, score = nil, min = nil, max = nil } end

-- The display wait for a press: BMP's rule (InitPreview.lua:29-36: a lobby whose timer option is on, off the PvP blind), from server
-- facts the hud_data already carries.
function M.calc_delay(has_match, timed, in_pvp_blind)
	if has_match and timed and not in_pvp_blind then return M.CALC_LOBBY_DELAY end
	return 0
end

-- "The lobby is timed", from the hud_data: the server has pushed a clock for this match (the ante timer's row, shown at rest from the first
-- ante; or a clock time kept after its row left: an expired timer, the gap between the PvP blind and the next ante's push). BMP reads its
-- lobby option, which stays on in those gaps too. The hud_data is cleared when the match is left.
function M.calc_timed(hud_data)
	return type(hud_data) == "table" and (hud_data.ante_row ~= nil or hud_data.timer_ms ~= nil)
end

-- The key every drop event hangs on: the selection (server indices) + the server's joker order + the hands / discards left + the hand
-- order. Play and discard change the counters, a joker reorder the joker list, a hand drag the hand order, a click the selection.
-- `hand_order` (uids by position) is the order the server holds or will hold once a drag in flight lands; without it the view's hand.
-- The hand order is part of the key because card order changes the score (the selection alone is a set: swapping two picked cards keeps it).
function M.calc_key(selection, view, hand_order)
	if type(selection) ~= "string" then return "" end
	local v = type(view) == "table" and view or {}
	local order = {}
	for _, j in ipairs(type(v.jokers) == "table" and v.jokers or {}) do order[#order + 1] = tostring(j.uid or j.key or "?") end
	local hand = {}
	if type(hand_order) == "table" then
		for _, u in ipairs(hand_order) do hand[#hand + 1] = tostring(u) end
	else
		for _, c in ipairs(type(v.hand) == "table" and v.hand or {}) do hand[#hand + 1] = tostring(type(c) == "table" and c.uid or "?") end
	end
	return selection .. "|" .. table.concat(order, ",") .. "|" .. tostring(v.handsLeft) .. "|" .. tostring(v.discardsLeft) .. "|" .. table.concat(hand, ",")
end

-- A press: returns true when the request must go out (an empty key or a pending press does nothing).
-- A key names a selected hand when its selection part (before the first "|") is not empty. An emptied selection is still a key (BMP reads
-- whatever is highlighted when the timer fires, InitPreview.lua:43), it just selects nothing.
function M.calc_selected(key) return type(key) == "string" and key ~= "" and key:sub(1, 1) ~= "|" end

function M.calc_press(st, key, now, delay)
	if not M.calc_selected(key) or st.asked_at ~= nil then return false end
	if st.score ~= nil and st.key == key then return false end -- this hand's score is already shown (the button is hidden)
	st.key, st.asked_at, st.ready_at, st.reply, st.score, st.min, st.max = key, now, now + (delay or 0), nil, nil, nil, nil
	return true
end

-- The server's reply: held until the delay ends. A reply for a key that is no longer the pressed one is ignored. `min` / `max` are the
-- lowest and highest score the hand can make; a server that sends neither (an older one) means both are the score.
function M.calc_reply(st, key, score, min, max)
	if st.asked_at == nil or st.key ~= key then return end
	if type(score) ~= "number" then M.calc_drop(st); return end
	st.reply = score
	st.min = type(min) == "number" and min or score
	st.max = type(max) == "number" and max or score
end

function M.calc_drop(st)
	st.key, st.asked_at, st.ready_at, st.reply, st.score, st.min, st.max = nil, nil, nil, nil, nil, nil, nil
end
function M.calc_fail(st, key) if st.key == key then M.calc_drop(st) end end -- the request failed: the pending press ends, nothing is shown

-- The counters part of a key ("hands|discards"): what a play or a discard changes.
-- Read by field (the 3rd and 4th), never from the key's end: the hand order is the last field, and a rearranged hand is not a play.
--   CLASS: a positional parse of a key whose layout grew (read from the end, the appended hand order counted as a counter).
local function calc_counters(key)
	if type(key) ~= "string" then return nil end
	local f, i = {}, 1
	while true do
		local j = key:find("|", i, true)
		f[#f + 1] = key:sub(i, j and j - 1 or #key)
		if not j then break end
		i = j + 1
	end
	if #f < 4 then return nil end
	return f[3] .. "|" .. f[4]
end

-- Once per frame: show a held reply whose delay is over; on a changed key drop a shown number. A PENDING press whose selection or joker
-- order changed (same counters, cards still selected) stays pending with its wait untouched and moves to the new key: returns "ask", the
-- caller sends the request for the hand selected now. A play, a discard or an emptied selection ends a pending press.
function M.calc_step(st, key, now)
	if st.key ~= nil and st.key ~= key then
		local c = calc_counters(key)
		if st.asked_at ~= nil and c ~= nil and c == calc_counters(st.key) then
			st.key, st.reply, st.min, st.max = key, nil, nil, nil
			return M.calc_selected(key) and "ask" or nil -- an emptied selection stays pending, nothing to ask (BMP)
		end
		M.calc_drop(st); return nil
	end
	-- the wait ended on an emptied selection: BMP's simulate returns the empty result, nothing is shown
	if st.asked_at ~= nil and not M.calc_selected(st.key) and now >= st.ready_at then M.calc_drop(st); return nil end
	if st.asked_at ~= nil and st.reply ~= nil and now >= st.ready_at then
		st.score, st.asked_at, st.reply = st.reply, nil, nil
	end
	return nil
end

-- True when the shown number is a range: the server's min is under its max (a NaN score is never a range).
function M.calc_ranged(st)
	return type(st.score) == "number" and type(st.min) == "number" and type(st.max) == "number" and st.min < st.max
end

local function calc_fmt(n, fmt) return fmt and tostring(fmt(n)) or string.format("%.0f", n) end

-- The score row's left text: "" idle, " CALCULATING " while pending, the formatted number once shown; for a range the low end and the
-- separator ("60 - "), the high end being the right text (two nodes because BMP colours each end on its own, CorePreview.lua:224-230).
function M.calc_text(st, fmt)
	if st.asked_at ~= nil then return M.CALCULATING end
	if M.calc_ranged(st) then return calc_fmt(st.min, fmt) .. M.CALC_RANGE_SEP end
	if type(st.score) == "number" then return calc_fmt(st.score, fmt) end
	return ""
end

-- The score the preview must reach to turn gold: the blind's requirement, or in a PvP blind the opponent's shown score (BMP
-- is_enough_to_win: there the blind's chips ARE the enemy score). A hidden opponent score (nil, "???") is no target.
function M.calc_target(in_pvp, requirement, opp_score)
	if in_pvp then return opp_score end
	return requirement
end

-- The score row's width budget: both texts together never pass the column's width (calc_block's minw), so a big range shrinks the
-- numbers instead of widening the HUD. Returns the left and right max widths: a range splits the budget (the left also carries the
-- separator), anything else gives it all to the left text.
M.CALC_WIDTH = 3
function M.calc_maxw(st)
	if st.asked_at == nil and M.calc_ranged(st) then return M.CALC_WIDTH * 0.6, M.CALC_WIDTH * 0.4 end
	return M.CALC_WIDTH, M.CALC_WIDTH
end

-- The score row's right text: the high end of a shown range, else "".
function M.calc_text_max(st, fmt)
	if st.asked_at == nil and M.calc_ranged(st) then return calc_fmt(st.max, fmt) end
	return ""
end

-- "This hand clears the blind": the chips already scored this round plus the hand's score reach the requirement (BMP is_enough_to_win,
-- UtilsPreview.lua:3-12: G.GAME.chips + chips >= G.GAME.blind.chips). All three numbers are the server's: the preview reply's end, the
-- view's roundScore, the view's requirement. A round score that is not a number counts as 0.
local function calc_clears(score, requirement, round_score)
	if type(score) ~= "number" or type(requirement) ~= "number" then return false end
	return (type(round_score) == "number" and round_score or 0) + score >= requirement
end

-- Win colouring of a shown number. The left text is coloured by the low end (a win whatever the rolls do), the right text by the high end
-- (a win if the rolls go well): BMP CorePreview.lua:161-181.
function M.calc_win(st, requirement, round_score)
	if type(st.score) ~= "number" then return false end
	return calc_clears(M.calc_ranged(st) and st.min or st.score, requirement, round_score)
end

function M.calc_win_max(st, requirement, round_score)
	return M.calc_ranged(st) and calc_clears(st.max, requirement, round_score)
end

-- The two texts' colour names, BMP's (CorePreview.lua:224-230): "gold" (G.C.MONEY) for the CALCULATING text (:154-158, juiced like a win)
-- and for an end that clears the blind, else "light" (G.C.UI.TEXT_LIGHT). Returns left, right.
function M.calc_colours(st, requirement, round_score)
	local left = st.asked_at ~= nil or M.calc_win(st, requirement, round_score)
	local right = st.asked_at == nil and M.calc_win_max(st, requirement, round_score)
	return left and "gold" or "light", right and "gold" or "light"
end

-- BMP re-draws a text only when it CHANGES (CorePreview.lua:214-232) and gives it the wobble then: text_super_juice(e, 5) (quiver 0.15 +
-- pulse 0.7, button_callbacks.lua:1955) for a gold text, text_super_juice(e, 0) (cleanup) for a light one. This is the amount of that call,
-- nil while the text is unchanged. The float bob itself is the DynaText's `float = true` (M.calc_dyna).
M.CALC_WOBBLE = 5
function M.calc_wobble(prev, text, colour)
	if type(text) ~= "string" or text == prev then return nil end
	return colour == "gold" and M.CALC_WOBBLE or 0
end

-- The block shows in the blind (see show_calc), when the server has the preview on and
-- the player's Score Preview setting is on. A ruleset with a limited number of presses per game (the server says preview off once they
-- are used up) keeps a press that is pending or shown on screen (holding) until it drops, like BMP keeps the score after removing the
-- button (InterfacePreview.lua:48-49).
-- The Calculate Score button stays on screen whenever the block shows (BMP); pressing it again on the same hand does nothing (calc_press).
function M.calc_visible(preview_enabled, setting_on, show, holding)
	return (preview_enabled ~= false or holding == true) and setting_on == true and show == true
end

-- The block is BUILT only while the player's Score Preview setting is on (BMP InterfacePreview.lua:8-11 returns the vanilla HUD untouched
-- when its preview is off). A hidden block still takes its 1.32 units of layout: the HUD is centred on the screen's left edge (game.lua:2396
-- align 'cli'), so every row above the hand block sits 0.66 higher and every row below 0.66 lower. Off = the vanilla HUD, not a gap.
-- `make` builds the block; returns true when it was appended.
function M.calc_append(nodes, setting_on, make)
	if setting_on ~= true then return false end
	nodes[#nodes + 1] = make()
	return true
end

-- The calc block shows in the blind only: the blind-select screen has no hand to score, and vanilla shows no caption there.
function M.show_calc(view_phase)
	return view_phase == "BLIND_ACTIVE" or view_phase == "PVP_PENDING"
end

-- ---- the model: one pure function of the hud_data --------------------------------------------------------------------------------
-- A lobby its host started alone: the server's own word (view.facts.soloPvp), the same flag END PVP reads. F.take_update_match stores it on
-- the match table (match.solo) and every opponent piece below asks M.is_solo, so there is one reader of the flag and one branch.
function M.solo(view)
	local facts = type(view) == "table" and type(view.facts) == "table" and view.facts or nil
	return facts ~= nil and facts.soloPvp == true
end

function M.is_solo(match) return type(match) == "table" and match.solo == true end

-- Is this a pair match (you and ONE opponent)? The one question every two-player widget asks before it shows: the Lives box's "x vs y",
-- the "Opponent disconnected" / "Opponent reconnected!" modals. The answer is the server's word only: match.mode, the matchStart's own
-- `mode` ("solo" | "pair" | "royale", taken in by messages_lobby apply_start) and match.solo (view.facts.soloPvp). Never a native table.
-- With no match yet or no mode sent, the answer is "pair": what every widget did before modes existed. A caller that must not guess (the
-- away modals on a re-attach, before its matchStart says the mode: lib/hooks/match_clock.lua away_modal_wanted) asks only once S.MATCH is set.
--   CLASS: a widget built for a two-player match showed in a game of three or more ("3 vs 4", "Opponent disconnected" in an 8-seat game)
--   because each screen guessed on its own; every two-player widget now asks this one function.
function M.is_pair(match)
	if type(match) ~= "table" then return true end
	if match.solo == true then return false end
	return match.mode == nil or match.mode == "pair"
end

-- CANCEL MATCH is offered in the Options menu: a live match with an opponent to agree, and no proposal open or pending. Alone there
-- is nobody to agree (the server refuses every proposal), so the button is not built.
function M.cancel_offered(match, cancel_open, cancel_pending)
	return match ~= nil and not M.is_solo(match) and cancel_open == nil and not cancel_pending
end

-- hud_data = { view, match, ante_row, pvp_row, timer_ms, calc = {score, text} }
function M.derive(hud_data)
	hud_data = hud_data or {}
	local view, match = hud_data.view or {}, hud_data.match
	local m = {}
	m.match = match ~= nil
	m.solo = M.is_solo(match)
	m.pair = M.is_pair(match) -- false in a game of three or more and alone: the Lives box shows own lives only (M.lives_nodes)
	-- the target seat's row (the pair's opponent): the messages module's one accessor, handed in (this pure file never requires it)
	local w = hud_data.messages or M.messages
	local target = w ~= nil and w.match_opponent(match) or nil
	-- CLASS: two copies of one server number (the push's match.* and the view's myLives/oppLives) read in opposite orders by the popup and
	-- the box: the box kept the older view's number while the popup followed the push (J: the loser's box never dropped). One order: M.my_lives / M.opp_lives.
	m.lives_me = M.count_text(M.my_lives(view, match))
	m.lives_opp = M.count_text(M.opp_lives(view, target))
	-- The model is always the current push / view. While my own hand is still shown, the DRAWN text waits (M.apply_model's render hold),
	-- like the "-N" cue (M.lives_drain): nothing decides anything from the drawn text, it is presentation timing only.
	local row = hud_data.pvp_row or hud_data.ante_row
	-- WHOSE clock the box shows: always MINE, as in BMP 1.0.6 (ui/game/timer.lua:78-90: the box reads only PVP.GAME.timer, the local player's own
	-- number, for the presser and the pressed alike; pressing only flips timer_started and the box colour/pulse, set_timer_box :291-310).
	-- CLASS: the box swapped to a second source (the opponent's clock) while only theirs ran, so at the press it showed their number (placeholder
	-- until a push) and our own server number only came back once their clock stopped. The opponent's clock is the hover line (opp_clock_text).
	local oc = type(hud_data.opp_clock) == "table" and hud_data.opp_clock or nil
	-- CLASS: a second copy of server truth (hud_data.timer_ms, the last ms any row carried) filled the box whenever no row was built, so it
	-- showed a stale number until an unrelated clock event (the opponent's clock running) built a row again. The box shows the row built from
	-- THIS view's clock, or "-": nothing is remembered here (hud_data.timer_ms now only answers "is the lobby timed", calc_timed).
	m.timer_text = M.timer_text(row and row.ms)
	-- colour only (never a gate): the "can" highlight and "their clock runs" are the server's own words in the view
	-- (actions.canTimerOpponent / opponentTimerRunning), never a clock push remembered here
	local can = w ~= nil and w.can_timer_opponent(view) == true
	local opp_running = w ~= nil and w.opponent_timer_running(view) == true
	-- short of the PvP blind there is ONE countdown (BMP): the row runs for the presser too, and the view says who is on the clock
	local mine_running = row ~= nil and row.running == true and not (opp_running and hud_data.pvp_row == nil)
	m.timer_label = (opp_running and hud_data.pvp_row == nil) and M.TIMER_LABEL_THEIRS or M.TIMER_LABEL_MINE
	m.timer_state = M.timer_state({ can = can, mine = mine_running, opp = opp_running })
	m.timer_pressable = M.timer_pressable()
	local tms = row and row.ms
	local tip = M.timer_tip({ over = type(tms) == "number" and tms <= 0, mine = mine_running, can = can, opp = opp_running })
	m.timer_tip1, m.timer_tip2 = tip[1], tip[2]
	-- CLASS: one kind of number written by two formatters: mine read "150" in the box and theirs "3:30" in its hover. Both are M.timer_text.
	m.opp_clock_text = M.timer_text(oc and oc.ms) -- their clock for the timer hover ("-" until one is pushed)
	m.opp_clock_running = oc ~= nil and oc.running == true
	local ms = row and row.ms
	m.timer_over = type(ms) == "number" and ms <= 0
	local opp = target and target.opp or {}
	local ready = nil; if w ~= nil then _, ready = w.pvp_ready(view) end -- the opponent's Ready is the view's (pvpReady), never a pushed copy
	m.loc_text = M.location_text(opp.phase, ready)
	local facts = type(view.facts) == "table" and view.facts or {}
	m.loc_hidden = facts.opponentLocationHidden == true
	m.show_loc = M.location_row_shown(m.loc_hidden, hud_data.screen, hud_data.prev_loc)
	m.opp_name = w ~= nil and w.opponent_display(view, match) or nil -- the shared reader, cut to fit, "Opponent" until the server names one
	m.enemy_hands = opp.handsLeft ~= nil and M.count_text(opp.handsLeft) or "?"
	m.preview_enabled = facts.previewEnabled ~= false
	m.in_blind = view.phase == "BLIND_ACTIVE" or view.phase == "PVP_PENDING"
	m.show_calc = M.show_calc(view.phase)
	m.opp_blind_key = M.blind_key(opp.blindKey)
	m.opp_pvp_blind = opp.pvpBlind == true -- the server's flag: the opponent's blind is the PvP blind (never read off the key)
	return m
end

-- ---- presentation effects (BMP 1.0.6): pure state in, state out; the clock and the server values are passed in -------------------

-- BMP PVP.UI.ease_enemy_score (ui/game/blind_hud.lua:271): the enemy score counts from what is shown to the new server score over
-- the style table's length while both are plain numbers; a larger (non-plain) score is set at once; a newer score replaces the count in flight.
-- The length is the style table's (present_style.lua STYLE.opp_score.seconds); `secs` is passed in, this default only backs a bare call.
M.EASE_SECONDS = 0.3
M.PLAIN_LIMIT = 100000000000 -- G.E_SWITCH_POINT: from here the game's own number format switches to scientific

local function plain(n) return type(n) == "number" and n == n and n > -M.PLAIN_LIMIT and n < M.PLAIN_LIMIT end

-- st = { shown = number|nil, target = number|nil, ease = { from, to, t0 }|nil }; the fresh state shows nothing ("???").
function M.ease_new() return { shown = nil, target = nil, ease = nil } end

-- The value on screen at `now` (seconds): linear along the count, the target once it is over, nil while hidden.
function M.ease_value(st, now)
	local e = st.ease
	if not e then return st.shown end
	local p = (now - e.t0) / (e.secs or M.EASE_SECONDS)
	if p >= 1 then return e.to end
	if p <= 0 then return e.from end
	return math.floor(e.from + (e.to - e.from) * p)
end

-- What the PvP blind panel shows of the opponent, as one comparable string: their score, their hands left, their lives. The panel jumps
-- when this changes and at no other push: the seat's summary also carries money, phase and place, which the panel does not show.
--   CLASS: "the summary changed" was read as "the panel changed", so the score twitched on every coin the opponent earned.
function M.panel_key(row)
	local o = type(row) == "table" and row.opp or nil
	if type(o) ~= "table" then return nil end
	return tostring(o.roundScore) .. "|" .. tostring(o.handsLeft) .. "|" .. tostring(row.lives)
end

-- Feed the server's score for this frame. Returns the NEW state (never mutates) and whether a new server value arrived.
-- raw = the server score or nil (withheld this frame); a change of value starts a count from what is shown right now.
-- Nothing here resets on its own: leaving the PvP blind (F.match_hud_blind(nil)) drops the state. The boss-defeat ante flip is NOT a new blind.
-- A withheld score (nil) is "no news", never "back to zero": the number already shown stays (the view and the push disagree for a frame at
-- a hand's end, and the next value must count on from what the player saw).
--   CLASS: the boss-defeat ante flip was read as a new blind (and "not told right now" as a reset), throwing the shown total away.
function M.ease_feed(st, raw, now, secs)
	secs = secs or M.EASE_SECONDS
	if type(raw) ~= "number" then return st, false end
	if st.target == raw or (raw ~= raw and st.target ~= st.target and st.target ~= nil) then -- nan equals itself here
		if st.ease and now - st.ease.t0 >= (st.ease.secs or secs) then return { shown = st.ease.to, target = raw, ease = nil }, false end
		return st, false
	end
	local from = M.ease_value(st, now)
	if from == nil then from = 0 end -- BMP's enemy score starts at "0" at the blind's start
	if not (plain(from) and plain(raw)) then return { shown = raw, target = raw, ease = nil }, true end
	return { shown = from, target = raw, ease = { from = from, to = raw, t0 = now, secs = secs } }, true
end

-- BMP PVP.UI.ease_lives (ui/game/functions.lua:417): the popup text and colour name for MY lives changing; nil when nothing to show
-- (first read, unknown value, no change). colour is the G.C key: IMPORTANT for a gain, RED for a loss.
function M.life_delta(prev, cur)
	if type(prev) ~= "number" or type(cur) ~= "number" or prev == cur then return nil end
	local d = cur - prev
	return { delta = d, text = (d < 0 and "-" or "+") .. string.format("%d", math.abs(d)), colour = d < 0 and "RED" or "IMPORTANT",
		scale = 1, hold = 0.7, sounds = { { "highlight2", 0.685, 0.2 }, { "generic1" } } }
end

-- "Did I lose a life" is answered server-vs-server: the push that writes match.yourLives (pvpResult, lifeLost) compares the number before
-- it with the number it carries (life_delta) and hands the cue to the HUD (lib/hooks/match_push.lua take_my_lives -> F.hud_lives_cue).
-- Nothing on the HUD side remembers a "last read" number to compare against.
--   CLASS: a second copy of server truth (the HUD's last-read lives) drifted from the push, so the cue depended on which frame read it.
-- One frame's step of the waiting cues: returns the queue to keep and the list to play now.
--   showing = my own hand is still being shown (its count-up has not finished): the cues wait, so a life that hand cost pops when the
--             count-up ends, never ahead of the score that decided it.
--   build   = a HUD (re)build frame (silent refresh): nothing is played and nothing is dropped.
--   mute    = the match-end screen is pending/up: the waiting cues are dropped (BMP's loseGame / winGame show none).
local NONE = {} -- "nothing to play this frame": one shared empty list, never written (callers only iterate it)
function M.lives_drain(queue, showing, mute, build)
	queue = queue or {}
	if showing or build or #queue == 0 then return queue, NONE end
	if mute then return {}, NONE end
	return {}, queue
end

-- The fields whose DRAWN text holds while my own hand is still shown: both lives numbers wait for that hand's count-up, so the hand's
-- consequence never shows behind it (bdf14eab7), and the box and its "-N" cue (M.lives_drain) move together.
--   CLASS: a render hold is presentation timing, not a second copy of server truth: nothing reads hm.lives_* to decide anything, and the
--   model (M.derive) is always the current push / view; the hold only delays when the drawn text takes it.
M.HELD_WHILE_SHOWING = { lives_me = true, lives_opp = true }

-- Copy one frame's derived model `m` onto the drawn model `hm`. `keys` = the keys the previous frames copied (updated in place): a key the
-- derive no longer sets is cleared from hm, so a derived field can never be left out of the HUD. showing = my own hand is still shown:
-- a HELD_WHILE_SHOWING field already drawn keeps its text this frame (a field never drawn yet takes the model's).
function M.apply_model(hm, m, keys, showing)
	local hold = showing == true
	for k in pairs(keys) do
		if m[k] == nil and not (hold and M.HELD_WHILE_SHOWING[k] and hm[k] ~= nil) then hm[k] = nil; keys[k] = nil end
	end
	for k, v in pairs(m) do
		keys[k] = true
		if not (hold and M.HELD_WHILE_SHOWING[k] and hm[k] ~= nil) then hm[k] = v end
	end
end

-- The survivor's notice when the opponent lost their last life to a blind the other side is still playing (BMP ui/game/pending_death.lua:25-
-- 33 + localization k_pvp_pending_death_survivor): scale 0.5, held 8 s, 1.5 above the played-cards area, in the text colour attention_text
-- defaults to. Plain data; the shell passes it to attention_text.
M.SURVIVOR_NOTICE = { text = "Opponent lost their last life to the blind, finish this blind to end the game!", scale = 0.5, hold = 8, offset_y = -1.5 }

-- BMP's PvP-blind countdown (ui/game/timer.lua:107-179): each second the number is shown centred on the played-cards area (scale 5,
-- held 0.85 s, MULT backdrop) with tarot2 at pitch 1 / volume 0.4. The server publishes WHEN the blind opens (pvpCountdown.startsAtMillis);
-- the digit shown is a pure function of the milliseconds left, nil once it is zero.
-- BMP runs the countdown on the blind select screen and starts the blind from its callback at zero (start_pvp_countdown(begin_pvp_blind)):
-- `waits` are the pushes that open or follow the blind's entry; while a countdown runs they are kept, in order, and routed at zero.
M.COUNTDOWN = { scale = 5, hold = 0.85, backdrop = "MULT", sound = { "tarot2", 1, 0.4 }, timer = "REAL",
	waits = { update = true, pvpReady = true } }
-- Whether a push of `push_type` waits for the countdown (`counting` = a countdown is running). Pure.
function M.countdown_holds(counting, push_type)
	return counting == true and M.COUNTDOWN.waits[push_type] == true
end
function M.countdown_digit(remaining_ms)
	if type(remaining_ms) ~= "number" or remaining_ms ~= remaining_ms or remaining_ms <= 0 then return nil end
	return math.ceil(remaining_ms / 1000)
end

-- The timer-start cue (BMP 1.0.6 networking/action_handlers.lua:752-787 action_start_ante_timer, timersfx option 1 = always, the default):
-- when a clock is started or resumed by its button (the server marks that push `started`), BOTH players hear three rising steps 0.15 s (game-speed scaled) apart, each a timpani and a
-- generic1 (pitch base + step * i, volume 0.7). Pause, expiry and a repeated running push make no sound (BMP drops a start while the
-- clock already runs, :760-762; a pause has no sfx). One style for every clock: the ante clock and the PvP speed clock alike.
M.TIMER_START = { steps = 3, gap = 0.15, volume = 0.7, sounds = { { "timpani", 0.55, 0.25 }, { "generic1", 0.75, 0.25 } } }

-- The sound rows of one start, in order: { delay = <seconds after the start, before game-speed scaling>, code, pitch, volume }. Pure.
function M.timer_start_cues()
	local t, rows = M.TIMER_START, {}
	for i = 1, t.steps do
		for _, s in ipairs(t.sounds) do
			rows[#rows + 1] = { delay = t.gap * (i - 1), code = s[1], pitch = s[2] + s[3] * i, volume = t.volume }
		end
	end
	return rows
end

-- MY lives as a number: the push's (match.yourLives) wins, the view's only while no push number exists (the first value, or a run with no match context); nil when unknown.
function M.my_lives(view, match)
	local n = match and match.yourLives
	if type(n) ~= "number" then n = view and view.myLives end
	return type(n) == "number" and n or nil
end

-- The target seat's lives, same order as my_lives: its roster row's (the push's), the view's only while the row has none. `target` = the row
-- messages.match_opponent answers (nil = no target).
function M.opp_lives(view, target)
	local n = target and target.lives
	if type(n) ~= "number" then n = view and view.oppLives end
	return type(n) == "number" and n or nil
end

-- ---- node builders ---------------------------------------------------------------------------------------------------------------

-- The Lives box's number row (BMP game_state.lua:430): own lives, "vs", opponent lives, separated by 0.05 spacers (no literal
-- spaces); numbers max 0.5 wide. Five nodes: [1] own, [2] spacer, [3] "vs", [4] spacer, [5] opponent. text bound to `ref` (the model).
-- Anything but a pair (ref.pair == false from M.derive, or ref.solo): one node, own lives only. A model with no pair field is a pair.
function M.lives_nodes(kit, ref)
	local UIT, C = kit.UIT, kit.C
	if ref.solo == true or ref.pair == false then -- alone or three or more seats: own lives only, no "vs" and no opponent number
		return { { n = UIT.T, config = { ref_table = ref, ref_value = "lives_me", scale = 0.64, colour = C.IMPORTANT, shadow = true, maxw = 0.5 } } }
	end
	return {
		{ n = UIT.T, config = { ref_table = ref, ref_value = "lives_me", scale = 0.64, colour = C.IMPORTANT, shadow = true, maxw = 0.5 } },
		{ n = UIT.B, config = { w = 0.05, h = 0.05 } },
		{ n = UIT.T, config = { text = "vs", scale = 0.32, colour = C.UI.TEXT_DARK, shadow = true } },
		{ n = UIT.B, config = { w = 0.05, h = 0.05 } },
		{ n = UIT.T, config = { ref_table = ref, ref_value = "lives_opp", scale = 0.64, colour = C.RED, shadow = true, maxw = 0.5 } },
	}
end

-- The row that holds them: BMP's fixed 1.2 x 0.664 box. `own` replaces node [1] (the kept vanilla DynaText).
function M.lives_row(kit, ref, own)
	local nodes = M.lives_nodes(kit, ref)
	if own then nodes[1] = own end
	return { n = kit.UIT.R, config = { align = "cm", minw = 1.2, maxw = 1.2, minh = 0.664 }, nodes = nodes }
end

-- The Lobby Info button (MPAPI hud.toml): BLUE, 1.5 x 1.2, between Run Info and Options.
function M.lobby_button(kit)
	local UIT, C = kit.UIT, kit.C
	return { n = UIT.R, config = { id = "slatro_lobby_info_button", align = "cm", minh = 1.2, minw = 1.5, padding = 0.05, r = 0.1,
			hover = true, colour = C.BLUE, button = "slatro_lobby_info", shadow = true }, nodes = {
		{ n = UIT.R, config = { align = "cm", padding = 0, maxw = 1.4 }, nodes = {
			{ n = UIT.T, config = { text = "Lobby", scale = 0.48, colour = C.UI.TEXT_LIGHT, shadow = true } } } },
		{ n = UIT.R, config = { align = "cm", padding = 0, maxw = 1.4 }, nodes = {
			{ n = UIT.T, config = { text = "Info", scale = 0.4, colour = C.UI.TEXT_LIGHT, shadow = true } } } },
	} }
end

-- The "simulated latency" marker: nil while the option is Off (or not a positive number), else the HUD text.
function M.latency_marker(ms)
	if type(ms) ~= "number" or ms <= 0 then return nil end
	return string.format("%d", ms) .. " ms"
end

-- The marker: one ORANGE line floating at the top-centre of the screen (a UIBox of its own, so the HUD columns gain no height).
-- `ref.latency_text` is the live text; `func` is the per-frame G.FUNCS name that removes the label when the HUD or the option is gone.
function M.latency_label(kit, ref, func)
	local UIT, C = kit.UIT, kit.C
	return { n = UIT.ROOT, config = { align = "cm", padding = 0.05, colour = C.CLEAR, id = "slatro_latency_marker", func = func }, nodes = {
		{ n = UIT.T, config = { text = "Simulated latency ", scale = 0.3, colour = C.ORANGE, shadow = true } },
		{ n = UIT.T, config = { ref_table = ref, ref_value = "latency_text", scale = 0.3, colour = C.ORANGE, shadow = true } } } }
end

function M.latency_placement(attach) return { align = "tm", offset = { x = 0, y = 0.05 }, major = attach, bond = "Weak" } end

-- Whether the floating label should still exist.
function M.latency_label_alive(hud_up, text) return hud_up == true and text ~= nil end

-- The Calculate Score block, BMP's shape (compatibility/Preview/InterfacePreview.lua:5-66): ONE row (padding 0) holding the score row
-- (padding 0.1, a minh 0.5 column with the 0.5-scale text) and the button row (padding 0.1, a column minh 0.42 / minw 3 / maxw 4.5 /
-- padding 0.05 / r 0.02, RED, hover, shadow, text 0.36 "Calculate Score"). Appended to the vanilla HUD's hand_text_area column, the node
-- BMP's path contents.nodes[1].nodes[1].nodes[4].nodes[1] reaches (M.calc_parent finds it by structure first, that path second).
-- The score text as BMP builds it (InterfacePreview.lua:83-126): an O node whose DynaText floats (the bob), has a shadow, TEXT_LIGHT, scale
-- 0.5 and a max width (2 for the high end; 4 for the left, which also carries CALCULATING, BMP's middle text).
-- BMP CorePreview.lua:214-232 on one score text node `o` (an O node): when the text differs from what THIS drawn object last showed
-- (obj.slatro_drawn, so a rebuilt HUD or a block shown after being hidden draws it afresh) re-read it, shrink it to maxw, set its colour
-- (env.gold / env.light by `name`) and wobble it (env.juice(o, amount), skipped when env.pulse_blocked). Nothing happens while `vis` is
-- false or the node has no object. Returns true when it drew.
function M.calc_redraw(o, text, name, vis, env, maxw)
	local obj = o and o.config and o.config.object
	if not vis or not obj then return false end
	local amount = M.calc_wobble(obj.slatro_drawn, text, name)
	if not amount then return false end
	if maxw then obj.config.maxw = maxw end -- the width budget for this text (calc_maxw)
	obj.scale = obj.config.scale
	obj:update_text()
	if obj.config.maxw and obj.config.W then
		obj.scale = obj.config.scale * math.min(1, obj.config.maxw / obj.config.W)
		obj:update_text(true)
	end
	obj.colours = { name == "gold" and env.gold or env.light }
	if not env.pulse_blocked and env.juice then pcall(env.juice, o, amount) end
	obj.slatro_drawn = text
	return true
end

-- No non_recalc: vanilla's non_recalc path (engine/ui.lua:654-657) only ever updates the slot's WIDTH, so a text laid out blank keeps
-- height 0 for good and hangs below its row over the button. A text change re-lays out the box instead (BMP InterfacePreview.lua does
-- the same); the score column's fixed minw/minh (calc_block) keep that re-layout from moving anything, so the HUD does not shake.
function M.calc_dyna(kit, id, ref, field, maxw)
	return { n = kit.UIT.O, config = { id = id, object = kit.dyna({ string = { { ref_table = ref, ref_value = field } },
		colours = { kit.C.UI.TEXT_LIGHT }, shadow = true, float = true, scale = 0.5, maxw = maxw }) } }
end

function M.calc_block(kit, ref)
	local UIT, C = kit.UIT, kit.C
	return { n = UIT.R, config = { id = "slatro_calc_block", align = "cm", padding = 0, func = "slatro_calc_block" }, nodes = {
		{ n = UIT.R, config = { id = "slatro_calc_score_wrap", align = "cm", padding = 0.1 }, nodes = {
			{ n = UIT.C, config = { id = "slatro_calc_score", align = "cm", minh = 0.5, minw = M.CALC_WIDTH }, nodes = {
				M.calc_dyna(kit, "slatro_calc_line", ref, "calc_text", M.CALC_WIDTH),
				M.calc_dyna(kit, "slatro_calc_line_max", ref, "calc_text_max", M.CALC_WIDTH * 0.4) } } } },
		{ n = UIT.R, config = { id = "slatro_calc_button_wrap", align = "cm", padding = 0.1 }, nodes = {
			{ n = UIT.C, config = { id = "slatro_calc_button", align = "cm", minh = 0.42, minw = 3, maxw = 4.5, padding = 0.05, r = 0.02, hover = true,
					colour = C.RED, button = "slatro_calc_score", shadow = true }, nodes = {
				{ n = UIT.R, config = { align = "cm" }, nodes = {
					{ n = UIT.T, config = { text = "Calculate Score", scale = 0.36, colour = C.UI.TEXT_LIGHT, shadow = true } } } } } } } },
	} }
end

-- The node the block is appended to: the child of the hand block that holds the chips x mult row (found by structure: the column under
-- hand_text_area), else BMP's literal path from the HUD root. nil when neither shape is there (the HUD drifted: no block, no crash).
function M.calc_parent(def, find, by_id)
	local area = find(def, by_id("hand_text_area"))
	local col = area and area.nodes and area.nodes[1]
	if col and type(col.nodes) == "table" then return col.nodes end
	local n = def and def.nodes
	n = n and n[1] and n[1].nodes; n = n and n[1] and n[1].nodes; n = n and n[4] and n[4].nodes; n = n and n[1] and n[1].nodes
	return type(n) == "table" and n or nil
end

-- The enemy-location row (PvP ui/game/enemy_location.lua value_nodes :54-83, API row_content :37-45), the vanilla round-score row's content
-- in BMP's shape: C{padding 0.1} > stake chip, labels C{minw 1.2} (two 0.42 lines, maxw 1.2), value box C{minw 2.8, minh 0.7, BOSS_DARK}
-- holding C{maxw 2.2, cm} > the chips/location text. `parts` = { stake, l1, l2, chips } are the nodes to keep (the vanilla stake sprite,
-- the two label text nodes, the chips text node). The blind icon slot (a 0.1 gap + the 0.4 icon) is NOT built here: slatro_chips_or_loc
-- adds it to the value box when the icon should show and removes it when it should not (BMP MPAPI adds/removes its icon node the same way).
-- The root carries config.func = "slatro_loc_hover" (BMP's self-clearing hover func, API :105/:128): its first run wires the hover.
M.GAP_ID = "slatro_loc_gap"
-- The icon slot's two fixed widths: the 0.1 gap and the 0.4 icon. The slot is added at this size and removed whole, never resized.
-- A slot built 0 wide hands its sprite T.w = 0 (engine/ui.lua initialize_VT :508 hard_set_T), and smods draws an AnimatedSprite
-- VT.w^2 / T.w wide (src/overrides.lua draw_self :3044-3051) = NaN = nothing, until something re-lays the box out at 0.4.
M.SLOT_GAP_W, M.SLOT_ICON_W = 0.1, 0.4

-- Point a live text node at another table/field (the round-score box: the location text between blinds, the chips in a blind) and make
-- the layout agree in the SAME call: the engine re-lays a text node out only when the new string's length differs from prev_value, and
-- clearing prev_value (needed so the engine re-reads the node) turns that recalc off, so a bare rebind drew the new text, at the new
-- scale, inside the old text's box for a frame or more (the round score "jerked" into place at Select Blind).
-- e = the node; scale / colour optional; prepare(e) optional, runs once the binding is set and before the layout (the chips scale).
-- Returns true when it rebound (nothing is touched in the steady state).
--   CLASS: a node rebound without the layout recalculated in the same step (the rebind turned the engine's own recalc off).
function M.rebind_value(e, ref_table, ref_value, scale, colour, prepare)
	local cfg = e.config
	if cfg.ref_table == ref_table and cfg.ref_value == ref_value then return false end
	cfg.ref_table, cfg.ref_value, cfg.prev_value = ref_table, ref_value, nil
	if scale ~= nil then cfg.scale = scale end
	if colour ~= nil then cfg.colour = colour end
	if prepare then prepare(e) end
	if e.update_text then e:update_text() end -- the new string and its drawable, so the layout below measures the new text
	if e.UIBox and e.UIBox.recalculate then e.UIBox:recalculate() end
	return true
end

function M.location_row(kit, parts)
	local UIT, C = kit.UIT, kit.C
	local value = { { n = UIT.C, config = { maxw = 2.2, align = "cm" }, nodes = { parts.chips } } }
	local nodes = {}
	if parts.stake then nodes[#nodes + 1] = parts.stake end
	nodes[#nodes + 1] = { n = UIT.C, config = { align = "cm", minw = 1.2 }, nodes = {
		{ n = UIT.R, config = { align = "cm", padding = 0, maxw = 1.2 }, nodes = { parts.l1 } },
		{ n = UIT.R, config = { align = "cm", padding = 0, maxw = 1.2 }, nodes = { parts.l2 } } } }
	nodes[#nodes + 1] = { n = UIT.C, config = { align = "cm", minw = 2.8, minh = 0.7, r = 0.1, colour = C.DYN_UI and C.DYN_UI.BOSS_DARK or C.BLACK },
		nodes = value }
	return { n = UIT.C, config = { align = "cm", padding = 0.1, id = M.ROW_ID, func = M.HOVER_FUNC }, nodes = nodes }
end

-- ---- the hover popup (BMP 1.0.6: API ui/enemy_location.lua build_popup :115-121 + hover func :128-162, PvP ui/game/enemy_location.lua :87-107) --------------------------
-- Hovering the location row (between blinds AND in a blind: BMP wires both states) opens a box ABOVE the row: the opponent's name where
-- the row says "Enemy location", then the same value swatch (location text + blind icon). Built on each hover, so the name is fresh.
M.ROW_ID = "slatro_loc_row" -- the location row root; its config.func wires the hover once (BMP: config.func = mpapi_enemy_location_hover_<n>, cleared after the first run)
M.HOVER_FUNC = "slatro_loc_hover"

-- The popup's stacked row (BMP MPAPI.enemy_location_row :197-199: R{cm, 0.05} > row_content(nil, name label, value nodes, minw 2.8)).
-- p = { name = string, ref = the model table holding `loc_text`, icon = the icon-slot node (sprite, key text or empty placeholder) }.
function M.popup_rows(kit, p)
	local UIT, C = kit.UIT, kit.C
	-- BMP value_nodes (PvP :54-83): C{maxw 2.2, cm} > T, then the 0.1 spacer and the icon slot, three siblings (only the text is capped)
	local value = { { n = UIT.C, config = { maxw = 2.2, align = "cm" }, nodes = { { n = UIT.T, config = { id = p.id or "slatro_loc_popup_value",
		ref_table = p.ref, ref_value = p.field or "loc_text", scale = p.scale or 0.35, colour = C.WHITE, shadow = true } } } },
		{ n = UIT.B, config = { w = 0.1, h = 0.1 } } }
	if p.icon then value[3] = p.icon end
	return { { n = UIT.R, config = { align = "cm", padding = 0.05 }, nodes = { { n = UIT.C, config = { align = "cm", padding = 0.1 }, nodes = {
		{ n = UIT.C, config = { align = "cm", minw = 1.2 }, nodes = {
			{ n = UIT.R, config = { align = "cm", padding = 0, maxw = p.name_w or 1.2 }, nodes = {
				{ n = UIT.T, config = { text = tostring(p.name or ""), scale = 0.42, colour = C.UI.TEXT_LIGHT, shadow = true } } } } } },
		{ n = UIT.C, config = { align = "cm", minw = 2.8, minh = 0.7, r = 0.1, colour = C.DYN_UI and C.DYN_UI.BOSS_DARK or C.BLACK },
			nodes = value } } } } } }
end

-- The timer hover's hint lines (BMP on_demand_tooltip text), bound to the model's timer_tip1 / timer_tip2 so an open popup follows the state.
function M.tip_rows(kit, ref)
	local UIT, C = kit.UIT, kit.C
	local function line(field)
		return { n = UIT.R, config = { align = "cm", padding = 0.03 }, nodes = { { n = UIT.T, config = { id = "slatro_" .. field,
			ref_table = ref, ref_value = field, scale = 0.28, colour = C.WHITE, shadow = true } } } }
	end
	return { line("timer_tip1"), line("timer_tip2") }
end

-- The whole TIMER hover: the HEADLINE is the opponent's live clock (name left, their time big, bound to ref.opp_clock_text each frame),
-- then the state hint and the compare table. A solo match has no opponent: the hint alone.
function M.timer_hover_rows(kit, ref, name, solo)
	local rows = {}
	if not solo then
		rows[#rows + 1] = M.popup_rows(kit, { name = tostring(name or "?") .. "'s timer", name_w = 2.6, ref = ref, field = "opp_clock_text", id = "slatro_timer_popup_value", scale = 0.5 })[1]
	end
	for _, r in ipairs(M.tip_rows(kit, ref)) do rows[#rows + 1] = r end
	return rows
end

-- The popup box (BMP build_popup): ROOT { cm, padding 0.1, BOSS_MAIN, r 0.25, emboss 0.05, minw 3.5 }.
function M.popup_definition(kit, rows)
	local C = kit.C
	return { n = kit.UIT.ROOT, config = { align = "cm", padding = 0.1, colour = C.DYN_UI and C.DYN_UI.BOSS_MAIN or C.L_BLACK, r = 0.25,
		emboss = 0.05, minw = 3.5 }, nodes = rows }
end

-- Where it opens: align 'tm' with offset y -0.15 puts its bottom edge just above the row's top edge (BMP build_popup's comment).
function M.popup_placement(major)
	return { align = "tm", offset = { x = 0, y = -0.15 }, major = major }
end

-- BMP's hover wiring (the G.FUNCS[hover_func_name] body): the row node is collidable and hoverable, hover opens the popup once
-- (ctl.popup), stop_hover and remove close it. build(node) -> the popup UIBox or nil (a failed build is swallowed, as BMP's pcall).
function M.messages_hover(e, ctl, build)
	e.config.func = nil
	e.states.collide.can = true
	e.states.hover.can = true
	local function close()
		if ctl.popup then
			pcall(function() ctl.popup:remove() end)
			ctl.popup = nil
		end
	end
	local old_hover = e.hover
	e.hover = function(self, ...)
		if old_hover then old_hover(self, ...) end
		if not ctl.popup then
			local okb, popup = pcall(build, self)
			if okb and popup then ctl.popup = popup end
		end
	end
	local old_stop = e.stop_hover
	e.stop_hover = function(self, ...)
		if old_stop then old_stop(self, ...) end
		close()
	end
	local old_remove = e.remove
	e.remove = function(self, ...)
		close()
		return old_remove(self, ...)
	end
end

-- The 0.4 x 0.4 blind icon node around a Sprite/AnimatedSprite object (vanilla's stake chip node shape).
function M.icon_node(kit, obj)
	return { n = kit.UIT.O, config = { id = "slatro_enemy_blind_icon", w = 0.4, h = 0.4, object = obj, can_collide = false } }
end

-- The two Lobby Info cards' data from server fields only: me = { name, lives, skips (facts.blindsSkipped), best }, the opponent =
-- { name, lives, skips (facts.opponent.blindsSkipped), best (the target row's opp.bestPvpScore) }. msgs is the messages module the caller injects
-- (its score_text formats a score, opponent_display names the opponent); this pure file never requires it itself, because a bare
-- require("messages") only resolves under the spec runner's package.path and crashes in the game.
function M.players(view, match, username, msgs, best)
	view, match = view or {}, match or {}
	local facts = type(view.facts) == "table" and view.facts or {}
	local ofacts = type(facts.opponent) == "table" and facts.opponent or {}
	local me = { name = username or "You", lives = M.my_lives(view, match), skips = facts.blindsSkipped }
	local score_text = msgs.score_text
	if best ~= nil then me.best_text = score_text(best) end
	local target = msgs.match_opponent(match)
	local o = target and target.opp or {}
	local opp = { name = msgs.opponent_display(view, match), lives = M.opp_lives(view, target), skips = ofacts.blindsSkipped }
	if o.bestPvpScore ~= nil then opp.best_text = score_text(o.bestPvpScore) end
	if M.is_solo(match) then return { me } end -- alone: one card
	return { me, opp }
end

-- The time left on an anchored view clock ({ budgetMillis, elapsedMillis, running, at, ageMs }, hooks/match_clock.lua anchor) at link-clock
-- second `t`: a running clock counts down from the view's own fields, a stopped one holds. Pure.
local function left_at(c, t)
	local elapsed = c.elapsedMillis or 0
	if c.running then elapsed = elapsed + (c.ageMs or 0) + math.max(0, (t - c.at) * 1000) end
	return math.max(0, (c.budgetMillis or 0) - elapsed)
end

-- Did the SERVER move this clock between two views? `prev` / `cur` = the anchored clock of the previous and the new view (nil = none).
-- Server-vs-server only: the previous view's clock counted forward to the new view's arrival is what the server owed us; the new view's
-- clock at that moment is what it says. They differ by more than CLOCK_JUMP_TOLERANCE_MS = time was added or taken (BMP restore_timer /
-- consume_timer juice the number). No juice: no clock on either side, a clock that was not running and now is (a start is
-- timer_start_cue's), a clock that was running and now is stopped (the stop is at the server's instant, which a late-arriving view
-- cannot place against our arrival time: lead, noHands, pvp, paused, expired), or a clock the match end stopped. Pure.
M.CLOCK_JUMP_TOLERANCE_MS = 1000
function M.clock_jump(prev, cur)
	if type(prev) ~= "table" or type(cur) ~= "table" then return false end
	if prev.stoppedBy == "matchEnd" or cur.stoppedBy == "matchEnd" then return false end
	if cur.running ~= prev.running then return false end
	local owed = left_at(prev, cur.at)
	local says = left_at(cur, cur.at)
	return math.abs(says - owed) > M.CLOCK_JUMP_TOLERANCE_MS
end

-- One player card of the Lobby Info overlay: name, lives, skips, Best PvP Score (no Elo). `p` = { name, lives, skips, best }.
function M.info_rows(p)
	p = p or {}
	return {
		tostring(p.name or "?"),
		"Lives: " .. M.count_text(p.lives),
		"Skips: " .. M.count_text(p.skips),
		"Best PvP Score: " .. (p.best_text or "-"),
	}
end

-- BMP's message modal body (ui/node_builders.lua:45-129, overlay_message / overlay_message_countdown): a centred column, padding 0.2,
-- of a "MULTIPLAYER" row (scale 0.8, padding 0.2), one row per message line (scale 0.6, padding 0.1) and, when a countdown node is
-- handed over, its row (padding 0.2). Every text is G.C.UI.TEXT_LIGHT. PURE: (kit, lines, countdown node | nil) -> the `contents` list
-- create_UIBox_generic_options takes.
M.MODAL = { title = "MULTIPLAYER", title_scale = 0.8, line_scale = 0.6, count_scale = 0.7 }
function M.modal_contents(kit, lines, countdown)
	local UIT = kit.UIT
	local light = kit.C.UI.TEXT_LIGHT
	local function txt(s, scale) return { n = UIT.T, config = { text = s, scale = scale, colour = light } } end
	local nodes = { { n = UIT.R, config = { align = "cm", padding = 0.2 }, nodes = { txt(M.MODAL.title, M.MODAL.title_scale) } } }
	for _, l in ipairs(lines) do
		nodes[#nodes + 1] = { n = UIT.R, config = { align = "cm", padding = 0.1 }, nodes = { txt(l, M.MODAL.line_scale) } }
	end
	if countdown ~= nil then nodes[#nodes + 1] = { n = UIT.R, config = { align = "cm", padding = 0.2 }, nodes = { countdown } } end
	return { { n = UIT.C, config = { align = "cm", padding = 0.2 }, nodes = nodes } }
end

-- ---- Run Info through our own waits ---------------------------------------------------------------------------------------------------
-- The HUD's Run Info button is a controller click, and the controller refuses every click while ANY lock is set (engine/controller.lua
-- L_cursor_press). Three locks are ours and mean only "a server answer is on its way": the held action (slatro_action), the PvP countdown
-- (enter_pvp, BMP's feel) and the boss-tag pick's wait (slatro_boss_tag). Run Info only draws; opening it pauses the game, which an Escape
-- press already does under the same locks, and a held action's reply waits out a pause (lib/action.lua must_wait). So a left press on the
-- button is let through when the soft locks are the ONLY locks held. Still refused (see below): frame, load, the run start's reply wait,
-- the screen wipe, enter_pvp and any unknown lock.
-- Vanilla's own ANIMATION locks join them. Each is set by one button/card action and released by an event a few
-- frames later (use button_callbacks.lua:2187, selling_card card.lua:1591, toggle_shop :2483, skip_blind :2742, boss_reroll :2805, shop_reroll
-- :2857, edition card.lua:433, seal :469, no_space misc_functions.lua:884). Escape already opens the pause menu under every one of them
-- (controller.lua:788 runs before the lock test at :801), and the release events sit on the game timer, so a pause only delays them.
-- Still refused: frame (an overlay just changed), wipe (screen wipe), load (game.lua:2186), slatro_run_start (run.run_info_wait), enter_pvp.
M.RUN_INFO_SOFT_LOCKS = { slatro_action = true, slatro_boss_tag = true, use = true, selling_card = true, toggle_shop = true, skip_blind = true,
	boss_reroll = true, shop_reroll = true, edition = true, seal = true, no_space = true }
-- enter_pvp is NOT soft: the countdown releases on the real clock (match_clock countdown_release), not under the pause, so the blind would open
-- behind the overlay (review 2026-12-09).

-- st = { locked, locks (name -> value), paused, overlay, wipe, pressed (a fresh left press this frame), over (cursor on the button) }
function M.run_info_press_opens(st)
	if not (st.pressed and st.over and st.locked) then return false end -- not pressed on the button, or nothing locks it (native's own click opens it)
	if st.paused or st.overlay or st.wipe then return false end
	for name, v in pairs(st.locks or {}) do
		if v and not M.RUN_INFO_SOFT_LOCKS[name] then return false end
	end
	return true
end

return M
