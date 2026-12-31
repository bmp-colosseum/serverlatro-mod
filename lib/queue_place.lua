-- queue_place(ev) -> the event's place in the game's queue that holds it (1 = next to run), nil when no queue does. Read by the two "is it still
-- being shown?" answers (lib/player.lua active, lib/hooks/scoring/press.lua hand_showing): a closing event that moves up is progress.
return function(ev)
	local G = rawget(_G, "G")
	local qs = ev ~= nil and G and G.E_MANAGER and G.E_MANAGER.queues
	if type(qs) ~= "table" then return nil end
	for _, q in pairs(qs) do
		if type(q) == "table" then for i = 1, #q do if q[i] == ev then return i end end end
	end
	return nil
end
