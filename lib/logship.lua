-- Sends the mod's INFO, WARN and ERROR log lines to the server in batches so a whole session can be read from the server.
-- Fire and forget: no reply, no retry, and it never logs itself. The batching rule is in lib/logship_core.lua.
--
-- Technical notes:
-- INFO / WARN / ERROR lines the mod writes (serverlatro.lua emit) are batched and sent to the server as one-way `clientLog` actions, so
-- a whole session can be read from the server's log. Fire-and-forget: no reply is awaited, nothing is retried, no action ever waits on
-- it. The batching decision is the pure lib/logship_core.lua (injected clock); this file is the thin shell: the config switch (send_log),
-- the connection state, the send. It NEVER logs (a shipped line would ship itself). Owner of F.logship_push (called by emit) and the
-- per-frame flush.
return function(S, F, ctx)
	local json = ctx.json
	-- the pure file loads through ctx.load_lib (SMODS.load_file in the game); a bare spec ctx gets it from test/support/spec_load.lua
	local Core = ctx.load_lib("lib/logship_core.lua")
	local ST = Core.new() -- module-private; the queue survives a leave (it is flushed there, not cleared)
	local was_up = false

	local function clock()
		local ok, t = pcall(F.link_clock)
		return ok and tonumber(t) or 0
	end

	-- config switch: send_log, default on; false = nothing queued, nothing sent
	local function enabled()
		local ok, c = pcall(F.cfg)
		return not (ok and type(c) == "table" and c.send_log == false)
	end

	local function header()
		local info = ctx.build_info and ctx.build_info() or ""
		return "client connected " .. tostring(info) .. " messages=" .. tostring(ctx.messages_hash)
	end

	local function live() return S.CONN ~= nil and S.AUTHED == true end

	-- send one batch (if any is due); a refused send loses it (fire-and-forget)
	local function ship(force)
		-- a normal tick sends one batch; a forced (leave) flush drains the queue, bounded by the queue cap
		for _ = 1, force and (math.floor(Core.QUEUE_CAP / Core.FLUSH_LINES) + 2) or 1 do
			local batch = Core.flush(ST, clock(), force)
			if not batch then return end
			local ok, body = pcall(json.encode, batch.lines)
			if ok then pcall(F.send_oneway, "clientLog", ',"lines":' .. body) end
		end
	end

	-- emit() feeds every line it writes here; only INFO / WARN / ERROR are kept (the core filters), never DEBUG or messages JSON
	function F.logship_push(level, text)
		Core.on_line(ST, clock(), level, text, enabled())
	end

	local M = {}

	function M.tick(done)
		if not done then return end
		local up = live()
		if up and not was_up then Core.on_auth(ST, clock(), header(), enabled())
		elseif was_up and not up then Core.on_down(ST) end
		was_up = up
		if up and enabled() then ship(false) end
	end

	-- leaving competitive: send what is queued while the connection still stands, then the queue is kept for the next session
	ctx.on_leave(function()
		if live() and enabled() then ship(true) end
		was_up = false
	end)

	M.test_exports = { state = function() return ST end }
	return M
end
