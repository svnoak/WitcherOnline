# Learnings — things that cost us a relaunch

Each entry was paid for with at least one game restart or a wrong conclusion.
Read before touching scripts, the wire, or NPC AI. Newest at the bottom of each list.

## WitcherScript compiler (Remastered 5.01)

- `map`, `hint`, `def`, `state`, `entry` (entry functions), `out` (parameter modifier) and
  type names such as `name` (TOKEN_TYPE_NAME) are
  reserved words. Rename variables/params.
- An `event` declared `: void` still returns bool to the compiler: a `@wrapMethod` of it
  must end its early exits with `return true;`, not a bare `return;` ("Unable to convert
  from 'void' to 'Bool'").
- A string literal cannot end in a backslash (`"…\"` escapes the quote → "New line in
  constant"). For resource paths, put a placeholder in the middle and `StrReplace` it.
- You cannot read a struct member off a call result: `npc.GetWorldPosition().X` fails
  ("Parent scope does not come from variable"). Assign to a `Vector` first.
- You cannot call `.Size()`/`.Clear()`/`.PushBack()` on a returned array, nor modify an
  array that belongs to another object (`client.someArray.Clear()`): "Only arrays coming
  from variables can be modified". Assign to a local, or add a method on the owner.
- No ternary operator. No `<`/`>` on strings (use `StrCmp`). No string→`name`
  conversion (`StringToName` does not exist) — `name`s must be literals, so dynamic
  tags come from a fixed pool (`WO_PuppetGoal0..5`).
- `bool + string` concatenation is not safe; convert explicitly (`WO_B()`).
- `obj != NULL` / `obj == NULL` do not compile ("Unable to find suitable operator
  'OperatorNotEqual' … (handle:CActor, void)"). Test with `if(obj)` / `if(!obj)`, or a
  helper (`WO_HasActor`). `return NULL;` is fine.
- A `@wrapMethod` body may call `wrappedMethod(...)` only once ("Could not find function
  'wrappedMethod'" at the second call). Compute the argument first, then call it once.
- `@replaceMethod` / `@wrapMethod` functions take no access modifier: `@replaceMethod(C) private
  function F()` is a syntax error ("unexpected TOKEN_PRIVATE"); write `function F()`.
- `@addMethod` functions can call public members of the class; prefer the public
  helpers (`getPlayerByServerId`, `getPartyMembers`) over private fields.
- `CInputManager::IgnoreGameInput` became native (`import final function`); area API
  is name-based (see `areaCompat.ws`).

- The vanilla scripts of 5.0x are published at
  `github.com/ElementaryLewis/The-Witcher-3-Remastered-Changelog` (`scripts/`). Look up every
  vanilla function there before using it; a wrong name costs a relaunch.

## Wire / transport

- The client ASI **drops an inbound UPDATE3/UPDATE4 whose fields are byte-identical to
  the previous one from that sender**. A real client's fields change constantly, but a
  bot reporting a fixed offset from a standing player goes silent → the bot adds 1 cm
  of alternating jitter. Any new "constant" field can trigger this.
- The server **echoes your own UPDATE packets back to you**. Receivers must tolerate a
  sender id that is not a remote player (`getPlayerByServerId` → NULL) and ignore it.
- `WO_Str(-1)` = sender username, `WO_Str(-2)` = sender server id (handled natively
  before the bounds check); positive indices beyond the field count return "".
- Per-sender sequence fields: the receiver baselines on the **first packet seen**, so a
  sender that idles at 0 and then sends 1 gets 1 applied. A sender whose first packet is
  already non-zero has that value swallowed (intended for mid-session joins). Make bots
  idle at 0 before issuing anything.
- The script payload is whitespace-tokenised (`iss >> word`): double spaces are safe,
  but a field can never contain a space and must not equal the markers `_s`, `_e`, `half`.
- `getPlayerByServerId` uses `playersByServerId` (visible/area players); party members
  live in `globalPlayersByServerId`. The sender `gp` resolved in `updatePlayerData4` is
  the one to pass around.
- `getPartyMembers()` returns those **global** entries, and their `.ghost` is NULL. The
  spawned ghost hangs off the visible entry: `getPlayerByServerId(member.serverPlayerId).ghost`
  (`WO_AggroGhostOf`). First aggro run found `ghosts=0` because of this.

## Engine / NPC AI

- `FindGameplayEntitiesInSphere` returns nothing without `FLAG_OnlyAliveActors`.
- Wolves are `MC_Beast`: `IsMonster()` is **false**. Use attitude (`AIA_Hostile`) to
  decide what to sync, not `IsMonster()`.
- Teleporting an engaged NPC every tick fights its AI: the animation says "run
  forward" while the position slides sideways. Looks like lag no matter how smooth the
  interpolation. Only nudge copies that are **not in combat**.
- Script-issued movement actions (`ActionMoveToAsync` etc.) are **rejected** on NPCs
  that run a behaviour tree; vanilla uses them only on the player.
- `ForceAIBehavior` returns a valid id for a bare `CAIFollowAction` at `BTAP_Emergency`
  **and the wolf ignores it** (stays in combat). Pass no event-name argument (`-1`
  otherwise). The recipe that works on arbitrary NPCs is vanilla's `shootTest`:
  wrap the action in `CAICombatModeActionDecorator` and force at `BTAP_AboveCombat`.
  Set `params` after `OnCreated()`, then `OnManualRuntimeCreation()`.
- **One forced behaviour per actor.** With the follow tree in force, every attack forced on
  top returns -1 at any priority; the same `CAIExecuteAttackAction` (decorated, Emergency)
  forced on a wolf with nothing else forced returns a valid id. To play an attack on a
  puppet: cancel follow → force attack → re-force follow ~1.5 s later (swap). The wolf's
  own AI can flicker on in the gap. `CAIExecuteAttackAction` plays the NPC's own attack
  set without a target — generic across creatures, no per-skeleton animation names.
- Behaviour-graph event names are per creature and not guessable: `RaiseEvent` returned
  false for 16 plausible attack/taunt names on the wolf graph (probe: `cmd evtprobe`).
- Forced trees target entities **by tag**. The mod's `fx_ent.w2ent` (DLC) loads fine
  in Remastered and works as an invisible goal marker; `theGame.CreateEntity(…, tags)`
  plus an explicit `AddTag` is what `r4Player` does.
- Wolves pick combat targets **natively**: vanilla's script `CBehTreeCombatTargetSelectionTask`
  never runs on them. Evidence: our own hits never set `lastAttacker` (its `BeingHit`
  handler), a credited `lastAttacker` sat unread for 30 s, `UnforceTarget` did not change
  the target, and a trace in the wrapped `EvaluatePotentialTarget` never fired. Only the
  `ForceTarget`/`UnforceTarget` gameplay events reach them. To steer a wolf, score in
  script and apply with `ForceTarget`.
- `spawn('wolf')` from the console resolves to
  `characters\npc_entities\monsters\wolf_lvl1.w2ent`; force hostility with
  `SetTemporaryAttitudeGroup('hostile_to_player', AGP_Default)`. Spawned-hostile wolves
  enter combat within ~1 s, so there is almost no "idle" window to observe.
- **Pause reasons.** Script menus pause with `theGame.Pause("menus")` / `"MapMenuNotTraveling"`;
  the Escape menu is paused by the engine under its class name `"CR4CommonIngameMenu"`
  (found by probing `IsPausedForReason` with candidates; it has no script call), some other
  screens under `"CR4<MenuName>"`. Focus loss pauses under `"Constrained"`; the engine
  notifies only menus (`OnChangedConstrainedState`), and nothing in script ticks while
  paused, so it can only be avoided natively (window subclass, `FocusKeeper.cpp`).
- **Never lift the pause of a screen with a 3D preview.** With `InventoryMenu` or `GlossaryBestiaryMenu` unpaused the game hangs (main thread
  spinning in engine code, 100% of a core, no crash dump) — both machines, 2026-10-24. The map,
  journal and Escape menu run fine unpaused. `WO_LiveMenuKeepsPaused` lists the exceptions.

## Process

- A dynamic map pin (`EnableDynamicMappin(tag, …)`) does not show on a plain spawned entity
  (`fx_ent.w2ent`), for `QuestObjective`, `QuestReturn` or `QuestAvailable` (verified
  2026-10-24). Vanilla attaches them to placed map-pin entities and quest NPCs.
- The journal cannot track nothing: `SetTrackedQuest(NULL)` is ignored (verified 2026-10-24),
  so while following a partner quest our own last quest stays tracked for the map.
- Gameplay ticks (our 50 ms gather) pause while a menu is open: state changes made in the
  journal are only seen by tick code after it closes. Code that reacts to "the tracked
  quest changed" must record the state at the moment it acts, or it misreads stale changes.
- `CNewNPC.OnDeath` runs after the actor is dead: `IsAlive()` is already false, so an
  eligibility rule that checks it drops every kill. Use a kill-specific check.
- `W3DamageAction.DealsAnyDamage()` reads `processedDmg`, which is 0 until the processor has
  run: useless as a filter at the start of `ProcessAction`. Use `GetDamageValueTotal()`.
- In-game notifications are a terrible debug channel (queued, lag under load, hid a
  real result). `WO_Dbg` → `WitcherOnline.log`, and tail that.
- One tool per claim: the log said "move REJECTED" while the eye said "wolf followed me
  anyway" and both were true — the puppet had never left combat. Put the ambiguous
  thing far away (15 m goal) so the screen and the log cannot disagree.
- Make experimental knobs runtime-switchable through the dev channel (`puppetmode`)
  before iterating; every script change is a full game relaunch.
- Don't fire two dev commands within one packet interval without a queue — the second
  overwrote the first before it was sent (fixed with the bot's send queue).

## Test bot

- The bot's ghost rendered as a bare neck + nameplate because UPDATE1 fields 50–61
  (weapons, armor, head, hair…) were "none". The bot now mirrors the followed player's
  values from their 1A+1B halves (`gear on`, default). The ghost then looks like you.
- A **restarted** bot used to start devSeq at 0, below what the running game had already
  applied for that name → every command silently ignored. devSeq now starts from a
  time-based value: always above the old one, and a fresh game baselines on it.
