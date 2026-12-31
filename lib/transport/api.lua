-- Part of lib/transport.lua: the async API, F.connect, the run start, reply parsing, the frame tick and the check_messages drain.
-- Moved as-is from lib/transport.lua. Loaded through ctx.load_lib; not a module (see bridge_files.parts).
-- The connection state is on W (INBOX, RXBUF, TXBUF, PENDING, CONNECTING, ...), shared with the other parts.
return function(S, F, ctx, M, W)
local BANNER, DEV, LOGIN_TIMEOUT, Link, PLAY_HOLD_MAX = W.BANNER, W.DEV, W.LOGIN_TIMEOUT, W.Link, W.PLAY_HOLD_MAX
local log, messages = W.log, W.messages
local link = W.link
local Addr, cfg_col, release_pending, send_login = W.Addr, W.cfg_col, W.release_pending, W.send_login
local steam_available, take_login = W.steam_available, W.take_login
local close_quietly, drive, flush_send_buffer, poll, tx = W.close_quietly, W.drive, W.flush_send_buffer, W.poll, W.tx

-- ---- the async API -------------------------------------------------------------------------------------
-- request(typ, extra, on_reply) -> seq. `extra` is an optional JSON fragment like ',"index":2'. on_reply(line) gets
-- the raw reply line once; on_reply(nil, reason) when no reply can come (see the header).
function F.request(typ, extra, on_reply)
	S.SEQ = S.SEQ + 1
	local seq = S.SEQ
	-- Watching a finished game: nothing the player does ever leaves the machine. The watch link answers from the fetched items (or refuses).
	if S.WATCH then
		F.watch_link.request(typ, extra or "", on_reply)
		return seq
	end
	-- onView: the revision of the view this action is taken on, frozen now so a retry names the same screen. The server refuses an
	-- action from an older game (messages.on_view_field; GameEpoch), and the new game's matchStart is what this client renders next.
	W.PENDING[seq] = { typ = typ, extra = (extra or "") .. messages.on_view_field(S.VIEW), cb = on_reply }
	drive({ type = "request", seq = seq, typ = typ })
	if link().phase == "RECONNECTING" then drive({ type = "nudge" }) end -- the player acted: try now, do not sit out the back-off
	return seq
end

-- Fire-and-forget send: the agreement/rematch messages have NO seq'd success reply -- the response is a
-- PUSH (lobbyState/matchStart), picked up by the check_messages. Dropped while the line is down.
-- `on_error(reply)` (optional) runs if the server answers this seq with an error line (joinLobby: no such lobby); a
-- success has no seq'd reply. Returns the seq, or nil when nothing was sent.
function F.send_fire(typ, extra, on_error)
	if S.WATCH then F.watch_link.note_dropped(typ); return end -- watching: no game message leaves the machine
	local L = link()
	if not S.CONN or not L.online or L.phase == "RECONNECTING" or L.phase == "RUN_LOST" then return end
	S.SEQ = S.SEQ + 1
	local seq = S.SEQ
	if on_error then W.FIRE_ERR[seq] = on_error end
	tx('{"type":"' .. typ .. '","seq":' .. seq .. (extra or "") .. "}")
	drive({ type = "tx" })
	return seq
end

-- One-way send (the diagnostic channel): a line the server never answers. No seq is consumed, nothing waits for a reply, no
-- error callback, and the link machine is not told (a reply timer must never arm for it). Returns true when the line was queued
-- on a live authed connection, false when it was dropped (line down / reconnecting).
function F.send_oneway(typ, extra)
	if S.WATCH then return false end -- watching: the diagnostic channel stays silent (nothing logged here: the log ships through this very call)
	local L = link()
	if not S.CONN or not S.AUTHED or not L.online or L.phase == "RECONNECTING" or L.phase == "RUN_LOST" then return false end
	W.TXBUF = W.TXBUF .. F.messages_frame('{"type":"' .. typ .. '"' .. (extra or "") .. "}")
	flush_send_buffer()
	return true
end

-- A first connect that did not come up (L = the machine as it was when it gave up): reset so nothing stays half-open
-- and say why in words, for F.connect.
local function connect_failure(L, a)
	drive({ type = "reset" })
	S.LINK = Link.new()
	if W.MESSAGES_MISMATCH then return W.MESSAGES_MISMATCH end -- named, so the player is told to update
	if L.phase == "RUN_LOST" then
		if type(L.why) == "string" and L.why:find("signing in again", 1, true) == 1 then return L.why end
		return "login refused (invalid token)"
	end
	local reason = L.why
	local pending = W.TLS_PENDING
	W.TLS_PENDING = false
	if pending and not (type(reason) == "string" and reason:sub(1, 4) == "TLS:") then
		return "TLS: handshake did not complete (is game_port " .. tostring(a.port) .. " a TLS port?)"
	end
	if type(reason) == "string" and reason:sub(1, 4) == "TLS:" then return reason end -- the certificate / handshake verdict
	if type(reason) == "string" and reason ~= "" then return "tcp " .. a.host .. ":" .. a.port .. " failed (" .. reason .. ")" end
	return "tcp " .. a.host .. ":" .. a.port .. " failed"
end

-- ---- F.connect: the login + line connect ---------------------------------------------------------------------
-- F.connect(k) returns at once. The HTTP login goes through SMODS.https.asyncRequest when the bootstrap found it (a
-- thread; its callback is delivered by the SMODS love.update poll), else through the blocking request hook point (specs,
-- the headless http_shim, SLATRO_HTTP_OVERRIDE). Then the machine opens the line and connect_tick watches it. k(true)
-- | k(false, err) runs EXACTLY ONCE, from the action step (F.resolve_later), when the line reaches IDLE, the machine
-- gives up (RUN_LOST: token refused / messages mismatch) or the first attempt fails. Leaving competitive mode drops the
-- job without calling k. A second call while one is in progress is a no-op: returns false, "connecting".
local function resolve(fn)
	if F.resolve_later then F.resolve_later(fn) else fn() end
end

-- k(ok, err, terminal): `terminal` = true when retrying the same connect can never succeed (the server refused the name, or this
-- build's messages version): a caller that retries on its own (lib/resume.lua's boot login) stops on it.
local function cleanup_connect(job, ok, err, terminal)
	if W.CONNECT_JOB ~= job then return end
	W.CONNECT_JOB = nil
	resolve(function() job.k(ok, err, terminal == true) end)
end

local function login_done(job, ok, code, body)
	if W.CONNECT_JOB ~= job or job.phase ~= "login" then return end -- left competitive mode, or already timed out
	local token, why, plain, terminal = take_login(job.username, ok, code, body)
	local a = Addr.resolve(F.cfg())
	if not token and plain then cleanup_connect(job, false, why, terminal); return end -- the server's code, already plain English
	if not token then cleanup_connect(job, false, "login failed: " .. tostring(why) .. " (" .. Addr.login_url(a) .. ")"); return end
	S.TOKEN, S.SEQ = token, 0
	S.LINK = Link.new()
	job.phase, job.f0, job.addr = "link", 0, a
	drive({ type = "open" })
end

local function connect_tick()
	local job = W.CONNECT_JOB
	if not job then return end
	if job.phase == "login" then
		if F.link_clock() - job.t0 > LOGIN_TIMEOUT then
			local a = Addr.resolve(F.cfg())
			release_pending() -- no reply came: the ticket must not stay issued
			cleanup_connect(job, false, "login failed: no response (" .. Addr.login_url(a) .. ")")
		end
		return
	end
	local L = link()
	if L.online and L.phase == "IDLE" then
		F.logln("connected as " .. tostring(S.PLAYER_ID))
		cleanup_connect(job, true)
	elseif job.live then
		-- a line that was already up: never reset the machine here (that would fail a held action whose outcome is
		-- unknown); the caller is told, the machine keeps reconnecting and re-asking the same seq
		if L.phase == "RUN_LOST" then cleanup_connect(job, false, "run lost: " .. tostring(L.why or S.RUN_LOST), W.MESSAGES_MISMATCH ~= nil)
		elseif L.phase == "RECONNECTING" and L.fails > job.f0 then cleanup_connect(job, false, "reconnect failed") end
	elseif L.phase == "RUN_LOST" or (L.phase == "RECONNECTING" and L.fails > job.f0) then
		local why = connect_failure(L, job.addr or Addr.resolve(F.cfg()))
		-- A COLD connect that failed (token refused twice, the re-login got no answer) owns no run: leaving the machine in RUN_LOST would
		-- make every later F.connect refuse "run lost" (the boot login's retries and the CONNECT button alike). Start clean; a messages
		-- mismatch stays terminal (it is the server's verdict on this build, shown once).
		if L.phase == "RUN_LOST" and not W.MESSAGES_MISMATCH then S.RUN_LOST = false end -- (the next F.connect builds a fresh machine itself)
		cleanup_connect(job, false, why, W.MESSAGES_MISMATCH ~= nil)
	end
end

function F.connect(k)
	if W.CONNECT_JOB then return false, "connecting" end
	local job = { k = k, phase = "link", t0 = F.link_clock(), f0 = 0 }
	W.CONNECT_JOB = job
	-- THE one go online gate: every server session (run, resume, queue, lobby) opens through this connect, and nothing goes online without one.
	-- A Steamodded release we have not tested, a missing lovely patch (the gated natives: glass/Lucky rolls, Hook, card facing) or a blocked mod
	-- would let native decide what the server owns: refuse, with the plain reason (F.go_online_refusal lives in the bootstrap, modules never see SMODS).
	-- The same function refuses after a missed round-end gate and over a live BMP lobby / practice run.
	local refusal = F.go_online_refusal and F.go_online_refusal()
	if refusal then F.logln("connect refused: " .. refusal); cleanup_connect(job, false, refusal); return true end
	if S.RUN_LOST then cleanup_connect(job, false, "run lost: " .. tostring(S.RUN_LOST), W.MESSAGES_MISMATCH ~= nil); return true end
	-- Watching a finished game owns the line: no login of any kind (the boot login, CONNECT, a resume) runs until the watch is closed.
	if S.WATCH then cleanup_connect(job, false, "watching a game: leave it first"); return true end
	local L = link()
	-- live = authed and either up or being re-made; an authed corpse with an offline machine is not live (login again)
	if S.CONN and S.AUTHED and (L.online or L.phase == "RECONNECTING" or L.phase == "FIX_SCREEN_ALL") then
		job.live, job.f0, job.addr = true, L.fails, Addr.resolve(F.cfg())
		if L.phase == "RECONNECTING" then drive({ type = "nudge" }) end -- the player acted: try now, do not sit out the back-off
		connect_tick() -- already IDLE: resolved at once (k still runs from the action step); else it waits for the machine
		return true
	end
	if S.CONN then close_quietly(S.CONN); S.CONN = nil end
	S.AUTHED = false
	job.phase = "login"
	-- the login uses the saved name; an empty one is refused here (the NAME field never saves one, this is the net)
	job.username = type(F.cfg().username) == "string" and F.cfg().username:match("^%s*(.-)%s*$") or ""
	if job.username == "" then cleanup_connect(job, false, "set a name first (ACCOUNT > NAME)"); return true end
	W.LOGIN_NAME = job.username
	local c = F.cfg()
	-- A saved GUEST token (old saves carry no kind) is not resumed directly on a cold connect when Steam can give a ticket: it goes to the server
	-- with the ticket and the server decides. A match in progress (S.MATCH) still resumes the saved token.
	local guest_token
	local resumable = type(c.token) == "string" and c.token ~= "" and c.token_name == job.username and messages.avatar_col(c.token_col) == cfg_col() -- a saved token predating the colour carries the default 1
	if resumable and S.MATCH == nil and c.token_kind ~= "steam" and steam_available() then
		-- send the saved guest token WITH the ticket: the server decides (Steam on: the Steam account wins; Steam off or failing: the same guest again)
		resumable, guest_token = false, c.token
	end
	if resumable then
		-- auth with the saved token first (resume across a restart); a refusal re-logs in by name (the machine's relogin)
		S.TOKEN, S.SEQ = c.token, 0
		S.LINK = Link.new()
		job.phase, job.f0, job.addr = "link", 0, Addr.resolve(c)
		log.info("[LINK] trying the saved token for '" .. job.username .. "'")
		drive({ type = "open" })
		return true
	end
	send_login(job.username, function(ok, code, body) login_done(job, ok, code, body) end, true, guest_token)
	return true
end

-- Start a run on the (already-authed) connection: newRun with the pending ruleset/seed + the player's
-- native deck/stake choice. Leaves the SERVER at BLIND_SELECT. Returns view | (nil, err).
-- The newRun fragment: the player's New Run choice + the pending ruleset/seed.
local function newrun_extra(opts)
	-- Forward the player's New Run choice: native deck key b_xxx -> our d_xxx; stake is an integer 1..8.
	-- G.GAME.selected_back_key is the CENTER OBJECT (get_deck_from_name returns the center, not a string --
	-- game.lua:2038/2044), so pull the string key off the center (.key) / the Back's center.
	local extra = ""
	-- opts.deck / opts.stake: the choice read at the New Run press (a request sent BEFORE native's start_run, while G.GAME is still the
	-- old game); they replace the G.GAME read below, which only a request sent after start_run can use.
	local pressed = type(opts.deck) == "string" and opts.deck ~= ""
	if pressed then
		extra = extra .. ',"deck":"' .. opts.deck:gsub("^b_", "d_") .. '"'
		if type(opts.stake) == "number" then extra = extra .. ',"stake":"' .. opts.stake .. '"' end
	end
	if not pressed then pcall(function()
		if G and G.GAME then
			local sbk = G.GAME.selected_back_key
			local key = (type(sbk) == "string" and sbk)
				or (type(sbk) == "table" and sbk.key)
				or (G.GAME.selected_back and G.GAME.selected_back.effect
					and G.GAME.selected_back.effect.center and G.GAME.selected_back.effect.center.key)
			if type(key) == "string" then extra = extra .. ',"deck":"' .. key:gsub("^b_", "d_") .. '"' end
			if type(G.GAME.stake) == "number" then extra = extra .. ',"stake":"' .. G.GAME.stake .. '"' end
		end
	end) end
	if opts.ruleset then extra = extra .. ',"ruleset":"' .. opts.ruleset .. '"' end
	-- Seed only when the PLAYER supplied one (solo practice/steps); ranked/match seeds are server-picked.
	if opts.seed and opts.seed ~= "" then extra = extra .. ',"seed":"' .. opts.seed .. '"' end
	if not opts.ruleset and S.COMPETITIVE then log.warn("newRun names no ruleset in a competitive run: the server default rules apply") end
	F.logln("newRun forwarding: " .. (extra == "" and "(none -> server defaults)" or extra))
	return extra
end

-- start_server_run(opts, k): connect if needed, then a held newRun action; k(view) | k(nil, err) from the action step.
-- Returns false when it did not begin (a connect or an action is already in progress).
function F.start_server_run(opts, k)
	opts = opts or {}
	local function send()
		-- opts.survive_start_run (the New Run press): true, or a function asked HERE, at the moment the record is sent -- a connect that
		-- finishes after Game:start_run has run sends a record that is already on the new stage, and it must not be marked (the mark
		-- would let it outlive the NEXT start_run). The caller owns the busy notice (quiet_busy). The deck / stake / seed are read from opts HERE
		-- too (newrun_extra), so the owner may rewrite them while the record waits for its connect.
		local mark = opts.survive_start_run
		if type(mark) == "function" then mark = mark() end
		local began = F.action("newRun", newrun_extra(opts), function(r, why)
			if not r then k(nil, why or "no newRun reply"); return end
			-- a refusal has no run in it (its view is an empty envelope): the server's own words are the answer, never "no deck"
			if r.accepted == false then
				local ok, words = pcall(F.fail_text, r)
				k(nil, ok and words or r.rejection or "the server refused it", false, "server")
				return
			end
			k(r.view, (not r.view) and "no newRun view" or nil)
		end, { survive_start_run = mark == true or nil, quiet_busy = true, -- the caller owns the busy notice (run.lua apply_open)
			-- a record sent AFTER start_run (not marked) waits its turn on a busy line instead of being refused: opts.guard (run.lua: this run
			-- start is still the pending one) rides F.action's QUEUE. A marked record cannot queue (its stage change would drop it).
			queue = (mark ~= true and type(opts.guard) == "function") or nil, guard = mark ~= true and opts.guard or nil })
		return began ~= false
	end
	if S.CONN and S.AUTHED and not S.RUN_LOST and (link().phase == "IDLE" or link().phase == "IN_FLIGHT") then return send() end
	return F.connect(function(ok, err)
		-- (k is owed: the connect began) A line that is only BUSY (another action is held, the queue full) answers k(nil, why, true): the
		-- third argument is the busy flag, so the caller names it in its own words and never as an unreachable server.
		if not ok then k(nil, err) elseif not send() then k(nil, "the line is busy", true) end
	end)
end

function F.log_steps(steps, tag)
	if not (DEV and type(steps) == "table" and #steps > 0) then return end
	local parts = {}
	for _, s in ipairs(steps) do
		parts[#parts + 1] = tostring(s.source) .. " " .. tostring(s.kind) ..
			(s.amount and s.amount ~= 0 and (" " .. tostring(s.amount)) or "") ..
			(s.cardId and "*" or "") -- '*' = bound to a specific card uid
	end
	log.dev("STEPS", tostring(tag) .. " " .. #steps .. " step(s): " .. table.concat(parts, " | "))
end

-- One reply line -> the result table every action hands its continuation: { type, accepted, rejection, reason, view,
-- hand, steps, message }. Also surfaces joker events. The action runner uses it.
-- The server's own words on an error reply: GameServer.error writes {"type":"error","rejection":"bad message: <m>",
-- "reason":{"key":"badMessage","params":{"message":"<m>"}}}, so the text is the decoded reason's params.message. Only when
-- the line did not decode is a quoted "message" read off it, and it is capped either way (it reaches the status line).
local MESSAGE_MAX = 60
local function error_message(d, resp)
	local m
	if d then
		local r = messages.reason_of(d)
		m = r and r.params and r.params.message
		if type(m) ~= "string" and type(d.message) == "string" then m = d.message end
	else
		m = resp:match('"message":"([^"' .. "\\" .. ']+)"')
	end
	if type(m) ~= "string" or m == "" then return nil end
	return #m > MESSAGE_MAX and (m:sub(1, MESSAGE_MAX - 3) .. "...") or m
end

-- Did the server accept it? Its own word when the line carries one; a line without the field is refused only when it is an error line
-- (lobbyCreated and labExport carry no accepted field and are answers, not refusals). A line that does not decode is not accepted.
local function reply_accepted(d, resp)
	local said = resp:match('"accepted":(%a+)')
	if said then return said == "true" end
	return type(d) == "table" and type(d.type) == "string" and d.type ~= "error"
end

function F.parse_reply(typ, resp)
	local d = F.decode(resp) -- decoded once: the view, the hand and the steps all come from this table
	local v = d and messages.view_of(d)
	F.log_events(v) -- joker triggers from this action (e.g. Hallucination on openPack)
	local steps = d and d.replay
	if type(steps) == "table" and #steps > 0 then
		F.log_steps(steps, typ) -- consumable-use joker reactions ride here (server routing)
	end
	if F.note_tag_steps then -- what each tag the server consumed did (lib/hooks/tags.lua): the step's style and moment, never the tag's key
		F.note_tag_steps(steps)
		F.note_tag_steps(d and d.roundEndReplay)
	end
	return {
		type = d and d.type,
		accepted = reply_accepted(d, resp),
		rejection = resp:match('"rejection":"([^"]+)"'),
		message = error_message(d, resp),
		reason = messages.reason_of(d) or messages.reason_from_line(resp), -- the closed key beside the English text (nil from an old server)
		code = d and type(d.code) == "string" and d.code or nil, -- lobbyCreated: the lobby code to share; an error reply's closed code (IN_MATCH)
		-- C4: an IN_MATCH refusal names the match that still seats this player
		match_code = d and type(d.matchCode) == "string" and d.matchCode or nil,
		match_phase = d and type(d.phase) == "string" and d.phase or nil,
		opponent_away = d and d.opponentAway == true or nil,
		view = v,
		hand = v and v.hand or {},
		replay = steps,
		events = d and type(d.events) == "table" and d.events or nil, -- the reply's WireEvent stream (the event player voices it with steps)
		roundEndReplay = d and type(d.roundEndReplay) == "table" and d.roundEndReplay or nil, -- the held-card stream of the reply that ends a round
	}
end

-- Keep the line alive and bring it back: the machine decides (a heartbeat when it has been quiet, a backed-off
-- reconnect when it died); this feeds it the time.
-- Called every frame, so a frame on which the machine has nothing to do costs a predicate, not a step (CLASS: per-frame
-- polling that does the full work even when nothing changed): Link.step copies the whole state for every event, and Link.tick_due
-- says, from the same conditions, whether a tick at this time would change anything. The banner is told only while there is an
-- indicator to show, and once more when it goes away.
local TICK_EV = { type = "tick" } -- the machine reads an event, never keeps it
-- Something of the player's is using (or about to use) the line: a run, a lobby, a match, a draft. An open line alone is not.
function F.line_in_use()
	return S.COMPETITIVE == true or S.RUN_LIVE == true or S.LOBBY ~= nil or S.MATCH ~= nil or S.DRAFT ~= nil or S.WATCH
end

-- ---- the watch line (lib/watch_link.lua is the only caller) ---------------------------------------------------------------
-- Watching a finished game uses its own connection: it attaches with a one-time ticket instead of signing in, and the only lines it
-- ever writes are the watch messages and the heartbeat. These four functions are the wire half of that; every decision is the link's.
local WATCH_WIRE = {}
F.watch_wire = WATCH_WIRE

-- Start the attach connection. The signed-in line, if one is up, is closed first (the ticket was fetched on it). Returns true, or false + why.
function WATCH_WIRE.open_line()
	if W.CONNECT_JOB then return false, "a sign-in is still running" end
	-- the machine is reset FIRST: every request still in flight (a setName, a lobby action) is failed through its own callback, and only
	-- then are the tables emptied and the machine replaced (the other way round, those callers were never told)
	drive({ type = "reset" })
	if S.CONN then close_quietly(S.CONN); S.CONN = nil end
	if W.CONNECTING then close_quietly(W.CONNECTING.sock); W.CONNECTING = nil end
	S.AUTHED, S.LINK_DEAD, S.SEQ = false, false, 0
	W.INBOX, W.RXBUF, W.TXBUF, W.DELAYQ, W.PENDING, W.FIRE_ERR = {}, "", "", {}, {}, {} -- seq restarts at 0: an old error handler must not catch a watch reply
	S.LINK = Link.new()
	drive({ type = "open" })
	return true
end

-- Close the watch connection and forget everything it carried. The machine goes back to a fresh one; nothing is sent.
function WATCH_WIRE.drop_line()
	drive({ type = "reset" }) -- first: a request still owed an answer is failed through its callback before PENDING is emptied
	if W.CONNECTING then close_quietly(W.CONNECTING.sock); W.CONNECTING = nil end
	if S.CONN then close_quietly(S.CONN); S.CONN = nil end
	S.AUTHED = false
	W.INBOX, W.RXBUF, W.TXBUF, W.DELAYQ, W.PENDING, W.FIRE_ERR = {}, "", "", {}, {}, {}
	S.LINK = Link.new()
end

-- One watch message on the line, with its own seq. Returns the seq, or nil when the line is not up (nothing is queued for later).
function WATCH_WIRE.tx(typ, extra)
	local L = link()
	if not S.CONN or not S.AUTHED or not L.online or L.phase == "RECONNECTING" or L.phase == "RUN_LOST" then return nil end
	S.SEQ = S.SEQ + 1
	local seq = S.SEQ
	tx('{"type":"' .. typ .. '","seq":' .. seq .. (extra or "") .. "}")
	drive({ type = "tx" })
	return seq
end

-- A line the watch link wants routed exactly like a server push (it waits behind a held action and a play, as every push does).
function WATCH_WIRE.inject(line)
	W.INBOX[#W.INBOX + 1] = line
end

-- A new generation or baseline starts: every line injected for the old one and not yet routed goes. While watching, the inbox holds
-- nothing but injected lines (every other push is dropped on arrival, wire.lua on_line), so it is emptied whole.
function WATCH_WIRE.forget_injected()
	W.INBOX = {}
end
function F.link_tick()
	if not (S.CONN or W.CONNECTING) then return end
	local t = F.link_clock()
	if #W.EVQ > 0 or Link.tick_due(link(), t) then drive(TICK_EV) end
	-- RECONNECTING / LEAVE, decided by the machine's state only; a held action shows no cue of its own for it (lib/action.lua cue_text).
	if BANNER then
		local ind = Link.indicator(link(), F.link_clock(), F.line_in_use())
		if ind ~= nil or W.BANNER_UP then
			W.BANNER_UP = ind ~= nil
			BANNER.update(ind)
		end
	end
end

-- Per-frame check_messages: read what arrived, let the machine see the time, and render queued pushes from a quiet line
-- (INBOX also holds the pushes that arrived while a request was in flight).
-- The post-check_messages hook point: other modules register a function here (F.on_check_messages(fn)) to run after every check_messages body, from the
-- same connected-and-checking messages gate. Each runs under pcall; registering the same function twice is a no-op.
local CHECK_MESSAGES_HOOKS = {}
local HOOK_ERRORS = {} -- hook -> its last logged error
function F.on_check_messages(fn)
	for _, h in ipairs(CHECK_MESSAGES_HOOKS) do if h == fn then return end end
	CHECK_MESSAGES_HOOKS[#CHECK_MESSAGES_HOOKS + 1] = fn
end

local check_messages_body
function F.check_messages_pushes()
	if not ((S.CONN and S.AUTHED) or W.CONNECTING) then return end
	check_messages_body()
	for _, h in ipairs(CHECK_MESSAGES_HOOKS) do
		local ok, err = pcall(h)
		if not ok and HOOK_ERRORS[h] ~= tostring(err) then -- once per hook and error: a hook that fails every frame must not flood the log
			HOOK_ERRORS[h] = tostring(err)
			log.info("[HOOK] a check_messages hook FAILED: " .. tostring(err))
		end
	end
end

-- An accepted play's reply sits in S.PENDING_PLAY from the action step until native's evaluate_play consumes it (the
-- scoring animation runs in between). A push routed in that window -- the PvP resolution's `update` (SHOP) right behind a
-- last-hand reply -- would be applied BEFORE evaluate_play re-asserts the older reply view over it. Pushes wait for the
-- consume; bounded, so a play that never reaches evaluate_play cannot starve the line.
-- Only view-carrying lines wait (`update`, and the `pvpResult` that precedes it); the rest route at once, since pvpClock
-- stamps `at` when it is routed. The hold is keyed to the pending table's identity, bounded at PLAY_HOLD_MAX, and released
-- when the link is down (no evaluate_play can follow a dropped connection).
local function play_awaiting_eval()
	local pending = S.PENDING_PLAY
	if pending == nil or not S.CONN then W.PLAY_HOLD_SINCE, W.PLAY_HOLD_FOR = nil, nil; return false end
	if pending ~= W.PLAY_HOLD_FOR then W.PLAY_HOLD_FOR, W.PLAY_HOLD_SINCE = pending, F.link_clock() end
	return F.link_clock() - W.PLAY_HOLD_SINCE < PLAY_HOLD_MAX
end

-- While an action is held (its reply is in, its native step has not run) the clock pushes still route at once: pvpClock and
-- anteClock write only the match module's own clock state (stamped `at` on routing, which is what keeps the countdown honest),
-- never the view, the hand or S.MATCH. Everything else keeps waiting for the release. opponentUpdate in particular stays held:
-- it writes the target seat's lives on the match's roster, which the held reply (transport.lua's lifeLost/yourLives adoption) also writes, so routing it
-- first would let the older reply overwrite a newer opponent value.
local function routes_while_held(l)
	return l:match('"type":"pvpClock"') ~= nil or l:match('"type":"anteClock"') ~= nil
end

local function waits_for_play(l)
	-- matchResult too (M2): the result screen waits for the play's steps to drain, like the update it follows
	-- bufferPlayed too: a second fired hand starts a play of its own and must not begin on top of one still waiting for evaluate_play
	return l:match('"type":"update"') ~= nil or l:match('"type":"pvpResult"') ~= nil or l:match('"type":"matchResult"') ~= nil
		or l:match('"type":"bufferPlayed"') ~= nil or l:match('"type":"bufferState"') ~= nil -- the state line keeps its order behind a bufferPlayed
end

-- The held-card stream (roundEndReplay) of an `update` push still waiting in the inbox behind a held action, or nil. Read-only: the line stays
-- queued (its release routes it like any push). Used when a refused reply answers the blind's end before that push is released
-- (lib/render/view_writes.lua left_blind), so the round end gets the stream the push carries, exactly once. Second value: the push's own events.
function F.held_round_end_stream()
	for i = #W.INBOX, 1, -1 do
		local l = W.INBOX[i]
		if l:find('"roundEndReplay"', 1, true) and l:match('"type":"update"') then
			local d = F.decode(l)
			local s = d and d.roundEndReplay
			if type(s) == "table" and #s > 0 then return s, d.events end
		end
	end
	return nil
end

function check_messages_body()
	pcall(poll)
	pcall(F.link_tick)
	-- A push never lands between a held action's reply and its native step (lib/action.lua): they wait for the release.
	local held = (F.action_held ~= nil and F.action_held()) or (F.action_notify_done ~= nil and F.action_notify_done())
	play_awaiting_eval() -- every check_messages keeps the hold's stamp (starts the bound, or clears it when nothing is pending)
	if #W.INBOX > 0 and Link.pushes_ready(link()) then
		local batch = W.INBOX
		W.INBOX = {}
		for _, l in ipairs(batch) do
			-- The play hold is read per LINE, not per batch: a line routed earlier in this batch can itself start a play (the holder's
			-- `bufferPlayed` raises S.PENDING_PLAY synchronously), and the cleanup's lines behind it in the same batch must wait for that
			-- play to be handed to native's evaluate_play, exactly as if it had been pressed.
			--   CLASS: a hold computed once per batch (a decision about shared state read before the lines that change it).
			local play_hold = play_awaiting_eval()
			if (held and not routes_while_held(l)) or (play_hold and waits_for_play(l)) then
				W.INBOX[#W.INBOX + 1] = l
				goto continue
			end
			-- Every push reaches its router in arrival order; the ORDER OF VIEWS is not decided here: an `update` older than the view
			-- held is refused by lib/view_store.lua (F.view_stale, the server's revision), which logs the refusal once.
			-- log hook point only (latency L0 stall meter): when a push reaches its router, on the link clock and the process clock
			log.info(string.format("[PUSH] routed seq=%s type=%s t=%.4f wall=%.4f", tostring(l:match('"seq":(%d+)') or 0),
				tostring(l:match('"type":"([^"]+)"') or "?"), F.link_clock(), os.clock()))
			pcall(F.route_push, l)
			::continue::
		end
	end
end

W.connect_tick = connect_tick
end
