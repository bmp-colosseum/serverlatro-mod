-- The patch ids of lovely/press.toml (pure data; concatenated by lib/lovely_check.lua).
-- The deciders of vanilla play_cards_from_highlighted; markers inside the function body (RUNTIME_IDS).
return {
	ids = {
		"press.shadow", "press.times_played", "press.round_scores", "press.blind", "press.tail", "press.balance_gate", "press.balance_totals",
		"press.hook_wait", "press.tooth_wait", "press.sink_filter", "press.destroy_events", "press.destroy_call",
		-- press.tail_*: the inserts into vanilla's play tail (press.tail is the queue-time one); short anchors, markers in function / event
		-- bodies (RUNTIME_IDS); lib/render/renderer.lua asks about them once their body has run (step_markers, use_sync)
		"press.tail_frame", "press.tail_sink", "press.tail_counters", "press.tail_release", "press.state_write",
	},
	runtime_ids = {
		"press.shadow", "press.times_played", "press.round_scores", "press.blind", "press.tail", "press.balance_gate", "press.balance_totals",
		"press.hook_wait", "press.tooth_wait", "press.sink_filter", "press.destroy_call",
		"press.tail_frame", "press.tail_sink", "press.tail_counters", "press.tail_release", "press.state_write",
	},
}
