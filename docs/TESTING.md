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
reports a fake monster at (followed player + offset, default +5 m on X) in every
UPDATE4 until `stopmon`. Your game only acts on it when the bot leads the party you are in:
see "Guest fight checklist".

The bot's assist mode defaults to **on** every time it starts — turn it off (`assist off`)
before any position/puppet test or it kills the wolves in seconds.

Read results from `bin/WitcherOnline/WitcherOnline.log` (the `WO_Dbg` trace) rather
than in-game notifications — the notification queue lags badly under load and hid a
real result for us. The log is instant and complete, and is truncated at each game start.

### Live log reader (two-seat loop)

The fastest loop we found: **one seat plays, the other seat tails the logs and drives
the bot.** The second seat can be a person or an AI assistant with shell access. Start
the server and the bot headless, then watch all three logs through one filter:

```bat
server\bin\server.exe -dir server < NUL > server.log
server\bin\testbot.exe 127.0.0.1 40000 AAABot < NUL > bot.log
tail -F server.log bot.log "F:\…\The Witcher 3\bin\WitcherOnline\WitcherOnline.log" ^
  | grep --line-buffered -E "Accepted username|dev cmd #|startup|DevCmd|DevSpawn|Puppet:|MonSync tick|new target|BLOCKED|error"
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
Verbs today: `spawn`, `dbg`, `nudgetest`, `killnearest`, `dmgnearest`, `puppet` (0/1),
`puppetmode` (0–4; rung-4 branch), `aggro` (0–3), `aggroprobe`. Adding a mechanism
= one branch in `WO_RunDevCmd` (parameters via `WO_DevArg*` with defaults); the bot needs
no change. The channel is gated by `WO_DevCommandsEnabled()` — **set it to false before
release**. A typical driven session:

```text
spawn wolf 2 4        # two hostile wolves 4 m in front of the player
spawnmon wolf 5 0     # bot (authority) reports a wolf 5 m beside the player → nudges
stopmon
cmd dmgnearest 80     # damage-sync path on the nearest hostile
```

### Rung 3 checklist (monster position nudge)

Prerequisite: enable **Sync Party Monster Positions (experimental)** in Options → Mods
(`MPGhosts_MonsterSync`, default off). It stays off in `dx12user.settings` until you flip it.

1. **Compile**: launch the game; `monsterSync.ws` must compile (new file, new exec commands).
2. **Solo, no bot**: near an **idle** hostile, console `testnudge 5 0` → log
   `MonSync 'none' -> 'Wolf' drift=… new target`; over the next second it drifts toward the
   point 5 m beside you (`MonSync tick: 1 copies drifting …`). Nothing hostile nearby → `no match`.
3. **Authority**: with the bot in your party, console `monauth` → log says `authority='AAABot'`.
   This needs the bot as party leader (`lead`, see "Guest fight checklist"); otherwise it says
   your own name and the receiver skips, by design.
4. **Bot-driven**: `spawn wolf 2 20` then `spawnmon wolf 5 0`. The log shows
   `MonSync 'wolf' -> 'Wolf' … new target` / `target refreshed` per bot report. Spawned-hostile
   wolves enter combat within a second, so expect only a few drift steps, then
   `… in combat (left alone)`: the fight must feel entirely local. `stopmon` ends it.
   (History: before the in-combat rule the drift hovered at 1–2.5 m in a visible tug-of-war
   with the AI — the data point that moved engaged monsters to rung 4.)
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
4. **State mirroring**: `monstate 2` → log `Puppet: attack #N mode 0 … result=<id>` and
   `follow re-forced after attack` every ~1.5 s; the puppet bites the air in place (verified
   2026-10-24; no target, nothing is hit). `monstate 0` stops it. A real authority sends state 2
   while its copy's `IsAttacking()` is true. `monheading 90` should turn the idle puppet to face
   east — not yet confirmed by eye. `cmd atktest` forces the attack on a non-puppet wolf
   (expect a valid id); `cmd evtprobe` lists which guessed behaviour events the wolf accepts
   (currently none).
5. Hit the puppet: damage sync still mirrors (`ApplySyncedDamage`), kill sync still kills it.
6. `stopmon` → within 2 s `Puppet: released 'Wolf'` and it resumes attacking you.
7. `cmd puppet 0` releases everything at once; `cmd puppetmode N` switches recipe (releases all).
   Known non-working recipes, kept for reference: bare follow tree at `BTAP_Emergency`
   (accepted, ignored); script-issued `ActionMoveToAsync` (rejected on NPCs).

### Guest fight checklist (solo: the bot is the leader)

Checks the guest half of `authority.ws` without a second PC. **Not yet run.** The open
question it settles: does a puppet's swing really damage you?

1. Start `start-guest-test.cmd`. In the game console: `wojoin 127.0.0.1`. In the bot window:
   `assist off`, then `lead`. Your log: `Lobby: joined AAABot's party automatically`, then
   `Authority: role 0 -> 2`.
2. Bot: `spawn wolf 1 8`, then `spawnmon wolf 1.5 0`. Your log: `Puppet: mode 0 acquired 'Wolf'`;
   the wolf comes to 1.5 m beside you and stops fighting on its own.
3. Bot: `monstate 2`, and `monheading` so that the wolf faces you. It attacks every ~1.5 s.
   - `Puppet: 'Wolf' HIT US, vitality A -> B`: the model holds.
   - It swings through you and that line never appears: puppets cannot hurt guests. Then the
     leader has to relay hits on ghosts again (`hitRelay.ws`; remove the `WO_CoopActive()` exit).
4. Damage from the bot: `dmg 30` once, as the very first event after joining, must be applied.

Area damage (needs `assist off`, any role): hit three wolves standing together with one Igni or
bomb. The bot must log one `DMG report` per wolf hit, and one `KILL report` per wolf killed.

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

Not covered yet: relaying a bite on the ghost to the friend's game (needs a wire field),
gating on authority (today any game with the toggle on links its local wolves), and the
dismount path in `remotePlayer.ws`, which re-hides the ghost until the next respawn.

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
