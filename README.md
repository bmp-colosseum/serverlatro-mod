# Serverlatro

**Serverlatro is Balatro multiplayer built for competitive fair play.** The server runs
the whole game. Your copy of Balatro is only the screen and the controls. It sends what you clicked, and shows
what the server says happened.

This repo is the home of the Serverlatro mod: its source code and its releases. The code here is always the code of the latest release.

## Goals

- **Prevent any form of cheating to ensure fair play.**

## Benefits

- **Players cannot cheat.** Nothing your game computes is trusted. A modded or edited
  client can't change scores, money, cards or luck, and can't see hidden things like
  the deck order, the next shop or the seed, because the server never sends them.
- **Reconnecting is very stable.** The game lives on the server, so a crash, a dropped
  connection or a restarted game picks up exactly where it was. Even a server restart
  rebuilds every match in progress from its saved record.

## Downsides

- **Every action is a trip to the server.** The mod hides that wait behind Balatro's
  own animations, so normal play feels like offline play. Very fast repeated actions,
  like rerolling the shop as quickly as you can click, can still outrun it, and you may
  see a short pause.
- **Distance to the server matters.** Players far from the server have a longer round
  trip on every action, which shows up as more of those pauses.

## Install

You need [Lovely](https://github.com/ethangreen-dev/lovely-injector) 0.10.0 or newer and the regular
[Steamodded](https://github.com/Steamodded/smods) 26.1002.0 or newer. Serverlatro no longer uses its own Steamodded
build: if you still have **Serverlatro Steamodded**, remove it and install the regular one.

Then download `serverlatro-mod.zip` from the
[latest release](https://github.com/bmp-colosseum/serverlatro-mod/releases/tag/mod-latest) and unzip it into your Balatro
`Mods` folder. Replace the old Serverlatro folder when you update. You can keep the
Balatro Multiplayer mod (1.0 or newer) installed next to it; just leave its lobby before you play Serverlatro.

## Release notes

Every release's changes are on the [mod-latest release](https://github.com/bmp-colosseum/serverlatro-mod/releases/tag/mod-latest).

## Credits

The multiplayer jokers, Asteroid, the extra decks and their art come from
[Balatro Multiplayer](https://github.com/Balatro-Multiplayer/BalatroMultiplayer) and its contributors.
In game, the badge under each of those jokers and Asteroid names who had the idea, drew it and coded it.
Every artist is listed in [assets/NOTICE.md](assets/NOTICE.md).

## License

AGPL-3.0. Not affiliated with or endorsed by LocalThunk or Playstack. Ships none of
Balatro's code or art; you need your own copy of Balatro to play.
