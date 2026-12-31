-- Watching a finished game: the mod answers its own actions from the recording and no game action ever leaves the machine.
-- Opens the watch connection, fetches the recording in chunks ahead of need, keeps the queue of what is due, and hands it to the part
-- that presses the buttons (lib/watch.lua, a later piece).
--
-- Technical notes:
-- The recording is FETCHED, never streamed move by move. The server keeps one WatchRoom per watch (a shared clock: position, playing, speed,
-- skip waits) and serves this seat's queue of items in delivery order. An item is one of
--   push  {n, i, t, kind="push", line, closesSettle?}   a line the live server pushed to this seat
--   act   {n, i, t, kind="act", action, args, targets, reply, settleWindow?}   an action the seat pressed, with the reply it got
--   end   {n, i, t, kind="end", line, reconstructed}    the result; always last
--
-- WHO DOES WHAT.
--   * This file owns: the connection's open and close, the chunks, the per-seat queue, the room clock, seeks and generations, the answers
--     to the mod's own requests, and whether we are watching at all (S.WATCH, set and cleared only here).
--   * The performer (lib/watch.lua) asks M.next_due(), then either M.deliver_push(n) (push / end items) or M.start_press(n) and clicks the
--     button a player would click. That click goes F.action -> F.request, which lands in M.request: the item's reply comes back through the
--     SAME callback a live reply uses (so the sequence, the held state and the animation order are the live ones). An action with no
--     matching item is refused here, with a refusal reply, and nothing is sent.
--   * Pushes go to W.INBOX through F.watch_wire.inject, so they reach the existing push router exactly like live pushes: never while an
--     action is held, never between a reply and its native step.
--   * The automatic round-end settle (settleRound, three sites in lib/render/roundend.lua) is held at the top of F.action (M.defer_settle).
--     It is released by this file when the recording's own settle item is due, dropped through its undo_press when a push closes the
--     settle window first, and cleared on a seek. The performer never sees settle items.
--
-- THE LINE. While watching, S.WATCH = { ticket, seat }. The transport (lib/transport/*.lua) reads it: the link's auth command sends
-- watchAttach instead of auth, F.request / F.send_fire / F.send_oneway never write a game message, no login of any kind runs, no token is
-- saved, S.RESUMABLE is never set. The only lines written are the watch* messages (through F.watch_wire.tx) and the heartbeat.
--
-- GENERATIONS. Every watch message carries a generation. A seek makes the server start a new one (watchRoom with a higher number): the old
-- generation's queue, pending answers and deferred settles are dropped, and a baseline (watchBaseline) rebuilds the screen from the last view at
-- or before the target. Anything that arrives tagged with an older generation is ignored. A late chunk never skips: while the head of the
-- queue is missing nothing later is delivered (M.state().stalled), and the missing progress makes the server hold the room.
--
-- API (F.watch_link):
--   open(ticket)            start watching with a one-time ticket: drops the signed-in line, opens the watch line. true | false, why
--   close(reason)           the ONE exit, safe twice and at any moment: with S.WATCH still set the watched game is dropped and the menu is
--                           reached (no forfeit question, nothing sent); then what open changed is put back and a player who was signed in
--                           signs in again. Options > Main Menu, Leave Match, the end screen's and the banner's leave all end here.
--   closing()               true while close is running (the go_to_menu add-on lets the menu through then)
--   play() pause() speed(x) skip_waits(on) seek(t)     the room's controls (sent to the server; the room answers with watchRoom)
--   next_due()              the item at the head of the queue when its time has come, else nil (never a settle item)
--   deliver_push(n)         route the push / end item n (n must be the head); true | false, why
--   start_press(n)          the performer is about to press act item n (n must be the head); true | false, why
--   cancel_press(n)         the performer cannot press item n: it is passed over (the performer then asks for rebaseline)
--   rebaseline(t)           drop the queue and ask the server for a fresh baseline at t (same generation)
--   window_paused(on)       the game window sits in Options: tell the room (it pauses visibly)
--   info() state()          what the server said about this watch / where the link is now
--   on_close(fn)            fn(reason) runs when a watch ends (a later piece puts back what it changed)
-- Plumbing the transport and action.lua call: request, defer_settle, line, attached, refused, note_dropped.
--
-- Module-private state resets through ctx.on_leave. Shape: `return function(S, F, ctx) ... return M end`.
--

return function(S, F, ctx) --@wrap
local log = ctx.log --@wrap
local M = {} --@wrap

M.AHEAD_ITEMS = 24        -- keep at least this many items fetched ahead of the head...
M.AHEAD_MS = 20000        -- ...and at least this much game time ahead of the room position
M.CHUNK_RETRY_S = 15      -- a chunk or baseline request with no answer is asked again after this long
M.PROGRESS_EVERY_S = 3    -- watchProgress is sent at least this often (a silent member leaves the room's barrier)
M.PROGRESS_MIN_S = 0.25   -- ...and at most this often
M.IDLE_S = 0.3            -- the window counts as done showing something after this long without anything moving
M.SETTLE_WAIT_S = 60      -- a due settle item the game never started is passed over after this long (a long score count-up can run past 10 s first)
M.SEEK_WAIT_S = 10        -- a seek the server never answered with a new generation is given up after this long

-- the refusal an action gets that is not part of the recording (the shape of a server error reply: F.parse_reply reads it as usual)
local REFUSAL = '{"type":"error","accepted":false,"rejection":"watching: that is not part of the recording",'
	.. '"reason":{"key":"watching","params":{"message":"watching a recorded game"}}}'

-- ---- module-private state (resets through ctx.on_leave at the bottom) ---------------------------------------------------------
local SAVED = nil          -- what open() found, put back by close(): { player_id, token, seq, resumable, offers, lab, run_lost, link_dead, signed_in }
local ON_CLOSE = {}        -- functions registered by later pieces; the only thing that survives a close (registration, not state)
local INFO = nil           -- watchAttached as received: { seat, room, title, chapters, raw }
local ROOM, ROOM_AT = nil, 0 -- the last watchRoom body and the link-clock time it arrived
local GENERATION = 0              -- the generation in force
local READY = false        -- a baseline of this generation is in
local SEEKING, SEEK_AT = false, 0
local ITEMS = {}           -- n -> item, from the head on
local CURSOR, LAST_N = nil, nil -- the head's index; the highest index loaded
local FETCH_NEXT, END_SEEN, CHUNK_AT = nil, false, nil -- the next index to fetch; the server said "end"; when the chunk request in flight went out
local BASE_WANT, BASE_AT = nil, nil -- the time a baseline is wanted at, and when its request last went out
local BASE_T = nil
local STATS = nil          -- the "stats so far" of the baseline
local ENDED = false        -- the end item was delivered
local AWAITED = nil        -- the act item whose press has started (until its reply is delivered)
local ANSWERS = {}         -- replies owed to callers, delivered from M.tick: { cb, gen, item?, line? }
local DEFERRED = {}        -- settles held at the top of F.action: { typ, extra, k, opts }
local RELEASING = false    -- a held settle is being released through F.action right now
local SETTLE_SINCE = nil   -- link-clock time the head became a due settle item with nothing held for it
local STARTED_T, SENT_STARTED, SENT_PAUSED, PROGRESS_AT = nil, nil, false, nil
local BUSY_AT, BUSY_SEEN, SENT_BUSY = nil, nil, false -- when something last moved here, the item it was seen for, what the room was told
local PAUSED = false       -- the game window sits in Options
local DROPPED = {}         -- what was refused or dropped locally, by kind (log once per kind, count always)
local LAST_ERROR = nil
local CLOSING = false      -- M.close is running
local SEEK_FROM = nil      -- the generation in force when a seek was asked: a baseline of it is stale

local function now() return F.link_clock() end

local function encode(v)
	local j = ctx.json
	if not j then return nil end
	local ok, s = pcall(j.encode, v)
	return ok and s or nil
end

local function wire() return F.watch_wire end

-- ---- the room clock -----------------------------------------------------------------------------------------------------------
-- Game time in ms from the archive's start, as of now: the last watchRoom position, run forward at the room's speed while it plays and is
-- not holding. A nil `holding` is JSON null.
local function position()
	if type(ROOM) ~= "table" then return 0 end
	local p = tonumber(ROOM.position) or 0
	if ROOM.playing == true and not ROOM.holding then
		p = p + (now() - ROOM_AT) * 1000 * (tonumber(ROOM.speed) or 1)
	end
	return p
end

local function loaded_ahead()
	if CURSOR == nil or LAST_N == nil or LAST_N < CURSOR then return 0 end
	return LAST_N - CURSOR + 1
end

-- ---- local refusals and drops -------------------------------------------------------------------------------------------------
function M.note_dropped(kind)
	kind = tostring(kind)
	DROPPED[kind] = (DROPPED[kind] or 0) + 1
	if DROPPED[kind] == 1 then log.info("[WATCH] not sent while watching: " .. kind) end
end

-- ---- answers ------------------------------------------------------------------------------------------------------------------
-- Every caller of a request is answered exactly once: with the item's reply, with a refusal, or (a seek, a close) with "no reply can come".
local function fail_answers(why)
	local list = ANSWERS
	ANSWERS = {}
	for _, a in ipairs(list) do pcall(a.cb, nil, why) end
end

-- The item is done: the head moves past it. Nothing earlier than the head is ever kept.
local function finish_item(item)
	ITEMS[item.n] = nil
	if CURSOR == item.n then CURSOR = item.n + 1 end
	if AWAITED == item then AWAITED = nil end
	STARTED_T = item.t
	if type(item.stats) == "table" then STATS = item.stats end -- the stats so far (F.watch_link.state().stats, read by the watch panels)
end

local function deliver_answers()
	while ANSWERS[1] do
		local a = table.remove(ANSWERS, 1)
		if a.gen ~= GENERATION then
			pcall(a.cb, nil, "watch_seek")
		else
			local line = a.line
			if a.item then
				line = encode(a.item.reply)
				finish_item(a.item) -- the head moves BEFORE the callback: a follow-up press started from it sees the next item
			end
			local ok, err
			if line then ok, err = pcall(a.cb, line) else ok, err = pcall(a.cb, nil, "unreadable recorded reply") end
			if not ok then log.warn("[WATCH] a reply callback failed: " .. tostring(err)) end
		end
	end
end

-- Does the request the game just made ask for what item `it` recorded? The wire type must be the same; every argument the recording
-- names and the request also carries must be equal (the request may carry more: the performer resolves cards by uid, and the
-- request adds fields of its own). An `extra` that cannot be read compares the type alone.
local function same(a, b)
	if type(a) ~= type(b) then return false end
	if type(a) ~= "table" then return a == b end
	for k, v in pairs(a) do if not same(v, b[k]) then return false end end
	for k in pairs(b) do if a[k] == nil then return false end end
	return true
end

local function request_args(extra)
	if extra == "" then return {} end
	local j = ctx.json
	if not j then return nil end
	local ok, d = pcall(j.decode, "{" .. (extra:gsub("^%s*,", "")) .. "}")
	return ok and type(d) == "table" and d or nil
end

local function matches(item, typ, extra)
	if item.action ~= typ then return false end
	local want = type(item.args) == "table" and item.args or {}
	local got = request_args(extra)
	if got == nil then return true end
	for k, v in pairs(want) do
		if got[k] ~= nil and not same(v, got[k]) then return false end
	end
	return true
end

-- F.request while watching (lib/transport/api.lua): answered here, never written.
function M.request(typ, extra, on_reply)
	local item = AWAITED
	if item ~= nil and not item.taken and READY and not SEEKING and matches(item, typ, extra) then
		item.taken = true
		ANSWERS[#ANSWERS + 1] = { cb = on_reply, gen = GENERATION, item = item }
		return
	end
	if item ~= nil and item.action == typ then log.info("[WATCH] the press did not match the recording: wanted " .. tostring(encode(item.args)) .. " sent " .. tostring(extra)) end
	M.note_dropped("action " .. tostring(typ))
	ANSWERS[#ANSWERS + 1] = { cb = on_reply, gen = GENERATION, line = REFUSAL }
end

-- ---- generations --------------------------------------------------------------------------------------------------------------
-- Everything of the old generation goes: the queue, the answers still owed (their callers are told no reply can come), the held settles
-- (silently: a seek's baseline rebuilds the screen). `generation` nil keeps the number (a rebaseline in the same generation).
local function reset_generation(generation)
	if generation ~= nil then GENERATION = generation end
	fail_answers("watch_seek")
	DEFERRED, AWAITED, RELEASING, SETTLE_SINCE = {}, nil, false, nil
	ITEMS, CURSOR, LAST_N, FETCH_NEXT, END_SEEN, CHUNK_AT = {}, nil, nil, nil, false, nil
	READY, ENDED, BASE_AT = false, false, nil
	-- the lines already handed to the push router for the old state and not yet routed go too (a result of the old game must never be
	-- applied over the rebuilt one): the one place that forgets them, whatever kind of line they are
	wire().forget_injected()
	F.watch_forget_held()
end

local function want_baseline(t)
	BASE_WANT = math.max(0, math.floor(tonumber(t) or 0))
end

local function send_baseline()
	local seq = wire().tx("watchBaseline", ',"generation":' .. GENERATION .. ',"t":' .. BASE_WANT)
	if seq then BASE_AT = now() end
end

-- ---- what the server says -------------------------------------------------------------------------------------------------------
local LINE = {}

local function inject(line)
	if type(line) ~= "string" then line = encode(line) end
	if line then wire().inject(line) end
end

function LINE.watchRoom(d)
	local g = tonumber(d.generation) or GENERATION
	if g < GENERATION then return end
	ROOM, ROOM_AT = d, now()
	if g > GENERATION then
		-- a seek (ours or another window's): the old queue is void, the baseline of the new generation rebuilds the screen
		reset_generation(g)
		SEEK_FROM = nil
		SEEKING, SEEK_AT = true, now()
		want_baseline(position())
	end
end

function LINE.watchBase(d)
	if tonumber(d.generation) ~= GENERATION or BASE_WANT == nil then return end
	if SEEKING and SEEK_FROM == GENERATION then return end -- a baseline of the state the seek just left: the new generation's is coming
	BASE_WANT, BASE_AT = nil, nil
	ITEMS, LAST_N, END_SEEN, CHUNK_AT, ENDED = {}, nil, false, nil, false
	CURSOR = tonumber(d.next) or 1
	FETCH_NEXT = CURSOR
	BASE_T, STATS, STARTED_T = tonumber(d.t) or 0, d.stats, tonumber(d.t) or 0
	READY, SEEKING = true, false
	inject(d.start)
	if type(d.followUps) == "table" then for _, l in ipairs(d.followUps) do inject(l) end end -- the opponent summary, the PvP ready flags
end

function LINE.watchChunk(d)
	if tonumber(d.generation) ~= GENERATION or not READY or SEEKING or tonumber(d.from) ~= FETCH_NEXT then return end
	CHUNK_AT = nil
	for _, it in ipairs(type(d.items) == "table" and d.items or {}) do
		local n = tonumber(it.n)
		if n and n >= CURSOR then
			it.n = n
			ITEMS[n] = it
			if LAST_N == nil or n > LAST_N then LAST_N = n end
		end
	end
	FETCH_NEXT = tonumber(d.next) or FETCH_NEXT
	END_SEEN = d["end"] == true
end

-- A baseline or chunk request was refused because this window's byte budget is empty. The refusal names the request, the generation it
-- was asked in and the wait in ms (machine-readable, no English matching): the request goes out again after that wait. Only the newest
-- state's request is retried (an older generation's refusal is ignored: its baseline is not wanted any more, the newest seek has its own).
local MAX_WAIT_S = 10
function LINE.error(d)
	local r = type(d.reason) == "table" and d.reason or nil
	local p = r and type(r.params) == "table" and r.params or nil
	if not (r and r.key == "watchTooFast" and p) then M.note_dropped("error line"); return end
	if tonumber(p.generation) ~= GENERATION then return end
	local wait = math.min(math.max((tonumber(p.waitMs) or 0) / 1000, 0), MAX_WAIT_S)
	local due = now() - M.CHUNK_RETRY_S + wait -- the retry timers fire when this much time has passed
	if p.request == "watchBaseline" then
		if BASE_WANT ~= nil then BASE_AT = due end
	elseif p.request == "watchSteps" then
		if CHUNK_AT ~= nil then CHUNK_AT = due end
	end
end

-- The server ended this window for good (another window took its seat, or the room ended): the watch closes here and the line is NOT
-- dialled again. A line cut without this message is a lost connection and does reconnect.
function LINE.watchClosed(d)
	if d.final ~= true then M.note_dropped("watchClosed not final"); return end
	LAST_ERROR = type(d.text) == "string" and d.text or "the replay was closed"
	log.info("[WATCH] closed by the server: " .. LAST_ERROR)
	M.close(LAST_ERROR)
end

-- A line of the watch family (the transport hands every `watch*` line here).
function M.line(l)
	if not S.WATCH then return end
	local d = F.decode(l)
	local h = type(d) == "table" and LINE[d.type]
	if h then h(d) else M.note_dropped("line " .. tostring(type(d) == "table" and d.type)) end
end

-- ---- opening and closing ------------------------------------------------------------------------------------------------------------
function M.open(ticket)
	if S.WATCH then return false, "already watching" end
	if type(ticket) ~= "string" or ticket == "" then return false, "no ticket" end
	if F.line_in_use() then return false, "a game is in progress" end
	local saved = { player_id = S.PLAYER_ID, token = S.TOKEN, seq = S.SEQ, resumable = S.RESUMABLE, offers = S.OFFERS, lab = S.LAB,
		run_lost = S.RUN_LOST, link_dead = S.LINK_DEAD, signed_in = S.CONN ~= nil and S.AUTHED == true }
	S.WATCH = { ticket = ticket }
	local ok, why = wire().open_line()
	if not ok then S.WATCH = false; return false, why end
	SAVED, LAST_ERROR = saved, nil
	return true
end

local function listeners(reason)
	for _, fn in ipairs(ON_CLOSE) do
		local ok, err = pcall(fn, reason)
		if not ok then log.warn("[WATCH] an on_close function failed: " .. tostring(err)) end
	end
end

-- What open() changed goes back (the player's own id, token, sequence number and the rest).
local function restore(saved)
	if not saved then return end
	S.PLAYER_ID, S.TOKEN, S.SEQ, S.RESUMABLE, S.OFFERS, S.LAB = saved.player_id, saved.token, saved.seq, saved.resumable, saved.offers, saved.lab
	S.RUN_LOST, S.LINK_DEAD = saved.run_lost, saved.link_dead
end

-- The watched game's screen goes and the title menu comes back. The player's own run was never touched and nothing is sent: S.WATCH is
-- still set the whole time, so every guard that keeps a watch away from the live line (transport, the resume marker, the forfeit question
-- in go_to_menu) is still in force while the game is dropped.
local function drop_watched_game()
	wire().drop_line()
	-- A native start queued for the recorded game (its matchStart was taken in and the screen wipe is still running) has not put the run on
	-- screen yet: the stage is not RUN, but the menu must still be reached (the start itself does nothing once its game is gone).
	local start_pending = S.TAKE_UPDATE_RUN ~= false and S.TAKE_UPDATE_RUN ~= nil
	F.leave_competitive() -- the match, run and view of the recording and every module's own state; CLOSING lets it through
	pcall(function() if S.UI_MOD then S.UI_MOD.hide_pvp_hud() end end)
	pcall(function() G.FUNCS.exit_overlay_menu() end)
	if start_pending or (G and G.STAGES and G.STAGE == G.STAGES.RUN) then pcall(function() G.FUNCS.go_to_menu() end) end
end

-- The ONE way out of a watch (the Exit button, Options > Main Menu, Leave Match, the end screen's and the link banner's leave, a server
-- close, a refused attach). The order is the point: first, with S.WATCH still set, the watched game is dropped and the menu is reached
-- (no forfeit question, nothing sent); only then does the player's own state come back and a player who was signed in sign in again.
-- Safe to call twice, and at any moment (mid-hand, mid-pack, a countdown, the end screen, a dead link).
--   CLASS: two exits with different orders (the watch flag cleared before the game was left, so the leave ran as the player's own).
function M.close(reason)
	if not S.WATCH or CLOSING then return false end
	CLOSING = true
	local saved = SAVED
	fail_answers("watch_closed")
	reset_generation(0)
	INFO, ROOM, SEEKING, PAUSED = nil, nil, false, false
	local why = LAST_ERROR -- what the server said stays readable after the close (the leave resets the rest)
	local ok, err = pcall(drop_watched_game)
	if not ok then log.warn("[WATCH] leaving the watched game failed: " .. tostring(err)) end
	SAVED, LAST_ERROR = nil, why
	S.WATCH = false
	restore(saved)
	CLOSING = false
	log.info("[WATCH] closed" .. (reason and (": " .. tostring(reason)) or ""))
	listeners(reason)
	if saved and saved.signed_in then pcall(function() F.connect(function() end) end) end
	return true
end

-- A close is running (go_to_menu asks: its add-on lets the menu through then instead of starting a second close).
function M.closing() return CLOSING end

-- watchAttached (transport): the line is up as the watched seat. Every attach, first or after a cut line, starts a clean generation and
-- asks for the baseline at the room's position.
function M.attached(d)
	if not S.WATCH or type(d) ~= "table" then return end
	S.WATCH.seat = d.seat
	INFO = { seat = d.seat, room = d.room, title = d.title or d, chapters = d.chapters, raw = d }
	ROOM, ROOM_AT = type(d.room) == "table" and d.room or {}, now()
	reset_generation(tonumber(ROOM.generation) or 1)
	SEEKING = false
	want_baseline(position())
end

-- watchAttach was refused (a bad or expired ticket, a wire version mismatch): the watch ends and says why.
function M.refused(text)
	LAST_ERROR = tostring(text)
	log.warn("[WATCH] attach refused: " .. LAST_ERROR)
	M.close(LAST_ERROR)
end

function M.on_close(fn) ON_CLOSE[#ON_CLOSE + 1] = fn end

-- ---- the room's controls --------------------------------------------------------------------------------------------------------------
local function control(op, value)
	if not S.WATCH then return false end
	local extra = ',"op":"' .. op .. '"'
	if value ~= nil then extra = extra .. ',"value":' .. (encode(value) or "null") end
	return wire().tx("watchControl", extra) ~= nil
end

function M.play() return control("play") end
function M.pause() return control("pause") end
function M.speed(x) return control("speed", tonumber(x)) end
function M.skip_waits(on) return control("skipWaits", on == true) end

-- A seek: the old generation's answers and deferred settles die NOW (the new generation's baseline rebuilds the screen); nothing is
-- delivered until it is in.
function M.seek(t)
	if not S.WATCH or not control("seek", tonumber(t)) then return false end
	fail_answers("watch_seek")
	if AWAITED ~= nil then AWAITED.taken = nil end -- its answer was just failed: the item must be matchable again if the seek gets nowhere
	DEFERRED, AWAITED, RELEASING, SETTLE_SINCE = {}, nil, false, nil
	BASE_WANT, BASE_AT = nil, nil -- a baseline still wanted for the old state is not wanted any more
	SEEK_FROM = GENERATION
	SEEKING, SEEK_AT = true, now()
	return true
end

-- Same generation, a fresh baseline at t (the performer could not press an item: land on the state after it).
function M.rebaseline(t)
	if not S.WATCH then return false end
	reset_generation(nil)
	want_baseline(t)
	return true
end

function M.window_paused(on) PAUSED = on == true end

-- ---- the queue, for the performer ---------------------------------------------------------------------------------------------------------
local function is_settle(item) return item ~= nil and item.kind == "act" and item.settleWindow == true end

function M.next_due()
	if not S.WATCH or not READY or SEEKING or AWAITED ~= nil or ENDED or CURSOR == nil then return nil end
	local item = ITEMS[CURSOR]
	if item == nil or is_settle(item) then return nil end
	if (tonumber(item.t) or 0) > position() then return nil end
	return item
end

local function head(n)
	if not S.WATCH or not READY or SEEKING or CURSOR == nil then return nil, "not ready" end
	if AWAITED ~= nil then return nil, "a press is in progress" end
	local item = ITEMS[CURSOR]
	if item == nil or item.n ~= n then return nil, "not the head of the queue" end
	return item
end

-- A held settle whose window a push closes is dropped through the site's own undo_press (no toast), before the push is routed.
local function drop_deferred()
	local list = DEFERRED
	DEFERRED = {}
	for _, d in ipairs(list) do
		if type(d.opts.undo_press) == "function" then
			local ok, err = pcall(d.opts.undo_press, nil, "watch_window_closed")
			if not ok then log.warn("[WATCH] undo_press of a dropped settle failed: " .. tostring(err)) end
		end
	end
end

function M.deliver_push(n)
	local item, why = head(n)
	if not item then return false, why end
	if item.kind ~= "push" and item.kind ~= "end" then return false, "not a push" end
	if item.closesSettle == true then drop_deferred() end
	if item.kind == "end" then DEFERRED, ENDED = {}, true end -- no settle recorded before the end: answer nothing, the result closes the screen
	inject(item.line)
	finish_item(item)
	return true
end

function M.start_press(n)
	local item, why = head(n)
	if not item then return false, why end
	if item.kind ~= "act" or is_settle(item) then return false, "not a press" end
	AWAITED, STARTED_T = item, item.t
	return true
end

-- The performer could not find what to press: the item is passed over. (The performer then asks for rebaseline.)
function M.cancel_press(n)
	local item = AWAITED
	if item == nil or item.n ~= n or item.taken then return false end
	finish_item(item)
	return true
end

-- ---- the automatic settle -----------------------------------------------------------------------------------------------------------------
function M.defer_settle(typ, extra, k, opts)
	if not S.WATCH or RELEASING then return false end
	local item = CURSOR and ITEMS[CURSOR]
	if READY and not SEEKING and AWAITED == nil and is_settle(item) and (tonumber(item.t) or 0) <= position() then
		AWAITED, STARTED_T = item, item.t -- the recording's settle is due right now: this one goes straight through, answered with its reply
		return false
	end
	DEFERRED[#DEFERRED + 1] = { typ = typ, extra = extra, k = k, opts = opts }
	return true
end

-- The recording's settle is due and the game has asked for one: it goes through F.action as a normal action (begin_record, held, the
-- lock) and its request is answered with the recorded reply on the next step.
local function release_settle(item)
	local d = DEFERRED[1]
	if F.action_held() then return end -- the line is busy with another action: the next frame tries again
	table.remove(DEFERRED, 1)
	AWAITED, STARTED_T = item, item.t
	RELEASING = true
	local ok, began = pcall(function() return F.action(d.typ, d.extra, d.k, d.opts) end)
	RELEASING = false
	if not ok or began == false then
		AWAITED = nil
		table.insert(DEFERRED, 1, d)
		if not ok then log.warn("[WATCH] releasing the settle failed: " .. tostring(began)) end
	end
end

local function settle_step()
	local item = ITEMS[CURSOR or 0]
	if not (READY and not SEEKING and AWAITED == nil and is_settle(item) and (tonumber(item.t) or 0) <= position()) then
		SETTLE_SINCE = nil
		return
	end
	if DEFERRED[1] then SETTLE_SINCE = nil; release_settle(item); return end
	SETTLE_SINCE = SETTLE_SINCE or now()
	if now() - SETTLE_SINCE >= M.SETTLE_WAIT_S then
		-- the game never started this settle (it did not reach the point where it sends one): the queue must not wait for ever
		log.warn("[WATCH] the recorded settle was never started by the game: passed over (n=" .. tostring(item.n) .. ")")
		M.note_dropped("settle passed over")
		finish_item(item)
		SETTLE_SINCE = nil
		M.rebaseline(tonumber(item.t) or 0) -- its recorded result never applied: the screen lands on the state after it
	end
end

-- ---- the frame step -------------------------------------------------------------------------------------------------------------------------
local function fetch_step()
	if BASE_WANT ~= nil then
		if BASE_AT == nil or now() - BASE_AT >= M.CHUNK_RETRY_S then send_baseline() end
		return
	end
	if not READY or SEEKING or END_SEEN then return end
	if CHUNK_AT ~= nil then
		if now() - CHUNK_AT >= M.CHUNK_RETRY_S then CHUNK_AT = nil end -- no answer: ask again
		return
	end
	local last = LAST_N and ITEMS[LAST_N]
	local need = loaded_ahead() < M.AHEAD_ITEMS or last == nil or (tonumber(last.t) or 0) < position() + M.AHEAD_MS * math.max(1, (type(ROOM) == "table" and tonumber(ROOM.speed) or 1) / 4)
	if need and wire().tx("watchSteps", ',"generation":' .. GENERATION .. ',"from":' .. tostring(FETCH_NEXT)) then CHUNK_AT = now() end
end

-- Is this window still showing what it started? The room never skips ahead while one is.
local function busy_now(t)
	local play = F.watch_play
	if STARTED_T ~= BUSY_SEEN or (play and play.idle and not play.idle()) then BUSY_SEEN, BUSY_AT = STARTED_T, t end
	return BUSY_AT ~= nil and t - BUSY_AT < M.IDLE_S
end

local function progress_step()
	if not READY then return end
	local t = now()
	local busy = busy_now(t)
	local dirty = STARTED_T ~= SENT_STARTED or PAUSED ~= SENT_PAUSED or busy ~= SENT_BUSY
	if PROGRESS_AT ~= nil then
		local since = t - PROGRESS_AT
		if since < M.PROGRESS_MIN_S or (not dirty and since < M.PROGRESS_EVERY_S) then return end
	end
	local extra = ',"generation":' .. GENERATION .. ',"started":' .. tostring(math.floor(STARTED_T or 0)) .. ',"paused":' .. tostring(PAUSED) .. ',"busy":' .. tostring(busy)
	if wire().tx("watchProgress", extra) then PROGRESS_AT, SENT_STARTED, SENT_PAUSED, SENT_BUSY = t, STARTED_T, PAUSED, busy end
end

function M.tick(done) --@wrap
	if not done or not S.WATCH then return end
	deliver_answers()
	if SEEKING and now() - SEEK_AT >= M.SEEK_WAIT_S then
		SEEKING, SEEK_FROM = false, nil -- the server never started a new generation for the seek: carry on with what we have
		if not READY then want_baseline(position()) end -- (a baseline that was in flight when the seek came is asked for again)
		log.warn("[WATCH] a seek got no new generation: carrying on")
	end
	settle_step()
	fetch_step()
	progress_step()
end --@wrap

-- ---- reads ------------------------------------------------------------------------------------------------------------------------------------
function M.info() return INFO end

function M.last_error() return LAST_ERROR end

function M.state()
	local missing = READY and not SEEKING and CURSOR ~= nil and ITEMS[CURSOR] == nil and not ENDED
	return { watching = S.WATCH, seat = S.WATCH and S.WATCH.seat or nil, generation = GENERATION, ready = READY, seeking = SEEKING,
		ended = ENDED, position = position(), length = type(ROOM) == "table" and tonumber(ROOM.length) or nil, speed = type(ROOM) == "table" and tonumber(ROOM.speed) or 1, skip_waits = type(ROOM) == "table" and ROOM.skipWaits == true, cursor = CURSOR, loaded = loaded_ahead(), end_seen = END_SEEN, base_t = BASE_T, stats = STATS,
		awaiting = AWAITED and AWAITED.n or nil, deferred = #DEFERRED, answers = #ANSWERS, dropped = DROPPED,
		stalled = missing and not (END_SEEN and CURSOR >= (FETCH_NEXT or 0)) or false,
		playing = type(ROOM) == "table" and ROOM.playing == true, holding = type(ROOM) == "table" and ROOM.holding or nil }
end

F.watch_link = M

ctx.on_leave(function() --@wrap
	-- Leaving competitive mode ends a watch too: the leave already closes the connection and resets the shared state, so only this file's
	-- own state and the flag go.
	-- A leave that did not come through M.close (another caller of F.leave_competitive) still puts the player's own state back, after
	-- every earlier on_leave function ran with the watch flag set. A close in progress keeps the flag: M.close clears it itself.
	local saved = SAVED
	if S.WATCH then fail_answers("watch_closed") end
	reset_generation(0)
	SAVED, INFO, ROOM, SEEKING, PAUSED, LAST_ERROR = nil, nil, nil, false, false, nil
	BUSY_AT, BUSY_SEEN, SENT_BUSY = nil, nil, false
	STARTED_T, SENT_STARTED, SENT_PAUSED, PROGRESS_AT, BASE_WANT, BASE_T, STATS, SEEK_FROM = nil, nil, false, nil, nil, nil, nil, nil
	DROPPED = {}
	if not CLOSING then
		if S.WATCH then restore(saved) end
		S.WATCH = false
	end
end) --@wrap

return M --@wrap
end --@wrap
