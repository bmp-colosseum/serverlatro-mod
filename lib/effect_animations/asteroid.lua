-- Animation recipe for the Asteroid count in the Multiplayer rules: two moments on your own screen.
-- Plain data rows, no code that runs at load. The numbers come from the server.
--
-- Technical notes:
-- This is the animation for BMP 1.0.6's Asteroid count. The rows are calls to the mod library; nothing runs at load except locals
-- and the return.
--
-- Two moments on the OWNER's screen, both driven by the server's ASTEROIDS entry (amount = the change of the held count, toLevel = the
-- count after it). The numbers are the server's: nothing is read from the game and no BMP function is called.
--   use    (amount > 0): the Asteroid card's `use`, asteroid.lua:42-65 (A:).
--   launch (amount < 0): the first draw of a PvP blind, ui/game/game_state.lua:17-52 (GS:), ONE effect animation for all n held Asteroids.
-- The Nemesis side is NOT here: it is the ordinary level-up animation (effect_animations/level.lua) of the LEVELUP entry the server pushes
-- with the hand it picked (show_asteroid_hand_level_up, ui/game/functions.lua:455-485, then SMODS.upgrade_poker_hands -> level_up_hand
-- with card = nil).
-- The row values are the arguments BMP's own code passes; there is no constant of ours. The English text is BMP's localization
-- (localization/en-us.lua:1620-1621: k_asteroids = "Asteroids", k_amount_short = "Amt.").
--

local NAME, AMT = "Asteroids", "Amt."

-- the readout's close: one blank-out of the whole hand-text (A:61-64, GS:48-51)
local function reset_row(cite)
	return { game_call = "hand_text", config = { cue = "readout_close", delay = 0 },
		vals = { mult = 0, chips = 0, handname = "", level = "" }, cite = cite }
end

-- A:44-47 / GS:19-23: the same opening readout in both moments, `mult` = the count shown
local function open_row(count, cite)
	return { game_call = "hand_text", config = { cue = "readout_open", delay = 0.3 },
		vals = { handname = NAME, chips = AMT, mult = count }, cite = cite }
end

-- the use effect animation. A:52 reads PVP.GAME.asteroids when its event RUNS, and A:58 has already added the new one by then: the pitch is from `to`.
local use_rows = {
	{ game_call = "hand_text", config = { cue = "readout_open", delay = 0.3 },
		vals = { handname = NAME, chips = AMT, mult = "$ctx.ast.from" }, cite = "A:44-47" },
	{ game_call = "event", trigger = "after", delay = 0.2, cite = "A:48-56", rows = {
		{ game_call = "play_sound", cue = "asteroid", pitch = "$ctx.ast.pitch", cite = "A:52" },
		{ game_call = "juice_up", card = "$ctx.anchor", scale = 0.8, rot_amount = 0.5, cite = "A:53" },
	} },
	{ game_call = "hand_text", config = { delay = 0 }, vals = { mult = "+1", StatusText = true }, cite = "A:57" },
	{ game_call = "hand_text", config = { delay = 0 }, vals = { mult = "$ctx.ast.to" }, cite = "A:59" },
	{ game_call = "delay", 2.5, cite = "A:60" },
	reset_row("A:61-64"),
}

-- the launch effect animation for n held Asteroids (GS:17-52): delay 0.8, the readout at n, delay 0.6, then per Asteroid a sound at the count still
-- held (GS:27,30: perc = n - sent, read before the increment) and the readout one lower, delay 0.2 each; delay 0.7; the reset. The
-- broadcast event (GS:38-46) is the server's own launch: nothing to play.
local function launch_rows(n)
	local out = {
		{ game_call = "delay", 0.8, cite = "GS:18" },
		open_row(n, "GS:19-23"),
		{ game_call = "delay", 0.6, cite = "GS:24" },
	}
	for i = 1, n do
		local perc = n - (i - 1)
		out[#out + 1] = { game_call = "event", trigger = "immediate", cite = "GS:28-33", rows = {
			{ game_call = "play_sound", cue = "asteroid", pitch = 0.9 + perc / 10, cite = "GS:30" },
		} }
		out[#out + 1] = { game_call = "hand_text", config = { delay = 0 }, vals = { mult = n - i }, cite = "GS:35" }
		out[#out + 1] = { game_call = "delay", 0.2, cite = "GS:36" }
	end
	out[#out + 1] = { game_call = "delay", 0.7, cite = "GS:47" }
	out[#out + 1] = reset_row("GS:48-51")
	return out
end

-- Seconds of the SENDER's launch effect animation that pass before its broadcast event runs (GS:18-46): delay 0.8, the opening readout's 0.3, delay 0.6,
-- then 0.2 per Asteroid. The broadcast (GS:38-46) is queued AFTER all of these, so the Nemesis's delevel (action_handlers.lua:723-730) only
-- reaches the receiver once the sender's count has run down: n launched Asteroids -> the receiver waits this long before its first level-down.
local function lead_in(n)
	return 0.8 + 0.3 + 0.6 + 0.2 * n
end

-- The receiver's wait as a one-row text op (the player plays its rows like any other), n = the level-downs the push carries.
local function lead_op(n, fill)
	return { p = "text", asteroid = "lead", rows = fill({ { game_call = "delay", lead_in(n), cite = "GS:18-46" } }, {}, {}) }
end

-- The effect animation of one ASTEROIDS entry (use when the count rose, launch when it fell). ctx.anchor = the used card (use only).
local function build(entry, ctx, fill)
	local amount = tonumber(entry.amount) or 0
	if amount < 0 then return fill(launch_rows(-amount), entry, ctx) end
	if amount == 0 then return {} end
	local to = tonumber(entry.toLevel) or amount
	local scoped = setmetatable({ ast = { from = to - amount, to = to, pitch = 0.9 + to / 10 } }, { __index = ctx })
	return fill(use_rows, entry, scoped)
end

-- A planned asteroids op (p = "asteroids": from, to, anchor, launch) as rows; `fill` = the present.lua fill.
local function from_op(op, fill)
	if op.launch then return fill(launch_rows(op.launch), {}, {}) end
	local ctx = { anchor = op.anchor, ast = { from = op.from, to = op.to, pitch = 0.9 + op.to / 10 } }
	return fill(use_rows, {}, ctx)
end

return { rows = use_rows, use_rows = use_rows, launch_rows = launch_rows, lead_in = lead_in, lead_op = lead_op, build = build, from_op = from_op }
