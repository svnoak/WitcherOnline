# Wire protocol

Single source of truth for packet layouts. **If you change a gather/apply field
list, update this file in the same commit.** Field misalignment is the #1 silent
regression in this codebase — it never fails to compile, it just corrupts data.

## Framing

UDP, tab-separated UTF-8 text. The client sends space-joined payloads via `WO_Send`;
the client ASI reframes them into packets. On the wire:

```
OPCODE \t playerId \t username \t field0 \t field1 \t ...
```

The server prepends/validates `playerId` + `username`; scripts see fields starting
at index 0 via `WO_Str(i)` / `WO_Int(i)` / `WO_Float(i)` / `WO_NameAt(i)`, plus
negative indices for metadata (`-1` sender name, `-2` player id, `-4` local name,
`-5` local id).

## Opcodes

| Opcode | Rate | Carries | Gather (send) | Apply (recv) |
| --- | --- | --- | --- | --- |
| `MOVE` | 20 ms | position | `SendMovementPayload` (dllmain) | `WO_ApplyMovement` → `updatePlayerMovement` |
| `UPDATE1A/1B` | 50 ms | full player state (69 fields; field 41 is unused, always `none`) | `wo_get1` | `WO_ApplyUpdate1` → `updatePlayerData` |
| `UPDATE2A/2B` | 500 ms | player type: 0 Geralt, 1 Ciri (field 1 is a placeholder) | `wo_get2` | `WO_ApplyUpdate2` → `updatePlayerData2` |
| `UPDATE3` | 100 ms | gwent / trade | `wo_get3` | `WO_ApplyUpdate3` → `updatePlayerData3` |
| `UPDATE4` | 50 ms | party / time / dialog / **sync** | `wo_get4` | `WO_ApplyUpdate4` → `updatePlayerData4` |

Server forwarding: `MOVE` and `UPDATE4` are relayed on receipt (the Go server also repeats
the last `UPDATE4` every 100 ms, in case the datagram was lost); `UPDATE1/2/3` are
rebroadcast as last-value snapshots every 100 ms (see ARCHITECTURE.md).

`A`/`B` suffixes: UPDATE1/2 are split into two halves (`half` marker in the payload)
to stay under packet size; the client pairs them by sequence number before applying.

## UPDATE4 field map (extended by this fork)

Indices as seen by `WO_ApplyUpdate4` (`client.ws`). Base 0–15 are upstream; 16+ are
fork additions. Sender side is `wo_get4`; both must stay in lockstep with this table.

| Idx | Type | Meaning |
| --- | --- | --- |
| 0 | bool | inParty |
| 1 | str | joinedParty ("none" = empty) |
| 2 | name | weather |
| 3–6 | int | day, hour, minute, second |
| 7 | int | lastDialogIndex |
| 8 | int | lastDialogCount |
| 9 | str | dialogChoices (encoded, "none" = empty) |
| 10 | bool | dialogChoicesActive |
| 11–14 | int | armorDye, gloveDye, pantDye, bootDye |
| 15 | float | health % |
| **16** | int | **killSeq** (monotonic per sender; 0 = none) |
| **17** | str | **killHint** (lowercased monster display name, plus `#gid` for a shared monster; "none") |
| **18–20** | float | **killX, killY, killZ** |
| **21** | int | **dmgSeq** (monotonic per sender; 0 = none) |
| **22** | str | **dmgHint** (as killHint) |
| **23–25** | float | **dmgX, dmgY, dmgZ** |
| **26** | float | **dmgAmount** (post-mitigation vitality+essence) |
| **27** | int | **devSeq** (dev command channel, test tooling; real clients send 0) |
| **28** | str | **devCmd** (`verb\|arg\|arg…`, "none"; applied once per seq increase, same party only, while `WO_DevCommandsEnabled()`) |
| **29** | int | **evEpoch** — reliable event channel (`eventChannel.ws`): sender's random per-launch id |
| **30** | int | **evSeq** — seq of the event in this packet (0 = none); the sender repeats its oldest unacked event every packet |
| **31** | str | **evType** — `hit` (relayed monster hit, `hitRelay.ws`), `quest` (tracked quest, `questShare.ws`), `qlist` (active quest list, `partyQuests.ws`), `focus` (party focus, `partyFocus.ws`), `down` / `up` (downed state, `downed.ws`), `cleared` / `killed` / `need` / `copy` (`clearedPlaces.ws`); "none" |
| **32** | str | **evPayload** — type-specific, pipe-separated, no spaces; "none" |
| **33** | str | **evAck** — `name:epoch:seq/…`: per sender, the highest seq this client applied; "none" |
| **34** | int | **monCount** (0–8): monsters this sender owns (`monsterSync.ws`) |
| **35+10k … 44+10k** | str, int, str, str, float×4, int, float | **gid, gen, offer, hint, X, Y, Z, heading (yaw °), act, hp** for monster k. gid: identity, given by the first owner, no spaces. gen: 1, +1 per takeover. offer: player who should take it over, or "none". act: 0 idle, 1 moving, 2 attacking, 3 dead (sent for 2 s). hp: 0–1. Variable length; always last. |

Event channel rule: a sender keeps a queue (max 32) and sends only the head, until
every party member heard from in the last 3 s acks it (their evAck lists
`sender:epoch:seq` ≥ head), or 5 s pass (logged as given up). A receiver applies each
seq once, in order; on first sight or a new epoch it starts from the seq in hand (the
sender only holds events for 5 s). A gap means the sender gave up on events.

`hit` payload: `to|types|hint|x|y|z` (hint as killHint; sent by the monster's owner). `types` = raw pre-mitigation damage
`code:value/code:value`; codes 0 direct, 1 physical, 2 silver, 3 slashing, 4 piercing,
5 bludgeoning, 6 rending, 7 elemental, 8 fire, 9 force, 10 frost, 11 poison, 12 shock,
13 morale, 14 stamina. Applied only when `to` is our own username and the sender is in
our party: we pick our own copy of the attacker (`WO_FindSyncTarget` at x/y/z + hint)
and apply the raw types from it to `thePlayer`, so our armour and the copy's attack
power decide the damage. Dropped while we roll or within 200 ms after a roll ends,
or when no local copy is found.

`qlist` payload: `ver|part|parts|key^title^type^objectives;…` (3 quests per chunk; objectives =
`status@title#status@title` or `-`, at most 8, status 1 active / 2 success / 3 failed; text with space → `~`,
`|` → `/`, `;` → `,`, `^` → `'`, `#` → `+`, `@` → `a`). Sent when the active quest list changes (checked every 5 s)
and every 60 s. The receiver shows it in the quest journal (`partyQuests.ws`).

`cleared` payload: `to|marker|x|y|z`: a fight marker that is disabled in the sender's save, within
150 m of `to`. `killed`: `to|hint|x|y|z`: one monster the sender killed there while `to` was away.
`need`: `to|gid|marker`: the sender has no copy of `to`'s monster; marker is the place of the
sender's that is cleared there, or `none`. The owner kills the monster if that marker is not
cleared in its own world, else answers `copy`: `to|gid|template|appearance` (space sent as `~`).

`down` payload: `1`. `up` payload: why the sender is standing again: `revived~by~<name>`, `respawned` or `died`
(spaces sent as `~`). Receivers keep the set of downed partners
for the notice and the all-down rule (`downed.ws`).

`focus` payload: `questKey|questTitle|owner` from the party leader only (`partyFocus.ws`): the
leader's journal Track picks the party focus. Receivers track it if their journal has it,
otherwise they follow it (minimap tracker shows the owner's objectives). Ignored from anyone
but the leader.

`quest` payload: `questKey|objectiveKey|questTitle|objectiveTitle|area|pinX|pinY|hasPin`,
titles with space → `~` and `|` → `/`, keys are `CJournalBase.baseName`, area is the
Remastered area name. Sent when the tracked quest, objective or highlighted pin changes,
and repeated every 15 s; receivers act only on a changed payload. Read-only: shown as a
notification and a waypoint (only in the same area); `trackpartner` tracks it if found.

Receiver rule for the monster block (same party, same area only): a known gid from its known
owner updates that monster. From anyone else it only counts if the claim is better: higher gen,
then the party leader, then the smaller name. An unknown gid is bound to the nearest unclaimed
hostile of that name within 25 m. If `offer` is our name, we take over: gen+1, and we report
it from the next packet on. No report for 2 s: we take over if we are within 40 m of it.

Damage for a monster with a gid is applied by its owner only; everyone else lowers their copy to
the reported hp. An owner sends no damage events for its own monsters.

Receiver rule for seq fields (kill, dmg, dev): the first packet seen from a player sets
the **baseline**, even when the seq is 0 (not applied: avoids replaying pre-join events);
only strictly increasing values after that are applied once each.

Sender rule for kill and dmg: one of each per packet, the rest queue. Damage merges per
monster, never across monsters. A killing blow is sent as a kill only, because damage that
arrives after its monster died would be applied to the nearest neighbour.

Both the client ASI's duplicate filter (identical UPDATE4 from the same sender is
dropped before it reaches script) and the server's self-echo (your own UPDATE4 comes
back with your own id) apply to every field here — see `LEARNINGS.md`.

## Lobby beacon (LAN discovery, UDP 40001)

Sent once a second by a game hosting a lobby (`HostRelay.cpp`) to the IPv4 broadcast address
and to `127.0.0.1`, port 40001. One tab-separated datagram, not part of the relay stream:

| # | Field | Example |
| --- | --- | --- |
| 0 | tag | `WOLOBBY` |
| 1 | beacon version | `1` |
| 2 | lobby name | `Kim's lobby` |
| 3 | relay UDP port | `40000` |
| 4 | players in the lobby | `2` |

A joining game also sends the single word `WOINFO` to the relay port; an in-game host answers
`WOINFO<TAB><host username>` (used to join the host's party automatically). The Go server
answers with its `-host` name, or not at all without one.

The lobby's address is the datagram's source address. Listeners ignore other tags or
versions and forget a lobby 4 s after its last beacon. The relay itself speaks exactly the
server protocol above (same opcodes, framing and field escaping).

## Debug channel

`WO_Send("dbg <text>")` → the client ASI writes `<text>` to
`bin/WitcherOnline/WitcherOnline.log` and does **not** transmit it. Script-side helper:
`WO_Dbg(text)` in `killSync.ws`. Used for traces readable outside the game; the live
reader workflow is described in `ARCHITECTURE.md` (Observability). Rate-limited traces
(`Puppet:` every 40 goal moves) are fine to keep;
per-event ones (`HandleRemoteDamage`, `FindSyncTarget` dumps) must be stripped or gated
before release.

## Adding a new synced field (checklist)

1. Append to the `wo_getN` gather in `client.ws` (keep order).
2. Add the matching `WO_Int/Str/Float(idx)` to the `WO_ApplyUpdateN` call.
3. Add the parameter (as `optional`) to `updatePlayerDataN`.
4. Update this table.
5. If the test bot should emit it, extend its `UPDATEN` builder in `server/testbot/bot.go`.
