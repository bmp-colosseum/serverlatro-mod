# Serverlatro mod map (tools/serverlatro)

A plain-English map for a newcomer; about 10 minutes. Paths are relative to `tools/serverlatro/` unless they start with
`src/`, `docs/` or `tools/`. Line numbers are as of the commit that added this file; find a function by name if one has drifted.
Companion docs: `REBUILD-DESIGN.md` (history), `lovely/README.md` (patches), `docs/MOD-PROTOCOL.md` (the messages), `ORIENT.md` (the server).

## 1. The idea in one screen

Real Balatro is a **thin renderer** of the Java server. The server owns the run (RNG, scoring, money, phase). The mod:

1. turns a click into an **action** (`playHand`, `buyShopItem`, ...) and sends it;
2. takes in the server's **view** (`S.VIEW`, a flat table decoded from the reply) as the one truth;
3. plays the reply's **steps** (`ReplayEntry`: kind, origin, phase, style, amount, running totals) through vanilla's own
   presentation functions (`card_eval_status_text`, `update_hand_text`, `ease_dollars`, ...), so animations look native.

Three rules that explain most of the layout:

- **Native `G.*` is a render target, never a decision input.** "Did X happen?" is answered server-vs-server (pre-view vs reply).
- **Presentation is a style table, never per item.** The server's step names the style; the mod looks the style up. No `key == "j_..."`
  anywhere (`test/no_item_checks_spec.lua`, the allowlist may only shrink).
- **Vanilla code is changed by lovely patches** (`lovely/*.toml`), not by Lua wraps. Each patch calls a decider `BB.<site>`.

Shape of every module: `return function(S, F, ctx) ... return M end` (loaded by `SMODS.load_file`), or a plain chunk
`local S, F, ctx = ...` for render modules, or a pure file loaded with `ctx.load_lib` (no `S`, no `F`). `S` is the shared state
table (`lib/state.lua`), `F` the shared function table, `ctx` the loader hook point (`load_lib`, `on_leave`, `on_reauth`, ...).
Specs live in `test/` (about 300 files); `test/modules_spec.lua` pins which file owns what and that pure files stay pure.

## 2. The add-ons, top to bottom

```
  click / key / frame tick
        |
  lovely patch (lovely/*.toml)  -->  BB.<site> decider  -->  add-ons (render/*, hooks/*)
        |
  action (lib/action.lua)  -->  transport (lib/transport.lua)  -->  socket  -->  Java server
        |                                                                          |
  reply line  <--------------------------------------------------------------------+
        |
  parse (F.parse_reply, lib/messages.lua)  -->  view taken in (lib/view_store.lua, lib/sync.lua)
        |
  animation steps (lib/animation_steps.lua)  -->  present (lib/present.lua + present_style.lua + lib/effect_animations/*)
        |
  play rows (lib/basic_animations.lua)  -->  F.game_call adapters / vanilla functions  -->  G.E_MANAGER events  -->  pixels
```

## 3. File by file

### 3.1 Bootstrap

- `serverlatro.lua` - the only file SMODS loads by name. Builds `S`, `F`, `ctx`; loads libs, generated content and every module
  (`load_module` list near); logging helpers; the `F.game_call` adapters (see 3.7); the lovely self-check
  (`F.lovely_selfcheck`); `F.RENDER_MODULES` and `F.load_render_modules`; `F.go_online_refusal`; the frame hook
  `BB.tick`; installs the hooks at frame 200 (`install_hooks`). Called by SMODS (`serverlatro.json`) and by the
  `core.tick` lovely patch each frame. Must never hold decisions: it is glue.
- `config.lua` - defaults seeded into the SMODS mod config (server address, log level, switches). Read through `lib/serveraddr.lua`
  and `lib/logcfg.lua`; never edited at runtime by code other than the settings UI.
- `lib/state.lua` - `State.new()`, the one session table `S`. A module never copies an `S` field into a local (reads `S.X` live).
- `lib/server_driven.lua` - the server-driven registry: which pieces of game state are server-driven and at which native hook point
  (generator / fill from server / prime / switch off), with hit/miss counters. Pure. New hook points register here, not as ad-hoc wraps.
- `lib/gamespeed.lua` - clamps `G.SETTINGS.GAMESPEED` to 0.5/1/2/4 (fair-play rule). Called each frame via `BB.gamespeed_enforce`.
- `lib/lovely_check.lua` - pure self-check: which `BBR_LOVELY[<id>]` markers the patches should have set (`IDS`, `CORE_IDS`),
  the required upstream Steamodded version. Used by the bootstrap and the play frame. Adding a patch means adding its id here.
- `lib/updater.lua` / `lib/updater_core.lua` - self-update at the main menu: the shell fetches, writes, swaps and restarts; the core
  decides (skip/update, manifest check, file animation steps). The core is pure.
- `lib/display_cache.lua` / `lib/display_bundle_core.lua` / `lib/content_store.lua` / `lib/joker_spec.lua` - runtime display bundles:
  the core validates a server-delivered bundle, the shell fetches and caches it, `content_store` is the ONE reader of decoded content
  (jokers, decks, stakes, ...), `joker_spec` builds the registration spec of one generated joker. Nothing reaches the store unverified.
- `lib/logcfg.lua`, `lib/logdir.lua`, `lib/logfile.lua`, `lib/logship.lua`, `lib/logship_core.lua` - logging: level decision, where
  logs go (`build/` through the junction), the buffered writer, and the shipper that sends WARN/ERROR to the server as `clientLog`.
  Logging code never logs (a shipped line would ship itself).
- `lib/census.lua` / `lib/census_core.lua` - slowdown probe: once per round end, count the live game objects and log which groups grew (shell builds the records, core compares).
- `lib/steam_ticket.lua` - the Steam login ticket, read through the Steam library the game already loaded (ported from BMP).
- `lib/looks_like.lua` - pure: which vanilla joker a `j_srv_<x>` joker draws as, so the native name-based code never decides on it.
- `lib/ui_anchors.lua` / `lib/ui_anchors_core.lua` - boxes that follow a card or box go away with it (the lovely `core.remove_anchored` patch calls the shell; the core decides which boxes follow).
- `lib/resume.lua` - crash reconnect on boot: a marker in config says "match/solo X for account Y", and the mod rejoins with no clicks.

### 3.2 Transport (the line to the server)

- `lib/transport.lua` - socket, login, line reader, TX buffer, push check_messages, and the async API `F.request` (`PENDING[seq]`),
  `F.send_fire`, `F.send_oneway`, `F.parse_reply`. `M.tick` runs each frame. Never decides game state; a reply is delivered
  to the callback registered for its seq.
- `lib/link.lua` - pure connection-health state machine (heartbeat, back-off, `RECONNECTING`, `RUN_LOST`), driven by the transport with an
  injected clock. Also classifies a reply as accepted / rejected / no_reply.
- `lib/tls.lua` - verified TLS over LuaJIT FFI (OpenSSL 3 from `bin/` or system libcurl). A library: no `S`, no `F`, no `G`.
- `lib/serveraddr.lua` - pure: raw config in, sanitized `{host, ports, tls}` out.
- `lib/messages.lua` - PURE messages helpers: `messages.view_of(decoded)` flattens a decoded server message into the `VIEW` table the
  rest of the mod reads; reason keys; text helpers. Parts installed into the same table: `lib/messages_lobby.lua` (lobby / rulesets / decks /
  settings), `lib/messages_schema.lua` (validates a decoded value against `generated/wire_types.lua`, the drift detector), `lib/messages_text.lua`
  (description and loc-text helpers). No `G`, no socket.
- `lib/action.lua` - the async action runner. `F.action(typ, extra, k, opts)` sends and returns at once; one action is HELD
  at a time (input locked); the reply later runs `k` from the frame step (`process`), or `fix the screen after the reply` if native already moved.
  Also the stuck-use watchdog. Every player action that needs a verdict goes through it.
- `lib/refusals.lua` - the refusals the game shows at the press (`F.present_refusal`): reason key -> vanilla's own alert over the card.
- `lib/fix_screen_all.lua` - pure "native action x server phase" decision; used by the full screen fix gate in `lib/sync.lua`.

### 3.3 Sync (taking in the server's view)

- `lib/view_store.lua` - the ONE owner of `S.VIEW`. Everything takes in through `F.view_take_update(view)`; a late reply never
  overwrites a newer push (revision numbers). `test/view_store_spec.lua` fails if any other file assigns `S.VIEW`.
- `lib/sync.lua` - `F.apply_view` / `apply_server_writes`: hands a newly taken-in view to the render modules (`rows`, `tags`, renderer); the phase full screen fix gate `F.fix_screen_all_gate_async`; `F.bb_event`; the actions fill from server. Never compares native to server.

### 3.4 Hooks (actions and native hook points that are not renderers)

Hooks are modules that own press handlers, fingerprints and the remaining native add-ons. Since the renderer-only work most native
bodies are switched off; hooks keep the press side, bookkeeping and deciders for lovely patches.

- `lib/hooks/hand.lua` - hand model (restamp, order animation steps / sort), drag and sort add-ons, the residual discard add-on, deck view.
- `lib/hooks/scoring.lua` - `F.server_play` (sends `playHand`), the play frame `play_frame` (reached through
  `F.play_accepted_render`), `M.native_play`, money rendering, the press/evaluate deciders lovely patches call
  (`BB.press_frame`, `BB.play_eval`, ...), discard and round-end stream helpers.
- `lib/hooks/shop.lua` - shop row fingerprints, reply voicing, `relink_shop`, reroll price assert, the reduced legacy `sell_card` add-on.
  The shop itself is `lib/render/shop.lua`.
- `lib/hooks/consumables.lua` - joker / consumable rows' hooks, `use_card`, tag-pack open at run start, seal / display wraps.
- `lib/hooks/run.lua` - run open (`start_run` press, `Game:start_run` add-ons, newRun in flight), opening-state fills from server, `cash_out`.
- `lib/hooks/blind.lua` - blind lifecycle: select_blind press, relink after relaunch, PvP ready handshake, blind-select fills from server, boss
  reroll, boss switches off and renders. `lib/run_common.lua` holds the stateless helpers the run-family modules share.
- `lib/hooks/tags.lua` - held-tag renderer, tag pops, tag steps of a skip reply (`M.tag_steps`), the `skip_blind` press, tag switches off.
- `lib/hooks/compat.lua` - the shell of the third-party texture / Blueprint compat (decisions are in `lib/compat/texcompat.lua`).
- `lib/compat/jokerdisplay.lua` / `lib/compat/texcompat.lua` - pure compat decisions: reuse JokerDisplay's own definitions for our `j_srv_*` jokers, and map vanilla-key mods onto them.
- `lib/hooks/win.lua` - the win overlay and its two buttons (Endless, New Run).
- `lib/hooks/match.lua` - competitive mode and PvP, one module in a slim parent plus five parts (msplit; parts share the table `W`, are
  `return function(S, F, ctx, M, W)`, are listed in `bridge_files.parts`, and reset through `W.resets` from the parent's one `ctx.on_leave`).
  The parent keeps `leave_competitive` (the reset body), `end_native_blind`, `picker_tick`, `M.install`, `M.install_funcs`, `test_exports`:
  - `lib/hooks/match_lobby.lua` - lobby actions, `lobbyState`, `take_update_match` / `take_update_solo`, deck picker, the menu's async hook points, picker wraps.
  - `lib/hooks/match_end.lua` - match-end screen queue, pending death, cancel-by-agreement, forfeit confirm, the Options / `go_to_menu` gates.
  - `lib/hooks/match_clock.lua` - pushed PvP / ante clocks, server-time estimator, PvP countdown, opponent-away grace, `matchResume`, row ticks.
  - `lib/hooks/match_push.lua` - push routing (`route_push`) and the money baseline.
  - `lib/hooks/match_actions.lua` - the `G.FUNCS.slatro_*` overlay actions.
- `lib/hooks/match_hud.lua` - the BMP match HUD in the native HUD tree (Lives, Timer, Enemy location, Lobby Info); pure builders are
  `lib/ui/match_hud.lua`.

### 3.5 Renderers (the view painted into native `G.*`)

A renderer owns a phase while the server's view says so (`lib/render/screen_areas.lua` is the ONE decision of who answers a site). The
pattern: `*_core.lua` is PURE (view in, ordered ops out); the native half reads the world, executes ops, writes native tables.

- `lib/render/screen_areas.lua` - pure: which render module answers a site, from `S.VIEW` and `S.ONLINE`. `M.active(site)` in the renderer asks it.
- `lib/render/core.lua` + `lib/render/renderer.lua` - the PARKED ROUND: while a blind is active native round logic never runs. Core is pure
  decisions. `renderer.lua` is the slim parent (about 400 lines): it owns the shared state `W`, loads its parts in order, registers their
  resets through ONE `ctx.on_leave`, and installs every add-on (`add_on("play_cards_from_highlighted", ...)`). The parts (each
  `return function(S, F, ctx, M, W)`, header says what it does and must never do):
  - `lib/render/draw_pile.lua` - the draw pile's count (spend / add pool cards, the HUD total, the cards still arriving).
  - `lib/render/hand_cards.lua` - cards of the native hand: build, move, rebuild, convert, `sync_hand` (the only writers of hand identities).
  - `lib/render/deal.lua` - the deal (`stage_row`, `queue_draws`, `deal`) and the cleaned up check after every taken in view.
  - `lib/render/render_state.lua` - the render-only state handlers (`update_draw_to_hand`, `update_selecting_hand`, `update_hand_played`).
  - `lib/render/view_writes.lua` - what a taken-in view writes into native targets (hand total, counters, rows) and the refusal path.
  - `lib/render/round_actions.lua` - the play and discard presses (`press_play`, `press_discard`, `play_accepted`).
  - `lib/render/use_action.lua` - a held consumable's use (`press_use`, exit state, the reply's wait) and `M.retire`.
  - `lib/render/sell_action.lua` - a joker or consumable sold mid-run (`press_sell`, vanilla's `Card:sell_card` exit, the sale gate).
- `lib/render/cleanup.lua` / `lib/render/cleanup_core.lua` - the screen cleanup: when the phase screen area changes between two views, wait for a quiet moment (STATE_COMPLETE, nothing in flight, no mod event, no pack screen, no held action, no event-player stream via `F.stream_showing()`) and re-render each area from the view (core decides, shell runs it each frame from `lib/sync.lua`).
- `lib/render/use_wait.lua` - pure: the one place a use's blocking wait is released once the reply is in.
- `lib/render/play_core.lua` - pure facts of ONE played hand (`play_facts`) and the cut of planned ops by site (`play_segments`,
  `smods_proxy`). Used by `lib/hooks/scoring.lua`.
- `lib/render/effect.lua` - the `effect` game call: one SMODS effect key played with the server's values (used as `DIRECT.effect`).
- `lib/render/blind_core.lua` / `lib/render/blind_select.lua` - blind-select screen: pure animation steps (panels, tags, orbital hand) / native writer.
  `lib/render/run_end.lua` - run-end screens (route decided in `blind_core`).
- `lib/render/roundend_core.lua` / `lib/render/roundend.lua` - round-end and cash-out: which scene (won / saved / lost / win choice /
  match over) / the native writer and the held-card stream.
- `lib/render/rows_core.lua` / `lib/render/rows.lua` - jokers and consumables rows and slot limits: pure planner / the one writer.
- `lib/render/shop_diff.lua` / `lib/render/shop.lua` - shop: pure animation steps of DESTROY/CREATE/MOVE/CHANGE per shelf area / the slim parent
  (about 320 lines: shared state `W`, shelf primitives, the install of every native add-on); vanilla's own `Game:update_shop` is called; every shelf Card is built from the server's row (no native `create_card`). Its parts, loaded in this order:
  - `lib/render/shop_support.lua` - what the shelf and the presses share (event track of a vanilla call, reply adoption + voicing, price ease / refund, counter cues).
  - `lib/render/shop_build.lua` - one shelf card built from one view row (a Card from the row's key; no native create_card runs).
  - `lib/render/shop_shelf.lua` - the shelves kept equal to the view (`sync_shelf`, taking in a view, held-tag claims).
  - `lib/render/shop_visit.lua` - a visit's start and end: the entrance, the reconnect scene, the leave.
  - `lib/render/shop_buy.lua` - the buy, redeem and sell presses.
  - `lib/render/shop_reroll.lua` - the reroll press and the `BB.reroll_*` answers of the lovely reroll patches.
- `lib/render/packs_core.lua` / `lib/render/packs.lua` - booster pack screen: pure `animation_steps_open` / `animation_steps_pick` / `animation_steps_skip` / the slim parent
  (shared state `W`: screen, hold, close in flight; the install of every `BB.pack_*` answer and gate). Its parts, loaded in this order:
  - `lib/render/packs_support.lua` - shared helpers (event helper, ownership answers, the view's current pack item, phase state, marker check, view-follow syncs, refusal popup).
  - `lib/render/packs_build.lua` - one pack card from one PackItem (fresh, dressed at construction) and the create loop's per-slot answer.
  - `lib/render/packs_screen.lua` - the screen's life: open (vanilla `Card:open` fed from the view), close (`end_consumeable` called), reopen, reconnect scene.
  - `lib/render/packs_ops.lua` - the ops of an accepted reply: vanilla's `use_card` called for a pick, the exit chain, `run_ops`, `voice`.
  - `lib/render/packs_press.lua` - the presses: pick a pack card, skip the pack, open a shelf pack.
- `lib/render/pvp_wait_core.lua` / `lib/render/pvp_wait.lua` - the PvP wait while the view is `PVP_PENDING`.
- `lib/render/tags.lua` - held-tag row from `VIEW.heldTags`; owner-independent (every phase has tags).

### 3.6 Presentation (HOW things look, as data)

- `lib/present.lua` - PURE dispatcher. `KIND_FLOW`: ReplayEntry kind -> flow file. `KIND_STYLE`: per-kind look
  (popup type, `juiced`, the `mod` flag and colour). `present.effect_animations(entry, ctx, flows)` picks the flow, calls its `build`, then
  `check_row` vets every row against the closed game call allowlist `ROW_KEYS`. Never touches `G`; no clock.
- `lib/present_style.lua` - the style table: callout / says / create / destroy / use / tag styles, colours, vanilla message words
  (`VANILLA_MESSAGE`), refusal rows, and accessors. Re-exported through `lib/present.lua`, so callers read one `Present` table.
- `lib/calc.lua` - the generic joker `calculate`. Every registered joker carries this ONE function; it decides nothing: it looks up the
  server's entry for (this joker, this context) and returns it in SMODS' return-table shape so vanilla's own context walk voices it.
  Also plays the round-start walk rows (copy, joker cuts, counter, boss disable, hand create) through `F.player.play_flow`.
- `lib/player.lua` + `lib/animation_steps.lua` + `lib/basic_animations.lua` - the event player. `animation steps` (pure, in `animation_steps.lua`): a stream
  (steps entries) + the reply's view + the pre-view -> an ordered list of ops (`p = "text" | "totals" | "walk" | "ease" |
  "materialize" | "dissolve" | "discard" | "restamp" | "level" | ...). `emit` (in `player.lua`) queues each op through its primitive
  `BASIC ANIMATION[op.p]` and ends with ONE drain event that applies the view. `basic_animations.lua` is the G-touching half: row playback (`play_rows`,
 ), card resolution by uid, the create op. `animation_steps.lua` and `basic_animations.lua` are parts of `BB.player`, not modules.
- `lib/active.lua` - which owned jokers are "active" (DNA, Trading Card, ...), decided from the server view only; drives the vanilla shake.
- `lib/effect_animations/*.lua` - the flow files: pure data (seed rows with a `cite = "file:line"` of the vanilla code they copy) plus a `build`.
  `entry.lua` (per-entry popups: chips, mult, xmult, messages, debuff), `money.lua` (DOLLARS), `level.lua`, `create.lua` (CREATE / COPY),
  `eaten.lua` (DESTROY), `use.lua` (consumable use), `conversion.lua` (Tarot conversions), `hand_frame.lua` (hand-text frame of a tag),
  `play.lua` (what the mod still authors of a played hand, plus `rewrite`), `round_end.lua` (held cards at round end),
  `balance.lua` (no rows; vanilla's balance step is called), `asteroid.lua`, and the round-start walk flows `boss_disable.lua`,
  `copy.lua`, `counter.lua`, `hand_create.lua`, `slice.lua` (a joker cutting down another joker). A flow decides nothing at run time and names no item.

### 3.7 F.game_call adapters

`F.game_call` (serverlatro.lua) has one adapter per row type of the closed allowlist (`cest`, `juice_card`, `hand_text`,
`ease_dollars`, `attention_text`, `play_sound`, `event`, `materialize`, ...). Each takes a row, raises `S.PRESENTING` around ONE vanilla
call and decides nothing. The `effect` game call is `lib/render/effect.lua` (via `DIRECT` in `basic_animations.lua`, which also serves as the
fallback when `F.game_call` is absent in a bare spec).

### 3.8 UI (screens and menus; pure builders plus wiring)

- `lib/ui_competitive.lua` - the COMPETITIVE menu controller and overlays, split by job (a plain chunk loaded with `SMODS.load_file`, not
  a `BridgeFiles` module). It is a slim parent: it owns the module table `M` and the shared table `W` and loads its parts in order, each
  `return function(M, W)`. Actions are delegated to the controller in the bootstrap. The parts (each under 600 lines):
  - `lib/ui_comp_core.lua` - lazy lib loaders, the native `kit`, the overlay registry (`open_overlay`), the Enter guard, `M.state`, node helpers.
  - `lib/ui_comp_title.lua` - ruleset notes (RULES), draft-tile names, the title-screen pages (pre-lobby bar, lobby page, roster).
  - `lib/ui_comp_cocktail.lua` - the Cocktail recipe editor.
  - `lib/ui_comp_lobby.lua` - the lobby view and options, avatar pick, `build_menu`, and the lobby deck / stake picker (its saved native state is private).
  - `lib/ui_comp_match_hud.lua` - the match HUD feed, PvP clock row, cancel / forfeit, ante timer, and the away / status / IN_MATCH / reconnect plates.
  - `lib/ui_comp_end.lua` - deck draft, choose-first, the match-end screen, the notice overlay.
  - `lib/ui_comp_demos.lua` - the screenshot entry points (autopilot `menushots` only).
  - `lib/ui_comp_install.lua` - the async hook points and `M.install` (every `G.FUNCS` action of these screens).
  A part never loads another; what crosses parts is a `W` field (a function a later part aliases once at its top) or an `M.*` entry.
  `test/support/ui_comp_src.lua` reads the parent plus its parts as one text for source-scan specs.
- `lib/ui/menus.lua` - pure layout builders (login / lobby / draft / choose-first / match end); a `kit` supplies native constructors.
- `lib/ui/match_hud.lua`, `lib/ui/end_screen.lua`, `lib/ui/blind_card.lua`, `lib/ui/nemesis.lua` - pure builders for the match HUD, the
  match end screen, the PvP blind card and the nemesis blind key.
- `lib/ui/buffer_tag.lua` - the BUFFER button and the buffered tags (only while the server says buffering is allowed).
- `lib/ui/deck_stickers.lua` - the Cocktail's deck-back stickers on the draw pile.
- `lib/ui/esc_menu.lua` - pure plan of the in-match Esc menu (what to cut from the native Options list).
- `lib/ui/order_info.lua` - the "Order Info" tooltip box: which random queue an item draws from and who shares it.
- `lib/ui/stickers.lua` - Balanced sticker + MP credits badge; `lib/ui/joker_badges.lua` - the server numbers under each joker for
  JokerDisplay (`F.joker_badge_values(uid)` is the hook point; never native state).
- `lib/ui/logfeed.lua` - the player-visible problem feed + log overlay; `lib/ui/link_banner.lua` - the RECONNECTING indicator;
  `lib/ui/config_tab.lua` - the Mods > Config tab registry; `lib/ui/compat_notice.lua` - the only place that names incompatible mods;
  `lib/ruleset_notes.lua` - plain-English ruleset notes (data).
- Lab (a dev menu over the server's Lab switch): `lib/ui/lab.lua`, `lib/ui/lab_nodes.lua`, `lib/ui/lab_demo.lua`, `lib/ui/lab_spawn.lua`
  (pure views) and `lib/ui/lab_messages.lua`, `lib/ui/lab_spawn_messages.lua`, `lib/ui/lab_messages_common.lua` (the wiring: G.FUNCS, actions, overlays).

### 3.9 Generated (never edit)

- `generated/content.lua` - jokers, decks, stakes, bundles, generated from the server's content.
- `generated/wire_types.lua` - messages types, action table and the `present` table (from `WireCodegen`); `lib/messages_schema.lua` checks against it.
- `generated/lab_index.lua` (from `tools/gen-lab-index.py`) and `generated/lab_demo.lua` (from the animation gallery) fill from server the Lab.

### 3.10 Lovely patches

`lovely/*.toml`: each patch re-emits a vanilla line behind a marker `BBR_LOVELY["<id>"] = true` and a gate
`if BB and BB.online and BB.online() then ... BB.<site>(...)`. By area: `core.toml` (frame tick, event tag), `round.toml` (round natives:
`round.play_cards`, `round.evaluate_play`, ...), `press.toml` (the play press and its tail), `evalplay.toml` (evaluate_play deciders),
`shop.toml`, `packs.toml`, `rows.toml`, `roundend.toml`, `run.toml`, `hand.toml`, `handstep.toml`, `deck.toml`, `use.toml`, `calc.toml`,
`render.toml`, `menu.toml`, `ui_text.toml`. Steamodded changes are lovely patches too: `smods_utils.toml`, `smods_overrides.toml`, `smods_misc.toml`, `perf.toml`, `to_do.toml` target upstream Steamodded chunks (`=[SMODS _ "src/<file>"]`).

### 3.11 Other directories

`bin/` (OpenSSL and CA bundle for TLS), `assets/`, `test/` (specs; `test/support/` fakes), `serverlatro.json` (SMODS manifest).

## 4. Worked trace: one played hand

Verified by reading the code. "Hop" = one function handing to the next.

1. **Click.** The Play button runs vanilla `G.FUNCS.play_cards_from_highlighted`. `lovely/round.toml` (id `round.play_cards`) re-emitted
   it behind a gate that calls `BB.play_cards_from_highlighted`, which runs the registered add-ons. The renderer registered one:
   `add_on("play_cards_from_highlighted", ...)` in `lib/render/renderer.lua` -> `M.active(...)` (asks `lib/render/screen_areas.lua`)
   -> `press_play(e)` (`lib/render/round_actions.lua`). It refuses while an action is held, maps the highlighted cards to server hand indices
   (`Core.action_indices`, `lib/render/core.lua`), then asks `F.fix_screen_all_gate_async("play", ...)` (`lib/sync.lua`).
2. **Send.** `send()` calls `F.server_play(idx, k, opts)` (`lib/hooks/scoring.lua`) -> `F.action("playHand", ...)`
   (`lib/action.lua`) -> `begin_record`: input locked, `opts.start` runs `press_native` (the renderer calls vanilla's own
   press so cards rise at once; its tail events wait, see step 5), then `F.request` (`lib/transport.lua`) registers `PENDING[seq]`; the
   link machine (`lib/link.lua`) emits a `send` command; `exec` (`lib/transport.lua`) writes the JSON line with `tx`. Nothing is
   scored locally.
3. **Reply.** Each frame `M.tick` -> `poll` reads lines (`deliver_line`) -> `exec` `deliver` calls the action's callback,
   which stores the raw line on the held record. Next frame `lib/action.lua` `step` -> `process` calls `F.parse_reply`
   (`lib/transport.lua`): JSON decoded once, `messages.view_of` (`lib/messages.lua`) builds the view, the `steps` array is kept. Then
   `process` runs the continuation: the closure in `F.server_play` builds `res` (score, view, steps, roundEndReplay) and the renderer's
   closure sets `res.pre_view` and calls `play_accepted(res)` (`lib/render/round_actions.lua`): `S.PENDING_PLAY = res`, the round-end stream is
   staged (`F.render.roundend.stage`), `F.press_landed(res)` (`lib/hooks/scoring.lua`) releases vanilla's latched tail.
4. **Play frame.** Vanilla's queued tail reaches the patched event whose decider is `BB.press_frame` = `M.press_frame`
   (`lib/hooks/scoring.lua`, `lovely/press.toml`), which calls `F.play_accepted_render()` = `play_frame` (scoring.lua). It takes
   `S.PENDING_PLAY`, takes in nothing itself, and animation step lists once: `F.player.animation_steps(stream, view, pre_view)`
   (`lib/player.lua` -> `M.animation_steps`, `lib/animation_steps.lua`).
5. **Dispatch.** For each steps entry whose kind is migrated, `effect_animation_rows` (`lib/animation_steps.lua`) calls `Present.effect_animations`
   (`lib/present.lua`): `flow_of(entry)` reads `KIND_FLOW` (`CHIPS`, `MULT`, `XMULT`, `MESSAGE`, ... -> `"entry"`), loads the flow's
   `build`, passes `kind_style` and `TOTALS_ONLY`; `check_row` vets every row. The planner wraps the rows in ops
   (`p = "totals"` then `p = "text"`, `lib/animation_steps.lua`).
6. **Style lookup.** `lib/effect_animations/entry.lua` `build` (line ~36) asks `data.kind_style(entry.kind)` = `KIND_STYLE[kind]`
   (`lib/present.lua`): `CHIPS = { type = "chips", juiced = true, mod = {...} }`. That row decides the popup type, whether the joker
   juices first and which `*_mod` flag and colour a joker's own reply speaks. Words, colour and pace of free messages come from
   `lib/present_style.lua` (`STYLE.callout`, `MESSAGE_COLOUR`, `message_words`). The output is game call rows such as
   `{ game call = "effect", key = "chips", amount = 30, running = 30, card = anchor, percent = 0, cite = "GO:4010-4014" }`.
7. **Cut and call vanilla.** `M.play_ops` (scoring.lua) rewrites the ops (`lib/effect_animations/play.lua` `rewrite`) and cuts them by site
   (`lib/render/play_core.lua` `play_segments`). `M.native_play` (scoring.lua) arms the facts and calls the GAME'S OWN
   `G.FUNCS.evaluate_play` (lovely `evalplay.toml` answers its deciders from the facts). When the body reaches a site (`press`, the SMODS
   walks, `tail`) the proxy calls `emit_through(site)` -> `pl.emit(seg.ops, { slice = true })` (`lib/player.lua`).
8. **Primitive.** `emit` runs `BASIC ANIMATION[op.p]`: `BASIC ANIMATION.text` / `BASIC ANIMATION.totals` = `play_op(...)` (`lib/basic_animations.lua`) -> `play_rows`
  . A `cest` row resolves the card by uid and calls `game_call_fn("cest")` = `F.game_call.cest` (`serverlatro.lua`), which calls vanilla
   `card_eval_status_text(...)`. An `effect` row calls `DIRECT.effect` (`lib/render/effect.lua`) -> `SMODS.calculate_individual_effect`
   (SMODS `utils.lua`), which writes the readouts and queues the popup. A `hand_text` row calls `update_hand_text`.
9. **Pixels.** Those functions queue events on `G.E_MANAGER`; `emit` tagged them as the player's; the very last `emit({})` queues ONE drain
   event that calls `F.apply_view(S.VIEW)` (`lib/sync.lua`) so the rows, counters and money cleanup to the reply's view after the
   effect animations. `handShown` is sent behind the count-up in a PvP blind.

If anything in steps 4-8 is missing (no presentation table, a player error) the play is refused on screen and in the log; there is
no native scoring fallback.

## 5. Where do I change X

| I want to change | Go to | Notes |
|------------------|-------|-------|
| A joker's popup look (words, colour, shake) | `lib/present.lua` `KIND_STYLE`; `lib/present_style.lua` (`STYLE.callout`, `MESSAGE_COLOUR`, `VANILLA_MESSAGE`) | Never per joker. If the look differs by situation, the server step carries a `style` |
| A new kind of step / a new effect animation | server `ReplayEntry` kind -> `KIND_FLOW` in `lib/present.lua` -> a flow in `lib/effect_animations/` (seed rows with `cite`) -> the planner op in `lib/animation_steps.lua` | `check_row` rejects a field not on `ROW_KEYS`; add a game call only if no existing row can do it (also `F.game_call` in the bootstrap) |
| A shop animation | `lib/render/shop.lua` (shelf, open/close, presses); animation steps in `lib/render/shop_diff.lua`; timing words in `lib/present_style.lua` (`shop_time`, `after_shelf`) | Vanilla's `update_shop` / `create_card_for_shop` are called, not rewritten |
| A pack screen behaviour | `lib/render/packs_core.lua` (decision) then `lib/render/packs.lua` | |
| Money, round-end, cash-out | `lib/render/roundend_core.lua`, `lib/render/roundend.lua`, `lib/effect_animations/money.lua`, `lib/effect_animations/round_end.lua` | |
| A new message field (server -> client) | the server sends it and `generated/wire_types.lua` lists it; copy it in `messages.view_of` (`lib/messages.lua`); read it from `S.VIEW` | Never scrape JSON text; `lib/messages_schema.lua` and a spec catch drift |
| A new action (client -> server) | the server accepts it, then call `F.action("<type>", extra, k, opts)` from a renderer press or hook | One action held at a time; give it `fix the screen after the reply` if native moves first |
| A new state hook point (something the server must drive) | `lib/server_driven.lua` registry; if it is a screen, a render module in `lib/render/` (pure `*_core` + native half) named in `F.RENDER_MODULES` and in `lib/render/screen_areas.lua` | Native is written, never read to decide |
| A lovely patch | `lovely/<area>.toml`; set `BBR_LOVELY["<id>"] = true`; add the id to `lib/lovely_check.lua` `IDS`; the decider is a `BB.<site>` function installed by a module | Read `lovely/README.md` first; Steamodded changes go in `the retired Steamodded fork` instead |
| A native round function gate | `BB.round_add_on(site, fn)` from a module; `BB.PASS` defers to the next add-on | `test/round_order_spec.lua` pins add-on order |
| A menu / overlay / HUD | pure layout in `lib/ui/*.lua`; wiring in the matching `lib/ui_comp_*.lua` part (3.8) or `lib/hooks/match_hud.lua` | UI files take a `kit` of native constructors |
| A lobby / match push | `lib/hooks/match_push.lua` `route_push`; decode in `lib/messages_lobby.lua` | |
| A joker's behaviour | the server only | The mod has one generic `calculate` (`lib/calc.lua`) |
| Connection / retry behaviour | pure decision in `lib/link.lua`, shell in `lib/transport.lua` | |
| Logging | `lib/logcfg.lua` (level), `lib/logfile.lua`, `lib/logship.lua` | |

Before committing a mod change run the checks (luajit load check, `test/load_spec.lua`,
`test/parsers_spec.lua`, plus the specs near your change).

## 6. Known mess (facts, input for cleanup leaves; no code changed)

Files over about 1000 lines and what each mixes (line counts from `wc -l`). `lib/render/renderer.lua`, `shop.lua` and `packs.lua` are already
split by job (section 3), as are `lib/hooks/match.lua` (slim parent plus `match_*.lua` parts) and `lib/ui_competitive.lua` (a slim parent plus the `lib/ui_comp_*.lua` parts, section 3.8); none is listed here:

- `serverlatro.lua` (1324) - the bootstrap plus the `F.game_call` adapters, the lovely self-check, the frame tick, UI wiring and many `--@glue` blocks.
  `F.flows` there lists only three flow files; the rest are loaded as `FLOWS` in `lib/animation_steps.lua` (two places name flow files).
- `lib/transport.lua` (1211) - tuning, connect and auth, TX, RX classification, the async API, login and the session connect.
- `lib/hooks/tags.lua` (1199) and `lib/hooks/blind.lua` (1050) - split out of `lib/hooks/run.lua` "moved verbatim"; each still mixes a press side,
  native switches off and a renderer for its screen. `lib/hooks/scoring.lua` (1085) mixes the press action, money rendering, the play frame, the
  `native_play` proxy and the lovely deciders for press/evaluate/Hook/Tooth.
- Generated files over 1000 lines (`generated/lab_index.lua` 1816, `generated/wire_types.lua` 1434) are exempt by nature.

Near the line: `lib/ui/menus.lua` (992), `lib/animation_steps.lua` (973), `lib/basic_animations.lua` (968), `lib/calc.lua` (945).

Naming overlap worth knowing: both `lib/hooks/` and `lib/render/` own native hook points. The rule today: a render module owns a phase; a hook owns
presses, fingerprints and deciders for lovely patches, plus what the renderer has not absorbed (shop and consumables hooks are "reduced legacy").
`lib/hooks/consumables.lua` and `lib/hooks/shop.lua` say so in their headers. `lib/effect_animations/balance.lua` is a four-line file kept only because the
bootstrap's flow map loads it.
