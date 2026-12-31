-- Adds the COMPETITIVE button to Balatro's main menu (the normal Play button is untouched) and opens the overlay.
-- The menu parts are lib/ui_comp_*.lua. Everything is guarded so a missing piece never stops the mod from loading.
--
-- Technical notes:
-- A COMPETITIVE button on Balatro's main menu (vanilla Play untouched) that opens a small overlay. Every action is delegated to the
-- controller (ctrl) injected by serverlatro.lua, which owns the sockets and state. All native-UI construction is pcall'd; if anything is
-- missing the mod still loads and vanilla is unaffected.
--
-- Native primitives used (verified working in overlay context): UIBox_button, create_text_input, create_tabs,
-- create_UIBox_generic_options, G.FUNCS.overlay_menu / exit_overlay_menu, G.UIT nodes with ref_table/ref_value live-text binding.
--
-- Layout lives in lib/ui/menus.lua (pure builders: data + a kit of the native constructors in, node tables out); this file owns the live
-- state tables, opening the overlays, the G.FUNCS actions and the Enter guard.
--
-- The file is split by job: this parent owns the module table M and the shared table W, and loads its parts in order; each part is
-- `return function(M, W)` and loads through load_lib. Parts, in dependency order:
--   lib/ui_comp_core.lua      lazy loaders, native kit, overlay registry, Enter guard, M.state, node helpers
--   lib/ui_comp_title.lua     ruleset notes, draft-tile names, title-screen pages (pre-lobby bar, lobby page, roster)
--   lib/ui_comp_cocktail.lua  the Cocktail recipe editor
--   lib/ui_comp_lobby.lua     the lobby view + options, avatar pick, build_menu, the deck/stake picker
--   lib/ui_comp_match_hud.lua match HUD data, PvP clock, cancel / forfeit, ante timer, status plates
--   lib/ui_comp_end.lua       deck draft, choose-first, match-end screen, notice
--   lib/ui_comp_demos.lua     screenshot entry points (autopilot only)
--   lib/ui_comp_install.lua   async hook points + M.install (every G.FUNCS action)
-- A part never loads another part: what crosses parts is a W field (a function a later part aliases once at its top) or an M.* entry.
--

local M = {}

local function load_lib(path)
	if rawget(_G, "SMODS") and SMODS.load_file then return assert(SMODS.load_file(path, "serverlatro"))() end
	return assert(loadfile(path))()
end

-- What the parts share (a part reads W.<name> at its top for functions, or calls W.<name>() for a state it does not own).
local W = { load_lib = load_lib }

load_lib("lib/ui_comp_core.lua")(M, W)
load_lib("lib/ui_comp_title.lua")(M, W)
load_lib("lib/ui_comp_cocktail.lua")(M, W)
load_lib("lib/ui_comp_lobby.lua")(M, W)
load_lib("lib/ui_comp_match_hud.lua")(M, W)
load_lib("lib/ui_comp_end.lua")(M, W)
load_lib("lib/ui_comp_demos.lua")(M, W)
load_lib("lib/ui_comp_install.lua")(M, W)

return M
