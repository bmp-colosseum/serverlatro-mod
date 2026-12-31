-- The stream overlay's pieces outside the lobby bar: the settings switch's wording and link row, the opponent marker line, as plain data. Pure.
--
-- Technical notes:
-- Every value shown comes from the server: the opponent marker is the other seat's flag (lobbyState in the lobby, opponentOverlay in a
-- match), the link is the overlayLink push's path put on the server's web base. The player's own switch lives in the mod settings
-- (lib/ui/config_tab.lua, config key overlay_consent): it is only what this player ASKED for; it is sent to the server on taking a seat
-- and whenever it changes while seated, and the server's flag stays the truth. The path carries a secret token: nothing here logs it,
-- and lib/logcfg.lua redacts it from any log line that holds it.
-- Pure: no G, no globals. Loaded through ctx.load_lib by the lobby view, the settings row and the push router.

local M = {}

M.SWITCH_LABEL = "Show my game on a stream overlay"
M.COPY_LABEL = "COPY MY OVERLAY LINK"
M.NO_LINK_REASON = "Your link appears once you are in a lobby with it on."
-- The consent wording, exactly as the spec words it (stream-overlay.md "Consent").
M.WORDING = "Show my deck, jokers, money and score live on a stream overlay. Anyone watching, including your opponent, sees it with no delay."
M.WRAP = 30 -- characters per line of the wording at WORDING_SCALE inside the panel's width
M.WORDING_SCALE = 0.3
M.COPIED_S = 1.5
M.OPP_LINE = "Opponent is on stream"
M.OPP_TAG = "on stream" -- the short marker (roster popup badge, PvP HUD name)

-- The saved choice of the mod config: a boolean, off unless it is exactly true. Pure.
function M.saved_choice(cfg)
	return type(cfg) == "table" and cfg.overlay_consent == true
end

-- What to send on taking a seat: the saved choice when the server's flag for this seat differs from it (true / false), nil when they
-- already agree. `seat_on` is the lobbyState's flag for this seat. Pure.
function M.join_send(saved_on, seat_on)
	local want = saved_on == true
	if want == (seat_on == true) then return nil end
	return want
end

-- The intent body fragment: setOverlayConsent{on}. Pure.
function M.consent_fragment(on)
	return ',"on":' .. (on == true and "true" or "false")
end

-- The wording as lines of at most `width` characters (words never split). Pure.
function M.wrap(text, width)
	local lines, cur = {}, ""
	for word in tostring(text):gmatch("%S+") do
		if cur == "" then cur = word
		elseif #cur + 1 + #word <= width then cur = cur .. " " .. word
		else lines[#lines + 1] = cur; cur = word end
	end
	if cur ~= "" then lines[#lines + 1] = cur end
	return lines
end

-- A path the server sends as the seat link: "/overlay#<token>", the token letters and digits only. Anything else is no link. Pure.
function M.valid_path(path)
	return type(path) == "string" and #path <= 128 and path:match("^/overlay#%w+$") ~= nil
end

-- The full URL of a link: the web base the mod already logs in to (no trailing slash kept) plus the server's path. nil when either
-- is unusable. Pure.
function M.url(base, path)
	if type(base) ~= "string" or base == "" or not M.valid_path(path) then return nil end
	return (base:gsub("/+$", "")) .. path
end

-- The copy button's live label: "COPIED!" for COPIED_S seconds after a press, else COPY_LABEL. Pure.
function M.copy_label(now, copied_at)
	if copied_at ~= nil and now >= copied_at and now - copied_at < M.COPIED_S then return "COPIED!", true end
	return M.COPY_LABEL, false
end

-- The lobby's one marker line: shown only while the server says the other seat is on a stream, else nil. Pure.
function M.opp_line(view)
	view = type(view) == "table" and view or {}
	local opp_present = view.is_host and view.guest_present == true or (not view.is_host and (view.host_name or "") ~= "")
	return (opp_present and view.overlay_opp == true) and M.OPP_LINE or nil
end

-- The settings tab's link row: the copy button works only when a link exists, else it is greyed with a short reason. Pure.
function M.link_row(url)
	if url ~= nil then return { enabled = true } end
	return { enabled = false, reason = M.NO_LINK_REASON }
end

-- The PvP HUD's small marker line under the opponent's name while the server says they are on a stream ("" = nothing shown). The name
-- itself is never touched. Pure.
function M.hud_tag(opp_on)
	if opp_on == true then return M.OPP_TAG:upper() end
	return ""
end

return M
