-- The patch ids of lovely/evalplay.toml (pure data; concatenated by lib/lovely_check.lua).
-- evalplay.ep_*: the deciders of the game's own evaluate_play, answered from the active play's facts.
-- ep_headers are the four callee gates (chunk-level markers: the frame-200 selfcheck requires them). The body gates are RUNTIME ids:
-- ep_scored / ep_refused are the ones a scored / a refused hand must have passed (the refused branch never reaches the two base gates).
-- lib/lovely_check.lua exposes them as EP_HEADERS / EP_SCORED / EP_REFUSED.
local ep_headers = { "evalplay.ep_usage", "evalplay.ep_high", "evalplay.ep_blind", "evalplay.ep_modify" }
local ep_refused = { "evalplay.ep_hand", "evalplay.ep_splash", "evalplay.ep_splash_keep", "evalplay.ep_name", "evalplay.ep_round" }
local ep_scored = { "evalplay.ep_hand", "evalplay.ep_splash", "evalplay.ep_splash_keep", "evalplay.ep_name", "evalplay.ep_round",
	"evalplay.ep_base", "evalplay.ep_base_scoring" }
local ids, runtime_ids = {}, {}
for _, id in ipairs(ep_headers) do ids[#ids + 1] = id end
for _, id in ipairs(ep_scored) do
	ids[#ids + 1] = id
	runtime_ids[#runtime_ids + 1] = id
end
return { ids = ids, runtime_ids = runtime_ids, ep_headers = ep_headers, ep_refused = ep_refused, ep_scored = ep_scored }
