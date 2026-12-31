-- The generic animation player: takes the server's list of what happened and plays it.
-- Planning is lib/animation_steps.lua; playing is lib/basic_animations.lua; this file runs them in order.
--
-- Technical notes:
-- The generic player of the server's steps (runner and entry point). The planner is lib/animation_steps.lua, the playing is
-- lib/basic_animations.lua.
--   M.animation_steps(stream, view, pre_view[, present]) -> ops, meta   Pure: plain data in, plain data out, no G. It reads only the
--       PRESENT table (generated wire_types.present, handed in through ctx.present or the 4th argument).
--   M.emit(ops)   the ONLY function that touches G: calls every op's primitive synchronously in op order (G.E_MANAGER is first-in
--       first-out and card_eval_status_text queues its own event at call time, so call order IS the ordering), then queues ONE drain
--       event (clear the active flag, apply the latest view once, log PLAYER_RESIDUAL rows).
-- The presentation holds no conditions: a step's Kind names a primitive row in PRESENT. The planner only resolves anchors (the copier if
-- there is one, else the source; card-phase entries anchor on cardId) and does bookkeeping (claimed uids, running dollars). The game's G
-- is a place to draw into, never an input to a decision.
-- Shape: `return function(S, F, ctx) ... return M end`; see lib/transport.lua for the conventions.
-- ONE module in three files, split by responsibility. This file is the entry and the RUNNER (the hold, M.emit, the resets, M.install);
-- it loads its two parts onto the same M, in this order:
--   lib/animation_steps.lua    the animation steps builder: the presentation data + M.animation_steps (pure)
--   lib/basic_animations.lua   the presentation primitives: the per-step animation functions M.emit calls (the half that touches G)
-- P is the parts' shared private table (never exported): each part publishes there the few locals another part reads.
--

return function(S, F, ctx) --@wrap
local log = ctx.log --@wrap
local M, P = {}, {} --@wrap
P.localize = function(k) return rawget(_G, "localize")(k) end -- the shell's hook point: the animation steps stays pure, vanilla's localize is handed in (Present.message_words)
ctx.load_lib("lib/animation_steps.lua")(S, F, ctx, M, P) --@wrap
ctx.load_lib("lib/basic_animations.lua")(S, F, ctx, M, P) --@wrap
local g, queue_event, BASIC_ANIMATION, release_dissolve_marks = P.g, P.queue_event, P.BASIC_ANIMATION, P.release_dissolve_marks --@wrap

-- Depth of streams being voiced: ++ per emit, -- per drain, 0 on re-auth / leave. Two overlapping streams keep the player active until
-- BOTH drains ran (module-private; read it through M.active()).
-- THE HOLD IS BOUNDED. The drain is what ends it, and a drain can be lost (G.E_MANAGER:clear_queue in start_run / go_to_menu /
-- delete_run drops every event without no_delete; a match adoption calls G.FUNCS.start_run while online). Three guards: the drain
-- event is no_delete; an EPOCH stamps every emit so a reset (start_run, leave, re-auth, the cap) retires the drains of earlier
-- emits instead of letting them decrement a newer stream's depth; and the hold itself has a NO-PROGRESS watchdog on game time
-- (G.TIMERS.TOTAL: it stops while the game is paused): HELD_SINCE is stamped at the emit and refreshed each time one of the
-- player's effect animations runs, and active() force-releases the hold after HOLD_CAP seconds with no effect animation, logging PLAYER_HOLD_RELEASED.
-- A drain the cap retired still applies the view when it finally runs (CAPPED), so the HUD is never left stale.
local DEPTH, EPOCH, HELD_SINCE = 0, 0, nil
local queue_place = ctx.load_lib("lib/queue_place.lua")
local DRAIN, DRAIN_PLACE = nil, nil -- the newest emit's drain event, and how many events stood ahead of it when the watchdog last looked
local CAPPED = {} -- epochs retired by the cap whose drain still owes one apply_view
M.HOLD_CAP = 10 -- seconds of game time one hold may last with no effect animation progress
local function real_now()
	local G = g()
	if G and G.TIMERS and G.TIMERS.TOTAL then return G.TIMERS.TOTAL end
	local lv = rawget(_G, "love")
	if type(lv) == "table" and type(lv.timer) == "table" and lv.timer.getTime then return lv.timer.getTime() end
	return os.clock()
end
local CLOCK = real_now
function M.set_clock(fn) CLOCK = fn or real_now end -- spec hook point: an injected clock

local function release_hold(why)
	CAPPED[EPOCH] = true
	DEPTH, HELD_SINCE = 0, nil
	EPOCH = EPOCH + 1
	log.warn("PLAYER_HOLD_RELEASED " .. tostring(why))
end

function M.active()
	if DEPTH <= 0 then return false end
	if HELD_SINCE ~= nil and CLOCK() - HELD_SINCE > M.HOLD_CAP then
		-- a long count-up is mostly the game's own events, which refresh nothing: the drain moving up its queue is the progress. Only a drain that is
		-- gone, or has not moved for a whole cap (a stuck queue), releases the hold.
		--   CLASS: a time guess answering "is it still playing?" when the queue holds the answer.
		local place = queue_place(DRAIN)
		if place ~= nil and place ~= DRAIN_PLACE then
			HELD_SINCE, DRAIN_PLACE = CLOCK(), place
			return true
		end
		release_hold("no effect animation progress for " .. tostring(M.HOLD_CAP) .. "s: the drain never ran")
		return false
	end
	return true
end

-- True when the generated presentation table is loaded: without it every Kind animation step lists as unknown, so the player voices nothing and
-- the native held voices must stay (lib/hooks/consumables.lua asks).
function M.has_present() local PRESENT = P.present(); return type(PRESENT) == "table" and type(PRESENT.kind) == "table" end

-- Every event the player has queued is tagged; drop them (re-auth, leave). Never touches an untagged native event.
local function drop_tagged()
	local G = g()
	local qs = G and G.E_MANAGER and G.E_MANAGER.queues
	local dropped = 0
	if type(qs) ~= "table" then return 0 end
	for _, q in pairs(qs) do
		if type(q) == "table" then
			for i = #q, 1, -1 do
				if type(q[i]) == "table" and (q[i].slatro_player or q[i].slatro_tag == "player") then table.remove(q, i); dropped = dropped + 1 end
			end
		end
	end
	return dropped
end
M.drop_tagged = drop_tagged

-- Mark every event a primitive queued behind our back (card_eval_status_text, ease_dollars, ...) as the player's, at call time.
-- Events those natives queue LATER from inside their own event funcs (attention_text popups, sounds) are not tagged: they are
-- cosmetic game call events that only exist once their parent ran, so a re-auth that dropped the parent never sees them.
local function snapshot()
	local G, snap = g(), {}
	local qs = G and G.E_MANAGER and G.E_MANAGER.queues
	if type(qs) == "table" then for name, q in pairs(qs) do if type(q) == "table" then snap[name] = #q end end end
	return snap
end
local function tag_new(snap)
	local G = g()
	local qs = G and G.E_MANAGER and G.E_MANAGER.queues
	if type(qs) ~= "table" then return end
	for name, q in pairs(qs) do
		if type(q) == "table" then
			for i = (snap[name] or 0) + 1, #q do
				local ev = q[i]
				if type(ev) == "table" then
					ev.slatro_player = true
					-- progress: each effect_animation, as it runs, refreshes the no-progress watchdog (of the epoch it was queued in)
					if type(ev.func) == "function" and not ev.slatro_effect_animation then
						ev.slatro_effect_animation = true
						local f, epoch = ev.func, EPOCH
						ev.func = function(...)
							if epoch == EPOCH and DEPTH > 0 then HELD_SINCE = CLOCK() end
							return f(...)
						end
					end
				end
			end
		end
	end
end

-- The pitch / volume a style sound is heard with: the style's own, else a popup's pitch from the op's running percent (CE:892).
local function sound_args(style, op)
	local pitch = style.pitch
	if pitch == nil and style.popup_pitch and op.pct ~= nil then pitch = 0.8 + op.pct * 0.2 end
	return style.name, pitch, style.volume
end

-- voice_cue(kind) -> the STYLE.opp_cue entry of the kind (nil when the style names none). The same sound owner for a SERVER EVENT with no
-- visual of its own (the opponent skipped / lost a life): plays the entry's sounds, each as its style says, now. The server decides that it
-- happened; nothing here compares numbers. The caller reads the entry's other fields (juice, after_hand), never the kind.
function M.cue_of(kind)
	local cue = P.CV.STYLE.opp_cue and P.CV.STYLE.opp_cue[kind]
	if type(cue) ~= "table" or type(cue.sounds) ~= "table" then return nil end
	return cue
end

function M.voice_cue(kind)
	local cue = M.cue_of(kind)
	if not cue then return nil end
	for _, key in ipairs(cue.sounds) do
		local style = P.CV.STYLE.sound[key]
		if style then P.sound(sound_args(style, {})) end
	end
	return cue
end

-- voice(key) -> true when played: a STYLE.sound entry heard NOW, for a moment of the game that has no step (the Skip press, which the owner
-- voices in every server run, at the press; vanilla's own generic1 sits inside `if _tag` and is off at its source). Same entry, same pitch / volume as a step's. A key no entry has is not heard.
function M.voice(key)
	local style = P.CV.sound_of(key)
	if style == nil then return false end
	P.sound(sound_args(style, {}))
	return true
end

-- The ONE sound owner. Plays `op.sound` as its STYLE says (CV.sound_of), in the event of the visual the op just queued (`snap` = the queues
-- before the op): the op's first new event plays it first thing, at most once however often the event's func runs again (a step entry plays
-- its sound once). An op that queued no event of its own gets one `immediate` event for the sound. Pitch and volume always pass through.
-- P.sound(code, pitch, volume): the module family's one play_sound call for a step's style sound and a BARE SPEC's play_sound row; in game a recipe row's sound is played by the bootstrap adapter F.game_call.play_sound (serverlatro.lua, on the guard's ALLOW list).
function P.sound(code, pitch, volume)
	local ps = rawget(_G, "play_sound")
	if ps then ps(code, pitch, volume) end
end

local function voice_with(snap, op, refused)
	local Event, G = rawget(_G, "Event"), g()
	if not (Event and G and G.E_MANAGER) then return end
	local style = P.CV.sound_of(op.sound)
	if style == nil then return end -- a step names a STYLE.sound key; one no entry has is not heard
	local function play()
		P.sound(sound_args(style, op))
	end
	local qs, first = G.E_MANAGER.queues, nil
	if type(qs) == "table" then
		local names = {}
		for name in pairs(qs) do names[#names + 1] = name end
		table.sort(names)
		for _, name in ipairs(names) do
			local q = qs[name]
			if type(q) == "table" and #q > (snap[name] or 0) then
				local ev = q[(snap[name] or 0) + 1]
				if type(ev) == "table" and type(ev.func) == "function" then first = ev; break end
			end
		end
	end
	if first == nil then
		if refused then return end -- no visual queued and the op said it showed nothing: no sound with nothing on screen
		queue_event(Event({ trigger = "immediate", func = function() play(); return true end }))
		return
	end
	local f, played = first.func, false
	first.func = function(...)
		if not played then played = true; play() end
		return f(...)
	end
end

function M.emit(ops, opts)
	local no_apply = type(opts) == "table" and opts.no_apply == true -- the caller applies the view itself (a pack pick)
	local residuals, n = {}, 0
	-- opts.slice: one run of a stream whose other effect animations the game's own function queues around it (a played hand: the proxy raises each site
	-- from inside G.FUNCS.evaluate_play). Its ops queue exactly as any emit's; the hold and the ONE drain belong to the emit that closes
	-- the stream (the caller's last, plain emit), so a slice takes no depth and queues no drain.
	local slice = type(opts) == "table" and opts.slice == true
	if not slice then
		DEPTH = DEPTH + 1
		HELD_SINCE = CLOCK()
	end
	local epoch = EPOCH
	-- a Tarot's hand-card conversions voice as ONE cadence (all flips, then all conversions, then all flips back): the tagged
	-- restamps collapse into one batch op at the first one's place
	local seq, batch, dbatch = {}, nil, {}
	for _, op in ipairs(ops or {}) do
		if op.p == "restamp" and op.tarot then
			if batch == nil then batch = {}; seq[#seq + 1] = { p = "restamp", batch = batch, entry = op.entry } end
			batch[#batch + 1] = op
		elseif op.p == "dissolve" and op.use_destroy then
			-- a consumable's destroys leave together in one event (dissolve_batch)
			local db = dbatch[op.use_destroy] -- one batch per source: the cadence (delay / silent) is the source's own
			if db == nil then db = {}; dbatch[op.use_destroy] = db; seq[#seq + 1] = { p = "dissolve", batch = db } end
			db[#db + 1] = op
		else
			seq[#seq + 1] = op
		end
	end
	for _, op in ipairs(seq) do
		if op.p == "residual" then
			residuals[#residuals + 1] = op
		elseif op.after_deal and F.render.renderer.defer_after_deal(op) then
			n = n + 1 -- queued behind the opening deal (the renderer emits it when the deal's last card has landed)
		elseif op.p == "none" and op.hold then
			local Event, G, dl = rawget(_G, "Event"), g(), rawget(_G, "delay")
			if Event and G and G.E_MANAGER and dl then dl(op.hold) end
		else
			local fn = BASIC_ANIMATION[op.p]
			if fn then
				local snap = snapshot()
				local ok, err = pcall(fn, op)
				local refused = (not ok) or err == false -- the op threw, or answered false: it showed nothing, so it has no sound to fall back on
				-- a row's sound is heard through its STYLE (present_style STYLE.sound) INSIDE the event of the visual it belongs to: the op's
				-- own first event plays it as it starts, once per step. Not played here when vanilla's own popup already plays it: a numeric
				-- text effect animation (card_eval_status_text plays that type's own sound) or a popup carrying the style sound itself (sound_native).
				local native_sound = (op.p == "text" and op.msg == nil) or op.sound_native ~= nil
				if op.sound ~= nil and not native_sound then voice_with(snap, op, refused) end
				tag_new(snap)
				if ok then n = n + 1 else log.warn("PLAYER op " .. tostring(op.p) .. " failed: " .. tostring(err)) end
			else
				log.warn("PLAYER unknown primitive " .. tostring(op.p))
			end
		end
	end
	-- opts.tail: the caller's own queued effect animations that vanilla runs right behind the stream's ops (a discard's pile trip and ease_discard,
	-- state_events.lua:420-436); they queue BEHIND the last op and AHEAD of the drain, so the drain's hand-off frame never sits between them
	if type(opts) == "table" and type(opts.tail) == "function" then
		local ok, err = pcall(opts.tail)
		if not ok then log.warn("PLAYER tail failed: " .. tostring(err)) end
	end
	if slice then
		for _, r in ipairs(residuals) do
			log.info("PLAYER_RESIDUAL " .. tostring(r.row) .. " " .. tostring(r.detail) .. (r.expected ~= nil and (" expected=" .. tostring(r.expected) .. " got=" .. tostring(r.got)) or ""))
		end
		return n
	end
	local function drain()
		for _, r in ipairs(residuals) do
			log.info("PLAYER_RESIDUAL " .. tostring(r.row) .. " " .. tostring(r.detail) .. (r.expected ~= nil and (" expected=" .. tostring(r.expected) .. " got=" .. tostring(r.got)) or ""))
		end
		-- a drain of a retired epoch (a reset or the cap ran since its emit) must not touch the newer streams' depth or apply early
		if epoch ~= EPOCH then
			-- retired by the cap (not by a run start / leave): nothing else will apply the view, so apply it now unless a newer
			-- stream is voicing (its own drain applies)
			if CAPPED[epoch] then
				CAPPED[epoch] = nil
				if not no_apply and not M.active() and S.VIEW then F.apply_view(S.VIEW) end
			end
			return true
		end
		DEPTH = math.max(0, DEPTH - 1)
		if DEPTH == 0 then HELD_SINCE = nil end
		if not no_apply and F.apply_view and S.VIEW then F.apply_view(S.VIEW) end
		return true
	end
	local G, Event = g(), rawget(_G, "Event")
	if Event and G and G.E_MANAGER then
		-- no_delete: clear_queue (start_run / go_to_menu / delete_run) keeps it, so the hold always ends
		-- The drain is a BLOCKING event by default: a blocking event holds the rest of its pass even when complete (engine/event.lua:185), so
		-- it is one hand-off frame between the stream and whatever queues behind it. Scoring / discard streams are calibrated on that
		-- frame (cue8 timelines). opts.no_handoff (the round end: vanilla's end_round queues its sweeps straight behind the held pass with
		-- no such frame; a consumable use: vanilla's tail sits straight behind the effect body's events) makes it NON-blocking: it still waits behind every blocking event above (blockable) and costs nothing.
		DRAIN = Event({ trigger = "immediate", blocking = not (type(opts) == "table" and opts.no_handoff == true), no_delete = true, func = drain })
		queue_event(DRAIN)
		DRAIN_PLACE = queue_place(DRAIN) -- the drain is the LAST op: behind every event above
	else
		drain()
	end
	return n
end

-- Re-auth / leave: the player keeps no queue of its own; its tagged events go and the view snaps (apply_view on the next reply).
function M.reauth()
	local dropped = drop_tagged()
	release_dissolve_marks()
	DEPTH, HELD_SINCE = 0, nil
	EPOCH = EPOCH + 1
	P.reset_creates()
	return dropped
end

-- Modules that hold per-run state register a reset here; it runs at every native run start (scoring's P3_MARKS).
local RUN_START_HOOKS = {}
function M.on_run_start(fn) RUN_START_HOOKS[#RUN_START_HOOKS + 1] = fn end

-- A native run start (G.FUNCS.start_run: the New Run button, a match adoption) ends whatever the player was voicing: its drain would
-- run late in a different game. Retire the hold now; the drain (no_delete) then finds a newer epoch and does nothing.
local function reset_for_run_start()
	if DEPTH > 0 then log.info("PLAYER hold reset by a native run start (depth " .. DEPTH .. ")") end
	DEPTH, HELD_SINCE = 0, nil
	EPOCH = EPOCH + 1
	P.reset_creates()
	release_dissolve_marks()
	for i, fn in ipairs(RUN_START_HOOKS) do
		local pok, err = pcall(fn)
		if not pok then log.warn("PLAYER on_run_start[" .. i .. "] failed: " .. tostring(err)) end
	end
end
M.reset_for_run_start = reset_for_run_start
if ctx.on_leave then ctx.on_leave(function() M.reauth(); P.clear_carry() end) end
if ctx.on_reauth then ctx.on_reauth(function() M.reauth() end) end

-- Frame-200 install: the mod-owned message strings (present.loc) go into the native dictionary. Skips cleanly when the
-- generated table has no `present` yet.
function M.install()
	local G = g()
	-- the one wrap: every native run start (Game:start_run is run.lua's, and runs behind this one's event) retires the hold. Not a
	-- ServerDriven: it switches off and feeds nothing, it only resets the player's own depth.
	-- A add-on of BB.funcs_start_run (lovely/menu.toml menu.funcs_start_run, the header gate of G.FUNCS.start_run, offline): the reset runs,
	-- then BB.PASS lets vanilla's start_run body follow.
	if BB and BB.round_add_on then
		BB.round_add_on("funcs_start_run", function()
			reset_for_run_start()
			return BB.PASS
		end)
	end
	local PRESENT = P.present()
	local loc = PRESENT and PRESENT.loc
	if type(loc) ~= "table" then return false end
	if not (G and G.localization and G.localization.misc) then return false end
	local dict = G.localization.misc.dictionary
	if type(dict) ~= "table" then dict = {}; G.localization.misc.dictionary = dict end
	for k, v in pairs(loc) do dict[k] = v end
	return true
end

return M
end --@wrap
