-- The visible part of watching a finished game: the REPLAYS entry button, the list, the seat choice, the play bar and the hotkey panels.
--
-- Technical notes:
-- Layout is lib/ui/watch_nodes.lua and the decisions are lib/ui/watch_logic.lua (both pure, specced); this file is the wiring: the G.FUNCS
-- the nodes name, the requests (watchList / watchOpen on the signed-in line), the per-frame tick (F.on_check_messages), the key handler
-- the Enter guard calls (lib/ui_comp_core.lua handle_watch) and the boxes on the room. What it shows comes from the server's replies and
-- from F.watch_link / F.watch_play; the run's own native tables are only a place to draw (the HUD blind box it may hide).
--
-- Flow: REPLAYS (pre-lobby bar) -> list (watchList) -> WATCH on a row -> whose side -> watchOpen -> F.watch_link.open(ticket of that
-- seat). While S.WATCH the tick keeps the bar and the open panels on the room; the link's on_close takes them down. Leaving is ONE call,
-- F.watch_link.close("viewer"): that close is the exit that returns to the menu and puts the player's own login back; nothing here
-- leaves a run or the menu by itself.
-- The two tickets of the last open stay in F.watch_ui.last(); the second window (lib/watch_launch.lua) takes the other seat's.
--
-- SIDE BY SIDE is the same second game with its picture shown in this window (lib/watch_pane.lua): this bar is the only one, and the
-- show/hide presses go to both sides.
--
-- THE SECOND WINDOW. "2 WINDOWS" on the side choice and "WINDOW 2" on the bar start another Balatro (its own process, its own save folder,
-- the same mods) that attaches to the same server room as the other seat: one clock, so play / pause / speed / jump from either window
-- reach both. The launching window keeps the process handle: a second press while it runs opens nothing, closing the replay here ends
-- it, and a launch that fails says why and leaves this window playing. The LAUNCHED window (F.viewer_boot.on) opens its ticket at the
-- main menu, never logs in, shows a plate with no buttons until the run is up and again when it ends, then closes itself; it also
-- closes when the launching window is gone. The ticket is only ever handed to the child's environment.

return function(S, F, ctx)
	local M = {}
	local L = ctx.load_lib("lib/ui/watch_logic.lua")
	local N = ctx.load_lib("lib/ui/watch_nodes.lua")
	local WL = ctx.load_lib("lib/watch_launch.lua")
	local WP = ctx.load_lib("lib/watch_pane.lua")
	local Menus = nil -- loaded on first use (lib/ui/menus.lua)

	local PREFS = L.new_prefs() -- the open panels: remembered for the whole session (not reset on leave)
	local STATUS = { status = "" } -- the live status line of the overlays
	local FIELD = { value = "" } -- the paste field
	local LIST = nil -- { rows, page, pages, loading, empty }
	local PICK = nil -- the row whose side is being chosen
	local OPENED = nil -- the last watchOpen: { id, tickets = { HOST, GUEST }, title, chapters, seat, row }
	local REQ = 0 -- a reply that arrives after a newer request, a close or a leave is ignored
	local BS = { play_label = "PAUSE", blind_line = "", time_line = "", status_line = "" } -- the bar's live text
	local BAR, PANELS, PANELS_SIG, BAR_STATUS = nil, {}, nil, false -- PANELS = the column boxes on the room
	local OPP_HIDDEN = false
	local OPENING = false -- the replay was asked for and its run is not on screen yet (the side choice stays up, saying so)
	local SEEN = { view = nil, stats = nil } -- the view and stats of the last frame outside a reply's presentation
	local PANELS_LAST = nil -- what the open panels were built from: { view, stats, open } (an unchanged frame builds nothing)
	local BACK_TO_LIST = nil -- after an end screen's "back to the list": { deadline = link clock seconds, clear = the menu was seen free }
	local WAS_WATCHING = false
	local SECOND = nil -- the second window this one started: { rec (process handle), seat }
	local PENDING_SECOND = false -- "2 WINDOWS" was pressed: start the other window once this one's replay is attached
	local NOTE = nil -- { text, till } a line the bar's status row shows for a few seconds (a failed second window)
	local VST = { opened = false, ended = false } -- the launched window's boot state
	local PLATE = { status = "" } -- the launched window's plate text
	local PLATE_BOX = nil

	local function menus()
		if not Menus then Menus = ctx.load_lib("lib/ui/menus.lua") end
		return Menus
	end
	local function kit()
		return { UIT = G.UIT, C = G.C, button = UIBox_button, input = create_text_input, generic = create_UIBox_generic_options, menus = menus() }
	end
	local function ui() return S.UI_MOD end
	local function say(text) STATUS.status = text or "" end
	local function note(s) F.logln(s) end

	-- ---- the entry --------------------------------------------------------------------------------------------------------------
	-- Why REPLAYS cannot be used now, in plain words; nil = usable. The signed-in line and nothing of the player's in use.
	function M.entry_reason()
		if S.WATCH then return "A replay is open" end
		if not (S.CONN ~= nil and S.AUTHED) then return "Sign in first (ACCOUNT)" end
		if F.line_in_use() then return "Finish or leave your game first" end
		return nil
	end

	-- ---- overlays ---------------------------------------------------------------------------------------------------------------
	local function show(definition, back)
		G.FUNCS.overlay_menu({ definition = definition })
		local u = ui()
		if u then u.overlay = { kind = "watch", back = back, ref = G.OVERLAY_MENU } end -- ours: Enter / Esc belong to it (ui_comp_core handle_enter)
	end
	local function mine() local u = ui(); return u ~= nil and u.overlay_is ~= nil and u.overlay_is("watch") end
	local function close_overlay()
		if G.OVERLAY_MENU then G.FUNCS.exit_overlay_menu() end
		local u = ui()
		if u then u.overlay = nil end
	end

	local function list_overlay()
		local k = kit()
		local rows, page, pages = {}, 1, 1
		local empty = nil
		if LIST then
			rows, page, pages = L.page(LIST.rows, LIST.page, N.PER_PAGE)
			if LIST.loading then empty = "Loading..."
			elseif #LIST.rows == 0 then empty = "No replays yet" end
		end
		local contents = N.list(k, { text = STATUS, link = FIELD, rows = rows, page = page, pages = pages, empty = empty,
			callbacks = { link = function() M.go_link() end } })
		return k.generic({ contents = contents, back_func = "slatro_watch_list_back", minw = 8.4, padding = 0.1 })
	end
	local function seat_overlay()
		local k = kit()
		return k.generic({ contents = N.seat(k, { row = PICK, text = STATUS, second = M.second_available() }), back_func = "slatro_watch_seat_back" })
	end
	function M.redraw_list()
		if mine() and not PICK then show(list_overlay(), "slatro_watch_list_back") end
	end

	-- A reply line as a table, or nil + the plain words for what went wrong.
	local function reply_of(typ, line, why)
		local d = line and F.decode(line) or nil
		if type(d) == "table" and d.type == typ then return d end
		local r = line and F.parse_reply(typ, line) or nil
		return nil, L.refusal_text(r, why)
	end

	function M.open_list()
		local reason = M.entry_reason()
		if reason then
			local u = ui()
			if u and u.state then u.state.lobby = reason end
			return false, reason
		end
		REQ = REQ + 1
		local mine_req = REQ
		PICK = nil
		LIST = { rows = {}, page = 1, loading = true }
		say("")
		show(list_overlay(), "slatro_watch_list_back")
		F.request("watchList", "", function(line, why)
			if mine_req ~= REQ or not LIST then return end
			local d, text = reply_of("watchList", line, why)
			LIST.loading = false
			if d then
				LIST.rows = L.rows(d.games, os.time() * 1000)
				say("")
			else
				LIST.rows = {}
				say(text)
			end
			M.redraw_list()
		end)
		return true
	end

	function M.choose(row)
		PICK = row
		say("")
		show(seat_overlay(), "slatro_watch_seat_back")
	end

	-- A pasted link or id. A game that is in the list names its sides from the row; any other is asked for first (watchOpen) and the side
	-- choice then shows the real names from the reply's title, with the tickets already in hand.
	M.TICKET_SECONDS = 120
	function M.go_link()
		local id = L.parse_link(FIELD.value)
		if not id then say("That is not a replay link or id."); M.redraw_list(); return false end
		local row = nil
		if LIST then for _, r in ipairs(LIST.rows) do if r.id == id then row = r end end end
		if row then M.choose(row); return true end
		local reason = M.entry_reason()
		if reason then say(reason); return false end
		REQ = REQ + 1
		local mine_req = REQ
		say("Looking for the replay...")
		F.request("watchOpen", ',"id":"' .. id .. '"', function(line, why)
			if mine_req ~= REQ or PICK or not mine() then return end
			local d, text = reply_of("watchOpened", line, why)
			if not (d and type(d.tickets) == "table") then say(text or "The replay could not be opened."); return end
			local r = L.row_from_title(id, d.title, os.time() * 1000)
			if not r then say("The replay could not be opened."); return end
			r.opened, r.opened_at = d, F.link_clock()
			M.choose(r)
		end)
		return true
	end

	-- The tickets of a watchOpened in hand: attach with the chosen seat's. The side choice stays up, saying so, until the run is on screen.
	local function attach(row, d, seat)
		if not (d and type(d.tickets) == "table" and type(d.tickets[seat]) == "string") then
			say("The replay could not be opened.")
			if mine() and PICK == row then show(seat_overlay(), "slatro_watch_seat_back") end
			return false
		end
		OPENED = { id = row.id, tickets = d.tickets, title = d.title, chapters = d.chapters, seat = seat, row = row }
		local ok, err = F.watch_link.open(d.tickets[seat])
		if not ok then
			OPENED = nil
			PENDING_SECOND = false
			say("The replay could not be opened (" .. tostring(err) .. ").")
			if mine() and PICK == row then show(seat_overlay(), "slatro_watch_seat_back") end
			return false
		end
		OPENING = true
		note("[WATCH-UI] opened replay " .. row.id .. " as " .. seat)
		if PENDING_SECOND then
			local side = PENDING_SECOND == "side"
			PENDING_SECOND = false
			local started, text = M.launch_second(d.tickets, seat, side) -- the same watchOpened: both seats' tickets of ONE room
			if not started then M.notice(text) end
		end
		return true
	end

	-- The seat chosen: ask for the replay (unless a pasted link already did), then attach with that seat's ticket. A reply that comes after
	-- BACK, a newer request or a close is dropped.
	function M.open_seat(seat, two)
		if not PICK or OPENING then return false end
		PENDING_SECOND = M.second_available() and two or false
		local reason = M.entry_reason()
		if reason then PENDING_SECOND = false; say(reason); show(seat_overlay(), "slatro_watch_seat_back"); return false end
		REQ = REQ + 1
		local mine_req, row = REQ, PICK
		say("Opening the replay...")
		show(seat_overlay(), "slatro_watch_seat_back")
		-- tickets of a pasted link in hand: an empty room ends after 3 minutes, so ones older than 2 are asked for again
		if row.opened and F.link_clock() - (row.opened_at or 0) <= M.TICKET_SECONDS then attach(row, row.opened, seat); return true end
		row.opened = nil
		F.request("watchOpen", ',"id":"' .. row.id .. '"', function(line, why)
			if mine_req ~= REQ or PICK ~= row or not mine() then return end
			local d, text = reply_of("watchOpened", line, why)
			if not (d and type(d.tickets) == "table" and type(d.tickets[seat]) == "string") then
				PENDING_SECOND = false
				say(text or "The replay could not be opened.")
				show(seat_overlay(), "slatro_watch_seat_back")
				return
			end
			attach(row, d, seat)
		end)
		return true
	end

	-- ---- the second window (the launching side) ----------------------------------------------------------------------------------------
	local function os_name()
		local lv = rawget(_G, "love")
		return lv and lv.system and lv.system.getOS and lv.system.getOS() or "?"
	end
	M.system = function() return WL.system(os_name()) end -- the spec swaps this for a fake
	local function in_viewer() return F.viewer_boot.on == true end -- set by the bootstrap (lib/watch_launch.lua boot); { on = false } for an ordinary start
	-- The button is shown only where a launch is known to work, and never inside the launched window itself.
	function M.second_available() return WL.os_supported(os_name()) and not in_viewer() end

	function M.notice(text)
		if not text or text == "" then return end
		NOTE = { text = text, till = F.link_clock() + 8 }
		note("[WATCH-UI] second window: " .. text)
		F.feed_notice(text)
	end

	-- The real files of the launching window: nativefs (the mod loader's), with the player's own files only ever read.
	local function real_fs(sys)
		local nfs = ctx.mod_env and ctx.mod_env.nfs and ctx.mod_env.nfs() or nil
		if not nfs then return nil end
		local lv = rawget(_G, "love")
		return {
			mkdir = function(p)
				local info = nfs.getInfo(p)
				if info and info.type == "directory" then return true end
				local ok, err = nfs.createDirectory(p)
				if ok == false or ok == nil then return false, err end
				return true
			end,
			read = function(p)
				local info = nfs.getInfo(p)
				if not (info and info.type == "file") then return nil end
				local b = nfs.read(p)
				return type(b) == "string" and b or nil
			end,
			write = function(p, text) return nfs.write(p, text) == true end,
			is_dir = sys.is_dir or function(p) local info = nfs.getInfo(p); return info ~= nil and info.type == "directory" end,
			run = function(argv) return sys.run(argv) end,
			inflate = function(bytes)
				local ok, out = pcall(function() return lv.data.decompress("string", "deflate", bytes) end)
				return ok and type(out) == "string" and out or nil
			end,
			list = function(p) return nfs.getDirectoryItems(p) or {} end,
		}
	end

	-- What the plan needs from this process (reads only). with_parent = no job object could be used: the viewer is told its launcher's pid
	-- and creation time instead.
	local function plan_input(sys, fs, ticket, seat, with_parent)
		local lv = rawget(_G, "love")
		local save = lv.filesystem.getSaveDirectory()
		local mods = ctx.mod_env.mods and ctx.mod_env.mods() or {}
		local o = { os = os_name(), exe = sys.exe_path(), save_dir = save, conf = F.cfg(), ticket = ticket, seat = seat, mod_id = WL.MOD_ID,
			needed = WL.needed_mods(mods, WL.MOD_ID, fs.is_dir), viewer_entries = {} }
		if with_parent then o.parent_pid, o.parent_start = sys.getpid(), sys.self_start() end
		o.inject = sys.inject_path and sys.inject_path() or nil
		local lay = WL.layout(save, o.os)
		if lay then for _, n in ipairs(fs.list(lay.mods)) do o.viewer_entries[#o.viewer_entries + 1] = n end end
		pcall(function()
			local x, y = lv.window.getPosition()
			local w, h, flags = lv.window.getMode()
			local dw, dh = lv.window.getDesktopDimensions(flags and flags.display or 1)
			o.window, o.desktop = { x = x, y = y, w = w, h = h }, { w = dw, h = dh }
		end)
		return o
	end

	-- Opens the other seat's window. tickets = { HOST, GUEST } of ONE watchOpened, first_seat = the one this window watches.
	-- Returns true | false + plain words (never raises: a failure leaves this window playing).
	function M.launch_second(tickets, first_seat, side)
		local sys, why = nil, nil
		if SECOND then
			local s2 = M.system()
			if s2 and s2.alive(SECOND.rec) then return false, WL.failure_text("open") end -- a second press opens nothing
			SECOND = nil
		end
		if not WL.os_supported(os_name()) then return false, WL.failure_text("os") end
		local ticket, seat = WL.ticket_for_second(tickets, first_seat)
		if not ticket then return false, WL.failure_text("ticket") end
		sys, why = M.system()
		if not sys then return false, WL.failure_text("ffi", why) end
		local fs = real_fs(sys)
		if not fs then return false, WL.failure_text("prepare", "no file access") end
		local job, jwhy = sys.job_new() -- held by this window: the second window ends when this one does, however it ends
		if not job then note("[WATCH-UI] no job object (" .. tostring(jwhy) .. "): the second window will watch this one instead") end
		local block = nil -- side by side: the memory the two games share
		local function fail(key, detail)
			if block then block.close() end
			if job then sys.job_close(job) end
			return false, WL.failure_text(key, detail)
		end
		if side then
			local bwhy
			block, bwhy = WP.block(nil, true)
			if not block then return fail("spawn", bwhy) end
			WP.offer(block)
		end
		local okp, input = pcall(plan_input, sys, fs, ticket, seat, job == nil)
		if not okp then return fail("prepare", tostring(input)) end
		input.pane = block and block.name or nil
		local plan, reason, rdetail = WL.plan(input)
		if not plan then return fail(reason, rdetail) end
		note("[WATCH-UI] " .. WL.describe(plan)) -- the ticket is redacted in the description
		local okprep, prepared, rkey, detail = pcall(WL.prepare, plan, fs)
		if not okprep then return fail("prepare", tostring(prepared)) end
		if prepared ~= true then return fail(rkey, detail) end
		local rec, swhy = sys.spawn(plan.cmdline, plan.cwd, plan.env, plan.unset_prefixes, job, plan)
		if not rec and swhy == "job" then -- this process may not put a child into a job (an older Windows, a locked-down one): the viewer watches us
			sys.job_close(job); job = nil
			note("[WATCH-UI] the second window could not join a job object: it will watch this window instead")
			local okq, input2 = pcall(plan_input, sys, fs, ticket, seat, true)
			if okq then input2.pane = block and block.name or nil end
			local plan2 = okq and WL.plan(input2) or nil
			if not plan2 then return fail("spawn", "job") end
			rec, swhy = sys.spawn(plan2.cmdline, plan2.cwd, plan2.env, plan2.unset_prefixes, nil, plan2)
		end
		if not rec then return fail("spawn", swhy) end
		SECOND = { rec = rec, seat = seat, job = job, block = block }
		note("[WATCH-UI] second window started as " .. seat .. " (pid " .. tostring(rec.pid) .. (job and ", in a job object" or ", watching its launcher") .. ")")
		return true
	end

	-- The bar's / the side choice's WINDOW 2: while a replay is open, the other seat of the same room.
	function M.press_second()
		if in_viewer() then return false end
		if not S.WATCH then M.notice(WL.failure_text("nowatch")); return false end
		local tk = OPENED and OPENED.tickets or nil
		local ok, text = M.launch_second(tk, OPENED and OPENED.seat or (S.WATCH and S.WATCH.seat))
		if not ok then M.notice(text) end
		return ok
	end

	-- Both sides in this window: the second game starts hidden, and the window is split once its run can be seen.
	function M.press_side()
		if in_viewer() then return false end
		if not S.WATCH then M.open_seat("HOST", "side"); return true end
		local ok, text = M.launch_second(OPENED and OPENED.tickets or nil, OPENED and OPENED.seat or S.WATCH.seat, true)
		M.notice(ok and "Opening the other side..." or text)
		return ok
	end

	local function second_alive()
		if not SECOND then return false end
		local sys = M.system()
		return sys ~= nil and sys.alive(SECOND.rec)
	end
	local function end_second(why)
		if not SECOND then return end
		if SECOND.block then WP.stop() end
		local sys = M.system()
		if sys then
			sys.kill(SECOND.rec)
			if SECOND.job then sys.job_close(SECOND.job) end
		end
		if SECOND.block then SECOND.block.close() end
		note("[WATCH-UI] second window closed (" .. tostring(why) .. ")")
		SECOND = nil
	end

	-- ---- what the bar shows ---------------------------------------------------------------------------------------------------
	local function info() return F.watch_link.info() end
	local function chapters_now()
		local i = info()
		if i and type(i.chapters) == "table" and #i.chapters > 0 then return i.chapters end
		return OPENED and type(OPENED.chapters) == "table" and OPENED.chapters or {}
	end
	local function minutes_now()
		local i = info()
		local t = i and type(i.title) == "table" and i.title or (OPENED and type(OPENED.title) == "table" and OPENED.title) or nil
		return t and t.minutes or nil
	end
	-- the bar's strings from the link's state (pure given its inputs: the spec feeds them)
	function M.bar_text(st, chapters, minutes, problem)
		local idx = L.chapter_index(chapters, st.position)
		local line, bad = L.status_line(st.holding, problem, st.stalled)
		return { play_label = st.playing and "PAUSE" or "PLAY", blind_line = idx and L.chapter_label(chapters[idx]) or "",
			time_line = L.time_line(st.position, minutes), status_line = line or "", bad = bad }
	end

	-- ---- the controls -----------------------------------------------------------------------------------------------------------
	local function position() return F.watch_link.state().position or 0 end
	function M.act(what)
		if not S.WATCH then return false end
		if L.apply_panel_action(PREFS, what) then
			if SECOND and SECOND.block and WP.is_on() then WP.send_act(SECOND.block, what) end -- both sides show the same things
			return true
		end
		local W = F.watch_link
		if what == "toggle_play" then
			if W.state().playing then return W.pause() else return W.play() end
		elseif what == "back" then return W.seek(L.seek_target(position(), -1))
		elseif what == "forward" then return W.seek(L.seek_target(position(), 1))
		elseif what == "prev_blind" or what == "next_blind" then
			local t = L.jump_target(chapters_now(), position(), what == "next_blind" and 1 or -1)
			if t then return W.seek(t) end
			return false
		end
		return false -- "swallow" and anything else: nothing to do
	end

	-- The key handler the Enter guard calls first (lib/ui_comp_core.lua). true = the key was ours.
	function M.on_key(key)
		if not S.WATCH then return false end
		local lv = rawget(_G, "love")
		local shift = lv and lv.keyboard and (lv.keyboard.isDown("lshift") or lv.keyboard.isDown("rshift")) or false
		local typing = G.CONTROLLER ~= nil and G.CONTROLLER.text_input_hook ~= nil
		local what, consumed = L.route_key(key, { typing = typing, overlay = G.OVERLAY_MENU ~= nil, shift = shift })
		if not consumed then return false end
		M.act(what)
		return true
	end

	-- ---- boxes on the room ------------------------------------------------------------------------------------------------------
	local function alive(box)
		if type(box) ~= "table" or box.REMOVED then return false end
		local major = type(box.config) == "table" and box.config.major or nil
		return major == nil or major == (G and G.ROOM_ATTACH)
	end
	local function drop(box) if type(box) == "table" and not box.REMOVED and box.remove then pcall(box.remove, box) end end
	local function drop_bar() drop(BAR); BAR, BAR_STATUS = nil, false end
	local function drop_panels() for _, b in ipairs(PANELS) do drop(b) end; PANELS, PANELS_SIG, PANELS_LAST = {}, nil, nil end

	M.HOLD_SAY_S = 2
	-- a press on the timeline: { t = the time under the cursor, sent = let go, the jump is on its way }. The bar shows this time meanwhile.
	local SCRUB = nil
	local function scrub(e)
		local len = F.watch_link.state().length
		local fill = e.children and e.children[1]
		if not (len and fill) then return end
		e.states.drag.can, fill.states.drag.can = true, true
		local c = G.CONTROLLER
		if c and c.dragging and (c.dragging.target == e or c.dragging.target == fill) then
			SCRUB = { t = L.scrub_time(G.CURSOR.T.x - G.ROOM.T.x - e.parent.T.x, e.T.w, len) }
		elseif SCRUB and not SCRUB.sent then
			SCRUB.sent = true
			if not F.watch_link.seek(SCRUB.t) then SCRUB = nil end
		end
		fill.T.w = L.played_width(SCRUB and SCRUB.t or F.watch_link.state().position, e.T.w, len)
		fill.config.w = fill.T.w
	end
	local HOLD_AT = nil -- when the room last began to wait for a window that is behind
	M.BAR_AT = { align = "tri", offset = { x = -0.1, y = -0.62 } }
	M.PANEL_LEFT = 5.4 -- the panels never go further left than the run's side column

	local function ensure_bar()
		if VST.pane then drop_bar(); return end -- the first window's bar works both sides
		local pane = WP.is_on()
		local with_status = BS.status_line ~= nil and BS.status_line ~= "" -- the small line has a row only while there is something to say
		local shape = tostring(with_status) .. tostring(PREFS.menu) .. tostring(PREFS.bar_hidden) .. tostring(pane)
		if alive(BAR) and (shape == BAR_STATUS or (SCRUB and not SCRUB.sent)) then return end -- (a bar being dragged on is never swapped out)
		drop(BAR)
		BAR_STATUS = shape
		BAR = UIBox({ definition = N.bar(kit(), BS, with_status, M.second_available() and (pane and "pane" or "offer"), { menu = PREFS.menu, hidden = PREFS.bar_hidden }), config = { align = M.BAR_AT.align, offset = M.BAR_AT.offset, major = G.ROOM_ATTACH, bond = "Weak" } })
		-- drawn in game.lua's last box loop, after the cards (the same flag that puts attention text on top): a raised consumable or the joker
		-- tray then never covers the time text or the status line
		BAR.attention_text = true
	end

	-- The panels' texts (title + lines) for the open set, from the server's view and the link's stats so far.
	function M.panel_set(prefs, view, stats)
		local out, sig = {}, {}
		for _, kind in ipairs(L.visible_panels(prefs)) do
			local title, lines = L.panel_lines(kind, view, stats)
			out[#out + 1] = { title = title, lines = lines }
			sig[#sig + 1] = title .. "\n" .. table.concat(lines, "\n")
		end
		return out, table.concat(sig, "\n--\n")
	end
	local function ensure_panels()
		local stats = F.watch_link.state().stats
		local open = table.concat(L.visible_panels(PREFS), ",")
		if open == "" then drop_panels(); return end
		-- While a reply is still being shown (my own hand's count-up, an event stream: F.stream_showing, F.action_held) the panels keep the
		-- view and stats they last had outside it, so the deck, the hand levels and the stats never run ahead of the hand on screen. The
		-- open set still follows the keys (a panel opened in the hold shows that last content).
		local view = S.VIEW
		if F.action_held() or F.stream_showing() then
			view, stats = SEEN.view, SEEN.stats
			if view == nil then view, stats = S.VIEW, F.watch_link.state().stats end
		else
			SEEN.view, SEEN.stats = view, stats
		end
		local live = #PANELS > 0
		for _, b in ipairs(PANELS) do if not alive(b) then live = false end end
		-- the same view table, stats table and open set as last frame: nothing to rebuild (and no text to make)
		if live and PANELS_LAST and PANELS_LAST.view == view and PANELS_LAST.stats == stats and PANELS_LAST.open == open then return end
		local set, sig = M.panel_set(PREFS, view, stats)
		if #set == 0 then drop_panels(); return end
		if live and sig == PANELS_SIG then PANELS_LAST = { view = view, stats = stats, open = open }; return end
		drop_panels()
		PANELS_SIG = sig
		PANELS_LAST = { view = view, stats = stats, open = open }
		local band = M.panel_band()
		local lists = {}
		for i, p in ipairs(set) do lists[i] = p.lines end
		local fitted = L.fit_set(lists, band.bottom - band.top)
		local sizes = {}
		for i, p in ipairs(set) do
			p.lines = fitted[i]
			sizes[i] = { h = L.panel_height(L.panel_rows(p.lines)) }
		end
		local spots = L.place_panels(sizes, band)
		-- the columns, rightmost first as placed; ONE box holds them side by side (left to right), so their real widths can never overlap
		local columns, last = {}, 0
		for i, spot in ipairs(spots) do
			if spot then
				columns[spot.col] = columns[spot.col] or {}
				table.insert(columns[spot.col], set[i])
				if spot.col > last then last = spot.col end
			end
		end
		local left_to_right = {}
		for c = last, 1, -1 do left_to_right[#left_to_right + 1] = columns[c] end
		if #left_to_right == 0 then return end
		PANELS[1] = UIBox({ definition = N.panels(kit(), left_to_right, L.PANEL_W),
			config = { align = "tri", offset = { x = band.right - (G.ROOM_ATTACH.T and G.ROOM_ATTACH.T.w or 20), y = band.top }, major = G.ROOM_ATTACH, bond = "Weak" } })
		PANELS[1].attention_text = true -- drawn after the cards and the shop, like the bar: the shop's frame reaches a little into this column
	end

	-- The free band for the panels, in room units from the room's corner: right of the run's side column, under the consumables tray
	-- and above the deck pile (a layout read of where those two stand, never a decision).
	function M.panel_band()
		local R = G.ROOM_ATTACH.T or { x = 0, y = 0, w = 20, h = 10.9 }
		local tray = G.consumeables and G.consumeables.T
		local deck = G.deck and G.deck.T
		local top = (tray and (tray.y - R.y + tray.h) or 2.6) + L.PANEL_GAP
		local bottom = (deck and (deck.y - R.y) or (R.h - 3.0)) - L.PANEL_GAP
		return { right = R.w - 0.15, top = top, bottom = bottom, left = M.PANEL_LEFT }
	end

	-- The opponent's score box (the PvP blind panel): hidden or shown by 5 and H. Only the draw flag of that box is touched. A hidden box
	-- stays hidden through the blind's defeat (the panel is "over" but still on screen, showing the final score) and is given back only
	-- when 5 / H turn it off, when the blind is fully over, or when the watch ends.
	local function opp_over()
		local v, u = S.VIEW, ui()
		return F.match_hud_panel_over(S.ONLINE and v and u and u.pvp_panel_shown(v) or false)
	end
	local function apply_opponent()
		local hb = G.HUD_blind
		if not (hb and hb.states) then return end
		local hide = PREFS.hide_opponent or PREFS.hide_all
		if hide and (hb.slatro_pvp_panel or (OPP_HIDDEN and opp_over())) then hb.states.visible = false; OPP_HIDDEN = true
		elseif OPP_HIDDEN then hb.states.visible = true; OPP_HIDDEN = false end
	end

	local function take_down()
		drop_bar(); drop_panels(); SEEN.view, SEEN.stats = nil, nil
		if OPP_HIDDEN and G and G.HUD_blind and G.HUD_blind.states then G.HUD_blind.states.visible = true end
		OPP_HIDDEN = false
	end

	-- ---- the per-frame tick (after every check_messages) ---------------------------------------------------------------------
	-- side by side: whose sounds are heard, both -> left -> right; kept for the next replay
	M.SOUND_LABEL = { both = "SOUND: BOTH", left = "SOUND: LEFT", right = "SOUND: RIGHT" }
	M.SOUND_NEXT = { both = "left", left = "right", right = "both" }
	function M.sound_choice() return PREFS.sound or "both" end
	function M.press_sound()
		PREFS.sound = M.SOUND_NEXT[M.sound_choice()]
		WP.set_sound(PREFS.sound)
	end
	local function tick_watching()
		WAS_WATCHING = true
		-- (the room's pause for the viewer's Options is lib/watch.lua's alone: this file never reports one)
		if not (G.ROOM_ATTACH and G.STAGE == G.STAGES.RUN) then drop_bar(); drop_panels(); SEEN.view, SEEN.stats = nil, nil; return end
		if OPENING then -- the run is on screen: the side choice has said "Opening the replay..." long enough
			OPENING = false
			if mine() then PICK = nil; say(""); close_overlay() end
		end
		local pl = F.watch_play.problem()
		local st = F.watch_link.state()
		-- two windows wait for each other for a moment all the time: only a wait worth reading about gets words
		if st.holding == "BEHIND" then
			HOLD_AT = HOLD_AT or F.link_clock()
			if F.link_clock() - HOLD_AT < M.HOLD_SAY_S then st.holding = nil end
		else HOLD_AT = nil end
		if SCRUB and SCRUB.sent and not st.seeking then SCRUB = nil end -- the jump landed
		if SCRUB then st = setmetatable({ position = SCRUB.t }, { __index = st }) end
		local t = M.bar_text(st, chapters_now(), minutes_now(), pl)
		if NOTE then
			if F.link_clock() <= NOTE.till then t.status_line, t.bad = NOTE.text, true else NOTE = nil end
		end
		for k, v in pairs(t) do if k ~= "bad" then BS[k] = v end end
		BS.sound_label = M.SOUND_LABEL[M.sound_choice()]
		ensure_bar()
		ensure_panels()
		apply_opponent()
	end

	-- After an end screen's "back to the list": wait for the sign-in to come back, then open the list on the menu.
	-- A deadline on the link's clock (not a frame count); the wish is dropped when the player opens anything else first.
	local function tick_return()
		local b = BACK_TO_LIST
		if not b or S.WATCH then return end
		if F.link_clock() > b.deadline then BACK_TO_LIST = nil; return end
		if G.STAGE == G.STAGES.RUN then return end
		if G.OVERLAY_MENU then
			if b.clear then BACK_TO_LIST = nil end -- the menu was free and now something else is up: the player went elsewhere
			return
		end
		b.clear = true
		if M.entry_reason() then return end
		BACK_TO_LIST = nil
		M.open_list()
	end

	function M.on_frame()
		if OPENING and not S.WATCH then OPENING = false end
		if S.WATCH then tick_watching()
		elseif WAS_WATCHING or BAR or #PANELS > 0 then WAS_WATCHING = false; take_down() end
		tick_return()
	end

	-- ---- the launched window ---------------------------------------------------------------------------------------------------------------
	local function plate_up() return PLATE_BOX ~= nil and G.OVERLAY_MENU ~= nil and G.OVERLAY_MENU == PLATE_BOX end
	local function show_plate(text)
		PLATE.status = text or ""
		if plate_up() then return end
		local k = kit()
		G.FUNCS.overlay_menu({ definition = N.plate(k, { text = PLATE }) })
		PLATE_BOX = G.OVERLAY_MENU
	end
	local function drop_plate()
		if PLATE_BOX and G.OVERLAY_MENU == PLATE_BOX then G.FUNCS.exit_overlay_menu() end
		PLATE_BOX = nil
	end

	-- The watch ended in the launched window (the room closed, the attach was refused, EXIT): say why, then close.
	function M.viewer_closed(reason)
		if not in_viewer() or VST.ended then return end
		VST.ended, VST.ended_at = true, F.link_clock()
		local text = L.close_text(reason, F.watch_link.last_error())
		VST.text = text or "This replay window is closing."
		if reason == "viewer" then VST.ended_at = VST.ended_at - WL.LINGER_S end -- the player pressed EXIT: no need to read anything
	end

	local VQUIT = false
	local function viewer_tick(v)
		if v.pane then
			if VST.pane == nil then
				local ok, why = WP.attach(v.pane)
				VST.pane, VST.music = ok, G.SETTINGS.SOUND.music_volume
				note("[WATCH-UI] side by side: " .. (ok and "joined" or tostring(why)))
			end
			local cap, music = WP.second_tick(S.WATCH and G.STAGE == G.STAGES.RUN and F.watch_link.info() ~= nil, function(what) M.act(what) end)
			if cap then G.FPS_CAP = cap end
			if VST.pane then G.SETTINGS.SOUND.music_volume = music and VST.music or 0 end -- the music plays from one game only; this copy of the settings is the viewer's own
		end
		local sys = M.system()
		if VST.parent == nil then VST.parent = (sys and v.parent_pid and sys.parent_open(v.parent_pid, v.parent_start)) or false end
		local lv = rawget(_G, "love")
		local menu_ready = G ~= nil and G.STAGES ~= nil and G.STAGE == G.STAGES.MAIN_MENU and G.FUNCS ~= nil and G.FUNCS.start_run ~= nil
		local parent_alive = true
		if sys and VST.parent then parent_alive = sys.parent_alive(VST.parent) end
		local st = { now = F.link_clock(), parent_alive = parent_alive, menu_ready = menu_ready,
			opened = VST.opened, open_at = VST.open_at, attached = F.watch_link.info() ~= nil, ended = VST.ended, ended_at = VST.ended_at, bad = v.bad }
		local act = WL.viewer_next(st)
		if act == "quit" then
			if not VQUIT then VQUIT = true; note("[WATCH-UI] second window closing"); if lv and lv.event then lv.event.quit() end end
		elseif act == "plate" then
			if menu_ready then show_plate(VST.text) end
		elseif act == "end" then
			VST.ended, VST.ended_at, VST.text = true, st.now, WL.failure_text(v.bad)
			note("[WATCH-UI] second window cannot start: " .. tostring(v.bad))
		elseif act == "open" then
			VST.opened, VST.open_at = true, st.now
			show_plate("Opening the replay...")
			local ticket = WL.take_ticket(v) -- once: it is not kept anywhere after this call
			local ok, err = F.watch_link.open(ticket)
			ticket = nil
			if not ok then
				VST.ended, VST.ended_at, VST.text = true, st.now, "The replay could not be opened (" .. tostring(err) .. ")."
				note("[WATCH-UI] second window: open refused: " .. tostring(err))
			else
				note("[WATCH-UI] second window opening as " .. tostring(v.seat))
			end
		elseif act == "close" then
			F.watch_link.close("the server did not answer")
		else -- wait
			if S.WATCH and G.STAGE == G.STAGES.RUN then drop_plate()
			elseif VST.opened and not VST.ended and menu_ready and not plate_up() then show_plate("Opening the replay...") end -- no menu path while it opens
		end
	end

	-- The per-frame tick the bootstrap calls (F.watch_ui.tick): runs whether or not a line is open.
	function M.second_tick()
		local v = F.viewer_boot
		if v and v.on then return viewer_tick(v) end
		if SECOND and SECOND.block then
			local n = OPENED and OPENED.row and OPENED.row.names or { "Player 1", "Player 2" }
			local first_host = SECOND.seat == "GUEST"
			if S.WATCH and G.STAGE == G.STAGES.RUN and WP.start(SECOND.block, first_host and { n[1], n[2] } or { n[2], n[1] }) then
				NOTE = nil
				WP.set_sound(M.sound_choice())
				-- what is already shown here opens there too
				for _, a in ipairs(WP.ACTS) do
					local shown = L.is_shown(PREFS, a)
					if a == "opponent" then shown = PREFS.hide_opponent elseif a ~= "hide_all" then shown = PREFS.open[a:sub(7)] end
					if shown then WP.send_act(SECOND.block, a) end
				end
			end
			WP.tick()
		end
		if SECOND and not second_alive() then -- the player closed the second window: this one plays on, and WINDOW 2 works again
			note("[WATCH-UI] the second window was closed")
			if SECOND.block and not WP.is_on() then M.notice("The other side did not open.") end
			end_second("closed")
		end
	end

	-- ---- install ----------------------------------------------------------------------------------------------------------------
	function M.install()
		local f = G.FUNCS
		local W = F.watch_link
		local function bar_press(what) return function() M.act(what) end end
		f.slatro_replays_open = function()
			local reason = M.entry_reason()
			if reason then
				local u = ui()
				if u and u.state then u.state.lobby = reason end
				return
			end
			M.open_list()
		end
		f.slatro_replays_tint = function(e)
			if e and e.config then e.config.colour = M.entry_reason() == nil and G.C.BLUE or G.C.UI.BACKGROUND_INACTIVE end
		end
		f.slatro_watch_list_back = function() PICK = nil; REQ = REQ + 1; close_overlay() end
		f.slatro_watch_seat_back = function()
			REQ = REQ + 1 -- a reply to the open that was asked for no longer counts
			if OPENING then
				-- the watch is leaving the half-open run: the close drops the list (on_leave), so the list comes back through the same wait
				-- as the end screen's "back to the list"
				OPENING = false
				BACK_TO_LIST = { deadline = F.link_clock() + 30, clear = false }
				PICK = nil; say("")
				close_overlay()
				W.close("viewer")
				return
			end
			PICK = nil; say(""); show(list_overlay(), "slatro_watch_list_back")
		end
		f.slatro_watch_pick = function(e)
			local a = e and e.config and e.config.ref_table
			if not (a and LIST) then return end
			for _, r in ipairs(LIST.rows) do if r.id == a.id then M.choose(r); return end end
		end
		f.slatro_watch_link_go = function() M.go_link() end
		f.slatro_watch_two = function() M.open_seat("HOST", true) end -- both sides: this window HOST, the second GUEST
		f.slatro_watch_side = function() M.press_side() end -- both sides in this window
		f.slatro_watch_sound = function() M.press_sound() end
		f.slatro_watch_one = function() end_second("one side again") end
		f.slatro_watch_second = function() M.press_second() end
		f.slatro_watch_seat = function(e)
			local a = e and e.config and e.config.ref_table
			if a and (a.seat == "HOST" or a.seat == "GUEST") then M.open_seat(a.seat) end
		end
		f.slatro_watch_page_prev = function() if LIST then LIST.page = math.max(1, LIST.page - 1); M.redraw_list() end end
		f.slatro_watch_page_next = function() if LIST then local _, p = L.page(LIST.rows, LIST.page + 1, N.PER_PAGE); LIST.page = p; M.redraw_list() end end
		f.slatro_watch_refresh = function() M.open_list() end
		f.slatro_watch_play = bar_press("toggle_play")
		f.slatro_watch_prev = bar_press("prev_blind")
		f.slatro_watch_next = bar_press("next_blind")
		f.slatro_watch_speed = function(e)
			local a = e and e.config and e.config.ref_table
			if a then W.speed(a.value) end
		end
		f.slatro_watch_skip = function() W.skip_waits(not W.state().skip_waits) end
		f.slatro_watch_show = function(e)
			local a = e and e.config and e.config.ref_table
			if a then M.act(a.value) end
		end
		f.slatro_watch_scrub = scrub
		f.slatro_watch_exit = function() W.close("viewer") end -- the one exit (the link's close returns to the menu itself)
		f.slatro_watch_end_list = function()
			BACK_TO_LIST = { deadline = F.link_clock() + 30, clear = false } -- seconds to wait for the sign-in to come back
			W.close("viewer")
		end
		f.slatro_watch_tint = function(e)
			local r = e and e.config and e.config.ref_table
			if not r then return end
			local st = W.state() -- the room's own speed and wait setting: this file keeps no copy
			local on = (r.kind == "speed" and st.speed == r.value) or (r.kind == "skip" and st.skip_waits == true)
				or (r.kind == "show" and L.is_shown(PREFS, r.value))
			e.config.colour = on and G.C.GREEN or G.C.BLUE
		end

		F.on_check_messages(M.on_frame)
		W.on_close(function(reason)
			take_down(); OPENED, SCRUB = nil, nil; WAS_WATCHING = false
			PENDING_SECOND = false
			end_second("the replay ended") -- the second window belongs to this replay
			M.viewer_closed(reason)
			if OPENING then -- closed before its run came up: the side choice goes, the reason shows on the menu
				OPENING = false
				if mine() then PICK = nil; say(""); close_overlay() end
			end
			local text = L.close_text(reason, W.last_error())
			if text then
				local u = ui()
				if u and u.state then u.state.lobby = text end
				F.feed_notice(text)
			end
		end)
		local u = ui()
		if u then
			u.watch_key = M.on_key -- lib/ui_comp_core.lua handle_watch
			u.watching = function() return S.WATCH ~= nil and S.WATCH ~= false end -- the end screen's exit buttons
		end
	end

	F.watch_ui = {
		-- the last open's { id, tickets = { HOST, GUEST }, title, chapters, seat }: both seats' tickets, for a second-window launcher
		last = function() return OPENED end,
		tickets = function() return OPENED and OPENED.tickets or nil end,
		tick = function() return M.second_tick() end,
		second = function() return SECOND end, -- the launched window's handle record (the spec reads it)
	}

	ctx.on_leave(function()
		REQ = REQ + 1
		PENDING_SECOND = false
		LIST, PICK, OPENED = nil, nil, nil -- (OPENING and BACK_TO_LIST survive: the end screen asks for the list, then closes)
		STATUS.status, FIELD.value = "", ""
	end)

	return M
end
