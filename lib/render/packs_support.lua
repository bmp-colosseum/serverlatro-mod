-- Part of lib/render/packs.lua: small helpers the other pack parts share (event helper, current pack item, refusal popup). Loaded first.
--
-- Technical notes:
-- Covers the event helper, the ownership answers, the view's current pack item, the phase state, the lovely marker check, the
-- view-following syncs, and the refusal popup. Loaded first by packs.lua (called with S, F, ctx, M, W); exports on W. Mod bookkeeping
-- only: never decides a game fact, never owns a screen.
return function(S, F, ctx, M, W)
local log = ctx.log
local Core, ScreenAreas, RCore = W.Core, W.ScreenAreas, W.RCore

local function renderer() return F.render and F.render.renderer end
local ev = RCore.ev_by(function(e) return F.bb_event(Event(e)) end)

-- Is the pack screen this module's for `view`? One answer, server-vs-server (the view's openPack + the online flag).
local function owned(view, site, subject_uid)
	return ScreenAreas.screen_area(site, view, S.ONLINE, subject_uid) == "packs"
end
M.owned = owned
-- the view's open pack is one this screen already opened (and may have closed since): a stale view must not open it again
function M.opened_already(view) return Core.is_known_pack(W.LAST_OPENED, view) end
-- the sites the screen area table does not list (create_card, set_seal, set_edition, can_use_consumeable): the phase alone
local function in_pack_phase(view) return S.ONLINE == true and ScreenAreas.phase_screen_area(view) == "packs" end

local function state(name) return G and G.STATES and G.STATES[name] end
-- the CURRENT view's pack item for a pack card, found by the card's uid (nil: the view no longer lists it)
local function live_item(card)
	local id = card and card.slatro_pack_item
	local op = S.VIEW and S.VIEW.openPack
	if not (id and type(op) == "table") then return nil end
	for _, it in ipairs(op.items or {}) do
		if it.uid == id.uid then return it end
	end
	return nil
end
local function take_update(view) local r = renderer(); if r and r.take_update then r.take_update(view) elseif type(view) == "table" then F.view_take_update(view) end end
-- the native state a pack interrupts / returns to, from the VIEW's phase (server truth), never from a G.STATE captured at open
local PHASE_STATE = { SHOP = "SHOP", BLIND_SELECT = "BLIND_SELECT" }
local function phase_state(view)
	local n = type(view) == "table" and PHASE_STATE[view.phase] or nil
	return n and state(n) or nil
end

local function real_now() return G and G.TIMERS and G.TIMERS.REAL or nil end

-- The use_* markers sit inside use_card's body (lib/lovely_check.lua RUNTIME_IDS): a patch miss shows once a call's effect animation has run, so each
-- id the call passes through is checked then (the same deferred check as shop.lua's buy / reroll markers).
local function check_markers(seen)
	local chk = ctx.load_lib and ctx.load_lib("lib/lovely_check.lua")
	if not (chk and type(F.lovely_rt_done) == "table") then return end
	local missing = chk.runtime_missing(rawget(_G, "BBR_LOVELY"), seen, F.lovely_rt_done)
	for id in pairs(seen) do F.lovely_rt_done[id] = true end
	local msg = chk.message(missing)
	if msg then F.logln(msg); F.popup(msg, G.C.RED, 12) end
end

-- the pack SCREEN follows the view: the pack hand (Arcana / Spectral) and the fills from server. Pack-screen work only: the jokers / consumables rows
-- are NOT applied here. This runs from vanilla's own tail and close events (native timers the reply does not order), and a row apply on
-- such a timer met the view from BEFORE the press and removed the card the press had just moved (rows.lua's stray rule).
--   CLASS: a second writer of a server-owned row on a schedule the reply does not order. The rows follow a view where it is TAKEN IN
--   (follow_view below, the reply's own call or an event the reply queued), never from a native timer.
--   CLASS: a deferred step reads the newer S.VIEW instead of the view its sequence is animating. `view` is the one the sequence captured
--   when it started; a newer S.VIEW renders itself, so the step then does nothing.
local function sync_view(closing, view)
	if view == nil or S.VIEW ~= view then return end
	pcall(function()
		local rn = renderer()
		-- a closing pack's hand goes back to the deck by native's end_consumeable (vanilla's order): the view's empty hand is not a drop
		if not closing and rn and rn.sync_hand and W.SCREEN and W.SCREEN.animation_steps and W.SCREEN.animation_steps.deals_hand then rn.sync_hand(view.hand) end
		F.apply_server_writes(view)
	end)
end

-- the rows and every fill from server follow an TAKEN IN view through the one entry (lib/sync.lua F.apply_view: an equal revision renders again; the
-- fills from server wait for the event player's drain while a stream plays). Called only for a reply that is in.
local function follow_view(view)
	if view ~= nil and S.VIEW == view then pcall(F.apply_view, view) end -- (a newer view renders itself)
end

local function refuse(e, what, r)
	M.stats.refused = M.stats.refused + 1
	F.logln("pack " .. what .. " REFUSED: " .. tostring(F.fail_log and F.fail_log(r) or (r and r.message) or "no reply"))
	-- a refusal the game itself shows at the press (lib/refusals.lua, called from the reply hook point) is shown by that call and nothing else
	if not (type(r) == "table" and r.presented) then F.popup("CAN'T " .. string.upper(what) .. ": " .. string.upper(F.fail_text(r)), G.C.RED) end
	if e then e.disable_button = nil end
end

W.renderer, W.ev, W.owned, W.in_pack_phase, W.state, W.live_item = renderer, ev, owned, in_pack_phase, state, live_item
W.take_update, W.phase_state, W.real_now, W.check_markers, W.sync_view, W.follow_view, W.refuse = take_update, phase_state, real_now, check_markers, sync_view, follow_view, refuse
end
