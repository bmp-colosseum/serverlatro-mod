-- Serverlatro: Balatro draws; the server owns the cards, the RNG and the scoring.
-- This file is only the bootstrap (libs, generated content, state table S, function table F, logging, module loading, install_hooks,
-- the test hook_point, the frame hook); its one-shot setup chunks live in lib/boot/ (called once, with explicit arguments). Native sites are gated by lovely patches (lovely/*.toml); lib/render builds every scene from the view.
-- If the server is unreachable it shows a loud on-screen "NOT CONNECTED" warning (never a fake vanilla blind).

-- JSON: SMODS bundles rxi json (require"json"). Server lines are decoded through it instead of regex-scraped.
local ok_json, json = pcall(require, "json")
if not ok_json then json = nil end
-- Pure messages helpers (view_of + card/edition/pack key mappers), shared verbatim with the standalone parser
-- spec (test/parsers_spec.lua). The structured parse add-on lives there now; the mod decodes + reads it.
local messages = assert(SMODS.load_file("lib/messages.lua", "serverlatro"))()
-- The server-driven registry: every hook point where native state is driven FROM THE SERVER registers
-- here (generator/write_server_value/prime/turned_off), with hit/miss counters -> ServerDriven.report() is the coverage table.
local ServerDriven = assert(SMODS.load_file("lib/server_driven.lua", "serverlatro"))()
-- Connection health: heartbeat / reconnect timing + "what went wrong" wording. Pure decisions only.
local Link = assert(SMODS.load_file("lib/link.lua", "serverlatro"))()
-- native action x server phase -> ok | action | block: the full screen fix safety net's decision core.
local FixScreenAll = assert(SMODS.load_file("lib/fix_screen_all.lua", "serverlatro"))()
-- Where the messages/action logs go (lib/logdir.lua): SLATRO_LOG_DIR override, else the repo build/ dir
-- derived from the mod's own (junction-resolved) path. nil = no file logging.
local LogDir = assert(SMODS.load_file("lib/logdir.lua", "serverlatro"))()
local LogFile = assert(SMODS.load_file("lib/logfile.lua", "serverlatro"))()
-- Log level / redaction / API summary decisions (lib/logcfg.lua), pure.
local Logcfg = assert(SMODS.load_file("lib/logcfg.lua", "serverlatro"))()

-- GENERATED CONTENT ADD-ON (G1): the server's content, code-generated to generated/content.lua by
-- `./gradlew generateContent` (single source of truth -- same pipeline as the TS client lib).
-- Registration happens NOW, at mod load (SMODS contract). Every joker is registered FRESH under the
-- server's own key (j_srv_<suffix>) -- nothing reuses a vanilla id, so every G.P_CENTERS[key]
-- lookup resolves the messages key directly. Art is linked, never shipped: a vanilla joker points at the
-- vanilla "Joker" atlas cell the generated content carries (ax/ay); the 9 BMP jokers wear their bundled PNGs.
local S -- the shared session state; assigned below, forward-declared so the joker loc_vars closures read it live
-- The ONE content store (lib/content_store.lua): the single reader of the generated file (this closure is the only place that
-- names it); every consumer reads the store through ctx.content. Booted here, at mod load, for the registrations below.
local ContentStore = assert(SMODS.load_file("lib/content_store.lua", "serverlatro"))()
local JokerSpec = assert(SMODS.load_file("lib/joker_spec.lua", "serverlatro"))()
local RenderTwin = assert(SMODS.load_file("lib/looks_like.lua", "serverlatro"))() -- what a j_srv_* looks-like copy draws as (the vanilla name its draw branches key on)
local content = ContentStore.new({ messages = messages,
	load_boot = function() return assert(SMODS.load_file("generated/content.lua", "serverlatro"))() end })
-- ART: the 9 MP-exclusive jokers ARE BMP's jokers, so they wear BMP's own sprites -- one bundled
-- 71x95 PNG per joker (assets/{1x,2x}/j_<bmp name>.png, see assets/NOTICE.md), registered as a
-- one-cell atlas each, exactly as BMP registers them. Art is a RENDER concern and the PNGs are mod
-- assets, so this table lives HERE, not in the generated content (same rule as MP_STAKE_ART).
-- Keyed by OUR messages key (the server's) -> BMP's png basename. Atlases are registered with
-- prefix_config = false because the jokers reference them with prefix_config = false too: SMODS only
-- prefixes the `atlas` field on an object whose own prefix_config is on, so a default-prefixed atlas
-- key would never match an unprefixed reference.
local MP_JOKER_ART = {
	j_srv_conjoined        = "j_conjoined_joker.png",
	j_srv_defensive_joker  = "j_defensive_joker.png",
	j_srv_lets_go_gambling = "j_lets_go_gambling.png",
	j_srv_pacifist         = "j_pacifist.png",
	j_srv_penny_pincher    = "j_penny_pincher.png",
	j_srv_pizza            = "j_pizza.png",
	j_srv_skip_off         = "j_skip_off.png",
	j_srv_speedrun         = "j_speedrun.png",
	j_srv_taxes            = "j_taxes.png",
}
local REG = assert(SMODS.load_file("lib/boot/content_register.lua", "serverlatro"))()(SMODS, { messages = messages, content = content, joker_spec = JokerSpec, joker_art = MP_JOKER_ART,
	state = function() return S end, -- S is assigned below; read per call
	load_file = function(path) return assert(SMODS.load_file(path, "serverlatro")) end })
local GEN_COUNTS, TEXT_FAILED = REG.gen_counts, REG.text_failed

-- All shared session state lives on ONE table S (lib/state.lua: State.new(), every field documented
-- there) and every cross-section function on ONE table F, so a section of this file can move to its own
-- module without capturing a local of this chunk. S.X is always read live (never aliased into a local).
local State = assert(SMODS.load_file("lib/state.lua", "serverlatro"))()
S = State.new()
local F = {}
-- BOOT: where the mod's start-up time goes. F.boot_mark(name) charges the wall time since the previous mark to `name`; the list is logged
-- once, when install_hooks finishes ("startup phases ms: ..."). os.clock is wall time on Windows; elsewhere it is CPU time, still a cost.
-- Fields of F, not chunk locals: two more locals in this chunk made test/bb_round_spec.lua (5) measure 1.1 KB on the apply_to_run gate.
F.BOOT = { last = os.clock(), parts = {} }
function F.boot_mark(name)
	local t = os.clock()
	F.BOOT.parts[#F.BOOT.parts + 1] = string.format("%s=%.0f", name, (t - F.BOOT.last) * 1000)
	F.BOOT.last = t
end
-- BB: the ONE global the lovely patches (lovely/core.toml) call into: BB.tick (its own line in Game:update, before the event manager call), BB.tag_event (top of
-- EventManager:add_event). BB.online is a function reading S.ONLINE live, never a mirrored copy.
BB = {}
assert(SMODS.load_file("lib/boot/bb.lua", "serverlatro"))()(S, F, ServerDriven) -- fills BB: session answers, To Do gate, round dispatcher

-- F is the one table every cross-section function hangs off (it also carries the former FIX helpers, which
-- existed to keep install_hooks under LuaJIT's 60-upvalue cap). F.native_add_tag is the REAL add_tag,
-- captured by the tags.native_add switch off at install; the tag renderer (F.fix_screen_tags_to_server)
-- must call it, not the switched off global.

-- Config (SMODS standard, persisted across launches by SMODS; defaults in config.lua).
function F.cfg()
	local m = SMODS and SMODS.Mods and SMODS.Mods["serverlatro"]
	return (m and m.config) or { username = "", host = "127.0.0.1", http_port = 28788, tcp_port = 28789, game_port = 28790 }
end

-- Persist the mod config now (config/serverlatro.jkr: Steamodded names it after the mod id): the name and the resume marker must survive a
-- crash, not only a clean quit. Best effort; SMODS also saves everything on exit.
function F.save_cfg()
	local m = SMODS and SMODS.Mods and SMODS.Mods["serverlatro"]
	if m and type(SMODS.save_mod_config) == "function" then return SMODS.save_mod_config(m) end
end

-- The second window of a replay (lib/watch_launch.lua): started with SRVLATRO_VIEWER=1 and a seat ticket in the environment. Read ONCE here,
-- before the log files are opened (the viewer logs into its own folder), and the ticket is cleared from the environment at once.
F.viewer_boot = { on = false }
local VIEWER_ENV_STUCK = false -- a replay window whose ticket could not be cleared from the environment (logged once the log exists)
do
	local okv, WL = pcall(function() return assert(SMODS.load_file("lib/watch_launch.lua", "serverlatro"))() end)
	if okv and type(WL) == "table" then
		local v = WL.boot(os.getenv, function() return love.filesystem.getSaveDirectory() end)
		if v.on then
			if v.log_dir then rawset(_G, "SLATRO_LOG_DIR", v.log_dir) end
			local sys = WL.system(love.system.getOS())
			if sys then pcall(sys.clear_env, { WL.TICKET_VAR }) end
			if v.wrong_save then love.event.quit() end -- never play on the player's own save
			VIEWER_ENV_STUCK = os.getenv(WL.TICKET_VAR) ~= nil
		end
		F.viewer_boot = v
	end
end

-- Leveled logging (append-based, so nothing is lost across a long session): INFO is a concise trail of
-- every game action; DEBUG is INFO plus the raw messages JSON + fix the screen internals. Both truncated at mod load.
-- Directory: _G.SLATRO_LOG_DIR (set BEFORE this file loads; the specs do), else build/ of the repo this
-- mod is installed from. A SLATRO_TEST load (specs, headless harness) with no override logs nowhere, so
-- test runs can never truncate a real play session's logs.
local LOG_DIR, LOG_KIND -- LOG_KIND: "override" | "repo" | "mod" | nil (lib/logdir.lua)
do
	local ok_dir, dir, kind = pcall(function()
		local mod = (SMODS and SMODS.current_mod) or (SMODS and SMODS.Mods and SMODS.Mods["serverlatro"]) or {}
		return LogDir.resolve({ override = rawget(_G, "SLATRO_LOG_DIR"), test_mode = rawget(_G, "SLATRO_TEST") and true,
			mod_path = mod.path,
			real_path = LogDir.win_real_path, can_write = LogDir.can_write })
	end)
	if ok_dir and type(dir) == "string" then LOG_DIR, LOG_KIND = dir, kind end
end
-- Log level, decided ONCE at load: env SLATRO_LOG_LEVEL=debug|info|off overrides config.lua's log_level, which overrides the
-- default: "info" for a shipped copy (the mod folder is a plain copy: a player's install), "debug" (every API request and
-- response in the debug log) when the logs go to a repo's build/ dir or to SLATRO_LOG_DIR (the dev junction install, the
-- sandboxed captures, the specs and the headless harness: the tooling reads the messages log). F.LOG_LEVEL / F.LOG_LEVEL_SOURCE
-- are read-only after this. SLATRO_LOG_TRACE=1 additionally lets the debug traces append Lua tracebacks (off in normal play).
do
	local cfg_level
	pcall(function() cfg_level = F.cfg().log_level end)
	local shipped = LOG_KIND == "mod" or (LOG_KIND == nil and not rawget(_G, "SLATRO_TEST"))
	local level, source = Logcfg.resolve(os.getenv("SLATRO_LOG_LEVEL"), cfg_level, shipped)
	F.LOG_LEVEL = level
	F.LOG_LEVEL_SOURCE = source
	F.TRACE_STACKS = os.getenv("SLATRO_LOG_TRACE") == "1"
end

local LOG_INFO  = LOG_DIR and (LOG_DIR .. "/serverlatro.info.log") or nil
local LOG_DEBUG = LOG_DIR and (LOG_DIR .. "/serverlatro.debug.log") or nil
-- One open handle per log file, written out on a cadence (lib/logfile.lua): a line never opens or closes a file on the game's
-- thread. A test-mode load writes every line through at once (the specs read the file right after the call).
local LOG_WRITER = LogFile.new({ clock = function() local lt = rawget(_G, "love") and love.timer; return lt and lt.getTime and lt.getTime() or os.clock() end, flush_s = rawget(_G, "SLATRO_TEST") and 0 or nil })
function F.append(path, s, force)
	if not path then return end
	pcall(LOG_WRITER.append, path, s, force)
end
-- Write the buffered lines out: on the cadence from the frame tick, at once (`force`) on leaving a match.
function F.log_flush(force) pcall(LOG_WRITER.flush, force) end
if LOG_DIR then
	pcall(function() local f = io.open(LOG_INFO, "w");  if f then f:write("== Serverlatro -- INFO (action trail) ==\n");  f:close() end end)
	pcall(function() local f = io.open(LOG_DEBUG, "w"); if f then f:write("== Serverlatro -- DEBUG (verbose + messages) ==\n"); f:close() end end)
else
	pcall(print, "[Serverlatro] no writable log dir (set SLATRO_LOG_DIR) -> file logging disabled")
end

-- INFO/WARN/ERROR -> both files + console (+ Steamodded's logger, below); DEBUG -> debug file only. Every
-- server action calls log.info; the raw messages JSON + fix the screen detail call log.debug, so INFO stays a clean,
-- complete action trail.
-- Steamodded's loggers (sendInfoMessage / sendWarnMessage / sendErrorMessage, logger name "Serverlatro") put
-- the lines on the Steamodded debug console and in the Lovely log, in their own timestamped format. When one
-- takes the line, the bare print is skipped (it would double every line); with none (the luajit specs, the
-- headless harness) or a throwing one, the bare "[Serverlatro] ..." print stays the console fallback. They are
-- looked up at call time with rawget, so logging never errors. DEBUG and the raw messages stay file-only (volume).
local SMODS_LOGGER, SMODS_LEVEL = "Serverlatro", { INFO = "sendInfoMessage", WARN = "sendWarnMessage", ERROR = "sendErrorMessage" }
local function smods_forward(level, s)
	local fn = rawget(_G, SMODS_LEVEL[level])
	return type(fn) == "function" and pcall(fn, tostring(s), SMODS_LOGGER) or false
end
local log = {}
local LEVEL = F.LOG_LEVEL -- debug | info | off (decided once, above); WARN and ERROR are always kept
-- The player-visible message list (lib/ui/logfeed.lua): EVERY line goes to the log files; a line also reaches the screen only when
-- the caller names a player-facing `kind` (log.warn(s, "disconnected")), and the fill from server itself decides which kinds those are. A line with no
-- kind is log-only. Lines logged before the module loads wait in EARLY_FILL_FROM_SERVER and are flushed when it does.
local EARLY_FILL_FROM_SERVER = {}
local function emit(level, s, kind)
	if not Logcfg.allows(LEVEL, level:lower()) then return end
	s = Logcfg.redact(tostring(s))
	local l = "[" .. level .. "] " .. s
	local now = level ~= "INFO" -- a warning or an error is in the file before anything else runs
	F.append(LOG_INFO, l, now); F.append(LOG_DEBUG, l, now)
	if not smods_forward(level, s) then pcall(print, "[Serverlatro] " .. l) end
	pcall(F.logship_push, level, s) -- the diagnostic channel (lib/logship.lua): INFO/WARN/ERROR only, redacted text
	if level == "INFO" or not kind then return end
	if F.problem_feed then pcall(F.problem_feed, kind, s)
	elseif EARLY_FILL_FROM_SERVER and #EARLY_FILL_FROM_SERVER < 20 then EARLY_FILL_FROM_SERVER[#EARLY_FILL_FROM_SERVER + 1] = { kind, s } end
end
function log.info(s)  emit("INFO", s) end
function log.warn(s, kind)  emit("WARN", s, kind) end
function log.error(s, kind) emit("ERROR", s, kind) end
-- A caught Lua error: the full text to the log files; it reaches the screen only through F.protect_as(kind, ...) for a step the game depends on (kind "game_fault").
function F.protect_as(kind, site, fn, ...)
	local ok, err = pcall(fn, ...)
	if ok then return true end
	emit("ERROR", tostring(site) .. ": " .. tostring(err), kind)
	return false, err
end
function F.protect(site, fn, ...) return F.protect_as(nil, site, fn, ...) end -- a caught error that is log-only
-- The debug log is stamped with the clock (seconds since the game started) so a gap between two messages lines
-- is readable: the idle-timeout bug is only visible as "nothing sent for 45 s".
-- Every API request and response passes through here as "send >> {json}" / "recv << {json}" (lib/transport.lua). At
-- debug level they are written whole (secrets redacted); at info level they are not written but each reply still
-- produces ONE "[API] ..." summary line on the info log and console; at off nothing is read.
local SENT = {} -- seq -> the request awaiting its reply: { type, seq, index, before = the view the action acts on }
local function api_tap(s)
	if s:sub(1, 8) == "send >> " then
		local sent = Logcfg.parse_sent(s)
		if sent and sent.seq and sent.seq > 0 and sent.type ~= "auth" and sent.type ~= "ping" then -- seq 0 is the handshake; pushes also carry seq 0
			sent.before = S.VIEW
			sent.t_send = F.link_clock() -- the reply's rt_ms is measured from here
			SENT[sent.seq] = sent
			SENT[sent.seq - 64] = nil -- bounded: a reply that never came does not pile up
		end
	elseif s:sub(1, 8) == "recv << " then
		local seq = tonumber(s:match('^recv << {"type":"update","seq":(%d+)'))
		local sent = seq and SENT[seq]
		if not sent then return end
		SENT[seq] = nil
		if sent.t_send then sent.rt_ms = (F.link_clock() - sent.t_send) * 1000 end
		local reply
		if sent.type == "openPack" or sent.type == "pickPackBySlot" or sent.type == "buyShopItem" or sent.type == "buyAndUse" then
			reply = F.decode(s:sub(9))
		end
		reply = reply or { accepted = s:find('"accepted":true', 1, true) ~= nil,
			rejection = s:match('"rejection":"([^"]+)"'),
			view = { money = s:match('"money":(%-?%d+)'), phase = s:match('"phase":"(%u[%u_]*)"') } }
		if reply.serverMicros == nil then reply.serverMicros = tonumber(s:match('"serverMicros":(%d+)')) end -- a raw-line reply never decoded it
		log.info(Logcfg.summary(sent, reply))
	end
end
function log.debug(s)
	if LEVEL == "off" then return end
	s = Logcfg.redact(tostring(s))
	pcall(api_tap, s)
	if LEVEL ~= "debug" then return end
	F.append(LOG_DEBUG, string.format("[DBG %7.1f] %s", F.link_clock(), s))
end
-- Once at startup: where the messages is, and how to change the level.
if LEVEL == "debug" then
	log.info("messages log: " .. tostring(LOG_DEBUG or "(none: no writable log dir)") .. "  (log level debug from " ..
		F.LOG_LEVEL_SOURCE .. "; set SLATRO_LOG_LEVEL=debug|info|off or log_level in config.lua)")
elseif LEVEL == "info" then
	log.info("messages log: off at log level info (from " .. F.LOG_LEVEL_SOURCE .. "); action trail + [API] summaries: " ..
		tostring(LOG_INFO or "(none)"))
else
	log.warn("messages log: off, logging level off (from " .. F.LOG_LEVEL_SOURCE .. "); only warnings and errors are kept")
end

-- The wall clock the connection logic runs on: love.timer.getTime() (real seconds in the game; the headless
-- harness advances its stub with the frames), os.clock() where there is no love (the specs).
function F.link_clock()
	local ok, t = pcall(function() return love.timer.getTime() end)
	if ok and type(t) == "number" then return t end
	return os.clock()
end

-- Existing logln(...) call sites map to INFO. (The old raw-messages `messages()` logger is removed -- it shadowed
-- the `messages` parse module [lib/messages.lua], silently breaking messages.view_of; its callers now log.debug directly.)
function F.logln(s) log.info(s) end
if VIEWER_ENV_STUCK then -- the value is never logged, only that the ticket stayed in the environment
	log.warn("[WATCH-UI] the replay window could not clear its ticket from the process environment")
end
REG.log = F.logln -- joker-text failures log from here on

-- Log any joker-trigger events the server surfaced with this response (e.g. "Hallucination triggered ->
-- created c_emperor"). The server DRAINS its buffer per response, so each view's events are new -> logged once.
function F.log_events(v)
	if v and type(v.events) == "table" then
		for _, e in ipairs(v.events) do log.debug("[JOKER] " .. tostring(e)) end
	end
end

-- DEV mode: emit "server resolution vs client resolution" comparisons at each action (what the server SENT
-- -- cards on a draw, shop items, a consumable's effect, the cash-out breakdown -- vs what the native game
-- actually rendered). ON -> these surface in INFO (prominent, next to the action); OFF -> DEBUG only. Toggle
-- by launching with the env var SRVLATRO_DEV=0 (default ON while iterating). The server stays the source
-- of truth either way; this only changes how loudly the mod narrates the screen fixing.
local DEV = (os.getenv("SRVLATRO_DEV") ~= "0")
function log.dev(tag, s)
	local l = "[DEV " .. tostring(tag) .. "] " .. tostring(s)
	if DEV then log.info(l) else log.debug(l) end
end

local SUIT_CH = { Spades = "S", Hearts = "H", Clubs = "C", Diamonds = "D" }

assert(SMODS.load_file("lib/boot/cues.lua", "serverlatro"))()(F) -- F.materialize + the on-screen cues (F.popup, F.wait_cue, F.wait_cue_remove)

-- The mod is split into modules (lib/transport.lua, lib/sync.lua, lib/hooks/*.lua; MAP.md has the map). --@glue
-- This file is the BOOTSTRAP: shared setup (libs, generated content, S/F, logging), module loading, install_hooks, --@glue
-- the test hook point and the frame hook. Each module is `return function(S, F, ctx) ... return M end` and is loaded here. --@glue
-- Steamodded's HTTPS library (a Lovely module: libs/https/smods-https.lua, lua-https or libcurl underneath). Loaded --@glue
-- ONCE here, defensively (absent under the luajit specs / headless harness, which inject SLATRO_HTTP_OVERRIDE instead), --@glue
-- and handed to lib/transport.lua as ctx.https: modules never name the SMODS namespace themselves (modules_spec). --@glue
F.boot_mark("load.setup") --@glue
local Https = nil --@glue
pcall(function() local m = require("SMODS.https"); if type(m) == "table" and type(m.request) == "function" then Https = m end end) --@glue
-- The TLS library (lib/tls.lua: OpenSSL 3 over FFI, shipped in the mod folder). Loaded ONCE here so the OpenSSL --@glue
-- version and path are logged at boot; handed to lib/transport.lua as ctx.tls = { new = fn(opts), load_error, info }. --@glue
-- A load failure is NOT a crash: a loopback (plaintext) run never needs it, and a remote host fails its connect with --@glue
-- load_error on screen (there is no plaintext fallback). --@glue
local Tls = { load_error = "TLS: cannot load OpenSSL (the mod folder is unknown)" } --@glue
do --@glue
	local okt, terr = pcall(function() --@glue
		local mod = (SMODS and SMODS.current_mod) or (SMODS and SMODS.Mods and SMODS.Mods["serverlatro"]) or {} --@glue
		local dir = mod.path --@glue
		if type(dir) ~= "string" then return end --@glue
		local lib = assert(SMODS.load_file("lib/tls.lua", "serverlatro"))() --@glue
		local handle, info = lib.load(dir, log) --@glue
		Tls = { load_error = (not handle) and tostring(info) or nil, --@glue
			info = handle and info or nil, --@glue
			new = function(o) o.mod_dir = dir; return lib.new(o) end } --@glue
	end) --@glue
	if not okt then Tls.load_error = "TLS: cannot load OpenSSL: " .. tostring(terr) end --@glue
	if Tls.load_error and Tls.new then log.warn(Tls.load_error) end --@glue
end --@glue
F.boot_mark("load.tls") --@glue
local ServerAddr = assert(SMODS.load_file("lib/serveraddr.lua", "serverlatro"))() --@glue
-- The messages major this mod was generated against (generated/wire_types.lua); lib/transport.lua sends it in `auth` (the server refuses an auth without it) and compares it with `authed`. --@glue
local MESSAGES_MAJOR, MESSAGES_HASH, MESSAGES_PRESENT = nil, nil, nil --@glue
do local ok_w, err_w = pcall(function() local wt = assert(SMODS.load_file("generated/wire_types.lua", "serverlatro"))(); MESSAGES_MAJOR = tonumber(wt.wireMajor); MESSAGES_HASH = wt.wireSchemaHash; MESSAGES_PRESENT = wt.present end); if not ok_w then log.warn("[LINK] generated/wire_types.lua failed to load, the messages major is not checked: " .. tostring(err_w)) end end --@glue
local ctx = { shatters = function(c) return SMODS.shatters(c) end, log = log, Logcfg = Logcfg, json = json, messages = messages, ServerDriven = ServerDriven, Link = Link, content = content, --@glue
	FixScreenAll = FixScreenAll, DEV = DEV, SUIT_CH = SUIT_CH, https = Https, tls = Tls, serveraddr = ServerAddr, trigger_effects = function(effects, card) return SMODS.trigger_effects(effects, card) end, messages_major = MESSAGES_MAJOR, messages_hash = MESSAGES_HASH, present = MESSAGES_PRESENT } --@glue
ctx.on_leave = function(fn) S.on_leave[#S.on_leave + 1] = fn end -- a module's reset-on-leave, run by F.leave_competitive --@glue
ctx.on_run_start = function(fn) F.player.on_run_start(fn) end -- a module's reset at every native run start (a rematch that never left the old run) --@glue
ctx.on_leave(function() F.log_flush(true) end) -- leaving a match: its trail is in the files (later lines go out with the next tick) --@glue
local ON_REAUTH = {} --@glue
ctx.on_reauth = function(fn) ON_REAUTH[#ON_REAUTH + 1] = fn end -- a module's reset-on-re-auth (the event player drops its tagged events) --@glue
ctx.run_reauth = function() for i, fn in ipairs(ON_REAUTH) do local okr, er = pcall(fn); if not okr then log.warn("on_reauth[" .. i .. "] failed: " .. tostring(er)) end end end --@glue
local function load_module(path) return assert(SMODS.load_file(path, "serverlatro"))()(S, F, ctx) end --@glue
ctx.mod_env = { -- the self-updater's (lib/updater.lua) view of the install: the mod folder, nativefs, the restart (modules never name SMODS) --@glue
	path = function() local m = SMODS and SMODS.Mods and SMODS.Mods["serverlatro"]; return m and m.path end, --@glue
	nfs = function() return SMODS and SMODS.NFS end, --@glue
	mods = function() return SMODS and SMODS.Mods end, --@glue -- the table of loaded mods (the second window's list of what it must load)
	restart = function() if SMODS and SMODS.restart_game then SMODS.restart_game() else love.event.quit("restart") end end, --@glue
} --@glue
ctx.build_info = function() -- the connect header of the shipped log (lib/logship.lua): mod version, SMODS version, OS --@glue
	local m = SMODS and SMODS.Mods and SMODS.Mods["serverlatro"] --@glue
	local os_name = "?" --@glue
	pcall(function() os_name = love.system.getOS() end) --@glue
	return "mod=" .. tostring(m and m.version) .. " smods=" .. tostring(SMODS and SMODS.version) .. " os=" .. tostring(os_name) --@glue
end --@glue
ctx.load_lib = function(path) return assert(SMODS.load_file(path, "serverlatro"))(ctx.load_lib) end -- a plain data/pure-builder file (lib/ui/lab.lua, generated/lab_index.lua) --@glue
do -- the dispatcher's ownership question for the round-end decider sites (swallow_unclaimed): the pure screen-area table, read live from S
	local SA = ctx.load_lib("lib/render/screen_areas.lua")
	function BB.round_area() return SA.phase_screen_area(S.VIEW) end
	function BB.round_unclaimed(site) return SA.screen_area(site, S.VIEW, S.ONLINE == true) == nil end
end
F.flows = { balance =ctx.load_lib("lib/effect_animations/balance.lua"), play = ctx.load_lib("lib/effect_animations/play.lua"), round_end = ctx.load_lib("lib/effect_animations/round_end.lua") } --@glue -- the shared flow map (flow name -> effect animations file); modules read it, later slices add their files here
-- The SMODS context walk the renderer raises at vanilla's own points (lib/calc.lua names no SMODS: the modules may not).
F.smods_calculate_context = function(context) --@glue
	-- vanilla's own order (mult, then chips) and event shape come from the fork's SMODS.upgrade_poker_hands (revision 8), not from here
	return SMODS.calculate_context(context)
end
-- The jokers' pass of the play's per-card step (SMODS.score_card, utils.lua:2251): main_scoring juices the joker and puts its text on other_card.
F.smods_score_jokers = function(context) --@glue
	local effects = {} --@glue
	SMODS.calculate_card_areas("jokers", context, effects, { main_scoring = true }) --@glue
	return SMODS.trigger_effects(effects, context.other_card) --@glue
end --@glue
-- A joker's own destroy inside its calculate (SMODS.destroy_cards(card, nil, nil, pinch): the 4th argument is the pinch animation, :3043).
F.smods_destroy_cards = function(card, pinch) return SMODS.destroy_cards(card, nil, nil, pinch) end --@glue
-- A hand level-up is vanilla's own level_up_hand (common_events.lua:472-513: the SMODS walk, then its trailing check_for_unlock event).
-- Its decider (the per-level formula over native l_chips / l_mult) is off at the source: the fork's SMODS.upgrade_poker_hands asks
-- BB.level_value for each parameter's new value (fork revision 9) and for the hand's new level (fork revision 17), which answers the server's
-- chips / mult / level for the call in flight. A number the steps did not carry is a counted miss (lib/calc.lua M.level_miss: the shown value,
-- one DIVERGENCE line), never nil: nil would let the game's own formula run, and it never runs while a server run is live. With no such call in
-- flight it asks the joker walk's own queue (lib/calc.lua): the server's number inside a walk, a counted miss outside one. lib/player.lua
-- BASIC ANIMATION.level names no SMODS.
-- `displayed` is the setting the call runs in, fed from the animation steps (an INFO entry = the play's hand name is on screen): SMODS reads
-- SMODS.displayed_hand while it queues the walk (it skips the opening and the reset for the displayed hand, as vanilla's in-play
-- level_up_hand has neither), and the flag is put back at once. Native state is never read for it.
local LEVEL_VALUES --@glue -- the server's chips / mult / level of the level_up_hand call in flight (set and cleared around the one synchronous call)
function BB.level_value(hand, parameter, cur) --@glue
	local v = LEVEL_VALUES --@glue
	if v == nil then return F.joker_calc.walk_level_value(hand, parameter, cur) end --@glue -- no call in flight: a joker walk's own queue (lib/calc.lua, loaded below)
	if v[parameter] ~= nil then return v[parameter] end --@glue
	return F.joker_calc.level_miss(hand, parameter, cur) --@glue -- the steps carried no number for it: counted, the shown value stays
end --@glue
F.upgrade_hand = function(card, hand, levels, chips, mult, displayed, to) --@glue
	local prior = SMODS.displayed_hand --@glue
	if displayed then SMODS.displayed_hand = hand end --@glue
	LEVEL_VALUES = { chips = chips, mult = mult, level = to } --@glue
	F.joker_calc.level_call(true) --@glue
	local ok, err = pcall(level_up_hand, card, hand, nil, levels) --@glue
	F.joker_calc.level_call(false) --@glue
	LEVEL_VALUES = nil --@glue
	SMODS.displayed_hand = prior --@glue
	if not ok then error(err, 0) end --@glue
end --@glue
local calc_module = load_module("lib/calc.lua") --@glue -- the generic joker calculate: the server's entry for (joker, context) in SMODS' return shape
F.vanilla_message = calc_module.VANILLA_MESSAGE --@glue -- the words vanilla itself speaks (message key -> localize key): player.install reads it
function BB.calc_joker(card, context) return calc_module.calculate(card, context) end --@glue
function BB.calc_walk_done(name) return calc_module.raise_over(name) end --@glue
local event_player = load_module("lib/player.lua") --@glue
F.player = event_player --@glue -- the event player: the entry points in lib/hooks and lib/sync.lua read F.player.animation_steps/emit/active
function BB.voice(key) return event_player.voice(key) end --@glue -- a STYLE.sound entry heard now through the sound owner (the skip add-on calls F.player.voice directly)
local view_store = load_module("lib/view_store.lua") --@glue -- the ONE owner of S.VIEW: F.view_take_update / view_set / view_clear
local transport = load_module("lib/transport.lua") --@glue
local refusals = load_module("lib/refusals.lua") --@glue -- the refusals the game shows at the press (F.present_refusal): reason key -> vanilla's own alert
local action_run = load_module("lib/action.lua") --@glue
local hand = load_module("lib/hooks/hand.lua") --@glue
local scoring = load_module("lib/hooks/scoring.lua") --@glue
local shop = load_module("lib/hooks/shop.lua") --@glue
local consumables = load_module("lib/hooks/consumables.lua") --@glue
local run = load_module("lib/hooks/run.lua") --@glue
local blind = load_module("lib/hooks/blind.lua") -- the run family, split by owner out of hooks/run.lua: loaded and installed where run.lua was
local tags = load_module("lib/hooks/tags.lua")
local win = load_module("lib/hooks/win.lua")
local almanac = load_module("lib/hooks/almanac.lua") -- the Almanac deck draft overlay (view.almanacOffer -> almanacPick)
local match = load_module("lib/hooks/match.lua") --@glue
local match_hud = load_module("lib/hooks/match_hud.lua") --@glue -- the BMP match HUD in the native HUD tree (create_UIBox_HUD wrap)
local compat = load_module("lib/hooks/compat.lua") --@glue -- the third-party texture (Malverk, art packs) + Blueprint compat: inert unless that mod is loaded
local handy_compat = load_module("lib/compat/handy.lua") --@glue -- the Handy mod treats a match like a BMP lobby (module overrides + lobby adapter): inert unless Handy is loaded
local gamespeed = load_module("lib/gamespeed.lua"); BB.gamespeed_enforce = F.gamespeed_enforce --@glue -- the game speed clamp; the run.gamespeed lovely patch (lovely/core.toml) calls BB.gamespeed_enforce every frame
load_module("lib/perf_cap.lua").install() --@glue -- the online frame cap (was the old fork's src/utils.lua rev 10): SMODS.srv_fps_cap* for the srv_perf love.run patch
load_module("lib/ui_anchors.lua"); BB.remove_anchored = F.remove_anchored --@glue -- a box goes with the object it is anchored to; the core.remove_anchored lovely patch (lovely/core.toml) calls BB.remove_anchored in Moveable:remove
local steam_ticket = load_module("lib/steam_ticket.lua") --@glue -- the Steam login ticket (M.get / M.cancel)
ctx.steam_ticket = steam_ticket --@glue -- lib/transport.lua reads it at login time (it loads before this line runs)
local sync = load_module("lib/sync.lua") --@glue
local resume = load_module("lib/resume.lua") --@glue
local wlink = load_module("lib/watch_link.lua") --@glue -- watching a finished game: the mod answers its own actions from the recording (F.watch_link)
load_module("lib/watch_press.lua") --@glue -- the performers of a watched game (F.watch_press)
local watcher = load_module("lib/watch.lua") --@glue -- plays the recorded moves through the real buttons (F.watch)
local ui_lab = load_module("lib/ui/lab_messages.lua") --@glue
local joker_badges = load_module("lib/ui/joker_badges.lua") --@glue -- the joker value fill from server for JokerDisplay (M-k): server-fed; no JokerDisplay, nothing drawn
local stickers = load_module("lib/ui/stickers.lua") --@glue -- BMP's Balanced sticker + MULTIPLAYER badge (balsticker): registered at load, stamped from the server's differs table
stickers.register(SMODS, HEX) --@glue
local deck_stickers = load_module("lib/ui/deck_stickers.lua") --@glue -- the Cocktail deck-back stickers in the run: registered at load, drawn from the view's facts.cocktailStickers
deck_stickers.register(SMODS) --@glue
local config_tab = load_module("lib/ui/config_tab.lua"); pcall(function() if SMODS and SMODS.current_mod then SMODS.current_mod.config_tab = config_tab.build end end) --@glue -- the settings home (rows added through F.config_row); SMODS shows its Config tab
local order_info = load_module("lib/ui/order_info.lua") --@glue -- the Order Info tooltip box (wraps generate_card_ui); setting row order_info
local ui_lab_spawn = load_module("lib/ui/lab_spawn_messages.lua") --@glue
local ui_watch = load_module("lib/ui/watch_ui.lua") --@glue -- the replays list, the play bar and the hotkey panels of a watched game
local logfeed = load_module("lib/ui/logfeed.lua") --@glue -- the on-screen problem message list + history (F.problem_feed); lines logged before it loaded are flushed now
for _, e in ipairs(EARLY_FILL_FROM_SERVER) do pcall(F.problem_feed, e[1], e[2]) end --@glue
EARLY_FILL_FROM_SERVER = nil --@glue
local stutter = load_module("lib/stutter.lua") --@glue -- one log line when the game stutters online, with what was on screen
local logship = load_module("lib/logship.lua") --@glue -- the diagnostic channel: INFO/WARN/ERROR log lines to the server as one-way clientLog actions
local updater = load_module("lib/updater.lua") --@glue -- the self-updater: once per start, at the main menu, a newer release build is verified, installed and restarted into
F.boot_mark("load.modules") --@glue
local MODULES = { hand, scoring, shop, consumables, run, blind, tags, win, almanac, match, match_hud, compat, handy_compat, event_player, ui_lab, ui_lab_spawn, ui_watch, logfeed, order_info } -- the modules that wrap native hook points (M.install) --@glue

assert(SMODS.load_file("lib/boot/game_call.lua", "serverlatro"))()(S, F, SMODS, messages) -- F.tag_event (BB.tag_event) + the F.game_call adapters

local lovely_chk = assert(SMODS.load_file("lib/boot/lovely_selfcheck.lua", "serverlatro"))()(S, F, ctx) -- F.lovely_selfcheck, F.lovely_runtime_tick, F.go_online_refusal

-- the render modules (lib/render/<name>.lua), loaded and installed in THIS order right after F.render.renderer.install()
-- (so each is outer to renderer.lua and to every legacy add-on). Later leaves only CREATE their file: a file that
-- does not exist yet is skipped with one debug line. A module returns its table (optional M.install()); it exposes F.render.<name> and
-- registers F.render_scene[<kind>] itself and defines no F.* function (test/modules_spec.lua pins F.* per module file only).
F.RENDER_MODULES = { "cleanup", "rows", "roundend", "blind_select", "run_end", "shop", "packs", "pvp_wait", "tags" }
-- load_chunk(path) -> chunk | nil, err  (the SMODS.load_file contract; SMODS answers "Error reading file ..." for a file that is not there).
-- A present file that fails to compile or run is NOT skipped: it errors, so a broken module is never mistaken for an absent one.
function F.load_render_modules(load_chunk, debug_line)
	local loaded = {}
	for _, name in ipairs(F.RENDER_MODULES) do
		local path = "lib/render/" .. name .. ".lua"
		local okc, chunk, err = pcall(load_chunk, path)
		if not okc then
			-- a loader that raises: only a missing file is skippable
			if tostring(chunk):find("No such file", 1, true) or tostring(chunk):find("cannot open", 1, true) then chunk, err = nil, "Error reading file '" .. path .. "'"
			else error(chunk, 0) end
		end
		if chunk then
			local mod = chunk(S, F, ctx)
			if type(mod) == "table" and F.render[name] == nil then F.render[name] = mod end
			if type(mod) == "table" and type(mod.install) == "function" then mod.install() end
			loaded[#loaded + 1] = name
		elseif tostring(err):find("Error reading file", 1, true) then
			debug_line("render module absent, skipped: " .. path)
		else
			error(tostring(err), 0)
		end
	end
	return loaded
end

function F.install_hooks()
	if not (G and G.FUNCS) then return false end
	F.BOOT.last = os.clock()
	pcall(F.lovely_selfcheck)
	F.boot_mark("install.selfcheck")
	F.render = F.render or {}
	F.render_scene = F.render_scene or {} -- reconnect scenes by kind (RL dispatches to F.render_scene[kind]; render modules register)
	-- RENDER NAME (jokerdraw): every j_srv_* center carries the vanilla name it DRAWS as, so the fork's by-name draw branches (Hologram's soul
	-- shader, Invisible Joker's shader; the retired Steamodded fork rev 13) match. Set here, not at registration: G.P_CENTERS is empty while mods load.
	-- Draw-only: nothing reads render_name to decide (lib/looks_like.lua).
	pcall(RenderTwin.apply, G.P_CENTERS, content.jokers())

	assert(SMODS.load_file("lib/boot/sources.lua", "serverlatro"))()(ServerDriven, SMODS, BB) -- the coverage-only state sources + probability.rolls

	F.boot_mark("install.sources") --@glue
	for i, m in ipairs(MODULES) do m.install(); F.boot_mark("install.m" .. i) end -- each module wraps ITS native hook points (no per-module pcall: one pcall at the call site) --@glue

	-- Install every registered state source (the generator wraps above). Each install is pcall'd
	-- inside the registry: a broken wrap logs + that source stays native, the rest still install.
	ServerDriven.install_all(F.logln)
	F.boot_mark("install.source_all")
	F.render.renderer = ctx.load_lib("lib/render/renderer.lua")(S, F, ctx)
	F.boot_mark("install.renderer_load")
	F.render.renderer.install() -- last: outermost, over the hooks it replaces the native step of
	-- the per-phase render modules, outer to renderer.lua (see F.RENDER_MODULES)
	F.boot_mark("install.renderer")
	F.load_render_modules(function(path) return SMODS.load_file(path, "serverlatro") end, function(s) log.debug(s) end)
	F.boot_mark("install.render_modules")
	-- the renderer installs before the cleanup module exists: its hand owner registers with the cleanup now (screenclean-C)
	F.render.renderer.register_cleanup()
	ServerDriven.install_pending(F.logln) -- the sources the render modules registered at their install
	-- outermost (registered last): a sell and a play press read the rows first, so a swap made in the same input check_messages is sent ahead of them --@glue
	BB.round_add_on("sell_card", function(_n, e) local c = e and e.config and e.config.ref_table; local ok, hold = pcall(F.row_order_press, c and c.area, e); if ok and hold then return nil end; return BB.PASS end) --@glue
	BB.round_add_on("play_cards_from_highlighted", function(_n, e) local ok, hold = pcall(F.row_order_press, G.hand, e); if ok and hold then return nil end; return BB.PASS end) --@glue
	F.logln("generated content: owned=" .. GEN_COUNTS.owned .. " registered=" .. GEN_COUNTS.registered
		.. (GEN_COUNTS.failed > 0 and (" FAILED=" .. GEN_COUNTS.failed) or "")
		.. (content.raw() and "" or " (content file missing)"))
	if DEV then for _, l in ipairs(ServerDriven.report()) do log.debug("source: " .. l) end end
	F.boot_mark("install.report")
	F.logln("startup phases ms: " .. table.concat(F.BOOT.parts, " "))

	return true
end

-- (The old frame-200 login probe is gone. The mod is INERT on a first launch: no login ever succeeded, no socket. Once one has
-- (conf.login_name), lib/resume.lua (resume.tick, below) logs in on its own when the main menu is up -- no clicks, no plate, retries
-- on the link back-off for as long as the menu is up, a terminal refusal stopping them -- and the COMPETITIVE overlay's CONNECT button stays
-- the explicit way in. Vanilla launches with no succeeded login touch no sockets at all.)

-- Test hook point: expose the uid-keyed hand model to the stubbed load_spec harness so the drive-it logic
-- (restamp on diff, dissolve a server-removed card, escaped-card assignment) is gated HERE, not only
-- in-game. Never set in real play; the standalone parser spec still loads lib/messages.lua directly.
if rawget(_G, "SLATRO_TEST") then
	_G.__slatro_test = {
		F = F, -- the function table (specs read/replace F members through this)
		state = S, -- the shared state table (specs read S.on_leave / S.COMPETITIVE through this)
		text_failed = TEXT_FAILED, -- joker key -> why the game's text could not be rendered (empty when every looks-like copy renders)
		set_online = function(v) S.ONLINE = v end,
		probe_new_ability = function(center) return REG.probe_new_ability(center) end, -- ns-todo: the real ability probe (to_do_gate_spec)
		set_view = function(v) F.view_set(v) end,
		set_competitive = function(v) S.COMPETITIVE = v end,
		is_competitive = function() return S.COMPETITIVE end,
		set_pending_run = function(v) S.PENDING_RUN = v end, -- headless harness: arm the same {ruleset,seed} the
		-- COMPETITIVE overlay's start_solo() sets, without needing to drive real overlay UI clicks.
		get_match = function() return S.MATCH end,
		get_draft = function() return S.DRAFT end,
		server_driven = ServerDriven, -- the server-driven registry (registered names/kinds + hit/miss + report)
		set_run_live = function(v) S.RUN_LIVE = v end,
		get_view = function() return S.VIEW end,
		get_lobby = function() return S.LOBBY end,
		set_clock = function(fn) F.link_clock = fn end,
		log_paths = function() return LOG_INFO, LOG_DEBUG end,
		log = log, -- the logger itself (log_forward_spec asserts what reaches the Steamodded loggers)
		game_call = F.game_call, -- the presentation adapters (event_tag_spec drives them against a fake E_MANAGER)
		tag_event = F.tag_event, -- the event tag the core.event_tag lovely patch calls (BB.tag_event)
	}
	for _, m in ipairs({ transport, action_run, hand, scoring, shop, consumables, run, blind, tags, win, match, sync, wlink }) do --@glue
		for k, v in pairs(m.test_exports or {}) do --@glue
			assert(_G.__slatro_test[k] == nil, "duplicate test export " .. tostring(k)) --@glue
			_G.__slatro_test[k] = v --@glue
		end --@glue
	end --@glue
end

assert(SMODS.load_file("lib/boot/ui_install.lua", "serverlatro"))()(S, F, SMODS, messages, content, ui_lab, match, ui_lab_spawn) -- start_solo + the COMPETITIVE overlay (lib/ui_competitive.lua)

F.boot_mark("load.ui")
local frames, done = 0, false
-- The frame tick: the lovely patch core.tick (lovely/core.toml) calls BB.tick(game, dt) on its own line in Game:update, directly before the call it
-- makes to the event manager (game.lua:2509), so a reply handled this frame queues its events before the manager runs them, like native input.
do
	function BB.tick(game, dt)
		frames = frames + 1
		if frames == 200 and not done then
			done = true
			pcall(function() F.logln("hooks installed=" .. tostring(F.install_hooks())) end)
		end
		local t0 = os.clock() --@glue
		F.log_flush() -- the buffered log lines, at most once every LogFile.FLUSH_S --@glue
		transport.tick(frames, done) --@glue
		local watch_ok1 = F.protect("watch_link_tick", wlink.tick, done) -- a watched game's answers, chunks and held settle (inert unless watching); before the action step so a reply lands this frame --@glue
		local watch_ok2 = F.protect("watch_tick", watcher.tick, done) -- the recorded moves, pressed through the real buttons (inert unless watching) --@glue
		if not (watch_ok1 and watch_ok2) and S.WATCH then F.protect("watch_fault_close", F.watch_link.close, "a fault in the watch") end -- a fault never leaves the frame or a half-run watch behind --@glue
		if done then F.protect("picker_tick", F.picker_tick) end -- the lobby deck picker's native state never outlives its screen --@glue
		if done then F.protect_as("game_fault", "use_gate_watchdog", action_run.use_gate_watchdog, F.link_clock()) end -- a stuck use gate / orphaned consumable is released --@glue
		action_run.tick(done) -- the continuations of resolved actions run HERE, never inside the Link drive --@glue
		sync.tick(done) --@glue
		if done then F.protect_as("game_fault", "row_order", F.row_order_check) end -- a row the player rearranged (a drag, or anything that moved area.cards) is sent as a reorder --@glue
		if done then F.protect("watch_ui_tick", F.watch_ui.tick) end -- the second window of a replay: the launched window's boot, the launching window's child --@glue
		resume.tick(done) -- crash reconnect: the boot auto-resume (no marker = inert) --@glue
		if done then F.protect("joker_badges", joker_badges.tick, done) end -- the joker value badges (one pcall: a badge fault never stops the frame) --@glue
		if done then F.protect("stickers", stickers.tick, done) end -- the Balanced sticker stamp (same: a fault never stops the frame) --@glue
		if done then pcall(logship.tick, done) end -- ship the queued log lines (one-way; a fault never stops the frame) --@glue
		if done then pcall(updater.tick, done) end -- the self-updater (inert after its one check; a fault never stops the frame) --@glue
		if done and F.cfg().crt_before ~= nil then pcall(function() local c, g = F.cfg(), G and G.SETTINGS and G.SETTINGS.GRAPHICS; if g then g.crt = c.crt_before; c.crt_before = nil; F.save_cfg() end end) end -- one-time: a player who had the removed "CRT effect off" row on gets their own CRT value back --@glue
		if done then pcall(logfeed.tick, done) end -- the history key + the reconnect notice (the message list never stops the frame) --@glue
		if done then action_run.note_frame_ms((os.clock() - t0) * 1000) end --@glue
		if done then pcall(stutter.tick, (os.clock() - t0) * 1000) end -- last, so a slow frame's own-code time is known --@glue
	end
end

assert(SMODS.load_file("lib/boot/fail_closed.lua", "serverlatro"))()(F, ctx, SMODS, lovely_chk) -- the red plate when core.tick / core.event_tag did not apply, or the mod sits a folder too deep
