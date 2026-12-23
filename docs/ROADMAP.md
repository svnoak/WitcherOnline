# Witcher Online — Remastered fork roadmap

Goal: evolve the mod **from parallel worlds to a single shared world**. Upstream
syncs player presence only; monsters, NPCs, and world state are each client's own.
This fork narrows that gap in increments.

## The ladder

| Rung | Feature | Status | Notes |
| --- | --- | --- | --- |
| 0 | Remastered 5.01 port | ✅ done | See [REMASTERED.md](../REMASTERED.md). Connection, sync, Gwent deck marshalling, strings, area API all working. |
| 1 | Party **kill sync** | ✅ working | A party member's monster kill kills the matching monster in your world. |
| 2 | Party **damage mirroring** | ✅ working | Hits mirror onto matching enemies → shared effective HP. Staggers stay local. |
| 2.5 | **Hostility-based targeting** | ✅ working | Sync to anything hostile that isn't immortal/invulnerable/unconscious/fist-fight. Bandits included; brawls & quest NPCs spared. |
| 3 | **Monster position alignment** | ✅ working (scoped down) | Same packs in the same place *before* a fight, so bombs / Northern Wind / oils can be planned around. `monsterSync.ws`: authority = smallest username, report on UPDATE4 fields 29+, idle copies drift toward the authority's positions; engaged copies are left alone (verified 2026-10-23: nudging an engaged monster looks like lag). HP stays with rung 2. |
| 4 | **Host-authoritative encounters** | 🔶 prototype | One client owns an encounter's monster AI; others render puppets. Movement puppeting verified 2026-10-24 on branch `rung4-monster-authority` (`monsterPuppet.ws`): the non-authority's copy is forced out of combat and follows an invisible goal at the authority's reported position with engine-driven pathing and animation. Not yet: puppet attacks / attack anims (needs a wire state field), shared aggro. |
| 5 | **Full AI puppeting** | ⬜ hard | Guests get a cleared map + the host's live NPCs/monsters projected. Months, not evenings. The four hard problems below. |

## Why rung 5 is hard (the four problems)

1. **Selective spawn suppression** — a guest must *not* spawn its own copy of what the host is projecting, but must still spawn everything the host isn't (ambient, other regions). Per-entity authority negotiation.
2. **Per-skeleton animation mapping** — projecting a monster means driving its animation state across the wire; every creature rig differs.
3. **Guest hit round-trip latency** — a guest's sword hit must travel to the host, resolve against the authoritative monster, and travel back, all within a believable window.
4. **AI targeting ghosts** — host-side AI must treat remote players (currently inert `MPEntity` ghosts) as real threats for aggro/targeting without breaking single-player assumptions.

## Current design (rungs 1–2.5)

- **Transport**: piggybacks the existing 50 ms `UPDATE4` state packet (kill fields + damage fields appended). The server relays packet fields blindly, so **no server changes** are needed — important because a friend connects to the host's unmodified server.
- **Matching**: proximity. `FindGameplayEntitiesInSphere` 15 m around the reported position; nearest eligible hostile wins, display-name as tie-breaker.
- **Safety**: party-only, same-area-only, toggle-gated (`MPGhosts_KillSync`); kill path never ignores immortality; damage path uses a non-forced `W3DamageAction`; protected actors (immortal/invulnerable/unconscious/fist-fight) are skipped.
- **Files**: `scripts/local/killSync.ws` (feature), `scripts/local/client.ws` (UPDATE4 send/receive), `scripts/local/areaCompat.ws` (area helpers).

## Rungs 3–4 as built (2026-10-23/24)

What the original plan asked for, and what we actually did:

1. **Stable cross-world identity** → not needed yet. Proximity + display-name matching,
   made *sticky* (a copy stays bound to its report while plausible), is enough for packs
   of identical monsters. A real id becomes necessary when two different monster types
   stand within 25 m of each other and swap; revisit then.
2. **Authority rule** → the party leader (2026-10-24, `authority.ws`; was the smallest username).
   In a lobby everyone auto-joins the host's party, so host = leader = authority. Decided per
   packet from party membership, so joins/leaves renegotiate for free. No "closest player
   owns it" logic; one authority for the whole party is simpler and sufficient.
3. **Position channel** → no new channel. Up to 6 hostiles within 40 m ride on the existing
   50 ms UPDATE4 (variable-length tail). The ASI's duplicate filter keeps idle packets cheap.
4. **Local AI suppression** → this is where the real decision happened:
   - **Position-nudge** (teleport-lerp the copy) was measured with the test bot: the AI
     drives the animation while the nudge drives the position, so an engaged wolf runs
     forward while sliding sideways. Unacceptable even at 20 Hz with capped steps.
     Kept only for **idle** copies (rung 3 as shipped).
   - **Puppeting** (rung 4): suppress the copy's AI and let the engine move it. Script
     movement actions are rejected on NPCs and a bare forced follow tree is ignored; the
     recipe that works is a `CAIFollowAction` inside `CAICombatModeActionDecorator`
     forced at `BTAP_AboveCombat`, chasing an invisible tagged goal entity. Verified: the
     puppet leaves combat, holds the authority's offset, follows, and resumes its own AI
     within 2 s of the report stopping.

## Next steps (rung 4 → 5), in order

1. ~~**Puppet attacks / animation state.**~~ Done 2026-10-24: the report carries heading +
   state (idle/moving/attacking) per monster; the puppet plays its own attack via the swap
   recipe (see LEARNINGS). Left: confirm facing by eye; shorten the swap gap (re-force
   follow on attack end instead of a fixed 1.5 s) so the wolf's own AI never flickers on.
2. **Config entry for puppeting** (`MPGhosts_MonsterPuppet` + w3strings) instead of the
   runtime-only dev toggle; default off until the two-machine test passes.
3. **Two-machine test** with a friend on `rung4-monster-authority`: latency, authority
   hand-over when the authority leaves, and what a puppet looks like for the *authority*
   (their wolves fight them; the friend's copies follow).
4. **Shared aggro / AI targeting ghosts** (hard problem #4): the authority's monsters only
   ever fight the authority. For the friend to be attackable, the authority's game must
   treat the friend's `MPEntity` ghost as a threat. Likely a temporary attitude group on
   the ghost plus a hit relay from the authority to the friend.
   **Targeting verified 2026-10-24** with the bot: `sharedAggro.ws` (dev toggle
   `aggro 0–3`) uses vanilla's `ForceTargetQuest` recipe (pair attitude hostile,
   `NoticeActor`, `ForceTarget` event) and makes the ghost gameplay-visible. Forced
   wolves retarget the ghost within 50 ms and keep biting it; unforced ones still pick
   the player (+600 bonus). The bot stands 3 m away (`offset`) and mirrors the player's
   gear (`gear`) so its ghost is visible.
   **Decision 2026-10-24: stay as close to vanilla as possible, re-evaluate on hit.**
   Wolves select targets natively; vanilla's script target task never runs on them (see
   LEARNINGS). So aggro mode 1 re-evaluates on every hit, ours or a friend's synced one:
   the script scores the player and each party ghost with vanilla's formula (distance,
   +600 for any player, +100 for the hitter, +50 for the current target) and applies the
   winner with `ForceTarget` / `UnforceTarget`, at most once per second per monster. A
   wrapped `EvaluatePotentialTarget` also gives ghosts the player's +600 for monsters that
   do use the script task. No fixed split; forced modes 2/3 stay as test tools.
   **Verified in-engine 2026-10-24:** a bot hit moved a wolf from the player to the ghost
   (1352 vs 1476, switch within 35 ms); the player's hit on that wolf won 1557 vs 1547,
   released the force, and native selection put it back on the player 1.4 s later.
   **Hit relay verified 2026-10-24** (`hitRelay.ws`, UPDATE4 fields 29–35):
   a monster hit on a party ghost is sent to that member with raw damage per type; their
   game applies it from its own copy of the attacker, so their armour decides, and drops
   it if they are dodging (verified: 6 of 10 test bites dropped mid-roll). Wolf bites on the bot's ghost
   reached the bot ~130 ms later (rending 138–165 raw); a bot `hitme 150` cost the player
   189 vitality via their own wolf. Our own hits/kills are now sent for every hostile creature
   (attitude rule), not only `IsMonster()`, so wolves count.
   Next: authority gating. Today the authority is only used by the rung-3/4 monster
   block: the lexicographically smallest username in the party (`WO_MonsterAuthority`).
   Aggro and hit relay still run on every game with the toggle on.
5. **Release hygiene:** `WO_DevCommandsEnabled()` → false, strip per-event `WO_Dbg`,
   decide whether the bot stays in the repo.
6. **Selective spawn suppression** (hard problem #1) only once 1–4 hold up with a friend.

### Smaller TODOs

- **Lobbies** (2026-10-24, `HostRelay.cpp` + `lobby.ws`): in-game host, LAN beacon, main
  menu "Lobby" list, Escape-menu "Open lobby". Next: a second PC on the LAN; a host should
  see who is in the lobby; auto-party verified only with two real games (not yet); a way to
  type an IP for internet play (the menu has no
  text field: config.xml or console for now); port forwarding help or NAT traversal; the
  harmless `receive error … WSACancelBlockingCall` logged on every server switch.
- After a **server restart** a running game keeps sending (server re-accepts it) but
  applies nothing it receives: remote players time out ("disconnected"), dev commands
  never arrive. Seen 2026-10-24; the client logs only its first 5 receive errors
  (`receive_from: … forcibly closed`), so whether the receive loop keeps failing is
  unknown. Workaround: restart the game after restarting the server.

- ~~`killSync.ws` sent our kills/damage only for `IsMonster()`~~ — fixed 2026-10-24: now
  the attitude rule (`WO_IsNudgeableMonster`), evaluated before the wrapped event.

- ~~Kill/damage seq baseline swallows a sender's first event~~ — fixed 2026-12-22, together
  with area hits piling all their damage on one monster, all but the last kill of a 50 ms tick
  being lost, and a killing blow also hurting a neighbour. Not yet run in-engine.
- The `HandleRemoteDamage`/`FindSyncTarget` traces fire on every packet, not per event.
- `start-testbot.cmd` still runs the bot in the foreground; the headless launch is
  `server\bin\testbot.exe 127.0.0.1 40000 AAABot < NUL > bot.log`.
- Loot for mirrored kills (see Open questions). XP is already granted: verified 2026-10-24.
- Downed (`downed.ws`) polish: the partner sees your ghost standing, not lying (no downed pose is
  synced); monsters on the partner's side keep targeting a downed ghost; Geralt stands up after the
  knockdown animation instead of staying on the ground.

## Open questions

- Can a puppet's attack damage a guest? If not, guests are invulnerable in co-op, because the
  hit relay is off there. Settled by the guest fight checklist in TESTING.md.
- Fights away from the leader (over 40 m) are not synced at all: each game runs its own copy.
- Kill and damage events are sent in one packet each; a lost datagram loses the event.
- Cross-language parties: the name tie-breaker won't match, but proximity still does. Low priority.
- Loot: a mirrored kill drops the monster's own loot on the observer's side? Not checked yet. XP is granted in full by vanilla, because the mirrored `Kill()` names thePlayer as attacker (verified 2026-10-24: +2 XP per level-1 wolf on each side).
