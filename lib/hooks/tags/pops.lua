-- Part of lib/hooks/tags.lua: tag popup colours, the tag ledger, the round eval's grants, the shop / draw pops and the skip's tag steps.
-- Moved as-is from lib/hooks/tags.lua. Loaded through ctx.load_lib; not a module (see bridge_files.parts). Shared state is on W.
return function(S, F, ctx, M, W)
local log, messages, ScreenAreas, BlindCore, RV, verdict = W.log, W.messages, W.ScreenAreas, W.BlindCore, W.RV, W.verdict

-- ---- tag popups (anim-run-boss) -----------------------------------------------------------------------------------
-- Vanilla pops every tag that fires: Tag:yep covers the HUD icon with a "+" (attention_text), plays generic1 + holo1 and
-- removes the icon (tag.lua:62-100). The mod switches off Tag:apply_to_run while online (the server owns the effect), so the
-- pop is rendered here, from SERVER facts only: a tag the server consumed (a Juggle Tag at select, an immediate or pack
-- tag at skip). WHAT the tag did is the server's TAG_CONSUMED step: its `style` picks the pop's colour (lib/present.lua STYLE.tag), its
-- `message` is the moment it answered. A pop with no step in hand (the row fix the screen, which sees only that an icon is no longer held)
-- asks the last step the server sent for that tag (STEP_OF, noted from every reply as it is decoded); a tag the server never sent a
-- step for gets NO colour: Tag:yep itself answers `_colour or G.C.GREEN` (tag.lua:73).
--   CLASS: per-item presentation decided by item key in the mod (a table of what each tag does) -> the server's step says it.
local STEP_OF = {} -- tag key -> { style, moment } of the last TAG_CONSUMED step the server sent for it (server truth, never typed here)
function M.note_tag_steps(server_steps)
	if type(server_steps) ~= "table" then return end
	for _, e in ipairs(server_steps) do
		if type(e) == "table" and e.kind == "TAG_CONSUMED" and type(e.targetKey) == "string" then
			STEP_OF[e.targetKey] = { style = e.style, moment = e.message }
		end
	end
end
local function colour_of_style(style)
	local path = RV.colour_of_tag(style)
	if not path then return nil end
	local c = G and G.C
	for part in path:gmatch("[^.]+") do c = type(c) == "table" and c[part] or nil end
	return c
end
local function tag_pop_colour(key)
	return colour_of_style(STEP_OF[key] and STEP_OF[key].style)
end
-- The spent tag's leaving, by the style of the step the server sent for it: a tag that gave nothing plays vanilla's own nope
-- (Tag:nope, tag.lua:24-60: the text, the cancel sounds, the icon removed) and has nothing to show afterwards, so `fn` is not
-- run; every other tag plays the yep pop and `fn` at its effect animation.
local function spend_tag(t, fn)
	if RV.nopes_of_tag(STEP_OF[t.key] and STEP_OF[t.key].style) and t.nope then
		t.slatro_popping = nil -- no pop is coming, so no shelf row waits on this tag
		return pcall(t.nope, t)
	end
	return pcall(t.yep, t, "+", tag_pop_colour(t.key), fn)
end

-- PURE. The lifecycle stage a view shows, from the VIEW alone (D6a2: native G.STATE is never read for it): the screen the render screen area
-- (lib/render/screen_areas.lua) draws for it. The server flips to SHOP the instant a blind is beaten, but the cash-out screen is the
-- `roundend` screen area's until the player cashes out, so "ROUND_EVAL" (effect animation blind, pre-cash-out) and "SHOP" (the real shop) stay apart.
-- Stages: SELECT | PLAYING | ROUND_EVAL | SHOP | PACK | GAME_OVER | UNKNOWN (no screen area).
local STAGE_OF_SCREEN_AREA = { round = "PLAYING", pvp_wait = "PLAYING", roundend = "ROUND_EVAL", shop = "SHOP", blind_select = "SELECT",
	packs = "PACK", run_end = "GAME_OVER" }
function M.view_stage(view)
	return STAGE_OF_SCREEN_AREA[ScreenAreas.phase_screen_area(view)] or "UNKNOWN"
end

-- PURE. The screen a tag consumed by a reply pops on, from the reply TRANSITION (pre-view stage -> reply view stage). The server
-- stocks the shop in the Cash Out reply, so a tag spent there arrives in a SHOP view while the departing eval box is still up:
-- ROUND_EVAL -> SHOP is still the round-end screen (the pop is active for the first shop tick), SHOP -> SHOP is the shop.
-- `pre` is "UNKNOWN" / nil when no view was rendered before: the reply's own stage.
function M.tag_pop_stage(pre, post)
	if pre == "ROUND_EVAL" and post == "SHOP" then return "ROUND_EVAL" end
	return post
end

-- The view the held-tag row was last DRAWN from: the writer's own render-target memory (what its screen shows), set only when the row
-- is drawn. Not a copy of server truth: a tag render deferred while a stream plays (sync.lua apply_server_writes) leaves it on the
-- screen the row still shows, so the transition it later draws is screen-to-view even when several views were taken in meanwhile.

-- THE TAG LEDGER (screen-clean F): the writer's own record of every tag icon it drew, and which of them the server spent. A pop (eval /
-- shop / draw / pack) is active here and played by a later effect animation; when that effect_animation is cut short or skipped the icon stayed drawn for good.
-- The record is `{ id, tag, key, gone, spent_seq }`: `gone` is set by the icon's own removal (the instance remove is wrapped when the
-- tag is first recorded), `spent_seq` is the stage count when the server's view stopped holding it. The stage count moves when the
-- VIEW's stage changes (server-vs-server); a pop that has not played two stage changes after the server spent it is finished at the
-- writer (removed), and the cleanup reports whatever still survives. Native G.* is never the decision input: a tag is judged by this record
-- against VIEW.heldTags, never by what the HUD shows.
--   CLASS: a tag pop cut short left a drawn tag the server had spent; resolved at the tag writer, and cleanup reports any survivor.

local function entry_of(t)
	if type(t) ~= "table" or type(t.key) ~= "string" then return nil end
	for _, e in ipairs(W.ledger) do if e.tag == t then return e end end
	W.ledger_n = W.ledger_n + 1
	local e = { id = "tag#" .. W.ledger_n, tag = t, key = t.key, gone = false, spent_seq = nil }
	W.ledger[#W.ledger + 1] = e
	local orig = t.remove
	if type(orig) == "function" then
		pcall(function() t.remove = function(self, ...) if e.gone then return end; e.gone = true; return orig(self, ...) end end)
	end
	return e
end

local function mark_spent(t)
	local e = entry_of(t)
	if e and e.spent_seq == nil then e.spent_seq = W.stage_seq end
end

-- The ONE tag builder (defined with the Orbital list below, before any caller runs): every Tag the mod constructs goes through it.

-- PURE. A spent tag's pop has had its moment once the view's stage has changed twice since the server spent it (the longest wait a pop has
-- is the shop's: spent in the cash-out reply, played on the first shop tick).
function M.moment_passed(spent_seq, seq)
	return spent_seq ~= nil and seq - spent_seq >= 2
end

-- PURE. leftover_entries(entries, held_keys, seq) -> list of { id, key, why }: the alive entries the server no longer accounts for. An entry
-- the server still holds (matched by key, multiset) is never listed; a spent entry inside its pop's moment is a pop in flight, spared.
function M.leftover_entries(entries, held_keys, seq)
	local want = {}
	for _, k in ipairs(held_keys or {}) do want[k] = (want[k] or 0) + 1 end
	local out = {}
	for _, e in ipairs(entries) do
		if not e.gone then
			if e.spent_seq == nil then
				if (want[e.key] or 0) > 0 then want[e.key] = want[e.key] - 1
				else out[#out + 1] = { id = e.id, key = e.key, why = "drawn tag the server no longer holds" } end
			elseif M.moment_passed(e.spent_seq, seq) then
				out[#out + 1] = { id = e.id, key = e.key, why = "spent tag whose pop never finished" }
			end
		end
	end
	return out
end

local function finish_entry(e)
	if e.gone then return end
	local t = e.tag
	t.slatro_pop_at_eval, t.slatro_pop_at_shop, t.slatro_pop_at_draw, t.slatro_popping = nil, nil, nil, nil
	if type(t.remove) == "function" then pcall(function() t:remove() end) end
	e.gone = true
end

local function prune_ledger()
	local j = 0
	for i = 1, #W.ledger do
		local e = W.ledger[i]
		if not e.gone then j = j + 1; W.ledger[j] = e end
	end
	for i = #W.ledger, j + 1, -1 do W.ledger[i] = nil end
end

-- the writer's own finish: every spent tag whose pop's moment has passed is removed now
local function finish_passed(rev)
	for _, e in ipairs(W.ledger) do
		if not e.gone and M.moment_passed(e.spent_seq, W.stage_seq) then
			-- never silent: the same line the cleanup writes for what it cleans (a pop that had to be finished is a writer bug)
			log.warn("[SETTLE] cleaned break=writer rev=" .. tostring(rev) .. " area=tags uid=" .. e.id .. " key=" .. tostring(e.key)
				.. " why=spent tag whose pop never finished")
			finish_entry(e)
		end
	end
	prune_ledger()
end

-- The cleanup's tags screen area (lib/render/tags.lua registers it): clean and report what the ledger still holds that the view does not.
function F.cleanup_tags(view)
	if type(view) ~= "table" or type(view.heldTags) ~= "table" then return {} end
	local by_id = {}
	for _, e in ipairs(W.ledger) do by_id[e.id] = e end
	local out = {}
	for _, l in ipairs(M.leftover_entries(W.ledger, view.heldTags, W.stage_seq)) do
		finish_entry(by_id[l.id])
		out[#out + 1] = { area = "tags", uid = l.id, key = l.key, why = l.why }
	end
	prune_ledger()
	return out
end

-- THE ROUND EVAL'S OWN GRANT (the Anaglyph deck's Double Tag after a boss). Vanilla adds it from evaluate_round, in one event queued
-- right behind the eval's background colour (state_events.lua:1163 -> Back:trigger_effect{context='eval'}, back.lua:111-120: add_tag,
-- then generic1 + holo1), i.e. on the cash-out screen behind the blind row. The server grants it in the reply that beats the blind, so
-- the held list of that reply's view already carries it while the last hand is still counting up: the row render holds it back (owed)
-- and the eval plays it at vanilla's place (lib/render/roundend.lua play_rows -> F.grant_eval_tags).
--   CLASS: a presentation effect animation played by the state render that taken in the reply (the held-tag row, at the take in) instead of by the
--   screen the effect animation belongs to: the tag appeared silently mid-hand, seconds before the cash-out screen that vanilla grants it on.
-- "Granted by the round's eval" is server-vs-server: the view the row last showed was a blind in play, the view now taken in is the
-- beaten blind's cash-out screen. A view entered any other way (a relink into the eval, the shop) adds what it holds at once.

-- PURE. Does the eval screen (not the row render) add the tags this view transition brought?
function M.grant_at_eval(pre_stage, post_stage)
	return pre_stage == "PLAYING" and post_stage == "ROUND_EVAL"
end

-- PURE. owed_grants(owed, missing, pre_stage, post_stage) -> owed', add: `missing` is { key = count } the server holds and the row does
-- not show. A blind-to-eval transition owes all of it to the eval; while the eval view stays, what is owed stays out of `add`; any other
-- view drops the debt (the row adds everything).
function M.owed_grants(owed, missing, pre_stage, post_stage)
	local add = {}
	if post_stage ~= "ROUND_EVAL" then
		for k, n in pairs(missing) do add[k] = n end
		return nil, add
	end
	if M.grant_at_eval(pre_stage, post_stage) then
		local o = nil
		for k, n in pairs(missing) do if n > 0 then o = o or {}; o[k] = n end end
		return o, add
	end
	for k, n in pairs(missing) do
		local rest = n - ((owed and owed[k]) or 0)
		if rest > 0 then add[k] = rest end
	end
	return owed, add
end

-- Are tags owed to the eval screen?
function F.eval_grants_owed() return W.eval_grants ~= nil and next(W.eval_grants) ~= nil end

-- The eval's grant IS vanilla's own effect_animation: Back:trigger_effect{context='eval'} (back.lua:108-120) queues its one event (the tag joins the
-- row, then generic1 + holo1) -- vanilla's lines, never a copy of them. The mod's decks carry no trigger_effect, and the branch's two
-- deciders (the back's name / G.GAME.last_blind.boss, the fixed key through the gated add_tag) are switched off at their source for a
-- call carrying `slatro_grant` (lovely/roundend.toml roundend.eval_grant_gate / _add): the SERVER's owed grant is the only trigger and
-- the tag is the server's key. The receiver is a bare back (no native deck is consulted; `effect.center` is what SMODS' own lines in
-- the function read first, lovely/back.toml). Called by the eval's row player (roundend.lua) while it QUEUES the rows, exactly where
-- vanilla's evaluate_round calls it (state_events.lua:1163), so vanilla's event lands right behind the background colour. Each queued
-- event cleanups its own tag when it RUNS: still owed -> added through the real add_tag (vanilla's sounds follow); no longer owed (a later
-- view's row already added it) -> the event ends silently. Returns how many effect animations were queued.
local EVAL_BACK = { name = "", effect = { center = {} } }
-- The runtime marker check's evidence (serverlatro.lua F.lovely_runtime_tick), a diagnostic only: nil, "called" (trigger_effect was
-- called: the gate line has run), "ran" (its event has run: cleaned up here, or the view has since left the eval screen). Returns called, ran.
function F.eval_grant_seen() return W.eval_grant_stage ~= nil, W.eval_grant_stage == "ran" end
local function cleanup_eval_grant(k)
	W.eval_grant_stage = "ran"
	local n = W.eval_grants and W.eval_grants[k]
	if not (n and n > 0) then return false end
	W.eval_grants[k] = n > 1 and n - 1 or nil
	if next(W.eval_grants) == nil then W.eval_grants = nil end
	local add = F.native_add_tag or rawget(_G, "add_tag")
	if not (add and S.ONLINE and G and G.GAME and G.GAME.tags and Tag and G.P_TAGS and G.P_TAGS[k]) then return false end
	-- the one builder, with the list of the view held now (an Orbital granted here takes its own entry, never a roll)
	return (pcall(function() add((W.make_tag(k, { view = S.VIEW }))) end))
end
function F.grant_eval_tags()
	local owed, n = W.eval_grants, 0
	local back = rawget(_G, "Back")
	if not (owed and S.ONLINE and type(back) == "table" and type(back.trigger_effect) == "function") then return n end
	local keys = {}
	for k in pairs(owed) do keys[#keys + 1] = k end
	table.sort(keys)
	for _, k in ipairs(keys) do
		for _ = 1, owed[k] do
			if pcall(back.trigger_effect, EVAL_BACK, { context = "eval", slatro_grant = function() return cleanup_eval_grant(k) end }) then n = n + 1 end
			W.eval_grant_stage = W.eval_grant_stage or "called"
		end
	end
	return n
end

-- PURE. Does the screen fixer pop (rather than silently drop) a tag the server consumed? In the shop (the existing "used"
-- pop), for a round-start tag (Juggle: vanilla pops it when the blind begins, game.lua:3215) and for an eval tag
-- (Investment: paid at the round-end pass, its row already shown on the cash-out screen).
function M.tag_pops_on_consume(phase, cfgType)
	return phase == "SHOP" or cfgType == "round_start_bonus" or cfgType == "eval"
end

-- PURE. Is the pop of a consumed eval tag (Investment) held back to vanilla's moment? Vanilla fires its yep inside the round-eval
-- row pass, after the blind-reward rows (state_events.lua:1177-1189 -> tag.lua:62-100), never when the blind is beaten: the server
-- consumes it in the play reply, so the screen fixer (which runs right after that reply) arms the pop instead of playing it. Once
-- the shop is up the cash-out screen is long gone and the pop plays at once.
function M.tag_pop_at_eval(cfgType, phase)
	return cfgType == "eval" and phase ~= "SHOP"
end

-- A Tag:yep pop queues native events the mod did not mark: the completion marker (sync.lua F.bb_sentinel) goes right behind them.
local function tag_sentinel()
	pcall(F.bb_sentinel)
end

-- Play the pop of the active eval tag `key` (once per tag): the round-eval tag row that pays it is the ONLY caller (roundend.lua
-- emit_row, vanilla's call site state_events.lua:1177-1189), matched by the tag's key, never by position. Returns how many popped.
--   CLASS: the pop owned by several call sites (row, cash-out, shop, apply_to_run hook point) and matched by position -> one screen area, by identity.
function F.pop_eval_tags(key)
	local n = 0
	pcall(function()
		for _, t in ipairs(G and G.GAME and G.GAME.tags or {}) do
			if t.slatro_pop_at_eval and t.yep and t.key == key and n < 1 then
				t.slatro_pop_at_eval = nil
				n = n + 1
				pcall(t.yep, t, "+", tag_pop_colour(t.key), function() return true end)
				tag_sentinel()
			end
		end
	end)
	return n
end

-- PURE. Tags the server applies while it builds the shop (store_joker_create / store_joker_modify / shop_start / voucher_add / shop_final_pass):
-- the moment the server's step for the tag answered is a shop moment (RV.shop_time; the moments and their game.lua call sites are
-- lib/present.lua PHASES). No step from the server = not a shop tag.
function M.tag_pop_at_shop(key)
	return RV.shop_time(STEP_OF[key] and STEP_OF[key].moment)
end

-- PURE. Does vanilla pop this shop tag AFTER it has created the shelf? voucher_add and shop_final_pass (Voucher, Coupon) run behind the
-- shelf creation (game.lua:3150-3177) and store_joker_modify (Foil, Holo, Poly, Negative) from events queued per shelf joker
-- (UI_definitions.lua:849-856); Rare / Uncommon (store_joker_create) and D6 (shop_start) pop with the shelf's own beat.
--   CLASS: one pop moment for every shop tag (the shelf effect animation) while vanilla has three -> the moment is a function of the tag's pass.
function M.tag_pops_after_shelf(key)
	return RV.after_shelf(STEP_OF[key] and STEP_OF[key].moment)
end
-- A shop row the server marked with a tag key (row.tag: the row that tag made; row.editTag: the row it changed) belongs to that pending tag: the shelf drawing
-- claims the first active, unclaimed tag of that key for the row (render/shop.lua) and holds the row's change back until the tag's pop,
-- as vanilla does (Rare / Uncommon: the joker is created invisible and materializes at the pop, tag.lua:352-360; edition tags: the joker
-- is plain at full price until the pop, :395-407; Voucher: the voucher is built at the pop, :313). The pop below runs on the claimed card.
--   CLASS: the renderer guessed which row a tag touched ("the first shelf joker with that edition") from display state while the server
--   had made the row -> the server marks the row and the mod never decides it.
function F.shop_tag_pending(t)
	return type(t) == "table" and (t.slatro_pop_at_shop == true or t.slatro_popping == true)
end
function F.claim_shop_tag(key)
	if type(key) ~= "string" then return nil end
	for _, t in ipairs(G and G.GAME and G.GAME.tags or {}) do
		if t.key == key and F.shop_tag_pending(t) and not t.slatro_row_claimed then
			t.slatro_row_claimed = true
			return t
		end
	end
	return nil
end

-- The shelf card a pending tag was claimed for (the row the server marked), or nil.
local function shelf_card_of(t)
	for _, c in ipairs(G and G.shop_jokers and G.shop_jokers.cards or {}) do
		if c.slatro_tag == t or c.slatro_edit_tag == t then return c end
	end
	return nil
end

-- Play the pops active above, once native is in the shop (render/shop.lua M.open): `after_shelf` selects the pass (false: the shelf
-- effect animation's own pops, true: the ones vanilla queues behind the shelf creation). Every pop is THE TAG STYLE (Tag:yep), and its func shows
-- what the SERVER marked that tag's row with, whatever the tag: a row it made that was drawn hidden comes in (start_materialize), a row
-- it changed takes the server's edition through the edition style (set_edition, its own sound and juice), the row takes the server's
-- price, and `hooks.sync` lays the view onto the shelves again (a row the pop builds is built there).
--   CLASS: one branch per tag key (Rare / Uncommon / Voucher / the edition tags running vanilla's own body) -> one pop, the server's row
--   marks say what it shows.
function F.pop_shop_tags(after_shelf, hooks)
	pcall(function()
		-- behind the shelf, the pops with no shelf card to change come before the per-card ones (vanilla queues those per shelf joker)
		local order = after_shelf and { false, true } or { false }
		for _, changes in ipairs(order) do
		for _, t in ipairs(G and G.GAME and G.GAME.tags or {}) do
			local card = shelf_card_of(t)
			local changing = card ~= nil and card.slatro_edit_tag == t
			if t.slatro_pop_at_shop and t.yep and M.tag_pops_after_shelf(t.key) == (after_shelf == true)
				and (not after_shelf or changing == changes) then
				t.slatro_pop_at_shop = nil
				t.slatro_popping = true
				spend_tag(t, function()
					t.slatro_popping = nil
					local c = shelf_card_of(t) -- looked up when the pop's effect runs: a pop queued before the shelf is laid finds its card here
					if c then
						if c.slatro_tag == t and c.states and c.states.visible == false and c.start_materialize then c:start_materialize() end
						if c.slatro_edit_tag == t and c.slatro_tag_ed and c.set_edition then pcall(c.set_edition, c, c.slatro_tag_ed, true) end
						c.cost = c.slatro_tag_cost or c.cost -- the server's price, at the pop (vanilla couponed + set_cost, tag.lua:352-369)
					end
					if hooks and hooks.sync then hooks.sync() end
					return true
				end)
				tag_sentinel()
			end
		end
		end
	end)
end

-- PURE. Is the pop of a consumed tag held back to the moment vanilla plays it? A round-start tag (Juggle) pops inside
-- update_draw_to_hand (game.lua:3215), after the blind's own pop and the BLIND_SELECT -> DRAW_TO_HAND switch, not while
-- Select is still being handled.
function M.tag_pop_at_draw(cfgType)
	return cfgType == "round_start_bonus"
end

-- The controller lock a Boss Tag's skip holds from the tag's apply until two events after reroll_boss (tag.lua:285-295): the boss
-- Select button stays dead while it still shows the old boss.
local BOSS_TAG_LOCK = "slatro_boss_tag"

local function set_boss_tag_lock(on)
	local locks = G and G.CONTROLLER and G.CONTROLLER.locks
	if locks then locks[BOSS_TAG_LOCK] = on and true or nil end
end

-- Release the lock the way vanilla does (tag.lua:291-295): an event that queues an event that clears it. No queue -> clear now.
local function release_boss_tag_lock()
	local queued = pcall(function()
		F.bb_event(Event({ trigger = "immediate", func = function()
			F.bb_event(Event({ trigger = "immediate", func = function() set_boss_tag_lock(false); return true end }))
			return true
		end }))
	end)
	if not queued then set_boss_tag_lock(false) end
end


-- PURE. The jokers a skip reply added to the server's row, server vs server: rows of the reply's view whose uid the view the skip was
-- sent against did not carry (Top-up Tag). The server streams no CREATE for them, so their effect animation is the tag pop's own func
-- (tag.lua:131-137 creates them inside yep's func event, the pop's third event), not the reply.
function M.skip_created_jokers(pre_view, view)
	local had, out = {}, {}
	for _, j in ipairs(type(pre_view) == "table" and type(pre_view.jokers) == "table" and pre_view.jokers or {}) do
		if type(j) == "table" and j.uid ~= nil then had[j.uid] = true end
	end
	for _, j in ipairs(type(view) == "table" and type(view.jokers) == "table" and view.jokers or {}) do
		if type(j) == "table" and j.uid ~= nil and not had[j.uid] then out[#out + 1] = { uid = j.uid, key = j.key, row = j } end
	end
	return out
end

-- PURE. The reply the skip's stream is voiced from when the tag pop makes `created` jokers itself (yep's func, tag.lua:131-137): the
-- reply's net events for those uids are dropped, so the player animation step lists no second create effect animation (materialize cues) for a card the pop
-- already made. Everything else in the reply is untouched; no created cards = the reply itself.
-- `paid` (true when the pops' own steps paid the skip's dollars, each pop its step's amount): the reply's net money event is dropped, so
-- the money is shown once, behind the pop that paid it.
function M.skip_voice_reply(reply, created, paid)
	if type(reply) ~= "table" then return reply end
	local has_created = type(created) == "table" and #created > 0
	if not has_created and not paid then return reply end
	local mine = {}
	for _, c in ipairs(has_created and created or {}) do mine[c.uid] = true end
	local copy = {}
	for k, v in pairs(reply) do copy[k] = v end
	if type(reply.events) == "table" then
		local events = {}
		for _, ev in ipairs(reply.events) do
			local made = type(ev) == "table" and ev.uid ~= nil and mine[ev.uid]
			local shown = paid and type(ev) == "table" and ev.kind == "MONEY"
			if not (made or shown) then events[#events + 1] = ev end
		end
		copy.events = events
	end
	return copy
end

-- LATENCY L5. PURE. Does the VIEW declare WHEN the offered skip tag fires (counters.offeredTagConsumedOnSkip: at the skip, so it pops on the
-- press, or held for a later moment, so it goes to the tag row)? That moment is on the tag's vanilla tooltip, not hidden information, so the
-- press may run native's skip and the pop at once; the tag's CONTENT (the pack's cards, the re-rolled boss, Top-up's jokers, Orbital's new
-- levels) is never on the view and is only shown from the reply (accepted / build_pop below). A missing flag (an older server, no offered
-- tag) declares nothing: the skip is held, not optimistic.
--   CLASS: the mod waited for the reply to learn a fact the server could send beforehand (a tag's trigger moment) -> it is on the view.
function M.skip_tag_declared(view)
	return type(view) == "table" and type(view.offeredTag) == "string" and view.offeredTag ~= ""
		and type(view.offeredTagConsumedOnSkip) == "boolean"
end

-- The guards read the VIEW only (never native). Exactly `true` vouches; an older server with no verdict never takes the optimistic path.
function M.skip_guard(view)
	return verdict(view, "canSkipBlind") == true and M.skip_tag_declared(view) and not (view and view.openPack)
end

-- PURE. THE TAG STEPS of a reply, in stream order: every TAG_GRANTED is { kind = "grant", key, source } (an icon joins the row), every
-- TAG_CONSUMED is { kind = "pop", key, moment, dollars, style } (an icon pops; `moment` is the Trigger name the server says it answered,
-- `dollars` what that one application paid, `style` what kind of step it is: a TAG_PAYS step shows its dollars even at $0). What the tag DID follows its entry in the stream (DOLLARS, LEVELUP, ...) and is played by
-- the event player with those entries' own styles; nothing here knows which tag it is.
function M.tag_steps(server_steps)
	local out = {}
	if type(server_steps) ~= "table" then return out end
	for _, e in ipairs(server_steps) do
		if type(e) == "table" and type(e.targetKey) == "string" then
			if e.kind == "TAG_GRANTED" then
				out[#out + 1] = { kind = "grant", key = e.targetKey, source = e.source }
			elseif e.kind == "TAG_CONSUMED" then
				out[#out + 1] = { kind = "pop", key = e.targetKey, moment = e.message, dollars = tonumber(e.amount) or 0, style = e.style }
			end
		end
	end
	return out
end

-- PURE. The vanilla context a skip-time pop step answers, from the step's moment (lib/present.lua context_of_moment); nil when it has none.
function M.step_context(step)
	return type(step) == "table" and RV.context_of_moment(step.moment) or nil
end

-- PURE. The hand the server names on the panel whose tag a skip offers (the offering panel's orbitalHand, on the pre-skip view), as
-- native's hand name, or nil when it names none. The hand is the server's, never native's own pseudoseed roll.
function M.offered_hand(view)
	local animation_steps = BlindCore.select_screen(view)
	local panel = animation_steps and animation_steps.on_deck and animation_steps.panels[animation_steps.on_deck]
	return panel and panel.orbitalHand or nil
end

-- THE ONE TAG BUILDER (make_tag below, published as F.build_tag). Vanilla's Tag:set_ability reads G.orbital_hand first (tag.lua:105), the very hook point its own copy
-- uses (tag.lua:324-328), so a press-built tag and a copy both carry the server's hand.
--   CLASS: native (Tag:set_ability, SMODS's roll, tag.lua:117-122) rolls a server-owned Orbital hand on a build path of its own and the mod
--   overwrites it afterwards -> every Tag the mod builds goes through ONE builder with the server's list armed; a build the server gave no

W.resets[#W.resets + 1] = function() for k in pairs(STEP_OF) do STEP_OF[k] = nil end end
W.STEP_OF, W.colour_of_style, W.tag_pop_colour, W.spend_tag, W.entry_of, W.mark_spent = STEP_OF, colour_of_style, tag_pop_colour, spend_tag, entry_of, mark_spent
W.finish_passed, W.tag_sentinel, W.set_boss_tag_lock, W.release_boss_tag_lock = finish_passed, tag_sentinel, set_boss_tag_lock, release_boss_tag_lock
end
