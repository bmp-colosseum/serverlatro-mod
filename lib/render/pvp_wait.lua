-- The wait screen shown while your PvP score is final and the server holds the blind until your opponent finishes.
-- Stops the game from deciding the blind is over on its own. Decisions are in lib/render/pvp_wait_core.lua.
--
-- Technical notes:
-- Loaded by serverlatro.lua (F.RENDER_MODULES) as a plain chunk, `local S, F, ctx = ...`.
-- Owned while the server's view is PVP_PENDING (lib/render/screen_areas.lua names `pvp_wait` the phase's screen area): the player stands on
-- the blind's score (its last hand was played, or END PVP) and the server holds the blind until the opponent is done. The screen is the play
-- screen with nothing to do: the add-ons here answer the idle sites (update_new_round, end_round, update_round_eval) with "answered,
-- nothing done", so the game never runs its NEW_ROUND body and never decides the blind is over (no end_round -> GAME_OVER, no round eval).
-- It claims the `money` row (no legacy writer snaps it; the event player is the one money author). The label is whatever the play hand-off
-- left (NEW_ROUND, via update_hand_played in renderer.lua). The wait never touches the game's STATE_COMPLETE gate, because roundend's begin
-- needs it open.
-- The push (on_push, from the push handling in lib/hooks/match.lua and the END PVP reply): "did the blind end?" is server-vs-server, the
-- phase of the view before the push against the phase screen area of the view the server sent; every decision is made in
-- lib/render/pvp_wait_core.lua (decide). A STOOD blind (prev PVP_PENDING) is always answered here: into a round end / run end it hands the
-- screen to roundend (F.render.roundend.enter(prev_view, view, entries)); otherwise it is "held" (a decided match: the matchResult
-- close-out is the screen's; any other screen area: nothing to enter). The legacy end-of-blind body is never reached from PVP_PENDING (no
-- blind.chips write, no G.STATE = NEW_ROUND). A LIVE blind (prev BLIND_ACTIVE) is taken only into a round end with no play of its own in
-- flight (an explicit input of Core.decide: that play's reply and count-up carry the end through the play path). A count-up still playing
-- when the push lands keeps the game's label (HAND_PLAYED) until its own hand-off (update_hand_played in renderer.lua), which reads the
-- phase screen area at that moment: the screen turns when the stream ends, but the server's word is accepted at once.
-- CLASS: native decides something the server owns. The old end_native_blind answered "the blind ended" from a prev_phase / in_flight
-- special case and forced the game's chips (commit 64663c7e9 patched only prev_phase == PVP_PENDING); a push landing mid count-up then let
-- the game's own end_round declare GAME_OVER. Now S.VIEW moves with the push and the end_round gate is answered by the screen area of that
-- view, so the game can never declare a loss the server did not.

local S, F, ctx = ...
local log = ctx.log
local Core = ctx.load_lib("lib/render/pvp_wait_core.lua")
local ScreenAreas = ctx.load_lib("lib/render/screen_areas.lua")

local M = { stats = { waits = 0, pushes = 0, entered = 0, idles = 0 } }

local announced = false -- the "[RENDER] phase owned: pvp_wait" line was logged for this wait

local owned = ScreenAreas.owned_by("pvp_wait", S) -- owned(site): the taken in view's screen area of the site is this module

local function announce(reason)
	if announced then return end
	announced = true
	M.stats.waits = M.stats.waits + 1
	F.logln("[RENDER] phase owned: pvp_wait (" .. tostring(reason) .. ")")
end

local function in_flight_now() return S.PENDING_PLAY ~= nil end

-- takes_round_end(prev, view[, in_flight]) -> "round_end" when on_push will enter roundend for this transition (the caller then skips its own legacy
-- staging of the round-end stream: roundend.enter stages it once), else nil. Same inputs as on_push, nothing written.
function M.takes_round_end(prev, view, in_flight)
	if type(view) ~= "table" or not S.ONLINE then return nil end
	local RE = F.render.roundend
	if not (RE and RE.enter) then return nil end
	if in_flight == nil then in_flight = in_flight_now() end
	local act = Core.decide(prev, view, ScreenAreas.phase_screen_area(view), in_flight)
	return act == "round_end" and act or nil
end

-- on_push(prev, view[, entries]) -> true when the pvp_wait module answered the transition; false hands it to the legacy end-of-blind code.
-- A STOOD blind (prev PVP_PENDING) is always answered (Core.decide never leaves it to the legacy body): it enters roundend or is held.
-- `prev` is the view held before the push / reply (a table) or just its phase; `view` the view the server sent; `entries` the round-end
-- stream the push carried, `events` the net events that came with it (they travel with the stream).
function M.on_push(prev, view, entries, events)
	if type(view) ~= "table" or not S.ONLINE then return false end
	M.stats.pushes = M.stats.pushes + 1
	local screen_area = ScreenAreas.phase_screen_area(view)
	local stood = Core.phase_of(prev) == "PVP_PENDING"
	if screen_area == "pvp_wait" then announce("stood") end
	if stood then announce("waited") end -- a wait the count-up never let the idle add-on see
	announced = false
	local act = Core.decide(prev, view, screen_area, in_flight_now())
	if act == nil then return false end
	if act == "held" then
		-- a decided match: the matchResult handler's queued result screen (lib/hooks/match.lua pending_end) is the close-out; any other
		-- non-round-end screen area: the server's word is applied by the push take in, nothing here enters a scene
		F.logln("[PVPWAIT] push held " .. tostring(Core.phase_of(prev)) .. " -> " .. tostring(view.phase) .. (view.matchOver == true and " (match over)" or ""))
		-- a stood blind's stand belongs to the server's transition out of PVP_PENDING: no round end runs here (roundend.begin never
		-- does), so the stand runs now, once: the held pass (the push's stream, else the staged one), THEN the sweep.
		--   CLASS: two writers of ONE stand; the screen area is the transition out of PVP_PENDING.
		-- A push that leaves the blind STOOD (PVP_PENDING -> PVP_PENDING: the view the stand eval's own cleanup pushed, which can be routed a
		-- frame BEFORE that cleanup's reply) is no transition out: it stands nothing. The stream it carries is staged for the stand the hand-off
		-- (roundend.stand_eval) owns, which plays it and THEN sweeps; standing here swept the hand with the pass still on the messages, then the
		-- reply stood again over the empty hand (Mime popped off on cards already gone, the Blue Seal planets were never shown).
		--   CLASS: one stand with two carriers (a push and a reply), each deciding to stand on its own; only the transition out stands.
		local RE = F.render.roundend
		if stood and type(prev) == "table" and RE then
			local held = Core.entries_of(entries)
			if held and #held > 0 and RE.after_animations then RE.after_animations(held, prev, view, events) end
			if view.phase ~= "PVP_PENDING" and RE.stand_sweep then pcall(RE.stand_sweep, prev) end
		end
		return true
	end
	local RE = F.render.roundend
	if not (RE and RE.enter) then
		if stood then log.warn("[PVPWAIT] no roundend module: the stood blind's end is not entered") end
		return stood
	end
	M.stats.entered = M.stats.entered + 1
	F.logln("[PVPWAIT] push took " .. tostring(Core.phase_of(prev)) .. " -> " .. tostring(view.phase))
	-- a count-up of this very blind is still playing (native is in HAND_PLAYED): its own hand-off flips the label to the round end
	-- (the screen area is read when it fires), so the label is left where it is; the scene itself is entered now (S.VIEW must move with the
	-- push: the player's drain applies the current S.VIEW).
	-- KNOWN WORKAROUND (roundend-screen area game call, see the report): roundend.enter writes the label itself; the save/restore below keeps the
	-- count-up's label until roundend.enter takes a keep_label flag.
	local hp = G and G.STATES and G.STATE == G.STATES.HAND_PLAYED
	local label, complete = G and G.STATE, G and G.STATE_COMPLETE
	if not hp and G and G.hand and G.hand.unhighlight_all then pcall(G.hand.unhighlight_all, G.hand) end
	local pre = type(prev) == "table" and prev or nil
	local ok, entered = pcall(RE.enter, pre, view, pre ~= nil and Core.entries_of(entries) or nil, pre ~= nil and events or nil)
	if hp and G then G.STATE, G.STATE_COMPLETE = label, complete end
	if not ok then log.warn("[PVPWAIT] roundend.enter failed: " .. tostring(entered)); return stood end
	return stood or entered == true
end

-- THE HELD HAND (D6a precondition): on every taken in view of a stood PvP blind (lib/sync.lua apply_server_writes, row "pvp_wait") the held cards
-- converge on the view's hand: a card whose identity differs is rebuilt as a fresh card of the same uid (renderer.rebuild) and the
-- server's debuff is written. Never drops a card the view does not list (native is still animating the played ones). The renderer is
-- not active in this phase (screen_areas.lua: pvp_wait), so this is the phase's one held-card writer. Returns the number of cards it rebuilt or debuffed.
function M.take_update(view)
	if not (S.ONLINE and type(view) == "table" and ScreenAreas.phase_screen_area(view) == "pvp_wait") then return 0 end
	local rr = F.render.renderer
	if not (rr and rr.rebuild and G and G.hand and G.hand.cards) then return 0 end
	local by_uid = {}
	for _, row in ipairs(view.hand or {}) do by_uid[row.uid] = row end
	local cards, n = {}, 0
	for _, c in ipairs(G.hand.cards) do cards[#cards + 1] = c end
	for _, c in ipairs(cards) do
		local sc = c.slatro_uid ~= nil and not c.slatro_dissolving and by_uid[c.slatro_uid] or nil
		if sc and not sc.faceDown then
			if c.slatro_rank ~= sc.rank or c.slatro_suit ~= sc.suit or c.slatro_enh ~= sc.enhancement
				or c.slatro_edition ~= sc.edition or c.slatro_seal ~= sc.seal then
				c = rr.rebuild(c, sc) or c
				n = n + 1
			end
			if (c.debuff == true) ~= (sc.debuffed == true) then
				c.debuff = sc.debuffed == true -- a render-target write of the server's word
				c.slatro_debuff = sc.debuffed == true
				n = n + 1
			end
		end
	end
	return n
end

function M.install()
	if M.did then return end
	M.did = true
	if not (BB and BB.round_add_on) then log.warn("[PVPWAIT] no BB.round_add_on: not installed"); return end
	-- the wait is the play screen at rest: native's NEW_ROUND step must not run (it would end the blind), nor its eval
	BB.round_add_on("update_new_round", function(_native, self, _dt)
		if not owned("update_new_round") then return BB.PASS end
		if self and self.buttons then self.buttons:remove(); self.buttons = nil end
		if self and self.shop then self.shop:remove(); self.shop = nil end
		-- STATE_COMPLETE is NOT written here: it is native's NEW_ROUND gate, and roundend's update_new_round add-on (the one that runs
		-- end_round's deferred writes via begin) opens only on `not STATE_COMPLETE`. The wait is idempotent per frame, so it never uses the
		-- gate; whatever way the wait is left, roundend finds it open.
		if not announced then M.stats.idles = M.stats.idles + 1 end
		announce("update_new_round")
		return nil
	end)
	BB.round_add_on("end_round", function()
		if not owned("end_round") then return BB.PASS end
		return nil
	end)
	-- update_round_eval: native's body (buttons/shop removal, stop_use, facing_blind, the eval UIBox) has no job during the wait, and the
	-- label can never be ROUND_EVAL here: only native's end_round (answered nil above) or roundend's own flow writes it.
	BB.round_add_on("update_round_eval", function()
		if not owned("update_round_eval") then return BB.PASS end
		return nil
	end)
	ctx.on_leave(function() announced = false end)
	F.logln("[PVPWAIT] installed")
end

return M
