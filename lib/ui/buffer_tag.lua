-- BB.render.renderer part: the BUFFER button and the BUFFERED tags. Loaded by lib/render/renderer.lua M.install (called with S, F, ctx, M, W).
-- Shown only while the player turned it on (config row buffer_button, default off) and view.actions.canBuffer is true, or while our own
-- buffer is held; hidden everywhere else.
--
-- Technical notes:
--   * A BUFFER button in the play row (native's create_UIBox_buttons tree, one column between the Sort panel and the last button, the
--     look of the Play / Discard columns: r 0.1, shadow, hover, scale 0.45 text). It is enabled while 1-5 cards are highlighted; the press
--     sends {"type":"bufferHand","cardUids":[...]} (the highlighted cards' server uids, F.action notify) and nothing else: the server
--     accepts or refuses, this file decides nothing about the buffer itself.
--   * While a buffer is pending (view.buffer.uids, messages.buffer_uids: OUR buffer only, read from the view in force; absent = none) the
--     buffered cards wear a BUFFERED tag (a small purple label child of the card), the button reads BUFFERED and is disabled (a buffered
--     hand is a commitment: there is no cancel, the server fires it), and Play / Discard look disabled (M.buffer_pending() is read by the renderer's button_from_view). The server refuses every hand
--     action, Play included, while a buffer is pending; the greyed buttons only show that.
--   * A refusal reason (the push's `reason`, or the reply's) shows once as a short popup, its words from messages.buffer_refusal_text.
-- The one per-frame driver is the button node's own func (G.FUNCS.slatro_buffer_btn); no tick, no per-item check. What shows comes from
-- view.actions.canBuffer (the server's availability answer) and view.buffer (our own pending buffer); native G.* is only the render
-- target and the highlight INPUT.
-- The pure half is M.buffer_ui (button state / uid_list / tag_changes / reason_key / popup_text): plain data in, plain data out.
--

return function(S, F, ctx, M, W)
local log = ctx.log
local messages = ctx.messages or ctx.load_lib("lib/messages.lua")

local B = { CONFIG_KEY = "buffer_button", MAX = 5, LABEL = "BUFFER", HELD = "BUFFERED", TAG = "BUFFERED", CHILD = "slatro_buffered", POPUP_GAP = 3 }
M.buffer_ui = B

-- Whether the Play / Discard button is live: the view's action flag, a selection within the limit, and NO pending buffer (every hand
-- action is refused by the server while one is held, so the buttons are greyed to say so). Pure: plain values in, a boolean out.
function B.hand_button_ok(actions, can_key, selected, limit, buffer_pending)
	return actions[can_key] ~= false and selected > 0 and (limit == nil or selected <= limit) and not buffer_pending
end

-- ---- pure -------------------------------------------------------------------------------------------------------------------------

-- the pending uids as a list: a list { 4, 7 } or a set { [4] = true }; nil / empty = none
function B.uid_list(buf)
	local u = type(buf) == "table" and buf.uids or nil
	if type(u) ~= "table" then return {} end
	local out = {}
	if u[1] ~= nil then
		for _, v in ipairs(u) do out[#out + 1] = v end
	else
		for k, v in pairs(u) do if v == true then out[#out + 1] = k end end
		table.sort(out, function(a, b) return tostring(a) < tostring(b) end)
	end
	return out
end

function B.pending(buf) return #B.uid_list(buf) > 0 end

-- The button's face. i = { can = view.actions.canBuffer (the server's verdict; absent = false), buf = buffer_state or nil, selected =
-- highlighted cards, unstamped = highlighted cards with no server uid, uids = their uids }. -> { shown, label, enabled, action = "buffer"
-- | nil, uids }. It shows only while the server offers it (canBuffer) or while our own buffer is held (a view fact: the BUFFERED face;
-- the server takes no second commit, so canBuffer is false then). A held buffer cannot be withdrawn, so no step carries a cancel.
-- i.opt = the player's buffer_button setting: off hides the offer (a held buffer still shows).
function B.button_state(i)
	local held = i ~= nil and B.pending(i.buf)
	if not (i and ((i.can == true and i.opt == true) or held)) then return { shown = false, label = "", enabled = false } end
	if held then return { shown = true, label = B.HELD, enabled = false } end
	local n = tonumber(i.selected) or 0
	local ok = n >= 1 and n <= B.MAX and (tonumber(i.unstamped) or 0) == 0
	return { shown = true, label = B.LABEL, enabled = ok, action = ok and "buffer" or nil, uids = ok and i.uids or nil }
end

-- Which highlighted cards the buffer holds (their slatro_uid is in `uids`), to lower: -> list of cards; uids nil = none.
function B.lower_cards(highlighted, uids)
	local out = {}
	if type(uids) ~= "table" then return out end
	local want = {}
	for _, u in ipairs(uids) do want[u] = true end
	for _, c in ipairs(highlighted or {}) do
		if c.slatro_uid ~= nil and want[c.slatro_uid] then out[#out + 1] = c end
	end
	return out
end

-- the request's extra fields for a button state (nil when that state sends nothing)
function B.request(pl)
	if pl.action ~= "buffer" or type(pl.uids) ~= "table" or #pl.uids == 0 then return nil end
	local parts = {}
	for _, u in ipairs(pl.uids) do parts[#parts + 1] = type(u) == "number" and tostring(u) or ('"' .. tostring(u) .. '"') end
	return "bufferHand", ',"cardUids":[' .. table.concat(parts, ",") .. "]"
end

-- Which hand cards gain or lose the tag. cards = { { uid, tagged } ... }, want = set of uids -> { add = { i... }, drop = { i... } } (indices into cards)
function B.tag_changes(cards, want)
	local add, drop = {}, {}
	for i, c in ipairs(cards or {}) do
		local wanted = c.uid ~= nil and want ~= nil and want[c.uid] == true
		if wanted and not c.tagged then add[#add + 1] = i
		elseif c.tagged and not wanted then drop[#drop + 1] = i end
	end
	return { add = add, drop = drop }
end

-- The uids the tags should mark: the view's pending buffer minus the uids the server FIRED (bufferPlayed names them). The fire's update
-- is rendered behind the play steps and its view is taken in only after it, so the view in force still lists the buffer while the
-- cards fly: the fire itself is the fact that ends their tag. A fired uid is forgotten once the view in force stops listing it.
-- -> want (set), remaining fired (set)
function B.want_tags(uids, fired)
	local want, still, listed = {}, {}, {}
	for _, u in ipairs(uids or {}) do
		listed[u] = true
		if not (fired and fired[u]) then want[u] = true end
	end
	for u in pairs(fired or {}) do if listed[u] then still[u] = true end end
	return want, still
end

-- The reply to a commit is either "held" (nothing played: view.buffer lists the uids) or, when the server played the cards at once because
-- the holder was not strictly ahead, the PLAY itself: an accepted reply carrying the play's steps. -> the play result in
-- the shape the renderer's press_buffered takes, or nil for a held commit. PURE.
function B.play_of_reply(r)
	if type(r) ~= "table" or r.accepted ~= true or type(r.replay) ~= "table" or #r.replay == 0 or type(r.view) ~= "table" then return nil end
	return {
		score = r.view.roundScore, accepted = true, handsLeft = r.view.handsLeft, hand = r.view.hand or {}, view = r.view,
		replay = r.replay, events = type(r.events) == "table" and r.events or nil,
		roundEndReplay = type(r.roundEndReplay) == "table" and r.roundEndReplay or nil,
	}
end

-- a reason as the messages carries it: a key string, or { key = ... }
function B.reason_key(reason)
	if type(reason) == "string" and reason ~= "" then return reason end
	if type(reason) == "table" and type(reason.key) == "string" and reason.key ~= "" then return reason.key end
	return nil
end

-- the popup for a refusal, once: -> text | nil, and the new memory { text, t }. Same text inside POPUP_GAP seconds is the same refusal
-- (the reply and the push both carry it); no reason forgets the memory so the next refusal shows.
function B.popup_text(last, reason, now)
	local key = B.reason_key(reason)
	if key == nil then return nil, nil end
	local text = messages.buffer_refusal_text(key)
	if last and last.text == text and (now - last.t) < B.POPUP_GAP then return nil, last end
	return text, { text = text, t = now }
end

-- ---- shell ------------------------------------------------------------------------------------------------------------------------

local last_popup = nil
local face = { text = "" } -- the T node's live text (ref_table / ref_value)

local function buffer_state()
	local uids = messages.buffer_uids(S.VIEW) -- OUR pending buffer, from the view in force (nil = none)
	if uids == nil then return nil end
	return { uids = uids }
end

function M.buffer_pending() return B.pending(buffer_state()) end

local function now() return (G.TIMERS and G.TIMERS.REAL) or os.clock() end

local function say(reason)
	local text, mem = B.popup_text(last_popup, reason, now())
	last_popup = mem
	if text then F.popup(text, G.C.RED) end
end

local function inputs()
	local unstamped, n = 0, 0
	local rows = {}
	for _, c in ipairs((G.hand and G.hand.highlighted) or {}) do
		n = n + 1
		if c.slatro_uid ~= nil then rows[#rows + 1] = { uid = c.slatro_uid, x = c.T and c.T.x or 0 } else unstamped = unstamped + 1 end
	end
	local uids = W.Core.send_order(rows) -- left to right, as the play / discard actions send them
	local a = S.VIEW ~= nil and type(S.VIEW.actions) == "table" and S.VIEW.actions or nil
	-- While a watched game presses its recorded buffered hand the button is built as if the offer and the viewer's option were both on
	-- (a flag read here; the view and the mod's config are never written for it).
	local forced = S.WATCH and F.watch_play.buffer_forced() or false
	return { can = forced or (a ~= nil and a.canBuffer == true), opt = forced or F.config_flag(B.CONFIG_KEY) == true, buf = buffer_state(), selected = n, unstamped = unstamped, uids = uids }
end

local FIRED = {} -- uids of a fired buffered hand, until the view in force stops listing them

local function drop_tag(c)
	if c.children ~= nil and c.children[B.CHILD] ~= nil then c.children[B.CHILD]:remove(); c.children[B.CHILD] = nil end
end

-- The server fired the buffered hand (the bufferPlayed push, handed over by press_buffered): its tags go the moment the fire starts, off
-- the cards `cards`, and stay off while the view in force still lists the buffer.
function M.buffer_fired(uids, cards)
	for _, u in ipairs(uids or {}) do FIRED[u] = true end
	for _, c in ipairs(cards or {}) do pcall(drop_tag, c) end
end

if W.resets then W.resets[#W.resets + 1] = function() FIRED = {} end end -- the renderer's one on_leave runs every part's resets

local function sync_tags(buf)
	local want
	want, FIRED = B.want_tags(B.uid_list(buf), FIRED)
	local cards = {}
	for i, c in ipairs((G.hand and G.hand.cards) or {}) do
		cards[i] = { uid = c.slatro_uid, tagged = c.children ~= nil and c.children[B.CHILD] ~= nil }
	end
	local ch = B.tag_changes(cards, want)
	for _, i in ipairs(ch.drop) do
		local c = G.hand.cards[i]
		c.children[B.CHILD]:remove(); c.children[B.CHILD] = nil
	end
	for _, i in ipairs(ch.add) do
		local c = G.hand.cards[i]
		c.children[B.CHILD] = UIBox{
			definition = { n = G.UIT.ROOT, config = { align = "cm", colour = G.C.CLEAR }, nodes = {
				{ n = G.UIT.R, config = { align = "cm", padding = 0.04, r = 0.08, colour = G.C.PURPLE, shadow = true }, nodes = {
					{ n = G.UIT.T, config = { text = B.TAG, scale = 0.25, colour = G.C.UI.TEXT_LIGHT, shadow = true } } } } } },
			config = { align = "bm", offset = { x = 0, y = -0.35 }, major = c, parent = c },
		}
	end
end

-- the button column in the play row's tree: hidden (zero size, no button) until the button state shows it
local function button_node(text_scale)
	return { n = G.UIT.C, config = { id = "buffer_button", align = "cm", padding = 0, minw = 0, minh = 0, r = 0.1, colour = G.C.CLEAR, func = "slatro_buffer_btn" }, nodes = {
		{ n = G.UIT.R, config = { align = "cm", padding = 0 }, nodes = {
			{ n = G.UIT.T, config = { ref_table = face, ref_value = "text", scale = text_scale, colour = G.C.UI.TEXT_LIGHT, shadow = true } } } } } }
end

-- Native's create_UIBox_buttons tree gains the column (a hand-built ROOT with the two main buttons around the Sort panel: the node goes
-- last-but-one). Only in a server run; any other tree is returned as it came.
function B.extend(def)
	if S.ONLINE ~= true or type(def) ~= "table" or type(def.nodes) ~= "table" or #def.nodes < 3 then return def end
	table.insert(def.nodes, #def.nodes, button_node(0.45))
	return def
end

local function apply_layout(e, pl)
	local c = e.config
	if pl.shown then
		c.minw, c.minh, c.padding, c.hover, c.shadow = 1.8, 1.3, 0.2, true, true
		c.colour = pl.enabled and G.C.PURPLE or G.C.UI.BACKGROUND_INACTIVE
		c.button = pl.enabled and "slatro_buffer_press" or nil
		-- Native reads config.button ONCE, at (re)calculate, to make a node clickable (engine/ui.lua:373-374 sets collide.can and
		-- click.can only when the key is set THEN). The node is built with no button, so a button that comes later (cards highlighted
		-- after the column showed) would look live and never take a click: the states are set here, and config.button alone says
		-- whether the press does anything.
		if type(e.states) == "table" then
			if e.states.collide then e.states.collide.can = true end
			if e.states.click then e.states.click.can = true end
		end
	else
		c.minw, c.minh, c.padding, c.hover, c.shadow = 0, 0, 0, false, false
		c.colour, c.button = G.C.CLEAR, nil
		if type(e.states) == "table" then -- hidden: nothing under the zero-size node takes a hover or a click
			if e.states.collide then e.states.collide.can = false end
			if e.states.click then e.states.click.can = false end
		end
	end
	face.text = pl.label
end

function B.install()
	F.config_row({ key = B.CONFIG_KEY, label = "Buffer button", default = false })
	M.buffer_refused = say -- the bufferState push's reason (match_push.lua routes it here): a cue, shown once
	G.FUNCS.slatro_buffer_btn = function(e)
		local inp = inputs()
		local pl = B.button_state(inp)
		local was = e.config.slatro_shown -- on the node itself: a rebuilt row starts hidden again
		apply_layout(e, pl)
		if was ~= pl.shown then
			e.config.slatro_shown = pl.shown
			if G.buttons then G.buttons:recalculate() end
		end
		sync_tags(pl.shown and inp.buf or nil)
	end
	G.FUNCS.slatro_buffer_press = function(e)
		local typ, extra = B.request(B.button_state(inputs()))
		if typ == nil then log.info("[BUFFER] press ignored: no sendable commit (nothing selected, a card without a server id, or a buffer already held)"); return end
		if not S.CONN then log.info("[BUFFER] press ignored: not connected"); F.popup("NOT CONNECTED", G.C.RED); return end
		local pre_view, sent_uids = S.VIEW, B.button_state(inputs()).uids
		log.info("[BUFFER] press: committing " .. tostring(#sent_uids) .. " card(s) to the server")
		F.action(typ, extra, function(r)
			local play = B.play_of_reply(r)
			log.info("[BUFFER] reply: " .. (play and "played now (the server did not hold it)" or (r and r.accepted == true) and "held" or ("refused: " .. tostring(B.reason_key(r and r.reason) or "no reason"))))
			if play then
				-- played at once: the reply is the play, rendered as the press the player made (the view it was sent against is the pre-view)
				local rr = F.render.renderer
				if rr and rr.press_buffered then rr.press_buffered(play, sent_uids, pre_view); return end
			end
			if r and r.accepted == true then
				-- The runner taken in the reply's view (view.buffer) before this ran: the BUFFERED face and tags read it. The committed
				-- cards drop back into the hand (the tag marks them, not the raised highlight); nothing pending in the view = nothing lowered.
				for _, c in ipairs(B.lower_cards((G.hand and G.hand.highlighted) or {}, messages.buffer_uids(S.VIEW))) do
					G.hand:remove_from_highlighted(c)
				end
				return
			end
			say(r and r.reason or "buffer.refused")
		end, { notify = true, label = "BUFFER" })
	end
	if type(rawget(_G, "create_UIBox_buttons")) == "function" then
		local _buttons = create_UIBox_buttons
		function create_UIBox_buttons(...)
			local def = _buttons(...)
			local ok, out = pcall(B.extend, def)
			if not ok then log.warn("[BUFFER] play row extension failed: " .. tostring(out)) end
			return def
		end
	end
	F.logln("[BUFFER] installed: BUFFER button + BUFFERED tags (PvP blind only)")
end

return B
end
