# Where things live in the mod mod

A plain map of the mod, grouped by what a player sees. Every file under `lib/` is listed at
least once. If you are new, read "How the mod works in one minute" first, then jump to the
screen you care about.

## How the mod works in one minute

- The server runs the whole game: cards, random numbers, scoring, money. The mod never decides
  an outcome.
- You press a button. The mod sends the action to the server (`lib/action.lua`).
- The server answers with a **view**: a plain description of the whole game state right now
  (`lib/messages.lua` reads it, `lib/view_store.lua` keeps it).
- The screen files in `lib/render/` take that view and make Balatro's own screen look like it.
  Balatro's own objects (`G.*`) are only a place to draw into. They are never asked a question
  like "did the boss change?".
- Animations come from a list of **steps** the server sends ("this joker added mult", "this card
  was destroyed"). The files `lib/animation_steps.lua`, `lib/present*.lua`,
  `lib/effect_animations/` and `lib/basic_animations.lua` turn those steps into the game's own
  popups and motion.
- `serverlatro.lua` (next to `lib/`) is only the starting file. It loads everything else.

## Files other people are editing right now

These are named here so the map is complete. Do not change them as part of a docs change.

- `serverlatro.lua` (outside `lib/`): the starting file; loads the libraries and hooks.
- `lib/hooks/scoring.lua`: plays a hand and everything that scores.
- `lib/ui/buffer_tag.lua`: the BUFFER button and the buffered tags.
- `lib/display_bundle_core.lua`: the checks and names for the display bundle (see "Updates").
- `generated/*`: files made by tools. Never edit by hand.
- `test/*`: the test specs.

## Starting up and shared plumbing

- `lib/state.lua`: the one shared table `S` that holds the session state. Everyone reads it live.
- `lib/content_store.lua`: holds the content the server generated (jokers, decks, stakes).
- `lib/joker_spec.lua`: builds the registration table for one server-made joker.
- `lib/server_driven.lua`: registry of which game values the server supplies.
- `lib/lovely_check.lua`: startup check that each lovely patch file really matched the game.
- `lib/gamespeed.lua`: fair-play rule that forces a legal game speed.
- `lib/census.lua`, `lib/census_core.lua`: debugging counters that find what slows a long match.
- `lib/view_store.lua`: the only place that stores the server's current view.
- `lib/sync.lua`: takes in each new view and tells the screen files to update. Runs each frame.

## Logging in and connecting

- `lib/serveraddr.lua`: works out which server to connect to (remote servers always use TLS).
- `lib/transport.lua`: the connection itself: socket, login, reading and sending lines.
- `lib/link.lua`: decides when to ping, when the line is dead and when to reconnect.
- `lib/tls.lua`: the encrypted connection (OpenSSL or libcurl).
- `lib/steam_ticket.lua`: gets the Steam login ticket.
- `lib/resume.lua`: after a crash, reconnects you to your match or solo run.
- `lib/ui/link_banner.lua`: the RECONNECTING banner and its LEAVE button.
- `lib/messages.lua`: reads server lines into the view. Its parts:
  `lib/messages_lobby.lua` (lobby and ruleset messages), `lib/messages_text.lua` (card text
  helpers), `lib/messages_schema.lua` (checks messages against the expected format).
- `lib/action.lua`: sends your actions and holds the step that waits for the reply.
- `lib/fix_screen_all.lua`: decides what to do when the screen and the server disagree about
  where you are in the run.

## The menu and the lobby

- `lib/ui_competitive.lua`: adds the COMPETITIVE button to the main menu and opens the overlay.
- `lib/ui_comp_core.lua`: loaded first; overlay registry and live menu state.
- `lib/ui_comp_install.lua`: defines every button action of the menus.
- `lib/ui_comp_lobby.lua`: the lobby view and the deck and stake picker.
- `lib/ui_comp_title.lua`: title-screen pages and the RULES notes overlay.
- `lib/ui_comp_cocktail.lua`: the Cocktail deck recipe editor.
- `lib/ui_comp_end.lua`: deck draft, choose-first, and match-end overlays.
- `lib/ui_comp_match_hud.lua`: HUD data, clock row, cancel and forfeit buttons, status plates.
- `lib/ui_comp_demos.lua`: screenshot entry points; only exist in the dev autopilot.
- `lib/ui/menus.lua`: builds the menu layouts (login, lobby, draft, choose first).
- `lib/ui/draft.lua`: the deck draft tile row.
- `lib/ui/config_tab.lua`: the settings page (Mods > Serverlatro > Config).
- `lib/ui/compat_notice.lua`: the list of mods that cannot be used in competitive play.
- `lib/ruleset_notes.lua`: plain-English notes on how each ruleset differs from BMP.
- `lib/ui/lab.lua`, `lib/ui/lab_demo.lua`, `lib/ui/lab_nodes.lua`,
  `lib/ui/lab_messages.lua`, `lib/ui/lab_messages_common.lua`: the Lab scenario picker
  (layout, demo list, shared pieces, and the wiring that sends the choice).
- `lib/ui/lab_spawn.lua`, `lib/ui/lab_spawn_messages.lua`: the Lab spawn panel (layout and wiring).
- `lib/hooks/match.lua`: competitive mode; loads the match parts below.
- `lib/hooks/match_lobby.lua`: lobby actions and starting a run from the lobby.
- `lib/hooks/match_actions.lua`: the buttons in the match overlays.
- `lib/hooks/match_push.lua`: routes unprompted server messages in the lobby and match.

## The blind select screen

- `lib/render/blind_select.lua`: draws the blind screen from the server's data.
- `lib/render/blind_core.lua`: the decisions behind it (pure).
- `lib/hooks/blind.lua`: Select press, PvP ready handshake, boss reroll, boss switch-off.
- `lib/ui/blind_card.lua`: the PvP blind card (opponent name, hidden score, READY button).
- `lib/ui/nemesis.lua`: works out the opponent's nemesis blind.
- `lib/hooks/run.lua`: starting and ending a run, the run-start pack, cash out.
- `lib/run_common.lua`: small helpers shared by run, blind, tags and win hooks.
- `lib/hooks/tags.lua`: the Skip Blind press and tag popups.
- `lib/render/tags.lua`: draws the held-tag row.
- `lib/ui/deck_stickers.lua`: Cocktail deck stickers during the run.

## Drawing and playing cards

- `lib/render/renderer.lua`: the in-round screen; the game's own round logic is switched off.
  Its parts:
  - `lib/render/deal.lua`: deals cards to the hand.
  - `lib/render/hand_cards.lua`: builds and moves the cards in your hand.
  - `lib/render/draw_pile.lua`: the draw pile count.
  - `lib/render/render_state.lua`: makes the game's per-frame state handlers display-only.
  - `lib/render/round_actions.lua`: the Play and Discard presses.
  - `lib/render/sell_action.lua`: selling a joker or consumable.
  - `lib/render/use_action.lua`: using a held consumable.
  - `lib/render/view_writes.lua`: writes the server's numbers into the game's display fields.
- `lib/render/core.lua`: the decisions behind the in-round screen (pure).
- `lib/render/selection_key.lua`: one stable key for your selected cards.
- `lib/render/use_wait.lua`: ends the short wait after you use something.
- `lib/hooks/hand.lua`: hand upkeep, drag and sort, discard, deck view.
- `lib/refusals.lua`: the short refusals shown at the press (for example No Space).
- `lib/render/rows.lua`, `lib/render/rows_core.lua`: the joker and consumable rows (draw, and the plan).
- `lib/active.lua`: the small shake of a joker whose next trigger is ready.
- `lib/ui/joker_badges.lua`: the numbers under each joker.

## Scoring animation

- `lib/hooks/scoring.lua`: plays a hand and everything that scores (being edited elsewhere).
- `lib/render/play_core.lua`: facts of the played hand and the steps cut into pieces.
- `lib/render/effect.lua`: plays one chips / mult / money effect with the server's numbers.
- `lib/calc.lua`: the one scoring function every server-made joker carries.
- `lib/player.lua`: runs the animation player in order.
- `lib/animation_steps.lua`: plans the steps (pure). `lib/basic_animations.lua`: plays them.
- `lib/present.lua`: turns one server step into game calls. `lib/present_style.lua`: the
  style table (text, colours, wording).
- `lib/looks_like.lua`: which vanilla joker art a server joker is drawn as.
- `lib/effect_animations/`, one recipe file per kind of step:
  - `lib/effect_animations/entry.lua`: scoring effects.
  - `lib/effect_animations/play.lua`: the played hand.
  - `lib/effect_animations/round_end.lua`: held cards at round end.
  - `lib/effect_animations/money.lua`: money.
  - `lib/effect_animations/level.lua`: Level Up.
  - `lib/effect_animations/hand_frame.lua`: the hand frame for a tag level-up.
  - `lib/effect_animations/create.lua`, `lib/effect_animations/hand_create.lua`,
    `lib/effect_animations/copy.lua`: new or copied cards.
  - `lib/effect_animations/conversion.lua`, `lib/effect_animations/use.lua`: conversions and consumable use.
  - `lib/effect_animations/eaten.lua`, `lib/effect_animations/slice.lua`: a joker eaten or destroyed by another joker.
  - `lib/effect_animations/counter.lua`: hands and discards changes.
  - `lib/effect_animations/boss_disable.lua`: boss switched off.
  - `lib/effect_animations/asteroid.lua`: Asteroid count.
  - `lib/effect_animations/balance.lua`: intentionally empty (the game plays it).
- `lib/ui_anchors.lua`, `lib/ui_anchors_core.lua`: remove boxes attached to a removed object.

## Round end and cash out

- `lib/render/roundend.lua`: draws the round-end and cash-out screen.
- `lib/render/roundend_core.lua`: decides which scene (won, lost, saved, ...) to show.
- `lib/render/run_end.lua`: the win and game-over screens.
- `lib/hooks/win.lua`: the win screen buttons (Endless, New Run).
- `lib/render/cleanup.lua`, `lib/render/cleanup_core.lua`: tidy leftovers at calm moments.
- `lib/render/screen_areas.lua`: decides which render file owns the screen right now.

## The shop

- `lib/render/shop.lua`: draws the shop. Its parts:
  - `lib/render/shop_visit.lua`: arriving, leaving, rebuilding after a reconnect.
  - `lib/render/shop_shelf.lua`: keeps the shelves equal to the server's data.
  - `lib/render/shop_build.lua`: builds one shelf card.
  - `lib/render/shop_buy.lua`: buy, redeem and sell presses.
  - `lib/render/shop_reroll.lua`: the reroll press.
  - `lib/render/shop_support.lua`: shared helpers.
  - `lib/render/shop_diff.lua`: plans what changes on a shelf (pure).
- `lib/hooks/shop.lua`: shop helpers and a small sell fallback.

## Packs and consumables

- `lib/render/packs.lua`: draws the booster pack screen. Its parts:
  - `lib/render/packs_screen.lua`: open, close, reopen, rebuild.
  - `lib/render/packs_press.lua`: pick, skip, open.
  - `lib/render/packs_ops.lua`: runs the steps of an accepted pick or skip.
  - `lib/render/packs_build.lua`: builds one pack card.
  - `lib/render/packs_support.lua`: shared helpers.
  - `lib/render/packs_core.lua`: decides what to build and do (pure).
- `lib/hooks/consumables.lua`: using consumables, joker order, hand levels.
- `lib/ui/stickers.lua`: Balanced and Multiplayer badges on cards.
- `lib/ui/order_info.lua`: the Order Info box on tooltips.

## PvP match screens

- `lib/hooks/match.lua` and its parts (`match_lobby`, `match_actions`, `match_push` above, plus):
  - `lib/hooks/match_clock.lua`: the clocks, the countdown, the reconnect grace period.
  - `lib/hooks/match_end.lua`: how a match ends or is cancelled; the Esc menu hook.
  - `lib/hooks/match_hud.lua`: puts the HUD into the game.
- `lib/ui/match_hud.lua`: builds the HUD pieces (lives, timer, enemy location).
- `lib/ui/end_screen.lua`: the match end screen layout.
- `lib/ui/esc_menu.lua`: the shortened Esc menu during a match.
- `lib/render/pvp_wait.lua`, `lib/render/pvp_wait_core.lua`: the wait while your opponent finishes.

## Logs

- `lib/logcfg.lua`: how much to log, and hiding secrets.
- `lib/logdir.lua`: which folder the logs go in.
- `lib/logfile.lua`: the file writer (buffered).
- `lib/logship.lua`, `lib/logship_core.lua`: send log lines to the server in batches.
- `lib/ui/logfeed.lua`: the on-screen message list (problems in red, notices in white).
- Files land in `build/` at the repo root: `competitive-balatro.info.log` (what happened) and
  `competitive-balatro.debug.log` (everything, including raw messages).

## Updates, display text and other mods

- `lib/updater.lua`, `lib/updater_core.lua`: the self-updater (effects, and decisions).
- `lib/display_cache.lua`: downloads and caches the display bundle.
- `lib/display_bundle_core.lua`: checks and names for that bundle (being edited elsewhere).
- `lib/compat/jokerdisplay.lua`, `lib/compat/texcompat.lua`: decisions for JokerDisplay and
  texture-pack mods.
- `lib/hooks/compat.lua`: applies the texture and Blueprint compatibility.

## Glossary (words that stay in code names)

- **view**: the server's description of the whole game state right now. `S.VIEW` holds the latest.
- **step**: one thing that happened, in order, such as "mult added" or "card destroyed". The
  server sends a list of them.
- **pure file**: a file that only does calculation. Data in, data out. It never touches the game,
  the network or the clock, so a test can run it alone.
- **shell**: the part that does the effects (draws, sends, writes files) using a pure file's answer.
- **hook**: our code placed around or inside one of Balatro's own functions.
- **add-on**: a hook installed once at frame 200, when the game is ready.
- **lovely patch**: a text patch (`lovely/*.toml`) that edits Balatro's code as it loads, usually
  to switch off a decision the server owns.
- **module**: a file shaped as `return function(S, F, ctx) ... return M end`.
- **part**: a file loaded by a bigger file, not a module of its own (for example `shop_buy.lua`).
- **S, F, ctx**: S is the shared state table, F is the table of shared functions, ctx is the
  loader kit (logging, loading libraries, reset on leave).
- **frame 200**: the moment the game is ready and hooks are installed.
- **push**: a message the server sends without being asked (lobby changes, clocks).
- **reply**: the server's answer to one of your actions.
- **uid**: the server's stable id for one card, used to match cards (never screen position).
- **fill from server**: write the server's value into a game table so the game draws it.
- **render target**: a game table we only write to. We never read it to decide anything.
- **j_srv_**: the prefix of every server-made joker key.
- **BMP**: the Balatro Multiplayer mod we match for look and rules.
- **Cocktail**: a deck made by mixing several decks.
- **Lab**: the test menu that spawns anything and sets up scenarios.
