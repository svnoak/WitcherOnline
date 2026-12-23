# Architecture

Three cooperating pieces, one per process.

```
   The Witcher 3 (game process)                      Host machine
 ┌───────────────────────────────┐              ┌──────────────────────┐
 │ WitcherScript (.ws, in mods/)  │              │ server (Go)           │
 │   client.ws  killSync.ws  ...  │   UDP        │  (stdlib only)        │
 │        │  WO_Send / WO_Poll    │  tab-sep     │                       │
 │        ▼  (native imports)     │  text pkts   │  relays update pkts   │
 │ WitcherOnlineClient.asi (C++)  │◄────────────►│  to all other players │
 │   NativeBridge.cpp dllmain.cpp │              │  in the same area     │
 │        │  WitcherNativeBridge  │              └──────────────────────┘
 │        ▼  (shared .asi)        │                        ▲
 │ WitcherNativeBridge.asi        │              UDP        │
 │   (hooks the script VM)        │       ┌───────────────────────────┐
 └───────────────────────────────┘       │ testbot (dev-only Go)     │
   loaded by dinput8.dll (ASI loader)     │  fake player / log client │
                                          └───────────────────────────┘
```

## Layers

**WitcherScript** (`witcher/mods/modWitcherOnline/content/scripts/`)
The game logic: gathers local player + sync state, calls the native imports to
send/receive, applies remote state (ghosts, kills, damage). Runs only in-engine;
recompiled by the game at launch when mod files change. Fork files under `local/`:

| File | Role |
| --- | --- |
| `client.ws` | upstream core + UPDATE4 gather/apply hooks for everything below |
| `killSync.ws` | rungs 1–2.5: kill + damage mirroring, shared matcher `WO_FindSyncTarget`, `WO_Dbg` |
| `monsterSync.ws` | table of shared monsters: claim, report, bind to our copy, hand over, take over |
| `devCmd.ws` | test tooling: bot→game command channel (`spawn`, `dbg`, `monlist`, …) |
| `clearedPlaces.ws` | no shadow fights: places one player cleared are cleared for both, missing monsters are created |
| `monsterPuppet.ws` | moves and animates our copy of a monster someone else runs |
| `playerType.ws` | Geralt or Ciri: the two bodies a player can have |
| `areaCompat.ws` | Remastered area-name ↔ enum helpers |
| `lobby.ws` | lobbies: `WO_Lobby` native, main-menu "Lobby" list, Escape-menu "Open lobby", console commands |
| `liveMenus.ws` | menus do not pause the world while others are online |
| `travelToPlayer.ws` | travel to a player from their map pin: ground landing, refused while they are in combat; map pins for players in other regions (click: "travel there first") |
| `downed.ws` | lethal hit in a lobby with others knocks you down: revive (stand 2 m / 3 s, 30% HP), 30 s bleed-out, 15 s respawn at a partner (50% HP), vanilla death only when nobody else is in the lobby |
| `authority.ws` | the ownership rules (each monster is run by the player it is fighting), on/off with the lobby |

**Native imports** — the bridge
`WitcherNativeBridge.asi` (upstream, rebuilt for Remastered) hooks the script VM
and lets an ASI register C++ functions callable from WitcherScript. The mod imports
six: `WO_Send`, `WO_Poll`, `WO_Tick`, `WO_Str`, `WO_NameAt`, `WO_Lobby`. API version 2.
Remastered detail: `WNB_String` carries **UTF-8 bytes**, not `wchar_t` (4.04).

**Client transport** (`client/`, builds `WitcherOnlineClient.asi`)
Owns the UDP socket and worker threads. `WO_Send` queues an outbound payload;
a sender thread parses it (`ProcessOutbound`) and emits protocol packets. A receiver
thread parses inbound packets into an inbound queue that `WO_Poll`/`WO_Str` drain.
It **drops an inbound UPDATE3/4 whose fields equal the previous one from that sender**
(see LEARNINGS.md). Also hosts the `dbg` debug tag → `WitcherOnline.log`.

**Server** (`server/`, Go, builds `server/bin/server`)
Stateless relay + player registry. Receives tab-separated UDP packets, assigns
player ids, broadcasts update packets to **all** connected players (including the
sender — clients ignore their own echo), handles bans/whitelist/username
reservation. Knows nothing about kills, damage or monsters — it relays packet
fields verbatim, which is why sync features need no server changes.
Timing: `MOVE` and `UPDATE4` are forwarded the moment they arrive. `UPDATE1/2/3` are
stored per player and rebroadcast as snapshots every 100 ms (last value wins). UPDATE4
was snapshotted too until 2026-10-24; at a 50 ms client rate that dropped every other
packet and could overwrite a seq event with the next one. The last UPDATE4 is also repeated
on the tick; receivers drop the duplicate.

**Test bot** (`server/testbot`, Go, dev-only)
A headless fake player: follows a real player's broadcasts, joins their party,
emits kill/damage/assist events, reports a fake monster position (`spawnmon`) so it
can own monsters like a real partner, and sends **dev commands** that the game
executes (`spawn wolf 2 8`, `cmd puppet 1`, …). Driven by lines written to
`server/tools/botcmd.txt`. The integration harness for solo testing. See
[TESTING.md](TESTING.md).

**MCP server** (`server/mcp`, Go, dev-only)
Lets Claude Code run a test: starts the server and bots as child processes, passes on bot
commands, and merges their output with the game's log into one timeline. See TESTING.md.

## Data flow for a synced hit (rung 2)

1. You hit a monster → `CNewNPC.OnTakeDamage` wrap records {pos, name, amount} in `killSync.ws`.
2. Next 50 ms `wo_get4` gather drains one event into the outgoing UPDATE4 fields.
3. `WO_Send("wo4 …")` → client ASI → `UPDATE4` packet → server → broadcast.
4. Peer's receiver queues it; `WO_Poll` → `WO_ApplyUpdate4` → `updatePlayerData4` → `WO_HandleRemoteDamage`.
5. Gates (seq / toggle / party / area) → `WO_FindSyncTarget` (proximity) → `W3DamageAction` applied.

## Shared fights: one owner per monster

Every monster has one owner, normally the player it is fighting. The rules are in the header of
`authority.ws`; the table and the handover are in `monsterSync.ws`.

```
 owner's game                                          every other game
 ─────────────────────────────────────────             ──────────────────────────────────────────
 real AI, targets the owner: vanilla damage,           puppet: follows an invisible goal entity,
 dodge, parry                                          plays the reported attacks, swings do nothing
 every 50 ms: gid gen offer pos act hp    ──UPDATE4──► WO_HandleRemoteMonsters: bind once, then follow
 takes the damage, lowers the health      ◄──dmg #gid─ our hit on the puppet (killSync.ws)
 monster dies                             ◄─kill #gid─ our killing blow
 swing also catches a partner's ghost     ──hit event► damage to that player (hitRelay.ws)
 it turns to a partner: offer=<name>      ──UPDATE4──► that game takes it: gen+1, real AI back on
 sees gen+1: now a puppet here            ◄──UPDATE4── reports it from now on
```

Who a monster turns to is decided by `sharedAggro.ws` (distance, last hit, current target).
A claim, takeover or conflict is settled by the generation number, so there is no handshake
to lose. Owner silent for 2 s (paused, left, walked off): the next player takes over.

A monster that only one world has is dealt with by `clearedPlaces.ws`. If the partner cleared that
place, it dies here as well: the map markers of camps, nests and guarded treasures are stored
as disabled in each save, so this includes places cleared long before the session. The
partner's game reports them before we arrive. Otherwise the partner's game creates a copy of
the monster, and it is shared like any other.

Cleared monsters are killed, not removed, so quests, nests and markers react as in vanilla. This
is saved: the place stays cleared in both saves.

## Data flow for a dev command (test tooling)

`botcmd.txt` line → bot send queue → next UPDATE4 (fields 27 seq / 28 `verb|arg|…`) →
`updatePlayerData4` → `WO_HandleDevCmd(gp)` (baseline / seq / party / enabled gates) →
`WO_RunDevCmd` dispatch → e.g. `WO_DevSpawn`. A real client always sends `0 none`.

## Observability — the live log reader

Every feature traces through `WO_Dbg(text)` → `WO_Send("dbg …")` → the client ASI
appends it to `bin/WitcherOnline/WitcherOnline.log` (truncated at each game start).
Prefixes: `Mon:`, `Puppet:`, `DevCmd`, `DevSpawn`, `HandleRemote*`, `ApplySynced*`.
The intended loop during development is **one person plays, a second party (person or
assistant) tails the logs and drives the bot**:

```
tail -F server.log bot.log "…/bin/WitcherOnline/WitcherOnline.log" \
  | grep --line-buffered -E "Accepted username|dev cmd #|startup|DevCmd|DevSpawn|Puppet:|Mon:|BLOCKED|error"
```

The player reports what the screen shows; the log says what the code did. When they
disagree, that disagreement *is* the finding (see LEARNINGS.md).

## Lobbies (in-game host + LAN discovery)

A game can host instead of joining the server. `client/HostRelay.cpp` is a C++ port of
the server's relay core, running inside `WitcherOnlineClient.asi`. It registers players by
username and assigns ids. It forwards MOVE and UPDATE4 on receipt, rebroadcasts UPDATE1/2/3
every 100 ms and drops a player after 5 s of silence. It leaves out bans, whitelist,
username reservation, the status page and the console. The host's own game joins it as an
ordinary client on `127.0.0.1`, so script code cannot tell a lobby from the server.

- **Runtime switching**: `SwitchServer` in `dllmain.cpp` reopens the client socket against
  a new address; the worker threads are process-lifetime and pick up the new socket. Remote
  players of the old server time out in script within 5 s.
- **LAN discovery**: a host broadcasts a beacon every second on UDP 40001 (see PROTOCOL.md);
  every game listens there (`SO_REUSEADDR`, so several games on one machine can) and keeps
  lobbies heard in the last 4 s.
- **Lobbies only**: with an empty `<ServerIP>` in config.xml the game stays offline until it
  opens or joins a lobby, and `leave` goes offline (the community/MMO server is optional).
- **Automatic party**: a joining game sends `WOINFO` to the host relay, which answers
  `WOINFO	<host username>`; `lobby.ws` then joins the host's party (and leaves it with the lobby).
- **Script API**: one native, `WO_Lobby(command) : string` (`lobby.ws`): `host [port]`,
  `join <ip> [port]`, `joinlan <i>`, `leave` (back to config.xml's server), `list`, `status`.
  Port default: `<HostPort>` in config.xml, else 40000.
- **Main menu** (`lobby.ws`): a "Lobby" entry after Continue lists LAN lobbies; joining one
  continues the last save in that lobby. Continue stays single player. In game, the Escape
  menu has "Open lobby" (or "Close lobby" / "Leave lobby"): hosting is opt-in because it
  changes gameplay (below).
- **No pausing while others are online**: `liveMenus.ws` lifts the menu pauses right after
  each menu applies them (script reasons `menus`, `MapMenuNotTraveling`; engine reasons
  `CR4CommonIngameMenu` for Escape and `CR4<MenuName>` for some screens). `FocusKeeper.cpp`
  subclasses the game window and swallows the deactivation messages, so alt-tab does not
  apply the engine's `Constrained` pause. Both apply only in a lobby (hosted or joined) with
  another player connected (`WO_InLobbyWithOthers` / `InLobbyWithOthers`); otherwise vanilla.
- **Downed instead of dead** (`downed.ws`): in a lobby with others, a lethal hit (caught in
  `W3PlayerWitcher.OnTakeDamage`, where vanilla checks Undying) leaves 1 HP, knocks you down,
  blocks all actions and makes you invulnerable (`AIC_Cheat` channel). Your own game measures
  partner ghosts: one within 2 m for 3 s revives you at 30%. After 30 s you bleed out; 15 s
  later you stand up next to a standing partner in your area at 50%. Nobody else in the lobby means
  vanilla death; everyone down is not (a load would reset only one world). Partners hear `down` / `up` on the event channel.
  Quest, kill-trigger, trap and falling kills stay real. Console test: `wodown`.
  Console: `wohost`, `wojoin <ip>`, `wolobbies`, `wojoinlan <i>`, `woleave`, `wostatus`.
- **Internet play** needs the host's UDP port forwarded (no NAT traversal yet).

## No other mods

The scripts reference nothing outside this repository, the base game and the native bridge.
Two companion mods were dropped because every update of theirs could break compilation:

- **Custom Player Characters**: players appear as Geralt or Ciri, with their real equipment.
  Playing as another character, and the animal morphs, are gone.
- **Chill Out**: sitting on benches and chairs is gone. The emotes for sitting, lying down and
  so on are the mod's own and stay.

`WitcherNativeBridge.asi` stays: it is the hook that lets scripts call the client DLL.

## Install layout (per machine)

```
bin/x64_dx12/  dinput8.dll  WitcherNativeBridge.asi  WitcherOnlineClient.asi
bin/WitcherOnline/config.xml
bin/config/r4game/user_config_matrix/pc/modWitcherOnline.xml
bin/config/base/general.ini      (DBGConsoleOn=true)
mods/modWitcherOnline/  mods/modNativeBridge/
dlc/dlcWitcherOnline/
```
