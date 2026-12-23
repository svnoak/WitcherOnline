// Witcher Online — hit relay (rung 4, shared aggro part 2).
//
// When a monster on *this* game hits a party member's ghost (possible since
// sharedAggro.ws made ghosts legal targets), the ghost itself takes nothing (it
// is invulnerable). Instead we relay the hit to that member's game, which applies
// it to its own player.
//
// Sender: a wrap on W3DamageManagerProcessor.ProcessAction sees the action before
// any mitigation. If the victim is a party ghost and the attacker is an eligible
// hostile (WO_IsNudgeableMonster), the raw damage per type goes out as a reliable
// "hit" event (eventChannel.ws). Payload: to|types|hint|x|y|z.
//
// Receiver: if the event names us, we find our own copy of the attacker (nearest
// eligible hostile to the reported position, WO_FindSyncTarget) and apply the
// same raw damage types from that copy to thePlayer. Our armour, resistances and
// the copy's attack power then apply exactly as for a local hit. Defence is local:
// a hit is dropped while we roll, or within 200 ms after a roll ends.
//
// Damage types travel as "code:value/code:value" (no spaces on the wire). Script
// cannot build a `name` from a string, so codes map to theGame.params constants.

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
	var apos : Vector;
	var payload : string;
	var seq : int;
	var i : int;

	victim = (CActor)act.victim;
	attacker = (CNewNPC)act.attacker;
	if(!victim || !attacker) return;
	// In a lobby the player being hit decides, on their own screen (authority.ws): the
	// hit on their ghost here is not sent. The relay stays for the dev toggles.
	if(WO_CoopActive()) return;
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

	apos = attacker.GetWorldPosition();
	payload = toName + "|" + types + "|" + WO_KillHintFor(attacker) + "|" + apos.X + "|" + apos.Y + "|" + apos.Z;
	seq = WO_EventQueue("hit", payload);

	WO_Dbg("HitRelay: '" + attacker.GetDisplayName() + "' hit ghost of '" + toName + "' types=" + types + " -> event #" + seq);
}

@wrapMethod(W3DamageManagerProcessor)
function ProcessAction(act : W3DamageAction)
{
	var client : r_MultiplayerClient;
	var victimActor : CActor;
	var attackerNpc : CNewNPC;
	var byPuppet : bool;
	var hpBefore : float;

	byPuppet = false;
	if(act && act.attacker)
	{
		victimActor = (CActor)act.victim;
		if(victimActor && victimActor.HasTag('MPEntity'))
		{
			client = theGame.r_getMultiplayerClient();
			if(client) client.WO_OnGhostHit(act);
		}
		else if(victimActor && victimActor == thePlayer)
		{
			client = theGame.r_getMultiplayerClient();
			attackerNpc = (CNewNPC)act.attacker;
			if(client && attackerNpc) byPuppet = client.WO_IsPuppet(attackerNpc);
			if(byPuppet) hpBefore = thePlayer.GetStat(BCS_Vitality);
		}
	}

	wrappedMethod(act);

	// authority.ws relies on a puppet's swing hurting us; this line is the proof.
	if(byPuppet)
	{
		WO_Dbg("Puppet: '" + attackerNpc.GetDisplayName() + "' HIT US, vitality " + FloatToStringPrec(hpBefore, 0) + " -> " + FloatToStringPrec(thePlayer.GetStat(BCS_Vitality), 0));
	}
}

// --- receiver ---

// Dispatched by eventChannel.ws for type "hit". Payload: to|types|hint|x|y|z.
@addMethod(r_MultiplayerClient)
public function WO_OnHitEvent(gp : r_RemotePlayer, seq : int, payload : string)
{
	var toName : string;
	var types : string;
	var hintStr : string;
	var xs : string;
	var ys : string;
	var zs : string;
	var rest : string;
	var pos : Vector;

	if(!StrSplitFirst(payload, "|", toName, rest)) return;
	if(toName != getUsername()) return;   // a hit on someone else's ghost
	if(!StrSplitFirst(rest, "|", types, rest)) return;
	if(!StrSplitFirst(rest, "|", hintStr, rest)) return;
	if(!StrSplitFirst(rest, "|", xs, rest)) return;
	if(!StrSplitFirst(rest, "|", ys, zs)) return;
	pos.X = StringToFloat(xs, 0);
	pos.Y = StringToFloat(ys, 0);
	pos.Z = StringToFloat(zs, 0);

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

	// Defence is local, with a grace window: the hit reaches us up to ~150 ms (plus
	// network) after it landed on our ghost, so a roll that just ended still counts.
	if(thePlayer.IsCurrentlyDodging())
	{
		WO_Dbg("HitRelay: #" + seq + " from " + fromName + " types=" + types + " -> DODGED locally");
		return;
	}
	if(woLastDodgeAt > 0 && theGame.GetEngineTimeAsSeconds() - woLastDodgeAt <= WO_DodgeGraceSeconds())
	{
		WO_Dbg("HitRelay: #" + seq + " from " + fromName + " types=" + types + " -> DODGED (roll ended "
			+ FloatToStringPrec((theGame.GetEngineTimeAsSeconds() - woLastDodgeAt) * 1000, 0) + " ms ago)");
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

// --- dodge grace window ---

@addField(r_MultiplayerClient)
var woLastDodgeAt : float;   // engine time of the last tick we saw thePlayer mid-roll

function WO_DodgeGraceSeconds() : float
{
	return 0.2;
}

// Called every 50 ms from the UPDATE4 gather.
@addMethod(r_MultiplayerClient)
public function WO_TickDodgeWatch()
{
	if(thePlayer && thePlayer.IsCurrentlyDodging())
	{
		woLastDodgeAt = theGame.GetEngineTimeAsSeconds();
	}
}
