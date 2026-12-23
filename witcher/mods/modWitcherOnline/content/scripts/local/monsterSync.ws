// Witcher Online — the table of shared monsters: claim, report, match, hand over.
// The rules are described in authority.ws.
//
// Identity: the first owner names the monster ("<player>-<launch>-<n>", its gid), and it
// keeps that name when it changes hands. Each game binds the gid to its own copy once, by
// name and distance, so two wolves cannot be mixed up afterwards.
//
// Generation: 1 for a new claim, +1 every time someone takes over. A report with a higher
// generation always wins, so a handover needs no reply: the owner keeps running the
// monster until it sees the new owner's report. A lost packet only delays it.
//
// Wire: UPDATE4 field 34 = count, then 10 fields per monster. See docs/PROTOCOL.md.
// Trace: WO_Dbg lines prefixed "Mon:" in WitcherOnline.log.

class WO_Monster
{
	var npc : CNewNPC;         // our copy
	var gid : string;          // shared identity
	var gen : int;             // how often it was claimed or handed over
	var ownerName : string;
	var since : float;         // when it got this owner, on our clock
	var stamp : float;         // owner: last tick in combat; others: last report
	var offer : string;        // owner: partner who should take it over, "" = nobody
	var deadAt : float;        // when we first saw our copy dead, 0 = alive
	var nextEval : float;      // owner: next target evaluation
	var nextFix : float;       // others: next health correction or repeated kill
	var created : bool;        // made by clearedPlaces.ws, not by this world
	var selfForced : bool;     // owner: forced onto us right after a takeover

	// the owner's latest report
	var pos : Vector;
	var heading : float;
	var act : int;             // 0 idle, 1 moving, 2 attacking, 3 dead
	var hp : float;            // 0..1
}

@addField(r_MultiplayerClient)
var woMons : array<WO_Monster>;
@addField(r_MultiplayerClient)
var woMonDone : array<string>;        // gids of monsters that died, so late packets hit nothing
@addField(r_MultiplayerClient)
var woMonCounter : int;               // gids we handed out
@addField(r_MultiplayerClient)
var woMonNextScan : float;
@addField(r_MultiplayerClient)
var woMonNextBind : float;
@addField(r_MultiplayerClient)
var woMonLastTick : float;

function WO_MonMax() : int         { return 8; }       // reported per player
function WO_MonClaimRange() : float { return 40.0; }
function WO_MonKeepRange() : float { return 60.0; }    // an owner further away lets go
function WO_MonBindRange() : float { return 25.0; }    // a copy this close is "the same one"
function WO_MonStale() : float     { return 2.0; }     // seconds without a report
function WO_MonHold() : float      { return 2.0; }     // shortest ownership, against ping-pong

// A living, hostile, unprotected creature: the only thing we ever share or move.
@addMethod(r_MultiplayerClient)
public function WO_IsNudgeableMonster(npc : CNewNPC) : bool
{
	if(!npc || !npc.IsAlive() || npc.HasTag('MPEntity'))
	{
		return false;
	}

	if(npc.GetAttitude(thePlayer) != AIA_Hostile)
	{
		return false;
	}

	if(npc.IsImmortal() || npc.IsInvulnerable() || npc.WillBeUnconscious() || npc.IsKnockedUnconscious() || npc.IsInFistFightMiniGame())
	{
		return false;
	}

	return true;
}

// --- table ---

@addMethod(r_MultiplayerClient)
public function WO_MonsterByGid(gid : string) : WO_Monster
{
	var i : int;
	for(i = 0; i < woMons.Size(); i += 1)
	{
		if(woMons[i].gid == gid) return woMons[i];
	}
	return NULL;
}

@addMethod(r_MultiplayerClient)
public function WO_MonsterByNpc(npc : CNewNPC) : WO_Monster
{
	var i : int;
	for(i = 0; i < woMons.Size(); i += 1)
	{
		if(woMons[i].npc == npc) return woMons[i];
	}
	return NULL;
}

@addMethod(r_MultiplayerClient)
public function WO_OwnsMonster(npc : CNewNPC) : bool
{
	var m : WO_Monster;

	m = WO_MonsterByNpc(npc);
	if(!m) return false;
	return m.ownerName == getUsername();
}

@addMethod(r_MultiplayerClient)
public function WO_MonsterAdd(npc : CNewNPC, gid : string, gen : int, ownerName : string) : WO_Monster
{
	var m : WO_Monster;

	m = new WO_Monster in this;
	m.npc = npc;
	m.gid = gid;
	m.gen = gen;
	m.ownerName = ownerName;
	m.since = theGame.GetEngineTimeAsSeconds();
	m.stamp = m.since;
	m.hp = 1.0;
	woMons.PushBack(m);
	return m;
}

@addMethod(r_MultiplayerClient)
public function WO_MonsterDrop(m : WO_Monster, why : string)
{
	WO_Dbg("Mon: drop " + m.gid + " owner=" + m.ownerName + " (" + why + ")");
	WO_PuppetRelease(m.npc);   // no-op unless puppeted
	if(m.deadAt > 0)
	{
		if(woMonDone.Size() >= 32) woMonDone.Erase(0);
		woMonDone.PushBack(m.gid);
	}
	woMons.Remove(m);
	if(m.created && m.npc && m.npc.IsAlive()) m.npc.Destroy();
}

@addMethod(r_MultiplayerClient)
public function WO_MonsterForgetAll()
{
	while(woMons.Size() > 0)
	{
		WO_MonsterDrop(woMons[0], "lobby changed");
	}
	WO_PuppetReleaseAll();
}

// Name for kill, damage and hit events: "wolf#<gid>" once shared, else "wolf".
@addMethod(r_MultiplayerClient)
public function WO_SyncHint(npc : CNewNPC) : string
{
	var m : WO_Monster;

	m = WO_MonsterByNpc(npc);
	if(!m) return WO_KillHintFor(npc);
	return WO_KillHintFor(npc) + "#" + m.gid;
}

// --- becoming the owner ---

// Our first fight or hit on a monster nobody owns. NULL when we already run the maximum.
@addMethod(r_MultiplayerClient)
public function WO_MonsterClaim(npc : CNewNPC) : WO_Monster
{
	var i : int;
	var mine : int;

	for(i = 0; i < woMons.Size(); i += 1)
	{
		if(woMons[i].ownerName == getUsername()) mine += 1;
	}
	if(mine >= WO_MonMax()) return NULL;

	woMonCounter += 1;
	WO_Dbg("Mon: claim '" + npc.GetDisplayName() + "' as " + getUsername() + "-" + WO_EventEpoch() + "-" + woMonCounter);
	return WO_MonsterAdd(npc, getUsername() + "-" + WO_EventEpoch() + "-" + woMonCounter, 1, getUsername());
}

@addMethod(r_MultiplayerClient)
public function WO_MonsterTake(m : WO_Monster, why : string)
{
	WO_Dbg("Mon: TAKE '" + m.npc.GetDisplayName() + "' " + m.gid + " from " + m.ownerName + " gen " + (m.gen + 1) + " (" + why + ")");
	WO_MonsterMatchHealth(m);
	WO_PuppetRelease(m.npc);

	m.ownerName = getUsername();
	m.gen += 1;
	m.since = theGame.GetEngineTimeAsSeconds();
	m.stamp = m.since;
	m.nextEval = m.since + WO_MonHold();
	m.offer = "";
	m.selfForced = true;
	m.npc.NoticeActor(thePlayer);
}

// --- tick (every 50 ms, client.ws) ---

@addMethod(r_MultiplayerClient)
public function WO_TickMonsters()
{
	var ents : array<CGameplayEntity>;
	var npc : CNewNPC;
	var now : float;
	var i : int;

	if(!thePlayer || !WO_CoopActive()) return;

	now = theGame.GetEngineTimeAsSeconds();
	if(now < woMonLastTick)
	{
		// the clock restarted (a load): every stored time is meaningless
		WO_MonsterForgetAll();
		woMonNextScan = 0;
		woMonNextBind = 0;
	}
	woMonLastTick = now;

	for(i = woMons.Size() - 1; i >= 0; i -= 1)
	{
		if(!woMons[i].npc)
		{
			WO_MonsterDrop(woMons[i], "copy gone");
		}
		else if(woMons[i].ownerName == getUsername())
		{
			WO_TickOwnMonster(woMons[i], now);
		}
		else
		{
			WO_TickRemoteMonster(woMons[i], now);
		}
	}

	if(now < woMonNextScan || WO_IsDowned()) return;
	woMonNextScan = now + 0.25;

	FindGameplayEntitiesInSphere(ents, thePlayer.GetWorldPosition(), WO_MonClaimRange(), 60, , FLAG_OnlyAliveActors);
	for(i = 0; i < ents.Size(); i += 1)
	{
		npc = (CNewNPC)ents[i];
		if(WO_IsNudgeableMonster(npc) && npc.IsInCombat() && !WO_MonsterByNpc(npc))
		{
			WO_MonsterClaim(npc);
		}
	}
}

@addMethod(r_MultiplayerClient)
public function WO_TickOwnMonster(m : WO_Monster, now : float)
{
	var tgt : CActor;
	var offer : string;

	if(!m.npc.IsAlive())
	{
		// Reported as dead for a while, so the news survives lost packets.
		if(m.deadAt == 0) m.deadAt = now;
		if(now - m.deadAt > WO_MonStale()) WO_MonsterDrop(m, "dead");
		return;
	}
	if(!WO_IsNudgeableMonster(m.npc))
	{
		WO_MonsterDrop(m, "no longer an enemy");
		return;
	}
	if(m.npc.IsInCombat()) m.stamp = now;
	if(now - m.stamp > 5.0)
	{
		WO_MonsterDrop(m, "fight over");
		return;
	}
	if(VecDistance(m.npc.GetWorldPosition(), thePlayer.GetWorldPosition()) > WO_MonKeepRange())
	{
		WO_MonsterDrop(m, "too far away");
		return;
	}

	tgt = m.npc.GetTarget();

	// Right after a takeover our copy has only just got its AI back: point it at us until
	// it has us, then let vanilla targeting go on from there.
	if(m.selfForced)
	{
		if(now - m.since > WO_MonHold())
		{
			m.selfForced = false;
			m.npc.SignalGameplayEvent('UnforceTarget');
		}
		else if(tgt != thePlayer)
		{
			m.npc.SignalGameplayEventParamObject('ForceTarget', thePlayer);
		}
	}

	if(now >= m.nextEval && !m.selfForced)
	{
		m.nextEval = now + 1.0;
		WO_AggroReeval(m.npc, NULL, 250.0);   // a partner must be 2.5 m nearer to draw it away
	}

	offer = "";
	if(now - m.since >= WO_MonHold() || WO_IsDowned())
	{
		offer = WO_MonsterOfferTo(tgt);
	}
	if(offer != m.offer)
	{
		if(offer != "") WO_Dbg("Mon: offer '" + m.npc.GetDisplayName() + "' " + m.gid + " to " + offer);
		m.offer = offer;
	}
}

// The standing partner whose ghost this is, or "".
@addMethod(r_MultiplayerClient)
public function WO_MonsterOfferTo(tgt : CActor) : string
{
	var members : array<r_RemotePlayer>;
	var i : int;

	if(!tgt || !tgt.HasTag('MPEntity')) return "";
	members = getPartyMembers();
	for(i = 0; i < members.Size(); i += 1)
	{
		if(members[i] && WO_AggroGhostOf(members[i]) == tgt && !woDownedNames.Contains(members[i].username))
		{
			return members[i].username;
		}
	}
	return "";
}

@addMethod(r_MultiplayerClient)
public function WO_TickRemoteMonster(m : WO_Monster, now : float)
{
	if(now - m.stamp > WO_MonStale())
	{
		// The owner left, paused, or walked away. If it is on us, it is ours now; the old
		// owner yields to the higher generation should they come back.
		if(m.deadAt == 0 && WO_IsNudgeableMonster(m.npc) && !WO_IsDowned()
			&& VecDistance(m.npc.GetWorldPosition(), thePlayer.GetWorldPosition()) < WO_MonClaimRange())
		{
			WO_MonsterTake(m, "owner silent");
			return;
		}
		WO_MonsterDrop(m, "no reports");
		return;
	}

	if(!m.npc.IsAlive())
	{
		// We killed it, but the owner still reports it alive: our kill got lost.
		if(m.deadAt == 0)
		{
			m.deadAt = now;
			m.nextFix = now + 1.0;
			WO_PuppetRelease(m.npc);
		}
		else if(m.act != 3 && now >= m.nextFix)
		{
			m.nextFix = now + 1.0;
			WO_Dbg("Mon: " + m.gid + " still alive at " + m.ownerName + ", repeating the kill");
			WO_RecordMonsterKill(m.npc);
		}
		return;
	}

	if(m.act == 3)
	{
		WO_KillSynced(m.npc);
		return;
	}
	if(!WO_IsNudgeableMonster(m.npc))
	{
		if(m.created && now - m.since < 1.0) return;   // just created, not hostile yet
		WO_MonsterDrop(m, "no longer an enemy");
		return;
	}

	if(now >= m.nextFix)
	{
		m.nextFix = now + 0.2;
		WO_MonsterMatchHealth(m);
	}
	if(woPuppetEnabled) WO_PuppetDrive(m.npc, m.pos, m.heading, m.act);
}

// Bring our copy down to the owner's health. Never up: our own hits reach the owner a
// moment later. Never to zero: death is reported separately.
@addMethod(r_MultiplayerClient)
public function WO_MonsterMatchHealth(m : WO_Monster)
{
	var gap : float;
	var full : float;

	gap = m.npc.GetHealthPercents() - MaxF(m.hp, 0.01);
	if(gap < 0.02) return;

	full = m.npc.GetStatMax(BCS_Vitality);
	if(m.npc.UsesEssence()) full = m.npc.GetStatMax(BCS_Essence);
	WO_DealSyncedDamage(m.npc, gap * full);
}

// --- sender: our monsters, " count gid gen offer hint x y z heading act hp ..." ---

@addMethod(r_MultiplayerClient)
public function WO_GatherMonsterData() : string
{
	var m : WO_Monster;
	var pos : Vector;
	var list : string;
	var count : int;
	var act : int;
	var i : int;

	if(!thePlayer || !WO_CoopActive()) return " 0";

	for(i = 0; i < woMons.Size() && count < WO_MonMax(); i += 1)
	{
		m = woMons[i];
		if(!m.npc || m.ownerName != getUsername()) continue;

		act = 0;
		if(!m.npc.IsAlive()) act = 3;
		else if(m.npc.IsAttacking()) act = 2;
		else if(m.npc.IsMoving()) act = 1;

		pos = m.npc.GetWorldPosition();
		list += " " + m.gid + " " + m.gen + " ";
		if(m.offer != "") list += m.offer;
		else list += "none";
		list += " " + WO_KillHintFor(m.npc);
		list += " " + FloatToStringPrec(pos.X, 2);
		list += " " + FloatToStringPrec(pos.Y, 2);
		list += " " + FloatToStringPrec(pos.Z, 2);
		list += " " + FloatToStringPrec(m.npc.GetHeading(), 1);
		list += " " + act;
		list += " " + FloatToStringPrec(m.npc.GetHealthPercents(), 3);
		count += 1;
	}

	return " " + count + list;
}

// --- receiver ---
// Called from updatePlayerData4 with the sender already resolved, while the WO_* field
// accessors are still valid.

@addMethod(r_MultiplayerClient)
public function WO_HandleRemoteMonsters(gp : r_RemotePlayer)
{
	var m : WO_Monster;
	var count : int;
	var base : int;
	var k : int;
	var gid : string;
	var gen : int;
	var act : int;
	var pos : Vector;
	var now : float;
	var searched : bool;

	if(!gp || !thePlayer || !WO_CoopActive()) return;
	count = WO_Int(34);
	if(count <= 0) return;
	if(!WO_SamePartyAs(gp)) return;
	if(gp.area != WO_AreaNameToType(theGame.GetCommonMapManager().GetCurrentArea())) return;

	now = theGame.GetEngineTimeAsSeconds();
	for(k = 0; k < count; k += 1)
	{
		base = 35 + k * 10;
		gid = WO_Str(base);
		gen = WO_Int(base + 1);
		pos.X = WO_Float(base + 4);
		pos.Y = WO_Float(base + 5);
		pos.Z = WO_Float(base + 6);
		act = WO_Int(base + 8);

		m = WO_MonsterByGid(gid);
		if(m)
		{
			if(m.ownerName != gp.username)
			{
				if(!WO_ClaimBeats(gen, gp.username, m.gen, m.ownerName)) continue;   // old news
				WO_Dbg("Mon: " + gid + " now run by " + gp.username + " (was " + m.ownerName + ") gen " + gen);
				m.ownerName = gp.username;
				m.since = now;
				m.offer = "";
				m.selfForced = false;
			}
		}
		else
		{
			// Searching for a copy is the expensive part: at most five times a second.
			if(act == 3 || now < woMonNextBind) continue;
			searched = true;
			m = WO_MonsterBind(gid, gen, gp.username, WO_Str(base + 3), pos);
			if(!m)
			{
				WO_NoteMissing(gid, gen, gp.username, pos, now);
				continue;
			}
		}

		m.gen = gen;
		m.stamp = now;
		m.pos = pos;
		m.heading = WO_Float(base + 7);
		m.act = act;
		m.hp = WO_Float(base + 9);

		if(WO_Str(base + 2) == getUsername() && m.npc && !WO_IsDowned() && WO_IsNudgeableMonster(m.npc))
		{
			WO_MonsterTake(m, "offered");
		}
	}
	if(searched) woMonNextBind = now + 0.2;
}

// Find our copy of a newly reported monster: the nearest one of that name which
// nobody else, ourselves included, runs with a better claim.
@addMethod(r_MultiplayerClient)
public function WO_MonsterBind(gid : string, gen : int, sender : string, nameHint : string, pos : Vector) : WO_Monster
{
	var ents : array<CGameplayEntity>;
	var npc : CNewNPC;
	var best : CNewNPC;
	var other : WO_Monster;
	var created : bool;
	var bestDist : float;
	var d : float;
	var i : int;

	if(woMonDone.Contains(gid)) return NULL;
	if(VecDistance(thePlayer.GetWorldPosition(), pos) > 150) return NULL;   // not loaded here

	FindGameplayEntitiesInSphere(ents, pos, WO_MonBindRange(), 60, , FLAG_OnlyAliveActors);
	for(i = 0; i < ents.Size(); i += 1)
	{
		npc = (CNewNPC)ents[i];
		if(!WO_IsNudgeableMonster(npc)) continue;
		if(nameHint != "none" && WO_KillHintFor(npc) != nameHint) continue;

		other = WO_MonsterByNpc(npc);
		if(other)
		{
			if(other.ownerName == sender) continue;   // another monster of the same report
			if(!WO_ClaimBeats(gen, sender, other.gen, other.ownerName)) continue;
		}

		d = VecDistance(npc.GetWorldPosition(), pos);
		if(!best || d < bestDist)
		{
			best = npc;
			bestDist = d;
		}
	}
	if(!best) return NULL;

	other = WO_MonsterByNpc(best);
	if(other)
	{
		created = other.created;
		other.created = false;   // the creature stays, only its identity changes
		WO_MonsterDrop(other, sender + " has the better claim");
	}

	WO_Dbg("Mon: bind '" + best.GetDisplayName() + "' to " + gid + " of " + sender + " drift=" + FloatToStringPrec(bestDist, 1));
	other = WO_MonsterAdd(best, gid, gen, sender);
	other.created = created;
	return other;
}

// Console: list the shared monsters in WitcherOnline.log.
@addMethod(r_MultiplayerClient)
public function WO_MonsterDump()
{
	var m : WO_Monster;
	var line : string;
	var i : int;

	WO_Dbg("Mon: " + woMons.Size() + " shared, coop=" + WO_B(WO_CoopActive()));
	for(i = 0; i < woMons.Size(); i += 1)
	{
		m = woMons[i];
		line = "Mon:   " + m.gid + " owner=" + m.ownerName + " gen=" + m.gen + " offer='" + m.offer + "'";
		if(m.npc)
		{
			line += " '" + m.npc.GetDisplayName() + "' hp=" + FloatToStringPrec(m.npc.GetHealthPercents(), 2)
				+ " puppet=" + WO_B(WO_IsPuppet(m.npc)) + " target=" + WO_AggroLabel(m.npc.GetTarget());
		}
		WO_Dbg(line);
	}
}

exec function monlist()
{
	theGame.r_getMultiplayerClient().WO_MonsterDump();
}
