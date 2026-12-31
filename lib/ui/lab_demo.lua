-- The Lab's Demo list: one entry per joker or consumable the animation gallery can stage. Pure.
--
-- Technical notes:
-- The Lab's DEMO family (pure: data in, data out). For every joker and consumable the animation gallery could stage
-- (tools/headless/gallery), the data file generated/lab_demo.lua carries the same situation the gallery plays: the scenario the
-- server stages and one plain line saying what to do once the run starts. This module turns that data into entries of the Lab
-- index (family "demo", one file per item, one scenario "demo"), so the existing picker does the rest: a pick sends the existing
-- labScenario action with the entry's setup and starts the solo run exactly as any other Lab scenario does. No new action, no
-- server field, no native table read here.

local M = {}

M.FAMILY = "demo"

-- entries(demo) -> the index scenario entries, in the data's order. An item without a key, a summary or a setup object is dropped.
function M.entries(demo)
	local out = {}
	for _, it in ipairs(type(demo) == "table" and demo.items or {}) do
		if type(it.key) == "string" and type(it.summary) == "string" and type(it.setup) == "string" and it.setup:sub(1, 1) == "{" then
			out[#out + 1] = {
				family = M.FAMILY, file = it.key, name = "demo", summary = it.summary,
				label = (it.name or it.key) .. " demo", setup = it.setup,
			}
		end
	end
	return out
end

-- merge(index, demo) -> a new index: `index` plus the DEMO family appended last (families and scenarios are copied, never mutated, so the
-- generated index table stays the one the corpus spec reads). An empty or missing demo returns the index unchanged.
function M.merge(index, demo)
	local extra = M.entries(demo)
	if #extra == 0 then return index end
	local out = { families = {}, scenarios = {} }
	for k, v in pairs(index or {}) do if k ~= "families" and k ~= "scenarios" then out[k] = v end end
	for _, f in ipairs(index and index.families or {}) do out.families[#out.families + 1] = f end
	for _, s in ipairs(index and index.scenarios or {}) do out.scenarios[#out.scenarios + 1] = s end
	out.families[#out.families + 1] = { id = M.FAMILY, count = #extra }
	for _, s in ipairs(extra) do out.scenarios[#out.scenarios + 1] = s end
	return out
end

return M
