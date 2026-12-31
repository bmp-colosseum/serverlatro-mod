-- A registry of which pieces of game state the server provides, and which game function each one replaces or feeds.
-- Four kinds are listed below. Anything the server does not supply falls back to the game's own behaviour.
--
-- Technical notes:
-- The registry of which pieces of game state are driven from the server, and at which native hook point. Four kinds, matching how every
-- working override behaves:
--
--   generator         - wraps a native function that RETURNS generated content; the feeder returns the server value or nil, and nil
--                       ALWAYS falls through to the game (never worse).
--   write_server_value - writes server truth into native tables at defined moments, BEFORE the game reads them (idempotent; safe from
--                       apply_view / per-tick wraps).
--   prime             - just-in-time change to native objects about to be consumed (deck-end draws).
--   turned_off        - a native AUTONOMOUS mutator disabled while online (the server owns that state; a hit = one blocked native
--                       change). The "lobotomy" half of the projection.
--
-- The registry itself is pure Lua (no G, no socket, no SMODS) so the headless specs load it directly. Install closures live with the
-- mod (they close over its locals - ONLINE/VIEW/etc); this module owns registration, one uniform pcall'd install, the hit/miss counters,
-- and the coverage report. Feeders call ServerDriven.hit(name) when they served the server's value and ServerDriven.miss(name) when they
-- fell through to the game while online - so "is everything actually server-driven?" is one dev-log table, not archaeology.
--

-- The MISS VALUE contract (a generator's answer when the server has none while online). A generator never lets native's own roll stand
-- on a miss (that is the "native decides, the mod overwrites" class, spec test/no_native_swap_spec.lua): it registers a `miss_value`
-- (a plain value, or a function that receives the native call's arguments) and a miss site answers `ServerDriven.miss_answer(name, ...)`.
-- The registry counts the miss, logs one DIVERGENCE line and hands back the registered value, which must be render-safe (never nil where
-- native then multiplies or indexes it).

local function no_log() end

local ServerDriven = {
	registry = {},   -- name -> { kind, target, desc, installed, miss_value }
	order = {},      -- registration order (stable report)
	counters = {},   -- name -> { hits, misses }
	-- The logger of miss_answer's DIVERGENCE line: a no-op until the mod hands one in. install_all / install_pending adopt the log
	-- they are given (the mod passes F.logln); a spec or a caller may also assign ServerDriven.log directly.
	log = no_log,
}

local KINDS = { generator = true, write_server_value = true, prime = true, turned_off = true }

-- Register a source. spec = { kind = "generator"|"write_server_value"|"prime"|"turned_off", target = "<native symbol>",
-- desc = "...", install = fn|nil, miss_value = <value>|fn(...)|nil } - install is optional: generators wrap natives at install
-- time; level_writes/primes usually register for coverage only (their bodies run at call moments). miss_value is what
-- ServerDriven.miss_answer returns for this source (a function is called with the native call's arguments); nil = none registered
-- (false IS a registrable value: "nothing").
function ServerDriven.register(name, spec)
	if not (name and spec and KINDS[spec.kind]) then
		error("ServerDriven.register: bad spec for " .. tostring(name))
	end
	if not ServerDriven.registry[name] then ServerDriven.order[#ServerDriven.order + 1] = name end
	ServerDriven.registry[name] = {
		kind = spec.kind, target = spec.target or "?", desc = spec.desc or "",
		install = spec.install, installed = false, miss_value = spec.miss_value,
	}
	ServerDriven.counters[name] = ServerDriven.counters[name] or { hits = 0, misses = 0 }
end

-- Install every registered source that has an install closure. Each is pcall'd: one broken wrap
-- must never take down the rest (the native fallback is "that source stays native").
function ServerDriven.install_all(log)
	if log and ServerDriven.log == no_log then ServerDriven.log = log end
	for _, name in ipairs(ServerDriven.order) do
		local s = ServerDriven.registry[name]
		s.tried = true
		if s.install then
			local ok, err = pcall(s.install)
			s.installed = ok
			if not ok and log then log("source '" .. name .. "' install FAILED: " .. tostring(err)) end
		else
			s.installed = true -- coverage-only registration (body runs at its call moments)
		end
	end
end

-- Install the sources registered AFTER install_all ran (the render modules register theirs at their own install, which is
-- later): only a source with no verdict yet is touched, so nothing installs twice.
function ServerDriven.install_pending(log)
	if log and ServerDriven.log == no_log then ServerDriven.log = log end
	for _, name in ipairs(ServerDriven.order) do
		local s = ServerDriven.registry[name]
		if not s.tried then
			s.tried = true
			if s.install then
				local ok, err = pcall(s.install)
				s.installed = ok
				if not ok and log then log("source '" .. name .. "' install FAILED: " .. tostring(err)) end
			else
				s.installed = true
			end
		end
	end
end

function ServerDriven.hit(name)
	local c = ServerDriven.counters[name]
	if c then c.hits = c.hits + 1 end
end

function ServerDriven.miss(name)
	local c = ServerDriven.counters[name]
	if c then c.misses = c.misses + 1 end
end

-- A miss that is ANSWERED: counts the miss exactly as ServerDriven.miss(name) does, logs ONE line starting `DIVERGENCE` that names the
-- source, and returns the source's registered miss_value (a function miss_value is called with the native call's arguments `...`;
-- if it raises, that is logged in the same one line and the answer is as if none were registered).
-- Returns TWO values:
--   value, true    a miss_value is registered: `value` is its answer (a plain value, or the function's first result; false and nil
--                  are legal answers when registered)
--   nil, false     no miss_value is registered for `name` (or the name is unknown): the caller knows it has no answer of its own,
--                  as opposed to a registered answer that happens to be nil
function ServerDriven.miss_answer(name, ...)
	ServerDriven.miss(name)
	local s = ServerDriven.registry[name]
	local mv = s and s.miss_value
	local value, answered, note = nil, false, "no miss_value registered"
	if mv ~= nil then
		if type(mv) == "function" then
			local ran, res = pcall(mv, ...)
			if ran then value, answered, note = res, true, "answered with the registered miss value"
			else note = "the miss_value function raised: " .. tostring(res) end
		else
			value, answered, note = mv, true, "answered with the registered miss value"
		end
	end
	ServerDriven.log("DIVERGENCE " .. tostring(name) .. ": the server had no value while online; " .. note)
	return value, answered
end

-- The coverage table, one line per source: kind, native target, hits (server-served) and misses
-- (fell through to native WHILE ONLINE - anything nonzero deserves an explanation).
function ServerDriven.report()
	local lines = {}
	for _, name in ipairs(ServerDriven.order) do
		local s, c = ServerDriven.registry[name], ServerDriven.counters[name]
		lines[#lines + 1] = string.format("%-18s %-9s %-28s hits=%-5d misses=%-4d%s",
			name, s.kind, s.target, c.hits, c.misses, s.installed and "" or "  [INSTALL FAILED]")
	end
	return lines
end

-- Spec helper: reset counters/installed flags between test sections.
function ServerDriven.reset()
	for name in pairs(ServerDriven.counters) do ServerDriven.counters[name] = { hits = 0, misses = 0 } end
end

return ServerDriven
