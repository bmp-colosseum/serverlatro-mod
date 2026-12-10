# Serverlatro

**Serverlatro is Balatro multiplayer built for competitive fair play.** The server runs
the whole game: the deck, the shop, every random roll and every score. Your copy of
Balatro is only the screen and the controls. It sends what you clicked, and shows
what the server says happened.

This repo hosts the Serverlatro mod releases and release notes.

## Goals

- **Competitive fair play first.** Both players play the same rules, with the same
  luck, decided by the server, never by either player's game.
- Play the current Balatro Multiplayer (BMP) ranked ruleset exactly, in lobbies and PvP.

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

Install Serverlatro with the **BET launcher** (Balatro Multiplayer's mod launcher).

## Release notes

Every release's changes are on the [mod-latest release](https://github.com/bmp-colosseum/serverlatro-mod/releases/tag/mod-latest).

## License

AGPL-3.0. Not affiliated with or endorsed by LocalThunk or Playstack. Ships none of
Balatro's code or art; you need your own copy of Balatro to play.
