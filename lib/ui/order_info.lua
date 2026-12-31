-- The Order Info box beside a tooltip, saying which random queue an item draws from. No server note means no box.
--
-- Technical notes:
-- The "Order Info" box beside a joker / tag / consumable tooltip, saying which random queue the item draws from.
-- The data is the server's (generated/content.lua bundles[].queueNotes); no note for a key means no box.
--
--   * the data is the server's: generated/content.lua `bundles[].queueNotes[<content key>] = { queueName, sharedWith, lines }` (a display bundle
--     carries the same table); `lines` is the box body, printed as-is. No note for a key = no box. Nothing here asks which item it is.
--   * pure core: M.note_for(content, ruleset, key), M.build_info(note, enabled) (the tooltip's `info` entry: rows of T nodes + .name), M.wanted(card_type)
--   * the one native wrap: generate_card_ui (every joker / consumable / tag tooltip is built by it; the nested calls for vanilla's own info_queue
--     pass a full_UI_table and are left alone). It appends one entry to the result's `info` list, which card_h_popup draws as a box.
--   * the setting: config row `order_info_box` (Mods > Serverlatro > Config), default OFF (a new key: an old saved `order_info = true` no longer turns it on), saved with the rest by lib/ui/config_tab.lua.
-- Shape: `return function(S, F, ctx) ... return M end`.
--

return function(S, F, ctx) --@wrap
local M = {} --@wrap

M.CONFIG_KEY = "order_info_box"
M.TITLE = "Order Info"

-- The note of one content key in the bundle row named `ruleset` (the run's ruleset, S.RULESET); a content with a single bundle row serves any
-- ruleset name. nil when there is no usable note (no lines, a non-string line). Pure.
function M.note_for(content, ruleset, key)
	if type(content) ~= "table" or type(key) ~= "string" or type(content.bundles) ~= "table" then return nil end
	local row = nil
	for _, b in ipairs(content.bundles) do
		if type(b) == "table" and b.name == ruleset then row = b; break end
	end
	if not row and #content.bundles == 1 then row = content.bundles[1] end
	local notes = type(row) == "table" and row.queueNotes or nil
	local note = type(notes) == "table" and notes[key] or nil
	if type(note) ~= "table" or type(note.lines) ~= "table" or #note.lines == 0 then return nil end
	for _, l in ipairs(note.lines) do if type(l) ~= "string" then return nil end end
	return note
end

-- Which tooltips get the box: a real description, not a locked / undiscovered placeholder. Pure.
function M.wanted(card_type)
	return card_type ~= "Locked" and card_type ~= "Undiscovered"
end

-- The tooltip `info` entry for a note: a list of rows (each a list of nodes) carrying `name`, the shape vanilla's info_tip_from_rows reads. nil
-- when the setting is off or there is no note. Reads G.UIT / G.C only when it builds.
function M.build_info(note, enabled)
	if enabled ~= true or type(note) ~= "table" or type(note.lines) ~= "table" or #note.lines == 0 then return nil end
	local entry = { name = M.TITLE }
	for _, line in ipairs(note.lines) do
		entry[#entry + 1] = { { n = G.UIT.T, config = { text = line, scale = 0.32, colour = G.C.UI.TEXT_DARK } } }
	end
	return entry
end

-- The pure step of the wrap: given the finished tooltip table, append the box when it applies.
function M.append(full_UI_table, content, ruleset, key, enabled)
	if type(full_UI_table) ~= "table" or type(full_UI_table.info) ~= "table" or not M.wanted(full_UI_table.card_type) then return end
	local entry = M.build_info(M.note_for(content, ruleset, key), enabled)
	if entry then full_UI_table.info[#full_UI_table.info + 1] = entry end
end

local installed = false
function M.install()
	if installed then return end -- one wrap per native, whatever calls install again
	installed = true
	F.config_row({ key = M.CONFIG_KEY, label = "Order Info box", default = false })
	local ref = generate_card_ui
	if type(ref) ~= "function" then return end
	generate_card_ui = function(_c, full_UI_table, ...)
		local res = ref(_c, full_UI_table, ...)
		if full_UI_table == nil and type(res) == "table" and type(_c) == "table" then
			pcall(function()
				local content = ctx.content and ctx.content.raw() or nil
				M.append(res, content, S.RULESET, _c.key, F.config_flag(M.CONFIG_KEY) or false)
			end)
		end
		return res
	end
end

return M --@wrap
end --@wrap
