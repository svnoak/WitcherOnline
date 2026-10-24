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
| 3 | **Monster position/health mirroring** | 🔶 prototype | Same monsters in the same place, so bombs / Northern Wind / oils can be planned around. Position-nudge prototype in `monsterSync.ws` (authority = smallest username, 35 % lerp per tick, UPDATE4 fields 27+). Not yet verified in-engine; see the rung-3 checklist in TESTING.md. |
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

## Toward rung 3 (planned)

The jump from "mirror events" to "mirror entities" needs:

1. **Stable cross-world identity** — today we match by proximity+name each event. Position sync needs a persistent handle: assign each synced monster a stable id derived from spawn position + type, shared once and reused.
2. **An authority rule** — for a shared monster, one client's copy is the source of truth for position/HP; the other interpolates. Simplest: whoever is closer / first-engaged owns it; renegotiate on disconnect.
3. **Position channel** — a higher-rate stream (like the 20 ms movement channel) carrying {monsterId, pos, hp} for engaged monsters only (cap the count).
4. **Local AI suppression on the non-owner** — freeze/cull the non-authoritative copy's navigation so it doesn't fight its mirrored position. This is the edge of rung 4.

**Decided 2026-10-23 (position-nudge vs. full-authority), measured with the test bot:**
position-nudge works only for monsters that are **not engaged**. For an engaged monster the
AI drives the animation while the nudge drives the position, so the wolf runs forward
while sliding sideways — unacceptable even with 20 Hz interpolation and capped steps.
Therefore rung 3 = **out-of-combat pack alignment** (`monsterSync.ws` skips in-combat
copies), and engaged monsters move to rung 4: the non-authority's copy stops running its
own AI and is driven by real movement actions toward the authority's reported position,
so animation and direction agree. Prototype branch: `rung4-monster-authority`.

## Open questions

- Multiple kills/damage events inside one 50 ms window: only the last is sent (coalesced). Fine so far; revisit if it matters.
- Cross-language parties: the name tie-breaker won't match, but proximity still does. Low priority.
- Loot/XP: a mirrored kill currently gives the observer no loot/XP (the monster just dies). Decide whether shared kills should grant partial rewards.
