# Serverlatro

Serverlatro is a mod for Balatro that lets you play fair, cheat-proof competitive matches.

## What it is, and why

In a normal Balatro multiplayer match, each player's game runs the run itself: it shuffles the deck, rolls the
shop and adds up the score, and the other player has to trust what it reports. A modified game can lie.

Serverlatro moves the game itself onto a server. The server holds the deck order, the shop, every random roll and
every score. Your copy of Balatro becomes the screen: it sends what you click (play these cards, buy that joker)
and shows the result the server worked out, with Balatro's own cards and animations. Nobody can change their
score, see the next cards in the deck or peek at a future shop, because those things only ever exist on the server.

It plays the Balatro Multiplayer (BMP) 1.0.6 Expanded rules, with lobbies and PvP matches.

## What you need

- **Balatro on Steam** (your own copy; the mod contains no part of the game).
- **Lovely**, the mod loader (v0.10.0 or newer). The installers below put it in for you.
- **Both zips** from the [latest release](https://github.com/bmp-colosseum/serverlatro-mod/releases/tag/mod-latest):
  - `serverlatro-mod.zip` - the Serverlatro mod.
  - `serverlatro-smods.zip` - the Steamodded build Serverlatro needs (Steamodded 26.1002.0 with a few small
    changes). The normal Steamodded will not work: the mod shows a red warning at startup if it finds it.

## Install on Windows

**The easy way:** download
[install-windows.cmd](https://github.com/bmp-colosseum/serverlatro-mod/releases/download/mod-latest/install-windows.cmd)
and double-click it. It needs no admin rights. It finds Balatro through Steam, adds Lovely if it is missing, and
installs both zips. Run it again any time to repair or update. If Balatro is somewhere Steam does not list, run
it from a command prompt as `install-windows.cmd -BalatroDir "D:\path\to\steamapps\common\Balatro"`.

**By hand:**

1. Close Balatro.
2. Lovely: download `lovely-x86_64-pc-windows-msvc.zip` from the
   [Lovely releases](https://github.com/ethangreen-dev/lovely-injector/releases) and put the `version.dll` from
   it next to `Balatro.exe` (in Steam: right-click Balatro > Manage > Browse local files).
3. Open your Mods folder: press Win+R, type `%APPDATA%\Balatro\Mods` and press Enter (create the `Mods` folder
   if it does not exist).
4. Delete any old `BalatroBridge` and `smods` folders there (and any other copy of Steamodded).
5. Unzip both zips into the Mods folder so you end up with exactly:
   - `Mods\BalatroBridge\balatrobridge.lua`
   - `Mods\smods\manifest.json`

   Watch out for Windows "Extract All": it adds an extra folder (`Mods\serverlatro-mod\BalatroBridge`). Lovely
   does not look that deep, so move the inner folder up and delete the empty one.
6. Start Balatro from Steam.

## Install on macOS

Open Terminal and paste:

```
curl -fsSL https://github.com/bmp-colosseum/serverlatro-mod/releases/download/mod-latest/install-macos.sh | bash
```

It needs no password. It adds Lovely to the game folder, installs both zips into
`~/Library/Application Support/Balatro/Mods` (as `BalatroBridge` and `smods`, replacing any old copies) and puts
a **Balatro Modded** launcher on your Desktop. Run the same command again any time to repair or update.

To play, make sure Steam is running, then double-click **Balatro Modded** on your Desktop. On a Mac a modded
Balatro cannot be started from the Steam Play button; it has to go through that launcher.

## Playing

From the main menu: **COMPETITIVE** > type a username > **CONNECT**. From there you can make or join a lobby.

## Updating

- **In the game:** Serverlatro checks for a new version once each time you start the game, at the main menu.
  If there is one, it downloads it, checks it and restarts the game into it. Nothing for you to do.
- **By hand:** run the installer again, or download both zips again from the
  [latest release](https://github.com/bmp-colosseum/serverlatro-mod/releases/tag/mod-latest) and repeat the
  manual steps. The in-game update only updates the mod, so when a release says the Steamodded build changed,
  re-run the installer (or re-download `serverlatro-smods.zip`) as well.

## Release notes

Every update is listed, newest first, on the
[mod-latest release page](https://github.com/bmp-colosseum/serverlatro-mod/releases/tag/mod-latest).

## Install through BET

Install through BET is planned.

## Problems?

Logs are in your Mods folder: `BalatroBridge/serverlatro.info.log` and `lovely/log/`. Please include them when
you report a problem.

## Legal

Serverlatro is a fan project. It is not affiliated with or endorsed by LocalThunk or Playstack. You need your own
copy of Balatro to play. Serverlatro ships none of Balatro's code or art. The few Balatro Multiplayer images it
includes are redistributed under BMP's GPL-3.0 license (see `assets/NOTICE.md` inside the mod zip).

Serverlatro is licensed under the AGPL-3.0.
