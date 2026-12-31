-- The patch ids of lovely/profile.toml (pure data; concatenated by lib/lovely_check.lua).
-- x106 no-profile-writes: every write of the player's local profile, off at its source in a server run.
-- header_ids are chunk-level markers (a whole leaf function is gated); body_ids sit inside a function body (RUNTIME_IDS).
-- lib/lovely_check.lua exposes them as PROFILE_HEADER_IDS / PROFILE_BODY_IDS.
local header_ids = { "profile.inc_career_stat", "profile.set_joker_usage", "profile.set_joker_win", "profile.set_joker_loss",
	"profile.set_deck_usage", "profile.set_deck_loss", "profile.set_challenge_unlock", "profile.set_voucher_usage",
	"profile.set_profile_progress", "profile.unlock_card", "profile.unlock_achievement", "profile.discover_card", "profile.save_progress" }
local body_ids = { "profile.hand_usage", "profile.high_score", "profile.consumeable_usage", "profile.challenge_done",
	"profile.streak_setup", "profile.streak_restart", "profile.win_stake", "profile.streak_end", "profile.single_hand_streak",
	"profile.interest_streak", "profile.discover_tallies", "profile.deck_win_call" }
local ids, runtime_ids = {}, {}
for _, id in ipairs(header_ids) do ids[#ids + 1] = id end
for _, id in ipairs(body_ids) do
	ids[#ids + 1] = id
	runtime_ids[#runtime_ids + 1] = id
end
return { ids = ids, runtime_ids = runtime_ids, header_ids = header_ids, body_ids = body_ids }
