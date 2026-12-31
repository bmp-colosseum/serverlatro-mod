-- Writes one log line when the game stutters while online, saying what was on screen, so "it lagged" can be looked up afterwards.
-- It only watches the time between frames; it changes nothing the player sees.
--
-- Technical notes:
-- Two shapes of stutter: a HITCH (one frame took HITCH_S or longer) and SLOW (the average over a SLOW_WINDOW_S window is under SLOW_FPS).
-- A gap of PAUSE_S or longer is the computer sleeping or a dragged window, not lag, and a window without focus is throttled by the system:
-- both restart the measurement. At most one line per QUIET_S and MAX_LINES per game session; the hitches in between are counted into the
-- next line. The decision is the pure M.step (plain numbers in, a report or nil out); the shell reads the clock, the focus and the census.

return function(S, F, ctx)
	local M = {}
	local Census = ctx.load_lib("lib/census.lua")

	M.HITCH_S, M.PAUSE_S = 0.25, 5
	M.SLOW_WINDOW_S, M.SLOW_FPS = 5, 25
	M.QUIET_S, M.MAX_LINES = 15, 40

	function M.new() return { lines = 0, hitches = 0, worst = 0, frames = 0 } end

	local function restart(st, now) st.last, st.from, st.frames = now, now, 0 end

	-- pure: one frame at `now` (seconds). watching: online with the window in front. Returns a report { kind, worst_ms, hitches, fps } or nil.
	function M.step(st, now, watching)
		if not watching or not st.last or now < st.last or now - st.last >= M.PAUSE_S then
			restart(st, now)
			return nil
		end
		local gap = now - st.last
		st.last, st.frames = now, st.frames + 1
		local kind, fps
		if gap >= M.HITCH_S then
			st.hitches, st.worst, kind = st.hitches + 1, math.max(st.worst, gap), "hitch"
		end
		local span = now - st.from
		if span >= M.SLOW_WINDOW_S then
			fps = st.frames / span
			if fps < M.SLOW_FPS then kind = "slow" end
			st.from, st.frames = now, 0
		end
		if not kind or st.lines >= M.MAX_LINES or (st.told and now - st.told < M.QUIET_S) then return nil end
		local report = { kind = kind, worst_ms = math.floor(math.max(st.worst, gap) * 1000 + 0.5), hitches = st.hitches, fps = fps }
		st.lines, st.told, st.hitches, st.worst = st.lines + 1, now, 0, 0
		return report
	end

	-- pure: the log line. own_ms: how long our own code took in the reported frame; where: the screen; census: lib/census.lua's line
	function M.line(report, own_ms, where, memory_kb, census)
		return string.format("[STUTTER] %s worst=%dms hitches=%d%s ours=%.0fms at=%s memory=%dMB %s", report.kind, report.worst_ms, report.hitches,
			report.fps and string.format(" fps=%.0f", report.fps) or "", own_ms, tostring(where), math.floor(memory_kb / 1024), census)
	end

	local ST = M.new()

	local function state_name() -- for the log only: which screen the game is drawing
		for name, id in pairs(G.STATES or {}) do if id == G.STATE then return name end end
		return "?"
	end

	-- shell: once a frame; own_ms is this frame's time in our own code
	function M.tick(own_ms)
		local focused = not (love.window and love.window.hasFocus) or love.window.hasFocus()
		local report = M.step(ST, F.link_clock(), S.ONLINE and focused and true or false)
		if report then F.logln(M.line(report, own_ms, state_name(), collectgarbage("count"), Census.line(Census.census(G)))) end
	end

	return M
end
