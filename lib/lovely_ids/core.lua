-- The patch ids of lovely/core.toml (pure data; concatenated by lib/lovely_check.lua).
-- core.* is the mod's foundation: core.tick drives every frame hook (lovely_check TICK_ID), core.event_tag the presentation event tag.
return {
	ids = {
		"core.tick",
		"core.event_tag",
		-- core.sound_rest (perffix): modulate_sound rests 59 calls in 60 while nothing can be heard; the marker sits in that
		-- function body (RUNTIME_IDS, like run.gamespeed in Game:update: a headless boot checks its markers before a frame has run)
		"core.sound_rest",
		-- core.remove_anchored (leakfix2): every removal of a Moveable takes the boxes anchored to it along; a chunk-level marker
		"core.remove_anchored",
	},
	runtime_ids = {
		"core.sound_rest",
		-- The frame tick's patch. Its marker sits in the Game:update body, directly before the event manager call, so it is set by the first
		-- frame after the patches load: a RUNTIME id, watched by lovely_check.tick_verdict (the frame-200 selfcheck is driven by the tick
		-- itself, so it cannot report the tick's own absence).
		"core.tick",
	},
}
