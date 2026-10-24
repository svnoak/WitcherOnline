// Witcher Online — hit relay (rung 4, shared aggro part 2).
//
// When a monster on *this* game hits a party member's ghost (possible since
// sharedAggro.ws made ghosts legal targets), the ghost itself takes nothing (it
// is invulnerable). Instead we relay the hit to that member's game, which applies
// it to its own player.
//
// Sender: a wrap on W3DamageManagerProcessor.ProcessAction sees the action before
// any mitigation. If the victim is a party ghost and the attacker is an eligible
// hostile (WO_IsNudgeableMonster), the raw damage per type is queued and sent on
// UPDATE4 fields 29-35 (see PROTOCOL.md), one event per packet.
//
// Receiver: if the event names us, we find our own copy of the attacker (nearest
// eligible hostile to the reported position, WO_FindSyncTarget) and apply the
// same raw damage types from that copy to thePlayer. Our armour, resistances and
// the copy's attack power then apply exactly as for a local hit. Defence is local:
// if we are dodging at that moment, the hit is dropped.
//
// Damage types travel as "code:value/code:value" (no spaces on the wire). Script
// cannot build a `name` from a string, so codes map to theGame.params constants.

@addField(r_MultiplayerClient)
var woPHitQTo : array<string>;
@addField(r_MultiplayerClient)
var woPHitQTypes : array<string>;
@addField(r_MultiplayerClient)
var woPHitQHint : array<string>;
@addField(r_MultiplayerClient)
var woPHitQPos : array<Vector>;

@addField(r_MultiplayerClient)
var woPHitSeq : int;
@addField(r_MultiplayerClient)
var woPHitOutTo : string;
@addField(r_MultiplayerClient)
var woPHitOutTypes : string;
@addField(r_MultiplayerClient)
var woPHitOutHint : string;
@addField(r_MultiplayerClient)
var woPHitOutPos : Vector;

@addField(r_RemotePlayer)
var woPHitSeqSeen : bool;
@addField(r_RemotePlayer)
var woPHitSeqApplied : int;

// --- damage type codes (wire) ---

function WO_DmgTypeName(code : int) : name
{
	switch(code)
	{
		case 0: return theGame.params.DAMAGE_NAME_DIRECT;
		case 1: return theGame.params.DAMAGE_NAME_PHYSICAL;
		case 2: return theGame.params.DAMAGE_NAME_SILVER;
		case 3: return theGame.params.DAMAGE_NAME_SLASHING;
		case 4: return theGame.params.DAMAGE_NAME_PIERCING;
		case 5: return theGame.params.DAMAGE_NAME_BLUDGEONING;
		case 6: return theGame.params.DAMAGE_NAME_RENDING;
		case 7: return theGame.params.DAMAGE_NAME_ELEMENTAL;
		case 8: return theGame.params.DAMAGE_NAME_FIRE;
		case 9: return theGame.params.DAMAGE_NAME_FORCE;
		case 10: return theGame.params.DAMAGE_NAME_FROST;
		case 11: return theGame.params.DAMAGE_NAME_POISON;
		case 12: return theGame.params.DAMAGE_NAME_SHOCK;
		case 13: return theGame.params.DAMAGE_NAME_MORALE;
		case 14: return theGame.params.DAMAGE_NAME_STAMINA;
	}
	return theGame.params.DAMAGE_NAME_PHYSICAL;
}

function WO_DmgTypeCode(n : name) : int
{
	var i : int;
	for(i = 0; i <= 14; i += 1)
	{
		if(WO_DmgTypeName(i) == n) return i;
	}
	return 1;   // unknown -> physical
}

function WO_EncodeDamageTypes(act : W3DamageAction) : string
{
	var dts : array<SRawDamage>;
	var enc : string;
	var i : int;

	act.GetDTs(dts);
	enc = "";
	for(i = 0; i < dts.Size(); i += 1)
	{
		if(dts[i].dmgVal <= 0) continue;
		if(enc != "") enc += "/";
		enc += "" + WO_DmgTypeCode(dts[i].dmgType) + ":" + FloatToStringPrec(dts[i].dmgVal, 1);
	}
	if(enc == "") return "none";
	return enc;
}

// --- sender ---

@addMethod(r_MultiplayerClient)
public function WO_OnGhostHit(act : W3DamageAction)
{
	var victim : CActor;
	var attacker : CNewNPC;
	var members : array<r_RemotePlayer>;
	var toName : string;
	var types : string;
	var i : int;

	victim = (CActor)act.victim;
	attacker = (CNewNPC)act.attacker;
	if(!victim || !attacker) return;
	// Every exit below is traced: hits on a ghost are rare, and a silent drop cost a
	// relaunch (DealsAnyDamage() reads processedDmg, which is still 0 at this point).
	if(!WO_IsNudgeableMonster(attacker))
	{
		WO_Dbg("HitRelay: ghost hit by '" + attacker.GetDisplayName() + "' ignored (attacker not an eligible hostile)");
		return;
	}
	if(act.IsDoTDamage())
	{
		WO_Dbg("HitRelay: ghost hit by '" + attacker.GetDisplayName() + "' ignored (damage over time)");
		return;
	}
	if(act.GetDamageValueTotal() <= 0)
	{
		WO_Dbg("HitRelay: ghost hit by '" + attacker.GetDisplayName() + "' ignored (no raw damage)");
		return;
	}

	toName = "";
	members = getPartyMembers();
	for(i = 0; i < members.Size(); i += 1)
	{
		if(members[i] && WO_AggroGhostOf(members[i]) == victim)
		{
			toName = members[i].username;
			break;
		}
	}
	if(toName == "")
	{
		WO_Dbg("HitRelay: hit on an MPEntity that is not a party ghost, ignored");
		return;
	}

	types = WO_EncodeDamageTypes(act);
	if(types == "none") return;

	if(woPHitQTo.Size() >= 10)
	{
		woPHitQTo.Erase(0);
		woPHitQTypes.Erase(0);
		woPHitQHint.Erase(0);
		woPHitQPos.Erase(0);
	}
	woPHitQTo.PushBack(toName);
	woPHitQTypes.PushBack(types);
	woPHitQHint.PushBack(WO_KillHintFor(attacker));
	woPHitQPos.PushBack(attacker.GetWorldPosition());

	WO_Dbg("HitRelay: '" + attacker.GetDisplayName() + "' hit ghost of '" + toName + "' types=" + types + " -> queued");
}

// Appended to UPDATE4 after the dev fields: "seq to types hint x y z" (no leading
// space). One queued event per packet; otherwise the last event is repeated with
// the same seq, which receivers ignore.
@addMethod(r_MultiplayerClient)
public function WO_GatherPlayerHit() : string
{
	var s : string;

	if(woPHitQTo.Size() > 0)
	{
		woPHitSeq += 1;
		woPHitOutTo = woPHitQTo[0];
		woPHitOutTypes = woPHitQTypes[0];
		woPHitOutHint = woPHitQHint[0];
		woPHitOutPos = woPHitQPos[0];
		woPHitQTo.Erase(0);
		woPHitQTypes.Erase(0);
		woPHitQHint.Erase(0);
		woPHitQPos.Erase(0);
	}

	if(woPHitSeq <= 0 || woPHitOutTo == "")
	{
		return "0 none none none 0 0 0";
	}

	s = "" + woPHitSeq + " " + woPHitOutTo + " " + woPHitOutTypes + " ";
	if(woPHitOutHint != "") s += woPHitOutHint; else s += "none";
	s += " " + woPHitOutPos.X + " " + woPHitOutPos.Y + " " + woPHitOutPos.Z;
	return s;
}

@wrapMethod(W3DamageManagerProcessor)
function ProcessAction(act : W3DamageAction)
{
	var client : r_MultiplayerClient;
	var victimActor : CActor;

	if(act && act.attacker)
	{
		victimActor = (CActor)act.victim;
		if(victimActor && victimActor.HasTag('MPEntity'))
		{
			client = theGame.r_getMultiplayerClient();
			if(client) client.WO_OnGhostHit(act);
		}
	}

	wrappedMethod(act);
}

// --- receiver ---

// Called from updatePlayerData4 with the sender resolved, while WO_* accessors
// are valid. Fields 29-35.
@addMethod(r_MultiplayerClient)
public function WO_HandlePlayerHit(gp : r_RemotePlayer)
{
	var seq : int;
	var toName : string;
	var types : string;
	var hintStr : string;
	var pos : Vector;

	if(!gp) return;

	seq = WO_Int(29);
	toName = WO_Str(30);
	types = WO_Str(31);
	hintStr = WO_Str(32);
	pos.X = WO_Float(33);
	pos.Y = WO_Float(34);
	pos.Z = WO_Float(35);

	// Same baseline rule as the dev channel: first sight sets the baseline even at 0.
	if(!gp.woPHitSeqSeen)
	{
		gp.woPHitSeqSeen = true;
		gp.woPHitSeqApplied = seq;
		return;
	}
	if(seq <= gp.woPHitSeqApplied) return;
	gp.woPHitSeqApplied = seq;

	if(toName != getUsername()) return;   // a hit on someone else's ghost

	if(!WO_SamePartyAs(gp))
	{
		WO_Dbg("HitRelay: #" + seq + " from " + gp.username + " -> BLOCKED not same party");
		return;
	}

	WO_ApplyRelayedHit(gp.username, seq, types, hintStr, pos);
}

@addMethod(r_MultiplayerClient)
public function WO_ApplyRelayedHit(fromName : string, seq : int, types : string, hintStr : string, pos : Vector)
{
	var attacker : CNewNPC;
	var action : W3DamageAction;
	var rest : string;
	var part : string;
	var codeStr : string;
	var valStr : string;
	var hpBefore : float;
	var added : int;

	if(!thePlayer || !thePlayer.IsAlive()) return;

	if(thePlayer.IsCurrentlyDodging())
	{
		WO_Dbg("HitRelay: #" + seq + " from " + fromName + " types=" + types + " -> DODGED locally");
		return;
	}

	attacker = WO_FindSyncTarget(pos, hintStr);
	if(!attacker)
	{
		WO_Dbg("HitRelay: #" + seq + " from " + fromName + " types=" + types + " -> NO local attacker near reported position");
		return;
	}

	hpBefore = thePlayer.GetStat(BCS_Vitality);

	action = new W3DamageAction in theGame.damageMgr;
	action.Initialize(attacker, thePlayer, attacker, "WO_HitRelay", EHRT_Light, CPS_AttackPower, true, false, false, false);

	added = 0;
	rest = types;
	while(rest != "")
	{
		if(!StrSplitFirst(rest, "/", part, rest))
		{
			part = rest;
			rest = "";
		}
		if(StrSplitFirst(part, ":", codeStr, valStr))
		{
			action.AddDamage(WO_DmgTypeName(StringToInt(codeStr, 1)), StringToFloat(valStr, 0));
			added += 1;
		}
	}

	if(added == 0)
	{
		delete action;
		WO_Dbg("HitRelay: #" + seq + " from " + fromName + " types='" + types + "' -> nothing to apply");
		return;
	}

	theGame.damageMgr.ProcessAction(action);
	delete action;

	WO_Dbg("HitRelay: #" + seq + " from " + fromName + " '" + attacker.GetDisplayName() + "' types=" + types
		+ " vitality " + FloatToStringPrec(hpBefore, 0) + " -> " + FloatToStringPrec(thePlayer.GetStat(BCS_Vitality), 0));
}
