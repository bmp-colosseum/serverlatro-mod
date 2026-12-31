-- Draws the row of held tags (and HUD icons) from the server's data, in every phase.
-- The tag animation writer lives in lib/hooks/run.lua. Called from lib/sync.lua.
--
-- Technical notes:
-- M.take_update(view) is called by apply_server_writes in lib/sync.lua on every online view taken in.
-- The row writer (animation steps: add what the server holds that is not shown, pop or silently remove what it no longer holds, arm the
-- shop / draw / eval popups) is F.fix_screen_tags_to_server in lib/hooks/run.lua, the one writer. Its explicit triggers (run-start pack,
-- the deferred pass after a skip, the accepted cash-out) call the same function. No F.* function is defined here.
-- The file body is a chunk that F.load_render_modules calls with (S, F, ctx); it returns the module table.

local S, F, ctx = ...

local M = { stats = { takes_update = 0 } }


function M.take_update(view)
	if not (S.ONLINE and type(view) == "table" and type(view.heldTags) == "table") then return false end
	if type(F.fix_screen_tags_to_server) ~= "function" then return false end
	M.stats.takes_update = M.stats.takes_update + 1
	F.fix_screen_tags_to_server(view)
	return true
end

-- the screen-clean cleanup's tags owner: the writer's own ledger of drawn tags against the view's held list (F.cleanup_tags, lib/hooks/tags.lua).
-- Whatever drawn tag the view no longer holds is removed and reported ({ area, uid, key, why }); a held tag is never touched.
function M.install()
	if M.did then return end
	M.did = true
	local cleanup = F.render.cleanup
	if cleanup and cleanup.register then
		cleanup.register("tags", function(view)
			if type(F.cleanup_tags) ~= "function" then return {} end
			return F.cleanup_tags(view)
		end)
	end
end

return M
