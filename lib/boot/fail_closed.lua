-- The load-time fail-closed check (moved out of the bootstrap, cleanup-b). The bootstrap calls this chunk ONCE at mod load with
-- (F, ctx, SMODS, lovely_chk), lovely_chk being lib/boot/lovely_selfcheck.lua's loader of lib/lovely_check.lua.
return function(F, ctx, SMODS, lovely_chk)
	-- Fail closed: the tick and the event tag are lovely patches; when one did not apply (a Balatro update moved the lines) nothing of the
	-- mod would run. Log it and show the red plate WITHOUT depending on the tick: a condition event on the native queue (the native
	-- Game:update still runs EventManager:update) retried until the UI exists. The frame-200 selfcheck cannot report this (the tick drives it).
	-- The tick's marker is set by the first frame (its line sits in Game:update, directly before the event manager call), so the same event
	-- watches for it: chk.tick_verdict says nothing for the first updates, then names what is missing. Nothing missing = the event ends silently.
	-- A mod folder that sits one level too deep (Mods/<wrapper>/Serverlatro) is the usual cause: lovely never read its patches. That is
	-- known at load and said in plain words on the same plate, in place of the id list (the log keeps both lines).
	pcall(function()
		local chk = lovely_chk()
		local core = chk.message(chk.missing_core(rawget(_G, "BBR_LOVELY")))
		local mod = (SMODS and SMODS.current_mod) or (SMODS and SMODS.Mods and SMODS.Mods["serverlatro"]) or {} --@glue
		local nested --@glue
		local depth = chk.nest_depth(mod.path, SMODS and SMODS.MODS_DIR) --@glue
		if depth and depth >= 1 then -- one folder too deep: copy ourselves into Mods once (lib/install_repair.lua), say so in one plain line --@glue
			local rep = ctx.load_lib("lib/install_repair.lua") --@glue
			local done = rep.run(rep.real_deps(SMODS and SMODS.NFS, F.logln), mod.path, SMODS.MODS_DIR, depth) --@glue
			nested = done.msg --@glue
		end --@glue
		if core then F.logln(core) end
		if nested then F.logln(nested) end
		local markers = rawget(_G, "BBR_LOVELY")
		if not (nested or core) and type(markers) == "table" and markers[chk.TICK_ID] == true then return end -- all there already
		local msg, decided, shown, updates = nested, nested ~= nil, false, 0
		local function show()
			if shown then return true end
			if not decided then
				updates = updates + 1
				local ids = chk.tick_verdict(rawget(_G, "BBR_LOVELY"), updates)
				if not ids then return false end
				decided = true
				msg = chk.message(ids)
				if msg and msg ~= core then F.logln(msg) end
			end
			if not msg then return true end
			if not (G and G.C and G.C.RED and G.ROOM) then return false end
			shown = true
			F.popup(msg, G.C.RED, 12)
			return true
		end
		if nested and show() then return end
		if G and G.E_MANAGER and Event then
			G.E_MANAGER:add_event(Event({ trigger = "condition", blocking = false, blockable = false, func = show }))
		end
	end)
end
