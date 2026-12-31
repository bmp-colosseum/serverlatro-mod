-- The COMPETITIVE overlay's install (moved out of the bootstrap, cleanup-b): start_solo, the Lab's bind, and lib/ui_competitive.lua's
-- install with its controller callbacks, then the G.FUNCS of match / the Lab. The bootstrap calls this chunk ONCE at mod load with
-- (S, F, SMODS, messages, content, ui_lab, match, ui_lab_spawn); S and F are read live, per call.
return function(S, F, SMODS, messages, content, ui_lab, match, ui_lab_spawn)
	-- Arm a solo run on the pending ruleset/seed and open the deck/stake picker (the PRACTICE tab's SOLO RUN and the Lab pick share it).
	local function start_solo(seed, bundle)
		S.COMPETITIVE = true
		F.resume_clear() -- an explicit new run: the old claim on a live game is over (the run's open sets it again)
		S.PENDING_RUN = messages.solo_run(seed, bundle)
		S.RULESET = S.PENDING_RUN.ruleset
		F.logln(S.PENDING_RUN.ruleset .. " active (seed=" .. tostring(S.PENDING_RUN.seed) .. ") -> pick deck/stake, then Play")
		pcall(F.show_deck_picker, S.PENDING_RUN.ruleset, content.bundles(), content.decks())
	end
	-- The Lab pick starts the default solo bundle (the one PRACTICE offers first); the staged scenario rides that newRun.
	ui_lab.bind({ start_solo = function() start_solo(nil, messages.next_choice(messages.solo_bundles(content.bundles()), nil)) end })

	-- The COMPETITIVE overlay UI (lib/ui_competitive.lua): pure UI over this controller. Installed at mod
	-- load (the main menu is built after mods load, so the wrapped builder applies from the first frame).
	pcall(function()
		local ui = assert(SMODS.load_file("lib/ui_competitive.lua", "serverlatro"))()
		S.UI_MOD = ui -- route_push shows its live lobby view and status lines
		ui.install({
			content = content, -- the content store: the draft tile names and the Cocktail check read the table in force
			cfg = F.cfg,
			connected = function() return S.CONN ~= nil and S.AUTHED end,
			player_id = function() return S.PLAYER_ID end,
			resumable = function() return S.RESUMABLE end, -- authed.resumable: the solo button reads RESUME RUN on "solo"
			run_live = function() return S.RUN_LIVE end,
			log = function(s) F.logln(s) end, -- one info line in the mod log (the lobby page reports a failed roster card / a screen fixed after the reply bar)
			leave_competitive = F.leave_competitive,
			save_username = function(name)
				if type(name) == "string" and name ~= "" then F.cfg().username = name end
			end,
			-- the avatar colour (BMP config.blind_col): saved in the mod config at once; the picker then sends it on a live line
			save_avatar_col = function(col)
				local c = messages.avatar_col(col)
				F.cfg().blind_col = c
				pcall(F.save_cfg)
				return c
			end,
			-- the avatar joker (BMP's avatar): the last pick, saved in the mod config only as the next pick's starting point; the card every
			-- seat shows is the key the server echoes
			avatar_joker = function()
				local c = F.cfg()
				return messages.avatar_joker(type(c) == "table" and c.avatar_joker or nil)
			end,
			save_avatar_joker = function(key)
				local k = messages.avatar_joker(key)
				F.cfg().avatar_joker = k
				pcall(F.save_cfg)
				return k
			end,
			-- the LOBBY pickers: the settings a NEXT press on `field` asks for, from the latest lobbyState's settings and the
			-- server's offers + generated lists (pure, messages.lobby_next); never a native table
			lobby_next = function(field, cur)
				return messages.lobby_next(field, cur, { offered = S.OFFERS, bundles = content.bundles(),
					decks = content.decks(), stakes = content.stakes() })
			end,
			-- the lobby's native deck + stake picker (the vanilla run setup): the deck pool narrowed to what the ruleset allows
			-- (returns the number left), the native deck/stake a lobby's settings preselect, and the settings a SELECT asks
			-- for (nil, why when the pick is not one the server accepts); all pure messages over the server's lists
			-- `with_copies`: the double and triple decks too, each a deck of its own (the run select pages list them as cards)
			lobby_filter_decks = function(ruleset, with_copies)
				local decks = content.decks()
				local allowed = messages.lobby_decks(S.OFFERS, content.bundles(), ruleset, decks)
				-- stacked decks are not rows of the cycle: a base deck's x2 / x3 copies are its copies selector (lobby_stack_options)
				if not with_copies then allowed = messages.picker_decks(decks, allowed) end
				return messages.restrict_pool(G.P_CENTER_POOLS.Back, G.P_CENTERS, decks, allowed)
			end,
			-- the copy choices of the deck whose native back is `back` in `ruleset`: { { copies, key, back }, ... } (one entry = no selector)
			lobby_stack_options = function(ruleset, back)
				local decks = content.decks()
				local base = messages.stack_of(decks, messages.deck_key_of_back(decks, back))
				local opts = messages.stack_options(decks, messages.lobby_decks(S.OFFERS, content.bundles(), ruleset, decks), base)
				for _, o in ipairs(opts) do o.back = messages.deck_back_of(decks, o.key) end
				return opts
			end,
			lobby_preset = function(cur)
				cur = type(cur) == "table" and cur or {}
				local decks = content.decks()
				local base, copies = messages.stack_of(decks, cur.deck)
				return { back = messages.deck_back_of(decks, base), copies = copies, copies_back = messages.deck_back_of(decks, cur.deck),
					stake_key = messages.stake_native_key(cur.stake) }
			end,
			lobby_stake_indices = function() return messages.legal_stake_indices(content.stakes(), G.P_STAKES) end,
			lobby_pick = function(cur, back, stake_key)
				return messages.lobby_pick(cur, back, stake_key, { offered = S.OFFERS, bundles = content.bundles(),
					decks = content.decks(), stakes = content.stakes() })
			end,
			-- a lobbyState push as the view model the lobby tab renders (pure, messages.lobby_view)
			lobby_view = function(push, role, my_name) return messages.lobby_view(push, role, my_name) end,
			ruleset_label = function(name) return messages.ruleset_label(S.OFFERS, name) end,
			-- the next solo bundle after `current` (nil -> the first), from the generated bundles table
			next_bundle = function(current)
				return messages.next_choice(messages.solo_bundles(content.bundles()), current)
			end,
			start_solo = start_solo,
			lab = ui_lab, -- the Lab menu: its LAB button on the pre-lobby bar, shown while authed.lab
		})
		match.install_funcs() --@glue
		ui_lab.install_funcs() --@glue
		ui_lab_spawn.install_funcs() --@glue

		F.logln("competitive UI installed (main-menu button + overlay + PvP HUD)")
	end)
end
