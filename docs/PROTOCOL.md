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
| `UPDATE1A/1B` | 50 ms | full player state (73 fields) | `wo_get1` | `WO_ApplyUpdate1` → `updatePlayerData` |
| `UPDATE2A/2B` | 500 ms | appearance / CPC | `wo_get2` | `WO_ApplyUpdate2` → `updatePlayerData2` |
| `UPDATE3` | 100 ms | gwent / trade | `wo_get3` | `WO_ApplyUpdate3` → `updatePlayerData3` |
| `UPDATE4` | 50 ms | party / time / dialog / **sync** | `wo_get4` | `WO_ApplyUpdate4` → `updatePlayerData4` |

Server forwarding: `MOVE` and `UPDATE4` are relayed on receipt; `UPDATE1/2/3` are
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
| **17** | str | **killHint** (lowercased monster display name, "none") |
| **18–20** | float | **killX, killY, killZ** |
| **21** | int | **dmgSeq** (monotonic per sender; 0 = none) |
| **22** | str | **dmgHint** |
| **23–25** | float | **dmgX, dmgY, dmgZ** |
| **26** | float | **dmgAmount** (post-mitigation vitality+essence) |
| **27** | int | **devSeq** (dev command channel, test tooling; real clients send 0) |
| **28** | str | **devCmd** (`verb\|arg\|arg…`, "none"; applied once per seq increase, same party only, while `WO_DevCommandsEnabled()`) |
| **29** | int | **phitSeq** (hit relay, `hitRelay.ws`; monotonic per sender; 0 = none) |
| **30** | str | **phitTo** — username whose ghost was hit on the sender's game ("none") |
| **31** | str | **phitTypes** — raw pre-mitigation damage, `code:value/code:value`; codes 0 direct, 1 physical, 2 silver, 3 slashing, 4 piercing, 5 bludgeoning, 6 rending, 7 elemental, 8 fire, 9 force, 10 frost, 11 poison, 12 shock, 13 morale, 14 stamina ("none") |
| **32** | str | **phitHint** — attacker's lowercased display name ("none") |
| **33–35** | float | **phitX, phitY, phitZ** — attacker position on the sender's game |
| **36** | int | **monCount** (0–6; monster position block, rung 3; 0 when `MPGhosts_MonsterSync` is off) |
| **37+6k … 42+6k** | str, float×4, int | **monHint, monX, monY, monZ, monHeading (yaw °), monState** for monster k (k < monCount). State: 0 idle, 1 moving, 2 attacking (`CNewNPC.IsAttacking`). Variable length; always last. |

Receiver rule for the hit relay: applied only when `phitTo` is our own username, the
sender is in our party, and the seq increased (dev-channel baseline rule: first sight
sets the baseline even at 0). We pick our own copy of the attacker
(`WO_FindSyncTarget` at phitX/Y/Z + hint) and apply the raw types from it to
`thePlayer`, so our armour and the copy's attack power decide the final damage. Dropped
if we are dodging (`IsCurrentlyDodging`) or no local copy is found. One event per
packet; the sender queues up to 10.

Receiver rule for the monster block: only the **authority's** report is applied — the
lexicographically-smallest username (`StrCmp`) among you + your party — and only by
non-authorities, same party, same area. Each entry is matched to the nearest unclaimed
hostile within 25 m (sticky: a copy already bound to a report is preferred) and recorded
as a target that expires after 2 s without refresh. What then happens to the target is
decided on the receiver's own 50 ms tick, not per packet: puppeting on → forced follow
tree (`monsterPuppet.ws`); in combat → untouched; otherwise drift 15 % of the gap per
tick, capped at 0.25 m, X/Y only, deadzone 0.75 m, ignored above 30 m. See
`monsterSync.ws`.

Receiver rule for seq fields (kill, dmg, dev, phit): the first packet seen from a player sets
the **baseline** (not applied — avoids replaying pre-join events); only strictly
increasing values after that are applied once each. The dev channel baselines on the
first packet even when the seq is 0 (and so does phit), so a sender that idles at 0 gets its first real
command applied; kill/dmg still baseline on the first non-zero value.

Both the client ASI's duplicate filter (identical UPDATE4 from the same sender is
dropped before it reaches script) and the server's self-echo (your own UPDATE4 comes
back with your own id) apply to every field here — see `LEARNINGS.md`.

## Debug channel

`WO_Send("dbg <text>")` → the client ASI writes `<text>` to
`bin/WitcherOnline/WitcherOnline.log` and does **not** transmit it. Script-side helper:
`WO_Dbg(text)` in `killSync.ws`. Used for traces readable outside the game; the live
reader workflow is described in `ARCHITECTURE.md` (Observability). Rate-limited traces
(`MonSync` 1-in-20 after the first 5, `Puppet:` every 40 goal moves) are fine to keep;
per-event ones (`HandleRemoteDamage`, `FindSyncTarget` dumps) must be stripped or gated
before release.

## Adding a new synced field (checklist)

1. Append to the `wo_getN` gather in `client.ws` (keep order).
2. Add the matching `WO_Int/Str/Float(idx)` to the `WO_ApplyUpdateN` call.
3. Add the parameter (as `optional`) to `updatePlayerDataN`.
4. Update this table.
5. If the test bot should emit it, extend its `UPDATEN` builder in `WOTestBot.java`.
