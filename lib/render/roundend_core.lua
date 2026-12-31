-- Round-end screen, calculation half: works out which scene (won, lost, saved, PvP, match over) the server's data describes. Pure.
--
-- Technical notes:
--   scene(view)      which round-end scene the server's view is in: WON / SAVED / FAILED_PVP / LOST / WIN_CHOICE / MATCH_OVER.
--   state_label(sc)  the game's STATE label the scene shows under (a screen label only; nothing in the game reads it as a decision).
--   eval_rows(view)  the ordered cash-out rows, from the cashOut* message fields, falling back to the sums when a field is absent.
--   summary(view)    { total, nominal, capped, max_row }: the credited total, the nominal sum, whether the deck money cap clipped it, and the
--                    row that carries the red MAX label (the last row before the total, where the cap bites).
-- The sum identity (server, CashOutItemsTest): blind + hands + discards + jokers + tags + interest + comeback = cashOutTotal.
-- No G, no Card, no clock, no random. Loaded through ctx.load_lib in the game, loadfile in a bare spec.

local M = {}

local function num(v) return type(v) == "number" and v or 0 end
local function has(v) return type(v) == "number" end

-- The scene, from the server's word only. First match wins.
--   matchOver             -> MATCH_OVER   (the match is decided: the result screen follows)
--   RUN_LOST              -> LOST         (the run is over: GAME_OVER)
--   BLIND_FAILED          -> FAILED_PVP   (a PvP blind lost, the run goes on: the eval shows a $0 blind row)
--   RUN_WON               -> WIN_CHOICE   (the win screen's Endless / End run is open)
--   canContinueEndless    -> WIN_CHOICE
--   savedBy               -> SAVED        (Mr. Bones kept the run alive: a Saved row, then Cash Out)
--   anything else         -> WON
function M.scene(view)
	if type(view) ~= "table" then return "WON" end
	local a = type(view.actions) == "table" and view.actions or {}
	if view.matchOver == true then return "MATCH_OVER" end
	if view.phase == "RUN_LOST" then return "LOST" end
	if view.phase == "BLIND_FAILED" then return "FAILED_PVP" end
	if view.phase == "RUN_WON" or a.canContinueEndless == true then return "WIN_CHOICE" end
	if view.savedBy ~= nil then return "SAVED" end
	return "WON"
end

-- The native label the screen runs under. WON / SAVED stay ROUND_EVAL until the cashOut reply is taken in (never SHOP before it).
local LABELS = { WON = "ROUND_EVAL", SAVED = "ROUND_EVAL", FAILED_PVP = "ROUND_EVAL", WIN_CHOICE = "ROUND_EVAL",
	LOST = "GAME_OVER", MATCH_OVER = "GAME_OVER" }
function M.state_label(scene) return LABELS[scene] or "ROUND_EVAL" end

-- The native label an ENTERED scene starts on (roundend.lua enter_scene). NEW_ROUND is the label whose update hook runs the begin:
-- the cleanup, the round-end stream (held Gold cards' dollars), the sweep and the blind's defeat. A view still owing its cleanup starts
-- there, and so does every LIVE entry (`live` = a pre-view exists: the push that ends a PvP blind) into a phase the round end owns
-- (`owned`), exactly as a play's own round end does. Only a relink (no pre-view: no stream, the money is a snapshot) starts on the
-- scene's own label.
function M.entry_label(view, live, owned)
	if M.needs_cleanup(view) or (live == true and owned == true) then return "NEW_ROUND" end
	return M.state_label(M.scene(view))
end

-- Does the scene show the eval screen (rows + Cash Out)? LOST and MATCH_OVER go straight to the game-over screen.
function M.shows_eval(scene) return scene == "WON" or scene == "SAVED" or scene == "FAILED_PVP" or scene == "WIN_CHOICE" end

-- What the game's own end_round is told (lovely roundend.er_*), from the reply alone: `over` = no eval follows (the lost branch);
-- `won` = the run's win is shown (win_game); `boss` = the Boss block runs (the blind the round was played in: blindKey is the server's
-- BlindType name and still names it at the round end); `ante_delta` = what ease_ante eases by.
function M.round_end_facts(view, pre_view)
	local v, pre = type(view) == "table" and view or {}, type(pre_view) == "table" and pre_view or {}
	local over = not M.shows_eval(M.scene(view))
	local delta = type(v.ante) == "number" and type(pre.ante) == "number" and v.ante - pre.ante or 0
	return { over = over, won = not over and type(v.actions) == "table" and v.actions.canContinueEndless == true,
		boss = (pre.blindKey or v.blindKey) == "BOSS", ante_delta = delta }
end

local function list_of(view, key, with_money)
	local out = {}
	local list = type(view) == "table" and view[key] or nil
	if type(list) ~= "table" then return out end
	for _, it in ipairs(list) do
		if type(it) == "table" and type(it.dollars) == "number" and it.dollars ~= 0 then out[#out + 1] = it end
	end
	return out
end

local function sum_dollars(list)
	local s = 0
	for _, it in ipairs(list) do s = s + it.dollars end
	return s
end

-- The messages's cashHands is the LUMPED hands + discards money (the server totals reward + cashOutHands + interest ...; cashDiscards is the
-- discards part split out of it), so the hands row is the lump minus the discards part.
local function hands_money(view)
	return num(view.cashHands) - (has(view.cashDiscards) and view.cashDiscards or 0)
end

-- What one unused hand / discard paid (the row's "N left ($X each)" words), or nil when the count is unknown or the money is not a flat rate.
local function rate(dollars, count)
	if not has(count) or count <= 0 or dollars % count ~= 0 then return nil end
	return dollars / count
end

-- Money rows. The server's S4 fields split the blind and discards money out of the lump; rows whose value is 0 are dropped (the blind row is
-- always kept: $0 on a lost PvP blind / a Saved row).
function M.money_rows(view)
	local rows = {}
	if type(view) ~= "table" then return rows end
	local blind = has(view.cashBlind) and view.cashBlind or num(view.cashReward)
	rows[#rows + 1] = { name = "blind1", kind = "blind", dollars = blind, saved = view.savedBy ~= nil or nil }
	local split = has(view.cashDiscards)
	if hands_money(view) > 0 then
		rows[#rows + 1] = { name = "hands", kind = "hands", dollars = hands_money(view), disp = has(view.cashHandsLeft) and view.cashHandsLeft or hands_money(view), count = view.cashHandsLeft, rate = rate(hands_money(view), view.cashHandsLeft) }
	end
	if split and view.cashDiscards > 0 then
		rows[#rows + 1] = { name = "discards", kind = "discards", dollars = view.cashDiscards, disp = has(view.cashDiscardsLeft) and view.cashDiscardsLeft or view.cashDiscards, count = view.cashDiscardsLeft, rate = rate(view.cashDiscards, view.cashDiscardsLeft) }
	end
	for i, j in ipairs(list_of(view, "cashJokers")) do
		rows[#rows + 1] = { name = "joker" .. i, kind = "joker", dollars = j.dollars, uid = j.uid, key = j.key }
	end
	for i, t in ipairs(list_of(view, "cashTags")) do
		rows[#rows + 1] = { name = "tag" .. i, kind = "tag", dollars = t.dollars, key = t.key, locKey = t.locKey }
	end
	if num(view.cashInterest) > 0 then rows[#rows + 1] = { name = "interest", kind = "interest", dollars = view.cashInterest } end
	if num(view.cashComeback) > 0 then rows[#rows + 1] = { name = "comeback", kind = "comeback", dollars = view.cashComeback } end
	return rows
end

function M.eval_rows(view)
	local rows = M.money_rows(view)
	if type(view) ~= "table" then return rows end
	rows[#rows + 1] = { name = "bottom", kind = "bottom", dollars = M.summary(view).total }
	return rows
end

-- The nominal sum, the credited total and the cap verdict. cashCapped (a boolean from the server) decides when present; an older server
-- sends only cashCredited, and capped = credited < nominal.
function M.summary(view)
	if type(view) ~= "table" then return { total = 0, nominal = 0, capped = false } end
	local blind = has(view.cashBlind) and view.cashBlind or num(view.cashReward)
	local nominal = blind + num(view.cashHands)
		+ sum_dollars(list_of(view, "cashJokers")) + sum_dollars(list_of(view, "cashTags"))
		+ num(view.cashInterest) + num(view.cashComeback)
	local total = has(view.cashCredited) and view.cashCredited or nominal
	local capped
	if type(view.cashCapped) == "boolean" then capped = view.cashCapped else capped = total < nominal end
	-- the MAX label sits on the last money row before the total (rows are credited in order, the cap bites at the end)
	local max_row = nil
	if capped then
		local money = M.money_rows(view)
		max_row = money[#money].name
	end
	return { total = total, nominal = nominal, capped = capped, max_row = max_row }
end

-- Which action (if any) the round end must send before it can play: settleRound when the play reply still carries the cleanup window.
-- The PvP result effect animation: does the round end still wait? `r` is the plain record the pvpResult push left (S.MATCH.pvp_result: the final scores both
-- players are shown), `now` the render clock in seconds, `dwell` the style table's length (Present.STYLE.pvp_result.dwell). The wait is counted
-- from the FIRST ask (the round end is ready to begin: the player's own count-up is over by then), so a long count-up never eats it. Written once
-- over: `from` is stamped, `done` is set when it ran out, and a done record never holds again. The record belongs to ONE round end: `ante` is
-- the taken in view's ante of the round end being entered; a record of another ante is stale (it landed after its own round end began, or was
-- never spent) and is spent here without holding.
function M.dwell_holds(r, now, dwell, ante)
	if type(r) ~= "table" or r.done == true or type(now) ~= "number" or type(dwell) ~= "number" or dwell <= 0 then return false end
	if r.ante ~= ante then r.done = true; return false end
	if r.from == nil then r.from = now end
	if now - r.from >= dwell then r.done = true; return false end
	return true
end

-- A failed blind whose answer is still owed: a match stops the run at BLIND_FAILED until it knows what the loss means, and the view that carries
-- on (the SHOP phase, the payout, the held-card stream) comes as a push of its own. That push can land after the player's own count-up: in a
-- Battle Royale the survivors of a blind somebody else died on get it only once their hand is shown. The round end waits for it.
-- `lives` are the player's own (0 = out: no push follows, the out-of-lives screen stands over the round end).
--   CLASS: the client moved on without the reply (a round end begun from a view that is not the round's last word: its stream was dropped,
--   what the held cards paid never reached the money on screen).
function M.awaits_next(view, lives)
	return type(view) == "table" and view.phase == "BLIND_FAILED" and view.matchOver ~= true and (tonumber(lives) or 1) > 0
end

function M.needs_cleanup(view)
	local a = type(view) == "table" and view.actions or nil
	return type(a) == "table" and a.canSettleRound == true
end

-- Does this view CARRY the round's payout? A view still owing its settle (canSettleRound) has no cash-out rows yet: the server fixes them
-- in the settle pass, so every cash field of such a view reads 0 and its credit is 0. It is not a payout of $0, it is no payout yet; an eval
-- built from it would print "Cash Out: $0" and ease $0 (the player saw the right money only after the cash-out reply).
--   CLASS: the client moved on without the reply (an eval built, and a press eased, from a view that held no payout yet).
function M.payout_known(view)
	return type(view) == "table" and not M.needs_cleanup(view)
end

-- One log line for a payout the screen is about to show or ease: names the view (revision, phase, flags) and every number it was read from,
-- so a $0 that reaches the screen can be traced to the view that held it.
function M.payout_line(tag, view)
	if type(view) ~= "table" then return "[ROUNDEND] " .. tostring(tag) .. ": no view" end
	local a = type(view.actions) == "table" and view.actions or {}
	local s = M.summary(view)
	return string.format("[ROUNDEND] %s: rev=%s phase=%s total=$%s nominal=$%s credited=%s blind=%s hands=%s interest=%s canCashOut=%s canSettleRound=%s",
		tostring(tag), tostring(view.rev), tostring(view.phase), tostring(s.total), tostring(s.nominal), tostring(view.cashCredited),
		tostring(view.cashBlind or view.cashReward), tostring(view.cashHands), tostring(view.cashInterest),
		tostring(a.canCashOut), tostring(a.canSettleRound))
end

-- Is `staged_view` (the view a round-end stream was staged with) the same round as `view`? Same ante and blind, and the staged view is not
-- NEWER than the entering one (viewSeq, `rev`; a view with no revision never vetoes). Server views only.
function M.same_round(staged_view, view)
	if type(staged_view) ~= "table" or type(view) ~= "table" then return false end
	if staged_view.ante ~= view.ante or staged_view.blindKey ~= view.blindKey then return false end
	if type(staged_view.rev) == "number" and type(view.rev) == "number" and staged_view.rev > view.rev then return false end
	return true
end

-- Are two server views of the SAME blind (same ante and blind key), whichever revision each is? The round end's identity: one round end per
-- blind, however many views (a push, a refusal's reply, a settleRound reply) name it and in whatever order they arrive.
function M.same_blind(a, b)
	if type(a) ~= "table" or type(b) ~= "table" then return false end
	if a.blindKey == nil or b.blindKey == nil then return false end -- no blind named: nothing to identify the round by
	return a.ante == b.ante and a.blindKey == b.blindKey
end

-- Is the Cash Out click allowed (the server's flag)? nil when the server does not advertise the action.
function M.can_cash_out(view)
	local a = type(view) == "table" and view.actions or nil
	if type(a) ~= "table" or type(a.canCashOut) ~= "boolean" then return nil end
	return a.canCashOut
end

-- The dollars a stream's own DOLLARS entries pay (the round-end steps's held Gold).
function M.entries_dollars(entries)
	local sum = 0
	for _, e in ipairs(type(entries) == "table" and entries or {}) do
		if type(e) == "table" and e.kind == "DOLLARS" and type(e.amount) == "number" then sum = sum + e.amount end
	end
	return sum
end

-- The baseline the round-end stream animation step lists from: the money the play stream left (the reply's money less the round end's own DOLLARS).
function M.round_end_pre_view(pre_view, view, entries)
	local out = {}
	for k, v in pairs(type(pre_view) == "table" and pre_view or {}) do out[k] = v end
	if type(view) == "table" and type(view.money) == "number" then out.money = view.money - M.entries_dollars(entries) end
	return out
end

-- Vanilla queues the money ease BEFORE the dollars popup (state_events.lua:222-223): move each DOLLARS entry's own (non-cleanup) money
-- ease in front of that entry's text op. Returns a new list; every other op keeps its place.
function M.dollars_first(ops, entries)
	local out = {}
	for _, op in ipairs(ops or {}) do
		local e = type(op) == "table" and op.entry ~= nil and entries and entries[op.entry] or nil
		if type(e) == "table" and e.kind == "DOLLARS" and op.p == "ease" and op.counter == "dollars" and not op.cleanup then
			local at
			for j = #out, 1, -1 do
				local o = out[j]
				if o.entry ~= op.entry then break end
				if o.p == "text" then at = j; break end
			end
			if at then table.insert(out, at, op) else out[#out + 1] = op end
		else
			out[#out + 1] = op
		end
	end
	return out
end

-- The "$" string native's blind1 row reads (current_round.dollars_to_be_earned): one "$" per dollar, never fewer than one.
function M.dollar_signs(n)
	return string.rep("$", math.max(1, math.floor(type(n) == "number" and n or 0)))
end

-- (The Cash Out button, anchored to the eval box but never one of its children, is closed by the generic anchored-box rule: lib/ui_anchors.lua.)

-- Blind:defeat (blind.lua:282) assigns a fresh dissolve emitter to blind.children.particles and nothing ever removes it. G.GAME.blind is ONE
-- object for the whole run, so every round's emitter stays in G.MOVEABLES and is updated each frame for the rest of the run (+1 per round).
--   CLASS: a render object replaced at its owner's slot (children.particles = new) with the old one never removed.
-- The renderer's own defeat call (roundend.lua) runs this first: the previous round's emitter (its burst ended a round ago) is removed through
-- vanilla's own Moveable:remove and the slot cleared. Returns true when an emitter was removed. `blind` is G.GAME.blind (render target only).
function M.retire_blind_emitter(blind)
	if type(blind) ~= "table" or type(blind.children) ~= "table" then return false end
	local old = blind.children.particles
	if type(old) ~= "table" or type(old.remove) ~= "function" then return false end
	blind.children.particles = nil
	old:remove()
	return true
end

return M
