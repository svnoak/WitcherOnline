# Testing strategy

WitcherScript runs **only inside the game engine** — there is no offline harness for
`.ws`. So testing is layered: cheap automated checks for what *can* run headless, and
a scripted integration loop (the test bot) for everything that can't. The regressions
this project actually hits are: new reserved keywords, API/signature drift, wire field
misalignment, and behavioral bugs — matched to the layers below.

## Layer 1 — build check (automated, fast)

```
check-build.cmd
```

Compiles the client ASI (C++), the server, the test bot, and runs the server unit
tests. Catches the **signature/keyword/link** class of regressions immediately. Run
before every commit. Does **not** compile WitcherScript (see layer 3).

## Layer 2 — server unit tests (automated)

`server/tests/WOServerTest.java` — reflection-based tests of the pure helpers most
likely to corrupt the wire silently: `escapeField`/`unescapeField` round-trip,
`isInteger`, `isUpdateOpcode`, `normalizeIp`. Run by `check-build.cmd`, or alone:

```
java -cp server\tests WOServerTest
```

Add a case here whenever you touch packet framing or validation.

## Layer 3 — script compilation (manual, in-engine)

Launch the game. The engine recompiles `mods/modWitcherOnline` scripts and reports
errors with file:line. This is the only check for WitcherScript syntax (reserved
keywords like `map`/`hint`/`def`; a string literal may not end in a backslash) and
against-vanilla type/signature drift. Keep
`DBGConsoleOn=true` in `bin/config/base/general.ini` for console access.

## Layer 4 — integration via the test bot (semi-automated)

`WOTestBot` is a headless fake player speaking the real protocol through the real
server, so party/area/sequence gating is exercised end to end — solo. See
`ARCHITECTURE.md`. Launchers: `start-server.cmd`, `start-testbot.cmd`.

Drive the bot without alt-tabbing by writing to `server/tools/botcmd.txt` (it polls
the file, runs each line, clears it). Commands: `follow <name>`, `party <name>`,
`kill`, `dmg <amount>`, `killin <sec>`, `dmgin <sec> <amount>`, `assist on|off [amt]`,
`spawnmon [hint] [offX] [offY]`, `stopmon`, `log on|off`, `status`, `quit`. Assist mode
auto-emits damage while the followed player is in combat (default on). `spawnmon`
reports a fake monster at (followed player + offset, default +5 m on X) in every
UPDATE4 until `stopmon`; `start-testbot.cmd` names the bot `AAABot` so it sorts
before your username and becomes the position authority (your game is the nudger).

Read results from `bin/WitcherOnline/WitcherOnline.log` (the `WO_Dbg` trace) rather
than in-game notifications — the notification queue lags badly under load and hid a
real result for us. The log is instant and complete.

### Smoke checklist (run after any sync change)

1. **Connect**: load a save → server logs "Accepted username", welcome message shows.
2. **Party**: bot appears in the party HUD.
3. **Kill sync**: `kill` while near a living monster → it dies; log shows the match.
4. **Damage sync**: fight wolves with `assist on` → log shows `ApplySyncedDamage … hpBefore/hpAfter`, they die faster.
5. **Human safety**: start a **fist fight** → log shows `SKIP protected (…fistfight)`; the brawler goes unconscious, not dead.
6. **Non-combatant safety**: stand among neutral townsfolk during a sync event → none are targeted (not hostile).

### Bot-driven testing (one person plays, the bot does the typing)

The bot can issue **dev commands** to your game (`devCmd.ws`, UPDATE4 fields 27/28).
Anything written to `botcmd.txt` as `cmd <verb> <args…>` reaches `WO_RunDevCmd` as
`verb|arg|arg`; `spawn [template] [count] [dist]` is a shortcut for `cmd spawn …`.
Verbs today: `spawn`, `dbg`, `nudgetest`, `killnearest`, `dmgnearest`. Adding a mechanism
= one branch in `WO_RunDevCmd` (parameters via `WO_DevArg*` with defaults); the bot needs
no change. The channel is gated by `WO_DevCommandsEnabled()` — **set it to false before
release**. A typical driven session:

```
spawn wolf 2 4        # two hostile wolves 4 m in front of the player
spawnmon wolf 5 0     # bot (authority) reports a wolf 5 m beside the player → nudges
stopmon
cmd dmgnearest 80     # damage-sync path on the nearest hostile
```

### Rung 3 checklist (monster position nudge)

Prerequisite: enable **Sync Party Monster Positions (experimental)** in Options → Mods
(`MPGhosts_MonsterSync`, default off). It stays off in `dx12user.settings` until you flip it.

1. **Compile**: launch the game; `monsterSync.ws` must compile (new file, new exec commands).
2. **Solo nudge, no bot**: stand near a hostile (wolves), console `testnudge 5 0`.
   Log shows `MonSync 'none' -> 'Wolf' drift=… nudged to (…)`; repeat → drift shrinks ~35 % per call.
   `testnudge 0 0` with the wolf within 1 m → `hold` (deadzone). Nothing hostile nearby → `no match`.
3. **Authority**: with the bot in your party, console `monauth` → log says `authority='AAABot'`.
   Without the bot it says your own name (you would be authority → receiver skips, by design).
4. **Bot-driven nudge**: `spawn wolf 2 4` then `spawnmon wolf 5 0` in `botcmd.txt`. The log
   shows `MonSync 'wolf' -> 'Wolf' drift=… new target` / `target refreshed` on each bot report
   and `MonSync tick: 1 copies sliding, … steps total` about once a second while the copy
   moves. The matched wolf slides toward the point 5 m beside you. `stopmon` ends it.
   Measured 2026-10-23: drift hovers at 1–2.5 m (the wolf's AI pulls it back toward the
   player while the nudge pulls it out) at ~14 steps/s — that tug-of-war is the
   position-nudge-vs-authority data point. Note the first dev command after the bot joins is
   swallowed by the per-sender sequence baseline unless the sender idled at seq 0 first.
5. **Gates**: toggle off → no `MonSync` lines at all. `party` the bot to someone else →
   `SKIP not same party`. Expect `SKIP (I am authority …)` if the bot's name sorts after yours.
6. **Safety**: fist fight / neutral NPCs are never moved (same eligibility rule as kill sync).

### Rung 4 checklist (monster puppeting, branch `rung4-monster-authority`)

`monsterPuppet.ws` + hooks in `monsterSync.ws`/`devCmd.ws`. Runtime toggle only.
Verified 2026-10-24 with mode 0 (follow tree in `CAICombatModeActionDecorator`,
`BTAP_AboveCombat`). Use a **15 m** goal so "puppeted" and "attacking you" are
unmistakable on screen.

1. **Compile**: launch; `monsterPuppet.ws` must compile.
2. `spawnmon wolf 15 0`, `spawn wolf 2 8`, wait a few seconds, then `cmd puppet 1`
   (bot) or console `puppet 1` → notification "monster puppeting ON (mode 0)".
3. Log: `Puppet: mode 0 acquired 'Wolf' forceId=… inCombat=1`, then within ~1 s a goal line
   with `inCombat=0`, and drift falling to < 2 m within a few seconds. On screen: one wolf
   breaks off, runs 15 m to your side with a normal run animation and holds that offset as
   you walk; the other wolf keeps fighting you. Sprinting away can outrun the 25 m match
   radius → `released` then re-`acquired` when it catches up (expected).
4. Hit the puppet: damage sync still mirrors (`ApplySyncedDamage`), kill sync still kills it.
5. `stopmon` → within 2 s `Puppet: released 'Wolf'` and it resumes attacking you.
6. `cmd puppet 0` releases everything at once; `cmd puppetmode N` switches recipe (releases all).
   Known non-working recipes, kept for reference: bare follow tree at `BTAP_Emergency`
   (accepted, ignored); script-issued `ActionMoveToAsync` (rejected on NPCs).

## What is deliberately NOT tested

- WitcherScript logic beyond "does it compile + does the smoke loop behave" — no unit
  layer exists for it.
- Real two-machine play (latency, NAT) — needs a second player; the bot approximates
  the protocol but is same-host.
- Rendering/animation of ghosts — visual, eyeball only.
