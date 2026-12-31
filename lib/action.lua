-- Sends the things you do (buy, play, discard, pick a blind) to the server and waits for its answer.
-- The game keeps animating while the answer travels; the real game step runs once the answer comes back.
-- Called by the hooks in lib/hooks and the screens in lib/render. Runs every frame to release queued actions.
--
-- Technical notes:
-- F.action(typ, extra, k, opts) sends the message and returns at once, so the game keeps animating while the reply travels. The game step
-- the hook wants (buy, play, ...) runs later, from the continuation k, once the reply has arrived. M.tick runs that pending step from the
-- frame hook.
--
-- THE RULES (design: arch-async-actions findings 3, 4, 6, 7, 11):
--   * One action is HELD at a time. While one is held, G.CONTROLLER.locks.slatro_action is set (the game's own input lock: clicks and
--     keys are refused, while frames, shaders, hover and events keep running). The runner owns the truth about "held", not the lock: a
--     stray lock is cleared each frame, and a lock the game wiped (prep_stage) is set again. A second begin while one is held sends
--     NOTHING: it shows the popup "WAITING FOR SERVER", re-activates the button (opts.e) and F.action returns false.
--   * Continuations run ONLY from the frame hook's action step (M.tick, between transport.tick and sync.tick), never inside Link
--     drive/exec: the reply callback only stores {line | why} on the held record. The step waits while the game is paused. Pushes are not
--     routed while an action is held (transport.check_messages_pushes asks F.action_held), so a push can never land between a reply and
--     the game step that follows it.
--   * NO TIMER EVER FAILS A HELD ACTION. It ends through the reply, or through the machine's failure (RUN_LOST, reset, offline). Waiting
--     shows a cue instead: "WAITING FOR SERVER..." after CUE_AFTER seconds, "RECONNECTING..." while the line is being re-made. Leaving
--     competitive mode bumps the leave epoch: the held record is dropped and its continuation never runs (nothing may touch G for a run
--     that is gone).
--   * The stage (G.STAGE) and run (G.GAME) are recorded at begin; if either changes without a leave, the held record is dropped the same
--     way (in step), so a line that never comes back can never trap the player behind the lock. The one exception is a record marked
--     opts.survive_start_run (the newRun sent at the New Run press): F.action_start_run_began re-homes it, once, when the game's
--     Game:start_run has swapped the stage and the run.
--   * Per action, opts.still_valid() (a read of what is drawn: can the game still take the step?) is asked at step time. Invalid and
--     accepted: the reply's view becomes S.VIEW and F.apply_view re-renders it, with no native call. Invalid and anything else: released
--     silently. Exactly ONE of k / the moved-on handling / the leave drop happens per begun action.
--   * opts.notify = true marks a notify action (a reorder): no lock, no hold, no guard, first-in first-out on the line; k(r, why) runs from
--     the step like any other.
--
-- k(r, why, pre): r = { type, accepted, rejection, message, reason, view, hand, steps } (F.parse_reply), or nil plus why when no reply
-- can come (the machine's reason: "run_lost", "reset", "offline"...; F.fail_text(r) words it). pre = opts.before(S.VIEW), captured at send.
-- The input lock is released BEFORE k runs, so k may begin the next action of a chain (fix_screen_all_gate_async does).
--
-- LATENCY L1 (opt-in; every default is the behavior above):
--   * Two truths. HELD = a record of this chain is outstanding: sent, reply not yet stepped, or its k / repair not
--     finished (F.action_held() returns it, so pushes stay unrouted and sync's `busy` stays true for the whole window). INPUT LOCK =
--     G.CONTROLLER.locks.slatro_action, expected only while HELD, not press-free and not inside k: a press-free action clears it at
--     send, and the per-frame stray-lock rule keys on that expectation.
--   * Chain hand-off: a begin made from inside the running k (or the repair) of the HELD record moves HELD to the new
--     record. It is sent at once, never queued, and HELD is never false in between.
--   * opts.start() runs in the send frame (the game moves at once); at step time such a record asks opts.still_valid_started() (is the
--     game still where start left it?) instead of still_valid(). opts.undo_press(r, why) runs exactly once, and k never, on
--     a REFUSAL or no reply ONLY: an ACCEPTED reply never reaches the repair (the server owns the outcome; native state only chooses
--     how it is presented). An accepted reply whose native state moved on goes to opts.moved_on(r, rec) (k never runs). Every started
--     record with a still_valid_started MUST declare moved_on (asserted at begin); F.moved_on_take_update is the plain "take the new view"
--     answer, and a site that must unwind what its start began says so itself. The input lock is released at send for every record whose
--     game step already ran (M.press_free: opts.optimistic, or a start that ran cleanly); opts.optimistic additionally says the outcome is
--     already on screen (no wait cue unless a marked gate is parked on the reply).
--   * opts.guard(view) is the precondition on the VIEW alone (false, text -> a toast, nothing sent). opts.queue = true (with a guard)
--     queues a press made while HELD (first in, first out, depth 2); at dequeue the guard reads the completed reply's view (S.VIEW if
--     none), opts.before(view) captures the pre-state, and the press is sent as a plain held, non-optimistic action (no start). `extra`
--     may be a function(view): it is evaluated at the SEND against that same view, so a queued press names its row by the view it is sent
--     against. A queued press that will never be sent calls opts.dropped(why) once ("guard" at the dequeue, "stage" when the screen
--     changed): the site gives back what it took at the press (reroll's lock). F.action returning false means the press never began.
--
-- F.resolve_later(fn) queues a completion (F.connect's k) for the same step.
-- Shape: `return function(S, F, ctx) ... return M end`.
--

return function(S, F, ctx) --@wrap
local log = ctx.log --@wrap
local M = {} --@wrap

local CUE_AFTER = 0.4     -- s held before "WAITING FOR SERVER..." shows
local CUE_REPEAT = 1.8    -- s between repeats of the same cue (attention_text holds 1.8 s)
local SAMPLES_MAX = 512   -- reply latencies kept for the p99

-- ---- module-private state (resets through ctx.on_leave at the bottom) -----------------------------------
local HELD = nil          -- the held record: { typ, k, opts, epoch, t0, t1, line, why, done, cue, cue_at }
local NOTIFY = {}         -- notify records waiting for their reply, in send order
local RUNQ = {}           -- completions queued by F.resolve_later
local QUEUE = {}          -- opted-in presses made while HELD, FIFO: { typ, extra, k, opts, epoch, stage, game }
local INPUT_LOCKED = false -- the expected state of G.CONTROLLER.locks.slatro_action (not the same truth as HELD)
local QUEUE_MAX = 2
local EPOCH = 0           -- the leave epoch: bumped when competitive mode is left
local SAMPLES = {}        -- reply latencies in ms (ring)
local SAMPLE_AT = 0
local STATS = { begun = 0, resolved = 0, moved_on = 0, dropped = 0, refused_busy = 0, notify = 0,
	queued = 0, queue_sent = 0, queued_refused = 0, queue_dropped = 0, screens_fixed_after_reply = 0, guard_refused = 0 }

local drop_held -- (defined with remove_cue below): release the held record without ever running its k

-- opts.cleaned_up() runs exactly once per begun record, on EVERY way the record ends: its k, its repair, its moved_on, a throw inside any
-- of them, the stage / run drop and leaving competitive mode. A site that parked a BLOCKING wait on the reply (the use's wait, the pack
-- pick's, the shop's Buy and Use / redeem) releases it here, never only at the tail of k / repair: those are skipped by a moved_on
-- answer and by a drop, and cut short by a throw. It only stops the BLOCKING (the client never acts ahead of the reply): what the
-- outcome was stays the reply's: cleaned_up(accepted, reply) gets what the REPLY said (an accepted reply whose k was skipped or cut finishes
-- as accepted, a drop / leave has no reply and keeps the refused look) and a refusal re-takes in the server's view.
--   CLASS: the release of a blocking wait lived at the end of the continuations, so every exit that skipped or cut one froze the queue.
local function cleanup(rec)
	if rec == nil or rec.cleaned_up_done then return end
	rec.cleaned_up_done = true
	local fn = rec.opts and rec.opts.cleaned_up
	if type(fn) ~= "function" then return end
	-- (accepted, reply): the reply's outcome; a drop and a leave have no reply, so (false, nil): the refused look
	local ok, err = pcall(fn, rec.accepted == true, rec.reply)
	if not ok then log.warn("[ACTION] cleaned_up() of " .. tostring(rec.typ) .. " failed: " .. tostring(err)) end
end

local function wall_ms() return os.clock() * 1000 end

local function g() return rawget(_G, "G") end

local function locks()
	local G = g()
	return G and G.CONTROLLER and G.CONTROLLER.locks or nil
end

local function set_lock(v)
	local l = locks()
	if l then l.slatro_action = v and true or nil end
end

-- The New Run press's own record (opts.survive_start_run, not yet re-homed by Game:start_run) never waits out the pause: the pause is the
-- press's (G.FUNCS.start_run sets it), and the queued start_run event that would end it is HELD until this very reply is in
-- (lovely/menu.toml menu.start_run_hold), so waiting for the pause to end would wait for the reply to be taken in.
--   CLASS: a reply's completion gated on a native pause that only the completion itself would end (the same class as rec.overlay0).
local function must_wait(rec)
	local G = rawget(_G, "G")
	if rec.opts and rec.opts.survive_start_run == true and not rec.rehomed then return false end
	return G and G.SETTINGS and G.SETTINGS.paused == true and (rec.overlay0 == nil or rec.overlay0 ~= G.OVERLAY_MENU) or false
end

local function paused()
	local G = g()
	return G and G.SETTINGS and G.SETTINGS.paused == true
end

-- NET_STATS carries the event-loop numbers the headless harness prints (the blocking-read counters stay 0: the harness
-- measures a blocking wait at its own socket layer).
local function nstat()
	local st = S.NET_STATS
	if st.hook_max_ms == nil then st.hook_max_ms, st.bridge_frame_max_ms, st.reply_p99_ms = 0, 0, 0 end
	if st.bridge_frames_over == nil then st.bridge_frames_over = 0 end
	return st
end

-- Record only: the p99 is sorted when someone reads it (F.reply_p99_ms, the headless harness through T.net_stats),
-- never on the reply path.
local function sample_latency(ms)
	SAMPLE_AT = SAMPLE_AT % SAMPLES_MAX + 1
	SAMPLES[SAMPLE_AT] = ms
end

function F.reply_p99_ms()
	if #SAMPLES == 0 then return 0 end
	local ordered = {}
	for i = 1, #SAMPLES do ordered[i] = SAMPLES[i] end
	table.sort(ordered)
	return ordered[math.max(1, math.ceil(#ordered * 0.99))]
end

-- Log only (stall meter): the native frame the reply was stepped in. The reply's round trip is already on the [API] line (rt=).
local function note_reply_frame(rec)
	local Gn = g()
	log.info(string.format("[STALL] action_reply_frame action=%s frame=%s t=%.4f", tostring(rec.typ),
		tostring(Gn and Gn.FRAMES and Gn.FRAMES.MOVE or "-"), rec.t1))
end

local function show(text)
	local G = g()
	pcall(F.popup, text, G and G.C and G.C.ORANGE or nil)
end

function F.action_held() return HELD ~= nil end

-- The ONE path for a "WAITING FOR SERVER" notice: a press the mod refused because a line is busy (every hook that bounces a
-- press, F.action's own busy branch). Placed by F.wait_cue like the runner's cue; while an action is held the handle rides on HELD
-- (press_h) so the reply removes it, otherwise the cue keeps its own hold and a repeat replaces it. Without F.wait_cue (specs) the plain toast.
local NOTICE_H = nil
function F.wait_notice()
	if not F.wait_cue then show("WAITING FOR SERVER"); return end
	local G = g()
	if HELD then
		if HELD.press_h then return end
		local cok, h = pcall(F.wait_cue, "WAITING FOR SERVER...", (G and G.C and G.C.ORANGE) or nil)
		HELD.press_h = cok and h or nil
		return
	end
	if NOTICE_H then
		local p = NOTICE_H
		NOTICE_H = nil
		pcall(F.wait_cue_remove, p)
	end
	local cok, h = pcall(F.wait_cue, "WAITING FOR SERVER...", (G and G.C and G.C.ORANGE) or nil)
	NOTICE_H = cok and h or nil
end

-- A notify action whose reply is in but not yet taken in by the step: a push routed now would be applied BEFORE that older view.
function F.action_notify_done() return NOTIFY[1] ~= nil and NOTIFY[1].done == true end

function F.resolve_later(fn) RUNQ[#RUNQ + 1] = fn end

-- opts.survive_start_run = true marks a record sent at the New Run press, BEFORE native's Game:start_run swaps the stage and the run
-- (button_callbacks.lua:2959-2977, game.lua:1240-1247). The caller that owns start_run calls this once native's body has returned:
-- the marked HELD record is re-homed onto the new stage/run, exactly once, so the step does not drop it as "the player left".
-- Only the marked record; a second change drops it like any other. Returns true when a record was re-homed.
-- step_now = true (the caller has reset its run state): a reply that already came in (it landed during the wipe, the step deferred while
-- paused) is stepped NOW, in start_run's own frame, so its continuation takes in it before the select screen's first build frame instead
-- of a frame later.
-- abandon = true: the run native built is NOT the one the record asked for (the owner compared the choice and found a mismatch): the
-- marked record is released at once, its k never runs, and the owner sends a fresh newRun. Returns true when a record was dropped.
function F.action_start_run_began(step_now, abandon)
	local rec = HELD
	if not rec or rec.opts.survive_start_run ~= true then return false end
	if abandon == true then
		log.warn("[ACTION] " .. tostring(rec.typ) .. " dropped: native's run is not the one it asked for")
		drop_held()
		return true
	end
	if not rec.rehomed then
		local G = g()
		rec.stage, rec.game, rec.rehomed = G and G.STAGE, G and G.GAME, true
	end
	if step_now == true and rec.done then M.tick(true) end
	return true
end

-- Send `typ` and return at once. Returns the seq, or false + "held" when another action is already held (nothing sent).
local function rearm(opts)
	if opts.e then opts.e.disable_button = nil end -- the one_press button is active again
end

-- The VIEW-only precondition. Returns true, or false + the toast text. A guard that throws cannot vouch: refused.
local function guard_ok(opts, view)
	if not opts.guard then return true end
	local ok, v, text = pcall(opts.guard, view)
	if ok and v == true then return true end -- only an explicit true vouches (a guard with a missing return refuses)
	return false, (ok and text) or "NOT AVAILABLE"
end

local function refuse_guard(opts, text)
	show(string.upper(tostring(text)))
	rearm(opts)
end

-- PURE. Does a record leave the input free while it is HELD? The lock stands for ONE thing: a press that has shown nothing yet (the
-- native step waits for the reply in k). A press whose native step already ran holds no input for the round trip: vanilla's own
-- animation and its own locks cover the screen, the wait sits only where the reply's content is needed (the site's own gate), and any
-- further press still goes through F.action (HELD: queued or bounced, never sent twice).
--   opts.optimistic         the site says so (play, discard, reroll, skip)
--   started                 opts.start ran in the send frame AND returned cleanly (buy, cash out, select blind, open pack, use, sell).
--                           A start that threw may have left native halfway: the record is still repaired as started, but the input
--                           stays locked until the reply, since nothing vouches for what is on screen.
-- A record with neither (a queued press at dequeue, a select with no prelude, the newRun -- lib/hooks/run.lua holds its own run-start
-- lock until the starting state is in, so freeing this one would free nothing -- and any plain held action) keeps the lock.
--   CLASS: the input lock followed HELD ("a reply is out") instead of "the press has shown nothing": every started press paid the
--   network time as dead input although its animation was already running.
function M.press_free(opts, started)
	return opts.optimistic == true or started == true
end

-- A queued press that will never be sent tells its site, once: opts.dropped(why) ("guard" = refused by its guard at dequeue, "stage" =
-- the screen or the run it was pressed on is gone). A site that took state at the press which only its send would release (the
-- reroll's lock) releases it here. Leaving competitive mode drops the queue without it: every module resets itself (ctx.on_leave).
local function queue_gone(q, why)
	if type(q.opts.dropped) ~= "function" then return end
	local ok, err = pcall(q.opts.dropped, why)
	if not ok then log.warn("[ACTION] dropped() of " .. tostring(q.typ) .. " failed: " .. tostring(err)) end
end

-- Begin one record: it becomes HELD (a hand-off simply replaces the finishing record), its request is on the line when this returns.
local function begin_record(typ, extra, k, opts, view)
	-- A started action that can find native moved on must say what an ACCEPTED, moved-on reply does (opts.moved_on(r, rec)): the action
	-- add-on never routes an accepted reply to repair, so a site without one would silently leave what its start began.
	assert(not (opts.start and opts.still_valid_started and not opts.moved_on),
		"action " .. tostring(typ) .. ": a started record with still_valid_started must declare opts.moved_on")
	local t0 = wall_ms()
	local notify = opts.notify == true
	local G = g()
	local rec = { typ = typ, k = k, opts = opts, epoch = EPOCH, t0 = F.link_clock(), notify = notify, idle_since = F.link_clock(),
		stage = G and G.STAGE, game = G and G.GAME, -- where it began: a change of either = the player left that screen/run
		-- overlay0: the overlay this was pressed on while the game was paused. A flow-only read (is the player still on the screen they
		-- pressed on), never a decision about the game: a rebuilt or closed overlay (a different table) means the reply is deferred.
		overlay0 = paused() and G and G.OVERLAY_MENU or nil }
	if rec.overlay0 ~= nil then -- the player acts on this screen, so a reply still owed from before it belongs to the same flow
		for _, older in ipairs(NOTIFY) do if older.overlay0 == nil then older.overlay0 = rec.overlay0 end end
		if HELD and HELD.overlay0 == nil then HELD.overlay0 = rec.overlay0 end
	end
	STATS.begun = STATS.begun + 1
	if notify then
		STATS.notify = STATS.notify + 1
		NOTIFY[#NOTIFY + 1] = rec
	else
		rec.sent_view = view or S.VIEW -- the view this action was sent against (the refusal funnel compares the reply with it: server-vs-server)
		if opts.before then
			local bok, pre = pcall(opts.before, view or S.VIEW)
			if bok then rec.pre = pre else log.warn("[ACTION] before() of " .. tostring(typ) .. " failed: " .. tostring(pre)) end
		end
		HELD = rec
		INPUT_LOCKED = true
		set_lock(true)
		-- THE PRESS SOUND of a press with none of its own to ride (the Skip press: vanilla's lives inside native's body, which is off): the
		-- style entry opts.cue names is voiced HERE, once, when the press BEGINS -- the one point that decides whether this press is a
		-- press at all. A press refused as held (a second click while the first is out) or by its guard never reaches this line, so it
		-- makes no sound; a queued press sounds when it is dequeued and sent.
		--   CLASS: a sound voiced at a decision point EARLIER than the one that decides the event happens (the hook's top, before
		--   F.action's busy / guard answer), so one skip made 0, 1 or 2 sounds depending on how fast the player clicked.
		if opts.cue and F.player and F.player.voice then
			local vok, verr = pcall(F.player.voice, opts.cue)
			if not vok then log.warn("[ACTION] the press cue " .. tostring(opts.cue) .. " of " .. tostring(typ) .. " failed: " .. tostring(verr)) end
		end
		if opts.start then
			-- native moves in the send frame. A start that throws may have moved it halfway: the record still counts as started, so the
			-- reply's step repairs native to the view -- and the input stays locked until then (start_clean false).
			local sok, serr = pcall(opts.start)
			if not sok then log.warn("[ACTION] start of " .. tostring(typ) .. " failed: " .. tostring(serr)) end
			rec.started = true
			rec.start_clean = sok == true
		end
		if M.press_free(opts, rec.start_clean == true) then INPUT_LOCKED = false; set_lock(nil) end
	end
	-- `extra` may be a function(view) -> the request's extra fields: it is read HERE, at the send, against the view the send is made
	-- against (a queued press: the completed reply's view), so a press never carries a row index it read before the view moved.
	local ok, seq = pcall(function()
		local x = extra
		if type(x) == "function" then x = x(view or S.VIEW) end
		return F.request(typ, x, function(line, why)
			rec.line, rec.why, rec.done, rec.t1 = line, why, true, F.link_clock()
		end)
	end)
	if ok then
		rec.seq = seq
	elseif not rec.done then
		log.warn("[ACTION] " .. tostring(typ) .. " could not be sent: " .. tostring(seq))
		rec.why, rec.done, rec.t1 = "send failed", true, F.link_clock()
	end
	local ms = wall_ms() - t0
	local st = nstat()
	if ms > st.hook_max_ms then st.hook_max_ms = ms end
	return rec.seq or 0
end

-- Returns: the seq (started; 0 when no request id) | true, "queued" | false, "held" (busy, nothing sent) | false, "guard" (refused by
-- opts.guard, nothing sent). A begin from inside the running k / repair of the HELD record is a hand-off: sent at once.
function F.action(typ, extra, k, opts)
	opts = opts or {}
	-- Watching a finished game: the automatic round-end settle is the one action the game starts by itself, so it is held HERE, before
	-- anything is begun (nothing held, no native start, pushes keep routing) until the recording's own settle comes up
	-- (lib/watch_link.lua defer_settle). Every other action is pressed by the watch performer and answered from the recording.
	if S.WATCH and typ == "settleRound" and F.watch_link.defer_settle(typ, extra, k, opts) then return true, "queued" end
	if opts.notify == true then return begin_record(typ, extra, k, opts) end
	if HELD and not HELD.running then
		if opts.queue == true and opts.guard and #QUEUE < QUEUE_MAX then
			local G = g()
			QUEUE[#QUEUE + 1] = { typ = typ, extra = extra, k = k, opts = opts, epoch = EPOCH, stage = G and G.STAGE, game = G and G.GAME }
			STATS.queued = STATS.queued + 1
			return true, "queued"
		end
		STATS.refused_busy = STATS.refused_busy + 1
		-- a press while another action is held: the same cue mechanism (placed by F.wait_cue, handle kept on HELD so the reply
		-- removes it). One at a time; without F.wait_cue (specs) the plain toast.
		-- opts.quiet_busy: the caller owns the notice (the newRun send: run.lua's apply_open shows it on a BUSY answer, the one owner)
		if opts.quiet_busy ~= true then F.wait_notice() end
		rearm(opts)
		return false, "held"
	end
	local gok, gtext = guard_ok(opts, S.VIEW)
	if not gok then STATS.guard_refused = STATS.guard_refused + 1; refuse_guard(opts, gtext); return false, "guard" end
	return begin_record(typ, extra, k, opts)
end

-- F.action_tracked(typ, extra, opts): the ONE path for a lobby / draft click (lobbySettings, ready, startMatch, pickDeck, banDeck,
-- chooseFirstBanner). It is a notify action (no lock, no hold), so it rides the same F.request the gameplay actions ride: the Link
-- machine owns the line and re-sends an unanswered request with the SAME seq + retry:true after a reconnect (the server's reply cache
-- answers a repeat without applying it twice). The click ends exactly one way: the server's ack (opts.on_ok), or a failure toast
-- (opts.on_fail(text, refused): refused = the server answered and said no, false = no reply came) when no reply can come (RUN_LOST, reset, offline) or the server refuses it. No per-button retry exists.
-- Returns true when the request was begun, false when no line exists to carry it (RUN_LOST / never connected): nothing is sent, and the
-- "<LABEL> FAILED: NOT CONNECTED" toast is shown HERE, so no caller can drop the click silently (on_fail is not called: it is for a
-- click that was sent).
function F.action_tracked(typ, extra, opts)
	opts = opts or {}
	local label = opts.label or typ
	local L = S.LINK
	if not L or L.phase == "RUN_LOST" or (not L.online and L.phase ~= "RECONNECTING") then
		show(string.upper(label) .. " FAILED: NOT CONNECTED")
		return false
	end
	local seq = F.action(typ, extra or "", function(r, why)
		if r and r.accepted == true then
			if opts.on_ok then opts.on_ok(r) end
			return
		end
		local text = "no reply (" .. tostring(why) .. ")"
		if r then
			local tok, t = pcall(F.fail_text, r)
			if tok and t then text = tostring(t) end
		elseif why == "reply_unavailable" then
			text = "the server lost the answer, try again"
		end
		show(string.upper(label) .. " FAILED: " .. string.upper(text))
		if opts.on_fail then opts.on_fail(text, r ~= nil) end
	end, { notify = true, label = label })
	return seq ~= false and seq ~= nil
end

-- The head of the queue, once nothing is held: its guard reads the reply's S.VIEW, its before() captures the baseline from the
-- same view, then it is a plain held, non-optimistic action (no start: the step takes native's step in its k).
-- `view` = the completed record's reply view (falls back to S.VIEW: not every k takes in a refusal's view).
local function drain_queue(view)
	while not HELD and QUEUE[1] do
		local q = table.remove(QUEUE, 1)
		local G = g()
		if q.epoch ~= EPOCH or (G and G.STAGE) ~= q.stage or (G and G.GAME) ~= q.game then
			STATS.queue_dropped = STATS.queue_dropped + 1 -- a k changed the screen or the run: the press belongs to one that is gone
			queue_gone(q, "stage")
		else
			view = view or S.VIEW
			local gok, gtext = guard_ok(q.opts, view)
			if not gok then
				STATS.queued_refused = STATS.queued_refused + 1
				refuse_guard(q.opts, gtext)
				queue_gone(q, "guard")
			else
				local o = {}
				for key, v in pairs(q.opts) do o[key] = v end
				o.start, o.optimistic, o.still_valid_started, o.queue = nil, nil, nil, nil
				STATS.queue_sent = STATS.queue_sent + 1
				begin_record(q.typ, q.extra, q.k, o, view)
			end
		end
	end
end

-- The default handling of an accepted reply that arrived after native moved on: the server applied it, so the view is
-- the truth and the renderer brings native to it; native's own step is NOT taken.
local function moved_on_accepted(rec, r)
	log.info("[ACTION] " .. tostring(rec.typ) .. " accepted after native moved on; rendering the reply's view")
	if r.view then F.view_take_update(r.view) end
	-- rendered AFTER HELD clears (complete): inside the step `busy` is still true, so apply_view's deck sync would retry later and
	-- the deck sync would retry later
	rec.post_view = r.view and S.VIEW -- the view in force: the reply's own, or the newer one a push already left in S.VIEW
end

-- The default repair of a started record whose reply refused (or never came) or whose native state moved on: the reply's view (when
-- it has one, else the last S.VIEW) is re-taken in and a toast says why. Native's own step was already taken by start.
local function default_repair_after_reply(rec, r)
	rec.post_view = S.VIEW -- rendered after HELD clears (see moved_on_accepted); the reply's view was taken in by process (the refusal funnel)
	local text = "SERVER REFUSED"
	if F.fail_text then
		local ok, t = pcall(F.fail_text, r)
		if ok and t then text = string.upper(tostring(t)) end
	end
	show(text)
end

-- F.moved_on_take_update(r, rec): the plain moved_on a started site declares when an accepted, moved-on reply owes nothing but the view
-- (the site's start left nothing native to unwind).
function F.moved_on_take_update(r, rec) return moved_on_accepted(rec, r) end

local function repair_started_record(rec, r, why)
	STATS.screens_fixed_after_reply = STATS.screens_fixed_after_reply + 1
	rec.rerender_wanted = true -- the view renders once HELD clears (complete)
	local ok, err = pcall(rec.opts.undo_press or function(rr) default_repair_after_reply(rec, rr) end, r, why)
	if not ok then log.warn("[ACTION] repair after the reply of " .. tostring(rec.typ) .. " failed: " .. tostring(err)) end
end


local function process_record(rec)
	if rec.epoch ~= EPOCH then STATS.dropped = STATS.dropped + 1; return end
	local r, why = nil, rec.why
	if rec.line then
		local pok, parsed = pcall(F.parse_reply, rec.typ, rec.line)
		r = pok and parsed or nil
		if not r then why = "unreadable reply" end -- (a parse that throws must not skip the continuation)
	end
	rec.reply_view = r and r.view or nil -- the queue head's guard baseline (complete)
	-- the outcome is the REPLY's, recorded here before any continuation runs: cleaned_up(accepted, reply) reads it, never "how far k got"
	rec.accepted, rec.reply = (r ~= nil and r.accepted == true), r
	-- An accepted NOTIFY reply's view is taken in here, once, before k runs (a stale revision is refused by F.view_take_update, as everywhere):
	-- k reads S.VIEW and never takes in. CLASS: an accepted notify reply's view was not taken in because adoption was per-continuation.
	if rec.notify and r and r.accepted == true and r.view and rec.epoch == EPOCH then F.view_take_update(r.view) end
	-- THE REFUSAL FUNNEL, part 1 (part 2 is `process` below): a refused (or lost) record's reply view is taken in HERE, once, before the
	-- site's repair runs; no site adopts it. A refusal that moved the player out of the blind (the opponent ended the PvP blind while this was in
	-- flight) caused nothing the player did: no toast for it (the same `presented` the game's own alerts use).
	-- (view_of reads a view-less error envelope as a bare view: only a table that names a phase is a view the server sent)
	if r and r.accepted ~= true and type(r.view) == "table" and type(r.view.phase) == "string" and not rec.notify and rec.epoch == EPOCH then
		rec.refusal_taken = F.view_take_update(r.view) == true
		if rec.refusal_taken and F.render.renderer.blind_left(rec.pre or rec.sent_view, r.view) then rec.refusal_left_blind, r.presented = true, true end
	end
	-- A server refusal is shown to the player in the server's words (the ONE place every reply is read): display only, nothing here decides.
	-- A refusal the game itself shows at the press (lib/refusals.lua: the reason key -> vanilla's own alert over the pressed card) is
	-- shown by that call and by nothing else: r.presented tells the press's own refuse / repair to add no toast.
	if r and r.accepted == false then
		local pok, shown = pcall(F.present_refusal, r, rec.opts.card)
		if pok and shown == true then r.presented = true end
	end
	-- opts.quiet_reasons = { [reasonKey] = true }: a refusal the SITE expects as a race it already lost (a cleanup action that crossed the
	-- round end's own cleanup on the messages: alreadySettled) is not a problem to show; the site's repair still runs. Reason key, server's word.
	local quiet = r and r.accepted == false and type(r.reason) == "table" and type(rec.opts.quiet_reasons) == "table"
		and rec.opts.quiet_reasons[r.reason.key] == true
	if r and r.accepted == false and not r.presented and not quiet then
		local tok, t = false, nil
		tok, t = pcall(F.fail_text, r)
		pcall(F.feed_refusal, rec.typ, tok and t or r.message or r.reason or r.rejection)
	end
	-- the ONE staging point for the round-end held stream off a reply (a play, settleRound, or any action that cleaned up the window);
	-- the push path stages the Match push's. Before the continuation, so native's end_round finds it. nil clears an older one.
	if r and r.accepted and r.view then pcall(F.after_animations_round_end, r.roundEndReplay, r.view) end
	if rec.started then
		-- start already moved native: the question is whether it is STILL where start left it, not whether it can take the step
		local valid = true
		if rec.opts.still_valid_started then
			local ok, v = pcall(rec.opts.still_valid_started)
			valid = ok and v ~= false
		end
		if not valid then STATS.moved_on = STATS.moved_on + 1 else STATS.resolved = STATS.resolved + 1 end
		if not (r and r.accepted) then
			-- refused or no reply: repair once, k never runs. repair is for REFUSALS only.
			repair_started_record(rec, r, why)
			return
		end
		if not valid then
			-- ACCEPTED but native moved off where start left it: the server owns the outcome, so it never reaches repair (a refusal
			-- path). The reply's view is taken in and rendered; native position only chose that k is skipped, never whether it happened.
			rec.rerender_wanted = true;
			(rec.opts.moved_on or function(x) moved_on_accepted(rec, x) end)(r, rec)
			if r.view then pcall(F.clear_round_end) end
			return
		end
		local ok, err = pcall(rec.k, r, why, rec.pre)
		if not ok then log.warn("[ACTION] continuation of " .. tostring(rec.typ) .. " failed: " .. tostring(err)) end
		return
	end
	local valid = true
	if rec.opts.still_valid then
		local ok, v = pcall(rec.opts.still_valid)
		valid = ok and v ~= false -- a still_valid that throws cannot vouch for native: take the moved-on path
	end
	if not valid then
		STATS.moved_on = STATS.moved_on + 1
		if r and r.accepted then
			rec.rerender_wanted = true; -- (the view renders after HELD clears)
			(rec.opts.moved_on or function(x) moved_on_accepted(rec, x) end)(r)
			-- native's held loop will never run for the round-end stream this reply staged: let go of the Planets it held back
			-- (the server's view, applied above, is the truth they are rendered from)
			if r.view then pcall(F.clear_round_end) end
		end
		return
	end
	STATS.resolved = STATS.resolved + 1
	local ok, err = pcall(rec.k, r, why, rec.pre)
	if not ok then log.warn("[ACTION] continuation of " .. tostring(rec.typ) .. " failed: " .. tostring(err)) end
end

-- The refusal funnel, part 2: after the site's repair (or k) has put its cards home, the taken-in view is rendered and, when it left the
-- blind, the transition is answered ONCE (F.answer_refusal: the same pvp_wait funnel a push uses). CLASS: a refusal adopted the reply's view
-- without answering the phase transition it carried; the answer lived in each refusing site, so the sites that lacked it left the blind on screen.
local function process(rec)
	process_record(rec)
	if rec.refusal_taken and rec.epoch == EPOCH then
		if rec.refusal_left_blind then
			-- the answer lays the view itself: the round end marks its leaving jokers first (Gros Michel), so nothing is laid here
			--   CLASS: two appliers of one view; whoever takes the round end is the one (match_push.lua only_stream is the push's half).
			rec.post_view = nil
			pcall(F.render.renderer.answer_refusal, rec.pre or rec.sent_view)
		elseif not rec.post_view then pcall(F.apply_view, S.VIEW) end -- (a default repair renders its post_view after HELD clears)
	end
end

-- One record's reply is in. HELD stays on it (running) through k / repair: a begin made meanwhile is a hand-off that replaces it, so
-- F.action_held() has no gap in a chain. The INPUT lock is released before k (as always). Afterwards the queue's head goes out.
local remove_cue
local function complete(rec)
	remove_cue(rec) -- the wait is over (reply, refusal, or no reply): the cue goes now, not after its own hold
	local was_held = rec == HELD
	if was_held then rec.running = true; INPUT_LOCKED = false; set_lock(nil) end
	if rec.t1 then sample_latency((rec.t1 - rec.t0) * 1000); note_reply_frame(rec) end
	local ok, err = pcall(process, rec)
	if not ok then log.warn("[ACTION] step of " .. tostring(rec.typ) .. " failed: " .. tostring(err)) end
	cleanup(rec)
	if was_held then
		rec.running = false
		if HELD == rec then HELD = nil; INPUT_LOCKED = false; set_lock(nil) end
		-- the re-render a moved-on or repaired record asked for: only now is `busy` false, so they act at once.
		-- Skipped on a hand-off (the next record of the chain will render its own reply).
		if rec.rerender_wanted and not HELD then
			if rec.post_view then
				pcall(F.apply_view, rec.post_view)
				-- the owner's number / row writers from that view (money, the round's hand rows): apply_server_writes writes neither
				local rn = F.render and F.render.renderer
				if rn and rn.write_view then pcall(rn.write_view, rec.post_view) end
			end
		end
		drain_queue(rec.reply_view)
	end
end

-- Read-only: is native still animating something that blocks the event queue? (Our own cue events are non-blocking, so they never
-- count.) No event manager (specs) = nothing to animate. This only decides whether the wait is VISIBLE, never a semantic answer.
-- An event the mod itself parked in the queue to wait for a reply (play gate, press wait, ...) carries
-- `ev.slatro_awaits_reply = true`: it holds the queue while the screen is static, so it is NOT native animating -- it is the wait.
-- Returns busy (a real native animation blocks), awaiting (a marked mod gate is still pending).
local function native_state()
	local G = g()
	local q = G and G.E_MANAGER and G.E_MANAGER.queues and G.E_MANAGER.queues.base
	if not q then return false, false end
	local busy, awaiting = false, false
	for i = 1, #q do
		local ev = q[i]
		if ev and not ev.complete then
			-- a marked gate counts whether or not it blocks the queue (a pack's creation event is non-blocking but is the thing waiting)
			if ev.slatro_awaits_reply then awaiting = true
			elseif ev.blocking ~= false then busy = true end
		end
	end
	return busy, awaiting
end

-- Pure: which cue text (or nil) for a held record. `idle_for` = seconds native has had nothing left to animate (nil = busy).
-- A line being re-made has the freeze screen (lib/ui/link_banner.lua), so no cue. The wait cue needs CUE_AFTER seconds of idle native AND an outcome still to come: a non-optimistic
-- action always has one; an optimistic action (input released at send, outcome often already on screen: a buy) only while a
-- marked mod gate is parked on this reply (`awaiting`).
local function cue_text(phase, optimistic, idle_for, awaiting)
	if phase == "RECONNECTING" then return nil end
	if phase == "FIX_SCREEN_ALL" then return "RECONNECTING..." end
	if optimistic and not awaiting then return nil end
	if idle_for and idle_for >= CUE_AFTER then return "WAITING FOR SERVER..." end
	return nil
end

local CUE_PENDING = {}  -- cue handles whose UIBox did not exist yet when they were removed: retried each step
local CUE_PENDING_MAX = 120
local CUE_PENDING_CAP = 16

local function drop_handle(h)
	local ok, done = pcall(F.wait_cue_remove, h)
	if ok and done == false then
		if #CUE_PENDING < CUE_PENDING_CAP then
			CUE_PENDING[#CUE_PENDING + 1] = { h = h, tries = 0 }
		else
			log.warn("[CUE] a cue handle could not be removed and the retry list is full: it will show for its own hold")
		end
	end
end

-- Takes the record's cue and its press toast (both handles) off the screen.
function remove_cue(rec)
	if not rec then return end
	local h, p = rec.cue_h, rec.press_h
	rec.cue_h, rec.cue, rec.press_h = nil, nil, nil
	if h then drop_handle(h) end
	if p then drop_handle(p) end
end

-- The held record is released, counted, never stepped: its cue goes, the lock is released, k never runs.
function drop_held()
	local rec = HELD
	remove_cue(HELD)
	HELD = nil
	INPUT_LOCKED = false
	STATS.dropped = STATS.dropped + 1
	set_lock(nil)
	cleanup(rec)
end

local function retry_pending_cues()
	local G = g()
	local paused = G and G.SETTINGS and G.SETTINGS.paused -- the event manager skips create events while paused: not a try
	for i = #CUE_PENDING, 1, -1 do
		local p = CUE_PENDING[i]
		if not paused then p.tries = p.tries + 1 end
		local ok, done = pcall(F.wait_cue_remove, p.h)
		if (ok and done ~= false) then
			table.remove(CUE_PENDING, i)
		elseif p.tries >= CUE_PENDING_MAX then
			log.warn("[CUE] gave up removing a cue handle after " .. CUE_PENDING_MAX .. " frames")
			table.remove(CUE_PENDING, i)
		end
	end
end

-- The cue while a held action waits: nothing is cancelled, the player is told -- only while the wait is visible (native idle).
-- The handle is kept so the cue goes the moment the hold ends (remove_cue) or native starts animating again.
local function cue(rec)
	local L = S.LINK
	local t = F.link_clock()
	local busy, awaiting = native_state()
	-- opts.gates_reply: the effect is held OUTSIDE the event queue until the reply (the reroll's shelf swap), so no event can carry
	-- the mark: the action itself says its wait is visible
	if rec.opts.gates_reply == true then awaiting = true end
	if busy then
		rec.idle_since = nil
		if rec.cue == "WAITING FOR SERVER..." then remove_cue(rec) end
	elseif not rec.idle_since then
		rec.idle_since = t
	end
	local text = cue_text(L and L.phase, rec.opts.optimistic == true, rec.idle_since and (t - rec.idle_since) or nil, awaiting)
	if rec.cue == "WAITING FOR SERVER..." and text ~= rec.cue then remove_cue(rec) end -- the outcome is no longer pending
	if text and (text ~= rec.cue or t - rec.cue_at >= CUE_REPEAT) then
		remove_cue(rec)
		rec.cue, rec.cue_at = text, t
		log.info(string.format("[CUE] show action=%s text=%s held_ms=%.0f", tostring(rec.typ), text, (t - rec.t0) * 1000))
		if F.wait_cue then
			local ok, h = pcall(F.wait_cue, text, (g() and g().C and g().C.ORANGE) or nil)
			rec.cue_h = ok and h or nil
		else
			show(text)
		end
	end
end

-- One step of the runner (called once a frame by M.tick, and by the specs).
local function step()
	-- A held action outlives nothing but its own screen: if the stage or the run changed since it began without going
	-- through leave_competitive (go_to_menu from a non-competitive screen, a new run), drop it -- release, count,
	-- never run k, never re-assert the lock on a stage it was not begun on.
	if HELD then
		local G = g()
		if (G and G.STAGE) ~= HELD.stage or (G and G.GAME) ~= HELD.game then
			-- (opts.survive_start_run: the ONE change it may outlive is Game:start_run's own, re-homed by F.action_start_run_began
			-- the moment native_run returns; any other change finds the record still on the old stage and drops it)
			log.warn("[ACTION] " .. tostring(HELD.typ) .. " dropped: the stage or run changed while it was held")
			drop_held()
		end
	end
	-- a queued press belongs to the screen it was made on, exactly like the held record
	for i = #QUEUE, 1, -1 do
		local q, G = QUEUE[i], g()
		if q.epoch ~= EPOCH or (G and G.STAGE) ~= q.stage or (G and G.GAME) ~= q.game then
			table.remove(QUEUE, i)
			queue_gone(q, "stage")
			STATS.queue_dropped = STATS.queue_dropped + 1
		end
	end
	-- the INPUT lock follows its own expectation (held, not optimistic, not inside k): a stray one is cleared, one native wiped
	-- (Game:prep_stage) is set again
	local lk = locks()
	if lk then
		if HELD and INPUT_LOCKED then
			if lk.slatro_action ~= true then lk.slatro_action = true end
		elseif lk.slatro_action then
			lk.slatro_action = nil
		end
	end
	if #RUNQ > 0 then
		local q = RUNQ
		RUNQ = {}
		for _, fn in ipairs(q) do
			local ok, err = pcall(fn)
			if not ok then log.warn("[ACTION] completion failed: " .. tostring(err)) end
		end
	end
	retry_pending_cues()
	-- ONE rule for every record, walked in send order (NOTIFY first, then HELD; the walk stops at the first record that must wait): a
	-- record waits out a native pause UNLESS the pause is the overlay it was pressed on (rec.overlay0, still up). Waiting for the end of the
	-- very screen the reply is meant to leave (Leave Lobby on the match end screen, New Run on the win overlay: endRun, whose continuation
	-- opens the setup menu) would never end.
	--   CLASS: a reply's completion gated on a native pause that only the completion itself would end.
	while NOTIFY[1] and NOTIFY[1].done and not must_wait(NOTIFY[1]) do complete(table.remove(NOTIFY, 1)) end
	if NOTIFY[1] and NOTIFY[1].done then return end -- the head is waiting out a pause: everything behind it keeps its place
	if HELD and HELD.done and must_wait(HELD) then return end -- native is on the Options screen: the hold stays, the step waits
	if paused() and not (HELD and HELD.done) then return end -- nothing is ready under the pause: the cue / queue wait too
	if HELD then
		if HELD.done then complete(HELD) else cue(HELD) end
	end
	-- nothing held: a press queued after a stage/run drop of the held record goes out now (guard against the current view)
	if not HELD and QUEUE[1] then drain_queue() end
end

function M.tick(done) --@wrap
	if not done then return end
	local ok, err = pcall(step)
	if not ok then log.warn("[ACTION] step failed: " .. tostring(err)) end
end --@wrap

-- the stuck-use watchdog. A use that never completed leaves native's input gates shut (G.GAME.STOP_USE > 0,
-- G.CONTROLLER.locks.use) or a consumable orphaned in G.play outside a hand play; every later press is then refused. When the mod
-- is idle (no held action, no queued press, no awaited reply, the event player drained) and a gate has been shut for WATCHDOG_SECS,
-- release them and dissolve the orphan. Reads native only to decide WHAT TO REPAIR, never a semantic answer. Returns "released" or nil.
M.WATCHDOG_SECS = 3
local WD_SINCE = nil
local function stuck_consumables()
	local G = g()
	local out = {}
	local play = G and G.play and G.play.cards
	if type(play) ~= "table" then return out end
	-- a real use is in flight in these states (vanilla use_card moves the consumable into G.play and sets PLAY_TAROT)
	if G.STATES and G.STATE ~= nil and (G.STATE == G.STATES.HAND_PLAYED or G.STATE == G.STATES.PLAY_TAROT) then return out end
	for _, c in ipairs(play) do
		if type(c) == "table" and type(c.ability) == "table" and c.ability.consumeable and not c.slatro_dissolving then out[#out + 1] = c end
	end
	return out
end
function M.use_gate_watchdog(now)
	local G = g()
	if not (G and G.GAME and G.CONTROLLER and S.ONLINE) then WD_SINCE = nil; return nil end
	if G.SETTINGS and G.SETTINGS.paused then WD_SINCE = nil; return nil end -- event timers stand still while paused
	local locks = G.CONTROLLER.locks or {}
	local stuck_stop = (tonumber(G.GAME.STOP_USE) or 0) > 0
	local orphans = stuck_consumables()
	if not (stuck_stop or locks.use or #orphans > 0) then WD_SINCE = nil; return nil end
	local busy = HELD ~= nil or QUEUE[1] ~= nil or (F.player and F.player.active and F.player.active())
	local native_busy, awaiting = native_state()
	if busy or native_busy or awaiting then WD_SINCE = nil; return nil end
	if WD_SINCE == nil then WD_SINCE = now; return nil end
	if now - WD_SINCE < M.WATCHDOG_SECS then return nil end
	WD_SINCE = nil
	log.warn("[ACTION] USE_GATE_RELEASED stop_use=" .. tostring(G.GAME.STOP_USE) .. " locks.use=" .. tostring(locks.use) .. " orphans=" .. #orphans)
	G.GAME.STOP_USE = 0
	if G.CONTROLLER.locks then G.CONTROLLER.locks.use = false end
	for _, c in ipairs(orphans) do
		c.slatro_dissolving = true
		pcall(function()
			if c.start_dissolve then c:start_dissolve() elseif c.remove then c:remove() end
		end)
	end
	if S.VIEW then pcall(F.apply_view, S.VIEW) end -- the rows renderer re-renders the view once the orphans are gone
	return "released"
end

-- FRAME_OVER_MS: one 60 fps frame. bridge_frames_over counts the frames at or above it (the soak gates on the COUNT, so one
-- descheduled frame on a loaded machine is noise and a repeatedly slow mod is not).
local FRAME_OVER_MS = 16 -- keep equal to lib/result.lua SOAK_FRAME_OVER_MS (headless)

-- The bootstrap times the whole mod part of a frame (transport.tick + this step + sync.tick) and records the worst.
function M.note_frame_ms(ms) --@wrap
	local st = nstat()
	if ms > st.bridge_frame_max_ms then st.bridge_frame_max_ms = ms end
	if ms >= FRAME_OVER_MS then st.bridge_frames_over = st.bridge_frames_over + 1 end
end --@wrap

-- Leaving competitive mode: the held record, the notify records and the queued completions are dropped unrun.
ctx.on_leave(function() --@wrap
	EPOCH = EPOCH + 1
	local held, notify = HELD, NOTIFY
	remove_cue(HELD)
	if HELD then STATS.dropped = STATS.dropped + 1 end
	STATS.dropped = STATS.dropped + #NOTIFY
	STATS.queue_dropped = STATS.queue_dropped + #QUEUE
	HELD, NOTIFY, RUNQ, QUEUE = nil, {}, {}, {}
	NOTICE_H = nil
	INPUT_LOCKED = false
	set_lock(nil)
	cleanup(held)
	for _, rec in ipairs(notify) do cleanup(rec) end
end) --@wrap

M.test_exports = { --@wrap
	action = F.action,
	action_held = F.action_held,
	action_start_run_began = F.action_start_run_began,
	action_tracked = F.action_tracked,
	action_step = step,
	use_gate_watchdog = M.use_gate_watchdog,
	note_frame_ms = M.note_frame_ms,
	action_stats = function() return STATS end,
	-- what is legitimately still in flight (the harness's end-of-run ledger: begun = resolved + moved_on + dropped + these)
	action_pending = function() return { held = HELD ~= nil and 1 or 0, notify = #NOTIFY, queued = #QUEUE,
			optimistic = HELD ~= nil and HELD.opts.optimistic == true } end,
	resolve_later = F.resolve_later,
} --@wrap

return M --@wrap
end --@wrap
