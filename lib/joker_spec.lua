-- Builds the registration table for one server-made joker from its content row.
-- Pure: it reads nothing from the game; everything live is passed in. Used by the bootstrap.
--
-- Technical notes:
-- The table the bootstrap hands to the registrar for one generated joker, built from a content row. Pure: nothing reads a native
-- global, SMODS or a store at chunk scope; everything live comes in through `deps`.
--
-- joker_spec(row, deps) -> spec. The spec carries ONLY the allowlisted registrar fields (key, prefix_config, atlas, pos, soul_pos,
-- pixel_size, display_size (from the content row's fields of the same names), rarity, cost, discovered, no_collection, in_pool,
-- calculate, loc_txt, loc_vars). It never carries a `name`: the registrar would default ability.name to the key, and the game's by-name
-- joker logic (calculate_joker's name chain, find_joker hand detection) must NOT match a registered key (the server owns every outcome;
-- see the KNOWN COST note in serverlatro.lua).
--
-- deps = {
--   messages     lib/messages.lua (own_lines, target_of, target_vars, vanilla_render, looks_like_failed, value_line)
--   content      the content store (lib/content_store.lua): loc_vars reads its ACTIVE row and keep list at call time, never the row it
--                was registered with
--   state        function() -> the shared state table S (read live per call: VIEW, RULESET, MATCH)
--   art          joker key -> true when the mod bundles that joker's own one-cell atlas (the atlas key is "bbr_" .. key)
--   calc         function(card, context) -> the one generic calculate (lib/calc.lua), nil when the server has no entry
--   native       function() -> { looks-like copy = { centers, loc, copy_table, generate } | nil, uit = <UI node kinds> | nil, inactive = <colour> | nil };
--                the static game content the vanilla looks-like copy and the value line render from (never an input to a decision)
--   failed       function(key, why) logs a joker whose text could not be rendered (once per key)
-- }
--

local RARITY_N = { COMMON = 1, UNCOMMON = 2, RARE = 3, LEGENDARY = 4 }

local function joker_spec(row, deps)
	local messages, content = deps.messages, deps.content
	local art = deps.art and deps.art[row.key] or false
	return messages.unbadged{
		key = row.key, prefix_config = false, -- exact messages key (no mod prefix)
		atlas = art and ("bbr_" .. row.key) or "Joker",
		pos = art and { x = 0, y = 0 } or { x = row.ax or 0, y = row.ay or 0 },
		-- Second floating add-on (legendaries, Hologram): soul_pos, generated as sx/sy.
		soul_pos = (not art and row.sx) and { x = row.sx, y = row.sy or 0 } or nil,
		-- the size is the row's own data (content generated from the server's stats), applied to any joker that has it
		pixel_size = row.pixel_size, display_size = row.display_size,
		rarity = RARITY_N[row.rarity] or 1, cost = row.cost or 5,
		discovered = true, no_collection = true,
		-- whether a copier (Blueprint / Brainstorm, JokerDisplay's definitions) can copy this joker: the content row's `bp` (false =
		-- not copyable, omitted = the JokerDef default, true). Set once here; SMODS would default it to true (game_object.lua:1445).
		blueprint_compat = row.bp ~= false,
		in_pool = function() return false end, -- server spawns by key; native pools never roll these
		-- the ONE generic calculate: answers from the server's steps entry for (this joker, this context), nil otherwise
		calculate = function(_, card, context) return deps.calc(card, context) end,
		-- OUR sentence, for the rows that ship one (mp, keep): the wrapped, tagged lines, one loc_txt.text entry per line. Every other
		-- row ships none and registers the one "text unavailable" line, which shows only when the game's own entry cannot be rendered.
		loc_txt = { name = row.name, text = messages.own_lines(row.text) },
		-- Any joker whose row carries a server `target` shows it (a card with no row of its own reads the slot the sync feed writes, messages.target_slots; never a key check). Every joker with a
		-- server row also shows its server-computed current value (row.display) as a trailing line.
		loc_vars = function(_, _, card)
			local state = deps.state() -- the shared table, fetched per call (it is assigned after the registrations run)
			-- the rows this card reads: the run's view, or (a card on the match end screen) the final view rows of ITS player, found by the
			-- row's uid, so a joker that is not in the run's view shows its own server values through the same path (lib/ui/end_screen.lua)
			local rv = (card and card.slatro_view) or state.VIEW -- the rows only; the run-level inputs (jokerVariant, ruleset) stay on state.VIEW
			local uid = card and (card.slatro_view_uid or card.slatro_uid)
			local live = content.joker(row.key) or row -- the active table's row, not the one this spec was built from
			local tgt = messages.target_of(rv, uid)
			local target = messages.target_vars(tgt)
			local env = deps.native()
			local suit = tgt and tgt.suit
			-- A joker the active ruleset plays as vanilla renders the game's own localization entry with the game's own vars
			-- (messages.vanilla_render); a reworked / MP-exclusive / kept joker shows our text. Server data decides.
			local looks_like, why
			if env.looks_like then
				looks_like, why = messages.vanilla_render(row.key, content.differs(state.VIEW, state.RULESET, state.MATCH),
					{ centers = env.looks_like.centers, loc = env.looks_like.loc, copy_table = env.looks_like.copy_table,
						generate = env.looks_like.generate, new_ability = env.looks_like.new_ability, keep = content.keep_ours(), target = target,
						colour = (suit and env.suits and env.suits[suit]) or env.inactive,
						display = messages.value_display(rv, uid) })
				if not looks_like and messages.looks_like_failed(live, why) then deps.failed(row.key, why) end
			end
			local line = messages.value_line(rv, uid)
			local main_end
			-- a looks-like copy whose own (colour-coded) Currently line already carries the server's number needs no plain trailing line
			if line and env.uit and not (looks_like and looks_like.value_in_text) then
				main_end = { { n = env.uit.R, config = { align = "bm", padding = 0.02 }, nodes = {
					{ n = env.uit.T, config = { text = line, colour = env.inactive, scale = 0.32 } } } } }
			end
			-- A copier's Compatible / Incompatible box: the server's copy facts (messages.copy_compat), drawn by the native box builder
			local compat = messages.copy_compat(rv, uid)
			local box = compat and env.compat and env.compat(compat)
			if box then
				main_end = main_end or {}
				main_end[#main_end + 1] = box
			end
			if looks_like then
				looks_like.main_end = main_end
				return looks_like
			end
			return { vars = {}, main_end = main_end }
		end,
	}
end

return { joker_spec = joker_spec, RARITY_N = RARITY_N }
