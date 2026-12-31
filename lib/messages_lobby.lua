-- Part of lib/messages.lua: lobby messages (rulesets, decks, stakes, house rules, Cocktail deck string, solo run request). Pure.
--
-- Technical notes:
-- Part of lib/messages.lua: LOBBY. What the menus ask before a run: the offered rulesets and their decks, the lobby push decoded
-- (lobby_view), the house rules, the Cocktail deck string, the stake list, the settings / loadout JSON fragments, the native deck + stake
-- picker's mapping, the solo run request and the deck pool the picker lists (show_decks, repoint_hidden). Pure. Not loaded on its own:
-- lib/messages.lua runs this installer against the one `messages` table, so callers keep using messages.<name>.

return function(messages)


-- The deck keys a ruleset's bundle allows, from the generated bundles table ({ {name=, decks={keys}}, ... }).
-- PURE. A bundle with an empty deck list, an unknown bundle name or a missing table means every deck (as the
-- server's NewRunGate treats an empty allow-list, except that a deck flagged `drafts` is never covered by "every deck": only an
-- explicit allow-list names it); all_decks is the generated decks list ({key=, back=, drafts=}, ...).
-- The server still refuses a disallowed deck: this only decides what the picker LISTS.
function messages.allowed_decks(bundles, ruleset_name, all_decks)
	local list
	for _, b in ipairs(type(bundles) == "table" and bundles or {}) do
		if type(b) == "table" and b.name == ruleset_name then
			list = b.decks
			break
		end
	end
	local out = {}
	if type(list) == "table" and #list > 0 then
		for _, k in ipairs(list) do out[#out + 1] = k end
	else
		for _, d in ipairs(all_decks or {}) do
			if d.key and not d.drafts then out[#out + 1] = d.key end
		end
	end
	return out
end

-- LOBBY RULESET PICKER (pure). `offered` is the auth reply's ruleset list (each entry a table with `name`, `decks` and an
-- optional `displayName`, or a bare name). The messages carries no mode field, so the picker hides the SOLO-ONLY rulesets by
-- name: the known solo names below plus every generated bundle whose mode is SOLO / SOLO_PVP (messages.solo_bundles).
-- The server's refusal ("ruleset is single-player only: <name>") is the backstop for a name this misses.
local SOLO_ONLY = { ["solo-competitive"] = true, ["vanilla-solo"] = true }
local function offered_name(r) return type(r) == "table" and r.name or r end

-- Is `name` a ruleset that only plays solo? `bundles` = the generated bundles table (optional).
function messages.is_solo_only(name, bundles)
	if SOLO_ONLY[name] then return true end
	for _, b in ipairs(type(bundles) == "table" and bundles or {}) do
		if type(b) == "table" and b.name == name and (b.mode == "SOLO" or b.mode == "SOLO_PVP") then return true end
	end
	return false
end

-- The authed reply's offers as a clean list ([{name, decks, displayName?, lobby?}]); {} for anything else. `lobby` = the offer's
-- RulesetOffer.lobby (true / false; absent on an older server = nil). PURE.
function messages.offers_of(authed)
	local out = {}
	for _, r in ipairs(type(authed) == "table" and type(authed.offers) == "table" and authed.offers or {}) do
		if type(r) == "table" and type(r.name) == "string" and r.name ~= "" then
			out[#out + 1] = { name = r.name, decks = type(r.decks) == "table" and r.decks or {},
				displayName = type(r.displayName) == "string" and r.displayName or nil, lobby = r.lobby,
				cocktailParts = type(r.cocktailParts) == "table" and r.cocktailParts or nil, cocktailRepeatCap = tonumber(r.cocktailRepeatCap) }
		end
	end
	return out
end

-- Is `name` one of the offered rulesets? An empty / absent list offers nothing.
function messages.is_offered(offered, name)
	if type(name) ~= "string" or name == "" then return false end
	for _, r in ipairs(type(offered) == "table" and offered or {}) do
		if offered_name(r) == name then return true end
	end
	return false
end

-- The default lobby ruleset name.
messages.LOBBY_DEFAULT = "standard"

-- Does the generated bundles table list `name`? Only a ruleset with a bundle is playable in a lobby.
local function has_bundle(bundles, name)
	for _, b in ipairs(bundles) do
		if type(b) == "table" and b.name == name then return true end
	end
	return false
end

-- The names the ruleset picker cycles: the server's offered list in its order, minus every ruleset a lobby cannot play:
--   * the solo-only rulesets (messages.is_solo_only);
--   * an offer the server marks `lobby = false` (RulesetOffer.lobby; a new server says so for the engine's curated "Standard", which
--     has no bundle and collides with the Expanded bundle's display name "Standard");
--   * for an OLD server (no `lobby` field on the offer) a name with no entry in the generated `bundles` (when that table is non-empty),
--     which is how the curated "Standard" is told apart there.
function messages.lobby_names(offered, bundles)
	local out = {}
	local gen = type(bundles) == "table" and #bundles > 0
	for _, r in ipairs(type(offered) == "table" and offered or {}) do
		local n = offered_name(r)
		local playable = true
		if type(r) == "table" and r.lobby == false then playable = false
		elseif type(r) ~= "table" or r.lobby == nil then playable = not gen or has_bundle(bundles, n) end
		if type(n) == "string" and n ~= "" and playable and not messages.is_solo_only(n, bundles) then out[#out + 1] = n end
	end
	return out
end

-- The picker's next ruleset after `current`: the PvP list when known, else the default alone.
function messages.lobby_cycle(offered, current, bundles)
	local names = messages.lobby_names(offered, bundles)
	if #names == 0 then return messages.LOBBY_DEFAULT end
	if not messages.is_offered(names, current) then return names[1] end
	return messages.next_choice(names, current)
end

-- The decks the picker lists for `ruleset`: the bundle's allow-list intersected with the offers' deck list for that
-- ruleset (when the offer carries one), in the bundle order. all_decks = generated decks ({key=,...}). PURE.
function messages.lobby_decks(offered, bundles, ruleset, all_decks)
	local allowed = messages.allowed_decks(bundles, ruleset, all_decks)
	local offer
	for _, r in ipairs(type(offered) == "table" and offered or {}) do
		if type(r) == "table" and r.name == ruleset and type(r.decks) == "table" and #r.decks > 0 then offer = r.decks end
	end
	if not offer then return allowed end
	local ok, out = {}, {}
	for _, k in ipairs(offer) do ok[k] = true end
	for _, k in ipairs(allowed) do if ok[k] then out[#out + 1] = k end end
	return out
end

-- THE PICKER'S COPIES ROW. `opts` = ctrl.lobby_stack_options (one { copies, back } per count the deck on view offers), `key` = the viewed
-- back's key. The row is always there: a deck with a single count shows a greyed "x1 only" instead of a cycle, so the panel never jumps
-- between decks. Returns { single = bool, labels = { "x1", ... }, at = index of the viewed one, text = "x1 only" | nil }. PURE.
function messages.copies_row(opts, key)
	opts = type(opts) == "table" and opts or {}
	if #opts < 2 then return { single = true, labels = { "x1" }, at = 1, text = "x1 only" } end
	local labels, at = {}, 1
	for i, o in ipairs(opts) do
		labels[i] = "x" .. tostring(o.copies)
		if o.back == key then at = i end
	end
	return { single = false, labels = labels, at = at }
end

-- THE LOBBY'S DECK BACK. `preset` = ctrl.lobby_preset(settings) ({ back = the base deck's key, copies = how many copies }). The page shows
-- the base deck's back (a stack wears its base deck's back, as the picker does) and, for a stack, an "xN" badge. nil without a deck. PURE.
-- `cocktail` = nil for an ordinary deck; for a Cocktail deck { text = what the mix is } (nil text = plain). A Cocktail back never wears a
-- bare "xN" (the count says nothing about a mix): the plain one wears no badge, the advanced one the words of its slots.
function messages.lobby_deck_back(preset, cocktail)
	if type(preset) ~= "table" or type(preset.back) ~= "string" then return nil end
	if type(cocktail) == "table" then
		return { back = preset.back, badge = type(cocktail.text) == "string" and cocktail.text ~= "" and cocktail.text or nil }
	end
	local n = tonumber(preset.copies)
	return { back = preset.back, badge = n and n > 1 and ("x" .. tostring(math.floor(n))) or nil }
end

-- The slots of an advanced recipe as words: "TRIPLE RED + BLUE + RANDOM" (a slot of one copy has no count word, the free slots up to
-- COCKTAIL_SLOTS read RANDOM). `decks` = the deck keys in recipe order, name_of(key) = the deck's display name. PURE.
local COPY_WORDS = { [2] = "DOUBLE ", [3] = "TRIPLE " }
function messages.cocktail_slot_words(recipe, decks, name_of)
	local modes = messages.cocktail_parse(recipe)
	local parts = {}
	for i, m in ipairs(modes or {}) do
		if m >= 2 and #parts < messages.COCKTAIL_SLOTS then
			local name = tostring(name_of and name_of(decks[i]) or decks[i] or "?"):gsub(" Deck$", "")
			parts[#parts + 1] = (COPY_WORDS[messages.cocktail_copies(m)] or "") .. name:upper()
		end
	end
	while #parts < messages.COCKTAIL_SLOTS do parts[#parts + 1] = "RANDOM" end
	return table.concat(parts, " + ")
end

-- ONE LINE ABOUT THE SAVED MIX for the picker's Cocktail page: "MIX: STANDARD" while the host has saved none (the ruleset's own mix),
-- else "MIX: 3 DECKS" with ", 1 FORCED" when some are forced. `recipe` = view.settings.cocktail. For the advanced Cocktail
-- (`adv` = { decks, name_of }) the line lists the slots instead (cocktail_slot_words), because a copy count is part of the mix. PURE.
function messages.mix_summary(recipe, adv)
	local modes = messages.cocktail_parse(recipe)
	if not modes then return "MIX: STANDARD" end
	if type(adv) == "table" then return messages.cocktail_slot_words(recipe, adv.decks, adv.name_of) end
	local on, forced = 0, 0
	for _, m in ipairs(modes) do
		if m > 0 then on = on + 1 end
		if m >= 2 then forced = forced + 1 end
	end
	local out = "MIX: " .. on .. (on == 1 and " DECK" or " DECKS")
	if forced > 0 then out = out .. ", " .. forced .. " FORCED" end
	return out
end

-- The lobby's Deck Mode (BMP 1.0.8 lobby_options.lua:103-126): the server's lobbyState.settings.deckMode. The order is BMP's cycle order
-- (Select, Draft, Different). An older push without the field maps its `draft` flag (DRAFT when true, else SAME). PURE.
messages.DECK_MODES = { "SAME", "DRAFT", "DIFFERENT" }
function messages.deck_mode_of(s)
	s = type(s) == "table" and s or {}
	for _, m in ipairs(messages.DECK_MODES) do
		if s.deckMode == m then return m end
	end
	return s.draft == true and "DRAFT" or "SAME"
end

-- Who may pick a deck in this lobby (BMP controls.lua:57-60 + :39-46): the host unless the players draft the deck; the guest only in
-- Different. `view` = messages.lobby_view's model (or any table with is_host and settings.deck_mode). The one decision the deck box,
-- the picker, the Cocktail editor and the close-on-mode-change rule share. PURE.
function messages.deck_live(view)
	if type(view) ~= "table" then return false end
	local s = type(view.settings) == "table" and view.settings or {}
	local mode = s.deck_mode or messages.deck_mode_of(s)
	if view.is_host then return mode ~= "DRAFT" end
	return mode == "DIFFERENT"
end

-- Who may edit the Cocktail recipe: the host always (the recipe is lobby-level in Select / Draft), the guest in Different decks (the
-- recipe is then the guest's own loadout, sent with `loadout`). PURE.
function messages.cocktail_editable(view)
	if type(view) ~= "table" then return false end
	return view.is_host == true or messages.deck_live(view)
end

-- What a lobbyState changes on screen for the seat that holds `prev` (the view before) and `now` (the view after), given which of our
-- screens are up. Returns close_picker, close_cocktail. BMP closes a guest's menus when the mode flips (action_handlers.lua:611-613); the
-- picker also closes whenever this seat may no longer pick (a refused loadout / lobbySettings can never be sent from it). A pure function
-- of two pushed models -- no native table is read. PURE.
function messages.stale_screens(prev, now, picker_up, cocktail_up)
	local flipped = type(prev) == "table" and type(now) == "table" and not now.is_host
		and (prev.settings or {}).deck_mode ~= (now.settings or {}).deck_mode
	local live = messages.deck_live(now)
	return picker_up == true and (flipped or not live), cocktail_up == true and flipped
end

-- PRESENCE NOTICE. The line the player in the lobby reads when the OTHER player leaves, joins, drops or comes back. Server-vs-server:
-- `prev` is the view of the lobbyState before, `now` the view of the one just taken in (both messages.lobby_view models); nothing native
-- is asked. nil prev (the first push) or another lobby code = no notice. Wording is BMP's: the disconnect / reconnect overlays
-- (action_handlers.lua:164,174: "Opponent disconnected, waiting for reconnection..." / "Opponent reconnected!") and the "<name> -- left ..."
-- shape of k_end_player_left (localization/en-us.lua:1710). Returns the line, or nil. PURE.
function messages.presence_notice(prev, now)
	if type(prev) ~= "table" or type(now) ~= "table" or prev.code ~= now.code then return nil end
	if now.is_host then
		if prev.guest_present and not now.guest_present then return tostring(prev.guest_name) .. " -- left the lobby" end
		if now.guest_present and not prev.guest_present then return tostring(now.guest_name) .. " -- joined the lobby" end
		if now.guest_present and now.guest_away and not prev.guest_away then return table.concat(messages.AWAY_LINES, " ") end
		if now.guest_present and prev.guest_away and not now.guest_away then return table.concat(messages.BACK_LINES, " ") end
		return nil
	end
	if now.host_away and not prev.host_away then return table.concat(messages.AWAY_LINES, " ") end
	if prev.host_away and not now.host_away then return table.concat(messages.BACK_LINES, " ") end
	return nil
end

-- The createLobby body. `opts.lab` asks the server for a Lab lobby (the Lab menu's PLAY WITH A FRIEND); anything else sends the plain
-- body, byte for byte what every other create sends. PURE.
function messages.create_lobby_fragment(opts)
	if type(opts) ~= "table" then return "" end
	local out = ""
	if opts.lab == true then out = out .. ',"lab":true' end
	if opts.practice == true then out = out .. ',"practice":true' end
	return out
end

-- One seat's deck and stake keys as the SERVER sent them (lobbyState.host/guest.deck / .stake); each is nil when the server holds
-- the seat's pick back from this viewer (a Different-decks lobby shows only your own). PURE.
local function seat_pick(seat, field)
	if type(seat) == "table" and type(seat[field]) == "string" and seat[field] ~= "" then return seat[field] end
	return nil
end

-- The view model of a lobbyState push {code,host:{name}, guest:{name}|null, settings:{ruleset,deck,stake,draft,deckMode}}.
-- The role is the SERVER's word: the push's trailing "role":"host"|"guest" (C1). `fallback_role` (a matchResume's role) is used
-- only when the push carries none; there is NO name comparison -- with neither, role is nil and is_host false.
-- nil for a malformed push. (The third parameter is ignored; kept so older callers need no change.)
function messages.lobby_view(push, fallback_role, _unused)
	if type(push) ~= "table" or type(push.code) ~= "string" then return nil end
	local host = type(push.host) == "table" and push.host.name or nil
	local guest = type(push.guest) == "table" and push.guest.name or nil
	local role = push.role
	if role ~= "host" and role ~= "guest" then
		role = (fallback_role == "host" or fallback_role == "guest") and fallback_role or nil
	end
	local s = type(push.settings) == "table" and push.settings or {}
	local ready = type(push.guest) == "table" and push.guest.ready == true -- a push without the field reads as not ready
	return {
		code = push.code, role = role, is_host = role == "host",
		host_name = host or "", guest_name = guest or "", guest_present = guest ~= nil, guest_ready = ready,
		-- away: the SERVER's word that a player's connection is down inside its grace window (lobbyState.host/guest.away); absent = false
		-- joker: the avatar joker key the SERVER holds for each seat (lobbyState.host/guest.joker); absent (an older server) = "j_joker"
		host_joker = messages.avatar_joker(type(push.host) == "table" and push.host.joker or nil),
		guest_joker = messages.avatar_joker(type(push.guest) == "table" and push.guest.joker or nil),
		host_away = type(push.host) == "table" and push.host.away == true,
		guest_away = type(push.guest) == "table" and push.guest.away == true,
		-- overlay: the SERVER's flag that a seat shows itself on a stream overlay (lobbyState.host/guest.overlay); absent = false.
		-- overlay_me / overlay_opp are the same two flags by this seat's role (nil role = no seat, both false).
		host_overlay = type(push.host) == "table" and push.host.overlay == true,
		guest_overlay = type(push.guest) == "table" and push.guest.overlay == true,
		overlay_me = (role == "host" and type(push.host) == "table" and push.host.overlay == true)
			or (role == "guest" and type(push.guest) == "table" and push.guest.overlay == true),
		overlay_opp = (role == "host" and type(push.guest) == "table" and push.guest.overlay == true)
			or (role == "guest" and type(push.host) == "table" and push.host.overlay == true),
		-- can_start: the SERVER's start rule for this recipient (lobbyState.canStart: the host alone, or with a ready guest). The
		-- START GAME button follows this flag only; a push without it (an older server) reads as false.
		can_start = push.canStart == true,
		-- mode: the SERVER's word for the game this lobby would start now ("solo" | "pair" | "royale", lobbyState.mode, present exactly when
		-- the lobby lists seats); absent from an older server and from a pair's lobby = nil. The Game Mode plate reads it (menus.game_mode_part).
		mode = type(push.mode) == "string" and push.mode or nil,
		-- royale_losers: the SERVER's word for who loses a life in a Battle Royale lobby (lobbyState.royaleLosers); nil in any other lobby
		-- and from a server that has no such choice.
		royale_losers = type(push.royaleLosers) == "string" and push.royaleLosers or nil,
		-- start_blocker: the SERVER's plain-English reason this lobby's game mode cannot start with the players present
		-- (lobbyState.startBlocker, absent when nothing about the mode blocks; canStart is false whenever it is present). The
		-- status line shows it word for word (ui_comp_core.lobby_status_text); the mod never works out such a reason itself.
		start_blocker = type(push.startBlocker) == "string" and push.startBlocker ~= "" and push.startBlocker or nil,
		-- lab: the SERVER's word that this is a Lab lobby (lobbyState.lab, set when the host created it from the Lab menu); absent (an
		-- older server, a normal lobby) = false. The lobby page's LAB tag reads this flag only, never the button the host pressed.
		lab = push.lab == true,
		-- practice: the SERVER's word that this lobby was opened by PRACTICE (lobbyState.practice, true only then); absent = false.
		-- The Game Mode plate, the lobby-code box and the status line read this flag only, never the button that was pressed.
		practice = push.practice == true,
		-- each seat's own deck and stake keys (lobbyState.host/guest.deck / .stake), nil when the server does not show them to us
		host_deck = seat_pick(push.host, "deck"), host_stake = seat_pick(push.host, "stake"),
		guest_deck = seat_pick(push.guest, "deck"), guest_stake = seat_pick(push.guest, "stake"),
		-- rev: the settings revision the server stamps (absent from an older server = nil); the guest's ready{true} carries it back
		-- cocktail: the host's Cocktail recipe string ("" = the ruleset's own recipe; also what an older server's push reads as)
		-- deck_mode: SAME | DRAFT | DIFFERENT (messages.deck_mode_of); draft stays the derived flag (true only for DRAFT). In DIFFERENT the
		-- push's deck / stake / cocktail / effective are THIS seat's own loadout.
		settings = { ruleset = s.ruleset, deck = s.deck, stake = s.stake, deck_mode = messages.deck_mode_of(s),
			draft = messages.deck_mode_of(s) == "DRAFT", rev = tonumber(s.rev),
			cocktail = type(s.cocktail) == "string" and s.cocktail or "" },
	}
end

-- THE COCKTAIL RECIPE (pure). The messages string is BMP's lobby format (ZZ_cocktail.lua, the lobby UI's recipe save, mirrored by the
-- server's DeckComposer.slots): one character per deck of the server's cocktail order, each 0 (off), 1 (allowed) or 2 (forced), then
-- "S" (deck stickers shown) or "H" (hidden). "" = the ruleset's own recipe. The server owns the deck order and validates the string
-- (a refusal arrives as an error push); the mod only edits modes and sends the string back. A string with no modes is nothing to send.
-- Digits: 0 off, 1 allowed, 2 forced (1 copy), 3 forced (2 copies), 4 forced (3 copies). A server with repeats off only sends 0-2.
-- An optional last digit 1-3 is the host's deck-copies cap (1 off, 2, 3); absent = the ruleset's default (the offer's cocktailRepeatCap).
messages.COCKTAIL_PATTERN = "^[0-4]+[SH][123]?$"
messages.COCKTAIL_SLOTS = 3 -- the decks a Cocktail run plays as (DeckLoadout); the menu's "N / slots" total

-- How many copies of its deck a digit stands for: off 0, allowed 1, forced 1, then 2 and 3. PURE.
function messages.cocktail_copies(mode)
	if mode == 3 then return 2 elseif mode == 4 then return 3 elseif mode == 0 then return 0 end
	return 1
end

-- The digit for `n` copies; n = 1 keeps the forced flag it had (`forced`), more copies are always forced. PURE.
function messages.cocktail_mode_for(n, forced)
	if n <= 0 then return 0 elseif n == 1 then return forced and 2 or 1 end
	return math.min(n, 3) + 1
end

-- The offer's Cocktail parts for `ruleset` as { [deck key] = { max, refusal? } }, or nil when the offer sent none (repeats off). PURE.
function messages.cocktail_parts_of(offers, ruleset)
	for _, o in ipairs(type(offers) == "table" and offers or {}) do
		if type(o) == "table" and o.name == ruleset then
			if type(o.cocktailParts) ~= "table" then return nil end
			local out = {}
			for _, p in ipairs(o.cocktailParts) do
				if type(p) == "table" and type(p.key) == "string" then
					out[p.key] = { max = tonumber(p.maxCopies) or 0, refusal = type(p.refusal) == "string" and p.refusal ~= "" and p.refusal or nil }
				end
			end
			return out
		end
	end
	return nil
end

-- One tile's facts from its digit and its part (nil part = repeats off: cap 1, never greyed). PURE.
--   { copies, cap, can_add, grey, refusal }
-- grey: the deck is never a part (cap 0), or the next copy is over the cap and the server gave a reason. The server stays the judge.
function messages.cocktail_tile(mode, part)
	local copies = messages.cocktail_copies(mode)
	local cap = part and math.min(part.max, messages.COCKTAIL_SLOTS) or 1
	local refusal = part and part.refusal or nil
	local grey = part ~= nil and ((copies == 0 and cap < 1) or (cap >= 2 and copies >= cap))
	return { copies = copies, cap = cap, can_add = copies < cap, grey = grey, refusal = grey and refusal or nil }
end

-- The digit a click asks for on a tile, or nil when nothing may change. With a cap of 1 or less this is the old toggle (the caller's
-- next_mode); with a higher cap each click adds one copy and stops at the cap. PURE.
-- The digit steps up by one: 0 -> 1 -> 2 -> 3 -> 4. It stops at the cap, and refuses a forced step that would pass the slots
-- (`forced_total` = the forced copies in the whole recipe now). The exact inverse of cocktail_remove. PURE.
function messages.cocktail_add(mode, part, forced_total)
	local t = messages.cocktail_tile(mode, part)
	if t.cap < 1 or mode >= 4 then return nil end
	local new = mode + 1
	if messages.cocktail_copies(new) > t.cap then return nil end
	if new >= 2 then
		local before = mode >= 2 and messages.cocktail_copies(mode) or 0
		if (forced_total or 0) - before + messages.cocktail_copies(new) > messages.COCKTAIL_SLOTS then return nil end
	end
	return new
end

-- The digit after removing one copy (right-click or the minus): 4 -> 3 -> 2 -> 1 -> 0, 0 -> nil. PURE.
function messages.cocktail_remove(mode)
	if mode <= 0 then return nil end
	return mode - 1
end

-- The forced copies in `modes` (only the forced digits count toward the slots). PURE.
function messages.cocktail_forced_total(modes)
	local n = 0
	for _, m in ipairs(type(modes) == "table" and modes or {}) do
		if m >= 2 then n = n + messages.cocktail_copies(m) end
	end
	return n
end

function messages.cocktail_valid(c)
	return type(c) == "string" and c:match(messages.COCKTAIL_PATTERN) ~= nil
end

-- The modes of a recipe string as ({ 0|1|2|3|4, ... }, sticker_shown, cap), or nil for "" / an invalid string. `cap` is the optional
-- trailing deck-copies digit (1-3), nil when the string has none.
function messages.cocktail_parse(c)
	if not messages.cocktail_valid(c) then return nil end
	local digits, flag, cap = c:match("^([0-4]+)([SH])([123]?)$")
	local modes = {}
	for i = 1, #digits do modes[i] = tonumber(digits:sub(i, i)) end
	return modes, flag == "S", tonumber(cap)
end

-- The recipe string of `modes` (a list of 0-4), the sticker flag and the optional deck-copies cap (1-3; nil = leave it off the string);
-- nil when `modes` is empty or holds anything else. The inverse of messages.cocktail_parse.
function messages.cocktail_format(modes, stickers, cap)
	if type(modes) ~= "table" or #modes == 0 then return nil end
	if cap ~= nil and cap ~= 1 and cap ~= 2 and cap ~= 3 then return nil end
	local out = {}
	for i, m in ipairs(modes) do
		if m ~= 0 and m ~= 1 and m ~= 2 and m ~= 3 and m ~= 4 then return nil end
		out[i] = tostring(m)
	end
	return table.concat(out) .. (stickers and "S" or "H") .. (cap and tostring(cap) or "")
end

-- The cap a recipe plays under: its own suffix, else the offer's default, else 1 (off). PURE.
function messages.cocktail_cap(recipe_cap, default_cap)
	local c = recipe_cap or default_cap
	if c == 2 or c == 3 then return c end
	return 1
end

-- `modes` with every forced digit that stands for more than `cap` copies lowered to the cap (cap 1 = a single forced copy). Allowed (1)
-- and off (0) digits are untouched. Returns a new list. PURE.
function messages.cocktail_clamp(modes, cap)
	local out = {}
	for i, m in ipairs(type(modes) == "table" and modes or {}) do
		if m >= 2 and messages.cocktail_copies(m) > cap then m = messages.cocktail_mode_for(cap, true) end
		out[i] = m
	end
	return out
end

-- The offer's default deck-copies cap for `ruleset` (RulesetOffer.cocktailRepeatCap), or nil. PURE.
function messages.cocktail_default_cap_of(offers, ruleset)
	for _, o in ipairs(type(offers) == "table" and offers or {}) do
		if type(o) == "table" and o.name == ruleset then return tonumber(o.cocktailRepeatCap) end
	end
	return nil
end

-- The ready body fragment: ready{ready=false} is bare; ready{true} carries the latest settings `rev` when the server sent one. PURE.
function messages.ready_fragment(ready, rev)
	if ready == false then return ',"ready":false' end
	local r = tonumber(rev)
	-- the revision is written %.0f (see messages.on_view_field: a 32-bit %d cuts big numbers on some LuaJIT builds)
	if r and r == math.floor(r) then return string.format(',"ready":true,"rev":%.0f', r) end
	return ',"ready":true'
end

-- The native stake indices (G.P_STAKES[key].order) of every stake the server accepts, ascending: the picker's stake cycle.
-- `stakes` = the generated stakes list, `p_stakes` = G.P_STAKES. A stake the native game has no entry for is skipped. PURE.
function messages.legal_stake_indices(stakes, p_stakes)
	local out = {}
	if type(p_stakes) ~= "table" then return out end
	for _, w in ipairs(messages.lobby_stakes(stakes)) do
		local st = p_stakes[messages.stake_native_key(w)]
		if type(st) == "table" and type(st.order) == "number" then out[#out + 1] = st.order end
	end
	table.sort(out)
	return out
end

-- The stake names the lobby messages carries ("WHITE", "SPECTRAL_PLUS"), in level order, from the generated stakes list
-- ({key="stake_white"}, ...). PURE.
function messages.lobby_stakes(stakes)
	local out = {}
	for _, s in ipairs(type(stakes) == "table" and stakes or {}) do
		if type(s) == "table" and type(s.key) == "string" then out[#out + 1] = (s.key:gsub("^stake_", ""):upper()) end
	end
	return out
end

-- The settings the host's NEXT press on `field` ("ruleset" | "deck" | "stake") asks for, from the latest
-- server settings `cur` ({ruleset, deck, stake, draft}). One field changes; a ruleset change keeps the deck when the new
-- ruleset allows it, else takes its first deck. ctx = { offered, bundles, decks, stakes } (the generated lists). PURE;
-- nil when the field has nothing to cycle to.
function messages.lobby_next(field, cur, ctx)
	if type(cur) ~= "table" or type(ctx) ~= "table" then return nil end
	local mode = cur.deck_mode or messages.deck_mode_of(cur)
	local s = { ruleset = cur.ruleset, deck = cur.deck, stake = cur.stake, deck_mode = mode, draft = mode == "DRAFT" }
	if field == "ruleset" then
		s.ruleset = messages.lobby_cycle(ctx.offered, cur.ruleset, ctx.bundles)
		local decks = messages.lobby_decks(ctx.offered, ctx.bundles, s.ruleset, ctx.decks)
		local keep = false
		for _, k in ipairs(decks) do if k == s.deck then keep = true end end
		if not keep then s.deck = decks[1] end
	elseif field == "deck" then
		local decks = messages.lobby_decks(ctx.offered, ctx.bundles, cur.ruleset, ctx.decks)
		if #decks == 0 then return nil end
		s.deck = messages.next_choice(decks, cur.deck)
	elseif field == "stake" then
		local stakes = messages.lobby_stakes(ctx.stakes)
		if #stakes == 0 then return nil end
		s.stake = messages.next_choice(stakes, cur.stake)
	else
		return nil
	end
	return s
end

-- The lobbySettings body fragment for `s` = {ruleset, deck?, stake?, cocktail?}: nil without a ruleset. PURE. The deck mode and the
-- match rules are the ruleset's: the mod never sends deckMode, draft or rules (the server reads the mode from the ruleset).
-- cocktail: nil = leave the host's recipe as it is (the field is not sent); "" = go back to the ruleset's own recipe; a recipe string
-- (messages.cocktail_valid) = that recipe. Any other cocktail value makes the whole change unsendable (nil), never a half-sent change.
function messages.lobby_settings_fragment(s)
	if type(s) ~= "table" or type(s.ruleset) ~= "string" or s.ruleset == "" then return nil end
	if s.cocktail ~= nil and s.cocktail ~= "" and not messages.cocktail_valid(s.cocktail) then return nil end
	local f = ',"ruleset":"' .. messages.json_escape(s.ruleset) .. '"'
	if type(s.deck) == "string" and s.deck ~= "" then f = f .. ',"deck":"' .. messages.json_escape(s.deck) .. '"' end
	if type(s.stake) == "string" and s.stake ~= "" then f = f .. ',"stake":"' .. messages.json_escape(s.stake) .. '"' end
	if s.cocktail ~= nil then f = f .. ',"cocktail":"' .. messages.json_escape(s.cocktail) .. '"' end
	return f
end

-- ---- the lobby's native deck + stake picker (the vanilla run-setup screen) ----------------------------------------
-- The server's stake spelling ("WHITE", "SPECTRAL_PLUS") and the native stake key ("stake_white") of the same stake.
function messages.stake_native_key(stake)
	if type(stake) ~= "string" or stake == "" then return nil end
	return "stake_" .. stake:lower()
end

function messages.stake_messages_key(native)
	if type(native) ~= "string" or native:sub(1, 6) ~= "stake_" or #native == 6 then return nil end
	return native:sub(7):upper()
end

-- The native back ("b_red") of a server deck key ("d_red"), and the other way round, from the generated decks. nil when unknown.
function messages.deck_back_of(decks, key)
	for _, d in ipairs(type(decks) == "table" and decks or {}) do
		if type(d) == "table" and d.key == key and type(d.back) == "string" then return d.back end
	end
	return nil
end

function messages.deck_key_of_back(decks, back)
	for _, d in ipairs(type(decks) == "table" and decks or {}) do
		if type(d) == "table" and d.back == back and type(d.key) == "string" then return d.key end
	end
	return nil
end

-- ---- stacked decks: a base deck and its x2 / x3 copies are ONE entry in the picker -------------------------------------
-- The generated deck rows say it: a stacked row carries `stackOf` (the base deck's key) and `copies` (2, 3). The mapping is read from those
-- fields only, never from a key prefix or a name. PURE.
local function deck_row(decks, key)
	for _, d in ipairs(type(decks) == "table" and decks or {}) do
		if type(d) == "table" and d.key == key then return d end
	end
	return nil
end

-- The base deck key and the copy count of a deck key: a stacked row answers its stackOf + copies, any other deck is its own base at x1.
function messages.stack_of(decks, key)
	local d = deck_row(decks, key)
	if d and type(d.stackOf) == "string" and d.stackOf ~= "" and type(d.copies) == "number" then return d.stackOf, d.copies end
	return key, 1
end

-- `allowed` (the lobby's deck keys) without the stacked rows: what the picker's deck cycle lists, in the allow-list's order.
function messages.picker_decks(decks, allowed)
	local out = {}
	for _, k in ipairs(type(allowed) == "table" and allowed or {}) do
		local d = deck_row(decks, k)
		if not (d and type(d.stackOf) == "string" and d.stackOf ~= "") then out[#out + 1] = k end
	end
	return out
end

-- The copy choices of `base`: { { copies = 1, key = base }, { copies = 2, key = <the x2 row> }, ... }, only the counts that exist as generated
-- rows AND are in `allowed` (a variant outside the ruleset's allow-list is not offered), ascending. The base itself is always first. A
-- base with no variants answers a single entry.
function messages.stack_options(decks, allowed, base)
	local ok = {}
	for _, k in ipairs(type(allowed) == "table" and allowed or {}) do ok[k] = true end
	local out = { { copies = 1, key = base } }
	for _, d in ipairs(type(decks) == "table" and decks or {}) do
		if type(d) == "table" and d.stackOf == base and type(d.copies) == "number" and d.copies >= 2 and ok[d.key] then
			out[#out + 1] = { copies = d.copies, key = d.key }
		end
	end
	table.sort(out, function(a, b) return a.copies < b.copies end)
	return out
end

-- The lobbySettings the picker's SELECT asks for: the latest server settings `cur` with only the deck and stake replaced by the
-- picked native back and native stake key. Refuses (nil, plain-English why) a deck the lobby's ruleset does not allow or a stake the
-- server has no name for, so a legal-looking pick can never go out as an illegal settings change. ctx as messages.lobby_next. PURE.
function messages.lobby_pick(cur, back, stake_native, ctx)
	if type(cur) ~= "table" or type(ctx) ~= "table" or type(cur.ruleset) ~= "string" then return nil, "the lobby is not ready" end
	local deck = messages.deck_key_of_back(ctx.decks, back)
	local legal = false
	if deck then
		for _, k in ipairs(messages.lobby_decks(ctx.offered, ctx.bundles, cur.ruleset, ctx.decks)) do
			if k == deck then legal = true end
		end
	end
	if not legal then return nil, "that deck is not available in this lobby" end
	local stake = messages.stake_messages_key(stake_native)
	local known = false
	for _, k in ipairs(messages.lobby_stakes(ctx.stakes)) do
		if k == stake then known = true end
	end
	if not known then return nil, "that stake is not available in this lobby" end
	local mode = cur.deck_mode or messages.deck_mode_of(cur)
	return { ruleset = cur.ruleset, deck = deck, stake = stake, deck_mode = mode, draft = mode == "DRAFT" }
end

-- The guest's loadout action body (a fragment after "type", like messages.lobby_settings_fragment) for `s` = { deck, stake?, cocktail? }:
-- deck is required (a server deck key), stake optional (a server stake name), cocktail optional (a recipe string, messages.cocktail_valid;
-- it only matters on the Cocktail deck). nil when the deck is missing or the cocktail is not a valid recipe -- never a half-sent pick,
-- the same rule as the host's builder. PURE.
function messages.loadout_body(s)
	if type(s) ~= "table" or type(s.deck) ~= "string" or s.deck == "" then return nil end
	if s.cocktail ~= nil and s.cocktail ~= "" and not messages.cocktail_valid(s.cocktail) then return nil end
	local f = ',"deck":"' .. messages.json_escape(s.deck) .. '"'
	if type(s.stake) == "string" and s.stake ~= "" then f = f .. ',"stake":"' .. messages.json_escape(s.stake) .. '"' end
	if s.cocktail ~= nil then f = f .. ',"cocktail":"' .. messages.json_escape(s.cocktail) .. '"' end
	return f
end

-- The loadout a guest's picker SELECT asks for: the picked deck and stake (`picked`, from messages.lobby_pick) and the seat's own Cocktail
-- recipe (`cur.cocktail`, this seat's recipe in the push) when the pick is the Cocktail deck. PURE.
function messages.loadout_of_pick(picked, cur, is_cocktail)
	if type(picked) ~= "table" then return nil end
	local out = { deck = picked.deck, stake = picked.stake }
	-- the seat's recipe rides along on any pick the caller marks a Cocktail (is_cocktail, from the deck's content row)
	if is_cocktail == true and type(cur) == "table" and messages.cocktail_valid(cur.cocktail) then out.cocktail = cur.cocktail end
	return out
end

-- Narrow the native deck pool to the decks the lobby's ruleset allows (show_decks first, so an allowed deck an earlier
-- filter took out comes back), then drop every back the server has no deck for (another mod's, a vanilla one it does not
-- list): the picker offers only what the server accepts. pool = G.P_CENTER_POOLS.Back, centers = G.P_CENTERS.
-- Returns the number of entries left. A RENDERER over the allow-list; the caller restores its own snapshot.
function messages.restrict_pool(pool, centers, decks, allowed)
	if type(pool) ~= "table" then return 0 end
	messages.show_decks(pool, centers, decks, allowed)
	local keep = {}
	for _, k in ipairs(allowed or {}) do
		local b = messages.deck_back_of(decks, k)
		if b then keep[b] = true end
	end
	-- By KEY, not table identity: a mod that swaps a center's table or lists a back twice must not drop a deck the server offers.
	local seen = {}
	for i = #pool, 1, -1 do
		local c = pool[i]
		if not (type(c) == "table" and keep[c.key]) or seen[c.key] then table.remove(pool, i) else seen[c.key] = true end
	end
	return #pool
end

-- The name a player reads for a ruleset: its displayName when the offer carries one, else the key.
function messages.ruleset_label(offered, name)
	for _, r in ipairs(type(offered) == "table" and offered or {}) do
		if type(r) == "table" and r.name == name and type(r.displayName) == "string" and r.displayName ~= "" then
			return r.displayName
		end
	end
	return tostring(name)
end

-- A player-facing line for a refused joinLobby / createLobby reply (reason key + the server's text). Pure.
function messages.lobby_error_text(code, key, message)
	if key == "noSuchLobby" then
		return "no lobby with the code " .. tostring(code) .. " - check it and try again"
	end
	local m = tostring(message or "")
	if m == "" then m = "the server did not answer" end
	return m
end

-- C3: a player name as the server accepts it -- trimmed, 1..16 code points. Returns the trimmed name, or nil + the plain reason. PURE.
function messages.clean_name(name)
	local s = type(name) == "string" and name:match("^%s*(.-)%s*$") or ""
	if s == "" then return nil, "a name must be 1 to 16 characters" end
	local n = 0
	for _ in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do n = n + 1 end
	if n > 16 then return nil, "a name must be 1 to 16 characters" end
	return s
end

-- The player's avatar colour as the server accepts it (BMP 1.0.6 config.blind_col, parseName action_handlers.lua:185-190): a whole number
-- clamped into 1..25, anything else BMP's default 1. The one cosmetic choice that rides the login body and setName. PURE.
function messages.avatar_col(v)
	if type(v) == "number" and v % 1 == 0 then return math.max(1, math.min(25, v)) end
	return 1
end

-- The player's avatar joker as the server accepts it (state/AvatarJoker.clean): a joker key "j_" plus 1 to 48 of a-z, 0-9 and "_",
-- anything else BMP's default avatar "j_joker". The pick rides the auth line and setName; every seat's card is drawn from the key the
-- server echoes in lobbyState (host.joker / guest.joker), never from this function's answer for another player. PURE.
messages.AVATAR_JOKER = "j_joker"
function messages.avatar_joker(v)
	if type(v) ~= "string" then return messages.AVATAR_JOKER end
	local s = v:match("^%s*(.-)%s*$")
	if #s >= 3 and #s <= 50 and s:match("^j_[a-z0-9_]+$") then return s end
	return messages.AVATAR_JOKER
end

-- ---- The seats of a match (n-seat spec section 7, B1) ----------------------------------------------------------------------------------
-- The mod keeps ONE roster per match: every OTHER seat as the server named it, keyed by playerId, plus the id of the seat that is the
-- current target. A row is { id, name, lives, col, opp, overlay, out }:
--   name / lives / col  from the matchStart (and later pushes), opp = the last opponentUpdate summary table (its identity changes only when
--   something in it changed), overlay = the stream flag, out = the seat is eliminated (the row stays: SeatEliminated never removes it).
-- At two seats (and alone) the roster is the one other seat and the target is that seat, so messages.match_opponent answers exactly what
-- the old flat fields (opponent / opponent_id / oppLives / opp_col / opp / opp_overlay on the match) held. Those fields are not stored on a
-- match any more, and nothing answers a read of them: every reader asks messages.match_opponent for the row and reads the row's own fields.
-- The mod ranks nothing, sorts nothing and picks no target: every value here is a push as received.
-- All functions take the match table and write plain data into it; no G, no socket. PURE.
-- The flat field names a hand-built match table (the specs build them) may still carry, and the row field each one is.
local FLAT_FIELD = { opponent = "name", opponent_id = "id", oppLives = "lives", opp_col = "col", opp = "opp", opp_overlay = "overlay" }

local function nonempty_string(s) return type(s) == "string" and s ~= "" and s or nil end

-- The flat fields a hand-built match table (the specs build them) carries, as one row; nil when it carries none.
local function flat_row(match)
	local id, name, lives, col, opp, overlay = rawget(match, "opponent_id"), rawget(match, "opponent"), rawget(match, "oppLives"),
		rawget(match, "opp_col"), rawget(match, "opp"), rawget(match, "opp_overlay")
	if id == nil and name == nil and lives == nil and col == nil and opp == nil and overlay == nil then return nil end
	return { id = id or "", name = name, lives = lives, col = col, opp = opp, overlay = overlay, out = false }
end

-- A match table with no roster (hand-built) becomes one with a roster of its one flat row; a real match already has one. Returns the match.
local function with_roster(match)
	if rawget(match, "roster") ~= nil then return match end
	local row = flat_row(match) or { id = "", out = false }
	for key in pairs(FLAT_FIELD) do match[key] = nil end
	match.roster, match.target = { [row.id] = row }, row.id
	match.mode = match.mode or (match.solo == true and "solo" or "pair")
	return match
end

-- The seat a push names. No id = the current target. At a pair or alone the one other seat answers whatever id the push carries; at a game of
-- three or more a seat the roster does not know is added bare when `create` is set (a late push never drops a seat), else nil.
-- The roster is every OTHER seat: a push naming `self_id` (our own playerId; nil = unknown) never finds, creates or touches a row.
local function seat_for(match, id, create, self_id)
	local roster = match.roster
	if id == nil then id = match.target end
	if id ~= nil and id == self_id then return nil end
	if id ~= nil and roster[id] ~= nil then return roster[id] end
	if match.mode ~= "royale" then
		local only = next(roster)
		if only ~= nil and next(roster, only) == nil then return roster[only] end
	end
	if create and id ~= nil then
		roster[id] = { id = id, out = false }
		return roster[id]
	end
	return nil
end

-- THE one rule for applying a start (matchStart, whether it opens a match or a reconnect restates it): the start's own flags, the seats it
-- lists, then the target. At a pair or alone the target is the one other seat (the start's opponent, "" when it names none). At a game of
-- three or more the target is the start's opponent or NOTHING: a restated start that names none clears the target, and the seats carry every
-- seat's lives (oppLives is the pair's field and is never written there).
--   CLASS: two readers of one push (a new start and a reconnect's restated start) applying it by two rules.
-- MY lives: a restated start (a reconnect) can carry a lower number (a life lost while away). "Did my lives move" is the number the match held
-- vs the one this start carries, both the server's; it goes to messages.my_lives_moved(before, after), the one cue path the lives pushes
-- use (lib/hooks/match_push.lua installs it). A fresh match held no number: no cue.
local function apply_start(match, d, solo, self_id)
	local lives_before = match.yourLives
	match.yourLives = d.yourLives or match.yourLives
	local moved = messages.my_lives_moved
	if type(lives_before) == "number" and type(match.yourLives) == "number" and match.yourLives ~= lives_before
		and type(moved) == "function" then
		pcall(moved, lives_before, match.yourLives)
	end
	match.mode = d.mode or match.mode or (solo and "solo" or "pair")
	-- my own avatar joker as the server holds it (MatchStart.yourJoker): the in-match Lobby Info draws it, never the local config pick
	if d.yourJoker ~= nil or match.your_joker == nil then match.your_joker = messages.avatar_joker(d.yourJoker) end
	if d.agreementsOffered ~= nil then match.agreements_offered = d.agreementsOffered ~= false
	elseif match.agreements_offered == nil then match.agreements_offered = true end
	messages.match_take_seats(match, d.seats, self_id)
	local id = nonempty_string(d.opponent) or ""
	if match.mode == "royale" then
		local row = id ~= "" and seat_for(match, id, true, self_id) or nil
		match.target = row ~= nil and row.id or nil
		if row == nil then return end
		row.name = nonempty_string(d.opponentName) or row.name or d.opponent
		if row.col == nil then row.col = messages.avatar_col(d.oppCol) end -- the seat entry carries its own colour (SeatSummary.col); the start's oppCol only fills a seat that sent none
		if row.joker == nil then row.joker = messages.avatar_joker(d.oppJoker) end -- likewise the avatar joker (SeatSummary.joker first)
		return
	end
	local row = seat_for(match, id, true, self_id)
	if row == nil then match.target = nil; return end
	match.target = row.id
	row.name = nonempty_string(d.opponentName) or row.name or d.opponent -- the name, else the id
	if solo then row.lives = nil elseif d.oppLives ~= nil then row.lives = d.oppLives end
	if d.oppCol ~= nil or row.col == nil then row.col = messages.avatar_col(d.oppCol) end -- the avatar colour, from the push only (BMP blind_col)
	if d.oppJoker ~= nil or row.joker == nil then row.joker = messages.avatar_joker(d.oppJoker) end -- the avatar joker, from the push only (BMP preferred_joker)
end

-- A new match from a matchStart push (and the solo flag the view carries). The roster: every seat of `seats` (a game of three or more), plus
-- the opponent the start names (a pair, alone, or the target a larger game opens on). target = that opponent, nil when the start names none.
function messages.match_new(d, solo, self_id)
	local match = { roster = {} }
	apply_start(match, d, solo, self_id)
	return match
end

-- The other seats of a start: add or refresh one row per entry. Lives, the dead flag and the summary come from the server; nothing is kept
-- from an earlier start for a seat the entry names. An entry naming `self_id` is not another seat and is skipped.
-- The seat's avatar colour (SeatSummary.col) goes through messages.avatar_col like the start's oppCol; an entry with none keeps the row's colour.
-- The seat's avatar joker (SeatSummary.joker) goes through messages.avatar_joker the same way.
function messages.match_take_seats(match, seats, self_id)
	for _, s in ipairs(type(seats) == "table" and seats or {}) do
		if type(s) == "table" and type(s.playerId) == "string" and s.playerId ~= self_id then
			local row = match.roster[s.playerId] or { id = s.playerId }
			match.roster[s.playerId] = row
			row.name, row.lives, row.out = s.name, s.lives, s.dead == true
			if s.col ~= nil then row.col = messages.avatar_col(s.col) end
			if s.joker ~= nil then row.joker = messages.avatar_joker(s.joker) end
			if type(s.summary) == "table" then
				local opp = messages.opp_of(s.summary)
				if not messages.opp_same(row.opp, opp) then row.opp = opp end
			end
		end
	end
end

-- THE accessor: the row of the target seat (see above), nil when there is no target (a larger game where the server named none) or no match.
-- A match table with no roster (the specs build them by hand) answers from its flat fields, as the old readers did.
function messages.match_opponent(match)
	if type(match) ~= "table" then return nil end
	local roster = rawget(match, "roster")
	if roster == nil then return flat_row(match) end
	local target = rawget(match, "target")
	return target ~= nil and roster[target] or nil
end

-- A resumed match's start (the reconnect snapshot): the same match, refreshed. Lives, the seats and the start's own flags; never a new match.
-- The start is applied by the one rule a new match uses (apply_start).
function messages.match_take_resume(match, d, self_id)
	with_roster(match)
	apply_start(match, d, rawget(match, "solo") == true, self_id)
end

-- An opponentUpdate push: the named seat's lives and its summary. Returns the row (nil: no seat to put it on).
function messages.match_take_update(match, d, self_id)
	with_roster(match)
	local row = seat_for(match, d.playerId, true, self_id)
	if row == nil then return nil end
	row.lives = d.lives or row.lives
	local opp = messages.opp_of(d)
	if not messages.opp_same(row.opp, opp) then row.opp = opp end
	return row
end

-- The target seat's lives (pvpResult, matchResult). No target = nothing to set.
function messages.match_set_opp_lives(match, lives)
	with_roster(match)
	local row = messages.match_opponent(match)
	if row ~= nil then row.lives = lives end
end

-- The target's summary after a pvpResult: a NEW table (the HUD juices once on it) with the final score, the PvP flag and the ante.
-- Returns true when there is a target to put it on.
function messages.match_take_final_score(match, score, ante)
	with_roster(match)
	local row = messages.match_opponent(match)
	if row == nil then return false end
	local o = {}
	for k, v in pairs(row.opp or {}) do o[k] = v end
	o.roundScore, o.pvpBlind = score, true
	if o.ante == nil then o.ante = ante end
	row.opp = o
	return true
end

-- An opponentOverlay push: the flag of the seat it names (no id = the target; the pair's one other seat).
function messages.match_take_overlay(match, d, self_id)
	with_roster(match)
	local row = seat_for(match, d.playerId, true, self_id)
	if row ~= nil then row.overlay = d.on == true end
end

-- A royaleTarget push: the seat the recipient is now shown as its target (nil = none), and whether the recipient is safe from losing a life
-- right now (match.target_safe: true = "Leading:", false = "Beat:", nil = the push did not say), and the recipient's Nemesis (match.nemesis:
-- the seat fixed for the ante, nil = none yet). The Nemesis is its own fact, not the target: inside an ante the target moves, the Nemesis
-- does not. This function is the only writer of all three.
function messages.match_take_target(match, d)
	with_roster(match)
	match.target = d.targetId
	match.target_safe = d.safe
	match.nemesis = nonempty_string(d.nemesisId)
end

-- THE Nemesis accessor: the row of the seat the server named the recipient's Nemesis. At a game of three or more that is match.nemesis from
-- the royaleTarget push ONLY (nil when the server named none): it is never derived from the target. At a pair or alone the one other seat
-- is both the target and the Nemesis, so this is messages.match_opponent.
--   CLASS: "who is my Nemesis" answered from a different fact (the live target), a second source of truth.
function messages.match_nemesis(match)
	if type(match) ~= "table" then return nil end
	local roster = rawget(match, "roster")
	if roster == nil or rawget(match, "mode") ~= "royale" then return messages.match_opponent(match) end
	local id = rawget(match, "nemesis")
	return id ~= nil and roster[id] or nil
end

-- A standings push, kept as received (no sorting, no cut, no rank of ours).
function messages.match_take_standings(match, d)
	with_roster(match)
	match.standings = d
end

-- A seatEliminated push: that seat's row is marked out. It never removes the row.
function messages.match_take_eliminated(match, d, self_id)
	with_roster(match)
	local row = seat_for(match, d.playerId, true, self_id)
	if row ~= nil then row.out = true end
end

-- The lobby's size and seat list, as the last lobbyState push carried them (a lobby built for more than two). The push itself stays in S.LOBBY.
function messages.lobby_seat_info(lobby)
	lobby = type(lobby) == "table" and lobby or {}
	return { max_seats = lobby.maxSeats, seats = lobby.seats, your_seat = lobby.yourSeat }
end

-- C4: the plain-English line for an IN_MATCH refusal (create/join while still seated in a PLAYING match). `info` =
-- { match_code, match_phase, opponent_away } (the reply's top-level fields). PURE.
function messages.in_match_text(info)
	info = type(info) == "table" and info or {}
	local code = type(info.match_code) == "string" and info.match_code ~= "" and (" (" .. info.match_code .. ")") or ""
	if info.opponent_away then
		return "You are still in a match" .. code .. " that your opponent has left. Leave it to start or join another."
	end
	return "You are still in a match" .. code .. " that is being played. Leave it (that counts as a loss) to start or join another."
end

-- The solo start's bundle choices, from the generated bundles table: the names (table order) of every bundle whose
-- mode is SOLO or SOLO_PVP. PURE. A missing/empty table (or one with no solo row) falls back to the one bundle the
-- solo start always used, so the entry path never has an empty choice. The server still resolves the name.
function messages.solo_bundles(bundles)
	local out = {}
	for _, b in ipairs(type(bundles) == "table" and bundles or {}) do
		if type(b) == "table" and type(b.name) == "string" and (b.mode == "SOLO" or b.mode == "SOLO_PVP") then
			out[#out + 1] = b.name
		end
	end
	if #out == 0 then out[1] = "solo-competitive" end
	return out
end

-- The choice after `current` in `names`, wrapping; an absent/unknown current yields the first. PURE.
function messages.next_choice(names, current)
	for i, n in ipairs(names) do
		if n == current then return names[i % #names + 1] end
	end
	return names[1]
end

-- The pending-run record a solo start arms: the chosen bundle (fallback "solo-competitive") and the optional seed.
function messages.solo_run(seed, bundle)
	return { ruleset = (type(bundle) == "string" and bundle ~= "") and bundle or "solo-competitive",
		seed = (seed ~= nil and seed ~= "") and seed or nil }
end

-- Deck-picker visibility (a RENDERER: it writes, it never decides). The native deck-select page lists
-- G.P_CENTER_POOLS.Back (UI_definitions.lua run_setup_option, built when the page opens; change_viewed_back
-- indexes the same pool), so a generated deck is hidden by taking its center out of that pool and shown by
-- putting it back in the game's own order (game.lua sorts the pool by order and unlocked). Only generated decks
-- (d.back) are touched, and only centers that already exist: nothing is created here, vanilla backs the server
-- does not list stay exactly as the game left them. pool = the Back pool, centers = G.P_CENTERS,
-- decks = the generated decks list, allowed = deck keys from allowed_decks. Returns (hidden, shown) counts of
-- the entries that changed.
function messages.show_decks(pool, centers, decks, allowed)
	local hidden, shown = 0, 0
	if type(pool) ~= "table" or type(centers) ~= "table" then return hidden, shown end
	local ok_set = {}
	for _, k in ipairs(allowed or {}) do ok_set[k] = true end
	for _, d in ipairs(decks or {}) do
		local c = d.back and centers[d.back]
		if c then
			local at
			for i, v in ipairs(pool) do
				if v == c or (type(v) == "table" and v.key ~= nil and v.key == c.key) then at = i; break end
			end
			if ok_set[d.key] then
				if not at then
					pool[#pool + 1] = c
					shown = shown + 1
				end
			elseif at then
				table.remove(pool, at)
				hidden = hidden + 1
			end
		end
	end
	-- The picker order is the server catalog's (d.order: the game's own deck order, then BMP's file order),
	-- independent of the profile's unlocks; a back the server does not list sorts after, by its native order.
	-- Always sorted: fresh backs are registered in generated (alphabetical) order, so the pool is wrong from the start.
	local rank, any = {}, false
	for _, d in ipairs(decks or {}) do
		local c = d.back and centers[d.back]
		if c and d.order then rank[c.key or c] = d.order; any = true end
	end
	if any then
		local function key(c) return rank[c.key or c] or (1000 + (c.order or 0)) end
		table.sort(pool, function(a, b)
			local ka, kb = key(a), key(b)
			if ka ~= kb then return ka < kb end
			return tostring(a.name or "") < tostring(b.name or "")
		end)
	elseif shown > 0 then -- a catalog with no order: the game's own sort (order, unlocked first)
		table.sort(pool, function(a, b)
			return ((a.order or 0) - (a.unlocked and 100 or 0)) < ((b.order or 0) - (b.unlocked and 100 or 0))
		end)
	end
	return hidden, shown
end

-- The deck keys the OFFLINE picker lists: every generated deck except the fresh backs registered session-only (messages.session_only).
-- The restore after a session passes this to show_decks, so a session-only back never stays in the pool. PURE.
function messages.offline_decks(centers, decks)
	local out = {}
	if type(centers) ~= "table" then return out end
	for _, d in ipairs(type(decks) == "table" and decks or {}) do
		local c = type(d) == "table" and d.key and d.back and centers[d.back]
		if not (type(c) == "table" and c.slatro_session_only) and d.key then out[#out + 1] = d.key end
	end
	return out
end

-- Fix the screen after the reply after a hide: the page rebuilds its viewed back from the remembered deck NAME (UI_definitions.lua:5968,
-- profile MEMORY.deck) and Play starts the run with whatever back is viewed (game.lua:2037), so a remembered or
-- viewed back that was just hidden must point at the first back still in the pool. A render repair driven by pool
-- membership of the generated decks; memory = the profile MEMORY table, game = G.GAME (either may be nil).
-- Returns the number of pointers moved.
function messages.repoint_hidden(pool, centers, decks, memory, game)
	if type(pool) ~= "table" or type(centers) ~= "table" or not pool[1] then return 0 end
	local in_pool = {}
	for _, c in ipairs(pool) do in_pool[c] = true end
	local hidden_names = {}
	for _, d in ipairs(decks or {}) do
		local c = d.back and centers[d.back]
		if c and not in_pool[c] and c.name then hidden_names[c.name] = true end
	end
	local first, moved = pool[1], 0
	if type(memory) == "table" and hidden_names[memory.deck] then
		memory.deck = first.name
		moved = moved + 1
	end
	local vb = type(game) == "table" and game.viewed_back
	if type(vb) == "table" and hidden_names[vb.name] then
		if type(vb.change_to) == "function" then vb:change_to(first) else vb.name = first.name end
		moved = moved + 1
	end
	return moved
end

end
