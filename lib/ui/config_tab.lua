-- The mod's settings page (Mods > Serverlatro > Config): a list of toggles and the builder that draws them.
--
-- Technical notes:
-- The mod's settings home (Mods > Serverlatro > Config): one ordered row registry and the SMODS config_tab builder.
-- M.add_row{ key, label, default, on_change } registers a toggle; M.build() returns the UIBox; M.value(key) reads a setting.
--
--   * pure core: M.add_row / M.rows / M.value_of(conf, row) (plain data in, plain data out; specs call them with a stubbed conf)
--   * the F hook point F.config_flag(key) is M.value for the other modules (they never read F.cfg() for a toggle themselves)
--   * the config.lua default and this row's default are the same value; the row default only covers a config file that lacks the key
-- Shape: `return function(S, F, ctx) ... return M end`.
--

return function(S, F, ctx) --@wrap
local M = {} --@wrap

local ROWS = {} -- ordered { key, label, default, on_change, extra }

-- Register (or replace, keeping its place) one toggle row. `extra` (optional) is a function returning more nodes drawn right under the
-- toggle (built each time the tab opens). Returns the row, or nil for a malformed one.
function M.add_row(row)
	if type(row) ~= "table" or type(row.key) ~= "string" or row.key == "" or type(row.label) ~= "string" then return nil end
	local r = { key = row.key, label = row.label, default = row.default == true, on_change = row.on_change, extra = row.extra }
	for i, old in ipairs(ROWS) do
		if old.key == r.key then ROWS[i] = r; return r end
	end
	ROWS[#ROWS + 1] = r
	return r
end

function M.rows() return ROWS end

local function find(key)
	for _, r in ipairs(ROWS) do if r.key == key then return r end end
	return nil
end

-- The value of a row against a config table: the saved boolean, else the row's default.
function M.value_of(conf, row)
	local v = nil
	if type(conf) == "table" then v = conf[row.key] end
	if type(v) == "boolean" then return v end
	return row.default == true
end

function M.value(key)
	local row = find(key)
	if not row then return false end
	return M.value_of(F.cfg(), row)
end

-- ---- Simulated latency: a runtime-only option cycle (never in the config table, so never saved, never stamped by an update) -----
-- The one source of the added round-trip delay: F.sim_latency_ms() is read by transport's reply_delay(). A launch always starts at Off.
M.LATENCY_CHOICES = { 0, 100, 250, 500, 1000 } -- ms; 1000 stays far under transport's DELAY_MAX_MS and Link.REPLY_TIMEOUT
local LATENCY_IX = 1

function M.latency_label(ms) return ms > 0 and (ms .. " ms") or "Off" end

function M.latency_options()
	local out = {}
	for i, ms in ipairs(M.LATENCY_CHOICES) do out[i] = M.latency_label(ms) end
	return out
end

-- Select a choice by its 1-based index (the option cycle's current_option); anything out of range is Off.
function M.set_latency_index(i)
	LATENCY_IX = (type(i) == "number" and M.LATENCY_CHOICES[i]) and i or 1
	return M.LATENCY_CHOICES[LATENCY_IX]
end

function M.latency_ms() return M.LATENCY_CHOICES[LATENCY_IX] end
function F.sim_latency_ms() return M.latency_ms() end

-- The config_tab: vanilla's create_toggle per row, bound to the mod config table; every change is saved at once.
function M.build()
	local conf = F.cfg()
	local nodes = {}
	for _, row in ipairs(ROWS) do
		if type(conf[row.key]) ~= "boolean" then conf[row.key] = row.default end
		nodes[#nodes + 1] = create_toggle({ label = row.label, ref_table = conf, ref_value = row.key,
			callback = function()
				pcall(F.save_cfg)
				if type(row.on_change) == "function" then pcall(row.on_change, conf[row.key]) end
			end })
		if type(row.extra) == "function" then
			local okx, more = pcall(row.extra)
			if okx and type(more) == "table" then for _, n in ipairs(more) do nodes[#nodes + 1] = n end end
		end
	end
	if G.FUNCS then G.FUNCS.slatro_sim_latency = function(args) M.set_latency_index(args and args.to_key) end end
	nodes[#nodes + 1] = create_option_cycle({ label = "Simulated latency", options = M.latency_options(), current_option = LATENCY_IX,
		opt_callback = "slatro_sim_latency", w = 3.5, scale = 0.8, colour = G.C.RED })
	return { n = G.UIT.ROOT, config = { r = 0.1, minw = 5, align = "cm", padding = 0.2, colour = G.C.BLACK }, nodes = nodes }
end

function F.config_flag(key) return M.value(key) end
function F.config_row(row) return M.add_row(row) end

return M --@wrap
end --@wrap
