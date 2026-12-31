-- The on-screen message list: problems in red and connection or match notices in white, with a key to open the last lines and copy them.
--
-- Technical notes:
-- Technical notes:
-- The message list the player sees: problems (red) and connection or match events (white notices).
-- Every problem goes into one bounded list and is drawn at the bottom-left like BMP's chat. A key opens the last ~100 lines with a Copy button.
--
--   BMP reference (PROVEN, bmp-1.0.6-BalatroMultiplayerAPI): api/chat.lua:75-81 MPAPI.chat.addMessage -> lib/debugplus/console.lua
--     * Lines stack at the bottom-left with the newest at the bottom: padding 10 px, bottom = height - 20, each line a 0.5-alpha black
--       bar the full width (console.lua:131-181), text at x = 20, in the default love font (nothing sets another).
--     * A line is fully visible for 5 s, then fades over 1 s (console.lua:16-17). At most 500 are kept (:192).
--     * lib/ui.lua:30-35 draws it after Game:draw (so above everything), and it never takes input.
--   Ours uses the same layout and timing. A line is { time, level, text, count }. A problem is drawn in G.C.RED and a notice in G.C.WHITE.
--   * The pure part: M.new_ring / M.push (bound the list and merge repeats) / M.visible (the fade rule) / M.plain / M.refusal_text /
--     M.KINDS (the one rule for what is shown) / M.link_notice / M.history_rows / M.copy_text. Plain data in, plain data out, so the
--     specs call them with literals.
--   * The thin part that touches the game: the love.draw wrap (M.install, one add-on), the key check (M.tick), and the history overlay
--     (G.FUNCS.slatro_feed_*).
--   * The one entry point is F.problem_feed(kind, text). Only the kinds in M.KINDS reach the screen (an error is shown only when it
--     changes what the player can do); every other line goes to the log file only. F.feed_refusal(typ, text) formats a refusal.
--     Lines come from three places: serverlatro.lua's logger (a warn or error line is shown only when the caller names a kind),
--     lib/action.lua's one place that reads a refusal reply, and M.tick for the reconnect. A caught Lua error is never shown.
-- Shape: `return function(S, F, ctx) ... return M end`.
--

return function(S, F, ctx) --@wrap
local M = {} --@wrap

M.SHOW_S = 5 -- console.lua:16 showTime
M.FADE_S = 1 -- console.lua:17 fadeTime
M.PAD = 10 -- console.lua:132 padding
M.CAP = 100 -- the ring (the history overlay's "last ~100 lines")
M.DEDUPE_S = 4 -- an identical line within this many seconds is "(xN)", not a new line
M.DEDUPE_BACK = 5 -- ...when it is one of the newest this many lines
M.TEXT_MAX = 160
M.PAGE_ROWS = 13 -- rows of the history overlay
M.ROW_CHARS = 78 -- characters per overlay row before the text wraps
M.KEY = "f8" -- opens / closes the history (BMP's chat key t types into text fields; a function key never does)
M.SETTING = "show_problems"

-- ---- pure core -----------------------------------------------------------------------------------------------------

function M.new_ring(cap) return { cap = cap or M.CAP, lines = {} } end

-- THE rule (show the player no error unless it affects the game): a line reaches the screen only
-- when its kind is in this table; its value is the colour level. Everything else (internal divergence that self-heals, slow replies,
-- retries that succeed, caught Lua errors, compat warnings, debug asserts) has no kind here and goes to the log files only. A new
-- player-facing kind is one row here, never a per-call-site decision.
M.KINDS = {
	disconnected = "problem", -- the link to the server dropped (play pauses until it is back)
	refused = "problem",      -- the server rejected an action: the player's click did nothing
	match_ended = "problem",  -- the run / match ended by error or forfeit and cannot be resumed
	blocked = "problem",      -- a version / mod mismatch that blocks play
	game_fault = "problem",   -- a step the game depends on threw (a stuck gate, a lost reorder) or the shown score stayed wrong
	notice = "notice",        -- a connection / match event in the player's words (reconnected, opponent away / back, cancelled, server notice)
}

-- The colour level of a player-facing kind, nil for a log-only one.
function M.level_of(kind) return M.KINDS[kind] end

-- One readable line from a log line or an error message: the first line only (a traceback stays in the log), the internal "[TAG] "
-- prefixes and the file:line positions dropped, ASCII only (the game font has no other glyphs), whitespace collapsed, bounded.
function M.plain(text, max)
	local s = tostring(text == nil and "" or text)
	s = s:match("^[^\r\n]*") or ""
	s = s:gsub("%s", " "):gsub("[^\32-\126]", "?")
	s = s:gsub("%[%u+ [^%]]*%]:%d+:%s*", "") -- a Lua chunk-name position such as [LOADER name "file.lua"]:42:
	s = s:gsub("[%w_%-%./\\:]*%.lua:%d+:%s*", "")
	while true do
		local rest = s:gsub("^%s*%[[%w_ %-]+%]%s*", "", 1)
		if rest == s then break end
		s = rest
	end
	s = s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
	max = max or M.TEXT_MAX
	if #s > max then s = s:sub(1, max - 3) .. "..." end
	return s
end

-- Add a line of `kind` at `now`. A kind that is not player-facing (M.KINDS) adds nothing. An identical (level, text) among the newest
-- DEDUPE_BACK lines seen within DEDUPE_S bumps that line's count and time instead of adding one. The ring never holds more than its cap
-- (the oldest goes). Returns the line, or nil for empty text or a log-only kind.
function M.push(ring, kind, text, now)
	local level = M.level_of(kind)
	if not level then return nil end
	local t = M.plain(text)
	if t == "" then return nil end
	local lines = ring.lines
	for i = #lines, math.max(1, #lines - M.DEDUPE_BACK + 1), -1 do
		local l = lines[i]
		if l.text == t and l.level == level and now - l.time <= M.DEDUPE_S then
			l.count = l.count + 1
			l.time = now
			return l
		end
	end
	local line = { time = now, level = level, text = t, count = 1 }
	lines[#lines + 1] = line
	while #lines > ring.cap do table.remove(lines, 1) end
	return line
end

function M.label(line)
	if line.count > 1 then return line.text .. " (x" .. line.count .. ")" end
	return line.text
end

-- The lines on screen at `now`, newest first, each with its alpha: fully visible for `show` seconds, then fading to 0 over `fade`
-- (console.lua:161-174). A line older than show + fade is not returned.
function M.visible(ring, now, show, fade)
	show, fade = show or M.SHOW_S, fade or M.FADE_S
	local out = {}
	for i = #ring.lines, 1, -1 do
		local l = ring.lines[i]
		local age = now - l.time
		if age <= show + fade then
			out[#out + 1] = { line = l, alpha = age <= show and 1 or (fade - (age - show)) / fade }
		end
	end
	return out
end

-- "The server refused buy shop item: not enough money": the action name in words, the server's own reason.
function M.refusal_text(typ, text)
	local words = tostring(typ or ""):gsub("(%l)(%u)", "%1 %2"):gsub("_", " "):lower()
	if words == "" then words = "that" end
	local why = M.plain(text, 120)
	if why == "" then return "The server refused " .. words end
	return "The server refused " .. words .. ": " .. why
end

-- The reconnect notice from the link machine's own state: `st` = { lost = bool } (module-private memory), `link` = S.LINK. A lost
-- line is a warn the logger already sent; the way back is the one thing no log line says in words.
function M.link_notice(st, link)
	if type(link) ~= "table" then return nil end
	if link.phase == "RECONNECTING" and link.resume then
		st.lost = true
		return nil
	end
	if link.phase == "RUN_LOST" then st.lost = false; return nil end
	if st.lost and link.phase == "IDLE" and link.online then
		st.lost = false
		return "Reconnected to the server"
	end
	return nil
end

-- "Connected as <name>" at the edge where the line becomes authenticated. `st` = { name = last authed id } (module-private memory);
-- `after_link` = a link notice was just issued this frame (a reconnect says "Reconnected", not "Connected as"). A server-state edge,
-- never native state.
function M.connect_notice(st, authed, player_id, after_link)
	if not authed or type(player_id) ~= "string" or player_id == "" then st.name = nil; return nil end
	if st.name == player_id then return nil end
	st.name = player_id
	if after_link then return nil end
	return "Connected as " .. player_id
end

function M.mmss(t)
	t = math.max(0, math.floor(tonumber(t) or 0))
	return string.format("%d:%02d", math.floor(t / 60), t % 60)
end

-- Greedy word wrap to `width` characters (a word longer than the width is cut).
function M.wrap(text, width)
	local out, cur = {}, ""
	for word in tostring(text):gmatch("%S+") do
		while #word > width do
			if cur ~= "" then out[#out + 1] = cur; cur = "" end
			out[#out + 1] = word:sub(1, width)
			word = word:sub(width + 1)
		end
		if cur == "" then cur = word
		elseif #cur + 1 + #word <= width then cur = cur .. " " .. word
		else out[#out + 1] = cur; cur = word end
	end
	if cur ~= "" then out[#out + 1] = cur end
	if #out == 0 then out[1] = "" end
	return out
end

-- The history overlay's rows (oldest to newest), `rows` of them, ending `offset` rows before the newest. Returns rows, the clamped
-- offset and the total row count. A row is { level, text }; a wrapped line's continuation rows are indented.
function M.history_rows(ring, rows, offset, width)
	rows, width = rows or M.PAGE_ROWS, width or M.ROW_CHARS
	local flat = {}
	for _, l in ipairs(ring.lines) do
		local parts = M.wrap(M.mmss(l.time) .. "  " .. M.label(l), width)
		for i, p in ipairs(parts) do flat[#flat + 1] = { level = l.level, text = (i == 1 and "" or "      ") .. p } end
	end
	local total = #flat
	offset = math.max(0, math.min(offset or 0, math.max(0, total - rows)))
	local last = total - offset
	local first = math.max(1, last - rows + 1)
	local out = {}
	for i = first, last do out[#out + 1] = flat[i] end
	return out, offset, total
end

-- The whole ring as text for the clipboard (a bug report): one line per entry, oldest first.
function M.copy_text(ring)
	local out = {}
	for _, l in ipairs(ring.lines) do
		out[#out + 1] = "[" .. M.mmss(l.time) .. "] " .. (l.level == "problem" and "PROBLEM" or "NOTICE") .. " " .. M.label(l)
	end
	return table.concat(out, "\n")
end

-- ---- shell ---------------------------------------------------------------------------------------------------------

local RING = M.new_ring(M.CAP)
local LINK_MEM = { lost = false }
local CONN_MEM = { name = nil }
local KEY_WAS = false
local DEV_N = 0 -- dev_feed error counter: each canned error is a distinct message (errors show once per distinct message)
local HIST_OFFSET = 0

function M.ring() return RING end

local function now()
	if F.link_clock then return F.link_clock() end
	return 0
end

-- THE entry (named problem_feed): (kind, text). Only a kind in
-- M.KINDS is drawn and kept; any other kind returns nil (the line is already in the log files). Never throws, never logs (a log line
-- here would show itself).
function F.problem_feed(kind, text)
	local ok, line = pcall(M.push, RING, kind, text, now())
	if ok then return line end
	return nil
end

-- A notice line (white): a connection / match event in the player's words. The one hook point every event source calls.
function F.feed_notice(text) return F.problem_feed("notice", text) end

function F.feed_refusal(typ, text) return F.problem_feed("refused", M.refusal_text(typ, text)) end

function M.enabled()
	if F.config_flag then return F.config_flag(M.SETTING) end
	return true
end

local function colour_of(level)
	local g = rawget(_G, "G")
	local C = g and g.C
	if level == "problem" then return (C and C.RED) or { 1, 0.3, 0.3, 1 } end
	return (C and C.WHITE) or { 1, 1, 1, 1 }
end

-- Draw the stack (console.lua:131-181 geometry): after the game's own draw, in window pixels, above everything.
function M.draw()
	if not M.enabled() then return end
	local lv = rawget(_G, "love")
	local lg = lv and lv.graphics
	if not (lg and lg.getDimensions and lg.printf and lg.getFont) then return end
	local vis = M.visible(RING, now(), M.SHOW_S, M.FADE_S)
	if #vis == 0 then return end
	lg.push("all")
	local w, h = lg.getDimensions()
	local pad = M.PAD
	local line_w = w - pad * 2
	local bottom = h - pad * 2
	local font = lg.getFont()
	for _, v in ipairs(vis) do
		local str = M.label(v.line)
		local _, wrapped = font:getWrap(str, line_w - pad * 2)
		local lh = math.max(1, #wrapped) * font:getHeight()
		bottom = bottom - lh
		if bottom < pad then break end
		lg.setColor(0, 0, 0, 0.5 * v.alpha)
		lg.rectangle("fill", pad, bottom, line_w, lh)
		local c = colour_of(v.line.level)
		lg.setColor(c[1], c[2], c[3], v.alpha)
		lg.printf(str, pad * 2, bottom, line_w - pad * 2)
	end
	lg.pop()
end

-- ---- the history overlay -------------------------------------------------------------------------------------------

local OPEN = false

local function history_definition()
	local rows, off = M.history_rows(RING, M.PAGE_ROWS, HIST_OFFSET, M.ROW_CHARS)
	HIST_OFFSET = off
	local nodes = {}
	for _, r in ipairs(rows) do
		nodes[#nodes + 1] = { n = G.UIT.R, config = { align = "cl", padding = 0.015 }, nodes = {
			{ n = G.UIT.T, config = { text = r.text, scale = 0.28, colour = colour_of(r.level) } } } }
	end
	if #rows == 0 then
		nodes[1] = { n = G.UIT.R, config = { align = "cl", padding = 0.015 }, nodes = {
			{ n = G.UIT.T, config = { text = "Nothing to report.", scale = 0.28, colour = G.C.WHITE } } } }
	end
	local list = { n = G.UIT.R, config = { align = "tl", padding = 0.1, r = 0.1, colour = G.C.BLACK, minw = 12.4, minh = 5.3 }, nodes = {
		{ n = G.UIT.C, config = { align = "tl", padding = 0 }, nodes = nodes } } }
	local buttons = { n = G.UIT.R, config = { align = "cm", padding = 0.1 }, nodes = {
		UIBox_button({ label = { "OLDER" }, button = "slatro_feed_older", colour = G.C.BLUE, minw = 2.4, minh = 0.6, scale = 0.4, col = true }),
		UIBox_button({ label = { "NEWER" }, button = "slatro_feed_newer", colour = G.C.BLUE, minw = 2.4, minh = 0.6, scale = 0.4, col = true }),
		UIBox_button({ label = { "COPY" }, button = "slatro_feed_copy", colour = G.C.GREEN, minw = 2.4, minh = 0.6, scale = 0.4, col = true }),
	} }
	local title = { n = G.UIT.R, config = { align = "cm", padding = 0.05 }, nodes = {
		{ n = G.UIT.T, config = { text = "MESSAGE LOG (" .. #RING.lines .. " lines)", scale = 0.45, colour = G.C.UI.TEXT_LIGHT, shadow = true } } } }
	return create_UIBox_generic_options({ back_func = "slatro_feed_close", padding = 0.05,
		contents = { { n = G.UIT.C, config = { align = "cm", padding = 0 }, nodes = { title, list, buttons } } } })
end

function M.open_history()
	if not (G and G.FUNCS and G.FUNCS.overlay_menu) then return false end
	OPEN = true
	G.FUNCS.overlay_menu({ definition = history_definition() })
	return true
end

function M.close_history()
	OPEN = false
	if G and G.FUNCS and G.FUNCS.exit_overlay_menu then G.FUNCS.exit_overlay_menu() end
end

-- F8: opens the history; closes it when it is ours; leaves any other overlay alone.
function M.toggle_history()
	if OPEN and G.OVERLAY_MENU then M.close_history(); return end
	if G.OVERLAY_MENU then return end
	HIST_OFFSET = 0
	M.open_history()
end

function M.install()
	-- the draw: one wrap of love.draw (the stack is drawn after the game's own frame, as BMP's Game:draw wrap does)
	local lv = rawget(_G, "love")
	if lv and type(lv.draw) == "function" then
		local native = lv.draw
		lv.draw = function(...)
			local r1, r2 = native(...)
			pcall(M.draw)
			return r1, r2
		end
	end
	G.FUNCS.slatro_feed_older = function() HIST_OFFSET = HIST_OFFSET + M.PAGE_ROWS - 1; M.open_history() end
	G.FUNCS.slatro_feed_newer = function() HIST_OFFSET = math.max(0, HIST_OFFSET - (M.PAGE_ROWS - 1)); M.open_history() end
	G.FUNCS.slatro_feed_close = function() M.close_history() end
	G.FUNCS.slatro_feed_copy = function()
		local l = rawget(_G, "love")
		if l and l.system and l.system.setClipboardText then
			pcall(l.system.setClipboardText, M.copy_text(RING))
			F.popup("LOG COPIED", G.C.GREEN)
		end
	end
	-- no config row: the message list is a dev tool, off for players (config.lua show_problems = false); a dev sets it true in config.lua
end

-- Per frame: the history key (polled, so no second love.keypressed add-on exists) and the reconnect notice.
function M.tick(done)
	if not done then return end
	local lv = rawget(_G, "love")
	if lv and lv.keyboard and lv.keyboard.isDown then
		local down = lv.keyboard.isDown(M.KEY) and true or false
		if down and not KEY_WAS then pcall(M.toggle_history) end
		KEY_WAS = down
	end
	-- dev: the capture autopilot sets config dev_feed to "refusal" | "error" | "notice" | "history" (in memory, like dev_reply_delay_ms) to put one canned
	-- line through the real entries and look at it; empty in play
	local conf = F.cfg()
	local dev = conf and conf.dev_feed
	if type(dev) == "string" and dev ~= "" then
		conf.dev_feed = ""
		if dev == "refusal" then F.feed_refusal("buyShopItem", "not enough money")
		elseif dev == "error" then DEV_N = DEV_N + 1; F.problem_feed("game_fault", "attempt to index a nil value (try " .. DEV_N .. ")")
		elseif dev == "history" then M.toggle_history()
		else F.problem_feed("notice", "Reconnected to the server") end
	end
	local txt = M.link_notice(LINK_MEM, S.LINK)
	if txt then F.feed_notice(txt) end
	local ctext = M.connect_notice(CONN_MEM, S.CONN ~= nil and S.AUTHED == true, S.PLAYER_ID, txt ~= nil or LINK_MEM.lost)
	if ctext then F.feed_notice(ctext) end
end

ctx.on_leave(function() LINK_MEM.lost = false end) -- a run left: the link memory starts fresh

return M --@wrap
end --@wrap
