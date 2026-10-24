# Architecture

Three cooperating pieces, one per process.

```
   The Witcher 3 (game process)                      Host machine
 ┌───────────────────────────────┐              ┌──────────────────────┐
 │ WitcherScript (.ws, in mods/)  │              │ WitcherServer.jar     │
 │   client.ws  killSync.ws  ...  │   UDP        │  (pure Java, no deps) │
 │        │  WO_Send / WO_Poll    │  tab-sep     │                       │
 │        ▼  (native imports)     │  text pkts   │  relays update pkts   │
 │ WitcherOnlineClient.asi (C++)  │◄────────────►│  to all other players │
 │   NativeBridge.cpp dllmain.cpp │              │  in the same area     │
 │        │  WitcherNativeBridge  │              └──────────────────────┘
 │        ▼  (shared .asi)        │                        ▲
 │ WitcherNativeBridge.asi        │              UDP        │
 │   (hooks the script VM)        │       ┌───────────────────────────┐
 └───────────────────────────────┘       │ WOTestBot (dev-only Java) │
   loaded by dinput8.dll (ASI loader)     │  fake player / log client │
                                          └───────────────────────────┘
```

## Layers

**WitcherScript** (`witcher/mods/modWitcherOnline/content/scripts/`)
The game logic: gathers local player + sync state, calls the native imports to
send/receive, applies remote state (ghosts, kills, damage). Runs only in-engine;
recompiled by the game at launch when mod files change.

**Native imports** — the bridge
`WitcherNativeBridge.asi` (upstream, rebuilt for Remastered) hooks the script VM
and lets an ASI register C++ functions callable from WitcherScript. The mod imports
five: `WO_Send`, `WO_Poll`, `WO_Tick`, `WO_Str`, `WO_NameAt`. API version 2.
Remastered detail: `WNB_String` carries **UTF-8 bytes**, not `wchar_t` (4.04).

**Client transport** (`client/`, builds `WitcherOnlineClient.asi`)
Owns the UDP socket and worker threads. `WO_Send` queues an outbound payload;
a sender thread parses it (`ProcessOutbound`) and emits protocol packets. A receiver
thread parses inbound packets into an inbound queue that `WO_Poll`/`WO_Str` drain.
Also hosts the `dbg` debug tag → `WitcherOnline.log`.

**Server** (`server/`, builds `WitcherServer.jar`)
Stateless relay + player registry. Receives tab-separated UDP packets, assigns
player ids, broadcasts update packets to other players in the same area, handles
bans/whitelist/username reservation. Knows nothing about kills or damage — it
relays packet fields verbatim, which is why sync features need no server changes.

**Test bot** (`server/tools/WOTestBot.java`, dev-only)
A headless fake player: follows a real player's broadcasts, joins their party,
and can emit kill/damage/assist events, report a fake monster position (`spawnmon`,
rung 3) and log all traffic. The integration harness
for solo testing. See [TESTING.md](TESTING.md).

## Data flow for a synced hit (rung 2)

1. You hit a monster → `CNewNPC.OnTakeDamage` wrap records {pos, name, amount} in `killSync.ws`.
2. Next 50 ms `wo_get4` gather drains one event into the outgoing UPDATE4 fields.
3. `WO_Send("wo4 …")` → client ASI → `UPDATE4` packet → server → broadcast.
4. Peer's receiver queues it; `WO_Poll` → `WO_ApplyUpdate4` → `updatePlayerData4` → `WO_HandleRemoteDamage`.
5. Gates (seq / toggle / party / area) → `WO_FindSyncTarget` (proximity) → `W3DamageAction` applied.

## Install layout (per machine)

```
bin/x64_dx12/  dinput8.dll  WitcherNativeBridge.asi  WitcherOnlineClient.asi
bin/WitcherOnline/config.xml
bin/config/r4game/user_config_matrix/pc/modWitcherOnline.xml
bin/config/base/general.ini      (DBGConsoleOn=true)
mods/modWitcherOnline/  mods/modNativeBridge/
dlc/dlcWitcherOnline/
+ Nexus deps: Custom Player Characters, Chill Out (Remastered-compatible)
```
