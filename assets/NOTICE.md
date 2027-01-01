# Bundled assets and third-party licenses

Serverlatro's own code is licensed AGPL-3.0. Some files in this mod come from
**Balatro Multiplayer (BMP)**, https://github.com/Balatro-Multiplayer/BalatroMultiplayer,
by the Balatro Multiplayer team and contributors. BMP is licensed **GPL-3.0**; those
files stay under GPL-3.0 here (a copy of the license is in `LICENSE-GPL-3.0.txt` next
to this file). GPL-3.0 section 13 permits combining them with AGPL-3.0 code.

From BMP:
- the stake chip and MP joker art listed below (`assets/1x`, `assets/2x`)
- the per-joker JokerDisplay definitions, adapted to read the server's values

None of Balatro's own code or art is included; you need your own copy of the game.

## `stakes-chips.png` (1x, 2x)

Source: **Balatro Multiplayer (BMP)** — `assets/{1x,2x}/stakes-chips.png`, the `sandbox_stakes` atlas.
29x29 grid. Used here for the three BMP-exclusive stakes that have no vanilla center:

| sprite | stake            |
|--------|------------------|
| (0, 0) | Planet Stake     |
| (1, 0) | Spectral Stake   |
| (2, 0) | Spectral+ Stake  |
| (3, 1) | shared sticker   |

## `j_<name>.png` (1x, 2x) -- the nine MP-exclusive jokers

Source: **Balatro Multiplayer (BMP)** -- `assets/{1x,2x}/j_<name>.png`, BMP's per-joker single-cell
atlases (71x95 each, `pos = (0, 0)`). These jokers are BMP's own designs that the ranked ruleset
carries over, so they wear BMP's own art. Mapped in `serverlatro.lua` (`MP_JOKER_ART`), server messages
key -> file:

| server key           | file                      |
|----------------------|---------------------------|
| `j_conjoined`        | `j_conjoined_joker.png`   |
| `j_defensive_joker`  | `j_defensive_joker.png`   |
| `j_lets_go_gambling` | `j_lets_go_gambling.png`  |
| `j_pacifist`         | `j_pacifist.png`          |
| `j_penny_pincher`    | `j_penny_pincher.png`     |
| `j_pizza`            | `j_pizza.png`             |
| `j_skip_off`         | `j_skip_off.png`          |
| `j_speedrun`         | `j_speedrun.png`          |
| `j_taxes`            | `j_taxes.png`             |

Artists, as BMP's own files credit them: Conjoined Joker by Nas4xou; Defensive Joker and Pizza by TheTrueRaven; Let's Go
Gambling by Carter; Pacifist by zeathemays; Penny Pincher by Coo29; Skip-Off and Speedrun by Aura!; Taxes by DottyKitty.

Redistributed as mod-original art from BMP, under BMP's license (GPL-3.0).

## `decks.png`, `b_heidelberg.png`, `ec_other_sandbox.png`, `almanac_back.png` (1x, 2x) -- the BMP deck backs

Source: **Balatro Multiplayer (BMP)** -- `assets/{1x,2x}/<file>`, the atlases its `objects/decks/*.lua` use.
All grids are 71x95 cells. Mapped in `lib/messages.lua` (`DECK_ART`, `DECK_ATLAS_PNG`), registered as atlases in
`serverlatro.lua`. Vanilla decks keep the base game's own art (the mod only takes ownership of them).

| server back key        | file                   | cell   | BMP source                                  |
|------------------------|------------------------|--------|---------------------------------------------|
| `b_srv_violet`        | `decks.png` (355x190)  | (0, 0) | `objects/decks/00_violet.lua:4-5`           |
| `b_srv_indigo`        | `decks.png`            | (1, 0) | `objects/decks/01_indigo.lua:4-5`           |
| `b_srv_orange`        | `decks.png`            | (2, 0) | `objects/decks/02_orange.lua:4-5`           |
| `b_srv_oracle`        | `decks.png`            | (1, 1) | `objects/decks/AA_oracle.lua:25-26`         |
| `b_srv_cocktail`      | `decks.png`            | (4, 0) | `objects/decks/ZZ_cocktail.lua:4-5`         |
| `b_srv_gradient`      | `decks.png`            | (0, 1) | `objects/decks/BB_gradient.lua:4-5`         |
| `b_srv_heidelberg`    | `b_heidelberg.png`     | (0, 0) | `objects/decks/CC_heidelberg.lua:1-9`       |
| `b_srv_echodeck`      | `ec_other_sandbox.png` (710x950) | (2, 0) | `objects/decks/EC_echo_deck.lua:1-6, 26-27` |
| `b_srv_almanac`       | `almanac_back.png` (71x95) | (0, 0) | BMP branch `almanac-v1`, the Almanac deck |

Artists, as BMP's own files credit them: Violet, Indigo, Orange and Heidelberg by aura!; Oracle and Gradient by aura! and
Ganpan140; Cocktail by aura! and shai1n; Echo by neatoqueen; Almanac by steph.

Redistributed as mod-original art from BMP, under BMP's license (GPL-3.0).

Redistributed as mod-original art from BMP, under BMP's license. **No vanilla Balatro art is bundled**: the
mod only ever references atlases the base game already ships (`Joker`, `chips`, `blind_chips`, ...) by key,
and this repo remains asset-free with respect to the base game.

**No block of the game's code is bundled in the mod's modules or lovely patches.** Where the game already does
something, the mod calls the game's own function or gates it with a short lovely patch (an anchor of a few lines
to find the place, and a payload in our own words); it does not carry a copy. `test/no_vanilla_port_spec.lua`
checks every shipped `.lua` / `.toml` against the game's source and fails on 10 or more matching lines in a row.
The generated tables under `generated/` are data derived from the game and are outside this statement.

## `blind_col.png` (1x, 2x) -- BMP's PvP avatar atlas

Source: **Balatro Multiplayer (BMP)** -- `assets/{1x,2x}/blind_col.png`, the `player_blind_col` atlas of
`objects/blinds/nemesis.lua:9-16` (`atlas_table = "ANIMATION_ATLAS"`, 21 frames, 34 x 34 px per frame; 714 x 1054
at 1x, 31 rows in `blind_chips`' row order). Registered as `bbr_nemesis_col` in `serverlatro.lua` and drawn by
`lib/ui/nemesis.lua` (`sprite`) at `G.P_BLINDS[<nemesis key>].pos`, as BMP does (`ui/game/blind_choice.lua:20-22`,
`ui/game/blind_hud.lua:87-89`): the PvP blind card, the in-round HUD blind and the end screen's "Your Nemesis" row.
If the atlas is missing the vanilla `blind_chips` chip of the same blind is drawn instead.

Redistributed as mod-original art from BMP, under BMP's license (GPL-3.0; combinable with this project's AGPL-3.0 under
GPLv3 section 13).

## `c_asteroid.png` (1x, 2x) -- BMP's Asteroid planet, art by TheTrueRaven

Source: **Balatro Multiplayer (BMP)** -- `assets/{1x,2x}/c_asteroid.png`, the `asteroid` atlas of
`objects/consumables/asteroid.lua:1-8` (71x95, one cell, `pos = (0, 0)`). Server key `c_asteroid`
(BMP `c_mp_asteroid`), registered fresh as a Planet by `messages.register_consumables` (`lib/messages.lua`,
`CONSUMABLE_ART`, `CONSUMABLE_ATLAS_PNG`); the native game has no such center.

Redistributed as mod-original art from BMP, under BMP's license (GPL-3.0).

## `sticker_balanced.png` (1x, 2x) -- the Balanced sticker

Source: **Balatro Multiplayer (BMP)** -- `assets/{1x,2x}/sticker_balanced.png`, the `sticker_balanced` atlas of
`objects/stickers/balanced.lua` (71x95, `pos = (0, 0)`). Registered in `lib/ui/stickers.lua` (`M.register`).

The explanation-box strings in `lib/ui/stickers.lua` (`M.CARD_TEXT`, the generic "This card has been rebalanced" line,
the "Nemesis" box) and the MULTIPLAYER credits badge lines (`M.MP_CREDITS`: idea / art / code names) are BMP's own text
(`localization/en-us.lua` `mp_sticker_balanced*`, `current_nemesis`, `objects/jokers/<name>.lua` `mp_credits`), keyed here by
the server's messages key. Redistributed under BMP's license (GPL-3.0), credit to the BMP authors.
The description sentences of BMP's own and BMP-reworked jokers in `generated/content.lua` follow BMP's wording and colour tags (`localization/en-us.lua` `j_mp_*`, `c_mp_asteroid`), under the same license and credit.

## `game_mode_chips.png` (1x, 2x) -- the lobby banner's mode chips

Source: **Balatro Multiplayer (BMP)** -- `assets/{1x,2x}/game_mode_chips.png`, the `game_mode_chips` atlas of
`ui/main_menu/_mode_chips.lua` (21 frames of 34 x 34; rows: expanded 0, balanced 1, vanilla 2, mlba 3, smallworld 4,
nemesis 5). Registered in `serverlatro.lua` as the animation atlas `bbr_mode_chips`; drawn as a plain Sprite by
`M.mode_chip` in `lib/ui_competitive.lua` for the mode banner of `lib/ui/menus.lua` (`lobby_banner`). Redistributed under
BMP's license (GPL-3.0), credit to the BMP authors.

## `deck_stickers.png` (1x, 2x) -- the Cocktail deck-back stickers

Source: **Balatro Multiplayer (BMP)** -- `assets/{1x,2x}/deck_stickers.png`, the `mp_cocktail_deck_stickers` atlas
(71x95 cells, 25 columns x 3 rows). Column = which deck (BMP's `sticker_x_pos`, objects/decks/ZZ_cocktail.lua), row =
the Cocktail slot (1-3). Drawn on the draw pile by `lib/ui/deck_stickers.lua` for the decks the server's
`facts.cocktailStickers` lists.
