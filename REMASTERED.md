# Witcher 3 Remastered (5.01) port notes

This fork targets **The Witcher 3: Wild Hunt — Remastered** (released 2026-09-29). The Remaster is DX12-only on PC (`bin\x64_dx12\witcher3.exe`) and changed several things that affected this mod.

## What changed in the Remaster and how it was handled

| Remaster change | Impact | Fix |
| --- | --- | --- |
| Scripts are UTF-8 (were UTF-16 LE) | Mod's vanilla-override scripts were UTF-16 | `gwintManager.ws` / `gwintGameMenu.ws` rewritten as UTF-8 |
| `gwintManager.ws` slimmed (133KB → 9KB); AI decks moved to native `GetDeck()` | Mod edits no longer applied | Three-way merge: mod edits rebased onto 5.01 vanilla (4.04 baseline from the [Next-Gen Changelog](https://github.com/ElementaryLewis/Witcher-3-Next-Gen-Changelog) script dump, remaster diffs from the [Remastered Changelog](https://github.com/ElementaryLewis/The-Witcher-3-Remastered-Changelog)) |
| `SDeckDefinition` struct is name-based (`cards : array<name>`, `leaderCard : name`) instead of int-indexed | Gwent deck sync code broke | `client.ws` send/receive converts via `GetGwentCardIndex` / `GetGwentCardByIndex`; the network wire format is unchanged (still int indices), so clients stay compatible |
| `leaderIndexToFaction()` removed from vanilla | Used by `remotePlayer.ws` | Re-added to the mod's `gwintManager.ws` (card-def faction lookup with the classic index-range fallback) |
| New script VM internals | `WitcherNativeBridge.asi` for 4.04 doesn't hook 5.01 | Upstream [WitcherNativeBridge](https://github.com/rejuvenate7/WitcherNativeBridge) master supports Remastered (API v2, same ABI); vendored header bumped to `WNB_API_VERSION = 2` |

The C++ client (`WitcherOnlineClient.asi`) and the Java server required **no code changes**.

## Building

- **Client**: VS 2022 Build Tools (C++ workload), `git submodule update --init client/asio`, then build `client\MultiplayerClient.vcxproj` Release|x64 → `client\build\Release\WitcherOnlineClient.asi`.
- **Bridge**: build `WitcherNativeBridge.vcxproj` (master branch) Release|x64 → `WitcherNativeBridge.asi`.
- **Server**: any JDK 17+: `javac -d out src/*.java` then `jar cfm WitcherServer.jar src/META-INF/MANIFEST.MF -C out .`

## Installing (per machine)

Into the game root (`...\steamapps\common\The Witcher 3`):

```text
bin\x64_dx12\dinput8.dll              (Ultimate ASI Loader x64)
bin\x64_dx12\WitcherNativeBridge.asi
bin\x64_dx12\WitcherOnlineClient.asi
bin\WitcherOnline\config.xml          (username + server IP/port)
bin\config\r4game\user_config_matrix\pc\modWitcherOnline.xml
mods\modNativeBridge\                 (from the WitcherNativeBridge repo)
mods\modWitcherOnline\                (from witcher\mods)
dlc\dlcWitcherOnline\                 (from witcher\dlc)
```

Required companion mods (install Remastered-compatible versions from Nexus — the scripts will not compile without them):

- Custom Player Characters — e.g. [CPC 5.0.1 Remastered Fixed](https://www.nexusmods.com/witcher3/mods/13370)
- Chill Out (check for a Remastered-compatible build)

## Running

- Host: `java -jar server\WitcherServer.jar` (UDP 40000; forward that port to play over the internet), clients set `<ServerIP>` in `bin\WitcherOnline\config.xml`.

## New in this fork: party monster kill sync

Upstream never implemented NPC/monster sync — each player fights their own copies.
This fork adds a first increment (`scripts/local/killSync.ws`): when a party member
kills a monster, the matching living monster near the same spot in your world is
killed too, so parties clear nests and contracts together.

- Party members only, same area only, monsters only (never NPCs), never bypasses
  immortality/quest protection. Toggle: Mods settings → "Sync Party Monster Kills".
- Transport piggybacks on the existing 50ms UPDATE4 state packet (kill sequence
  number + monster hint + position); the server relays fields blindly, so no server
  changes are needed.
- Matching is proximity-based (15m around the reported kill) with the monster's
  display name as a tie-breaker.
- Solo smoke test: console command `testkillsync` kills the nearest living monster
  within 15m, exercising the receive path.

## Known risks / untested

- The cooked bundles (`mods\modWitcherOnline\content\blob0.bundle`, `dlc\dlcWitcherOnline`) are in the classic bundle format, including the modified Gwent SWF. The Remaster introduced new bundle formats; if these fail to load, they need recooking with REDkit Remastered.
- The Remaster ships no `dlc\` folder (all content merged into `content0`); whether the engine still scans `dlc\` is unverified.
- `.w3strings` files are classic-format; the mod's custom string IDs (2111114xxx) may not resolve.
