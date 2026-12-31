-- Fair-play rule: forces the game speed back to 4 if it is set to anything the game's own settings do not offer.
-- A faster client would finish animations sooner and gain clock time in a timed match. Runs every frame while a Serverlatro session is live (BB.session()), never otherwise.
--
-- Technical notes:
-- Copied from BMP 1.0.8 lib/gamespeed.lua. The only speeds Balatro's own settings offer are 0.5, 1, 2 and 4; any other
-- G.SETTINGS.GAMESPEED (a hand-edited settings file, nil, garbage) is reset to 4, in G.SETTINGS and on disk. In a timed match a faster
-- client finishes animations sooner and gains clock, so this is a fair-play rule. Called every frame by the run.gamespeed lovely patch
-- (lovely/run.toml) through BB.gamespeed_enforce, only while a Serverlatro session is live (BB.session(): connected, in a competitive run or
-- in a joined lobby); outside one the patch does not call it, so another speed mod's GAMESPEED is left alone. This is a client SETTING, not
-- server state: no decision about the run is made here, so the rule about never deciding from native state is not in play.

return function(S, F, ctx)
	local M = {}

	local VALID = { [0.5] = true, [1] = true, [2] = true, [4] = true }
	local DEFAULT = 4

	-- pure: a number and one of 0.5 / 1 / 2 / 4
	function F.gamespeed_valid(speed)
		return type(speed) == "number" and VALID[speed] == true
	end

	-- pure: the frame's speed factor as the game itself computes it (game.lua:2495-2496): the speed setting while a run is on screen and
	-- neither paused nor wiping (else 1), plus the hand-played acceleration max(0, |acc| - 2).
	function F.speedfactor_native(gamespeed, in_run, acc)
		return (in_run and gamespeed or 1) + math.max(0, math.abs(acc or 0) - 2)
	end

	-- While online, G.SPEEDFACTOR (what scales every timer and animation this frame) is held to what the game computes from the speed
	-- setting. The setting alone was clamped; anything that scaled the factor after the game computed it went straight past that clamp.
	-- Only a factor ABOVE the game's own is cut (a slower client gains no clock). Returns true when it cut the value.
	function F.speedfactor_enforce()
		if not (S.ONLINE and G and G.SETTINGS and type(G.SPEEDFACTOR) == "number") then return false end
		local in_run = (G.STAGES ~= nil and G.STAGE == G.STAGES.RUN and not G.SETTINGS.paused and not G.screenwipe) and true or false
		local cap = F.speedfactor_native(G.SETTINGS.GAMESPEED, in_run, G.ACC)
		if S.WATCH then
			-- a watched game may run faster than the viewer's own setting (the recording is late): the speed it asks for is the cap, and the
			-- factor is RAISED to it. It lives only here, in this frame's factor; the setting and the settings file are never written.
			local want = F.watch_play.speed_override()
			if want ~= nil then
				cap = F.speedfactor_native(want, in_run, G.ACC)
				if G.SPEEDFACTOR < cap then G.SPEEDFACTOR = cap; return false end
			end
		end
		if G.SPEEDFACTOR <= cap then return false end -- (a NaN factor fails this test too, and is reset)
		G.SPEEDFACTOR = cap
		return true
	end

	-- Returns true when it had to correct the speed setting. The frame's speed factor is held after it (F.speedfactor_enforce): this runs
	-- from the run.gamespeed patch, directly before the line that first uses the factor (game.lua:2498).
	function F.gamespeed_enforce()
		if not G or not G.SETTINGS then return false end
		local speed = G.SETTINGS.GAMESPEED
		local fixed = false
		if not F.gamespeed_valid(speed) then
			ctx.log.warn("invalid game speed " .. tostring(speed) .. ", resetting to " .. DEFAULT)
			G.SETTINGS.GAMESPEED = DEFAULT
			if G.save_settings then pcall(G.save_settings, G) end
			fixed = true
		end
		F.speedfactor_enforce()
		return fixed
	end

	return M
end
