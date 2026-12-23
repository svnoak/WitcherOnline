// Witcher Online — party monster kill sync (v1, Remastered port extension).
//
// Each client plays in its own copy of the world, so monsters are not shared.
// This feature narrows that gap: when a party member kills a monster, the
// matching monster near the same spot in your world is killed too, so a party
// clears nests and contracts together.
//
// Scope and safety:
// - Party members only (same party leader), same area only.
// - Hostile, unprotected creatures only (WO_IsNudgeableMonster: attitude-based, so beasts
//   and bandits count; neutral NPCs, quest-immortals and fistfight opponents never do).
// - Never ignores immortality/quest protection (Kill with ignoreImmortality=false).
// - Toggle: Mods settings -> "Sync Party Monster Kills".

@addField(r_MultiplayerClient)
var woKillSeq : int;

@addField(r_MultiplayerClient)
var woKillPos : Vector;

@addField(r_MultiplayerClient)
var woKillHint : string;

// Kills not sent yet. UPDATE4 has room for one per packet, and a bomb or sign can kill
// several monsters inside one 50 ms tick.
@addField(r_MultiplayerClient)
var woKillQueuePos : array<Vector>;

@addField(r_MultiplayerClient)
var woKillQueueHint : array<string>;

@addField(r_MultiplayerClient)
var woLastKillVictim : CActor;

@addField(r_RemotePlayer)
var woKillSeqSeen : bool;

@addField(r_RemotePlayer)
var woKillSeqApplied : int;

// Debug trace -> WitcherOnline.log (via the "dbg" tag handled in the client ASI).
function WO_Dbg(text : string)
{
	WO_Send("dbg " + text);
}

// Normalized, space-free monster identity nameHint. Localized, so it is only a
// tie-breaker; proximity does the real matching.
function WO_KillHintFor(victim : CActor) : string
{
	var nameHint : string;

	nameHint = StrReplaceAll(StrLower(victim.GetDisplayName()), " ", "_");

	if(nameHint == "")
	{
		return "none";
	}

	return nameHint;
}

@addMethod(r_MultiplayerClient)
public function WO_RecordMonsterKill(victim : CActor)
{
	var i : int;

	woKillQueuePos.PushBack(victim.GetWorldPosition());
	woKillQueueHint.PushBack(WO_SyncHint((CNewNPC)victim));
	woLastKillVictim = victim;

	// The kill replaces any damage still queued for this monster. Sent after the kill, that
	// damage would find the monster dead and land on its nearest neighbour instead.
	for(i = woDmgQueue.Size() - 1; i >= 0; i -= 1)
	{
		if(woDmgQueue[i].victim == victim)
		{
			woDmgQueue.Erase(i);
		}
	}
}

// Called once per UPDATE4 gather (50ms): promotes the oldest queued kill to the
// outgoing wire fields.
@addMethod(r_MultiplayerClient)
public function WO_FlushKillEvent()
{
	if(woKillQueuePos.Size() == 0)
	{
		return;
	}

	woKillSeq += 1;
	woKillPos = woKillQueuePos[0];
	woKillHint = woKillQueueHint[0];
	woKillQueuePos.Erase(0);
	woKillQueueHint.Erase(0);
}

@addMethod(r_MultiplayerClient)
public function WO_SamePartyAs(gp : r_RemotePlayer) : bool
{
	var myLeader : string;
	var theirLeader : string;

	if(!gp)
	{
		return false;
	}

	if(getInParty() && getJoinedParty() != "")
	{
		myLeader = getJoinedParty();
	}
	else
	{
		myLeader = getUsername();
	}

	if(gp.inParty && gp.joinedParty != "")
	{
		theirLeader = gp.joinedParty;
	}
	else
	{
		theirLeader = gp.username;
	}

	if(myLeader == "" || myLeader == "none")
	{
		return false;
	}

	return myLeader == theirLeader;
}

// Proximity matcher shared by kill and damage sync: nearest living monster
// within 15m of the reported position, preferring display-name matches.
@addMethod(r_MultiplayerClient)
public function WO_FindSyncTarget(syncPos : Vector, nameHint : string) : CNewNPC
{
	var ents : array<CGameplayEntity>;
	var npc : CNewNPC;
	var best : CNewNPC;
	var bestDist : float;
	var bestHintMatch : bool;
	var d : float;
	var hintMatch : bool;
	var m : WO_Monster;
	var plain : string;
	var gid : string;
	var i : int;

	if(!thePlayer)
	{
		return NULL;
	}

	// A shared monster is named exactly ("wolf#gid", monsterSync.ws). If that one is
	// already dead here, nothing else may take its place.
	if(StrSplitFirst(nameHint, "#", plain, gid))
	{
		m = WO_MonsterByGid(gid);
		if(m)
		{
			if(m.npc && m.npc.IsAlive()) return m.npc;
			return NULL;
		}
		if(woMonDone.Contains(gid)) return NULL;
		nameHint = plain;
	}

	// Too far away to be the same encounter (also guards against coordinate
	// collisions while the remote player data still says the same area).
	if(VecDistance(thePlayer.GetWorldPosition(), syncPos) > 200)
	{
		return NULL;
	}

	FindGameplayEntitiesInSphere(ents, syncPos, 15, 200, , FLAG_OnlyAliveActors);

	WO_Dbg("FindSyncTarget: myPos dist=" + FloatToStringPrec(VecDistance(thePlayer.GetWorldPosition(), syncPos), 1) + " entities=" + ents.Size());

	bestDist = 1000000;
	bestHintMatch = false;

	for(i = 0; i < ents.Size(); i += 1)
	{
		npc = (CNewNPC)ents[i];

		if(!npc)
		{
			WO_Dbg("  ent[" + i + "] not a CNewNPC");
			continue;
		}

		if(!npc.IsAlive() || npc.HasTag('MPEntity'))
		{
			continue;
		}

		// Only sync to things you are actually fighting.
		if(npc.GetAttitude(thePlayer) != AIA_Hostile)
		{
			continue;
		}

		// Protected actors: quest-immortal/invulnerable NPCs, and fist-fight
		// opponents the game intends to knock unconscious rather than kill.
		// Dropping these keeps hostile humans (bandits, Wild Hunt, hunters) in
		// scope while never breaking brawls or scripted encounters.
		if(npc.IsImmortal() || npc.IsInvulnerable() || npc.WillBeUnconscious() || npc.IsKnockedUnconscious() || npc.IsInFistFightMiniGame())
		{
			WO_Dbg("  ent[" + i + "] '" + npc.GetDisplayName() + "' SKIP protected (immortal/invuln/unconscious/fistfight)");
			continue;
		}

		WO_Dbg("  ent[" + i + "] '" + npc.GetDisplayName() + "' eligible (monster=" + npc.IsMonster() + " human=" + npc.IsHuman() + ")");

		d = VecDistance(npc.GetWorldPosition(), syncPos);
		hintMatch = (nameHint != "" && nameHint != "none" && WO_KillHintFor(npc) == nameHint);

		if(!best || (hintMatch && !bestHintMatch) || (hintMatch == bestHintMatch && d < bestDist))
		{
			best = npc;
			bestDist = d;
			bestHintMatch = hintMatch;
		}
	}

	return best;
}

@addMethod(r_MultiplayerClient)
public function WO_ApplySyncedKill(killPos : Vector, nameHint : string)
{
	var best : CNewNPC;

	best = WO_FindSyncTarget(killPos, nameHint);

	if(best)
	{
		WO_KillSynced(best);
	}
	else
	{
		WO_Dbg("KillSync: no target for '" + nameHint + "'");
	}
}

// Kill our copy of a monster that died on another game.
@addMethod(r_MultiplayerClient)
public function WO_KillSynced(npc : CNewNPC)
{
	var xpBefore : int;

	// Guarded like synced damage: Kill() passes thePlayer as attacker, so without
	// the flag our OnDeath hook took this for our own kill and reported it back,
	// and the sender then killed the next matching monster: a kill cascade.
	// thePlayer as attacker is also what makes vanilla grant the kill XP.
	WO_PuppetRelease(npc);
	xpBefore = WO_TotalExp();
	woApplyingSyncedDamage = true;
	npc.Kill('WO_KillSync', false, thePlayer);
	woApplyingSyncedDamage = false;
	WO_Dbg("KillSync: applied mirrored kill on '" + npc.GetDisplayName() + "' xp " + xpBefore + " -> " + WO_TotalExp());
}

@addMethod(r_MultiplayerClient)
public function WO_HandleRemoteKill(gp : r_RemotePlayer, killSeq : int, killHint : string, killX : float, killY : float, killZ : float)
{
	var killPos : Vector;

	if(!gp)
	{
		return;
	}

	// First time we see this player's counter: take it as the baseline (0 included) so
	// stale kills from before we met are never replayed, and their first kill counts.
	if(!gp.woKillSeqSeen)
	{
		gp.woKillSeqSeen = true;
		gp.woKillSeqApplied = killSeq;
		return;
	}

	if(killSeq <= gp.woKillSeqApplied)
	{
		return;
	}

	gp.woKillSeqApplied = killSeq;

	if(!theGame.GetInGameConfigWrapper().GetVarValue('MPGhosts_Main', 'MPGhosts_KillSync'))
	{
		return;
	}

	if(!WO_SamePartyAs(gp))
	{
		return;
	}

	// Same-area guard: world coordinates overlap between maps.
	if(gp.area != WO_AreaNameToType(theGame.GetCommonMapManager().GetCurrentArea()))
	{
		return;
	}

	killPos.X = killX;
	killPos.Y = killY;
	killPos.Z = killZ;

	WO_ApplySyncedKill(killPos, killHint);
}

// ---------------------------------------------------------------------------
// Damage mirroring: hits the local player lands on monsters are replayed onto
// the party's matching monsters, so fights share an effective health pool.
// Staggers/knockdowns stay local by design (EHRT_None).
// ---------------------------------------------------------------------------

struct WO_SyncedDamageEvent
{
	var pos : Vector;
	var nameHint : string;
	var amount : float;
	var victim : CActor;
}

@addField(r_MultiplayerClient)
var woDmgQueue : array<WO_SyncedDamageEvent>;

@addField(r_MultiplayerClient)
var woDmgSeq : int;

@addField(r_MultiplayerClient)
var woDmgOutPos : Vector;

@addField(r_MultiplayerClient)
var woDmgOutHint : string;

@addField(r_MultiplayerClient)
var woDmgOutAmount : float;

@addField(r_MultiplayerClient)
var woApplyingSyncedDamage : bool;

@addField(r_RemotePlayer)
var woDmgSeqSeen : bool;

@addField(r_RemotePlayer)
var woDmgSeqApplied : int;

@addMethod(r_MultiplayerClient)
public function WO_RecordMonsterDamage(victim : CActor, amount : float)
{
	var ev : WO_SyncedDamageEvent;
	var nameHint : string;
	var pos : Vector;
	var m : WO_Monster;
	var i : int;

	if(amount <= 0)
	{
		return;
	}

	if(WO_CoopActive())
	{
		// Hitting a monster nobody runs makes it ours. For our own monsters the health in
		// our report tells the others; a damage event on top would count twice.
		m = WO_MonsterByNpc((CNewNPC)victim);
		if(!m) m = WO_MonsterClaim((CNewNPC)victim);
		if(m)
		{
			if(m.ownerName == getUsername()) return;
		}
	}

	nameHint = WO_SyncHint((CNewNPC)victim);
	pos = victim.GetWorldPosition();

	// Merge with a queued event for the same monster so rapid hits coalesce. The same actor,
	// not the same name nearby: an area hit on a pack must stay one event per monster.
	for(i = 0; i < woDmgQueue.Size(); i += 1)
	{
		if(woDmgQueue[i].victim == victim)
		{
			woDmgQueue[i].amount += amount;
			woDmgQueue[i].pos = pos;
			return;
		}
	}

	if(woDmgQueue.Size() >= 20)
	{
		woDmgQueue.Erase(0);
	}

	ev.pos = pos;
	ev.nameHint = nameHint;
	ev.amount = amount;
	ev.victim = victim;
	woDmgQueue.PushBack(ev);
}

// Called once per UPDATE4 gather (50ms): promotes the oldest queued damage
// event to the outgoing wire fields.
@addMethod(r_MultiplayerClient)
public function WO_FlushDamageEvent()
{
	if(woDmgQueue.Size() == 0)
	{
		return;
	}

	woDmgSeq += 1;
	woDmgOutPos = woDmgQueue[0].pos;
	woDmgOutHint = woDmgQueue[0].nameHint;
	woDmgOutAmount = woDmgQueue[0].amount;
	woDmgQueue.Erase(0);
}

@addMethod(r_MultiplayerClient)
public function WO_ApplySyncedDamage(dmgPos : Vector, nameHint : string, amount : float, optional fromGp : r_RemotePlayer)
{
	var target : CNewNPC;

	if(!thePlayer || amount <= 0)
	{
		return;
	}

	target = WO_FindSyncTarget(dmgPos, nameHint);

	if(!target)
	{
		WO_Dbg("ApplySyncedDamage: NO TARGET");
		return;
	}

	WO_Dbg("ApplySyncedDamage: " + FloatToStringPrec(amount, 0) + " -> '" + target.GetDisplayName() + "' hpBefore=" + FloatToStringPrec(target.GetHealthPercents(), 0));

	WO_DealSyncedDamage(target, amount);

	WO_Dbg("ApplySyncedDamage: done, hpAfter=" + FloatToStringPrec(target.GetHealthPercents(), 0));

	// sharedAggro.ws: credit the hit to the sender's ghost (no-op unless aggro mode 1)
	WO_AggroCreditHit(target, fromGp);
}

// Take exactly this much health from our copy, without a hit reaction or an echo.
@addMethod(r_MultiplayerClient)
public function WO_DealSyncedDamage(target : CNewNPC, amount : float)
{
	var action : W3DamageAction;

	woApplyingSyncedDamage = true;

	action = new W3DamageAction in theGame.damageMgr;
	action.Initialize(thePlayer, target, theGame, "WO_DamageSync", EHRT_None, CPS_Undefined, false, false, false, true);
	action.AddDamage(theGame.params.DAMAGE_NAME_DIRECT, amount);
	action.SetCanPlayHitParticle(false);
	theGame.damageMgr.ProcessAction(action);
	delete action;

	woApplyingSyncedDamage = false;
}

@addMethod(r_MultiplayerClient)
public function WO_HandleRemoteDamage(gp : r_RemotePlayer, dmgSeq : int, dmgHint : string, dmgX : float, dmgY : float, dmgZ : float, dmgAmount : float)
{
	var dmgPos : Vector;
	var myLeader : string;
	var plain : string;
	var gid : string;
	var m : WO_Monster;

	if(!gp)
	{
		return;
	}

	if(!gp.woDmgSeqSeen)
	{
		gp.woDmgSeqSeen = true;
		gp.woDmgSeqApplied = dmgSeq;
		WO_Dbg("  -> baseline set to " + dmgSeq);
		return;
	}

	if(dmgSeq <= gp.woDmgSeqApplied)
	{
		return;
	}

	gp.woDmgSeqApplied = dmgSeq;
	WO_Dbg("HandleRemoteDamage: seq=" + dmgSeq + " from " + gp.username + " amount=" + FloatToStringPrec(dmgAmount, 0));

	if(!theGame.GetInGameConfigWrapper().GetVarValue('MPGhosts_Main', 'MPGhosts_KillSync'))
	{
		WO_Dbg("  -> BLOCKED by toggle");
		return;
	}

	if(!WO_SamePartyAs(gp))
	{
		if(getInParty() && getJoinedParty() != "")
		{
			myLeader = getJoinedParty();
		}
		else
		{
			myLeader = getUsername();
		}

		WO_Dbg("  -> BLOCKED not same party (me='" + myLeader + "' them inParty=" + gp.inParty + " joined='" + gp.joinedParty + "')");
		return;
	}

	if(gp.area != WO_AreaNameToType(theGame.GetCommonMapManager().GetCurrentArea()))
	{
		WO_Dbg("  -> BLOCKED area mismatch (them=" + (int)gp.area + " me=" + (int)WO_AreaNameToType(theGame.GetCommonMapManager().GetCurrentArea()) + ")");
		return;
	}

	// Only the monster's owner takes the damage; the others get the result from the
	// owner's report.
	if(StrSplitFirst(dmgHint, "#", plain, gid))
	{
		m = WO_MonsterByGid(gid);
		if(!m) return;
		if(m.ownerName != getUsername()) return;
	}

	dmgPos.X = dmgX;
	dmgPos.Y = dmgY;
	dmgPos.Z = dmgZ;

	WO_Dbg("  -> applying at (" + FloatToStringPrec(dmgX,0) + "," + FloatToStringPrec(dmgY,0) + "," + FloatToStringPrec(dmgZ,0) + ")");
	WO_ApplySyncedDamage(dmgPos, dmgHint, dmgAmount, gp);
}

// Set once when UPDATE4 sync data arrives from a player the game has not
// registered yet (no UPDATE1 ingested) — the most silent failure mode.
@addField(r_MultiplayerClient)
var woWarnedNoGp : bool;

// Which of our hits/kills are sent to the party: any creature that is hostile to
// the player and not protected (WO_IsNudgeableMonster: attitude-based, so beasts
// such as wolves count, bandits count, neutral townsfolk / quest-immortals and
// fistfight opponents do not). The receiving side applies the same rule.
// Evaluated BEFORE the wrapped event runs: after a killing blow IsAlive() is false.
function WO_ShouldSyncHitOn(npc : CNewNPC) : bool
{
	var client : r_MultiplayerClient;

	if(!npc || !thePlayer) return false;
	client = theGame.r_getMultiplayerClient();
	if(!client) return false;
	if(client.woApplyingSyncedDamage) return false;
	return client.WO_IsNudgeableMonster(npc);
}

// Same rule for a kill, minus IsAlive(): OnDeath runs after the actor is already dead
// (verified 2026-10-24: 21 hit reports on two wolves, zero kill reports).
function WO_ShouldSyncKillOn(npc : CNewNPC) : bool
{
	var client : r_MultiplayerClient;

	if(!npc || !thePlayer) return false;
	client = theGame.r_getMultiplayerClient();
	if(!client) return false;
	if(client.woApplyingSyncedDamage) return false;
	if(npc.HasTag('MPEntity')) return false;
	if(npc.GetAttitude(thePlayer) != AIA_Hostile) return false;
	if(npc.IsImmortal() || npc.IsInvulnerable() || npc.WillBeUnconscious() || npc.IsKnockedUnconscious() || npc.IsInFistFightMiniGame()) return false;
	return true;
}

// Record kills made by the local player.
@wrapMethod(CNewNPC)
function OnDeath( damageAction : W3DamageAction )
{
	var attackerActor : CActor;
	var eligible : bool;

	eligible = WO_ShouldSyncKillOn(this);

	wrappedMethod(damageAction);

	if(damageAction)
	{
		attackerActor = (CActor)damageAction.attacker;

		if(attackerActor == thePlayer && !this.HasTag('MPEntity'))
		{
			// One line per kill we make: cheap, and the only way to see a dropped kill.
			WO_Dbg("KillSync: we killed '" + this.GetDisplayName() + "' -> " + WO_B(eligible) + " (1 = sent)");
			if(eligible)
			{
				theGame.r_getMultiplayerClient().WO_RecordMonsterKill(this);
				theGame.r_getMultiplayerClient().WO_RememberKill(this);   // clearedPlaces.ws
			}
		}
	}
}

// Record damage the local player deals (post-mitigation values).
@wrapMethod(CNewNPC)
function OnTakeDamage( action : W3DamageAction )
{
	var attackerActor : CActor;
	var total : float;
	var eligible : bool;

	eligible = WO_ShouldSyncHitOn(this);

	wrappedMethod(action);

	if(action && eligible)
	{
		attackerActor = (CActor)action.attacker;

		if(attackerActor == thePlayer)
		{
			total = action.processedDmg.vitalityDamage + action.processedDmg.essenceDamage;

			// A killing blow is reported by OnDeath, which has already run at this point.
			if(total > 0 && (this.IsAlive() || theGame.r_getMultiplayerClient().woLastKillVictim != this))
			{
				theGame.r_getMultiplayerClient().WO_RecordMonsterDamage(this, total);
			}

			// sharedAggro.ws (mode 1): our own hit re-evaluates the target, same as
			// a friend's synced hit.
			theGame.r_getMultiplayerClient().WO_AggroReevalOnHit(this, thePlayer);
		}
	}
}

// Solo smoke test: pretends a party member reported a kill at your position —
// the nearest living monster within 15m should drop dead.
exec function testkillsync()
{
	theGame.r_getMultiplayerClient().WO_ApplySyncedKill(thePlayer.GetWorldPosition(), "");
}

// Solo smoke test for damage mirroring: deals the given damage to the nearest
// living monster within 15m through the synced-damage path.
exec function testdmgsync(amount : float)
{
	theGame.r_getMultiplayerClient().WO_ApplySyncedDamage(thePlayer.GetWorldPosition(), "", amount);
}

// Total experience points earned (diagnostic for shared kill XP).
function WO_TotalExp() : int
{
	var w : W3PlayerWitcher;

	w = GetWitcherPlayer();
	if(!w || !w.levelManager) return -1;
	return w.levelManager.GetPointsTotal(EExperiencePoint);
}
