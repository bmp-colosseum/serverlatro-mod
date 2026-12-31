-- Crash recovery: keeps a small marker in the mod config while a match or solo run is live.
-- If the game starts again with the marker still there, it reconnects you automatically.
--
-- Technical notes:
-- Crash reconnect, the mod side of "get me back into my match or solo run with no clicks". Keeps a boot marker in the mod config while a
-- run is live and starts an auto-connect at the next boot if the marker is still there.
--
--   * THE BOOT MARKER. While a match or a solo run is live the mod keeps `resume = { what, name }` in its config: `what` is the match code
--     (or "match" when none is known) or "solo", `name` the account it belongs to. It is written when a match is taken in, a matchResume
--     arrives, or a solo run opens or resumes, and cleared on a clean leave (ctx.on_leave), a matchResult, a matchCancelled, an explicit
--     new solo run and a definitive NO_RUN. A crash never clears it: that is the point.
--   * THE BOOT. Once the main menu is up, a marker starts an auto-connect with no clicks (F.connect logs in by name). No marker: see THE
--     LOGIN below. authed.resumable then decides: "match" -> the server's re-attach pushes (matchResume, matchStart ...) drive
--     take_update_match / the relink exactly as a live matchStart does; "solo" -> F.resume_solo (the resumeRun action, NEVER newRun);
--     "none" -> the marker is cleared and a short English toast says so. A "Reconnecting..." plate shows meanwhile; a failed connect is
--     retried a bounded number of times (MAX_ATTEMPTS) and then given up with a clear message (the marker is kept: the server may be
--     back).
--   * THE LOGIN (autoconnect). No marker, but the config holds the name a login already succeeded with (conf.login_name) and auto_connect
--     is not false: the same connect runs with no clicks, and it ONLY logs in (a refused or missing token is re-logged in by name by the
--     transport). No plate, no toast, nothing resumed, started or joined (a solo run the server holds stays behind the RESUME RUN
--     button). A failure retries silently on the link's back-off (3/6/12/24 s, then every 30 s) for as long as the player sits at the main
--     menu with no line open; the menu reads "not connected" meanwhile. A TERMINAL failure (the server refused the name or the request, or
--     this build's messages version) stops the loop at once: no later attempt can differ. It waits (at most UPDATE_WAIT_S) for the
--     self-updater's check first, since the updater only restarts into a new build while no line is open. Coming back to the main menu
--     with no line open and nothing live logs in again. No saved login: nothing is ever connected (a first run stays manual).
--   * F.resume_solo(k): the resumeRun action for the RESUME RUN button and the boot. k(true) | k(false, english, definitive).
--
-- What the player sees comes from the server (authed.resumable, the replies); G is touched only to ask "is the main menu up" (when to
-- begin) and by the adoption it hands to lib/hooks/match.lua. Module-private state resets through ctx.on_leave.
-- Shape: `return function(S, F, ctx) ... return M end`.
--

return function(S, F, ctx) --@wrap
local log = ctx.log --@wrap
local M = {} --@wrap

M.MAX_ATTEMPTS = 20                      -- with the delays below: longer than the seat is held, so the screen never gives up while the seat is there
M.RETRY_DELAY_S = { [2] = 4 }            -- link-clock seconds to wait BEFORE attempt n
M.RETRY_EVERY_S = 10                     -- ... and before every later one
M.SEAT_KEPT_S = 600                      -- after a game ends the lobby seat is still held: how long a restart still goes straight back to it
M.MATCH_WAIT_S = 20                      -- after authed "match": how long the re-attach pushes get before the plate gives up
M.UPDATE_WAIT_S = 10                     -- the login-only connect waits this long at most for the self-updater's check

-- ---- pure decisions (specs call these directly) ------------------------------------------------------------------------

-- The valid marker in a config table, or nil. A marker with `till` (the game ended, the lobby seat did not) runs out at that wall time.
function M.marker_of(conf, now)
	local m = type(conf) == "table" and conf.resume or nil
	if type(m) ~= "table" or type(m.name) ~= "string" or m.name == "" or type(m.what) ~= "string" or m.what == "" then return nil end
	if type(m.till) == "number" and type(now) == "number" and now > m.till then return nil end
	return m
end

-- The name a login already succeeded with: the saved name, when the saved token was issued for it. nil + why otherwise.
function M.saved_login(conf)
	if type(conf) ~= "table" then return nil, "no config" end
	if conf.auto_connect == false then return nil, "auto_connect is off" end
	local name = type(conf.username) == "string" and conf.username:match("^%s*(.-)%s*$") or ""
	if name == "" then return nil, "no saved name" end
	-- The gate is the durable fact "a login succeeded as this name" (conf.login_name, written by the transport's save_token and never
	-- cleared). NOT the token itself: the server keeps none across a restart/roll and the transport drops a refused token before its
	-- re-login finishes, so a token gate would stop auto-connecting for good after one bad roll. A token saved by an older build
	-- (token_name) is the same fact. A typed name that never logged in touches no socket: the player's CONNECT is the first login.
	if conf.login_name ~= name and not (type(conf.token) == "string" and conf.token ~= "" and conf.token_name == name) then
		return nil, "no login has succeeded as this name"
	end
	return name
end

-- The boot decision: { kind = "resume", name, marker } for a marker (the stronger case), else { kind = "login", name } for a
-- saved login, else nil + why (nothing connects).
function M.boot_decision(conf, now)
	local m = M.marker_of(conf, now)
	if m then return { kind = "resume", name = m.name, marker = m } end
	local name, why = M.saved_login(conf)
	if not name then return nil, "no marker, " .. tostring(why) end
	return { kind = "login", name = name }
end

-- Back at the main menu after the boot: log in again only when no line is open and nothing is live. Never a resume (a marker
-- kept by a give-up is not retried here: the boot owns it).
function M.menu_decision(conf, line_open, in_use, now)
	if line_open or in_use then return nil, "a session is open" end
	if M.marker_of(conf, now) then return nil, "a marker is kept" end
	local name, why = M.saved_login(conf)
	if not name then return nil, why end
	return { kind = "login", name = name }
end

-- May the login-only connect begin? Not while the self-updater is still checking / downloading, until UPDATE_WAIT_S has passed.
function M.login_may_begin(updating, waited_s)
	return not updating or waited_s >= M.UPDATE_WAIT_S
end

-- What the menu's status line reads for the login-only connect (the words the manual CONNECT uses).
function M.login_status(state, player_id)
	if state == "connecting" then return "connecting..." end
	if state == "connected" then return "connected as " .. tostring(player_id) end
	return "not connected"
end

-- authed.resumable -> which branch the boot takes.
function M.branch(resumable)
	if resumable == "match" or resumable == "solo" then return resumable end
	return "none"
end

function M.none_text(marker)
	if marker and marker.what ~= "solo" then return "You were away too long, or the match has ended. Your seat is gone." end
	return "Nothing to resume."
end

-- Seconds to wait before attempt n (1 = at once); nil once the attempts are used up.
function M.attempt_delay(n)
	if n < 1 or n > M.MAX_ATTEMPTS then return nil end
	if n == 1 then return 0 end
	return M.RETRY_DELAY_S[n] or M.RETRY_EVERY_S
end

function M.reconnect_text(attempt)
	if attempt and attempt > 1 then return "Reconnecting... (attempt " .. attempt .. ")" end
	return "Reconnecting..."
end

M.GIVE_UP = "Could not reach the server to rejoin. Your game is kept - open COMPETITIVE to try again."
M.MATCH_LATE = "The server did not hand the match back. Open COMPETITIVE to try again."

-- Is this reply the server's "no solo run to resume" (NO_RUN)? The code, the closed reason key, or the old words.
function M.is_no_run(r)
	if type(r) ~= "table" then return false end
	if r.code == "NO_RUN" then return true end
	local k = type(r.reason) == "table" and r.reason.key or nil
	if k == "noRun" or k == "noActiveRun" or k == "NO_RUN" then return true end
	local m = tostring(r.message or r.rejection or ""):lower()
	return m:find("no active run", 1, true) ~= nil or m:find("no run to resume", 1, true) ~= nil
end

-- ---- the marker -------------------------------------------------------------------------------------------------------
local function conf()
	local ok, c = pcall(F.cfg)
	return ok and type(c) == "table" and c or nil
end

local now_s = function() return os.time() end -- wall time: a marker outlives the game's own clock

local function save(c) if F.save_cfg then pcall(F.save_cfg) end return c end

-- WATCHING a finished game never touches the claim on a live game: no marker is written, kept alive or cleared, and no boot or menu login
-- runs (the watch owns the line; its tickets are not accounts). Closing the watch signs the player back in through the normal connect.
local function watching() return S.WATCH end

function F.resume_mark(what)
	if watching() then return end
	local c = conf()
	if not c or type(what) ~= "string" or what == "" then return end
	local name = c.username
	if type(name) ~= "string" or name == "" then return end
	local m = M.marker_of(c)
	if m and m.what == what and m.name == name and m.till == nil then return end
	c.resume = { what = what, name = name }
	save(c)
	log.info("[RESUME] marker set: " .. what .. " as " .. name)
end

-- The game ended but the lobby seat is still held (a rematch waits there): the marker stays, for as long as a restart is worth following.
--   CLASS: the mod's own note was wiped at each game's end while the server still held the seat, so a restart between games came back
--   to a silent menu. What is held is the server's answer at login; the note only says whether to show the screen before that answer.
local function seat_kept()
	if watching() then return end
	local c = conf()
	local m = c and M.marker_of(c)
	if not m then return end
	if m.what == "solo" then F.resume_clear(); return end
	c.resume = { what = m.what, name = m.name, till = now_s() + M.SEAT_KEPT_S }
	save(c)
end

function F.resume_clear()
	if watching() then return end
	local c = conf()
	if not c or c.resume == nil then return end
	c.resume = nil
	save(c)
	log.info("[RESUME] marker cleared")
end

-- ---- the boot machine -------------------------------------------------------------------------------------------------
local phase = nil     -- nil (not begun) | "off" | "retry" | "connecting" | "solo" | "await_match" | "done"
local attempt, retry_at, deadline, marker, last_code = 0, 0, 0, nil, nil
local login_only = false -- the animation steps in progress is the login-only connect: no plate, no toast, nothing resumed
local was_ready = false  -- the main menu was up on the last tick (the edge back to it logs in again)
local wait_from = nil    -- link-clock time the login-only connect began waiting for the self-updater
local ready = function() -- the main menu is up (a render read: WHEN to begin, never WHAT to do)
	local G = rawget(_G, "G")
	return G ~= nil and G.STAGES ~= nil and G.STAGE == G.STAGES.MAIN_MENU and G.FUNCS ~= nil and G.FUNCS.start_run ~= nil
end


local function show_line(text) if F.feed_notice then pcall(F.feed_notice, text) end end -- the on-screen log line (lib/ui/logfeed.lua)
local CANCEL = { label = "CANCEL", func = "slatro_reconnect_close" }
local CLOSE = { label = "OK", func = "slatro_reconnect_close" }
local function plate(text)
	if login_only then return end -- a plain login is silent: the menu's own status line says it
	if S.UI_MOD and S.UI_MOD.show_reconnect then pcall(S.UI_MOD.show_reconnect, text, "Your game is kept. Hold on.", CANCEL) end
end
local function status(state)
	if S.UI_MOD and S.UI_MOD.link_status then pcall(S.UI_MOD.link_status, M.login_status(state, S.PLAYER_ID)) end
end
local function in_use() return F.line_in_use() end -- the one definition is the transport's
local function unplate()
	if S.UI_MOD and S.UI_MOD.hide_reconnect then pcall(S.UI_MOD.hide_reconnect) end
end
-- The end of a claim: with nothing to say the screen goes; with words it stays up and says them until the player presses OK.
local function finish(text)
	phase = "done"
	if text and S.UI_MOD and S.UI_MOD.show_reconnect then pcall(S.UI_MOD.show_reconnect, text, nil, CLOSE) else unplate() end
end

-- CANCEL while it is trying (the marker stays: PLAY and a restart still find the game), OK on the last word.
function F.reconnect_close()
	if phase ~= "done" then log.info("[RESUME] the player closed the reconnect screen"); phase = "done" end
	unplate()
end

local begin_attempt

local function after_failure(why, terminal)
	if login_only and terminal == true then
		log.info("[RESUME] login: refused for good (" .. tostring(why) .. "); the menu's CONNECT is the way in")
		finish(nil)
		status("failed")
		return
	end
	if login_only then
		-- the login-only connect never gives up while the player is at the menu (the server may be rolling or the network down): it
		-- retries on the link's own back-off (3/6/12/24 s, then 30 s), silently; tick() stops it when the player moves on or a line opens
		local d = ctx.Link.backoff(attempt - 1)
		phase, retry_at = "retry", F.link_clock() + d
		if attempt <= M.MAX_ATTEMPTS then log.info("[RESUME] login attempt " .. attempt .. " failed (" .. tostring(why) .. "); next in " .. d .. " s")
		else log.debug("[RESUME] login attempt " .. attempt .. " failed (" .. tostring(why) .. "); next in " .. d .. " s") end
		status("failed")
		return
	end
	local nxt = attempt + 1
	local d = M.attempt_delay(nxt)
	if d then
		phase, retry_at = "retry", F.link_clock() + d
		plate(M.reconnect_text(nxt))
		log.info("[RESUME] attempt " .. attempt .. " failed (" .. tostring(why) .. "); next in " .. d .. " s")
	else
		log.warn("[RESUME] giving up after " .. attempt .. " attempts (" .. tostring(why) .. ")")
		finish(M.GIVE_UP)
	end
end

local function on_connected(ok, err, terminal)
	if phase ~= "connecting" then if ok then status("connected") end return end -- closed by the player: the line still came up
	if not ok then after_failure(err, terminal); return end
	-- a plain login that finds a match held for this player goes back to it, note or no note; a solo run stays behind its own button
	if login_only and M.branch(S.RESUMABLE) == "match" then login_only = false; status("connected") end
	if login_only then
		log.info("[RESUME] login: connected as " .. tostring(S.PLAYER_ID) .. " (the server holds: " .. M.branch(S.RESUMABLE) .. ")")
		finish(nil)
		status("connected")
		return
	end
	local br = M.branch(S.RESUMABLE)
	log.info("[RESUME] connected, the server holds: " .. br)
	if br == "none" then
		local text = M.none_text(marker)
		F.resume_clear()
		-- nothing to resume is the login-only outcome: stay signed in at the menu. The old leave_competitive here closed the line it
		-- had just opened, and the login loop only restarts on a return to the menu, so the player had to press CONNECT.
		status("connected")
		finish(text)
	elseif br == "solo" then
		phase = "solo"
		local began = F.resume_solo(function(done, msg, definitive)
			if phase ~= "solo" then return end
			if done then finish(nil)
			elseif definitive then finish(msg)
			else after_failure(msg) end
		end)
		if began == false then after_failure("waiting for the server") end
	else
		phase, deadline = "await_match", F.link_clock() + M.MATCH_WAIT_S
		plate("Rejoining your match...")
	end
end

begin_attempt = function()
	attempt = attempt + 1
	phase = "connecting"
	plate(M.reconnect_text(attempt))
	if not login_only then show_line(M.reconnect_text(attempt)) end -- the ONE message line per attempt; the plate is the live state
	if login_only then status("connecting") end
	local began, why = F.connect(on_connected)
	if began == false then on_connected(false, why or "busy") end
end

-- Frame hook (from Game.update after the bootstrap's frame 200).
function M.tick(done)
	if not done then return end
	if watching() then return end
	local at_menu = ready()
	local back = at_menu and not was_ready
	was_ready = at_menu
	if phase == "off" or phase == "done" then
		if not back then return end
		local decision = M.menu_decision(conf(), S.CONN ~= nil, in_use(), now_s()) -- back at the main menu: log in again, never a resume
		if not decision then return end
		login_only, marker, wait_from = true, nil, nil
		phase, attempt, retry_at = "retry", 0, F.link_clock()
	end
	local t = F.link_clock()
	if phase == nil then
		if not at_menu then return end
		local decision, why = M.boot_decision(conf(), now_s())
		if not decision then phase = "off"; log.debug("[RESUME] boot: nothing to connect for (" .. tostring(why) .. ")"); return end
		login_only, marker, wait_from = decision.kind == "login", decision.marker, nil
		if marker then conf().username = marker.name end -- the account the marker and its saved key belong to
		phase, attempt, retry_at = "retry", 0, t
	end
	if phase == "retry" and login_only then
		if in_use() or not at_menu then phase = "done"; return end -- the player moved on: their own press connects, or a vanilla run began
		if S.CONN and S.AUTHED then phase = "done"; status("connected"); return end -- the CONNECT button got in first: nothing left to do
		if attempt == 0 then
			wait_from = wait_from or t
			if not M.login_may_begin(F.update_pending ~= nil and F.update_pending() == true, t - wait_from) then return end
		end
	end
	if phase == "retry" and t >= retry_at then
		begin_attempt()
	elseif phase == "await_match" and t >= deadline then
		log.warn("[RESUME] the re-attach pushes did not take in the match in " .. M.MATCH_WAIT_S .. " s")
		finish(M.MATCH_LATE)
	end
end

-- The re-attach events match.lua reports: "resume" (matchResume, d), "taken in" (a matchStart took the native run),
-- "result" (matchResult), "cancelled" (matchCancelled).
function F.resume_note(ev, d)
	if watching() then return end -- a recorded match's events are not the player's own match
	if ev == "resume" then
		if type(d) == "table" and type(d.code) == "string" and d.code ~= "" then last_code = d.code end
		F.resume_mark(last_code or "match")
		local p = type(d) == "table" and d.phase or nil
		if (phase == "await_match" or phase == "connecting") and p ~= "PLAYING" and p ~= "FINISHED" then show_line("Rejoined your match"); finish(nil) end -- the lobby / draft pushes render it
	elseif ev == "update_taken" then
		F.resume_mark(last_code or "match")
		if phase == "await_match" or phase == "connecting" then show_line("Rejoined your match"); finish(nil) end
	elseif ev == "result" or ev == "cancelled" then
		if ev == "result" then seat_kept() else F.resume_clear() end -- a cancelled match holds no seat
		if phase == "await_match" or phase == "connecting" then finish(nil) end
	end
end

-- ---- the solo resume action -------------------------------------------------------------------------------------------
-- k(true) once the run is taken in (the native run starts from the server's snapshot, no newRun); k(false, english, true) when
-- the server holds nothing (NO_RUN: marker cleared, S.RESUMABLE back to "none"); k(false, english, false) on any other
-- failure. Returns false when it did not begin (k is then not owed).
function F.resume_solo(k)
	if not (S.CONN and S.AUTHED) then return false end
	local began = F.action("resumeRun", "", function(r, why)
		if r and r.view and r.type ~= "error" then
			F.resume_mark("solo")
			local ok, err = pcall(F.take_update_solo, r.view)
			if not ok then log.warn("[RESUME] taking in the solo run threw: " .. tostring(err)) end
			k(true)
		elseif M.is_no_run(r) then
			S.RESUMABLE = "none"
			F.resume_clear()
			k(false, (r and r.message and r.message ~= "") and r.message or "Nothing to resume.", true)
		else
			k(false, (r and (r.message or F.fail_text(r))) or (why and tostring(why)) or F.fail_text(nil), false)
		end
	end, { notify = true, label = "resumeRun" })
	return began ~= false
end

ctx.on_leave(function() --@wrap
	F.resume_clear() -- a clean leave ends the claim on a live game
	unplate()
	phase, attempt, retry_at, deadline, marker, last_code = "done", 0, 0, 0, nil, nil
	login_only, wait_from = false, nil
end) --@wrap

M.test_exports = { --@wrap
	resume_probe = {
		phase = function() return phase end,
		attempt = function() return attempt end,
		set_ready = function(fn) ready = fn end,
		set_now = function(fn) now_s = fn end,
	},
} --@wrap

return M --@wrap
end --@wrap
