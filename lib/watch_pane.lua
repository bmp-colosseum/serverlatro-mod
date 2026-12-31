-- Both sides of a replay in ONE window: the second game (its own process, lib/watch_launch.lua) draws into memory both share, and this
-- window shows that picture beside its own game. A plain chunk: nothing at chunk scope but locals and the return.
--
-- Technical notes:
-- Each game believes its window is one PANE: the size questions (love.graphics.getWidth / getHeight / getDimensions), the mouse and
-- "draw to the screen" (setCanvas with nothing) are answered for the pane while it is on, and love.resize lays the game out for it. Nothing
-- in the game or in another mod needs to know. Off = every wrap passes straight through.
-- THE SHARED BLOCK: H below is its head (32-bit numbers), then the clicks (a ring of 4 numbers each), then ONE picture. The second game
-- only writes a picture when the last one was taken (TAKEN == SEQ), so a picture is never read half written and neither side waits.
-- Windows: named memory backed by the page file. macOS: a file in the temp folder, removed when the pane closes.
-- The second game's own window is hidden (SDL_HideWindow); until its game is up the first window stays as it is.

local function build()
	local M = {}

	M.MAX_SIDE = 4096
	M.HEAD = 4096
	M.BYTES = M.HEAD + M.MAX_SIDE * M.MAX_SIDE * 4
	M.VAR = "SRVLATRO_VIEWER_PANE"
	M.MAX_FPS = 120
	M.RING, M.RING_AT = 64, 64 -- clicks kept, and where they start
	-- the head: want size, mouse, the ring's ends, the picture's number / size, the number last taken, the second game is showing its run
	local H = { W = 0, HT = 1, MX = 2, MY = 3, IN = 4, OUT = 5, SEQ = 6, FW = 7, FH = 8, TAKEN = 9, READY = 10, SOUND = 11 }
	M.H = H
	M.PRESS, M.RELEASE, M.WHEEL, M.ACT = 1, 2, 3, 4
	M.ACTS = { "panel_deck", "panel_levels", "panel_owned", "panel_stats", "opponent", "hide_all" } -- the show/hide presses both sides follow

	-- ---- pure -----------------------------------------------------------------------------------------------------------------------------
	-- Where the two panes go in a window. The game does not lay itself out narrower than a square, so a pane is never taller than it is wide.
	function M.layout(w, h)
		w, h = math.max(2, math.floor(w)), math.max(2, math.floor(h))
		local gap = math.max(2, math.floor(w / 480))
		local pw = math.min(M.MAX_SIDE, math.max(1, math.floor((w - gap) / 2)))
		local name_h = math.max(18, math.min(48, math.floor(h * 0.04)))
		local ph = math.min(M.MAX_SIDE, pw, math.max(1, h - name_h))
		local y = name_h + math.floor((h - name_h - ph) / 2)
		return { w = pw, h = ph, y = y, x1 = 0, x2 = pw + gap, name_h = name_h }
	end
	function M.side_at(lay, x) return x >= lay.x2 and 2 or 1 end

	function M.act_index(what)
		for i, a in ipairs(M.ACTS) do if a == what then return i end end
		return nil
	end

	-- The ring: room for one more? Both ends only ever grow.
	function M.put(b, kind, x, y, n)
		local i = b[H.IN]
		if i - b[H.OUT] >= M.RING then return false end
		local at = M.RING_AT + (i % M.RING) * 4
		b[at], b[at + 1], b[at + 2], b[at + 3] = kind, x, y, n or 0
		b[H.IN] = i + 1
		return true
	end
	function M.take(b)
		local o = b[H.OUT]
		if o >= b[H.IN] then return nil end
		local at = M.RING_AT + (o % M.RING) * 4
		local kind, x, y, n = b[at], b[at + 1], b[at + 2], b[at + 3]
		b[H.OUT] = o + 1
		return kind, x, y, n
	end

	-- ---- the shared block (ffi only inside functions) ----------------------------------------------------------------------------------
	local declared = false
	local function sys()
		local ffi = require("ffi")
		if not declared then
			local win = ffi.os == "Windows"
			for _, d in ipairs(win and {
				{ "void *", "CreateFileMappingA", "intptr_t file, void *attr, unsigned long prot, unsigned long hi, unsigned long lo, const char *name" },
				{ "void *", "OpenFileMappingA", "unsigned long access, int inherit, const char *name" },
				{ "void *", "MapViewOfFile", "void *h, unsigned long access, unsigned long hi, unsigned long lo, size_t n" },
				{ "int", "UnmapViewOfFile", "const void *p" },
				{ "int", "CloseHandle", "void *h" },
			} or {
				{ "int", "open", "const char *path, int flags" },
				{ "void *", "mmap", "void *at, size_t n, int prot, int flags, int fd, int64_t off" },
				{ "int", "munmap", "void *p, size_t n" },
				{ "int", "close", "int fd" },
				{ "void *", "objc_getClass", "const char *name" },
				{ "void *", "sel_registerName", "const char *name" },
				{ "void", "objc_msgSend", "void" },
			}) do pcall(ffi.cdef, string.format('%s srvp_%s(%s) __asm__("%s");', d[1], d[2], d[3], d[2])) end
			for _, d in ipairs({ "void *srvp_SDL_GL_GetCurrentWindow(void) __asm__(\"SDL_GL_GetCurrentWindow\");",
				"unsigned int srvp_SDL_GetWindowFlags(void *w) __asm__(\"SDL_GetWindowFlags\");",
				"void srvp_SDL_HideWindow(void *w) __asm__(\"SDL_HideWindow\");",
				"void srvp_SDL_RaiseWindow(void *w) __asm__(\"SDL_RaiseWindow\");",
				"void *srvp_SDL_GL_GetProcAddress(const char *n) __asm__(\"SDL_GL_GetProcAddress\");" }) do pcall(ffi.cdef, d) end
			declared = true
		end
		return ffi, ffi.C
	end

	local SERIAL = 0
	-- create = true: a new, empty block and its name; else the block of that name. { b = the numbers, px = the picture, name, close() } | nil, why
	function M.block(name, create)
		local ok, r, why = pcall(function()
			local ffi, C = sys()
			local p, close
			if ffi.os == "Windows" then
				local h
				if create then
					SERIAL = SERIAL + 1
					name = string.format("Local\\srvlatro-%d-%d-%d", os.time(), math.floor(os.clock() * 1e6), SERIAL)
					h = C.srvp_CreateFileMappingA(-1, nil, 4, 0, M.BYTES, name)
				else h = C.srvp_OpenFileMappingA(0xF001F, 0, name) end
				if h == nil then return nil, "no shared memory" end
				p = C.srvp_MapViewOfFile(h, 0xF001F, 0, 0, M.BYTES)
				if p == nil then C.srvp_CloseHandle(h); return nil, "shared memory did not open" end
				close = function() C.srvp_UnmapViewOfFile(p); C.srvp_CloseHandle(h) end
			else
				if create then
					name = os.tmpname()
					local f = io.open(name, "wb")
					if not f then return nil, "no temp file" end
					f:seek("set", M.BYTES - 1); f:write("\0"); f:close()
				end
				local fd = C.srvp_open(name, 2) -- O_RDWR
				if fd < 0 then return nil, "the temp file did not open" end
				p = C.srvp_mmap(nil, M.BYTES, 3, 1, fd, 0) -- read + write, shared
				C.srvp_close(fd)
				if ffi.cast("intptr_t", p) == -1 then return nil, "shared memory did not open" end
				close = function() C.srvp_munmap(p, M.BYTES); if create then os.remove(name) end end
			end
			return { b = ffi.cast("volatile int32_t *", p), px = ffi.cast("uint8_t *", p) + M.HEAD, name = name, close = close }
		end)
		if not ok then return nil, tostring(r) end
		return r, why
	end

	local function sdl()
		local ffi, C = sys()
		return ffi.os == "Windows" and ffi.load("SDL2") or C
	end
	local function hide_window()
		pcall(function()
			local L = sdl()
			local w = L.srvp_SDL_GL_GetCurrentWindow()
			if w ~= nil and L.srvp_SDL_GetWindowFlags(w) % 8 >= 4 then L.srvp_SDL_HideWindow(w) end -- 4 = shown
		end)
	end
	local function raise_window()
		pcall(function() local L = sdl(); L.srvp_SDL_RaiseWindow(L.srvp_SDL_GL_GetCurrentWindow()) end)
	end
	-- macOS slows down an app nobody can see; this one is seen through the other window. NSProcessInfo.beginActivity, held to the end.
	local function stay_awake()
		pcall(function()
			local ffi, C = sys()
			if ffi.os ~= "OSX" then return end
			local function sel(n) return C.srvp_sel_registerName(n) end
			local f = C.srvp_objc_msgSend
			local id = ffi.cast("void *(*)(void *, void *)", f)
			local str = ffi.cast("void *(*)(void *, void *, const char *)", f)(C.srvp_objc_getClass("NSString"), sel("stringWithUTF8String:"), "replay")
			local info = id(C.srvp_objc_getClass("NSProcessInfo"), sel("processInfo"))
			local act = ffi.cast("void *(*)(void *, void *, uint64_t, void *)", f)(info, sel("beginActivityWithOptions:reason:"), 0xFF00EFFFFFULL, str)
			id(act, sel("retain"))
		end)
	end

	-- ---- the wraps ---------------------------------------------------------------------------------------------------------------------------
	local P = nil -- the pane that is on: { side = 1 | 2, block, w, h, x, y, canvas, img, data, names }
	local wrapped, in_draw = false, false
	local real = {}

	local function pane_canvas()
		local c = P.canvas
		if not c or c:getWidth() ~= P.w or c:getHeight() ~= P.h then
			if c then c:release() end
			c = love.graphics.newCanvas(P.w, P.h, { dpiscale = 1 })
			c:setFilter("nearest", "nearest")
			P.canvas = c
		end
		return c
	end

	local function resize_game() love.resize(P.w, P.h) end

	-- this window's own sizes for the window as it is now; the game is laid out again when they change
	local function fit_first()
		local lay = M.layout(real.getDimensions())
		local new = P.w ~= lay.w or P.h ~= lay.h
		P.lay, P.w, P.h, P.x, P.y = lay, lay.w, lay.h, lay.x1, lay.y
		P.block.b[H.W], P.block.b[H.HT] = lay.w, lay.h
		return new
	end

	local function second_mouse()
		local x, y = real.mouse()
		return x - P.lay.x2, y - P.lay.y
	end

	local function take_picture()
		local b = P.block.b
		local seq = b[H.SEQ]
		if seq == b[H.TAKEN] then return end
		local w, h = b[H.FW], b[H.FH]
		if w > 0 and h > 0 and w <= M.MAX_SIDE and h <= M.MAX_SIDE then
			if not P.data or P.data:getWidth() ~= w or P.data:getHeight() ~= h then
				if P.img then P.img:release(); P.data:release() end
				P.data = love.image.newImageData(w, h)
				P.img = nil
			end
			require("ffi").copy(P.data:getFFIPointer(), P.block.px, w * h * 4)
			if P.img then P.img:replacePixels(P.data) else P.img = love.graphics.newImage(P.data) end
		end
		b[H.TAKEN] = seq
	end

	-- Reading a picture back at once makes the game wait for the graphics card, every frame. So the card copies it into a buffer of its own and
	-- the finished copy is fetched one frame later. nil where the driver lacks the calls: the plain way is used then.
	local GL = nil
	local function gl()
		if GL ~= nil then return GL end
		GL = false
		pcall(function()
			local ffi, L = sys(), sdl()
			local function fn(name, sig)
				local p = L.srvp_SDL_GL_GetProcAddress(name)
				assert(p ~= nil, name)
				return ffi.cast(sig, p)
			end
			local t = { gen = fn("glGenBuffers", "void (*)(int, unsigned int *)"), bind = fn("glBindBuffer", "void (*)(unsigned int, unsigned int)"),
				size = fn("glBufferData", "void (*)(unsigned int, intptr_t, const void *, unsigned int)"),
				read = fn("glReadPixels", "void (*)(int, int, int, int, unsigned int, unsigned int, void *)"),
				map = fn("glMapBuffer", "void *(*)(unsigned int, unsigned int)"), unmap = fn("glUnmapBuffer", "unsigned char (*)(unsigned int)"),
				at = 0, slots = {} }
			local ids = ffi.new("unsigned int[2]")
			t.gen(2, ids)
			assert(ids[0] ~= 0 and ids[1] ~= 0, "buffers")
			t.slots[0], t.slots[1] = { id = ids[0], size = 0 }, { id = ids[1], size = 0 }
			GL = t
		end)
		return GL
	end
	local PACK, RGBA, UBYTE, STREAM_READ, READ_ONLY = 0x88EB, 0x1908, 0x1401, 0x88E1, 0x88B8
	local function give_later(t)
		local b = P.block.b
		if b[H.SEQ] ~= b[H.TAKEN] then return end -- the last one was not taken yet
		local ffi = require("ffi")
		local done, next_one = t.slots[t.at], t.slots[1 - t.at]
		if done.w then
			t.bind(PACK, done.id)
			local p = t.map(PACK, READ_ONLY)
			if p ~= nil then
				ffi.copy(P.block.px, p, done.w * done.h * 4)
				t.unmap(PACK)
				b[H.FW], b[H.FH] = done.w, done.h
				b[H.SEQ] = b[H.SEQ] + 1
			else GL = false end
			done.w = nil
		end
		real.setCanvas(P.canvas)
		love.graphics.flushBatch()
		t.bind(PACK, next_one.id)
		local size = P.w * P.h * 4
		if next_one.size ~= size then t.size(PACK, size, nil, STREAM_READ); next_one.size = size end
		t.read(0, 0, P.w, P.h, RGBA, UBYTE, nil)
		t.bind(PACK, 0)
		real.setCanvas()
		next_one.w, next_one.h = P.w, P.h
		t.at = 1 - t.at
	end

	local function give_picture()
		local t = gl()
		if t then return give_later(t) end
		local b = P.block.b
		if b[H.SEQ] ~= b[H.TAKEN] then return end
		local d = P.canvas:newImageData()
		require("ffi").copy(P.block.px, d:getFFIPointer(), P.w * P.h * 4)
		d:release()
		b[H.FW], b[H.FH] = P.w, P.h
		b[H.SEQ] = b[H.SEQ] + 1
	end

	local function name_over(text, x, w, h, colour)
		local g = love.graphics
		local f = P.font
		if not f or P.font_h ~= h then f = g.newFont("resources/fonts/m6x11plus.ttf", math.max(12, math.floor(h * 0.8))); P.font, P.font_h = f, h end
		g.setColor(colour)
		g.rectangle("fill", x, P.lay.y - h, w, h)
		g.setColor(1, 1, 1, 1)
		g.setFont(f)
		while #text > 1 and f:getWidth(text) > w - 16 do text = text:sub(1, -2) end
		g.print(text, math.floor(x + (w - f:getWidth(text)) / 2), math.floor(P.lay.y - h + (h - f:getHeight()) / 2))
	end

	local function both()
		local g, lay = love.graphics, P.lay
		take_picture()
		g.push("all")
		g.reset()
		real.setCanvas()
		g.clear(0.08, 0.1, 0.11, 1)
		g.setBlendMode("replace", "premultiplied")
		g.draw(P.canvas, lay.x1, lay.y)
		if P.img then g.draw(P.img, lay.x2, lay.y, 0, lay.w / P.img:getWidth(), lay.h / P.img:getHeight()) end
		g.setBlendMode("alpha")
		name_over(P.names[1], lay.x1, lay.w, lay.name_h, { 0, 0.45, 0.75, 1 })
		name_over(P.names[2], lay.x2, lay.w, lay.name_h, { 0.8, 0.25, 0.22, 1 })
		g.pop()
	end

	local function wrap()
		if wrapped then return end
		wrapped = true
		local g, m, hs = love.graphics, love.mouse, love.handlers
		real.getDimensions, real.setCanvas, real.mouse, real.draw = g.getDimensions, g.setCanvas, m.getPosition, love.draw
		local gw, gh, mx, my = g.getWidth, g.getHeight, m.getX, m.getY
		g.getDimensions = function() if P then return P.w, P.h end return real.getDimensions() end
		g.getWidth = function() return P and P.w or gw() end
		g.getHeight = function() return P and P.h or gh() end
		g.setCanvas = function(c, ...)
			if c == nil and in_draw then return real.setCanvas({ P.canvas, stencil = true }) end
			return real.setCanvas(c, ...)
		end
		m.getPosition = function()
			if not P then return real.mouse() end
			if P.side == 2 then return P.block.b[H.MX], P.block.b[H.MY] end
			local x, y = real.mouse()
			return x - P.x, y - P.y
		end
		m.getX = function() if P then return (m.getPosition()) end return mx() end
		m.getY = function() if P then return (select(2, m.getPosition())) end return my() end
		love.draw = function(...)
			if not P then return real.draw(...) end
			pane_canvas()
			in_draw = true
			g.setCanvas()
			g.clear(0, 0, 0, 1)
			local ok, err = pcall(real.draw, ...)
			in_draw = false
			real.setCanvas()
			if not ok then error(err, 0) end
			if P.side == 1 then both() elseif P.block.b[H.READY] == 1 then give_picture() end
		end
		-- the clicks: on the other pane they are the other game's, and a press keeps its release wherever the mouse went meanwhile
		local held = {}
		local press, release, moved, wheel, resized = hs.mousepressed, hs.mousereleased, hs.mousemoved, hs.wheelmoved, hs.resize
		hs.mousepressed = function(x, y, n, ...)
			if not P then return press(x, y, n, ...) end
			if P.side == 2 then return end -- its own window is hidden: only the shared clicks count
			held[n] = M.side_at(P.lay, x)
			if held[n] == 2 then M.put(P.block.b, M.PRESS, x - P.lay.x2, y - P.lay.y, n); return end
			return press(x - P.x, y - P.y, n, ...)
		end
		hs.mousereleased = function(x, y, n, ...)
			if not P then return release(x, y, n, ...) end
			if P.side == 2 then return end
			local side = held[n]; held[n] = nil
			if side == 2 then M.put(P.block.b, M.RELEASE, x - P.lay.x2, y - P.lay.y, n); return end
			return release(x - P.x, y - P.y, n, ...)
		end
		hs.mousemoved = function(x, y, ...)
			if not P then return moved(x, y, ...) end
			if P.side == 2 then return end
			return moved(x - P.x, y - P.y, ...)
		end
		hs.wheelmoved = function(x, y, ...)
			if P and P.side == 2 then return end
			if P and M.side_at(P.lay, (real.mouse())) == 2 then M.put(P.block.b, M.WHEEL, x, y); return end
			if wheel then return wheel(x, y, ...) end
		end
		hs.resize = function(w, h, ...)
			if not P then return resized(w, h, ...) end
			if P.side == 1 and fit_first() then resize_game() end
		end
		real.press, real.release, real.moved, real.wheel = press, release, moved, wheel
	end

	local function drop_pictures()
		for _, k in ipairs({ "canvas", "img", "data", "font" }) do if P[k] then pcall(P[k].release, P[k]) end end
	end

	-- ---- the first window -----------------------------------------------------------------------------------------------------------------
	-- wait = a block made for a second game that is still starting. on() once its picture is there: true when the window was split now.
	function M.is_on() return P ~= nil end
	function M.offer(block) -- the size the second game will have, known before it starts
		local lay = M.layout(love.graphics.getDimensions())
		block.b[H.W], block.b[H.HT] = lay.w, lay.h
	end
	function M.start(block, names)
		if P or block.b[H.SEQ] == 0 then return false end
		wrap()
		-- two games need the room: a plain window fills the screen while it is split (its resize event lays both out again)
		local grown = false
		pcall(function()
			if not love.window.getFullscreen() and not love.window.isMaximized() then love.window.maximize(); grown = true end
		end)
		P = { side = 1, block = block, names = names, grown = grown }
		fit_first()
		resize_game()
		if love.window.hasFocus and not love.window.hasFocus() then raise_window() end -- the other game's start took the keyboard
		return true
	end
	-- Whose sounds are heard. The second game reads the choice each frame; music plays once, from the first game unless only the second is heard.
	M.SOUNDS = { "both", "left", "right" }
	local function heard(side, sound) return sound == 0 or sound == side end
	function M.sound() return M.SOUNDS[(P and P.block.b[H.SOUND] or 0) + 1] end
	function M.set_sound(what)
		if not (P and P.side == 1) then return end
		for i, s in ipairs(M.SOUNDS) do
			if s == what then
				P.block.b[H.SOUND] = i - 1
				pcall(love.audio.setVolume, heard(1, i - 1) and 1 or 0)
			end
		end
	end
	-- every frame: where the mouse stands for the other game
	function M.tick()
		if not (P and P.side == 1) then return end
		P.block.b[H.MX], P.block.b[H.MY] = second_mouse()
	end
	-- Something pressed here that both sides follow (a panel shown or hidden).
	function M.send_act(block, what)
		local i = M.act_index(what)
		return i ~= nil and block ~= nil and M.put(block.b, M.ACT, i, 0) or false
	end
	function M.stop()
		if not P then return end
		drop_pictures()
		if P.side == 1 then pcall(love.audio.setVolume, 1) end
		local grown = P.grown
		P = nil
		if grown then pcall(love.window.restore) end -- its old size again
		love.resize(love.graphics.getDimensions())
	end

	-- ---- the second game ----------------------------------------------------------------------------------------------------------------------
	function M.attach(name)
		local block, why = M.block(name)
		if not block then return false, why end
		local w, h = block.b[H.W], block.b[H.HT]
		if w <= 0 or h <= 0 then block.close(); return false, "no size" end
		wrap()
		P = { side = 2, block = block, w = w, h = h }
		pcall(love.window.setVSync, 0) -- nothing it shows is on a screen; the frame cap below paces it
		pcall(love.audio.setVolume, 0) -- silent while it loads: nobody sees it yet
		stay_awake()
		resize_game()
		return true
	end
	-- every frame of the second game. ready = its run is on screen; act(what) = a show/hide press from the first window. Answers the frame cap and whether it plays the music.
	function M.second_tick(ready, act)
		if not (P and P.side == 2) then return end
		local b = P.block.b
		hide_window()
		local _, _, flags = love.window.getMode()
		local rate = type(flags) == "table" and tonumber(flags.refreshrate) or 0
		b[H.READY] = ready and 1 or 0
		local sound = b[H.SOUND]
		local loud = ready and heard(2, sound) or false
		if loud ~= P.loud then P.loud = loud; pcall(love.audio.setVolume, loud and 1 or 0) end
		local w, h = b[H.W], b[H.HT]
		if (w ~= P.w or h ~= P.h) and w > 0 and h > 0 then P.w, P.h = w, h; resize_game() end
		local x, y = b[H.MX], b[H.MY]
		if x ~= P.mx or y ~= P.my then
			real.moved(x, y, x - (P.mx or x), y - (P.my or y), false)
			P.mx, P.my = x, y
		end
		for _ = 1, M.RING do
			local kind, a, c, n = M.take(b)
			if not kind then break end
			if kind == M.PRESS then real.press(a, c, n, false)
			elseif kind == M.RELEASE then real.release(a, c, n, false)
			elseif kind == M.WHEEL then if real.wheel then real.wheel(a, c) end
			elseif kind == M.ACT and M.ACTS[a] then act(M.ACTS[a]) end
		end
		return math.min(M.MAX_FPS, rate >= 30 and rate or 60), not heard(1, sound)
	end

	return M
end

return build()
