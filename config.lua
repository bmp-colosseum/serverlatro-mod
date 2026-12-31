-- SMODS mod config defaults (persisted by SMODS across launches; edited in-game via the COMPETITIVE
-- overlay -- username -- or by hand here for the server address).
-- To join a remote server set host (a hostname or IP, no http://) and, if the operator changed them, the
-- ports: http_port is login/REST (plain http) and tcp_port the plaintext game connection; BOTH are loopback-only.
-- Any host that is not loopback (127.0.0.0/8, ::1, localhost) is ALWAYS reached over HTTPS (login, port 443, optional
-- https_port) and TLS (game socket, game_port), whatever tls / https say here. tls = true (game socket on game_port)
-- is for a local TLS proxy; tls_ca_file (a CA pem path) is honoured on loopback only, to trust that proxy.
return {
	username = "", -- no default name: the player sets one (COMPETITIVE > ACCOUNT > NAME) before the first connect
	blind_col = 1, -- the player's avatar colour 1..25 (BMP config.blind_col; COMPETITIVE > ACCOUNT > AVATAR). The opponent's nemesis blind is drawn in it.
	overlay_consent = false, -- the stream overlay switch in Mods > Serverlatro > Config: what this player asked for, sent to the server on taking a seat and when it changes; the server's flag is the truth
	host = "serverlatro.bmpcolosseum.com",
	http_port = 28788,
	tcp_port = 28789,
	game_port = 28790,
	https = true,
	tls = true,
	-- Logging: "debug" writes every API request and response to serverlatro.debug.log, "info" keeps the action
	-- trail plus one [API] summary line per action, "off" keeps warnings and errors only. Left unset the mod picks:
	-- "info" for an installed copy, "debug" when it runs from a repo checkout (the dev tooling reads the messages log).
	-- Uncomment to choose; the env var SLATRO_LOG_LEVEL=debug|info|off, read once at load, overrides both.
	-- log_level = "debug",
	-- DEV ONLY: hold every line the server sends for this many ms before the mod routes it (0 = off, the shipped
	-- default). Used to look at the game under a slow server: the action hold, the WAITING FOR SERVER cue.
	-- Clamped to 4000: a longer delay would make every request look hung (Link.REPLY_TIMEOUT is 7 s: the server's 5 s retry wait + Link.REPLY_MARGIN).
	dev_reply_delay_ms = 0,
	dev_feed = "", -- dev: the capture autopilot sets "refusal" | "error" | "notice" | "history" to put one canned line through the problem feed (lib/ui/logfeed.lua); empty in play
	-- Settings shown in Mods > Serverlatro > Config (lib/ui/config_tab.lua); each default here equals its row default.
	order_info_box = false, -- the "Order Info" box in joker / tag / consumable tooltips (lib/ui/order_info.lua): which random queue the item draws from and what shares it; false = no box
	buffer_button = false, -- the BUFFER button in the PvP play row (lib/ui/buffer_tag.lua): off by default, the play-scored-at-once buffering covers it; true = the button shows while the server offers it
	score_preview = true, -- the Calculate Score block under the chips x mult row (BMP "Enable Score Preview"); the server previewEnabled = false hides it regardless
	auto_update = false, -- off: the main menu only says when a newer release is out. true = at the main menu, once per start, a newer release is downloaded, checked (sha256), installed and the game restarts into it
	send_log = true, -- ship the mod's INFO/WARN/ERROR log lines to the server (one-way clientLog, lib/logship.lua) so a session can be read from the server log; false = nothing queued or sent
	show_problems = false, -- the on-screen problem feed (lib/ui/logfeed.lua), a dev tool: off for players, no config row; set true here to see refusals, errors, connection loss as lines at the bottom-left
}
