# Lovely patches (mod)

## Where a change goes (decision 2026-11-23)

| What you change | How |
|-----------------|-----|
| **Vanilla Balatro code** (`card.lua`, `functions/*.lua`, ...) | a lovely patch in this directory |
| **Steamodded (SMODS) code** | a lovely patch whose target is the SMODS chunk (`=[SMODS _ "src/<file>"]`) on UPSTREAM Steamodded (`smods_utils.toml`, `smods_overrides.toml`, `smods_misc.toml`, `perf.toml`, `to_do.toml`); `test/smods_utils_spec.lua`, `test/smods_overrides_spec.lua` and `test/lovely_patches_spec.lua` guard them. Never edit Steamodded itself |
| **Our own UI / modules** (`tools/serverlatro`) | plain Lua |

Steamodded itself is not shipped or edited: players run plain upstream Steamodded (the installers fetch 26.1002.0, pinned by sha256), and that
tag is the only version we patch against. The mod shows a red plate at startup when the loaded Steamodded is older than
`lib/lovely_check.lua` `REQUIRED_FORK` or still carries the retired fork marker. `core.toml` ships the mod's foundation: `core.tick` (the frame tick, `BB.tick(self, self.real_dt)` on its own line in `Game:update`, directly before the event manager call) and
`core.event_tag` (`BB.tag_event(event)` at the top of `EventManager:add_event`); both only call into the global `BB` table the bootstrap
defines, and the mod fails closed (log + red plate, not driven by the tick) when either marker is missing (the event tag at load, the tick after the first frames). The first SMODS patch,
`match_hud.no_blind_badge`, is a lovely patch on upstream `src/ui.lua` (`smods_misc.toml`). The headless harness applies these same files to the
vanilla chunks it loads (`tools/headless/lib/lovely_apply.lua`).

`round.toml` (x106 lovely-w1) gates the native ROUND functions the mod used to wrap from Lua: `Game:update_draw_to_hand`,
`CardArea:parse_highlighted`, `CardArea:shuffle`, `play_sound`, `G.FUNCS.discard_cards_from_highlighted`,
`G.FUNCS.play_cards_from_highlighted` and `G.FUNCS.evaluate_play` (ids `round.update_draw_to_hand`, `round.parse_highlighted`,
`round.shuffle`, `round.play_sound`, `round.discard_cards`, `round.play_cards`, `round.evaluate_play`; all in `lib/lovely_check.lua`
`IDS`, not `CORE_IDS`). Pattern: each patch is position `at` on the definition line and re-emits it behind the marker lines and one gate,
`if BB and BB.online and BB.online() then local r = BB.<site>(BB.NATIVE.<site> or BB.own("<site>", debug.getinfo(1, "f").func), <args>); if r ~= BB.PASS then return r end end`
(`at`, not `after`, so the marker runs at chunk load). `BB.<site>` (serverlatro.lua) runs the ADD-ONS the modules registered with
`BB.round_add_on(site, fn)` (hand.lua, scoring.lua, render/renderer.lua; the last registered is outermost, as the wraps were). A add-on is
`fn(native_run, ...)`: `BB.PASS` defers to the next inner add-on and finally to the native body; any other result (nil too) replaces the native;
`native_run(...)` runs the native body from inside a add-on (xpcall + debug.traceback: an error reaches the caller with the native frames in its message, the re-entry guard released first; the gate does not re-enter while it runs). `BB.NATIVE` caches the patched function (getinfo runs on the first call only) and the PASS path allocates nothing. `play_sound`'s gate sits inside SMODS's own Lua play_sound wrapper (smods src/game_object.lua:708-736): a sound SMODS replaces or stops reaches or skips `F.sound_gate` after SMODS decided. Before frame 200 no add-on exists, so
every site passes. `test/bb_round_spec.lua` compiles each payload and pins the gate (inert unplayed, add-on, pass, replace, order, errors); the
headless run fails when a round.* marker is missing after `require main`.

x106 pvp-hudpop adds `round.ease_round` (global `ease_round`, common_events.lua:224): in a match the Timer cell replaces the Round cell, so the
`ease_round` add-on in `lib/hooks/match_hud.lua` answers with the counter and the two sounds only (BMP 0.5.5 ui/game/round.lua:36-51), no "+1" popup.

x106 lovely-w1b adds six more round natives to `round.toml`: `Game:update_selecting_hand`, `Game:update_hand_played`,
`G.FUNCS.draw_from_deck_to_hand`, `check_for_unlock`, `G.FUNCS.can_play` and `G.FUNCS.can_discard` (ids `round.update_selecting_hand`,
`round.update_hand_played`, `round.draw_from_deck_to_hand`, `round.check_for_unlock`, `round.can_play`, `round.can_discard`; in `IDS`, not
`CORE_IDS`). No Lua assignment to any of them remains in the mod (`test/round_order_spec.lua` pins that and the add-on order per site).
`round.update_selecting_hand` also has an `elseif` idle branch
(`BB.idle_add_on`): match.lua's latched-blind-end retry ran while NOT online in the old wrap, so it runs there too, and only there.

x106 lovely-w3 adds `shop.toml`: the fourteen native SHOP functions `lib/hooks/shop.lua` used to wrap from Lua, `calculate_reroll_cost`,
`G.FUNCS.can_buy_and_use`, `can_reroll`, `can_buy`, `can_redeem`, `can_open`, `can_sell_card`, `Game:update_shop`, `create_card_for_shop`,
`G.FUNCS.buy_from_shop`, `reroll_shop`, `toggle_shop`, `sell_card` and `Card:apply_to_run` (ids `shop.<name>`; in `IDS`, not `CORE_IDS`).
Same gate, same `BB.round_add_on` / `native_run` machinery as round.toml; the add-ons live in shop.lua. Every old wrap did nothing while NOT
online, so every gate is plain (no `elseif`). The
`can_*` callbacks run per frame per button: the PASS path allocates nothing (`test/bb_round_spec.lua` GC-delta loop covers every shop site).
No Lua assignment to any of them remains in the mod.

x106 anim-redeem adds two BODY gates on `Card:redeem` (ids `shop.redeem`, `shop.redeem_used_vouchers`; the second is a `RUNTIME_ID`). They
call no `BB.<site>`: the renderer's redeem press CALLS vanilla `Card:redeem` for its whole show, and while `BB.online()` the patches switch
off its deciders in place (the profile writes and the `buying_card` joker context are shadowed by no-ops, the `used_vouchers` write is
skipped; `apply_to_run` already has its gate). `test/redeem_gate_spec.lua` runs the patched function from the real source both ways.
A voucher redeem press (`BB.redeem_scope`, `Animation steps.render_scope`) runs vanilla's own `Card:apply_to_run` body with its deciders shadowed (the `G.GAME` numbers, queued events, `G.hand:change_size`, `check_for_unlock`): the copy, the flip and the hands / discards / ante HUD cues play on vanilla's effect animation, the values come from the view. `test/redeem_scope_spec.lua` runs every generated voucher through it.

x106 shop-buy does the same for the shop BUY: the renderer's joker / consumable / playing-card buy CALLS vanilla `G.FUNCS.buy_from_shop` (the
`shop.buy_from_shop` header gate answers `BB.PASS` for that re-entry). While online its header shadows `inc_career_stat`, `eval_card`,
`playing_card_joker_effects` and `SMODS.calculate_context` / `trigger_effects` (`BB.OFF`, `BB.quiet_smods`, built once, so the gate allocates
nothing), and six single-line body gates (`shop.buy_space`, `buy_add_to_deck`, `buy_playing_card_id`, `buy_playing_cards`,
`buy_jokers_purchased`, `buy_inflation`; all `RUNTIME_ID`s) switch off the space check, the playing-card id / `G.playing_cards`,
the jokers_purchased tally and the inflation counter. `buy_add_to_deck` sits inside `Card:add_to_deck` (card.lua), not in `buy_from_shop`:
vanilla's call RUNS for a card being bought (its `discover_card` and the blocking events it queues are vanilla's frames), and only the
deciders after them (center callback, hand size / discards, Credit Card, Chicot, Oops, To the Moon, set_blind, the card_added context) return
early for a `slatro_buying` card while online. Left native (not uniquely patchable, display-only): the `G.playing_card` counter bump
(2 matching lines) and the `cards_purchased.amt` tally (3). Buy and Use stays the renderer's own beat (it calls `use_card`).
`test/buy_gate_spec.lua` runs the patched function from the post-SMODS dump both ways.

x106 lovely-w2 adds `roundend.toml`: the seven native ROUND-END functions the run / scoring / consumables modules used to wrap from Lua,
`G.FUNCS.cash_out`, `Game:update_new_round`, `G.FUNCS.evaluate_round`, `add_round_eval_row`, `G.FUNCS.draw_from_hand_to_discard`,
`end_round` and `Card:get_end_of_round_effect` (ids `roundend.<name>`; in `IDS`). `Card:calculate_seal` is SMODS-defined, so its gate is a
SMODS-chunk patch (`smods_overrides.toml`), not a game-file patch. `add_round_eval_row` has its own gate and add-on instead
of the old temporary global swap: the evaluate_round add-on sets a module-local capture around its `native_run`, the row add-on consults it,
and `emit_native_row` re-enters the gated global so the native body renders the row.
ORDER: SMODS `compact_cashout.toml` inserts `total_cashout_rows = 0` after evaluate_round's header; our gate (priority
1000, applied after SMODS) precedes it, pinned in `test/lovely_patches_spec.lua` (`SMODS_AFTER`). BMP's `end_round.toml` regex still matches
through our gate (the gate has no `func = function()`). The PASS paths of `get_end_of_round_effect` and `calculate_seal` allocate nothing
(`bb_round_spec` GC-delta loops). No Lua assignment to any of them remains in the mod.

x106 lovely-w4 adds `packs.toml`: the nine PACK / CONSUMABLE natives `lib/hooks/consumables.lua` (and the renderer) wrapped
from Lua, `G.FUNCS.use_card`, `can_skip_booster`, `can_select_card`, `can_use_consumeable`, `skip_booster`, `create_card`, `Card:open`,
`Card:set_seal` and `Card:update` (ids `packs.<name>`; in `IDS`). `Card:set_edition` and the `SMODS.Booster` `update_pack` default are
SMODS-defined: SMODS-chunk patches (smods_*.toml), same `BB.<site>` handlers. ONE gate and ONE handler per native: `use_card` has two add-ons
(the renderer's mid-blind press_use, registered last = outermost, then consumables.lua's); the three `can_*` callbacks share one add-on shape.
`create_card`'s add-on answers only for `area == G.pack_cards`, else `BB.PASS`.
x106 pack-hook point: the mod CALLS vanilla `use_card` for a pack pick and a shelf pack's open (`e.config.slatro_pack_call`); its deciders
(career stats, SMODS context, `check_use`, `add_to_deck`, `playing_card_joker_effects` and the playing-card id / G.playing_cards lines, the consumable effect, `Card:open`, the choices counter, the tail's view sync, the
close) are gated by `packs.use_*` (`BB.pack_use/open/tail/close`, lib/render/packs.lua). `test/use_card_gate_spec.lua` pins every match
count against vanilla and the post-SMODS dump.
ORDER: SMODS `enhancement.toml` (-10) inserts `SMODS.enh_cache:write(self, nil)` after `Card:set_seal`'s header; our gate
(1000) precedes it, pinned in `test/lovely_patches_spec.lua` with SMODS's real pattern. `Card:update`, `set_seal`, `create_card` and the
`can_*` callbacks run per card / per frame: the PASS path allocates nothing (`bb_round_spec` GC loop). No Lua assignment to any of them remains
in the mod.

x106 lovely-w5a adds `run.toml`: ten RUN / BLIND-LIFECYCLE natives `lib/hooks/run.lua` (and `hand.lua`) wrapped from Lua,
`reroll_boss_button`, `create_UIBox_blind_choice`, `select_blind`, `skip_blind`, `win_game`, `exit_overlay_menu`,
`notify_then_setup_run`, `Game:update_blind_select`, `get_blind_amount` and `reroll_boss` (ids `run.<name>`; in `IDS`). Seven are SMODS-defined
and are SMODS-chunk patches (smods_*.toml): `ease_ante`, `add_tag`, `get_new_boss`, `Tag:apply_to_run`, `G.UIDEF.view_deck`,
`G.FUNCS.blind_chip_UI_scale`, `Game:start_run`, same `BB.<site>` handlers. Two gate shapes (ONLINE for `reroll_boss_button` / `win_game`,
OPEN for the rest, whose old wrap acted while not online); the add-on keeps the old wrap's own mode check. `Game:start_run` is an SMODS-chunk gate on
purpose: SMODS wraps it, and the old Lua wrap ran OUTSIDE that wrapper, so the mod's post-logic ran after SMODS's tail (score display
queue reset, refresh event); the gate is the first statement of SMODS's function, so the add-on's native_run is the whole SMODS body and
the order is unchanged (`update_taken_deck_start_spec` and `smods_utils_spec` pin it). ORDER: SMODS `stake.toml` / `tag.toml` insert after the
`get_blind_amount` / `reroll_boss` headers; our gate precedes both (pinned in `test/lovely_patches_spec.lua` against SMODS's real patches;
BMP's `view_deck.toml` patches a reference, not a header, also pinned). `blind_chip_UI_scale`, `reroll_boss_button` and `update_blind_select`
run per frame: the PASS path allocates nothing (`bb_round_spec` GC loop). `Blind:set_blind`'s boss.disabled wrap stays Lua.

## Lovely patches

The mod changes native Balatro behaviour with **lovely patches** (lovely-injector), not runtime Lua wraps or per-instance
switches off. A patch removes the native decision at the source; a wrap leaves it running and undoes it afterwards (the symptom-patching the
`native-state rule` forbids). House style reference: BMP 1.0.6, `lovely/*.toml`.

Semantics verified 2026-11-23 against lovely-injector (github.com/ethangreen-dev/lovely-injector): README
https://github.com/ethangreen-dev/lovely-injector/blob/master/README.md (patch file layout, `[manifest]`, `[[patches]]` /
`[patches.pattern]`, `match_indent`, `times`, targets) and the matcher source
https://github.com/ethangreen-dev/lovely-injector/blob/master/crates/lovely-core/src/patch/pattern.rs (pattern lines are trimmed; `*`
= any run, `?` = one character; windows never overlap; `at` replaces the matched lines).

## Where lovely looks

`<mod folder>/lovely/*.toml` (or one `<mod folder>/lovely.toml`). The mod folder here is `Serverlatro/` (zip) = `tools/serverlatro`
(dev junction), so these files ship as `Serverlatro/lovely/*.toml`. `packageBridge` includes the directory; `verifyBridgePackage`
fails when the zip has no `lovely/*.toml` or a file without `[manifest]`. Lovely applies patches in `priority` order (ascending); ours are
`priority = 1000`, after SMODS' own patches. Lovely writes the patched sources and its log to `<Mods>/lovely/dump` and `<Mods>/lovely/log`
(a patch that matched nothing is a WARN there, nothing more; the startup self-check below makes it loud).

Targets: a vanilla file is its path (`card.lua`, `functions/UI_definitions.lua`). An SMODS file (`=[SMODS _ "src/ui.lua"]`) is NOT a valid
target when it is a chunk of upstream Steamodded (`smods_*.toml`, `perf.toml`, `to_do.toml`); never a game-file path.

## Conventions

- **One file per native owner area**, named after the `lib/hooks/<owner>.lua` module that would otherwise hold the wrap
  (`scoring.toml` <-> `lib/hooks/scoring.lua`, `shop.toml`, ...). Each file starts with `[manifest]` (`version`,
  `priority`) and a header comment naming its owner.
- **Pattern patches only** (`[patches.pattern]`). `regex`, `copy` and `module` patches are rejected by the gate until it can check them.
  Always write `match_indent` (lovely has no default) and `times` (the gate pins the exact match count). Prefer a multi-line pattern that
  anchors the edited line to the function it lives in, so a moved line fails the gate instead of matching somewhere else.
- **Patch id** = the patch's `name = "<owner>.<what>"` (e.g. `shop.no_native_reroll`). Unique, lower snake case, prefix = the file name.
- **Marker rule.** The payload sets `BBR_LOVELY["<id>"] = true` (after `BBR_LOVELY = BBR_LOVELY or {}`) and the patch uses position `at` or
  `before`, so the marker runs when the patched file loads. Chunk-scope markers touch nothing but that global table, never `G`.
- **Register the id** in `lib/lovely_check.lua` `IDS`. At frame 200 (`install_hooks`) `F.lovely_selfcheck` compares the live table with
  that list; a missing id is logged (`LOVELY PATCH NOT APPLIED: ...`) and shown as a red plate. The spec pins `IDS` equal to the patches'
  names, so the two cannot drift.
- **Decisions in a patch use server truth or a static key only** (e.g. the blind key `bl_bbr_nemesis`), never other native state.
- **A wrap is still allowed only** when a patch cannot express it: replacing a function the game builds at runtime from data (no source
  line to anchor), or wrapping an SMODS entry point whose body is generated. State the reason in the wrap's comment and keep it `--@wrap`.
  Everything else (switching off a native branch, skipping a native effect, a native flag) is a patch.

## The gate

```
cd tools/serverlatro
luajit test/lovely_patches_spec.lua
```

Parses every `lovely/*.toml`, checks the house rules above, matches each patch against its target with lovely's rule (exactly `times`
times, applies it and confirms the patched file still compiles, rejects any `=[SMODS ...]` target, and pins `IDS`. ServerDriven (read-only):
`BALATRO_SRC` (default `D:/BalatroMod/Balatro`). A missing dir prints `SKIP` and exits 0; the parse and pin rows still run. Re-run it after
every Balatro update: a patch whose line moved fails here, not in a match. The SMODS-chunk patches have their own gates: `smods_utils_spec`, `smods_overrides_spec`, `smods_misc_spec`.

The patched file is checked as one file; patches from other mods (SMODS' own `lovely/*.toml` run before ours at priority < 1000) that edit
the same lines are not modelled.

x106 lovely-w5b adds `menu.toml`: the MENU / RUN-SETUP natives `lib/hooks/match.lua`, `lib/player.lua` and `lib/ui_competitive.lua` wrapped from Lua.
Eight header gates (ids = `menu.` + the dispatcher site name: `start_setup_run`, `can_start_run`, `funcs_start_run`, `go_to_menu`, `back_init`,
`back_change_to`, `back_get_name`, `back_generate_UI`) and two body patches (`menu.options_menu`, `menu.main_menu_buttons`) that call `BB.options_menu(t)` /
`BB.main_menu_buttons(t)` just before the builder's `return t` (an in-place edit of the same table; no add-on, the handler is set at install). NO gate
checks `BB.online()`: these natives run before a session goes online, and the add-ons answer `BB.PASS` until frame 200 (the old wraps' timing). The
two body markers sit inside the builders, so they are set when a builder first runs (`lovely_check.RUNTIME_IDS`: not required by the frame-200
selfcheck; a DEFERRED check, `lovely_check.runtime_missing` driven by the frame hook, reports a miss through the same selfcheck log line once the
main menu exists / after the first Options build; the headless `menu` scenario and `lovely_patches_spec` pin them too). ORDER: SMODS `back.toml` /
`menu.toml` insert BELOW our headers (pinned with SMODS's real patterns).

x106 ns-challenge-start adds `menu.run_setup` to `menu.toml`: a header gate on `G.UIDEF.run_setup(from_game_over)` (UI_definitions.lua), the ONE place the
run setup screen (New Run / Continue / Challenges) is built, so every opener (Competitive > Solo Run, the Lab pick, in-run Options > New Run, the win and
game-over New Run) is covered. The gate asks the plain handler `BB.run_setup(from_game_over)`: nil = native's screen (offline, always), a definition = the
New Run tab only (`lib/hooks/run.lua` `M.run_setup_new_run_only`; challenges and saved runs are not supported in server runs). Chunk-level marker, required at frame 200.

x106 ns-start-wipe-hold adds `menu.wipe_hold` to `menu.toml`, the first patch on `engine/particles.lua`: a gate before the particle loop of
`Particles:move`. Vanilla's screen-wipe curtain is one particle (wipe_on: `max = 1`, lifespan 1.7 s) that grows to its fullest at half its life, shrinks
away, and is replaced by a new one: nothing in vanilla waits long enough to show it, but the held start_run event (`menu.start_run_hold`) did (a bare black
screen, then a second wipe). The gate asks `BB.wipe_step(self, dt)` for the wipe's own particle system only (`self == G.screenwipe.children.particles`):
vanilla's dt, or a smaller one (0 once the curtain is at its fullest) while the start hold lasts (`lib/hooks/run.lua` `M.wipe_step`; same hold, caps and
clock as the event). The reply, any answer or the cap hands vanilla's own dt back, and vanilla's wipe-off plays once from the full curtain. The marker sits
inside the gate (RUNTIME_IDS, set the first frame a wipe is up). The pinned post-SMODS dump carries no `engine/particles.lua` (nothing patches it), so
`test/start_wipe_hold_spec.lua` reads the game's own file (`D:/BalatroMod/Balatro/engine/particles.lua`) and runs the real `Particles:move` / `:update`.

`menu.wipe_off_fade`, `menu.wipe_off_text` and `menu.wipe_off_remove` make each step `G.FUNCS.wipe_off` queues do nothing when `G.screenwipe` is
already gone. A refused run start goes to the menu from inside its own start_run event, so two wipe_offs were queued over one wipe and the second
crashed the game. Markers inside the steps (RUNTIME_IDS).

LOADING BMP NEXT TO SERVERLATRO IS UNSUPPORTED. The srv play profile ships no BMP; `dump-pinned-mp106` (the dump with BMP 1.0.6 loaded) is used only
to pin that these patterns still match. The real hazard if both are loaded: BMP wraps these natives from Lua and its wrapper is now OUTERMOST (our
gate sits in the native, innermost; the old Lua wraps were outermost), so a BMP branch that does not call the original never reaches our add-on.
Concretely `bmp-1.0.6-BalatroMultiplayerPvP/lib/practice_mode.lua:182-191` makes `G.FUNCS.start_setup_run` return `PVP._start_practice` when
`setup_ruleset` is stale, so the deck picker's SELECT would start a BMP Practice run instead of ours. The other BMP wrappers that skip or wrap the
original: MPAPI `api/matchmaking/queue_guard.lua:45` (`start_run`), MPAPI `api/playback/driver.lua:578` (`go_to_menu`), PvP
`lib/playback_launch.lua:126` (`go_to_menu`), PvP `objects/decks/ZZ_cocktail.lua:241` (`Back:change_to`). `G.UIDEF.stake_option` is
SMODS-defined and stays a Lua wrap (an SMODS-chunk matter). No Lua assignment to any other native of this file remains in the mod.

x106 p6-fu adds `rows.toml`: ONE mid-function gate (id `rows.acorn_flip`) around the Amber Acorn flip + shuffle block of `Blind:set_blind` (blind.lua:191-204). Vanilla flips every joker and shuffles the row three times with pseudoseed; the server owns the row order and which jokers are face down, and `lib/render/rows.lua` is the one writer of both, so the native decision is switched off at its source (it was undone afterwards by `unflip_jokers` and timers, the symptom patch this replaces). The patch is `at` over the whole 14-line block and re-emits it verbatim inside `if not (BB and BB.online and BB.online() and BB.acorn_flip(nil, self) ~= BB.PASS) then ... end`: a pattern that matches proves the copy equals the native text, and `test/lovely_patches_spec.lua` pins it in vanilla and both post-SMODS dumps (the branch is `if` in vanilla and `elseif` after SMODS; the block inside is spelled the same way). `BB.acorn_flip` is a dispatcher site with no native to re-enter (so it is called `(nil, blind)`); `rows.lua` registers the one add-on, answering `true` while it owns the jokers row; with no add-on (not online) it PASSes and the native block runs. The marker sits inside the `set_blind` body and is set only when an Amber Acorn blind with jokers is set (not on reset), so `rows.acorn_flip` is in `lovely_check.RUNTIME_IDS` (the frame-200 selfcheck does not require it; the spec and the headless `rows_acorn` scenario do).

x106 ns-shuffles-off adds `shuffle.toml`: ONE line gate (id `shuffle.roll`) on the roll inside `CardArea:shuffle` (cardarea.lua:613-616), `pseudoshuffle(self.cards, pseudoseed(_seed or 'shuffle'))`, replaced by `if not (BB and BB.shuffle_off and BB.shuffle_off(self)) then <the same line> end`. `set_ranks` and the rest of the function stay native. `BB.shuffle_off(area)` is a plain handler (`BB.shuffle_off = M.shuffle_off` in `lib/render/rows.lua` `install`, no dispatcher, no native to re-enter): while `S.ONLINE` holds it answers true for the draw pile (no roll, the order is the server's deal), and for every other area, so the roll cannot run for any caller; only the joker row (the Amber Acorn beats) is rearranged, the identity-free stand-ins by a fixed move of the last card to the front, no game stream, and every other area keeps the order it has; not live it is false for every area, so the line is vanilla's own. The callers (the cash-out `G.deck:shuffle('cashout'..ante)` at button_callbacks.lua:2918, the three Acorn beats at blind.lua:227-231) keep their sounds, delays and events untouched. The marker sits in the function body, so `shuffle.roll` is a RUNTIME_ID (`lib/lovely_check.lua`); `test/lovely_patches_spec.lua` pins the anchor once in vanilla, the post-SMODS dump and both BMP dumps, and `test/shuffles_off_spec.lua` counts `pseudoseed` / `pseudoshuffle` calls (none live, both offline). The per-site gates over the same call that the live test now covers (`round.shuffle`, the renderer's `shuffle` add-on) are removable by their owners. `run.start_shuffle` stays: it covers Game:start_run in a solo competitive run while COMPETITIVE is true but RUN_LIVE and ONLINE are still false (lib/hooks/run.lua), a moment `shuffle.roll`'s live test does not cover.

x106 ns-unlock-toast (`round.check_for_unlock`, `round.toml`): the gate asks `BB.session()` (connected, a competitive run, or a joined lobby), not `BB.online()`. `S.ONLINE` is still false from the lobby until the first blind-select press, and in that window vanilla's `check_for_unlock` ran: View Deck's stand-in cards were removed with `area = G.deck`, `CardArea:remove_card` on the real pile asked for `check_for_unlock{modify_deck}`, which counted the mod's 52 placeholder pile cards (all Spades) and unlocked a joker with a "Joker Unlocked!" toast. A server session now never reaches vanilla's check (the renderer's add-on answers nothing); offline is vanilla's. `lib/hooks/hand.lua` also clears a stand-in's `area` before `Card:remove`, so no stand-in is ever routed through the real draw pile. Pinned by `test/no_unlock_online_spec.lua`.

x106 no-profile-writes adds `profile.toml`: a server run never writes the player's local Balatro profile (career stats, high scores, hand / joker / deck / consumable / voucher usage, win and loss stickers, unlocks, discoveries, achievements, the progress file). Each write is switched off at its LEAF, never undone after, and keyed to `BB.server_run()` (the run mode, true from the moment the run is armed), never to `BB.online()` / `BB.session()` (the window class the unlock toast came from). Header gates (chunk-level ids, `function X(...)` then `if BB and BB.server_run and BB.server_run() then return end`): `inc_career_stat`, `set_joker_usage` / `_win` / `_loss`, `set_deck_usage` / `_loss`, `set_challenge_unlock`, `set_voucher_usage`, `set_profile_progress`, `unlock_card`, `unlock_achievement`, `discover_card`, `Game:save_progress`. Body gates (RUNTIME_IDS): the profile half of `set_hand_usage`, `check_and_set_high_score` and `set_consumeable_usage` (the run's own half, `G.GAME.hand_usage`, the round's best hand, `G.GAME.consumeable_usage`, stays), the three `set_discover_tallies` writes (its `G.DISCOVER_TALLIES` stays), and single statements in `win_game` (challenge done, stake unlock), `end_round` (streak resets) and `evaluate_round` (interest streak), `start_setup_run` and `Controller:key_hold_update` (streak reset). `set_deck_win` is the one leaf Steamodded redefines in Lua (upstream Steamodded src/overrides.lua), so its only caller in `win_game` is gated instead (`profile.deck_win_call`). Left alone on purpose: `G:save_settings` (rewrites the profile as it is), the deck / stake picker's MEMORY row, main-menu profile pages, boot-time loading, the in-memory NEW-badge flags (set in memory only, and not saved during the server run: `set_profile_progress` and `Game:save_progress` return at the top while it lasts). The old online-keyed gates that duplicated these leaf gates are deleted (`run.game_over_stats` / `_deck_loss` / `_joker_loss` and the `inc_career_stat` shadows in `shop.buy_from_shop`, `shop.reroll_shop`, `shop.redeem`, `packs.use_card`, `press.shadow`); `roundend.er_stats_*` stays, because that block also skips the run-local `G.GAME` end-of-round stats. The run select page of the retired fork (`src/utils/run_select.lua`, fork revision 18) leaves the win streak alone in a server run too; `test/no_profile_write_spec.lua` scans `../the retired fork/src` with its own OFFLINE rows. `test/no_profile_write_spec.lua` scans vanilla and the post-SMODS dump for every profile write site and fails on one that is neither behind a `profile.*` gate nor in its OFFLINE allowlist, and runs each gate against the real patched function text.

x106 p7-hand adds `hand.toml`: three header gates for the natives `lib/hooks/hand.lua` used to assign over from Lua, `Node:stop_drag` (engine/node.lua:254; Card inherits it) and `G.FUNCS.sort_hand_suit` / `sort_hand_value` (button_callbacks.lua:36, :45), ids `hand.stop_drag`, `hand.sort_hand_suit`, `hand.sort_hand_value` (all in `lib/lovely_check.lua` `IDS`). Same gate and `BB.round_add_on` machinery as round.toml; the hand.lua add-ons run the native first (`native_run`), then send the new order (`F.send_hand_order`, or `F.send_joker_order` for the joker row). Not online, the gate is skipped and the native runs untouched; there is no swapped global and no Lua assignment over the native. `round.toml` is untouched (the headless harness pins its id list). x106 handorder adds `hand.sort` to it: `CardArea:sort` (cardarea.lua:577) called on the hand while online is answered by `BB.hand_sort` (the row takes the order of the view's hand rows), so native never orders the hand; the Sort buttons are the `sortHand` action and the server sorts.

`run.gamespeed` (x106 gamespeed108, BMP 1.0.8 fair-play rule, `run.toml`): `position = before` the line of `Game:update` that advances `G.TIMERS.TOTAL` by `dt*SPEEDFACTOR` (game.lua:2498); it calls `BB.gamespeed_enforce` (`lib/gamespeed.lua`), which resets a `G.SETTINGS.GAMESPEED` outside 0.5 / 1 / 2 / 4 to 4, in memory and on disk, every frame the mod is loaded. Marker in the body (`RUNTIME_IDS`).

x106 deckcons adds `run.deck_start_consumables` (Back:apply_to_run's start-consumables block), `run.start_voucher` and `run.start_vouchers` (its two `Card.apply_to_run(nil, voucher)` calls) to `run.toml`: all off while `BB.server_run()` (S.COMPETITIVE), because the rows renderer and the owned-vouchers render are the one writer of the start consumables, slot limits and shop size (RUNTIME_IDS; `test/deck_start_gate_spec.lua` runs the patched bodies from vanilla and the pinned dump).
