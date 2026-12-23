# Testing strategy

WitcherScript runs **only inside the game engine** — there is no offline harness for
`.ws`. So testing is layered: cheap automated checks for what *can* run headless, and
a scripted integration loop (the test bot) for everything that can't. The regressions
this project actually hits are: new reserved keywords, API/signature drift, wire field
misalignment, and behavioral bugs — matched to the layers below.

## Layer 1 — build check (automated, fast)

```bat
check-build.cmd
```

Compiles the client ASI (C++), the Go server and the Go test bot, and runs the Go
tests. Catches the **signature/keyword/link** class of regressions immediately. Run
before every commit. Does **not** compile WitcherScript (see layer 3).

## Layer 2 — server and bot tests (automated)

```bat
cd server && go test ./...
```

`relay_test.go` covers the relay rules (ids, usernames, forwarding, verbatim fields, bans);
`testbot/bot_test.go` pins the bot's UPDATE4 fields to the numbers in PROTOCOL.md. Add a case
whenever you touch packet framing or a field.

## Layer 3 — script compilation (manual, in-engine)

Launch the game. The engine recompiles `mods/modWitcherOnline` scripts and reports
errors with file:line. This is the only check for WitcherScript syntax and
against-vanilla type/signature drift. The compiler rules that have bitten us (reserved
words, struct-on-call-result, array ownership, no ternary, …) are collected in
[LEARNINGS.md](LEARNINGS.md); scan new code against that list before launching. Keep
`DBGConsoleOn=true` in `bin/config/base/general.ini` for console access.

## Layer 4 — integration via the test bot (semi-automated)

`server/testbot` is a headless fake player speaking the real protocol through the real
server, so party/area/sequence gating is exercised end to end — solo. See
`ARCHITECTURE.md`. Launchers: `start-server.cmd`, `start-testbot.cmd`.

Drive the bot without alt-tabbing by writing to `server/tools/botcmd.txt` (it polls
the file, runs each line, clears it). Commands: `follow <name>`, `offset <x> <y>` (where the bot stands
relative to you, default 3 m on X), `gear on|off` (copy your equipment so the bot's
ghost is visible; default on), `party <name>`,
`kill`, `dmg <amount>`, `killin <sec>`, `dmgin <sec> <amount>`, `assist on|off [amt]`,
`spawnmon [hint] [offX] [offY]`, `stopmon`, `log on|off`, `status`, `quit`. Assist mode
auto-emits damage while the followed player is in combat (default on). `spawnmon`
makes the bot the owner of a monster at (followed player + offset, default +5 m on X)
until `stopmon`; your game puppets its nearest copy of that name. See "Shared fight checklist".

The bot's assist mode defaults to **on** every time it starts — turn it off (`assist off`)
before any position/puppet test or it kills the wolves in seconds.

Read results from `bin/WitcherOnline/WitcherOnline.log` (the `WO_Dbg` trace) rather
than in-game notifications — the notification queue lags badly under load and hid a
real result for us. The log is instant and complete, and is truncated at each game start.

### MCP server (`server/mcp`): Claude in the second seat

`.mcp.json` registers it, so Claude Code started in this folder **on the PC that runs the game**
offers to use it. Approve it once, and correct the `-game` path there if the game is installed
elsewhere. It needs Go 1.24+; check with `/mcp`.

| Tool | What it does |
|---|---|
| `status` | what is running, and when the game last wrote its log |
| `start_bot`, `stop_bot` | fake partners; several at once are fine |
| `bot_command` | every bot command below: spawn monsters, hand them over, `say <text>` on your screen |
| `start_server`, `stop_server` | only needed when a bot must host and lead |
| `wait_for_log` | waits for a log line and returns what led up to it: following a fight live |
| `read_logs` | game, server and bots in one timeline |

A session: open a lobby from the Escape menu, tell Claude which checklist to run, and play.
The server and bots stop when Claude Code closes. While they run, `check-build.cmd` cannot
replace their programs in `server/bin`.

Claude cannot see the screen, start the game or type in its console: tell it what you saw
afterwards. The game must be running with `WO_DevCommandsEnabled()` on for spawning.

### Live log reader (two-seat loop)

The same by hand, without MCP.

The fastest loop we found: **one seat plays, the other seat tails the logs and drives
the bot.** The second seat can be a person or an AI assistant with shell access. Start
the server and the bot headless, then watch all three logs through one filter:

```bat
server\bin\server.exe -dir server < NUL > server.log
server\bin\testbot.exe 127.0.0.1 40000 AAABot < NUL > bot.log
tail -F server.log bot.log "F:\…\The Witcher 3\bin\WitcherOnline\WitcherOnline.log" ^
  | grep --line-buffered -E "Accepted username|dev cmd #|startup|DevCmd|DevSpawn|Puppet:|Mon:|BLOCKED|error"
```

The second seat writes commands to `botcmd.txt`, reads what the code did, and asks the
player what the screen showed. Keep "no match"/"SKIP" lines out of the filter once the
plumbing works — they fire every few seconds. Everything that bit us doing this is in
[LEARNINGS.md](LEARNINGS.md).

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
Verbs today: `spawn`, `dbg`, `monlist`, `killnearest`, `dmgnearest`, `puppet` (0/1),
`puppetmode` (0–4; rung-4 branch), `aggro` (0–3), `aggroprobe`. Adding a mechanism
= one branch in `WO_RunDevCmd` (parameters via `WO_DevArg*` with defaults); the bot needs
no change. The channel is gated by `WO_DevCommandsEnabled()` — **set it to false before
release**. A typical driven session:

```text
spawn wolf 2 4        # two hostile wolves 4 m in front of the player
spawnmon wolf 5 0     # the bot runs one of them, 5 m beside the player (needs `lead`)
stopmon
cmd dmgnearest 80     # damage-sync path on the nearest hostile
```

### Shared fight checklist (`authority.ws`, `monsterSync.ws`)

**Not yet run.** One PC is enough: the bot plays the partner. Filter the log on `Mon:`, `Puppet:`,
`Aggro:` and `HitRelay:`. Console `monlist` logs every shared monster with its owner.

Setup: start `start-guest-test.cmd`; in the game console `wojoin 127.0.0.1`; in the bot window
`assist off`, `lead`. Your log: `Authority: per-monster ownership 1`. (With `lead` the bot wins a
claim that both sides make at once, which steps 1 to 3 need.)

1. **The partner moves a mob on your screen.** Bot: `spawnmon wolf 10 0`, then `spawn wolf 1 8`.
   Your log: `Mon: bind 'Wolf' to AAABot-…`, `Puppet: mode 0 acquired`. The wolf ignores you and
   runs to 10 m beside you. Then `monmove -10 0`, `monmove 0 10`: it runs there each time.
2. **It attacks, but only for show.** `monmove 1.5 0`, `monstate 2`: it bites every ~1.5 s and you
   lose no health (`swing of 'Wolf' at us ignored`, if the engine registers the bite at all).
3. **Health follows the owner.** `monhp 0.4` → its health bar drops to 40%. `monstate 3` → it dies.
4. **You take it over and it hurts you.** Repeat step 1, then bot `give`. Your log: `Mon: TAKE 'Wolf' …
   gen 2 (offered)`; bot: `Kim took … over`. The wolf turns on you, and its bites take health and
   can be dodged and parried like any other.
5. **You hand one over.** Bot: `stopmon`, `take on`, `offset 3 0`. `spawn wolf 1 8`, let it attack
   you (`Mon: claim`), then walk away from the bot's ghost, or let the bot hit it (`dmg 30`) while
   the ghost is nearer. Log: `Aggro: re-eval … -> ghost:AAABot`, `Mon: offer … to AAABot`, then
   `now run by AAABot`. The bot then holds it where it stood; `give` returns it.
6. **Split fight.** `spawn wolf 4 8` with `take on`: `monlist` shows some owned by you and some by
   AAABot, and each wolf has exactly one owner.
7. **The partner vanishes.** While the bot runs a wolf, close the bot: within 2 s
   `Mon: TAKE … (owner silent)`.
8. **Splash damage on a partner.** `take off`, `cmd aggro 3` (`cmd aggro 1` afterwards), `spawn wolf 1 8`: it bites the
   ghost and the bot logs `HIT on my ghost`.
9. **Area damage.** Hit three wolves of the bot's (`spawnmon` three times, `spawn wolf 3 8`) with one
   Igni: one `DMG report` per wolf, each with a different `#gid`.

10. **A place the partner cleared.** First `spawn wolf 2 20` and at once `killed wolf`: exactly one
    dies (none if both had already noticed you: they are a shared fight by then).
    Then `cleared`: the rest die within a few seconds (`World: … dies here too`), with the notice
    "Your partner has already cleared this place" and no XP. The bot keeps that place cleared
    until it is restarted.
11. **A monster only the partner has.** No wolves near; bot: `lead`, `spawnmon wolf 6 0`. After 1.5 s
    the bot logs `EVENT … need` and `copy`, your log `World: created 'Wolf'`, and the wolf stands
    6 m beside you. `give` makes it a real enemy; `stopmon` before that removes it.
12. **The real template.** Own a wolf (step 5, `take off`) and look for `cannot share … no template in`
    when a partner needs it: it tells what the engine calls the template. Needs a second PC.

With two PCs, take two saves where only one has cleared a bandit camp, a monster nest and a guarded
treasure, and let the other walk there first alone, then together. Also check: both start hitting the same pack in the same second; one player walks
100 m away and starts another fight; one player goes down in the middle of a fight.

The puppet recipe itself was verified 2026-10-24 (mode 0: follow tree in
`CAICombatModeActionDecorator`, `BTAP_AboveCombat`). `cmd puppet 0/1`, `puppetmode N`, `atkmode N`,
`atktest` and `evtprobe` remain for experiments.

### Shared aggro checklist (branch `rung4-monster-authority`)

Run 2026-10-24, all modes behaved as listed below. On screen a forced wolf ran to the
(now visible, gear-mirrored) bot and bit it; the bot played a small reaction and lost no
health. Two cleanup bugs found in mode 0 (wolf↔ghost hostility left on one side, probe
made the ghost visible while off) are fixed. The probe fix is verified (`visible=0` while
off), and so is the two-sided attitude reset (mode 2 → 0: both wolves `att=friendly
dangerous=0`, ghost hidden and out of combat).

`sharedAggro.ws`, runtime toggle only. Here your game runs the wolves' real AI and the
bot's ghost stands in for the friend. The bot stands **3 m** from you, so a wolf biting
the ghost is visibly not biting you. Keep puppeting off (`cmd puppet 0`) and no `spawnmon`.
Filter the log on `Aggro:`.

1. **Compile**: launch; `sharedAggro.ws` must compile.
2. `assist off`, `spawn wolf 2 8`, then `cmd aggroprobe` → each wolf shows `att=hostile`
   toward the player but not toward `ghost:AAABot`, and the ghost `visible=0`. Baseline.
3. `cmd aggro 1` (vanilla parity) → `ghost 'AAABot' made gameplay-visible`, then one
   `linked … forced=0 att=hostile dangerous=1` per wolf. A party ghost now gets the
   player's +600, so each wolf should pick **whichever of you is closer** when it engages
   (compare `dPlayer`/`dGhost` on the `linked` line with the `target` line). Use
   `offset 8 0` and face the bot when spawning to put wolves nearer the ghost.
   Hit re-evaluation: `dmg 30` from the bot → `ApplySyncedDamage`, `hit credit …`, then
   `re-eval 'Wolf' hit by ghost:AAABot current=player scores: player=… ghost:AAABot=… -> X`.
   With the bot at `offset 1.5 0`, the bot's +100 should usually beat your +50 and the
   wolf switches (`target player -> ghost:AAABot`). Your own sword hit logs the same line
   with `hit by player` and pulls it back (verified 2026-10-24: 1557 vs 1547, back on you
   1.4 s after the force was released). Wolves select targets natively, so the first
   pick at engage time is the engine's, not this formula (see LEARNINGS).
4. `cmd aggro 2` (split) → every second wolf `forced=1`, then
   `'Wolf' target player -> ghost:AAABot`. On screen that wolf runs to the bot's ghost and
   attacks it (`ATTACKING ghost:AAABot`). Bites hit nothing: the ghost is invulnerable.
5. `cmd aggro 3` → all wolves on the ghost; you can walk away unattacked. A wolf that is
   still idle when forced shows `target none` and goes for the ghost once it engages
   (seen after ~20 s); the force is not lost.
6. Watch `ghostInCombat=1` in the target lines: the ghost's own AI enters combat as soon
   as a forced wolf engages it (seen every run) and leaves it when the fight ends. No
   movement break observed yet.
7. `cmd aggro 0` → `unlinked … (aggro off)` per wolf; they return to you and the ghost is
   hidden again.

In a lobby, mode 1 is always on and a wolf that turns to a ghost is handed to that player
("Shared fight checklist"). Not covered yet: the dismount path in `remotePlayer.ws`, which re-hides the ghost until the next respawn.

### Hit relay and event channel checklist (`hitRelay.ws`, `eventChannel.ws`, UPDATE4 fields 29–33)

Run 2026-10-24 on the event channel: three back-to-back `hitme` events from the bot were
applied once each, in order, and acked (~330 ms each, bounded by the bot's 250 ms send
rate); three wolf bites on the bot's ghost reached it ~30 ms after the bite, no gaps.
Mirrored kills (`kill` from the bot) log `KillSync: we killed … -> 0` and send nothing
back (the cascade fix), and award XP (`xp 698 -> 700`). Dodge grace window (200 ms after
a roll) is in but not separately tested.

Run 2026-10-24: steps 2 and 3 passed (bites relayed in ~130 ms; `hitme 150` → vitality
2228 → 2039). Step 4 passed: of ten `hitme 10` while rolling on and off, six logged
`DODGED locally` and four landed (1 vitality each after armour).

A monster hit on a party member's ghost is relayed to that member, whose game applies
it from its own copy of the monster. Filter the log on `HitRelay:`.

1. **Compile**: launch; `hitRelay.ws` must compile.
2. **Send side** (your game → bot): `cmd aggro 3`, `spawn wolf 2 8`. Each bite on the
   bot's ghost logs `HitRelay: 'Wolf' hit ghost of 'AAABot' types=6:… -> event #N` (codes in
   PROTOCOL.md), and the bot logs `HIT on my ghost (event #N from Kim): …`. No lines at all
   means the engine never processes a hit on the invulnerable ghost.
3. **Receive side** (bot → your game): with a hostile near you, `hitme 150` → your game
   logs `HitRelay: #N from AAABot 'Wolf' types=1:150.0 vitality A -> B` and you take a
   light hit. `-> NO local attacker` means no eligible hostile within 15 m of you.
4. **Local defence**: `hitme 150` while dodging → `-> DODGED locally`, no damage.
5. **Our hits/kills on beasts are sent**: fight wolves with `assist off`. The bot logs
   `DMG report #N from Kim: wolf amount=…` per hit and `KILL report #N … wolf` per kill;
   your log shows `KillSync: we killed 'Wolf' -> 1 (1 = sent)`. Verified 2026-10-24 for
   damage (21 reports, two wolves); kills were dropped then (OnDeath runs after death,
   see LEARNINGS); fix verified the same day (`KILL report #1 … wolf`, ~110 ms).

### Quest visibility checklist (`questShare.ws`, event type `quest`)

Read-only. Filter the log on `QuestShare:`; the bot logs your quest events as `EVENT … quest`.

Run 2026-10-24, all steps passed in the log: your tracked quest reached the bot 42 ms after
loading (`Q001 Find Yennefer`, Lilac and Gooseberries); `questme` gave `in my journal: no` and
a waypoint 20 m east; `questme Q001~Find~Yennefer …` gave `yes, active` (so
`GetEntryByString` accepts `baseName`); `trackpartner` tracked it. Confirmed by eye: the
"Meet me at the inn" notification and a green waypoint pin on the minimap.

1. **Compile**: launch; `questShare.ws` must compile.
2. **Send**: with the bot in party, your game logs `QuestShare: tracking changed -> key|…`
   within a second of loading, and the bot logs `EVENT #N from Kim: quest …`. Switch the
   tracked quest in the journal → a new event within ~1 s.
3. **Receive**: `questme` → notification "AAABot: Bot Test Quest - Follow the bot", a
   waypoint 20 m east of you on the map, and `QuestShare: AAABot tracks … | in my journal: no`.
4. **Same quest**: copy your own quest key from step 2's log, `questme <thatKey>` → the log
   says `in my journal: yes, active`; console `trackpartner` (or `cmd trackpartner`)
   → `now tracking …`. This is also the check that `GetEntryByString` accepts `baseName`.
5. **Pin cleanup**: a second `questme` with another objective moves the waypoint; the old
   one disappears.

### Party quest log checklist (`partyQuests.ws`, event type `qlist`)

1. Your log: `QuestList: my active quests changed, N quests`; the bot logs
   `EVENT … qlist ver|0|1|key^title^type;…`.
2. Bot `questlistme` → your log `QuestList: AAABot has 3 active quests`.
3. Open the journal → `QuestList: journal shows 3 party quests`; categories "Party quests"
   (Lilac and Gooseberries, which you share) and "AAABot's quests" (two bot-only quests).
   Select an entry → details text; Track on a shared one tracks your copy, on a bot-only one
   shows "You don't have this quest".

Run 2026-10-24: steps 1–3 passed; the quests appeared and tracking worked. Not shown yet:
objectives (the payload carries titles only). The menu honours `originalCat`: "Party quests"
landed right below Completed, "AAABot's quests" below it; tracking your own Lilac and
Gooseberries also highlights its Party quests entry. Objectives verified the same day: shared
quests show your own steps (vanilla UpdateObjectives), partner-only quests show the sent steps
with status and counts ("Kill wolves 2/5").

### Party focus and follow checklist (`partyFocus.ws`, event type `focus`)

1. As party leader, Track any quest in the journal (own, Party quests or a partner's) →
   `PartyFocus: '<title>' … set by Kim`, the bot logs `EVENT … focus …`, and "In progress"
   at the top of the journal shows a shortcut to it.
2. Track a quest only a partner has → `following <owner>'s quest`: the minimap tracker shows
   that quest's title (vanilla colour by type) and active objectives; your own entries lose
   the tracked marker. Tracking any quest of your own ends following.
3. A partner's waypoint shows where the owner tracks it (`questme <key> …` from the bot).
4. Receive side without a second game: `cmd focustest|<key>|<title>|<owner>` (~ = space).

Run 2026-10-24: all four passed by eye. Known limits: the journal cannot track nothing, so
while following your own last quest keeps its highlighted map markers and the fullscreen
map panel. Partner pins: dynamic map pins do not show on a spawned FX entity (`pinmode`
1–3) but do show on a spawned NPC, so the default (`pinmode` 4) is a QuestObjective pin on
an invisible, inert ghost-template NPC (verified by eye). Mode 0 is the old green waypoint.
Map screen (verified 2026-10-24): hover box "<name>'s quest: <title>" over the objective,
tracked ring while following. Known limit: the pin gets a legend category of its own (named
after its label), because its pin type QuestObjective is not a quest pin type (own pins carry
their quest type, e.g. ChapterQuest). Parked fix, untested: pin type SideQuest plus a legend
quest-list entry (SendAllQuests wrap).

### Lobby checklist (`HostRelay.cpp`, `lobby.ws`)

Stop the server first if it runs on the same machine (port 40000), or set
`<HostPort>` in config.xml. The bot (`127.0.0.1 40000`) then joins whatever listens there.

1. Main menu shows "Lobby" after Continue; it lists LAN lobbies (log: `Lobby: list -> …`).
2. Continue opens a lobby (log: `host: lobby 'Kim's lobby' open on UDP port 40000`, then
   `host: <name> joined as id N`) and the game joins it on 127.0.0.1.
3. Bot `lobbies` hears `WOLOBBY|1|Kim's lobby|40000|<players>` from the LAN address.
4. Events, quests and ghosts flow through the lobby as through the server (`questlistme`).

Run 2026-10-24: 2–4 passed from the logs with the bot (beacon from 192.168.8.22, the bot's
quest list, tracked quest and partner pin arrived through the lobby). Not yet tried: a
second PC joining over the LAN, `leave`. Your own lobby is listed as "Your lobby (n)"; choosing it
rejoins it without closing it (verified 2026-10-24 after quitting to the main menu).

**Live menus and focus** (`liveMenus.ws`, `FocusKeeper.cpp`): in a lobby with another player,
open the Escape menu, inventory, journal, map, alchemy: log `LiveMenus: … after: paused=0`.
Run 2026-10-24: verified by eye that Geralt keeps taking wolf bites with the Escape menu
open and while alt-tabbed (log: `focus: kept running through WM_ACTIVATE / WM_ACTIVATEAPP /
WM_KILLFOCUS`); Escape, menu hub, inventory, journal and map logged unpaused. Alchemy needed
the `CR4<MenuName>` rule (not re-tested). Escape-menu "Open lobby" / "Close lobby" verified.
Test dummies: `cmd spawn wolf 1 6 immortal`; turn the bot's `assist` off first, or it kills
the test monster.

**Travel to a player** (`travelToPlayer.ws`, `sharedutils/mappins/map_pin.ws`): the mod's
existing "Player" map pins (fast-travel pins) now call `WO_TravelToPlayerNum`: land on the
ground (static trace ±200 m) two metres behind the player; refused while they are in combat.
Bot: `offset 60 0` to stand away. Run 2026-10-24: four travels landed on the ground at heights
6.1 / -0.3 / -8.3 / 2.8 ("works like a charm"). Combat refusal not yet tried. Before this the
pin teleported to the reported X/Y at the reported height and left you inside terrain.

**Downed, revive, respawn** (`downed.ws`): needs a lobby with another player. `wodown` in the
console (or let a monster finish you): knocked down, "You are down!", log `Downed: knocked down`.
- Partner stands next to you 3 s: `Downed: <name> is reviving`, then `stood up (revived by …, hp=…)` at 30%.
- Nobody comes: notices at 20 / 10 / 5 s, `bled out`, 15 s later `stood up (respawned …)` next to
  the partner at 50%.
- Partner's log: `Downed: #n <you> is down` and `is up (…)`.
- Both down: each bleeds out and respawns. The partner leaves: `dying for real`, vanilla death screen.
- Alone or outside a lobby: a lethal hit kills you as before.
Not yet run in-engine.

## What is deliberately NOT tested

- WitcherScript logic beyond "does it compile + does the smoke loop behave" — no unit
  layer exists for it.
- Real two-machine play (latency, NAT) — needs a second player; the bot approximates
  the protocol but is same-host.
- Rendering/animation of ghosts — visual, eyeball only.
