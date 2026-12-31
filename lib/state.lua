-- The mod's shared session state, held in one table (S). Built once by serverlatro.lua; every file reads and writes S live.
-- Never copy a field into a local variable, because the copy would go stale.
--
-- Technical notes:
-- The mod's shared session state, in one table. serverlatro.lua builds it once (`local S = State.new()`) and every section of the
-- mod reads and writes `S.X` live.
--
-- Never copy a field into a local alias (`local VIEW = S.VIEW` freezes the value at that moment). State used by exactly one section
-- (the inbox / receive buffer) stays a local of that section and is NOT listed here.
--
-- Plain Lua, no G, no socket, no SMODS: the headless specs load it directly like lib/link.lua.
--
-- Nil-initial fields are absent from the fresh table (a nil value is not stored); State.FIELDS is the authoritative list of every name
-- that exists, which test/check_sf_refs.lua checks against.
--

local State = {}

-- Every field of a fresh state, in declaration order (+ on_leave).
State.FIELDS = {
	-- connection / identity
	"CONN", "AUTHED", "PLAYER_ID", "SEQ", "RESUMABLE", "OFFERS", "LAB",
	-- connection health
	"LINK_DEAD",
	-- async transport
	"LINK", "TOKEN", "RUN_LOST", "NET_STATS",
	-- the server run
	"ONLINE", "NATIVE_LINKED", "VIEW", "RUN_LIVE", "PENDING_PLAY",
	"INFLIGHT_UIDS",
	-- the presentation pipeline: the in-game call-call depth the count gate classifies hits by
	"PRESENTING",
	-- mode / match
	"COMPETITIVE", "PENDING_RUN", "RULESET", "MATCH", "DRAFT", "LOBBY", "TAKE_UPDATE_RUN",
	-- native-render feeds
	"TAG_PACK_WATCH",
	-- watching a finished game
	"WATCH",
	-- ui
	"UI_MOD",
	-- leave hooks
	"on_leave",
}

function State.new()
	return {
		CONN = nil,          -- persistent socket to the server's run
		AUTHED = false,      -- CONN is authenticated (a run may or may not be open on it)
		PLAYER_ID = nil,     -- the server-confirmed identity (from the authed reply)
		RESUMABLE = "none",  -- authed.resumable: "match" | "solo" | "none" -- what the server holds to re-attach to (reset on leave)
		OFFERS = {},         -- authed.offers: the rulesets the server lists, [{name, decks[], displayName?}] (the lobby pickers' source)
		LAB = false,         -- authed.lab: the server runs the Lab (SRVLATRO_LAB); gates the LAB menu button (reset on leave by lib/ui_lab.lua)
		SEQ = 2,             -- last seq used; first play is seq 3 (auth0, newRun1, selectBlind2)
		LINK_DEAD = false,   -- the peer hung up (the server drops a quiet connection after 45 s): CONN is a corpse
		                     -- until the transport's reconnect swaps it (mirror of the link machine's RECONNECTING phase)
		LINK = false,        -- the link machine's state (lib/link.lua, Link.step); created by the transport on first use.
		                     -- phase IDLE/IN_FLIGHT/RECONNECTING/FIX_SCREEN_ALL/RUN_LOST; the headless driver waits for IDLE
		TOKEN = false,       -- the cached JWT: a dropped line reconnects with it (HTTP login only on the menu path)
		RUN_LOST = false,    -- the reason string once the server cannot give the run back (restart / grace over); terminal
		NET_STATS = { blocking_reads = 0, blocking_reads_after_engage = 0, stall_frames = 0, stall_frames_max = 0 },
		                     -- the temporary synchronous wrapper's cost; read by the headless harness
		ONLINE = false,     -- true from the moment the server owns the run (a run opened or adopted) until it is left: every
		                     -- "the server owns this run" gate asks this. It says nothing about which screen the game is on.
		NATIVE_LINKED = false, -- the game's own screens follow the server's run: a Select press was taken in (or a relaunched game's
		                     -- blind was entered from the view), or a reconnect scene was built. False after a relaunch / match start
		                     -- until then, so a shop that was never drawn cannot send `proceed` and a Select never calls native's select
		                     -- with no server hand. Cleared with the view (F.view_clear) and at every adoption.
		VIEW = nil,          -- latest authoritative ClientView scalars (phase/requirement/roundScore/...)
		RUN_LIVE = false,    -- a server run is mid-progression: continue it across blinds (don't newRun)
		PENDING_PLAY = nil,  -- server result fetched at the Play button (BEFORE scoring animates), consumed by
		                     -- evaluate_play -- so the blocking round-trip doesn't freeze mid-scoring
		INFLIGHT_UIDS = {},  -- uid -> true for every card the mod itself just sent as played/discarded (the server
		                     -- hand already lacks them, native has not moved them yet): render_hand must not dissolve
		                     -- them. Filled before the action send, cleared on consume/reject/leave (hand.lua, scoring.lua)
		PRESENTING = 0,      -- depth counter, raised ONLY inside an F.game_call.* adapter call and inside any event queued from one
		                     -- (the add_event tag-and-chain wrap); the count gate calls a native-decider hit "presenting" iff > 0

		-- THE MODE SPLIT. COMPETITIVE=false (the default, every launch): the mod is INERT -- no sockets, no
		-- going online, every hook a pure pass-through -> vanilla single-player is untouched. The player opts
		-- into competitive play through the main-menu COMPETITIVE overlay (lib/ui_competitive.lua), which
		-- sets this and states what the next run is (PENDING_RUN). Leaving to the menu resets everything.
		COMPETITIVE = false,
		PENDING_RUN = nil,   -- {ruleset=..., seed=...}: what start_run should open on the server (solo entry)
		RULESET = nil,       -- the agreed/active ruleset name (rulesetAgreed or solo entry): picks the ruleset's differs table (messages.differs; render only)
		MATCH = nil,         -- live match context, built by messages.match_new from the matchStart and written only by the push handlers
		                     -- (lib/hooks/match_push.lua): { yourLives, solo?, mode ("solo"|"pair"|"royale"), agreements_offered,
		                     -- roster = { [playerId] = { id, name, lives, col, opp, overlay, out } } (every OTHER seat; a row is never removed),
		                     -- target = the playerId of the seat we are shown as the target (nil = none), standings = the last
		                     -- standings push as received (nil at two seats) }. At two seats the roster is the opponent and the target is
		                     -- that seat. Read the target through messages.match_opponent(S.MATCH), never a stored copy.
		                     -- The lobby's size and seats stay on S.LOBBY (the last lobbyState as received); F.lobby_seats() names them.
		DRAFT = nil,         -- live deck-draft state {pool, remaining, banned, yourTurn, phase, bansLeftThisTurn}
		LOBBY = nil,         -- the latest lobbyState push {code, host, guest, settings} (server truth; cleared on leave)
		TAKE_UPDATE_RUN = false,   -- matchStart adoption: the NEXT native start_run takes in the server match run
		TAG_PACK_WATCH = false, -- a pack tag (Charm/Meteor/...) opened a free booster at blind-select: watch to render it
		UI_MOD = nil,        -- the overlay/HUD module (lib/ui_competitive.lua), set at install
		WATCH = false,       -- false = not watching. While a finished game is being watched: { ticket, seat } (seat = the watched seat, set by the
		                     -- server's watchAttached). Set and cleared ONLY by lib/watch_link.lua; every other file just reads whether it is set.

		-- Functions F.leave_competitive calls AFTER its own reset body, in order (empty today; a section that
		-- moves out of this file registers its own state reset here instead of editing the reset body).
		on_leave = {},
	}
end

return State
