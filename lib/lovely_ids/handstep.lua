-- The patch ids of lovely/handstep.toml (pure data; concatenated by lib/lovely_check.lua).
-- The two round-end tests of the native Game:update_selecting_hand (the renderer's port is gone). The patches are short anchors, not
-- re-emitted vanilla blocks; the markers sit in function / event bodies (RUNTIME_IDS); lib/render/renderer.lua asks about them once
-- their body has run (step_markers, use_sync).
return {
	ids = { "handstep.empty_round_end", "handstep.entry_round_end" },
	runtime_ids = { "handstep.empty_round_end", "handstep.entry_round_end" },
}
