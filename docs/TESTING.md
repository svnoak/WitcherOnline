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
keywords like `map`/`hint`) and against-vanilla type/signature drift. Keep
`DBGConsoleOn=true` in `bin/config/base/general.ini` for console access.

## Layer 4 — integration via the test bot (semi-automated)

`WOTestBot` is a headless fake player speaking the real protocol through the real
server, so party/area/sequence gating is exercised end to end — solo. See
`ARCHITECTURE.md`. Launchers: `start-server.cmd`, `start-testbot.cmd`.

Drive the bot without alt-tabbing by writing to `server/tools/botcmd.txt` (it polls
the file, runs each line, clears it). Commands: `follow <name>`, `party <name>`,
`kill`, `dmg <amount>`, `killin <sec>`, `dmgin <sec> <amount>`, `assist on|off [amt]`,
`log on|off`, `status`, `quit`. Assist mode auto-emits damage while the followed
player is in combat (default on).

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

## What is deliberately NOT tested

- WitcherScript logic beyond "does it compile + does the smoke loop behave" — no unit
  layer exists for it.
- Real two-machine play (latency, NAT) — needs a second player; the bot approximates
  the protocol but is same-host.
- Rendering/animation of ghosts — visual, eyeball only.
