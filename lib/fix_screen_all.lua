-- Decides what to do when you press something and the game screen and the server disagree about where in the run you are.
-- Every action hook asks this first. Pure: no game, no socket.
--
-- Technical notes:
-- The pure decision "game action x server phase" (no G, no socket; the headless spec loads it directly). Every action hook asks decide()
-- first: if the game and the server disagree about where in the run we are, the game must not go on alone.
--
-- The server owns the run; the game only draws it. When the two disagree about WHERE in the run we are (the server is still in the shop
-- while the game starts a blind; the server is between blinds while the game plays a hand), letting the game go on means it plays a
-- different game alone. The capture of 2026-10-17 did exactly that after a lost "Next Round" (every play logged `play: no server
-- response`). Every action hook therefore asks decide() first and obeys it:
--   ok     -- server and game agree (or the server is already past this step): the game goes ahead.
--   action -- the server is one transition behind: send `action` (proceed / selectBlind) first, then re-ask with the phase it answers
--             with; the game goes ahead only on `ok`.
--   block  -- one action cannot bring them back in line: the game must NOT act; show `reason`.
-- Phases are the server's Run.Phase names (BLIND_SELECT, BLIND_ACTIVE, SHOP, PVP_PENDING, BLIND_FAILED, RUN_WON, RUN_LOST); a nil phase
-- (no view yet) is "unknown" and blocks rather than guesses.
--

local FixScreenAll = {}

local function ok(reason) return { kind = "ok", reason = reason } end
local function server_action(name, reason) return { kind = "action", action = name, reason = reason } end
-- `reason` is the detail for the log; `say` is the plain player-facing line (no internal phase names).
local function block(reason, say) return { kind = "block", reason = reason, say = say } end

-- The native actions the hooks gate on.
FixScreenAll.ACTIONS = { "select_blind", "leave_shop", "play", "discard" }

-- Do the game's own screens follow the server run? Read only by decide() when its caller passes no `online` argument.
-- The run hook module installs the probe (S.NATIVE_LINKED, not S.ONLINE: ONLINE is true from the run's open) at install
-- time; a spec / a bare load leaves it nil, and nil means "unknown": the pre-relink behaviour, unchanged.
FixScreenAll.online_probe = nil

-- decide(action, phase, online) -> { kind = "ok"|"action"|"block", action = string?, reason = string }
-- `online` (bool, optional): false = native is NOT driving the server run (a relaunched game that has not been
-- linked to the run yet). From the SHOP that must never send `proceed`: the shop relink is a later game call, and a
-- proceed would skip the player's shop without native ever having shown it.
function FixScreenAll.decide(action, phase, online)
	if phase == nil then return block("no server state yet", "NOT SYNCED WITH THE SERVER YET") end
	if online == nil and FixScreenAll.online_probe then online = FixScreenAll.online_probe() end
	if online == false and phase == "SHOP" and (action == "select_blind" or action == "leave_shop") then
		return block("the server run is in the shop but native is not linked to it yet (the shop relink has not run)",
			"THE SERVER RUN IS IN THE SHOP - THE GAME IS NOT LINKED TO IT YET")
	end

	if action == "select_blind" then
		if phase == "BLIND_SELECT" then return ok("server is at blind select") end
		if phase == "SHOP" then return server_action("proceed", "native is at blind select but the server is still in the shop") end
		if phase == "BLIND_ACTIVE" or phase == "PVP_PENDING" then
			return ok("the server already selected this blind") -- a re-fired Select: nothing to send
		end
		return block("the server run is " .. phase .. ", not at blind select", "THE SERVER IS NOT AT BLIND SELECT")
	end

	if action == "leave_shop" then
		if phase == "SHOP" then return server_action("proceed", "leaving the shop") end
		if phase == "BLIND_SELECT" then return ok("the server already left the shop") end -- exactly one proceed
		-- proceed from the last boss shop ends the run on the server: native shows its own win screen, and
		-- the gate marks the run no longer live so the next Select opens a fresh one
		if phase == "RUN_WON" then return ok("the server run is over") end
		if phase == "RUN_LOST" then return block("the server run is over", "THE RUN IS OVER ON THE SERVER") end
		-- Any other phase means our copy of the view is stale (native IS in the shop). A proceed is harmless
		-- there -- the server only advances from the shop and always answers with its real phase -- and that
		-- answer decides; nothing here lets native leave on a guess.
		return server_action("proceed", "the cached server phase " .. phase .. " disagrees with native being in the shop")
	end

	if action == "play" or action == "discard" then
		if phase == "BLIND_ACTIVE" then return ok("a blind is active on the server") end
		if phase == "PVP_PENDING" then return block("waiting for the opponent", "WAITING FOR THE OPPONENT") end
		return block("the server run is " .. phase .. ", not in a blind", "NO BLIND IS ACTIVE ON THE SERVER")
	end

	return block("unknown action " .. tostring(action), "OUT OF SYNC WITH THE SERVER")
end

-- The player-facing line for a block (upper case, short: it is shown as an on-screen popup).
function FixScreenAll.message(action, d)
	local what = ({ select_blind = "SELECT THE BLIND", leave_shop = "LEAVE THE SHOP", play = "PLAY", discard = "DISCARD" })[action] or "DO THAT"
	return "CAN'T " .. what .. ": " .. ((d and d.say) or "OUT OF SYNC WITH THE SERVER")
end

-- ---- relink (crash-reconnect M1a) ------------------------------------------------------------------------------------
-- A relaunched Balatro reconnects to a server run that is already under way. relink(view) is the pure decision of what
-- the mod does with the native game: its ONLY input is the server view (phase + the blind rows). Native is never asked.
--   select -- the server is at BLIND_SELECT: show the select screen of the server's blind (feed deck/states from the server, no enter)
--   blind  -- BLIND_ACTIVE / PVP_PENDING: feed the same screen from the server, then auto-select the server's blind (going online first)
--   shop   -- SHOP with no pack open: put native in the shop and drive it from the shop feed (M1b)
--   block  -- anything else (SHOP with a pack open, ROUND_EVAL, an unknown phase, a finished run): say so and refuse; native
--             never plays on. The cash-out screen is a later game call; until then it blocks with a plain message.
local BLIND_NAME = { SMALL = "Small", BIG = "Big", BOSS = "Boss" }
local NATIVE_STATE = { DEFEATED = "Defeated", SKIPPED = "Skipped", CURRENT = "Select", UPCOMING = "Upcoming" }

-- native_blinds(view) -> { on_deck = "Small"|"Big"|"Boss", states = { Small = "...", Big = "...", Boss = "..." } } | nil
-- The select screen's tables, from view.blindSelect rows (state DEFEATED/SKIPPED/CURRENT/UPCOMING); the row that is
-- CURRENT is the blind on deck (native names it "Select"), else blindSelect.onDeck; view.blindKey only when the view has no
-- blindSelect at all. States are copied verbatim from the rows (nothing is promoted to Select: native writes it from
-- blind_on_deck when it builds the select screen, UI_definitions.lua:1489). nil when no blind on deck can be named, and an
-- on-deck that is Defeated/Skipped is never returned.
--   CLASS: the mod answered "which blind is current" from a fallback key instead of the server's rows.
function FixScreenAll.native_blinds(view)
	if type(view) ~= "table" then return nil end
	local bs = type(view.blindSelect) == "table" and view.blindSelect or nil
	local rows = bs and { Small = bs.small, Big = bs.big, Boss = bs.boss } or {}
	local states, on_deck = {}, nil
	for _, name in ipairs({ "Small", "Big", "Boss" }) do
		local st = type(rows[name]) == "table" and NATIVE_STATE[rows[name].state] or nil
		states[name] = st or "Upcoming"
		if st == "Select" and not on_deck then on_deck = name end
	end
	if not on_deck and bs then on_deck = BLIND_NAME[bs.onDeck] end
	-- no blindSelect at all (an old view): blindKey is the only word there is
	if not on_deck and not bs then on_deck = BLIND_NAME[view.blindKey] end
	-- the blind on deck is never one the server says is beaten or skipped
	if not on_deck or states[on_deck] == "Defeated" or states[on_deck] == "Skipped" then return nil end
	return { on_deck = on_deck, states = states }
end

local PACK_SAY = "Reconnected while opening a pack. Finish the match from the server menu."
local RELINK_SAY = {
	ROUND_EVAL = "RECONNECTED AT THE CASH OUT - NOT SUPPORTED YET",
	BLIND_FAILED = "RECONNECTED AFTER A LOST BLIND - NOT SUPPORTED YET",
	RUN_WON = "THE RUN IS ALREADY OVER ON THE SERVER",
	RUN_LOST = "THE RUN IS ALREADY OVER ON THE SERVER",
}

-- The animation steps kinds, decided from the view alone. `scenes` is the set of registered reconnect scenes
-- (F.render_scene: kind -> function), passed by the caller so this stays pure; only the BLIND_SELECT pack case reads it.
--   select / blind  the native select screen / the native blind (unchanged)
--   shop            SHOP with no cash-out pending and no pack open
--   cashout         SHOP and (canSettleRound or canCashOut), no openPack
--   pack            openPack in SHOP; in BLIND_SELECT only when a `pack` scene exists (else today's `select`)
--   roundend        BLIND_FAILED
--   run_end         RUN_WON / RUN_LOST
--   block           anything the game cannot resume
-- The kinds cashout / pack / roundend / run_end carry `reason` and `say`: with no registered scene the caller falls back to the
-- legacy path (cashout -> the shop relink, the rest -> a block with that text).
-- lib/render/screen_areas.lua (pure), loaded on first use: through SMODS in the game, plain loadfile in a bare spec.
local screen_areas_mod
local function screen_areas()
	if not screen_areas_mod then
		local path = "lib/render/screen_areas.lua"
		if type(rawget(_G, "SMODS")) == "table" and SMODS.load_file then screen_areas_mod = assert(SMODS.load_file(path, "serverlatro"))()
		else screen_areas_mod = assert(loadfile(path))() end
	end
	return screen_areas_mod
end

function FixScreenAll.relink(view, scenes)
	if type(view) ~= "table" or view.phase == nil then
		return { kind = "block", reason = "no server view to relink to", say = "NOT SYNCED WITH THE SERVER YET" }
	end
	local phase = view.phase
	if phase == "BLIND_SELECT" or phase == "BLIND_ACTIVE" or phase == "PVP_PENDING" then
		local nb = FixScreenAll.native_blinds(view)
		if not nb then
			return { kind = "block", reason = "server view at " .. phase .. " names no blind", say = "NOT SYNCED WITH THE SERVER YET" }
		end
		if view.openPack ~= nil and phase ~= "BLIND_SELECT" then
			return { kind = "block", reason = "a pack is open mid-blind (not supported yet)", say = "RECONNECTED WITH A PACK OPEN - NOT SUPPORTED YET" }
		end
		if phase == "BLIND_SELECT" and view.openPack ~= nil and type(scenes) == "table" and scenes.pack ~= nil then
			return { kind = "pack", phase = phase, on_deck = nb.on_deck, states = nb.states,
				reason = "the server run is at the blind select with a pack open", say = PACK_SAY }
		end
		return { kind = (phase == "BLIND_SELECT") and "select" or "blind", phase = phase, on_deck = nb.on_deck, states = nb.states }
	end
	if phase == "SHOP" then
		-- decided from the view alone (never from native)
		local nb = FixScreenAll.native_blinds(view) -- the next blind's select tables; absent rows leave native's own
		if view.openPack ~= nil then
			return { kind = "pack", phase = phase, on_deck = nb and nb.on_deck, states = nb and nb.states,
				reason = "the server run is in the shop with a pack open (not supported)", say = PACK_SAY }
		end
		-- one predicate for "this SHOP view is a round-end view": the render screen area's (lib/render/screen_areas.lua), not a second flag list
		local kind = (screen_areas().phase_screen_area(view) == "roundend") and "cashout" or "shop"
		return { kind = kind, phase = phase, on_deck = nb and nb.on_deck, states = nb and nb.states,
			reason = kind == "cashout" and "the server run is at the cash out" or nil,
			say = kind == "cashout" and RELINK_SAY.ROUND_EVAL or nil }
	end
	if phase == "BLIND_FAILED" then
		return { kind = "roundend", phase = phase, reason = "the server run is at " .. phase .. ": relink not supported yet", say = RELINK_SAY.BLIND_FAILED }
	end
	if phase == "RUN_WON" or phase == "RUN_LOST" then
		return { kind = "run_end", phase = phase, reason = "the server run is at " .. phase .. ": relink not supported yet", say = RELINK_SAY[phase] }
	end
	return { kind = "block", reason = "the server run is at " .. tostring(phase) .. ": relink not supported yet",
		say = RELINK_SAY[phase] or "RECONNECTED IN A STATE THE GAME CANNOT RESUME YET" }
end

-- The native blind a relink enters (the select element's ref_table key): the server's boss / Nemesis, else Small / Big.
function FixScreenAll.blind_key(view)
	if type(view) ~= "table" then return nil end
	if view.inPvpBlind then return "bl_bbr_nemesis" end
	if view.blindKey == "SMALL" then return "bl_small" end
	if view.blindKey == "BIG" then return "bl_big" end
	return view.bossKey
end

return FixScreenAll
