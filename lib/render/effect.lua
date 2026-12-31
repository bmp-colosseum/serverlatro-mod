-- The effect call: plays one mod-library effect (chips, mult, and so on) with the server's numbers.
-- The game's own readouts and popups do the visible work; native totals are put back afterwards.
--
-- Technical notes:
-- SMODS.calculate_individual_effect (utils.lua:1299) queues the key's own readouts and popup; none of that chain is rewritten here.
-- `running` is the total that the key's Scoring_Parameter:modify must end on. `current` is set so that current + what the key adds equals
-- that total (an X key adds global * (amount - 1), and the global is 0 for it). The global is also set different from the total so the
-- game writes its two readouts (lovely scoring_calculation.toml, then GO:4012 / :4064). `percent` is SMODS's global (the popup's pitch).
-- All three values are put back afterwards: the game's totals are only drawn into here, never state.
return function(S)
	return function(r)
		local sm = rawget(_G, "SMODS")
		if not (sm and sm.calculate_individual_effect) then return end
		local param = sm.Scoring_Parameters[sm.Scoring_Parameter_Calculation[r.key] or false]
		local name = param and (param.key == "chips" and "hand_chips" or param.key)
		local was = { percent = rawget(_G, "percent"), current = param and param.current, total = name and rawget(_G, name) }
		rawset(_G, "percent", r.percent)
		if param then
			local x = r.key:sub(1, 2) == "x_"
			param.current = x and r.running or r.running - r.amount
			rawset(_G, name, (not x and r.running == 0) and 1 or 0)
		end
		S.PRESENTING = (S.PRESENTING or 0) + 1 -- a game call's call, bracketed like the bootstrap's F.game_call adapters
		local ok, err = pcall(sm.calculate_individual_effect, r.extra or {}, r.card, r.key, r.amount, r.edition)
		S.PRESENTING = S.PRESENTING - 1
		rawset(_G, "percent", was.percent)
		if param then param.current = was.current; rawset(_G, name, was.total) end
		if not ok then error(err, 0) end
	end
end
