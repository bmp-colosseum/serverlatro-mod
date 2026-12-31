-- The Almanac draft: shows the server's offer (view.almanacOffer) as an overlay of deck backs and answers it with almanacPick.
--
-- Technical notes:
-- The overlay renders from the VIEW only (F.almanac_offer, lib/sync.lua); legality (acquirable decks, MUST_PICK, held decks) is the
-- server's: the pass button shows only when the offer says canPass == true (the server's own verdict), and a refusal's reason (the server's own text) shows on the overlay, which stays up.
-- One check_messages step (F.almanac_sync) owns open and close: it opens when the online run's view carries an offer, rebuilds when the
-- offer changes (ante or choices) and closes when the view carries none (the reply of the pick, a push, a clock autoPick, a reconnect).
-- Ownership: the UIBox this module opened is kept (G.OVERLAY_MENU right after overlay_menu). "On screen" = that box is still
-- G.OVERLAY_MENU; it is closed only when it is (a foreign overlay is never touched), and when another overlay replaced it and closed
-- again while the offer is pending, the next step opens the draft anew. While a foreign overlay is up the draft waits.
-- A click on a deck only highlights it (render-only: the module local `selected`, dropped with a new offer); the CONFIRM button sends it.
-- Nothing native is switched on or off: the shop stocks from the server's view after the pick, never before (the server raises the offer
-- before the shop's stock exists). The picks are notify actions (F.action_tracked): the accepted reply's view is taken in by the action
-- layer, so "did it land" is the next view having no offer. The held decks are not on the wire (facts.cocktailDecks was removed), so the
-- overlay has no held-decks list.
-- Written as a function that receives (S, F, ctx) and returns its table; see lib/transport.lua.

return function(S, F, ctx) --@wrap
local M = {} --@wrap
local Draft = ctx.load_lib("lib/ui/almanac_draft.lua")

-- module-private render facts (reset on leave): the signature of the offer on screen, the box we opened, its live status table, the
-- highlighted deck, a pick in flight, a generation that stales an old send's callbacks, the offer on screen
local shown_sig, box, status, selected, sending, gen, cur_offer = nil, nil, nil, nil, false, 0, nil
local demo_offer = nil -- the menushots test seam's synthetic offer (SRVLATRO_AUTOPILOT=menushots only)

-- the effect pair, replaceable by the spec: open(model) builds and shows the overlay and returns its box, close(box) removes that box
-- (only called while it is on screen), current() = the overlay that is up now (any owner) or nil
M.ui = {
	open = function(model)
		G.FUNCS.overlay_menu({ definition = Draft.definition(model) })
		return G.OVERLAY_MENU
	end,
	close = function(b)
		if G and b ~= nil and G.OVERLAY_MENU == b then G.FUNCS.exit_overlay_menu() end
	end,
	current = function() return G and G.OVERLAY_MENU or nil end,
}

local function offer_now()
	if demo_offer then return demo_offer end
	if not (S.ONLINE == true and S.RUN_LIVE == true) then return nil end
	return F.almanac_offer(S.VIEW)
end

local function say(text)
	if status then status.value = text end
end

-- remove our own box when it is the one on screen; forget it either way
local function release()
	local b = box
	box = nil
	if b ~= nil and M.ui.current() == b then pcall(M.ui.close, b) end
end

local function forget()
	release()
	shown_sig, status, selected, sending, cur_offer = nil, nil, nil, false, nil
	gen = gen + 1
end

-- build and show the overlay for `offer` (selected + status as they stand). Returns true when it opened.
local function open_now(offer)
	local model = Draft.model(offer, Draft.lookup_from(G), selected)
	if not model then return false end
	model.status = status
	local ok, b = pcall(M.ui.open, model)
	if not ok then
		F.logln("almanac draft: overlay FAILED: " .. tostring(b))
		return false
	end
	box = b
	F.logln("almanac draft: offer for ante " .. tostring(offer.ante) .. " shown (" .. #offer.choices .. " decks)")
	return true
end

-- the check_messages step: reconcile the overlay with the view's offer. Returns true when it opened or closed something.
function F.almanac_sync()
	local offer = offer_now()
	if not offer then
		if shown_sig == nil then return false end
		forget()
		-- the pick's deck may start with a pack (Orange): the server opened it over the shop, whoever answered the offer (us, the clock)
		if S.ONLINE == true then F.render.packs.open_given(S.VIEW) end
		return true
	end
	local sig = Draft.signature(offer)
	if sig ~= shown_sig then
		release()
		shown_sig, status, selected, sending, cur_offer = sig, { value = "" }, nil, false, offer
		gen = gen + 1
	end
	if box ~= nil and M.ui.current() == box then return false end
	box = nil
	if M.ui.current() ~= nil then return false end -- another overlay is up: wait for it
	return open_now(offer)
end

-- A click on an offered deck: highlight it (render only) and rebuild the overlay so the hint and CONFIRM show.
function M.select(key)
	if sending or shown_sig == nil or cur_offer == nil then return false end
	if type(key) ~= "string" or not key:match("^[%w_]+$") then return false end
	local offered = false
	for _, k in ipairs(cur_offer.choices) do offered = offered or k == key end
	if not offered or key == selected then return false end
	selected = key
	say("")
	if box ~= nil and M.ui.current() == box then
		release()
		open_now(cur_offer)
	end
	return true
end

-- Send an answer. key = the offered deck's content key; nil = pass (the server refuses it while an offered deck is acquirable).
function M.send(key)
	if sending or shown_sig == nil then return false end
	local extra = ""
	if key ~= nil then
		if type(key) ~= "string" or not key:match("^[%w_]+$") then return false end
		extra = ',"key":"' .. key .. '"'
	end
	sending = true
	say("")
	local pre_view = S.VIEW -- the view the pick was sent against
	local my_gen, target = gen, status -- a stale reply must not touch a newer overlay
	local began = F.action_tracked("almanacPick", extra, {
		label = key and "deck pick" or "pass",
		on_ok = function(r)
			if gen == my_gen then sending = false end
			-- the reply stocks the shop and grants the deck's cards, slots and money: drawn through the one reply path every action uses
			--   CLASS: a reply's view was stored but never drawn (the shop stayed empty behind an accepted pick).
			F.voice_reply(r, r.view, pre_view, { pays = true })
		end,
		on_fail = function(text)
			if gen ~= my_gen then return end
			sending = false
			if target then target.value = string.upper(tostring(text)) end
		end,
	})
	if not began then sending = false end
	return began
end

function M.confirm()
	if selected == nil then return false end
	return M.send(selected)
end

ctx.on_leave(function() --@wrap
	forget()
	demo_offer = nil
end) --@wrap

function M.install() --@wrap
	G.FUNCS.slatro_almanac_pick = function(e)
		local ref = e and e.config and e.config.ref_table
		M.select(ref and ref.key)
	end
	G.FUNCS.slatro_almanac_confirm = function() M.confirm() end
	G.FUNCS.slatro_almanac_pass = function() M.send(nil) end
	F.on_check_messages(F.almanac_sync)
	if os.getenv("SRVLATRO_AUTOPILOT") == "menushots" then -- screenshot entry points: a synthetic offer through the real overlay
		local function demo(pick, refusal)
			forget()
			demo_offer = { ante = 2, canPass = true, choices = { "d_red", "d_blue", "d_black" } }
			F.almanac_sync()
			if pick then M.select(pick) end
			if refusal then say(refusal) end
		end
		G.FUNCS.slatro_demo_almanac = function() demo() end
		G.FUNCS.slatro_demo_almanac_selected = function() demo("d_blue") end
		G.FUNCS.slatro_demo_almanac_refused = function() demo("d_red", "DECK ALREADY HELD") end
	end
end --@wrap

return M --@wrap
end --@wrap
