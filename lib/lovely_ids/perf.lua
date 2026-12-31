-- Lovely ids for lovely/perf.toml (x106 L5-3: the fork's srv_perf.toml and its enhancement.toml:257 edit, on vanilla targets).
-- ids: every patch; runtime_ids: the markers inside a function body (set when the patched line first runs).
return {
	ids = { "perf.update_header", "perf.enh_cache", "perf.run_header", "perf.fps_cap_sync", "perf.window_header", "perf.fps_cap_forget", "perf.ui_register_once" },
	runtime_ids = { "perf.enh_cache", "perf.fps_cap_sync", "perf.fps_cap_forget", "perf.ui_register_once" },
}
