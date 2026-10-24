// Witcher Online — monster puppeting (rung 4, prototype). Branch: rung4-monster-authority.
//
// Rung 3 showed that overriding an engaged monster's *position* while its own
// AI drives its *animation* reads as lag (runs forward, slides sideways). This
// prototype takes the other route for matched copies on a non-authority:
//
//   1. Create an invisible, tagged goal entity at the authority's reported
//      position and teleport it there every tick.
//   2. Force the vanilla "follow" AI action tree (CAIFollowAction) on the copy,
//      bound to that tag, at emergency priority — above its combat tree — so its
//      own AI stops attacking and it pathfinds after the goal with proper
//      locomotion animation. (Script-issued ActionMoveToAsync is rejected on
//      NPCs that run a behaviour tree; vanilla only uses it on the player. NPCs
//      are driven by forcing AI trees, and those target entities by *tag*.)
//   3. Release (cancel the forced tree, destroy the goal) when the authority
//      stops reporting it.
//
// Hits on the puppet still mirror to the authority's copy through damage sync
// (rung 2), and kills through kill sync (rung 1), so HP stays shared. What the
// puppet does NOT yet do: attack the local player, or play the authority's
// attack animations — that needs a coarse "state" field on the wire (next step).
//
// Runtime toggle (no config entry yet): dev command `puppet|1` / `puppet|0`, or
// console `puppet 1`. When on, puppeting replaces the rung-3 drift for every
// matched copy; when off, rung-3 behaviour is unchanged.

@addField(r_MultiplayerClient)
var woPuppetEnabled : bool;

// Puppeted copies (parallel arrays).
@addField(r_MultiplayerClient)
var woPupNpc : array<CNewNPC>;
@addField(r_MultiplayerClient)
var woPupForceId : array<int>;        // ForceAIBehavior handle, for release
@addField(r_MultiplayerClient)
var woPupGoal : array<CEntity>;       // tagged goal entity the follow tree chases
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

// Take over a copy. Idempotent; returns the slot or -1.
@addMethod(r_MultiplayerClient)
public function WO_PuppetAcquire(npc : CNewNPC, goalPos : Vector) : int
{
	var tree : CAIFollowAction;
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

	// pooled tag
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

	// goal marker: the mod's empty FX entity (same one the rider anchor uses).
	// Fallback if the DLC template does not load in this build: follow the
	// remote player's ghost ('MPEntity') instead — wrong offset, but it still
	// shows whether the forced follow tree drives the wolf at all.
	goalTag = WO_PuppetGoalTag(tagIdx);
	template = (CEntityTemplate)LoadResource("dlc\dlc_mpmod\data\entities\fx_ent.w2ent", true);
	if(template)
	{
		tags.PushBack(goalTag);
		goal = theGame.CreateEntity(template, goalPos, rot, true, false, false, PM_DontPersist, tags);
	}
	if(goal)
	{
		goal.AddTag(goalTag);   // explicit, as r4Player does for 'playerFollowing'
	}
	else
	{
		WO_Dbg("Puppet: goal marker unavailable (template/CreateEntity failed) -> FALLBACK following 'MPEntity' ghost");
		goalTag = 'MPEntity';
	}

	// forced follow tree, above combat. Same sequence r4Player.ws uses to make
	// the player follow an NPC, plus the OnManualRuntimeCreation the rider code
	// calls after filling params by hand. Other params stay at vanilla defaults.
	tree = new CAIFollowAction in npc;
	tree.OnCreated();
	tree.params.targetTag = goalTag;
	tree.params.moveType = MT_Run;
	tree.params.followDistance = 1.0;
	tree.params.keepDistance = true;
	tree.OnManualRuntimeCreation();

	forceId = npc.ForceAIBehavior(tree, BTAP_Emergency);
	if(forceId < 0)
	{
		WO_Dbg("Puppet: ForceAIBehavior rejected for '" + npc.GetDisplayName() + "'");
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

	WO_Dbg("Puppet: acquired '" + npc.GetDisplayName() + "' forceId=" + forceId + " tag=" + tagIdx + " (" + woPupNpc.Size() + " puppets)");
	return woPupNpc.Size() - 1;
}

// Drive one puppet: keep its goal marker on the authority's reported position.
// Called every 50 ms from the monsterSync tick for each matched copy.
@addMethod(r_MultiplayerClient)
public function WO_PuppetDrive(npc : CNewNPC, reportedPos : Vector)
{
	var slot : int;
	var cur : Vector;
	var goalPos : Vector;
	var goalCur : Vector;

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
	if(VecDistance2D(goalCur, goalPos) < 0.1)
	{
		return;
	}

	woPupGoal[slot].Teleport(goalPos);
	woPupGoalMoves += 1;

	if((woPupGoalMoves % 40) == 1)
	{
		WO_Dbg("Puppet: '" + npc.GetDisplayName() + "' goal -> (" + FloatToStringPrec(goalPos.X,1) + "," + FloatToStringPrec(goalPos.Y,1) + ") npc drift=" + FloatToStringPrec(VecDistance2D(cur, goalPos),1) + " inCombat=" + WO_B(npc.IsInCombat()) + " moving=" + WO_B(npc.IsMoving()) + " goalTagged=" + WO_B(woPupGoal[slot].HasTag(WO_PuppetGoalTag(woPupTagIdx[slot]))) + " (" + woPupGoalMoves + " goal moves)");
	}
}

function WO_B(b : bool) : string
{
	if(b) return "1";
	return "0";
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
		WO_Dbg("Puppet: mode ON");
		theGame.GetGuiManager().ShowNotification("monster puppeting ON");
	}
	else
	{
		WO_Dbg("Puppet: mode OFF");
		theGame.GetGuiManager().ShowNotification("monster puppeting OFF");
	}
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
