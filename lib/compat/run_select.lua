-- Steamodded's own run select pages (deck, then stake) as the lobby's deck and stake picker. Does nothing unless Steamodded has them and the
-- player has not switched on "Use Vanilla Run Select".
--
-- Technical notes:
-- A pure file (test/support/bridge_files.lua pure list): no game global is read here, everything comes in through `env`. The shell is
-- lib/ui_comp_lobby.lua, which builds `env` from the real game when the picker opens and calls M.engage.
-- What Steamodded has (src/utils/run_select.lua, src/game_objects/runselectpage.lua): G.UIDEF.run_select_galdur builds the New Run tab as a
-- row of pages (SMODS.RunSelect.Internals.pages: deck_choice, stake_choice, then any a mod adds) over the choices in
-- SMODS.RunSelect.Setup.choices; its last page's button is SMODS.RunSelect.Functions.start_run, which saves the profile's last_choices and
-- starts a run. The deck page lists the Back pool (G.P_CENTER_POOLS.Back, which the lobby picker already narrows to the lobby's decks, in
-- place) and the stake page lists every stake. M.engage borrows exactly these things while the picker is on screen, and session.release puts
-- every one back (the shell calls it on SELECT, BACK, Esc, the lobby ending and a replaced picker):
--   1. Functions.start_run -> the lobby's own confirm (handlers.confirm): the same call our SELECT ends in. No run starts, nothing is
--      written to the profile (no last_choices, no MEMORY). Quick start means the deck and stake the screen opened on.
--   2. Internals.pages -> deck and stake only; a page another mod added does not appear in a lobby flow.
--   3. The deck page opens on the lobby's deck, the stake page on the lobby's stake (their set_default, only while the tab is built).
--   4. Locks follow the lobby, not the profile: is_stake_unlocked says "unlocked" for exactly the stakes the lobby accepts; a deck the
--      profile has not unlocked is drawn with its own face and is clickable (create_selection_card).
--   5. The confirm button's word (misc.dictionary.run_select_play) reads SELECT, as our own picker's does.
-- A Steamodded missing something we rely on is reported once (M.status -> "mismatch") and the lobby opens its own picker instead.

local function build()
	local M = {}
	local warned = {}
	local DECK, STAKE = "deck_choice", "stake_choice"

	-- PURE. "off" (no run select, or the player chose vanilla's), "use", tab_builder, or "mismatch", what is missing.
	function M.status(env)
		local smods = env and env.smods
		if type(smods) ~= "table" or type(smods.RunSelect) ~= "table" then return "off" end
		if type(smods.config) == "table" and smods.config.vanilla_run_select then return "off" end
		local rs, missing = smods.RunSelect, {}
		if type(rs.Functions) ~= "table" or type(rs.Functions.start_run) ~= "function" then missing[#missing + 1] = "Functions.start_run" end
		if type(rs.Internals) ~= "table" or type(rs.Internals.pages) ~= "table" then missing[#missing + 1] = "Internals.pages" end
		if type(rs.Setup) ~= "table" or type(rs.Setup.choices) ~= "table" then missing[#missing + 1] = "Setup.choices" end
		local pages = type(rs.Pages) == "table" and rs.Pages or {}
		for _, spec in ipairs({ { DECK, { "set_default", "create_selection_card", "handle_choice" } }, { STAKE, { "set_default", "is_stake_unlocked" } } }) do
			local page = pages[spec[1]]
			if type(page) ~= "table" then
				missing[#missing + 1] = "Pages." .. spec[1]
			else
				for _, field in ipairs(spec[2]) do
					if type(page[field]) ~= "function" then missing[#missing + 1] = spec[1] .. "." .. field end
				end
			end
		end
		if type(env.uidef) ~= "table" or type(env.uidef.run_select_galdur) ~= "function" then missing[#missing + 1] = "run_select_galdur" end
		if #missing > 0 then return "mismatch", table.concat(missing, ", ") end
		return "use", env.uidef.run_select_galdur
	end

	-- Say a mismatch once per reason for the life of the game. env.log(text).
	function M.warn_once(env, why)
		if warned[why] then return false end
		warned[why] = true
		if env and type(env.log) == "function" then env.log("run select: API mismatch (" .. tostring(why) .. "), the lobby uses its own deck picker") end
		return true
	end

	-- PURE. The set of accepted stake indices from a list.
	function M.set_of(list)
		local set = {}
		for _, v in ipairs(type(list) == "table" and list or {}) do set[v] = true end
		return set
	end

	-- PURE. `current` when the lobby accepts it, else the highest accepted stake below it, else the first accepted one. No list = unchanged.
	function M.clamp_stake(allowed, current)
		if type(allowed) ~= "table" or #allowed == 0 then return current end
		local set = M.set_of(allowed)
		if set[current] then return current end
		local best
		for _, v in ipairs(allowed) do
			if type(current) == "number" and v < current and (best == nil or v > best) then best = v end
		end
		return best or allowed[1]
	end

	-- PURE. The position of a stake key in the stake pool, or nil.
	function M.index_of(stake_pool, key)
		for i, row in ipairs(type(stake_pool) == "table" and stake_pool or {}) do
			if type(row) == "table" and row.key == key then return i end
		end
		return nil
	end

	-- PURE. The page of a page-by-page list that holds `key` (`amount` cards a page); 1 when it is not in the list.
	function M.page_of(pool, key, amount)
		if type(pool) ~= "table" or type(amount) ~= "number" or amount < 1 then return 1 end
		for i, row in ipairs(pool) do
			if type(row) == "table" and row.key == key then return math.floor((i - 1) / amount) + 1 end
		end
		return 1
	end

	local GAP = { gap = true } -- an empty place at the end of a page (never drawn, never a choice)

	-- PURE. The deck page's list: the single decks in the pool's order, then the doubles, then the triples, each group starting on a page of
	-- its own (`amount` cards a page; the page before is filled up with GAP rows). Returns the list and the single decks alone.
	function M.deck_pages(pool, copies_of, amount)
		local groups, counts = {}, {}
		for _, row in ipairs(type(pool) == "table" and pool or {}) do
			local n = copies_of and copies_of(row.key) or 1
			if type(n) ~= "number" or n < 2 then n = 1 end
			if not groups[n] then groups[n] = {}; counts[#counts + 1] = n end
			table.insert(groups[n], row)
		end
		table.sort(counts)
		local out = {}
		for _, n in ipairs(counts) do
			while #out % amount ~= 0 do out[#out + 1] = GAP end
			for _, row in ipairs(groups[n]) do out[#out + 1] = row end
		end
		return out, groups[1] or {}
	end

	-- PURE. `pool` cut behind the last deck of `page`, so a page that ends in gaps draws only its decks.
	function M.cut_at_page(pool, page, amount)
		local last = math.min(page * amount, #pool)
		while last > 0 and pool[last].gap do last = last - 1 end
		local out = {}
		for i = 1, last do out[i] = pool[i] end
		return out
	end

	-- PURE. `text` ("Page 1/5") with its page number replaced.
	function M.page_text(text, page)
		return (tostring(text):gsub("%d+", tostring(page), 1))
	end

	-- PURE. Set the page label held by the pager column of a built node tree (the pager keeps it in the buttons' pass_through).
	local function set_pager_page(node, page)
		if type(node) ~= "table" then return false end
		local label = node.config and node.config.pass_through and node.config.pass_through.page_label
		if type(label) == "table" then
			label.page = page
			label.text = M.page_text(label.text or "", page)
			return true
		end
		local done = false
		for _, child in ipairs(node.nodes or {}) do
			if set_pager_page(child, page) then done = true end
		end
		return done
	end

	-- PURE. What the pages chose, as the picker's confirm wants it: the deck's back key, the stake's pool index and its key.
	-- `opening` = { deck, stake } the screen opened on (what QUICK START means here).
	function M.read_choice(choices, stake_pool, allowed, opening, quick)
		local deck, stake = choices.deck_choice, choices.stake_choice
		if quick and type(opening) == "table" then deck, stake = opening.deck or deck, opening.stake or stake end
		local index = M.index_of(stake_pool, stake) or 1
		index = M.clamp_stake(allowed, index)
		local row = type(stake_pool) == "table" and stake_pool[index] or nil
		return type(deck) == "string" and deck or nil, index, type(row) == "table" and row.key or nil
	end

	-- PURE. The badge a deck with `copies` copies wears: { label = "x2", colour = a G.C name }, nil for a single deck. Which decks have copies
	-- is the server's deck rows (the shell's env.copies_of), never a list of keys here.
	local BADGE_COLOURS = { [2] = "BLUE", [3] = "ORANGE" }
	-- `mark` (a word the shell takes from the deck's row, e.g. "ADV" for a Cocktail whose slots take several copies) is the badge of a
	-- deck with no copies.
	function M.badge_of(copies, mark)
		if type(copies) == "number" and copies >= 2 then
			local n = math.floor(copies)
			return { label = "x" .. n, colour = BADGE_COLOURS[n] or "PURPLE" }
		end
		if type(mark) == "string" and mark ~= "" then return { label = mark, colour = "PURPLE" } end
		return nil
	end

	-- PURE. Hang `slot` (a row) under the deck page's right-hand column (the last column of a built page: the previews). true when it fit.
	function M.add_slot(def, slot)
		local column = type(def) == "table" and type(def.nodes) == "table" and def.nodes[#def.nodes] or nil
		if type(slot) ~= "table" or type(column) ~= "table" or type(column.nodes) ~= "table" then return false end
		column.nodes[#column.nodes + 1] = slot
		return true
	end

	-- PURE. Does this node, or anything under it, satisfy `test`?
	local function holds(node, test)
		if type(node) ~= "table" then return false end
		if test(node.config or {}) then return true end
		for _, child in ipairs(node.nodes or {}) do
			if holds(child, test) then return true end
		end
		return false
	end

	-- PURE. The built tab without the two things a lobby pick has no use for: the seed box and QUICK START ("Last Run": it would
	-- confirm a choice the player never looked at). They are columns of the nav bar's row, the row whose columns hold the previous- and next-page buttons.
	-- A dropped column's objects (the seed box is a UIBox made while the tab was built) are removed too, so nothing is left floating.
	local function discard(node, try)
		if type(node) ~= "table" then return end
		local object = node.config and node.config.object
		if type(object) == "table" and type(object.remove) == "function" and try then try(object.remove, object) end
		for _, child in ipairs(node.nodes or {}) do discard(child, try) end
	end

	function M.strip_nav(node, try)
		if type(node) ~= "table" then return node end
		local row = node.nodes
		if type(row) == "table" then
			local prev_at, next_at
			for i, child in ipairs(row) do
				if holds(child, function(c) return c.id == "previous_selection" end) then prev_at = i end
				if holds(child, function(c) return c.id == "next_selection" end) then next_at = i end
			end
			if prev_at and next_at and prev_at ~= next_at then
				for i = #row, 1, -1 do
					if holds(row[i], function(c) return c.id == "seed_input" or c.button == "run_select_quick_start" end) then discard(table.remove(row, i), try) end
				end
			end
			for _, child in ipairs(row) do M.strip_nav(child, try) end
		end
		return node
	end

	-- Start the add-on. env: smods, uidef, dictionary (misc.dictionary or nil), stake_pool(), allowed() (the lobby's stake indices),
	-- opening { deck_key, stake } (the lobby's own deck key and stake index), reveal_deck(card), try (a protected call), log.
-- Optional render hooks of the shell: copies_of(back_key) (the deck's copy count from the server's rows), badge(card, { label, colour }),
-- chip(card, stake_key) (the stake chip on the big deck), hover(card, stake_key_getter) (the draft screen's hover info), mix_slot(pick_getter)
-- (the deck page's EDIT MIX row for a Cocktail; pick_getter() answers the chosen deck's back key and the stake's pool index).
	-- handlers.confirm(back_key, stake_index, stake_key) is the lobby's own confirm.
	-- Returns session { tab = the New Run tab builder, release = put everything back } or nil, why.
	function M.engage(env, handlers)
		local state, tab = M.status(env)
		if state ~= "use" then return nil, tab end
		local rs, try = env.smods.RunSelect, env.try
		local deck_page, stake_page = rs.Pages[DECK], rs.Pages[STAKE]
		local building, opened = false, nil
		local restore = {}

		-- Put `value` on `obj[name]`, remembering the own field (possibly nil) to put back.
		local function borrow(obj, name, value)
			restore[#restore + 1] = { obj = obj, name = name, old = rawget(obj, name) }
			obj[name] = value
		end

		local lobby_stake = env.opening and env.opening.stake
		local lobby_deck = env.opening and env.opening.deck_key

		borrow(rs.Functions, "start_run", function(quick)
			local back, index, key = M.read_choice(rs.Setup.choices, env.stake_pool(), env.allowed(), opened, quick)
			if back == nil or key == nil then
				if env.log then env.log("run select: the choice has no deck or stake, nothing sent") end
				return
			end
			handlers.confirm(back, index, key)
		end)

		local deck_default, stake_default = deck_page.set_default, stake_page.set_default
		borrow(deck_page, "set_default", function(self, choice)
			if building and type(lobby_deck) == "string" then return lobby_deck end
			return deck_default(self, choice)
		end)
		borrow(stake_page, "set_default", function(self, choice)
			local pool = env.stake_pool()
			local index = M.index_of(pool, choice)
			if building then index = type(lobby_stake) == "number" and lobby_stake or index end
			index = M.clamp_stake(env.allowed(), index or 1)
			local row = type(pool) == "table" and pool[index] or nil
			if type(row) == "table" then return row.key end
			return stake_default(self, choice)
		end)
		borrow(stake_page, "is_stake_unlocked", function(stake)
			if type(stake) ~= "table" then return false end
			local allowed = env.allowed()
			if type(allowed) ~= "table" or #allowed == 0 then return true, false end
			local offered = M.set_of(allowed)[stake.order] == true
			return offered, offered
		end)

		-- the stake the pages have chosen right now (the lobby's stake until the player picks another)
		local function chosen_stake_key()
			return (select(3, M.read_choice(rs.Setup.choices, env.stake_pool(), env.allowed())))
		end
		local function stamp_chip(card)
			local key = chosen_stake_key()
			if key and env.chip then try(env.chip, card, key) end
		end

		local make_card = deck_page.create_selection_card
		borrow(deck_page, "create_selection_card", function(self, key, number, area)
			local card = make_card(self, key, number, area)
			local center = type(card) == "table" and card.config and card.config.center
			if center and not center.unlocked then
				if env.reveal_deck then try(env.reveal_deck, card) end
				-- a deck the profile has not unlocked is still ours to pick: Steamodded's click only accepts an unlocked one
				card.click = function(c)
					if c.params and c.params.run_select_selection_choice then deck_page:handle_choice(c) end
				end
			end
			if type(card) == "table" then
				if env.hover then try(env.hover, card, chosen_stake_key) end
				if number == rs.Internals.stack_size then -- the top card of a stack wears the badge (as it wears the win sticker)
					local badge = env.copies_of and M.badge_of(env.copies_of(key), env.mark_of and env.mark_of(key))
					if badge and env.badge then try(env.badge, card, badge) end
					if area ~= nil and area == rs.Internals.preview_area then
						card.bbr_rs_top = true
						stamp_chip(card)
					end
				end
			end
			return card
		end)
		-- the chosen stake's chip on the big deck follows the stake page's pick
		if type(stake_page.handle_choice) == "function" then
			local handle = stake_page.handle_choice
			borrow(stake_page, "handle_choice", function(self, ...)
				local result = handle(self, ...)
				local area = rs.Internals.preview_area
				for _, c in ipairs(type(area) == "table" and area.cards or {}) do
					if c.bbr_rs_top then stamp_chip(c) end
				end
				return result
			end)
		end

		borrow(rs.Internals, "pages", { DECK, STAKE })

		-- Doubles and triples sit on pages of their own behind every other deck, and the Random button never picks one.
		local all_decks, singles, choose_random = deck_page.pool, nil, deck_page.choose_random
		local paged = type(all_decks) == "table" and type(deck_page.amount) == "number"
		local function lay_out_decks()
			if paged then deck_page.pool, singles = M.deck_pages(all_decks, env.copies_of, deck_page.amount) end
		end
		local function with_pool(pool, fn, ...)
			local whole = deck_page.pool
			deck_page.pool = pool
			local ok, err = try(fn, ...)
			deck_page.pool = whole
			if not ok then error(err, 0) end
			return err
		end
		if paged then
			borrow(deck_page, "pool", all_decks)
			lay_out_decks()
			if type(choose_random) == "function" then
				borrow(deck_page, "choose_random", function(self) return with_pool(singles, choose_random, self) end)
			end
		end

		-- The deck page opens on the page that holds the chosen deck (Steamodded always opens page 1): its cards are filled in, and its
		-- "Page n/m" label set, while the deck page is being built.
		local fns, in_build = rs.Functions, false
		local function deck_start_page()
			return M.page_of(deck_page.pool, rs.Setup.choices.deck_choice, deck_page.amount)
		end
		if type(fns.build_selection_ui) == "function" and type(fns.populate_selection_ui) == "function" then
			local build_ui, fill = fns.build_selection_ui, fns.populate_selection_ui
			borrow(fns, "build_selection_ui", function(key, ...)
				in_build = key == DECK
				local ok, built = try(build_ui, key, ...)
				in_build = false
				if not ok then error(built, 0) end
				return built
			end)
			borrow(fns, "populate_selection_ui", function(key, page, ...)
				if key ~= DECK then return fill(key, page, ...) end
				if in_build then page = deck_start_page() end
				if not paged then return fill(key, page, ...) end
				return with_pool(M.cut_at_page(deck_page.pool, page, deck_page.amount), fill, key, page, ...)
			end)
		end
		-- a Cocktail whose mix this seat may edit: the deck page's right column gets the shell's EDIT MIX slot (always there, so nothing jumps)
		if type(fns.create_page) == "function" and env.mix_slot then
			local create = fns.create_page
			borrow(fns, "create_page", function(key, ...)
				local def = create(key, ...)
				if key == DECK then
					local made, slot = try(env.mix_slot, function()
						local back, index = M.read_choice(rs.Setup.choices, env.stake_pool(), env.allowed(), opened)
						return back, index
					end)
					if made then M.add_slot(def, slot) end
				end
				return def
			end)
		end
		if type(fns.create_page_cycle) == "function" then
			local cycle = fns.create_page_cycle
			borrow(fns, "create_page_cycle", function(key, ...)
				local node = cycle(key, ...)
				if key == DECK then set_pager_page(node, deck_start_page()) end
				return node
			end)
		end
		-- the tab entry writes the profile's last_choices (when it had none) and the setup type: both back as they were
		if type(env.profile) == "table" then borrow(env.profile, "last_choices", env.profile.last_choices) end
		if type(env.settings) == "table" then borrow(env.settings, "current_setup", env.settings.current_setup) end
		if type(env.dictionary) == "table" then borrow(env.dictionary, "run_select_play", "SELECT") end

		local session = {}
		session.tab = function(...)
			building = true
			lay_out_decks()
			local ok, built = try(tab, ...)
			building = false
			if not ok then error(built, 0) end
			opened = { deck = rs.Setup.choices.deck_choice, stake = rs.Setup.choices.stake_choice }
			return M.strip_nav(built, try)
		end

		function session.release()
			for i = #restore, 1, -1 do
				local r = restore[i]
				r.obj[r.name] = r.old
			end
			restore = {}
		end

		return session
	end

	return M
end

return build()
