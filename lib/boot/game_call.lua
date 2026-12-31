-- The presentation hook points (moved out of the bootstrap, cleanup-b): F.tag_event / BB.tag_event and the F.game_call adapters. The
-- bootstrap calls this chunk ONCE with (S, F, SMODS, messages); SMODS is passed in because the modules may not name it
-- (test/modules_spec.lua static rule). S and F are read live, per call.
return function(S, F, SMODS, messages)
	-- ---- the presentation hook points ----
	-- Two pieces:
	--   F.game_call.*              one adapter per row of the closed field allowlist (3b); each raises S.PRESENTING for the length of its native call;
	--   the event tag (3a)    the core.event_tag lovely patch (EventManager:add_event) tags an event queued while S.PRESENTING > 0 and wraps its func in a depth+1 / depth-1 bracket,
	--                         so an event a game call queued (and the events those queue) still runs inside the presenting depth.
	-- The SMODS-touching pieces live here because the modules may not name SMODS (test/modules_spec.lua static rule).
	do

		-- depth bracket: the native result is returned unchanged, an error is re-raised with its own value (level 0)
		local function close_depth(ok, ...)
			S.PRESENTING = S.PRESENTING - 1
			if not ok then error((...), 0) end
			return ...
		end
		local function in_presenting(fn, ...)
			S.PRESENTING = S.PRESENTING + 1
			return close_depth(pcall(fn, ...))
		end

		-- Tag-and-chain (3a): an event queued while S.PRESENTING > 0 gets slatro_presenting and a func that re-enters the depth. The wrap only
		-- tags: it never reorders, drops or delays an event, and passes every argument through to the native (or the scoring.lua class wrap).
		-- The tag is called by the lovely patch core.event_tag (lovely/core.toml) at the top of the native EventManager:add_event, through BB.tag_event.
		function F.tag_event(event)
			if S.PRESENTING > 0 and type(event) == "table" and type(event.func) == "function" and not event.slatro_presenting then
				local inner = event.func
				event.slatro_presenting = true
				event.func = function(...) return in_presenting(inner, ...) end
			end
		end
		BB.tag_event = F.tag_event

		-- ---- F.game_call: one adapter per row of the closed allowlist (3b). Each takes the ROW table (named fields; `delay` uses row[1]) and card
		-- objects already resolved by the caller; none decides anything. A game call raises S.PRESENTING around its native call.
		F.game_call = {}
		local function def_game_call(name, fn)
			F.game_call[name] = function(row)
				return in_presenting(fn, row)
			end
		end
		local COLOURS = { balanced = { 0.8, 0.45, 0.85, 1 } }
		local function colour_of(name)
			return COLOURS[name] or G.C[name]
		end
		def_game_call("cest", function(row)
			local extra = row.extra
			if type(extra) == "table" then
				local copy = {}
				for k, v in pairs(extra) do copy[k] = v end
				if type(copy.colour) == "string" then copy.colour = G.C[copy.colour] end -- the effect animation names a colour, native wants the G.C table
				extra = copy
			end
			card_eval_status_text(row.card, row.type, row.amount, row.percent, nil, extra)
		end)
		def_game_call("juice_card", function(row) juice_card(row.card) end)
		def_game_call("hand_text", function(row) update_hand_text(row.config or {}, row.vals or {}) end)
		def_game_call("ease_dollars", function(row)
			-- 3c: ease_dollars_calc makes the SMODS override return before money_altered; the previous value is restored even on error
			local previous = SMODS.ease_dollars_calc
			SMODS.ease_dollars_calc = true
			local ok, err = pcall(ease_dollars, row.amount, row.instant)
			SMODS.ease_dollars_calc = previous
			if not ok then error(err, 0) end
		end)
		def_game_call("ease_colour", function(row) ease_colour(G.C[row.target], colour_of(row.colour), row.duration) end)
		def_game_call("ui_colour_reset", function()
			for i = 1, 4 do -- back.lua:160-161: the direct write of UI_CHIPS / UI_MULT back to BLUE / RED
				G.C.UI_CHIPS[i] = G.C.BLUE[i]
				G.C.UI_MULT[i] = G.C.RED[i]
			end
		end)
		def_game_call("attention_text", function(row)
			-- major: "play" = the play area, a card = the player resolved it (a use style's words on the used card); `plain` text is already words
			attention_text({ scale = row.scale, text = row.plain and row.text or localize(row.text), hold = row.hold, align = row.align, offset = row.offset,
				major = row.major == "play" and G.play or (type(row.major) == "table" and row.major) or nil,
				backdrop_colour = row.backdrop, silent = row.silent })
		end)
		def_game_call("play_sound", function(row) play_sound(row.code, row.pitch, row.volume) end)
		def_game_call("juice_up", function(row) row.card:juice_up(row.scale, row.rot_amount) end)
		def_game_call("delay", function(row) delay(row[1]) end)
		def_game_call("highlight_card", function(row) highlight_card(row.card, row.percent, row.dir) end)
		def_game_call("juice_up_blind", function() SMODS.juice_up_blind() end)
		def_game_call("play_area_status_text", function(row) play_area_status_text(row.text, row.silent) end)
		-- Finding-1 adapters (round 2): the rows design 2c/2d need that the first closed set missed.
		-- interrupt_pulse: CE:473 sets G.TAROT_INTERRUPT_PULSE = true, CE:484 sets it nil (row.on false -> nil).
		def_game_call("interrupt_pulse", function(row) G.TAROT_INTERRUPT_PULSE = row.on and true or nil end)
		-- materialize: the create effect animation's emplace + start_materialize (card.lua:1418-1420 emplace, common_events.lua:1939 start_materialize).
		def_game_call("materialize", function(row)
			local area = row.area or row.card.area
			if area and area.emplace then area:emplace(row.card) end
			F.materialize(row.card)
		end)
		-- flip_card: card.lua:1108 / :1148 `G.hand.highlighted[i]:flip()`.
		def_game_call("flip_card", function(row) row.card:flip() end)
		-- restamp_card: the conversion's identity change (card.lua:1113-1143 set_ability / set_base / change_suit / copy_card) is the server's
		-- stamped row (hand.lua F.hand_restamp), never a native recompute.
		def_game_call("restamp_card", function(row) F.hand_restamp(row.card, row.sc) end)
		-- set_seal: card.lua:1187 `highlighted[i]:set_seal(self.ability.extra, nil, true)` -- vanilla's own NON-silent call, which juices the card and
		-- plays the seal's sound itself (Card:set_seal, card.lua:631-633). The silent restamp before it only landed the identity.
		def_game_call("set_seal", function(row)
			local seal = messages.seal_name(row.sc and row.sc.seal or row.card.slatro_seal)
			if seal and row.card.set_seal then row.card:set_seal(seal, nil, true) end
		end)
		-- juice_until: the START of an active joker's juice_card_until loop (DNA / Trading Card first_hand_drawn card.lua:2864 / :2868, Loyalty Card
		-- joker_main :4031, Invisible Joker end_of_round :3342). The loop's eval answers from the effect animation-synchronized server view (active_view).
		def_game_call("juice_until", function(row) if F.start_active_loop then F.start_active_loop(row.card, row.view) end end)
		def_game_call("active_view", function(row) if F.active_set_view then F.active_set_view(row.view) end end)
		-- unhighlight_all: card.lua:1150 `G.hand:unhighlight_all()`.
		def_game_call("unhighlight_all", function() G.hand:unhighlight_all() end)
		-- tilt / pinch / remove_card: the joker-eaten effect animation (card.lua:2908, :2910-2911, :2913-2914).
		def_game_call("tilt", function(row) row.card.T.r = -0.2 end)
		def_game_call("pinch", function(row)
			row.card.states.drag.is = true
			row.card.children.center.pinch.x = true
		end)
		def_game_call("remove_card", function(row)
			if row.card.area then row.card.area:remove_card(row.card) end
			-- Card:remove runs remove_from_deck, which queues an in-blind set_blind(nil, true) (card.lua:878) -- native re-deciding every
			-- card's debuff and running every joker's context -- unless the card is from_quantum (SMODS' own flag for "not a real removal").
			-- While the renderer owns the round that re-decision belongs to the server (the view's debuffed rows), so it is skipped.
			local rr = F.render and F.render.renderer
			if rr and rr.active and rr.active() then row.card.from_quantum = true end
			row.card:remove()
		end)
		-- event: the grouping row. The func is built here from `rows` (an event row never carries code); the nested leaves run inside the
		-- event, which the add_event wrap tags because it is queued while this adapter's own depth is up.
		def_game_call("event", function(row)
			local spec = { trigger = row.trigger, delay = row.delay, blocking = row.blocking, blockable = row.blockable, no_delete = row.no_delete,
				func = function()
					for _, sub in ipairs(row.rows or {}) do F.game_call[sub.game_call](sub) end
					return true
				end }
			G.E_MANAGER:add_event(Event(spec))
		end)
	end
end
