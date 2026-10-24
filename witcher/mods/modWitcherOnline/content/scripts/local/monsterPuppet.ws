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
// Hits on the puppet still mirror to the authority's copy through damage sync
// (rung 2), kills through kill sync (rung 1). Not yet: the puppet attacking the
// local player / playing the authority's attack anims (needs a wire state field).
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

	while(woPupTagUsed.Size() < 6)
	{
		woPupTagUsed.PushBack(false);
	}
	tagIdx = -1;
	for(i = 0; i < 6; i += 1)
	{
		if(!woPupTagUsed[i])
		{
			tagIdx = i;
			break;
		}
	}
	if(tagIdx < 0)
	{
		WO_Dbg("Puppet: no free goal tag for '" + npc.GetDisplayName() + "' (6 puppets max)");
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
		WO_Dbg("Puppet: goal marker unavailable -> FALLBACK following 'MPEntity' ghost");
		goalTag = 'MPEntity';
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

	WO_Dbg("Puppet: mode " + woPuppetMode + " acquired '" + npc.GetDisplayName() + "' forceId=" + forceId + " tag=" + tagIdx + " inCombat=" + WO_B(npc.IsInCombat()) + " (" + woPupNpc.Size() + " puppets)");
	return woPupNpc.Size() - 1;
}

// Drive one puppet: keep its goal on the authority's reported position.
// Called every 50 ms from the monsterSync tick for each matched copy.
@addMethod(r_MultiplayerClient)
public function WO_PuppetDrive(npc : CNewNPC, reportedPos : Vector)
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

	if(!woPupGoal[slot])
	{
		return;   // fallback mode: following the ghost, nothing to move
	}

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
		WO_Dbg("Puppet: mode " + woPuppetMode + " '" + npc.GetDisplayName() + "' goal -> (" + FloatToStringPrec(goalPos.X,1) + "," + FloatToStringPrec(goalPos.Y,1) + ") npc drift=" + FloatToStringPrec(VecDistance2D(cur, goalPos),1) + " inCombat=" + WO_B(npc.IsInCombat()) + " moving=" + WO_B(npc.IsMoving()) + " (" + woPupGoalMoves + " goal moves)");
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

exec function puppetmode(mode : int)
{
	var client : r_MultiplayerClient;
	client = theGame.r_getMultiplayerClient();
	if(client)
	{
		client.WO_SetPuppetMode(mode);
	}
}
