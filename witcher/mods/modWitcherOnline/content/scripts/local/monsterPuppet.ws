// Witcher Online — monster puppeting (rung 4, prototype). Branch: rung4-monster-authority.
//
// Rung 3 showed that overriding an engaged monster's *position* while its own
// AI drives its *animation* reads as lag (runs forward, slides sideways). This
// prototype takes the other route for matched copies on a non-authority: force
// a scripted AI action on the copy so the engine itself moves and animates it
// toward the authority's reported position, and release it when the report stops.
//
// VERIFIED 2026-10-24 (mode 0): the puppet wolf leaves combat, runs to the goal
// 15 m beside the player, holds that offset and follows as the player moves,
// while the non-puppeted wolf keeps fighting normally. Released on report stop.
//
// The recipe that works is the one vanilla's `shootTest` console command uses
// on arbitrary NPCs: wrap the scripted action in CAICombatModeActionDecorator
// and force it at BTAP_AboveCombat. A bare CAIFollowAction at BTAP_Emergency is
// accepted (valid force id) but the wolf's combat behaviour keeps control.
// Variants stay selectable at runtime for experiments (dev cmd `puppetmode|N`,
// console `puppetmode N`):
//   0  CAIFollowAction inside CAICombatModeActionDecorator, BTAP_AboveCombat   — DEFAULT, works
//   1  CAIFollowAction (goal tag), bare, BTAP_Emergency                        — accepted, ignored
//   2  CAIMoveToPoint (destinationPosition) inside the decorator, re-forced when the goal moves > 1.5 m
//   3  CAIDoNothingAction, bare, BTAP_Emergency                                — control
//   4  CAIFollowAction (goal tag), bare, BTAP_AboveEmergency2
// Script-issued ActionMoveToAsync is rejected on NPCs running a behaviour tree,
// so everything goes through forced trees. Goal = invisible tagged entity (the
// mod's fx_ent template) teleported to the reported position each tick.
//
// Which copies are puppets is decided in monsterSync.ws: every monster a partner runs
// ("the authority" below). Our hits on a puppet go to its owner (killSync.ws); its own
// swings are shown but do no damage (hitRelay.ws).
//
// Runtime toggle: dev cmd `puppet|1` / `puppet|0`, console `puppet 1`.

@addField(r_MultiplayerClient)
var woPuppetEnabled : bool;
@addField(r_MultiplayerClient)
var woPuppetMode : int;

// Puppeted copies (parallel arrays).
@addField(r_MultiplayerClient)
var woPupNpc : array<CNewNPC>;
@addField(r_MultiplayerClient)
var woPupForceId : array<int>;        // ForceAIBehavior handle, for release
@addField(r_MultiplayerClient)
var woPupGoal : array<CEntity>;       // tagged goal entity (follow modes) / last forced point (mode 2)
@addField(r_MultiplayerClient)
var woPupTagIdx : array<int>;         // which pooled tag this puppet uses
@addField(r_MultiplayerClient)
var woPupTagUsed : array<bool>;       // pool occupancy (names cannot be built at runtime)
@addField(r_MultiplayerClient)
var woPupGoalMoves : int;
@addField(r_MultiplayerClient)
var woPupAtkId : array<int>;          // forced attack action id while an attack plays (-1 = none)
@addField(r_MultiplayerClient)
var woPupAtkStamp : array<float>;     // when the last attack was forced
@addField(r_MultiplayerClient)
var woPupAttacks : int;
@addField(r_MultiplayerClient)
var woPupAtkMode : int;               // attack recipe, see WO_PuppetForceAttack

// Candidate behaviour-graph event names for a direct attack trigger. Names cannot
// be built from strings, so the probe (dev cmd `evtprobe`) tries this fixed list and
// logs which ones the puppet's graph accepts.
function WO_PuppetEventCandidate(i : int) : name
{
	switch(i)
	{
		case 0: return 'Attack';
		case 1: return 'AttackLight';
		case 2: return 'AttackHeavy';
		case 3: return 'attack';
		case 4: return 'Attack1';
		case 5: return 'LightAttack';
		case 6: return 'HeavyAttack';
		case 7: return 'Bite';
		case 8: return 'attack_light';
		case 9: return 'attack_heavy';
		case 10: return 'Taunt';
		case 11: return 'Howl';
		case 12: return 'Dodge';
		case 13: return 'Hit';
		case 14: return 'CombatTaunt';
		case 15: return 'AttackBite';
	}
	return 'None';
}

// Fire one attack on the puppet using the selected recipe. Returns the force id
// (or 0 for direct-event recipes that have no id; -1 = rejected).
//
// Attack recipes (dev cmd `atkmode|N`, console `puppetatk N`). VERIFIED 2026-10-24:
// the engine accepts only ONE forced behaviour per actor — any attack forced while
// the follow tree is in force returns -1, the same tree forced on a wolf with
// nothing else forced returns a valid id. So the default is the swap:
//   0  swap (DEFAULT, works): cancel follow → force CAIExecuteAttackAction inside
//        CAICombatModeActionDecorator at BTAP_Emergency → re-force follow 1.5 s later
//        (the wolf's own AI may flicker on in the gap)
//   1  bare CAIExecuteAttackAction at BTAP_Emergency, stacked on follow   — rejected
//   2  decorated at BTAP_AboveCombat, stacked                              — rejected
//   3  direct behaviour-graph event 'Attack' (none of 16 guessed names exist on the wolf graph)
//   4  decorated at BTAP_Emergency, stacked on follow                      — rejected
@addMethod(r_MultiplayerClient)
public function WO_PuppetForceAttack(npc : CNewNPC) : int
{
	var attack : CAIExecuteAttackAction;
	var deco : CAICombatModeActionDecorator;
	var ok : bool;

	if(woPupAtkMode == 3)
	{
		// direct: what CBTTaskAttack does before its native base raises the anim event
		npc.SetBehaviorVariable('AttackType', 0, true);
		ok = npc.RaiseEvent('Attack');
		if(ok) return 0;
		return -1;
	}

	attack = new CAIExecuteAttackAction in npc;
	attack.OnCreated();
	attack.attackParameter = EAT_Attack1;

	if(woPupAtkMode == 1)
	{
		return npc.ForceAIBehavior(attack, BTAP_Emergency);
	}

	deco = new CAICombatModeActionDecorator in npc;
	deco.OnCreated();
	deco.drawWeaponOnStart = false;
	deco.changeBehaviorGraphOnStart = false;
	deco.scriptedAction = attack;

	if(woPupAtkMode == 2)
	{
		return npc.ForceAIBehavior(deco, BTAP_AboveCombat);
	}
	return npc.ForceAIBehavior(deco, BTAP_Emergency);
}

// Probe which candidate events the NPC's behaviour graph accepts (logged).
@addMethod(r_MultiplayerClient)
public function WO_PuppetProbeEvents(npc : CNewNPC)
{
	var i : int;
	var accepted : string;
	var n : name;

	if(!npc) return;

	for(i = 0; i < 16; i += 1)
	{
		n = WO_PuppetEventCandidate(i);
		if(npc.RaiseEvent(n))
		{
			accepted += " " + NameToString(n);
		}
	}
	WO_Dbg("Puppet: event probe on '" + npc.GetDisplayName() + "' accepted:" + accepted);
	theGame.GetGuiManager().ShowNotification("event probe:" + accepted);
}

@addMethod(r_MultiplayerClient)
public function WO_PuppetProbeFirst()
{
	var ents : array<CGameplayEntity>;
	var npc : CNewNPC;
	var i : int;

	if(woPupNpc.Size() > 0)
	{
		WO_PuppetProbeEvents(woPupNpc[0]);
		return;
	}
	FindGameplayEntitiesInSphere(ents, thePlayer.GetWorldPosition(), 30, 40, , FLAG_OnlyAliveActors);
	for(i = 0; i < ents.Size(); i += 1)
	{
		npc = (CNewNPC)ents[i];
		if(WO_IsNudgeableMonster(npc))
		{
			WO_PuppetProbeEvents(npc);
			return;
		}
	}
	WO_Dbg("Puppet: event probe found no puppet or hostile nearby");
}

// Script cannot build a `name` from a string, so goal tags come from a fixed pool.
function WO_PuppetGoalTag(idx : int) : name
{
	switch(idx)
	{
		case 0: return 'WO_PuppetGoal0';
		case 1: return 'WO_PuppetGoal1';
		case 2: return 'WO_PuppetGoal2';
		case 3: return 'WO_PuppetGoal3';
		case 4: return 'WO_PuppetGoal4';
		case 5: return 'WO_PuppetGoal5';
		case 6: return 'WO_PuppetGoal6';
		case 7: return 'WO_PuppetGoal7';
		case 8: return 'WO_PuppetGoal8';
		case 9: return 'WO_PuppetGoal9';
		case 10: return 'WO_PuppetGoal10';
		case 11: return 'WO_PuppetGoal11';
		case 12: return 'WO_PuppetGoal12';
		case 13: return 'WO_PuppetGoal13';
		case 14: return 'WO_PuppetGoal14';
		case 15: return 'WO_PuppetGoal15';
	}
	return 'WO_PuppetGoalX';
}

function WO_B(b : bool) : string
{
	if(b) return "1";
	return "0";
}

@addMethod(r_MultiplayerClient)
public function WO_PuppetSlot(npc : CNewNPC) : int
{
	var i : int;
	for(i = 0; i < woPupNpc.Size(); i += 1)
	{
		if(woPupNpc[i] == npc) return i;
	}
	return -1;
}

@addMethod(r_MultiplayerClient)
public function WO_IsPuppet(npc : CNewNPC) : bool
{
	return WO_PuppetSlot(npc) >= 0;
}

// Build and force the tree for the current mode. Returns the force id (<0 = rejected).
@addMethod(r_MultiplayerClient)
public function WO_PuppetForceTree(npc : CNewNPC, goalTag : name, goalPos : Vector) : int
{
	var follow : CAIFollowAction;
	var moveTo : CAIMoveToPoint;
	var nothing : CAIDoNothingAction;
	var deco : CAICombatModeActionDecorator;

	if(woPuppetMode == 3)
	{
		nothing = new CAIDoNothingAction in npc;
		nothing.OnCreated();
		return npc.ForceAIBehavior(nothing, BTAP_Emergency);
	}

	if(woPuppetMode == 2)
	{
		moveTo = new CAIMoveToPoint in npc;
		moveTo.OnCreated();
		moveTo.params.destinationPosition = goalPos;
		moveTo.params.destinationHeading = VecHeading(goalPos - npc.GetWorldPosition());
		moveTo.params.moveType = MT_Run;
		moveTo.params.moveSpeed = 1.0;
		moveTo.params.maxDistance = 1.0;
		moveTo.params.maxIterationsNumber = 1;
		moveTo.params.useTimeout = false;
		moveTo.OnManualRuntimeCreation();

		deco = new CAICombatModeActionDecorator in npc;
		deco.OnCreated();
		deco.drawWeaponOnStart = false;
		deco.changeBehaviorGraphOnStart = false;
		deco.scriptedAction = moveTo;
		return npc.ForceAIBehavior(deco, BTAP_AboveCombat);
	}

	follow = new CAIFollowAction in npc;
	follow.OnCreated();
	follow.params.targetTag = goalTag;
	follow.params.moveType = MT_Run;
	follow.params.followDistance = 1.0;
	follow.params.keepDistance = true;
	follow.OnManualRuntimeCreation();

	if(woPuppetMode == 1)
	{
		return npc.ForceAIBehavior(follow, BTAP_Emergency);
	}
	if(woPuppetMode == 4)
	{
		return npc.ForceAIBehavior(follow, BTAP_AboveEmergency2);
	}

	// mode 0 (default): the shootTest recipe
	deco = new CAICombatModeActionDecorator in npc;
	deco.OnCreated();
	deco.drawWeaponOnStart = false;
	deco.changeBehaviorGraphOnStart = false;
	deco.scriptedAction = follow;
	return npc.ForceAIBehavior(deco, BTAP_AboveCombat);
}

// Take over a copy. Idempotent; returns the slot or -1.
@addMethod(r_MultiplayerClient)
public function WO_PuppetAcquire(npc : CNewNPC, goalPos : Vector) : int
{
	var forceId : int;
	var slot : int;
	var tagIdx : int;
	var i : int;
	var tags : array<name>;
	var template : CEntityTemplate;
	var goal : CEntity;
	var rot : EulerAngles;
	var goalTag : name;

	slot = WO_PuppetSlot(npc);
	if(slot >= 0) return slot;

	while(woPupTagUsed.Size() < 16)
	{
		woPupTagUsed.PushBack(false);
	}
	tagIdx = -1;
	for(i = 0; i < 16; i += 1)
	{
		if(!woPupTagUsed[i])
		{
			tagIdx = i;
			break;
		}
	}
	if(tagIdx < 0)
	{
		WO_Dbg("Puppet: no free goal tag for '" + npc.GetDisplayName() + "' (16 puppets max)");
		return -1;
	}

	// goal marker: the mod's empty FX entity (same one the rider anchor uses)
	goalTag = WO_PuppetGoalTag(tagIdx);
	template = (CEntityTemplate)LoadResource("dlc\dlc_mpmod\data\entities\fx_ent.w2ent", true);
	if(template)
	{
		tags.PushBack(goalTag);
		goal = theGame.CreateEntity(template, goalPos, rot, true, false, false, PM_DontPersist, tags);
	}
	if(goal)
	{
		goal.AddTag(goalTag);
	}
	else
	{
		WO_Dbg("Puppet: goal marker unavailable, cannot puppet '" + npc.GetDisplayName() + "'");
		return -1;
	}

	forceId = WO_PuppetForceTree(npc, goalTag, goalPos);
	if(forceId < 0)
	{
		WO_Dbg("Puppet: mode " + woPuppetMode + " ForceAIBehavior rejected for '" + npc.GetDisplayName() + "'");
		if(goal)
		{
			goal.Destroy();
		}
		return -1;
	}

	woPupTagUsed[tagIdx] = true;
	woPupNpc.PushBack(npc);
	woPupForceId.PushBack(forceId);
	woPupGoal.PushBack(goal);
	woPupTagIdx.PushBack(tagIdx);
	woPupAtkId.PushBack(-1);
	woPupAtkStamp.PushBack(0);

	WO_Dbg("Puppet: mode " + woPuppetMode + " acquired '" + npc.GetDisplayName() + "' forceId=" + forceId + " tag=" + tagIdx + " inCombat=" + WO_B(npc.IsInCombat()) + " (" + woPupNpc.Size() + " puppets)");
	return woPupNpc.Size() - 1;
}

// Mirror the authority copy's coarse authState onto the puppet: face its heading when
// not moving, and play one attack (the NPC's own attack set, via the forceable
// action_attack tree) when the authority's copy is attacking. The attack is forced
// above the follow tree and cancelled after ~1.5 s so following resumes.
@addMethod(r_MultiplayerClient)
public function WO_PuppetMirrorState(slot : int, npc : CNewNPC, heading : float, authState : int)
{
	var now : float;
	var cur : Vector;
	var id : int;

	now = theGame.GetEngineTimeAsSeconds();

	// finish a running attack
	if(woPupAtkId[slot] >= 0 && (now - woPupAtkStamp[slot]) > 1.5)
	{
		if(woPupAtkId[slot] != 999999)
		{
			npc.CancelAIBehavior(woPupAtkId[slot]);
		}
		woPupAtkId[slot] = -1;

		if(woPupAtkMode == 0 && woPupForceId[slot] < 0)
		{
			// swap mode: give the follow tree back
			woPupForceId[slot] = WO_PuppetForceTree(npc, WO_PuppetGoalTag(woPupTagIdx[slot]), woPupGoal[slot].GetWorldPosition());
			WO_Dbg("Puppet: follow re-forced after attack, id=" + woPupForceId[slot]);
		}
	}

	// facing: when the authority's copy is standing still, face where it faces
	if(authState != 1 && woPupAtkId[slot] < 0)
	{
		cur = npc.GetWorldPosition();
		npc.SetRotationTargetPos(cur + VecFromHeading(heading) * 3.0);
	}

	// attack edge: at most one forced attack per 1.5 s
	if(authState == 2 && woPupAtkId[slot] < 0 && (now - woPupAtkStamp[slot]) > 1.5)
	{
		if(woPupAtkMode == 0)
		{
			// swap: drop the follow tree, force the attack alone, re-force follow after
			npc.CancelAIBehavior(woPupForceId[slot]);
			woPupForceId[slot] = -1;
		}
		id = WO_PuppetForceAttack(npc);
		woPupAtkStamp[slot] = now;
		if(id > 0)
		{
			woPupAtkId[slot] = id;   // forced tree: cancel after 1.5 s
		}
		else if(woPupAtkMode == 0)
		{
			woPupAtkId[slot] = 999999;   // attack rejected: still re-force follow after the window
		}
		woPupAttacks += 1;
		WO_Dbg("Puppet: attack #" + woPupAttacks + " mode " + woPupAtkMode + " on '" + npc.GetDisplayName() + "' result=" + id + " heading=" + FloatToStringPrec(heading, 0));
	}
}

// Drive one puppet: keep its goal on the authority's reported position and
// mirror its authState. Called every 50 ms from the monsterSync tick per matched copy.
@addMethod(r_MultiplayerClient)
public function WO_PuppetDrive(npc : CNewNPC, reportedPos : Vector, heading : float, authState : int)
{
	var slot : int;
	var cur : Vector;
	var goalPos : Vector;
	var goalCur : Vector;
	var newId : int;

	cur = npc.GetWorldPosition();
	goalPos = reportedPos;
	goalPos.Z = cur.Z;

	slot = WO_PuppetAcquire(npc, goalPos);
	if(slot < 0) return;

	WO_PuppetMirrorState(slot, npc, heading, authState);

	goalCur = woPupGoal[slot].GetWorldPosition();

	if(woPuppetMode == 2)
	{
		// move-to-point has a fixed destination: re-force when the goal moved enough
		if(VecDistance2D(goalCur, goalPos) < 1.5)
		{
			return;
		}
		npc.CancelAIBehavior(woPupForceId[slot]);
		newId = WO_PuppetForceTree(npc, WO_PuppetGoalTag(woPupTagIdx[slot]), goalPos);
		woPupForceId[slot] = newId;
		woPupGoal[slot].Teleport(goalPos);
		woPupGoalMoves += 1;
		WO_Dbg("Puppet: mode 2 re-forced '" + npc.GetDisplayName() + "' id=" + newId + " to (" + FloatToStringPrec(goalPos.X,1) + "," + FloatToStringPrec(goalPos.Y,1) + ") drift=" + FloatToStringPrec(VecDistance2D(cur, goalPos),1) + " inCombat=" + WO_B(npc.IsInCombat()) + " moving=" + WO_B(npc.IsMoving()));
		return;
	}

	if(VecDistance2D(goalCur, goalPos) < 0.1)
	{
		return;
	}

	woPupGoal[slot].Teleport(goalPos);
	woPupGoalMoves += 1;

	if((woPupGoalMoves % 40) == 1)
	{
		WO_Dbg("Puppet: mode " + woPuppetMode + " '" + npc.GetDisplayName() + "' goal -> (" + FloatToStringPrec(goalPos.X,1) + "," + FloatToStringPrec(goalPos.Y,1) + ") npc drift=" + FloatToStringPrec(VecDistance2D(cur, goalPos),1) + " inCombat=" + WO_B(npc.IsInCombat()) + " moving=" + WO_B(npc.IsMoving()) + " authState=" + authState + " (" + woPupGoalMoves + " goal moves, " + woPupAttacks + " attacks)");
	}
}

// Give a copy back to its own AI.
@addMethod(r_MultiplayerClient)
public function WO_PuppetRelease(npc : CNewNPC)
{
	var slot : int;

	slot = WO_PuppetSlot(npc);
	if(slot < 0) return;

	if(npc)
	{
		if(woPupAtkId[slot] >= 0)
		{
			npc.CancelAIBehavior(woPupAtkId[slot]);
		}
		npc.CancelAIBehavior(woPupForceId[slot]);
		WO_Dbg("Puppet: released '" + npc.GetDisplayName() + "'");
	}
	if(woPupGoal[slot])
	{
		woPupGoal[slot].Destroy();
	}
	woPupTagUsed[woPupTagIdx[slot]] = false;

	woPupNpc.EraseFast(slot);
	woPupForceId.EraseFast(slot);
	woPupGoal.EraseFast(slot);
	woPupTagIdx.EraseFast(slot);
	woPupAtkId.EraseFast(slot);
	woPupAtkStamp.EraseFast(slot);
}

@addMethod(r_MultiplayerClient)
public function WO_PuppetReleaseAll()
{
	while(woPupNpc.Size() > 0)
	{
		WO_PuppetRelease(woPupNpc[0]);
	}
}

@addMethod(r_MultiplayerClient)
public function WO_SetPuppetEnabled(on : bool)
{
	woPuppetEnabled = on;
	if(!on)
	{
		WO_PuppetReleaseAll();
	}
	if(on)
	{
		WO_Dbg("Puppet: mode " + woPuppetMode + " ON");
		theGame.GetGuiManager().ShowNotification("monster puppeting ON (mode " + woPuppetMode + ")");
	}
	else
	{
		WO_Dbg("Puppet: OFF");
		theGame.GetGuiManager().ShowNotification("monster puppeting OFF");
	}
}

@addMethod(r_MultiplayerClient)
public function WO_SetPuppetMode(mode : int)
{
	if(mode < 0) mode = 0;
	if(mode > 4) mode = 4;
	WO_PuppetReleaseAll();   // existing puppets were forced with the old recipe
	woPuppetMode = mode;
	WO_Dbg("Puppet: mode set to " + mode);
	theGame.GetGuiManager().ShowNotification("puppet mode " + mode);
}

exec function puppet(on : int)
{
	var client : r_MultiplayerClient;
	client = theGame.r_getMultiplayerClient();
	if(client)
	{
		client.WO_SetPuppetEnabled(on != 0);
	}
}

// Probe: force the current attack recipe on the nearest NON-puppeted hostile, to
// separate "attack tree invalid" from "second forced behaviour rejected".
@addMethod(r_MultiplayerClient)
public function WO_PuppetAttackTest()
{
	var ents : array<CGameplayEntity>;
	var npc : CNewNPC;
	var i : int;
	var id : int;

	FindGameplayEntitiesInSphere(ents, thePlayer.GetWorldPosition(), 30, 40, , FLAG_OnlyAliveActors);
	for(i = 0; i < ents.Size(); i += 1)
	{
		npc = (CNewNPC)ents[i];
		if(WO_IsNudgeableMonster(npc) && !WO_IsPuppet(npc))
		{
			id = WO_PuppetForceAttack(npc);
			WO_Dbg("Puppet: atktest mode " + woPupAtkMode + " on non-puppet '" + npc.GetDisplayName() + "' inCombat=" + WO_B(npc.IsInCombat()) + " result=" + id);
			theGame.GetGuiManager().ShowNotification("atktest result " + id);
			return;
		}
	}
	WO_Dbg("Puppet: atktest found no non-puppet hostile within 30 m");
}

@addMethod(r_MultiplayerClient)
public function WO_SetPuppetAtkMode(mode : int)
{
	if(mode < 0) mode = 0;
	if(mode > 4) mode = 4;
	woPupAtkMode = mode;
	WO_Dbg("Puppet: attack mode set to " + mode);
	theGame.GetGuiManager().ShowNotification("puppet attack mode " + mode);
}

exec function puppetatk(mode : int)
{
	var client : r_MultiplayerClient;
	client = theGame.r_getMultiplayerClient();
	if(client)
	{
		client.WO_SetPuppetAtkMode(mode);
	}
}

exec function evtprobe()
{
	var client : r_MultiplayerClient;
	client = theGame.r_getMultiplayerClient();
	if(client)
	{
		client.WO_PuppetProbeFirst();
	}
}

exec function puppetmode(mode : int)
{
	var client : r_MultiplayerClient;
	client = theGame.r_getMultiplayerClient();
	if(client)
	{
		client.WO_SetPuppetMode(mode);
	}
}
