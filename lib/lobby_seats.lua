-- The players of a lobby built for more than two, as the lobby screen needs them, and the host's game mode choice. Pure.
--
-- Technical notes:
-- A data chunk loaded through ctx.load_lib (test/modules_spec.lua: locals and one return at chunk scope), by lib/hooks/match_lobby.lua and
-- lib/ui_comp_lobby.lua. The input is the lobbyState push exactly as the server sent it (S.LOBBY): `maxSeats`, `seats` (every player
-- in the lobby, in seat order, the host first), `yourSeat`. A Nemesis lobby carries none of the three, and then every answer here is the
-- pair's: info() is nil, max_seats() is 2. The mod keeps no copy of the game mode: the plate shows what the last lobbyState said and the
-- host's press asks the server for the other mode (setGameMode, host only); the server decides whether it is taken.

local function whole(n) return type(n) == "number" and n % 1 == 0 and n or nil end

-- How many players the lobby is built for: the push's maxSeats, 2 when it carries none (a Nemesis lobby).
local function max_seats(lobby)
	local n = type(lobby) == "table" and whole(lobby.maxSeats) or nil
	return n or 2
end

-- The player list of a lobby that lists players, in the order the server sent it (never sorted): { max_seats, your_seat, rows = { { seat,
-- name, ready, host, away, overlay, yours, joker, deck, stake } } }. nil for a Nemesis lobby (the push carries no seats).
local function info(lobby)
	if type(lobby) ~= "table" or type(lobby.seats) ~= "table" then return nil end
	local mine = whole(lobby.yourSeat)
	local rows = {}
	for _, s in ipairs(lobby.seats) do
		if type(s) == "table" then
			rows[#rows + 1] = { seat = s.seat, name = tostring(s.name or "?"), ready = s.ready == true, host = s.host == true,
				away = s.away == true, overlay = s.overlay == true, yours = mine ~= nil and s.seat == mine,
				joker = type(s.joker) == "string" and s.joker or nil, deck = type(s.deck) == "string" and s.deck or nil,
				stake = type(s.stake) == "string" and s.stake or nil }
		end
	end
	return { max_seats = max_seats(lobby), your_seat = mine, rows = rows }
end

-- What the player list shows, as one comparable string: the page is rebuilt when this changes and not otherwise.
local function signature(seat_info)
	if type(seat_info) ~= "table" then return "" end
	local parts = { tostring(seat_info.your_seat) }
	for _, r in ipairs(seat_info.rows or {}) do
		parts[#parts + 1] = table.concat({ tostring(r.seat), r.name, tostring(r.ready), tostring(r.host), tostring(r.away), tostring(r.yours), tostring(r.joker), tostring(r.deck), tostring(r.stake) }, ":")
	end
	return table.concat(parts, "|")
end

-- The host's Game Mode arrows: either one asks for the mode the lobby is NOT in (Nemesis <-> Battle Royale). `word` = the mode the last
-- lobbyState named (lib/ui/menus.lua game_mode_word); nil for a word with no other side (an unknown word, "solo", none).
local OTHER_MODE = { pair = "royale", royale = "pair" }
local function other_mode(word) return OTHER_MODE[word] end

-- The action body of setGameMode (the part after the type), nil for a word that is no game mode.
local function mode_fragment(word)
	if OTHER_MODE[word] == nil then return nil end
	return ',"gameMode":"' .. word .. '"'
end

-- The host's "Who loses a life" arrows in a Battle Royale lobby: either one asks for the choice the lobby is NOT on. `word` = the last
-- lobbyState's royaleLosers; nil for a word with no other side (an unknown word, none).
local OTHER_LOSERS = { half = "allButFirst", allButFirst = "half" }
local function other_losers(word) return OTHER_LOSERS[word] end

-- The action body of setRoyaleLosers, nil for a word that is no choice.
local function losers_fragment(word)
	if OTHER_LOSERS[word] == nil then return nil end
	return ',"royaleLosers":"' .. word .. '"'
end

-- The name this player plays under, read off its own lobbyState: the host's name for the host, the guest entry (the recipient itself,
-- at any size) otherwise. nil when the push names none.
local function own_name(lobby)
	if type(lobby) ~= "table" then return nil end
	local who = lobby.role == "host" and lobby.host or lobby.guest
	return type(who) == "table" and type(who.name) == "string" and who.name ~= "" and who.name or nil
end

return {
	max_seats = max_seats, info = info, signature = signature, other_mode = other_mode, mode_fragment = mode_fragment,
	other_losers = other_losers, losers_fragment = losers_fragment, own_name = own_name,
}
