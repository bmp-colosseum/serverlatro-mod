-- Reads the server's messages. Turns each line into the plain VIEW table (the server's description of the game) the rest of the mod uses.
-- The core of four files: messages_text.lua, messages_lobby.lua and messages_schema.lua add to the same table. Pure.
--
-- Technical notes:
-- Pure message helpers (no G, no socket, no SMODS); the one module the standalone luajit spec loads directly. view_of decodes a server
-- line into the flat VIEW table the rest of the mod uses, so nothing else touches raw JSON.
--
-- One table, four files. This file is the core (card keys, editions / seals, native keys, deck + consumable registration, view_of,
-- scores, reasons, reconnect); messages_text.lua, messages_lobby.lua and messages_schema.lua define the rest on the same table (loaded at
-- the bottom of this file), so every caller reads messages.<name> whichever file owns it.
--

-- json is a hard dependency by design: SMODS' bundled rxi json in-game, test/json.lua in the specs.
local json = require("json")

local messages = {}

-- Server enum names -> Balatro center-key fragments.
local RANK = { TWO = "2", THREE = "3", FOUR = "4", FIVE = "5", SIX = "6", SEVEN = "7", EIGHT = "8",
	NINE = "9", TEN = "T", JACK = "J", QUEEN = "Q", KING = "K", ACE = "A" }
local SUIT = { SPADES = "S", HEARTS = "H", CLUBS = "C", DIAMONDS = "D" }

-- {rank,suit} (server enum names) -> Balatro playing-card center key, e.g. {KING,HEARTS} -> "H_K". nil if unmappable.
function messages.card_key(c)
	if not c then return nil end
	local r, su = RANK[c.rank], SUIT[c.suit]
	return (su and r) and (su .. "_" .. r) or nil
end

-- Server edition name -> Balatro Card:set_edition table (nil = base, no edition).
function messages.edition_table(ed)
	if ed == "FOIL" then return { foil = true }
	elseif ed == "HOLOGRAPHIC" then return { holo = true }
	elseif ed == "POLYCHROME" then return { polychrome = true }
	elseif ed == "NEGATIVE" then return { negative = true } end
	return nil
end

-- Server enhancement name -> native playing-card center key. Anything else (nil, "NONE") is the plain base card.
local ENHANCEMENT_CENTER = { BONUS = "m_bonus", MULT = "m_mult", WILD = "m_wild", GLASS = "m_glass",
	STEEL = "m_steel", STONE = "m_stone", GOLD = "m_gold", LUCKY = "m_lucky" }
messages.ENHANCEMENT_CENTER = ENHANCEMENT_CENTER
function messages.enhancement_center(enh)
	return ENHANCEMENT_CENTER[enh] or "c_base"
end

-- Server seal name -> native Card:set_seal argument (nil = no seal / clears one).
local SEAL_NAME = { RED = "Red", BLUE = "Blue", GOLD = "Gold", PURPLE = "Purple" }
messages.SEAL_NAME = SEAL_NAME
function messages.seal_name(seal)
	return SEAL_NAME[seal]
end

-- THE DECK HOVER'S DATA: what G.UIDEF.deck_preview (UI_definitions.lua:469) counts, read from the taken in VIEW and nowhere else.
-- Vanilla tallies native G.playing_cards whose area is G.deck (or whose ability.wheel_flipped is set); under the mod those are pool cards
-- whose identities are not the server's. The same rows the View Deck overlay draws (view.deckCards: rank, suit, enhancement, inDeck = still in
-- the draw pile; a face-down card, in the hand or discarded face down, counts as unplayed, the server adds it to inDeck) are the tally; the
-- face-down count is the view's deckHidden (a COUNT: which rows they are would leak their identity, so they are flagged on the first in-pile rows).
-- view -> { cards = { { suit = "Spades", id = 14, stone = bool, wild = bool, in_deck = bool, wheel = bool } .. } } | nil (no composition in the view).
local RANK_ID = { TWO = 2, THREE = 3, FOUR = 4, FIVE = 5, SIX = 6, SEVEN = 7, EIGHT = 8, NINE = 9, TEN = 10, JACK = 11, QUEEN = 12, KING = 13, ACE = 14 }
local RANK_VALUE = { TWO = "2", THREE = "3", FOUR = "4", FIVE = "5", SIX = "6", SEVEN = "7", EIGHT = "8", NINE = "9", TEN = "10", JACK = "Jack", QUEEN = "Queen", KING = "King", ACE = "Ace" }
local SUIT_NAME = { SPADES = "Spades", HEARTS = "Hearts", CLUBS = "Clubs", DIAMONDS = "Diamonds" }
function messages.deck_peek(view)
	if type(view) ~= "table" or type(view.deckCards) ~= "table" or #view.deckCards == 0 then return nil end
	-- the "?" count is the server's (face down in the hand + discarded face down this blind): a count, never which rows
	local flipped = tonumber(view.deckHidden) or 0
	local cards, skipped = {}, 0
	for _, dc in ipairs(view.deckCards) do
		local suit, id, value = SUIT_NAME[dc.suit], RANK_ID[dc.rank], RANK_VALUE[dc.rank]
		if suit and id and value then
			local in_deck = dc.inDeck ~= false
			local wheel = in_deck and flipped > 0
			if wheel then flipped = flipped - 1 end
			cards[#cards + 1] = { suit = suit, id = id, value = value, stone = dc.enhancement == "STONE",
				wild = dc.enhancement == "WILD", in_deck = in_deck, wheel = wheel }
		else
			skipped = skipped + 1 -- an unmapped rank/suit is dropped, never tallied as a made-up card
		end
	end
	return { cards = cards, skipped = skipped }
end

-- THE DRESS RULE, one place: how a card the mod builds gets its edition and its seal, by how the card came to be. Every build calls
-- messages.dress; none calls a setter itself (test/created_dress_spec.lua scans the builders). The rows are the two setters' (immediate, silent) /
-- (silent, immediate) arguments.
--   created: a card the game MAKES in front of the player (a pack card, a card the shop creates, a created joker). Vanilla's create paths call
--            the setters bare: card:set_edition(edition) (common_events.lua:2150 create_card, card.lua:1762 Card:open: the juice and the
--            edition's sound 0.2 s later, card.lua:432-441) and card:set_seal(seal) (card.lua:1768: the juice and gold_seal).
--   copied:  a created consumable. The one vanilla makes with an edition is Perkeo's copy, set_edition({negative = true}, true) (card.lua:2418).
--   laid:    a card that is already the player's (a dealt deck card, a view row laid again): silent, as vanilla's draw is.
--   CLASS: a created card is dressed with a silent setter where vanilla's create path calls the setter audibly.
local DRESS = {
	created = { edition = {}, seal = {} },
	copied = { edition = { true }, seal = {} },
	laid = { edition = { true, true }, seal = { true, true } },
}
messages.DRESS = DRESS
-- dress(card, how, seal, edition): `seal` = the native seal name (messages.seal_name), `edition` = the native table (messages.edition_table); nil = none.
-- Vanilla's order: the edition, then the seal (card.lua:1762, :1768).
function messages.dress(card, how, seal, edition)
	local d = DRESS[how] or error("messages.dress: no dress `" .. tostring(how) .. "`")
	if edition and card.set_edition then card:set_edition(edition, d.edition[1], d.edition[2]) end
	if seal and card.set_seal then card:set_seal(seal, d.seal[1], d.seal[2]) end
	return card
end

-- The debuff updates a server hand asks of native cards. PURE: `cards` is a list of { uid = <stamped server uid>, debuff =
-- <native flag or nil>, stamp = <the mod's stamped flag or nil> } (read only to decide what to repair, never what the server
-- holds), `server_hand` the view's hand rows. Returns { index = <position in cards>, want = <server's debuffed>, flip = <native
-- flag differs> } for every card whose uid the server lists and whose native flag OR stamp differs from the server's. A card
-- the server no longer lists, or an unstamped one, is left alone. (Verdant Leaf lifted: native's boss-disable already clears
-- the flag, so only the stamp is stale, and a stale stamp is what the held-card writer fires on.)
function messages.debuff_changes(cards, server_hand)
	local by_uid = {}
	for _, r in ipairs(server_hand or {}) do
		if r and r.uid ~= nil then by_uid[r.uid] = r.debuffed == true end
	end
	local out = {}
	for i, c in ipairs(cards or {}) do
		local want = nil
		if c.uid ~= nil then want = by_uid[c.uid] end
		if want ~= nil then
			local flip = c.debuff ~= nil and (c.debuff == true) ~= want
			local stale = (c.stamp == true) ~= want
			if flip or stale then out[#out + 1] = { index = i, want = want, flip = flip } end
		end
	end
	return out
end

-- SERVER center key -> NATIVE (vanilla Balatro) center key, for the NON-JOKER content whose key the server
-- still spells differently ("c_hierophant" vs vanilla's own typo "c_heirophant"). JOKERS have NO entry here
-- by design: every joker is the server's own key (j_srv_<suffix>), registered by the mod as a
-- fresh center, so a joker key needs no translation and there is no alias table. This remainder goes away
-- with the consumable/voucher namespace game call. Server keys with NO vanilla counterpart (c_asteroid)
-- are deliberately not listed. Verified against the pinned dump (build/headless/dump-pinned game.lua
-- P_CENTERS) by matching display names.
local NATIVE_KEY = {
	-- consumables
	c_hierophant = "c_heirophant", c_the_soul = "c_soul",
	-- vouchers
	v_overstock = "v_overstock_norm",
}
messages.NATIVE_KEY = NATIVE_KEY

-- The native center key for a server key (identity for every key the two sides spell alike).
function messages.native_key(key)
	return NATIVE_KEY[key] or key
end

-- THE ONE PLACE a registration drops SMODS's "mod badge" (the mod-name tag under every tooltip; SMODS utils.lua:505 skips it for an
-- object carrying no_mod_badges). Every table the mod hands SMODS (a fresh class call or a take_ownership patch) passes through
-- here; it sets the flag on that object only, never the player's global SMODS.config. BMP's MULTIPLAYER credit and the Balanced
-- sticker are separate badges (lib/ui/stickers.lua) and do not read this flag.
function messages.unbadged(props)
	props.no_mod_badges = true
	return props
end

-- SESSION-ONLY CONTENT (mod-coexistence L4). Whatever the mod registers FRESH (a back, a stake, the Asteroid, the Nemesis blind) joins
-- the native pools at boot and so would leak into a player's vanilla offline play. The class is fixed at registration: every fresh
-- registration passes through here, which marks it (slatro_session_only, read by messages.session_members / gate_session_pool for the
-- pickers' pools) and sets SMODS's own `in_pool` (true only while `in_session()` answers true; nil = never). The caller adds the fields
-- SMODS supports for that class (`no_collection` for a card or blind, `omit` for a back). Mutates and returns props.
function messages.session_only(props, in_session)
	props.slatro_session_only = true
	props.in_pool = function() return type(in_session) == "function" and in_session() == true end
	return props
end

-- Deck backs (G2). Each generated deck names its native back key (d.back). A back the native game already has
-- is taken ownership of (marked ours, behaviour untouched); a back it lacks gets a FRESH SMODS.Back under the
-- exact messages key (prefix_config = false, as the jokers) carrying the server's name and text, so the native deck
-- picker lists it. The fresh back has no apply and no trigger_effect: the server owns every deck effect, the
-- picker entry only names the run. Decided by the SMODS registry's own answer (take_ownership returns the
-- object or nil; SMODS resolves through G.P_CENTERS itself and refuses a duplicate key on registration) -- registration-time
-- bookkeeping, never run state. Returns (owned, fresh) counts. Back is the SMODS.Back class (nil -> 0, 0).
-- ART for the eight BMP decks (fresh backs; vanilla backs keep their native art through take_ownership).
-- Messages back key -> { atlas key, cell }. The atlas keys are registered by serverlatro.lua from the PNGs bundled
-- in assets/ (DECK_ATLAS_PNG); the cells are BMP's own (D:/BalatroMod/multiplayer-0.5.5, objects/decks/):
--   violet/indigo/orange/oracle/cocktail: atlas mp_decks = decks.png (_decks.lua:1-6, 71x95), 00_violet.lua:4-5 (0,0),
--     01_indigo.lua:4-5 (1,0), 02_orange.lua:4-5 (2,0), AA_oracle.lua:25-26 (1,1), ZZ_cocktail.lua:4-5 (4,0).
--     Cocktail's face is static in BMP too (a fixed cell; only its deck-sticker overlay varies in play).
--   heidelberg: atlas b_heidelberg = b_heidelberg.png (CC_heidelberg.lua:1-6), no pos in BMP so (0,0).
--   echodeck: atlas ec_other_sandbox = ec_other_sandbox.png (EC_echo_deck.lua:1-6), EC_echo_deck.lua:26-27 (2,0).
messages.DECK_ATLAS_PNG = {
	bbr_decks = "decks.png",
	bbr_heidelberg = "b_heidelberg.png",
	bbr_echo = "ec_other_sandbox.png",
	bbr_almanac = "almanac_back.png",
}
messages.DECK_ART = {
	b_srv_violet     = { atlas = "bbr_decks",      pos = { x = 0, y = 0 } },
	b_srv_indigo     = { atlas = "bbr_decks",      pos = { x = 1, y = 0 } },
	b_srv_orange     = { atlas = "bbr_decks",      pos = { x = 2, y = 0 } },
	b_srv_oracle     = { atlas = "bbr_decks",      pos = { x = 1, y = 1 } },
	b_srv_cocktail   = { atlas = "bbr_decks",      pos = { x = 4, y = 0 } },
	b_srv_cocktail_advanced = { atlas = "bbr_decks", pos = { x = 4, y = 0 } }, -- same back as the Cocktail
	b_srv_gradient   = { atlas = "bbr_decks",      pos = { x = 0, y = 1 } }, -- BB_gradient.lua:4-5
	b_srv_heidelberg = { atlas = "bbr_heidelberg", pos = { x = 0, y = 0 } },
	b_srv_echodeck   = { atlas = "bbr_echo",       pos = { x = 2, y = 0 } },
	b_srv_almanac    = { atlas = "bbr_almanac",    pos = { x = 0, y = 0 } },
}

-- Does this SMODS class already hold an object under the key? The question take_ownership asks itself, asked first: its own "no" is a
-- WARN per key, which filled every player's log with our own decks. A class that cannot say (no get_obj) is left to take_ownership.
function messages.registered(cls, key)
	if type(cls.get_obj) ~= "function" then return true end
	return ((cls.obj_table and cls.obj_table[key]) or cls:get_obj(key)) ~= nil
end

-- A STACKED deck (d.stackOf = its base deck's key, e.g. Double Red, Triple Black = Vantablack) wears its base deck's back.
-- It holds no art of its own: atlas and pos are READ from the base's back every time they are asked for, and a write to them
-- is dropped. A copy would go stale: a texture pack (Malverk's dark mode) changes the base's atlas long after registration.
-- Art only; the server owns every deck effect. Bases register first, so a stacked deck finds its base whatever the list order.
local WORN = { atlas = true, pos = true }
function messages.wear_back_of(back, base)
	local class = getmetatable(back) or {}
	local from = class.__index
	for k in pairs(WORN) do rawset(back, k, nil) end
	return setmetatable(back, {
		__index = function(t, k)
			if WORN[k] then return base[k] end
			if type(from) == "function" then return from(t, k) end
			return from and from[k]
		end,
		__newindex = function(t, k, v) if not WORN[k] then rawset(t, k, v) end end,
		__call = class.__call, __tostring = class.__tostring,
	})
end

function messages.register_decks(Back, decks)
	local owned, fresh = 0, 0
	if not Back then return owned, fresh end
	local by_key, back_of = {}, {} -- back_of: back key -> its registered object
	for _, d in ipairs(decks or {}) do if d.key then by_key[d.key] = d end end
	local function register(d)
		local k = d.back
		if not k then return end
		local took
		local ok = pcall(function() took = messages.registered(Back, k) and Back:take_ownership(k, messages.unbadged({ slatro_generated = true }), true) end)
		if ok and took then
			owned = owned + 1
			back_of[k] = type(took) == "table" and took or nil
		elseif ok then
			local art = messages.DECK_ART[k]
			local base = d.stackOf and by_key[d.stackOf]
			local worn = not art and base and base.back and back_of[base.back]
			local made, back = pcall(function()
				return Back(messages.session_only(messages.unbadged{
					key = k, prefix_config = false, -- exact messages key (no mod prefix)
					loc_txt = { name = d.name or k, text = messages.own_lines(d.text) },
					unlocked = true, discovered = true,
					omit = true, -- SMODS: kept out of G.P_CENTER_POOLS.Back (vanilla deck picker + collection); the lobby / solo picker puts it in (show_decks)
					atlas = art and art.atlas or nil, pos = art and art.pos and { x = art.pos.x, y = art.pos.y } or nil,
				}))
			end)
			if made then
				fresh = fresh + 1
				if type(back) == "table" then
					back_of[k] = back
					if worn then messages.wear_back_of(back, worn) end
				end
			end
		end
	end
	for _, d in ipairs(decks or {}) do if not d.stackOf then register(d) end end
	for _, d in ipairs(decks or {}) do if d.stackOf then register(d) end end
	return owned, fresh
end

-- Consumables. The native game has a center for every server consumable key except BMP's Asteroid (c_asteroid,
-- BMP c_mp_asteroid), the 13th Planet of the ranked pool. Every key is taken ownership of (marked ours) when
-- native has it; a key listed in CONSUMABLE_ART that native lacks gets a FRESH SMODS.Consumable (set Planet)
-- under the exact messages key (prefix_config = false, as the jokers and backs), carrying the server's name and
-- text, so a shop slot, a Celestial pack or the held row can create the card. It has no local use: the server owns
-- the effect (the Nemesis delevel) and the result arrives in the view. Its can_use is BMP's own (asteroid.lua:20-22,
-- `return true`): native then arms the Use button, and the server's per-row `usable` flag still greys it (the
-- actions.pack feed, hooks/consumables.lua held_usable), so the answer is the server's. loc_vars is a stub so the
-- vanilla Planet text path, which reads a hand_type the Asteroid does not have, is never taken.
-- ART is BMP's own (D:/BalatroMod/multiplayer-0.5.5): objects/consumables/asteroid.lua:1-8 atlas c_asteroid.png
-- (71x95), no pos (0,0), cost = 3 (:15). CONSUMABLE_ATLAS_PNG is registered by serverlatro.lua.
messages.CONSUMABLE_ATLAS_PNG = { bbr_asteroid = "c_asteroid.png" }
messages.CONSUMABLE_ART = {
	c_asteroid = { atlas = "bbr_asteroid", pos = { x = 0, y = 0 }, cost = 3, credits = { idea = { "Zilver" }, art = { "TheTrueRaven" }, code = { "Virtualized" } } }, -- asteroid.lua:66-70 mp_credits
}

-- Returns (owned, fresh) counts. Consumable is the SMODS.Consumable class (nil -> 0, 0). in_session() answers whether a server run is on:
-- the fresh card is in the Planet pool only then (and never in the collection); nil = never in the pool.
function messages.register_consumables(Consumable, consumables, in_session)
	local owned, fresh = 0, 0
	if not Consumable then return owned, fresh end
	for _, c in ipairs(consumables or {}) do
		local k = c.key and messages.native_key(c.key)
		if k then
			local took
			local ok = pcall(function() took = messages.registered(Consumable, k) and Consumable:take_ownership(k, messages.unbadged({ slatro_generated = true }), true) end)
			if ok and took then
				owned = owned + 1
			elseif ok and messages.CONSUMABLE_ART[k] then
				local art = messages.CONSUMABLE_ART[k]
				local made = pcall(function()
					Consumable(messages.session_only(messages.unbadged{
						key = k, prefix_config = false, -- exact messages key (no mod prefix)
						set = "Planet", cost = art.cost,
						atlas = art.atlas, pos = art.pos,
						loc_txt = { name = c.name or k, text = messages.own_lines(c.text) },
						unlocked = true, discovered = true,
						no_collection = true,
						can_use = function() return true end,
						loc_vars = function() return { vars = {} } end,
					}, in_session))
				end)
				if made then fresh = fresh + 1 end
			end
		end
	end
	return owned, fresh
end
-- Copy of an item list with each item's `key` translated to the native spelling (items that already agree
-- are shared, not copied). Non-table input passes through untouched.
local function native_keyed(list)
	if type(list) ~= "table" then return list end
	local out = {}
	for i, it in ipairs(list) do
		if type(it) == "table" and it.key ~= nil and NATIVE_KEY[it.key] then
			local c = {}
			for k, v in pairs(it) do c[k] = v end
			c.key = NATIVE_KEY[it.key]
			it = c
		end
		out[i] = it
	end
	return out
end
messages.native_keyed = native_keyed

-- THE STREAM BOUNDARY. A decoded server line's step streams with their center keys in the native spelling, in place (the line is
-- the caller's own freshly decoded table): `steps` and `roundEndReplay` entries name a made card in `targetKey`, `events` in `key`.
-- The view takes the same translation in view_of; with both done where a line enters the mod, no consumer ever holds a server key.
--   CLASS: one boundary translated the view and not the streams beside it, so each stream consumer looked the catalog up with a
--   server key ("c_hierophant") and read a made Hierophant / Soul as "not a catalog card" (no "+1 Tarot" / "+1 Spectral").
-- A targetKey that is not a center key (a hand name, a tag, "8h[STONE]") has no alias and passes through.
local STREAM_KEY = { replay = "targetKey", roundEndReplay = "targetKey", events = "key" }
function messages.native_line(decoded)
	if type(decoded) ~= "table" then return decoded end
	for stream, field in pairs(STREAM_KEY) do
		local list = decoded[stream]
		if type(list) == "table" then
			for _, e in ipairs(list) do
				local to = type(e) == "table" and NATIVE_KEY[e[field]]
				if to then e[field] = to end
			end
		end
	end
	return decoded
end

-- The open pack with its item keys translated (a copy only when the pack has items to translate).
local function native_pack(pack)
	if type(pack) ~= "table" or type(pack.items) ~= "table" then return pack end
	local c = {}
	for k, v in pairs(pack) do c[k] = v end
	c.items = native_keyed(pack.items)
	return c
end

-- Escape user-typed text for embedding inside a JSON string literal (a lobby code, a ruleset name): the body of rxi's
-- json.encode (SMODS bundles it; test/json.lua is the identical copy), outer quotes stripped. Control
-- characters are escaped, so a raw newline can never split the newline-framed protocol.
function messages.json_escape(s)
	return (json.encode(tostring(s or "")):sub(2, -2))
end

-- Server pack (kind+size) -> Balatro booster center key p_<kind>_<size>_1 (trailing variant only changes sprite).
function messages.pack_center_key(it)
	if not (it and it.kind and it.size) then return nil end
	return "p_" .. it.kind:lower() .. "_" .. it.size:lower() .. "_1"
end

-- RunSummaryView -> a copy with bestHandScore decoded through messages.score (the messages may carry "nan" / 1e999). nil -> nil.
function messages.run_summary(s)
	if type(s) ~= "table" then return nil end
	local c = {}
	for k, val in pairs(s) do c[k] = val end
	c.bestHandScore = messages.score(s.bestHandScore)
	return c
end

-- Normalize a decoded server response (the {type,seq,accepted,view,...} envelope, or a bare ClientView)
-- into the flat VIEW shape the renderer/hooks consume. Pure: takes an already-decoded table, returns a table.
-- Field names match what the mod already reads (vouchers<-shopVouchers, remaining<-deckStats.remaining,
-- cashReward/cashInterest<-counters.*), so swapping the data source from regex to this needs no consumer change.
-- The ClientView fields view_of hands over under another name or decoded: these are never passed through as they came.
local RESHAPED = { counters = true, deckStats = true, shopVouchers = true, requirement = true, roundScore = true, pvpEnemyScore = true, runSummary = true, hand = true, openPack = true }

function messages.view_of(decoded)
	if type(decoded) ~= "table" then return nil end
	local v = decoded.view or decoded
	if type(v) ~= "table" then return nil end
	local counters = v.counters or {}
	local deckStats = v.deckStats or {}
	-- Hand: every row the server shows, in server order (the play/discard index is a position in this list).
	-- A face-up row carries the full card identity; a face-down (boss-forced) row is {uid, faceDown=true} with
	-- no identity (the messages carries none, and the renderer must not invent one). forcedSelected / debuffed ride
	-- on every row. A row that is neither face-down nor mappable (no rank or suit) is dropped as before.
	local hand = {}
	if type(v.hand) == "table" then
		for _, c in ipairs(v.hand) do
			if type(c) == "table" then
				-- EVERY field the server states rides on the row (a shallow copy), so a field the messages gains reaches the renderer with no
				-- second list to edit (permaChips / permaMult were dropped by a hand-copied whitelist: Hiker's chips never showed on a held card).
				--   CLASS: a hand-copied field whitelist between the messages and its readers silently dropped every field it was not taught.
				-- A face-down row states no identity (the messages carries none), so a stray one is cleared; the three flags are normalised.
				if c.faceDown == true or (c.rank and c.suit) then
					local row = {}
					for k, v in pairs(c) do row[k] = v end
					row.faceDown, row.forcedSelected, row.debuffed = c.faceDown == true, c.forcedSelected == true, c.debuffed == true
					if row.faceDown then
						row.rank, row.suit, row.enhancement, row.edition, row.seal, row.permaChips, row.permaMult = nil, nil, nil, nil, nil, nil, nil
					end
					hand[#hand + 1] = row
				end
			end
		end
	end
	-- The view's revision: the envelope's per-run monotonic viewSeq (every view-carrying message takes the next number, replies and
	-- pushes alike, a reconnect snapshot included). A message with no `since` is a baseline (newRun / resume / matchStart: nothing
	-- before it in this counter). A bare ClientView or an older server carries no envelope number: rev nil, always taken in.
	local rev = decoded.view and tonumber(decoded.viewSeq) or nil
	local out = {
		rev          = rev,
		rev_base     = rev ~= nil and type(decoded.since) ~= "number" or nil,
		phase        = v.phase,
		lab          = v.lab == true,     -- ClientView.lab: a Lab (scenario) run; the field is absent unless true
		matchOver    = v.matchOver == true, -- C6: the match is decided (every action false, every why MATCH_OVER); matchResult follows
		ante         = v.ante,             -- authoritative ante (drives the HUD + the requirement formula)
		bossKey      = v.bossKey,
		blindSelect  = v.blindSelect,      -- the WHOLE ante's select screen: baseAmount + small/big/boss rows
		handLevels   = v.handLevels,       -- server hand levels (display name -> level); the renderers read handLevelRows below
		jokerVariant = v.jokerVariant,     -- "default" | "multiplayer": drives the ranked joker rework feed (lib/hooks/run.lua)
		requirement  = messages.score(v.requirement),
		roundScore   = messages.score(v.roundScore),
		handsLeft    = v.handsLeft,
		discardsLeft = v.discardsLeft,
		handSize     = v.handSize,         -- drives native's G.hand.config.card_limit (Juggle/boss size mods)
		handSlots    = v.handSlots,        -- the slots the server deals to: handSize + one per Negative card in hand (nil from an older server -> consumers fall back to handSize)
		jokerSlots   = v.jokerSlots,       -- the server's slot counts (Negatives, Black Deck, Overstock already in the number): the only source of the three area limits
		consumableSlots = v.consumableSlots,
		shopSlots    = v.shopSlots,
		money        = v.money,
		events       = counters.events,    -- joker-trigger dev-log lines since the last view (Hallucination created X)
		inPvpBlind   = counters.inPvpBlind, -- currently in a Nemesis (PvP) blind -> forcing rules + END PVP button
		handsPlayed  = counters.HANDS_PLAYED, -- hands played this round (server): the opponent-score ??? defence in the HUD
		discardsUsed = counters.DISCARDS_USED, -- discards used this round (server): Trading Card's first-discard arm (lib/active.lua)
		myLives      = counters.MY_LIVES,   -- absolute lives (match HUD; nil on solo runs)
		oppLives     = counters.OPP_LIVES,
		offeredTag   = (counters.offeredTag ~= "" and counters.offeredTag) or nil, -- KEY (tag_foil) for filling from server native
		offeredTagName = counters.offeredTagName,
		offeredTagConsumedOnSkip = counters.offeredTagConsumedOnSkip,
		heldTags     = counters.heldTags,  -- tags the run currently holds (server-authoritative)
		targetSlots  = counters.targetSlots, -- the rolled value of each native round-target slot (idol_card ..), owned joker or not; nil from an older server
		heldOrbitalHands = counters.heldOrbitalHands, -- the hand of each held Orbital tag in held order (HandType names, "" = none); nil when none is held / on a server drift
		cashReward   = counters.cashOutReward,
		cashHands    = counters.cashOutHands,    -- per-remaining-hand/discard money (bonus, separate from interest)
		cashInterest = counters.cashOutInterest,
		interestAmount = counters.interestAmount, -- G.GAME.interest_amount: dollars per $5 held (1, +1 per To the Moon); nil from an older server
		interestCap  = counters.interestCap,      -- G.GAME.interest_cap: dollars held that earn interest (25 / 50 / 100); nil from an older server
		cashComeback = counters.cashOutComeback, -- comeback gold paid at this cash-out (BMP game.toml:21-53); 0 when none
		cashCredited = counters.cashOutCredited, -- the cash-out credit after the deck money cap; nil from an older server
		cashJokers   = counters.cashOutJokers,   -- jokers that paid at this cash-out [{uid,key,dollars}] in joker order; nil when none paid
		cashTags     = counters.cashOutTags,     -- ROUND_EVAL rows (Investment's $25) paid at this cash-out [{key,dollars}] in order earned; nil when none
		-- S4 cash-out itemization (CountersView.cashOut*): absent from an older server -> nil
		cashBlind        = counters.cashOutBlind,        -- the blind's own payout
		cashDiscards     = counters.cashOutDiscards,     -- per-remaining-discard money
		cashHandsLeft    = counters.cashOutHandsLeft,    -- hands left at the cash-out (the count the hands money was paid for)
		cashDiscardsLeft = counters.cashOutDiscardsLeft,
		cashCapped       = counters.cashOutCapped,       -- the deck money cap clipped this cash-out (nil when not reported)
		-- S4 run-level fields: nil on an older server / when the server withholds them
		runSummary   = messages.run_summary(v.runSummary),   -- end-screen stats (bestHandScore decoded as a score)
		savedBy      = v.savedBy,                        -- {uid,key} of the joker that saved the round (Mr. Bones); nil otherwise
		winAnte      = type(v.facts) == "table" and v.facts.winAnte or nil, -- RunFacts.winAnte (also under facts)
		onDeck       = type(v.blindSelect) == "table" and v.blindSelect.onDeck or nil, -- BlindSelectView.onDeck (also under blindSelect)
		remaining    = deckStats.remaining,
		deckCards   = deckStats.cards,     -- full deck COMPOSITION (sorted, no draw order) for the deck-view UI
		startingDeckSize = deckStats.startingSize, -- G.GAME.starting_deck_size (Erosion counts down from it)
		deckHidden  = deckStats.hiddenCount, -- cards the deck hover shows as ? (face down in hand or discarded face down); a count, never which rows
		rerollCost   = v.rerollCost,
		actions      = v.actions,          -- ActionsView: what the server will accept now (nil for a non-owner view / an old server)
		-- L3 components, carried under their MESSAGES names (typed rows the renderer reads straight from VIEW; the
		-- per-row additions -- jokers[].liveValues, consumables[].minTargets, shop[].card -- ride on the shared rows).
		blindKey         = v.blindKey,         -- SMALL / BIG / BOSS (the blind's own key, not its display name)
		stakeKey         = v.stakeKey,
		deckKey          = v.deckKey,          -- d_base ... (the deck's center key)
		handLevelRows    = v.handLevelRows,    -- {hand, display, level, chips, mult}: supersedes handLevels
		ownedVouchers    = v.ownedVouchers,    -- {key, name, description}: vouchers the run already redeemed
		facts            = v.facts,            -- RunFacts: ruleset name, pizza/planet/shop-spend facts
		bossStatus       = v.bossStatus,       -- {disabled, disabledByLuchador, handRule?}; nil when no boss is in play
		preBossCounts    = v.preBossCounts,    -- {hands?, discards, baseHands?, baseDiscards?}: the round's counters before the boss's set_blind; nil outside a blind / on an older server
		roundOutcome     = v.roundOutcome,     -- "WON" | "SAVED" for the blind that just ended (until the next starts); nil while a blind is live / on an older server
		beatenRequirement = v.beatenRequirement, -- the target the ended round was scored against (the shown requirement may be the next ante's); present with roundOutcome
		pvpEnemyScore    = messages.score(v.pvpEnemyScore), -- the cleaned up PvP blind's enemy score (the Robot's in solo): the cash-out row's text; nil until the blind cleaned up
		pvpReady         = v.pvpReady,         -- {you, opponent}: the PvP ready pair on the Nemesis select; nil while neither side is ready / outside a match
		cancelProposal   = v.cancelProposal,   -- {by, secondsLeft}: the open cancel-by-agreement request; nil while none is open
		buffer           = v.buffer,           -- {uids}: OUR pending Nightmare buffer (never the opponent's); nil while none is held
		clocks           = v.clocks,           -- {anteClock?, pvpClock?, opponentPvpClock?}: each {budgetMillis, elapsedMillis, serverNowMillis, running, stoppedBy?}; nil when no clock is shown
		phantoms         = v.phantoms,        -- [{uid,key,name,pulses,state}]: the Nemesis's phantom jokers; nil when none / on an older server
		hand         = hand,
		-- (every item list below carries NATIVE center keys: messages.native_key at the boundary, see NATIVE_KEY)
		shop         = native_keyed(v.shop or {}),          -- main slots (kind/key/name/cost/edition); empty unless phase==SHOP
		vouchers     = native_keyed(v.shopVouchers or {}),  -- offered vouchers (key/name/cost)
		consumables  = native_keyed(v.consumables or {}),   -- held consumables (key/name) -> index for use
		jokers       = native_keyed(v.jokers or {}),        -- owned jokers (key/name) -> row render
		packs        = v.packs or {},         -- shop booster packs (kind/size/cost)
		openPack     = native_pack(v.openPack), -- the currently-open pack (nil when none)
	}
	-- Every other field the server states passes through under its own name, so a new field reaches its reader with no list to edit here.
	--   CLASS: a hand-copied field whitelist between the messages and its readers silently dropped every field it was not taught
	--   (almanacOffer: the picker never opened and the shop stayed empty; deckStack: the draw pile's deck badge never showed).
	for k, val in pairs(v) do
		if out[k] == nil and not RESHAPED[k] then out[k] = val end
	end
	return out
end

-- ---- the view order (pure) ----------------------------------------------------------------------------------------------
-- A view's revision is the server's viewSeq = epoch * 2^16 + counter: the plain number order is the (game epoch,
-- counter) order. A late reply never overwrites a newer push, and an older game never overwrites a newer one: whether `view` may
-- replace `current` is decided by the revision, never by arrival order. true = take in; false, cur_rev, rev = stale.
--   - a view with no revision (an older server, a synthetic view): taken in;
--   - a baseline (newRun / resume / matchStart: nothing before it in its game's counter): taken in when it is from a HIGHER epoch
--     (a restore that restarts the counter can never be refused); refused from an older epoch, and refused inside the SAME epoch
--     when its counter is below the current view's (a reconnect snapshot that lands after the reply to an action sent during the
--     reconnect is older than that reply: the counter is shared, so the snapshot must not undo the buy). A new run clears the
--     view first (F.view_clear), so its baseline never meets the old game's revision;
--   - any other view: taken in unless its revision is below the current one (an equal revision is taken in again, idempotent).
-- A game with no epoch (epoch 0: a plain solo run outside a match) is never ordered against another game's.
messages.EPOCH_STEP = 65536 -- 2^16, 1 << GameEpoch.PHASE_SHIFT: the epoch of a rev is the run's phase counter
function messages.epoch_of(rev)
	return math.floor(rev / messages.EPOCH_STEP)
end

function messages.view_adoptable(current, view)
	if type(view) ~= "table" then return false end
	local rev = view.rev
	if type(rev) ~= "number" then return true end
	local cur = type(current) == "table" and current.rev or nil
	if type(cur) ~= "number" then return true end
	if view.rev_base then
		local e, ce = messages.epoch_of(rev), messages.epoch_of(cur)
		if e == 0 or e > ce or (e == ce and rev >= cur) then return true end
		return false, cur, rev
	end
	if rev < cur then return false, cur, rev end
	return true
end

-- The `,"onView":N` fragment every request carries: the revision of the view the player acted on ("" when the view has none).
function messages.on_view_field(view)
	local rev = type(view) == "table" and view.rev or nil
	if type(rev) ~= "number" or rev <= 0 then return "" end
	-- %.0f, never %d: some LuaJIT builds format %d through a 32-bit int, which cut the view number (epoch * 2^20 + counter, ~2^49)
	-- to its low 32 bits, so every action named an "older" screen and was refused STALE_SCREEN forever. A double holds it exactly below 2^53.
	--   CLASS: a server number above 2^31 written with %d (platform-dependent truncation).
	return string.format(',"onView":%.0f', rev)
end

-- ---- fullstate-client L6c: the server's affordances and refusal keys (pure) -------------------------------------------
-- The ActionsView of a flat VIEW (or a decoded view), or nil when the view carries none (a non-owner view, an old server).
function messages.actions_of(view)
	local a = type(view) == "table" and view.actions
	return type(a) == "table" and a or nil
end

-- C9 (match HUD): the server's facts for the BMP HUD. All nil-safe for an older server.
-- facts.bestPvpScore: absent until the side has a PvP score -> nil, else the game's double.
function messages.best_pvp_score(view)
	local f = type(view) == "table" and view.facts
	return type(f) == "table" and messages.score(f.bestPvpScore) or nil
end
-- facts.previewEnabled: the Calculate Score line is shown unless the server says false (an older server: shown).
function messages.preview_enabled(view)
	local f = type(view) == "table" and view.facts
	return not (type(f) == "table" and f.previewEnabled == false)
end
-- The ONE reader of the opponent's display name: a live match's (the matchStart push), else the view's own word for a
-- solo-competitive run (facts.opponentName, which every entry path carries: newRun, resumeRun). nil when neither is known.
function messages.opponent_name(view, match)
	local o = messages.match_opponent(match)
	if o ~= nil and o.name ~= nil then return tostring(o.name) end
	local f = type(view) == "table" and view.facts
	if type(f) == "table" and f.soloPvp == true and type(f.opponentName) == "string" and f.opponentName ~= "" then return f.opponentName end
	return nil
end
-- The opponent's name as the HUD, the Nemesis box and the Lobby Info card SHOW it: the one reader above, cut to OPPONENT_MAX bytes
-- (never mid-UTF-8-character, "..." marks the cut) so a long name cannot run off a box, and "Opponent" when no name is known.
-- CLASS: each surface read and shaped the name itself (a second copy of server truth); they all take it from here now.
messages.OPPONENT_FALLBACK = "Opponent"
messages.OPPONENT_MAX = 16
function messages.opponent_display(view, match)
	local n = messages.opponent_name(view, match)
	if n == nil or n:match("^%s*$") then return messages.OPPONENT_FALLBACK end
	if #n > messages.OPPONENT_MAX then
		local cut = messages.OPPONENT_MAX
		while cut > 1 do
			local b = n:byte(cut + 1)
			if b and b >= 0x80 and b < 0xC0 then cut = cut - 1 else break end
		end
		local head = n:sub(1, cut):gsub("%s+$", "")
		local b1 = head:byte(1)
		if head == "" or (b1 >= 0x80 and b1 < 0xC0) then return messages.OPPONENT_FALLBACK end -- nothing readable survives the cut
		n = head .. "..."
	end
	return n
end
-- actions.canTimerOpponent: the TIMER box may start the opponent's clock.
function messages.can_timer_opponent(view)
	local a = messages.actions_of(view)
	return a ~= nil and a.canTimerOpponent == true
end
-- actions.canPauseOpponentTimer: a press of the TIMER box pauses the opponent's clock (it is running and we hold the right).
function messages.can_pause_opponent_timer(view)
	local a = messages.actions_of(view)
	return a ~= nil and a.canPauseOpponentTimer == true
end
-- actions.opponentTimerRunning: the opponent's clock (the one the TIMER box starts and pauses) runs: the box's running look.
function messages.opponent_timer_running(view)
	local a = messages.actions_of(view)
	return a ~= nil and a.opponentTimerRunning == true
end
-- The action one press of the TIMER box sends (BMP mp_timer_button, ui/game/timer.lua:18-31): pause while the server says the
-- opponent's clock can be paused, else start. Read from the view at the press; no client state.
function messages.timer_action(view)
	return messages.can_pause_opponent_timer(view) and "pauseTimer" or "timerOpponent"
end
-- The Nemesis blind has STARTED (being played or locked), not merely on offer at blind select: inPvpBlind is already true on its
-- select screen, where the ante timer still owns the Timer box.
-- The PvP ready pair as the view carries it: you, opponent (booleans). Both false while the view has none (neither side is ready,
-- no match, an older server). A pure function of the view: the pvpReady push is only a cue.
function messages.pvp_ready(view)
	local r = type(view) == "table" and view.pvpReady or nil
	if type(r) ~= "table" then return false, false end
	return r.you == true, r.opponent == true
end

-- OUR pending Nightmare buffer as the view shows it: a fresh array of the card uids the server holds, or nil when none. A pure function of
-- the view: the bufferState push is only a cue.
function messages.buffer_uids(view)
	local b = type(view) == "table" and view.buffer or nil
	if type(b) ~= "table" or type(b.uids) ~= "table" or #b.uids == 0 then return nil end
	local copy = {}
	for i, u in ipairs(b.uids) do copy[i] = u end
	return copy
end

-- The cancel-by-agreement request as the view shows it: "waiting" (our own proposal), "prompt" (the opponent's, to answer) or nil (none
-- open). A pure function of the view and our player id: a reconnect view with no push says the same as the push would have.
function messages.cancel_state(view, player_id)
	local c = type(view) == "table" and view.cancelProposal or nil
	if type(c) ~= "table" or type(c.by) ~= "string" then return nil end
	return (player_id ~= nil and c.by == player_id) and "waiting" or "prompt"
end

-- What the open request asks, as the view shows it: "newSeed" (restart both seats on a fresh seed) or "cancel" (end the match). Pure.
function messages.cancel_kind(view)
	local c = type(view) == "table" and view.cancelProposal or nil
	if type(c) == "table" and c.kind == "newSeed" then return "newSeed" end
	return "cancel"
end

-- CLASS: "started" was "not on the select screen", but the view's inPvpBlind stays set until the next blind is picked, so the
-- shop after the Nemesis blind read as a running PvP blind: the ante row was hidden and the TIMER box showed "-". The blind is
-- started only while it is played or waiting on the opponent (BMP 1.0.6 action_end_pvp resets the box to the ante timer).
function messages.pvp_started(view)
	return type(view) == "table" and view.inPvpBlind == true and (view.phase == "BLIND_ACTIVE" or view.phase == "PVP_PENDING")
end
-- An opponentUpdate push's C9 fields: { handsLeft (integer), bestPvpScore (double) }, each nil when the server withholds it.
function messages.opponent_extra(d)
	if type(d) ~= "table" then return {} end
	return { handsLeft = type(d.handsLeft) == "number" and d.handsLeft or nil, bestPvpScore = messages.score(d.bestPvpScore) }
end

-- The opponent table an opponentUpdate push describes (a seat row's `opp`, messages_lobby.lua): one place for the shape and for "did anything change".
-- blind, phase, blindKey and pvpBlind are absent when the receiver's ruleset hides the opponent's location (Major League): each stays nil
-- here, never a guessed default (an absent pvpBlind is "not said", not "not in the PvP blind").
function messages.opp_of(d)
	local extra = messages.opponent_extra(d)
	local pvp = nil
	if type(d.pvpBlind) == "boolean" then pvp = d.pvpBlind end
	return { ante = d.ante, blind = d.blind, roundScore = messages.score(d.roundScore), money = d.money, phase = d.phase,
		blindKey = d.blindKey, pvpBlind = pvp, handsLeft = extra.handsLeft, bestPvpScore = extra.bestPvpScore }
end
-- Field-wise equality of two opponent tables (NaN equals NaN: a naneinf score re-sent is not news).
function messages.opp_same(a, b)
	if type(a) ~= "table" or type(b) ~= "table" then return false end
	for _, k in ipairs({ "ante", "blind", "roundScore", "money", "phase", "blindKey", "pvpBlind", "handsLeft", "bestPvpScore" }) do
		local x, y = a[k], b[k]
		if x ~= y and not (x ~= x and y ~= y) then return false end
	end
	return true
end

-- A score-like messages value (chips, mult, round score, blind requirement) is the game's Lua double: a JSON number, where
-- +-infinity is the literal 1e999 (the decoder's tonumber reads it as math.huge) and NaN is the string "nan" (the game's
-- naneinf / nan). The string forms "inf" / "-inf" are accepted too. Anything else (nil, a non-score string) -> nil.
function messages.score(x)
	if type(x) == "number" then return x end
	if type(x) ~= "string" then return nil end
	local s = x:lower()
	if s == "nan" then return 0 / 0 end
	if s == "inf" or s == "+inf" or s == "infinity" then return math.huge end
	if s == "-inf" or s == "-infinity" then return -math.huge end
	return tonumber(x)
end

-- A score as the game prints it: its own number_format when present (in game), else a plain fallback (specs, no game loaded).
-- inf prints "naneinf" and NaN "nan" either way. nil -> "???".
function messages.score_text(x)
	local n = messages.score(x)
	if n == nil then return "???" end
	if n ~= n then return "nan" end
	if n == math.huge or n == -math.huge then return "naneinf" end
	local nf = rawget(_G, "number_format")
	if type(nf) == "function" then return tostring(nf(n)) end
	return string.format("%.0f", n)
end

-- A blind requirement as the player reads it: +infinity (the Lab demo's unreachable blind) is plain words, decided by the VALUE
-- alone; every finite requirement prints exactly as score_text does.
messages.UNREACHABLE_TEXT = "Can't be beaten (demo)"
function messages.requirement_text(x)
	if messages.score(x) == math.huge then return messages.UNREACHABLE_TEXT end
	return messages.score_text(x)
end

-- The requirement native's round decision must see, as the game's double (no Long saturation: the server sends the exact double).
-- Once a round has ended the view shows the NEXT ante's requirement (a beaten boss eases the ante), so the server states the
-- target the ended round was scored against (beatenRequirement, present with roundOutcome); that is what native decides on.
function messages.requirement_of(view)
	if type(view) ~= "table" then return nil end
	if view.roundOutcome ~= nil and view.beatenRequirement ~= nil then return messages.score(view.beatenRequirement) end
	return messages.score(view.requirement)
end

-- The ante's base blind amount as the game's double.
function messages.base_amount_of(blind_select)
	if type(blind_select) ~= "table" then return nil end
	return messages.score(blind_select.baseAmount)
end

-- The base blind amount of ANY ante as the game's double: the row of facts.blindAmounts (RunFacts, 16 rows `{ante, amount}`, always sent)
-- for `ante`. nil when the view has no such row (an ante outside the 16, an older server, a non-run view): the caller's miss.
-- The amount follows the wire's score shape (number | "nan"), so it is read through messages.score, never a bare tonumber.
-- CLASS: native's get_blind_amount worked out the base amount of an ante the server had already stated.
function messages.blind_amount_for(view, ante)
	local f = type(view) == "table" and view.facts
	local rows = type(f) == "table" and f.blindAmounts
	if type(rows) ~= "table" or type(ante) ~= "number" then return nil end
	for _, row in ipairs(rows) do
		if type(row) == "table" and row.ante == ante then return messages.score(row.amount) end
	end
	return nil
end

-- The hands of the held Orbital tags, in held order, as the server's list: one string per Orbital tag (a HandType name, or "" for a tag whose
-- hand is chosen when it fires; the tag shows vanilla's "[Poker Hand]" until then). nil when the view carries none (no Orbital tag held, or the
-- server's own bookkeeping disagreed and left the field out) or the list is not all strings (a counted miss at the caller).
function messages.held_orbital_hands(view)
	local h = type(view) == "table" and view.heldOrbitalHands
	if type(h) ~= "table" then return nil end
	for i = 1, #h do if type(h[i]) ~= "string" then return nil end end
	return h
end

-- The win screen's choice (the server's word, never a native table): true when Endless / End run are the only legal
-- actions (actions.canContinueEndless), nil-safe for an older server that sends no such flag.
function messages.win_choice_pending(view)
	local a = messages.actions_of(view)
	return a ~= nil and a.canContinueEndless == true
end

-- One per-row flag (`affordable` / `sellable` / `usable` / `pickable`) of a server row list: `idx0` is the row's
-- 0-based position (the index the actions carry). nil when the row or the flag is not on the messages.
function messages.row_flag(list, idx0, flag)
	local row = type(list) == "table" and type(idx0) == "number" and list[idx0 + 1] or nil
	if type(row) ~= "table" then return nil end
	local v = row[flag]
	if type(v) == "boolean" then return v end
	return nil
end

-- Does a selection of `count` hand cards fit a held consumable row? PURE: the server's bounds (`minTargets` .. `maxTargets`, the same
-- numbers its own use check reads) against the player's pending selection. A row that takes no cards (no / zero maxTargets, a Planet, The
-- Hermit) fits any count. A row with a maximum and no minimum on the wire needs at least one (the server's default).
-- The server still judges the action; this only decides whether the Use button looks live.
function messages.selection_fits(row, count)
	if type(row) ~= "table" or type(count) ~= "number" then return true end
	local max = tonumber(row.maxTargets)
	if max == nil or max <= 0 then return true end
	local min = tonumber(row.minTargets) or 1
	return count >= min and count <= max
end

-- {key=, params=} of a decoded envelope's `reason`, or nil when the reply carries none (an old server, an accept).
function messages.reason_of(decoded)
	local r = type(decoded) == "table" and decoded.reason
	if type(r) ~= "table" or type(r.key) ~= "string" then return nil end
	return { key = r.key, params = type(r.params) == "table" and r.params or {} }
end

-- The KEY of the reason on a raw reply line, for the paths that never decode it (the seq'd reply check_messages, the
-- handshake): {key=} or nil. The server writes `"reason":{"key":"<camel>","params":{...}}` with the key first.
-- Params are deliberately not read here (nothing branches on them, and a regex cannot parse nested JSON safely):
-- a caller that needs them uses messages.reason_of on the decoded envelope.
function messages.reason_from_line(l)
	if type(l) ~= "string" then return nil end
	local key = l:match('"reason":%s*{%s*"key":%s*"([%w_]+)"')
	if not key then return nil end
	return { key = key }
end

-- Native new_round() sets a blind's counters as
--   discards_left = max(0, round_resets.discards + round_bonus.discards)
--   hands_left    = max(1, round_resets.hands    + round_bonus.next_hands)
-- (state_events.lua:243-244), then the boss's set_blind eases its share away from those numbers (The Water: every discard,
-- blind.lua:180; The Needle: round_resets.hands - 1, blind.lua:184), then the setting_blind walk eases the jokers' (Burglar).
-- The round's base is therefore the server's, and the server sends it: view.preBossCounts.baseHands / .baseDiscards (round_resets
-- before the boss and before any blind-entry joker). It is read, never derived: the reply's walk entries voice their ease
-- argument, which is not what the counter moved by (Burglar copied by Blueprint). No native value is read.
-- Returns { hands = n | nil, discards = n | nil } (a counter the server withholds is absent) | nil (nothing to feed; a server
-- from before the two fields feeds nothing and the queued counter write lands the live numbers).
function messages.blind_start_counts(view)
	local pre = type(view) == "table" and view.preBossCounts or nil
	if type(pre) ~= "table" then return nil end
	local out = {}
	if type(pre.baseHands) == "number" then out.hands = pre.baseHands end
	if type(pre.baseDiscards) == "number" then out.discards = pre.baseDiscards end
	if out.hands == nil and out.discards == nil then return nil end
	return out
end

-- What The Water's discards_sub and The Needle's hands_sub (blind.lua:180/:184) are while online: the amount the boss took when its
-- blind was set, which the server sends itself (view.preBossCounts.takeDiscards / .takeHands). It is the boss's own step alone, so it
-- is the same when something gave the take back before the blind started (Chicot): vanilla takes it and then gives it back, and the
-- mod now has the number to show the take. A boss that takes nothing is 0: the answer never asks which boss it is.
-- Only a server from before those two fields never sends them; then the take is worked out the old way, as the view's blind-start
-- count (preBossCounts.hands / .discards) minus the live counter on the view the blind starts on (handsLeft / discardsLeft), which
-- reads 0 when something already gave the take back.
-- `counter` is "discards" | "hands". A share the server withholds (a hands count the ruleset hides) or an older server never sent is 0
-- (eases nothing; the counter backstop lands the live number). Signed: The Needle with round_resets.hands = 0 takes -1.
function messages.boss_share(view, counter)
	local pre = type(view) == "table" and view.preBossCounts or nil
	if type(pre) ~= "table" then return 0 end
	local take, before, live
	if counter == "discards" then take, before, live = pre.takeDiscards, pre.discards, view.discardsLeft
	elseif counter == "hands" then take, before, live = pre.takeHands, pre.hands, view.handsLeft
	else return 0 end
	if type(take) == "number" then return take end
	-- 2026-12-08: this difference only serves a server older than the take fields (preBossCounts.takeHands / .takeDiscards). Delete it in the
	-- next cleanup, once the server that sends them is live: the take is then always the server's, and an absent one is 0.
	if type(before) ~= "number" or type(live) ~= "number" then return 0 end
	return before - live
end

-- ---- reconnect (docs/MOD-PROTOCOL.md "Reconnect") ---------------------------------------------------------

-- authed.resumable: "match" | "solo" | "none". Anything else (an older server sends nothing) is "none".
function messages.resumable_of(v)
	if v == "match" or v == "solo" then return v end
	return "none"
end

-- The server clock minus the local wall clock, in ms, from a push that carries the server's "now" (pvpClock.serverNowMillis).
-- nil when the push carries none. `local_ms` is the local wall clock in epoch ms at receipt.
function messages.clock_offset_ms(server_now_ms, local_ms)
	if type(server_now_ms) ~= "number" or type(local_ms) ~= "number" then return nil end
	return server_now_ms - local_ms
end

-- Seconds left of the opponent's grace at receipt of opponentAway. graceEndsAt is epoch ms of the SERVER clock; the local
-- wall clock may be skewed, so the last known server-minus-local offset (nil = none known, assume none) is applied.
-- Never negative; nil when graceEndsAt is not a number.
function messages.away_remaining_s(grace_ends_at, local_ms, offset_ms)
	if type(grace_ends_at) ~= "number" or type(local_ms) ~= "number" then return nil end
	return math.max(0, (grace_ends_at - (local_ms + (offset_ms or 0))) / 1000)
end

-- m:ss of a number of seconds, rounded UP (a countdown shows 0:01 until it is really over).
function messages.mmss(seconds)
	local s = math.max(0, math.ceil((tonumber(seconds) or 0) - 1e-9))
	return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

-- The opponent-away MODAL's texts, BMP's own (networking/action_handlers.lua:152-175): two message lines and a live "Ns remaining"
-- countdown while the opponent is disconnected, then "Opponent reconnected!". No name: BMP's modal has none.
messages.AWAY_LINES = { "Opponent disconnected,", "waiting for reconnection..." }
messages.BACK_LINES = { "Opponent reconnected!" }
-- opponentWaitOver (the grace ran out in a pair in play): the server offers the win instead of forfeiting the away player
messages.WAIT_OVER_LINES = { "Opponent still away", "Claim the win or keep waiting" }
-- BMP: math.ceil(end_time - now) .. "s remaining", never negative.
function messages.away_remaining_text(seconds)
	return string.format("%ds remaining", math.max(0, math.ceil((tonumber(seconds) or 0) - 1e-9))) -- %d: ceil(-1e-9) is -0, which would print "-0"
end
-- What the modal does for an event, given whether it is open. PURE.
--   "away" (opponentAway with a usable graceEndsAt): "open" when closed; "keep" when open (a re-send only moves the end time)
--   "back" (opponentBack): "reconnected" (close, then the reconnected modal) when open, else "none"
--   "end"  (match result / cancel / leave / a re-attach): "close" when open, else "none"
--   "over" (opponentWaitOver): "offer" either way (the countdown modal, if up, is replaced by the CLAIM WIN / KEEP WAITING one)
function messages.away_action(open, event)
	if event == "away" then return open and "keep" or "open" end
	if event == "over" then return "offer" end
	if event == "back" then return open and "reconnected" or "none" end
	if event == "end" then return open and "close" or "none" end
	return "none"
end

-- The message list lines (lib/ui/logfeed.lua) for the connection / match events. Pure: plain data in, one English line out.
function messages.cancel_notice(reason)
	if type(reason) == "string" and reason ~= "" then return "Match cancelled - " .. reason end
	return "Match cancelled - opponent left"
end
messages.LOBBY_EXPIRED_NOTICE = "Your lobby expired. Create a new one."
messages.HOST_CLOSED_NOTICE = "The host closed the lobby."
messages.LOBBY_GONE_NOTICE = "Your lobby closed while you were disconnected. Create or join a new one."
-- A serverNotice push ({ type = "serverNotice", text }): its text, or nil when there is none.
function messages.server_notice_text(d)
	if type(d) ~= "table" or type(d.text) ~= "string" or d.text == "" then return nil end
	return d.text
end

-- SHAPE: a joker's sprite / card size is the content row's pixel_size / display_size (balatro-joker-stats.json -> generated content;
-- lib/joker_spec.lua hands them to SMODS), never a table here. Vanilla sizes four jokers by name (card.lua:194-202 sprite, :238-258
-- card); the facts ride SMODS's fields (smods lovely/joker_size.toml: pixel_size scales the sprite by h/95 and, absent display_size,
-- the card too; display_size scales only the card).

-- ---- the parts (one `messages` table, split by responsibility) --------------------------------------------------
-- Each part file returns an installer that defines its functions on this table: text (loc text, target lines, our
-- text vs the real game's), lobby (rulesets, decks, house rules, Cocktail, picker), schema (the generated contract).
-- A part is a plain chunk: SMODS.load_file in the game (mod-relative), loadfile in the specs (run from the mod
-- directory). test/support/bridge_files.lua lists the same files (messages_parts); test/messages_split_spec.lua pins that and that no name has two owners.
local PARTS = { "lib/messages_text.lua", "lib/messages_lobby.lua", "lib/messages_schema.lua" }
local function load_part(path)
	if rawget(_G, "SMODS") and SMODS.load_file then return assert(SMODS.load_file(path, "serverlatro"))() end
	return assert(loadfile(path))()
end
for _, path in ipairs(PARTS) do load_part(path)(messages) end

return messages
