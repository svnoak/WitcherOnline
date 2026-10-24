// Witcher Online — monster position nudge (rung 3, prototype).
//
// Goal: make the same monsters appear in roughly the same place for a party, so
// AoE (bombs, Northern Wind, Yrden) can be planned around a shared layout —
// WITHOUT taking over monster AI (that is rung 4).
//
// Approach: one party member is the position *authority* (deterministically the
// lexicographically-smallest username present). The authority broadcasts the
// positions of the monsters it is engaged with on the existing 50 ms UPDATE4
// packet. Every non-authority matches each report to its nearest local
// same-type monster and records it as a *target*; the local 50 ms send tick
// then slides the copy toward its target in small capped steps, independent of
// how often reports arrive (a headless bot reports at 4 Hz, a real client at
// 20 Hz — the motion looks the same). Local AI keeps running on both sides;
// this only tugs copies into alignment.
//
// Position only (HP stays with damage mirroring); only X/Y are nudged so the
// copy keeps its own ground height. Engaged (in-combat) copies are never moved —
// tested 2026-10-23: a teleport-driven position fights the AI-driven animation
// and reads as lag. So this aligns packs *before* a fight; combat stays local.
// Gated by MPGhosts_MonsterSync, default off. Party- and area-scoped. Never
// moves non-monsters or MPEntity ghosts.
//
// Wire: UPDATE4 field 29 = count, then 6 fields per monster (hint x y z heading authState). See
// docs/PROTOCOL.md. Trace: WO_Dbg lines prefixed "MonSync" in WitcherOnline.log.

@addField(r_MultiplayerClient)
var woMonsterClaimed : array<CNewNPC>;   // locals already matched in this report

// Active targets (parallel arrays: WitcherScript struct-in-array writes are awkward).
@addField(r_MultiplayerClient)
var woMonTgtNpc : array<CNewNPC>;
@addField(r_MultiplayerClient)
var woMonTgtPos : array<Vector>;
@addField(r_MultiplayerClient)
var woMonTgtStamp : array<float>;
@addField(r_MultiplayerClient)
var woMonTgtHeading : array<float>;   // authority copy's yaw (degrees)
@addField(r_MultiplayerClient)
var woMonTgtState : array<int>;       // 0 idle, 1 moving, 2 attacking (authority's view)

@addField(r_MultiplayerClient)
var woMonDbgTick : int;                  // rate-limits the per-tick trace
@addField(r_MultiplayerClient)
var woMonTraceBudget : int;              // first N receive traces are unconditional
@addField(r_MultiplayerClient)
var woMonNudgedTotal : int;              // lifetime nudge steps (status line)

// --- shared eligibility (mirrors killSync's rule) ---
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

// Lexicographically-smallest username among me + my same-party members.
// Deterministic across machines, so exactly one player is the authority.
// (WitcherScript has no '<' on strings; StrCmp is the ordering primitive.)
@addMethod(r_MultiplayerClient)
public function WO_MonsterAuthority() : string
{
	var members : array<r_RemotePlayer>;
	var best : string;
	var i : int;

	best = getUsername();

	members = getPartyMembers();
	for(i = 0; i < members.Size(); i += 1)
	{
		if(members[i] && members[i].username != "" && StrCmp(members[i].username, best) < 0)
		{
			best = members[i].username;
		}
	}

	return best;
}

// --- sender: append our engaged monsters to the UPDATE4 payload ---
// Returns a space-prefixed " count hint x y z hint x y z ..." (capped).
@addMethod(r_MultiplayerClient)
public function WO_GatherMonsterData() : string
{
	var ents : array<CGameplayEntity>;
	var npc : CNewNPC;
	var npcPos : Vector;
	var authState : int;
	var list : string;
	var count : int;
	var i : int;
	var maxMonsters : int;

	maxMonsters = 6;

	if(!thePlayer || !theGame.GetInGameConfigWrapper().GetVarValue('MPGhosts_Main', 'MPGhosts_MonsterSync'))
	{
		return " 0";
	}

	FindGameplayEntitiesInSphere(ents, thePlayer.GetWorldPosition(), 40, 40, , FLAG_OnlyAliveActors);

	for(i = 0; i < ents.Size() && count < maxMonsters; i += 1)
	{
		npc = (CNewNPC)ents[i];

		if(!WO_IsNudgeableMonster(npc))
		{
			continue;
		}

		npcPos = npc.GetWorldPosition();
		list += " " + WO_KillHintFor(npc);
		list += " " + FloatToStringPrec(npcPos.X, 2);
		list += " " + FloatToStringPrec(npcPos.Y, 2);
		list += " " + FloatToStringPrec(npcPos.Z, 2);
		list += " " + FloatToStringPrec(npc.GetHeading(), 1);
		authState = 0;
		if(npc.IsAttacking())
		{
			authState = 2;
		}
		else if(npc.IsMoving())
		{
			authState = 1;
		}
		list += " " + authState;
		count += 1;
	}

	return " " + count + list;
}

// --- receiver: turn the authority's report into local targets ---
// Called from updatePlayerData4 with the sender already resolved (same path
// as kill/damage sync), while the WO_* field accessors are still valid.
@addMethod(r_MultiplayerClient)
public function WO_HandleRemoteMonsters(gp : r_RemotePlayer)
{
	var authority : string;
	var count : int;
	var base : int;
	var k : int;
	var nameHint : string;
	var reportedPos : Vector;
	var trace : bool;
	var matched : int;
	var heading : float;
	var authState : int;

	if(!gp || !thePlayer || !theGame.GetInGameConfigWrapper().GetVarValue('MPGhosts_Main', 'MPGhosts_MonsterSync'))
	{
		return;
	}

	count = WO_Int(34);   // after the event channel, fields 29-33
	if(count <= 0)
	{
		return;
	}

	// First few reports trace unconditionally, then ~1 in 20.
	woMonDbgTick += 1;
	trace = (woMonDbgTick % 20) == 1;
	if(woMonTraceBudget < 5)
	{
		woMonTraceBudget += 1;
		trace = true;
	}

	// Only the authority's report drives nudging, and only when that is not us.
	authority = WO_MonsterAuthority();
	if(authority == getUsername())
	{
		if(trace) WO_Dbg("MonSync: count=" + count + " from " + gp.username + " -> SKIP (I am authority '" + authority + "')");
		return;
	}
	if(gp.username != authority)
	{
		if(trace) WO_Dbg("MonSync: count=" + count + " from " + gp.username + " -> SKIP not authority (authority='" + authority + "')");
		return;
	}

	if(!WO_SamePartyAs(gp))
	{
		if(trace) WO_Dbg("MonSync: count=" + count + " from " + gp.username + " -> SKIP not same party");
		return;
	}

	if(gp.area != WO_AreaNameToType(theGame.GetCommonMapManager().GetCurrentArea()))
	{
		if(trace) WO_Dbg("MonSync: count=" + count + " from " + gp.username + " -> SKIP area mismatch (them=" + (int)gp.area + " me=" + (int)WO_AreaNameToType(theGame.GetCommonMapManager().GetCurrentArea()) + ")");
		return;
	}

	woMonsterClaimed.Clear();

	for(k = 0; k < count; k += 1)
	{
		base = 35 + k * 6;

		nameHint = WO_Str(base);
		reportedPos.X = WO_Float(base + 1);
		reportedPos.Y = WO_Float(base + 2);
		reportedPos.Z = WO_Float(base + 3);
		heading = WO_Float(base + 4);
		authState = WO_Int(base + 5);

		if(WO_RecordMonsterTarget(nameHint, reportedPos, heading, authState, trace))
		{
			matched += 1;
		}
	}

	if(trace) WO_Dbg("MonSync: count=" + count + " from " + gp.username + " -> " + matched + " matched, " + woMonTgtNpc.Size() + " active targets, " + woMonNudgedTotal + " steps total");
}

// Arrays on another object cannot be modified from outside the class, so
// callers (exec commands, devCmd) reset the per-report claim list through this.
@addMethod(r_MultiplayerClient)
public function WO_ResetNudgeClaims()
{
	woMonsterClaimed.Clear();
}

// Match one reported monster to the nearest unclaimed local hostile and
// store/refresh its target. Returns true if a local copy was matched.
@addMethod(r_MultiplayerClient)
public function WO_RecordMonsterTarget(nameHint : string, reportedPos : Vector, heading : float, authState : int, trace : bool) : bool
{
	var ents : array<CGameplayEntity>;
	var npc : CNewNPC;
	var best : CNewNPC;
	var bestDist : float;
	var d : float;
	var i : int;
	var j : int;
	var claimedAlready : bool;
	var candidates : int;
	var slot : int;
	var now : float;

	var matchRadius : float;
	matchRadius = 25;   // a local monster this far from the report is "the same one"

	bestDist = 1000000;

	// Sticky matching: a copy already bound to a report keeps it as long as it is
	// still plausible, so two reports cannot swap wolves between ticks.
	for(i = 0; i < woMonTgtNpc.Size(); i += 1)
	{
		npc = woMonTgtNpc[i];
		if(!WO_IsNudgeableMonster(npc))
		{
			continue;
		}
		if(nameHint != "" && nameHint != "none" && WO_KillHintFor(npc) != nameHint)
		{
			continue;
		}
		claimedAlready = false;
		for(j = 0; j < woMonsterClaimed.Size(); j += 1)
		{
			if(woMonsterClaimed[j] == npc)
			{
				claimedAlready = true;
				break;
			}
		}
		if(claimedAlready)
		{
			continue;
		}
		d = VecDistance(npc.GetWorldPosition(), reportedPos);
		if(d < matchRadius && d < bestDist)
		{
			bestDist = d;
			best = npc;
		}
	}

	if(!best)
	{
		FindGameplayEntitiesInSphere(ents, reportedPos, matchRadius, 40, , FLAG_OnlyAliveActors);
	}

	for(i = 0; i < ents.Size(); i += 1)
	{
		npc = (CNewNPC)ents[i];

		if(!WO_IsNudgeableMonster(npc))
		{
			continue;
		}

		candidates += 1;

		if(nameHint != "" && nameHint != "none" && WO_KillHintFor(npc) != nameHint)
		{
			continue;
		}

		claimedAlready = false;
		for(j = 0; j < woMonsterClaimed.Size(); j += 1)
		{
			if(woMonsterClaimed[j] == npc)
			{
				claimedAlready = true;
				break;
			}
		}
		if(claimedAlready)
		{
			continue;
		}

		d = VecDistance(npc.GetWorldPosition(), reportedPos);
		if(d < bestDist)
		{
			bestDist = d;
			best = npc;
		}
	}

	if(!best)
	{
		if(trace) WO_Dbg("  MonSync '" + nameHint + "' @(" + FloatToStringPrec(reportedPos.X,0) + "," + FloatToStringPrec(reportedPos.Y,0) + "," + FloatToStringPrec(reportedPos.Z,0) + "): no match (" + candidates + " hostile in " + FloatToStringPrec(matchRadius,0) + "m, " + ents.Size() + " entities)");
		return false;
	}

	woMonsterClaimed.PushBack(best);
	now = theGame.GetEngineTimeAsSeconds();

	slot = -1;
	for(i = 0; i < woMonTgtNpc.Size(); i += 1)
	{
		if(woMonTgtNpc[i] == best)
		{
			slot = i;
			break;
		}
	}

	if(slot < 0)
	{
		woMonTgtNpc.PushBack(best);
		woMonTgtPos.PushBack(reportedPos);
		woMonTgtStamp.PushBack(now);
		woMonTgtHeading.PushBack(heading);
		woMonTgtState.PushBack(authState);
	}
	else
	{
		woMonTgtPos[slot] = reportedPos;
		woMonTgtStamp[slot] = now;
		woMonTgtHeading[slot] = heading;
		woMonTgtState[slot] = authState;
	}

	if(trace)
	{
		if(slot < 0)
		{
			WO_Dbg("  MonSync '" + nameHint + "' -> '" + best.GetDisplayName() + "' drift=" + FloatToStringPrec(bestDist,1) + " new target");
		}
		else
		{
			WO_Dbg("  MonSync '" + nameHint + "' -> '" + best.GetDisplayName() + "' drift=" + FloatToStringPrec(bestDist,1) + " target refreshed");
		}
	}
	return true;
}

// --- local tick: slide each targeted copy toward its target (called every 50 ms from wo_get4) ---
@addMethod(r_MultiplayerClient)
public function WO_TickMonsterNudge()
{
	var i : int;
	var npc : CNewNPC;
	var cur : Vector;
	var tgt : Vector;
	var step : Vector;
	var drift : float;
	var stepLen : float;
	var now : float;
	var moved : int;

	var deadzone : float;
	var maxDrift : float;
	var lerp : float;
	var maxStep : float;
	var maxAge : float;
	var inCombat : int;

	deadzone = 0.75;    // below this drift, leave it alone (avoids jitter)
	maxDrift = 30;      // above this, it is a different encounter; don't yank across the map
	lerp = 0.15;        // fraction of the gap to close per 50 ms tick
	maxStep = 0.25;     // metres per tick cap (5 m/s): an idle wolf drifts, never slides
	maxAge = 2.0;       // seconds without a fresh report before a target is dropped

	if(woMonTgtNpc.Size() == 0)
	{
		return;
	}

	now = theGame.GetEngineTimeAsSeconds();

	for(i = woMonTgtNpc.Size() - 1; i >= 0; i -= 1)
	{
		npc = woMonTgtNpc[i];

		if(!WO_IsNudgeableMonster(npc) || (now - woMonTgtStamp[i]) > maxAge)
		{
			WO_PuppetRelease(npc);   // rung-4 hook (monsterPuppet.ws): no-op unless puppeted
			woMonTgtNpc.EraseFast(i);
			woMonTgtPos.EraseFast(i);
			woMonTgtStamp.EraseFast(i);
			woMonTgtHeading.EraseFast(i);
			woMonTgtState.EraseFast(i);
			continue;
		}

		// rung-4 hook (monsterPuppet.ws): when puppeting is on, matched copies are
		// driven by movement actions instead of drifted — engaged or not.
		if(woPuppetEnabled)
		{
			WO_PuppetDrive(npc, woMonTgtPos[i], woMonTgtHeading[i], woMonTgtState[i]);
			continue;
		}

		// Engaged monsters are never nudged: their AI drives the animation and
		// a position override makes run-forward/slide-sideways conflicts (verified
		// 2026-10-23). Alignment is for packs before anyone engages; combat is
		// local until rung 4 gives engaged monsters a single authority.
		if(npc.IsInCombat())
		{
			inCombat += 1;
			continue;
		}

		cur = npc.GetWorldPosition();
		tgt = woMonTgtPos[i];
		tgt.Z = cur.Z;   // keep the copy on its own ground

		drift = VecDistance(cur, tgt);
		if(drift <= deadzone || drift >= maxDrift)
		{
			continue;
		}

		step = (tgt - cur) * lerp;
		stepLen = VecLength(step);
		if(stepLen > maxStep)
		{
			step = step * (maxStep / stepLen);
		}

		npc.Teleport(cur + step);
		woMonNudgedTotal += 1;
		moved += 1;
	}

	// ~once a second while anything is moving
	if(moved > 0 && (woMonNudgedTotal % 20) == 0)
	{
		WO_Dbg("MonSync tick: " + moved + " copies drifting, " + inCombat + " in combat (left alone), " + woMonTgtNpc.Size() + " targets, " + woMonNudgedTotal + " steps total");
	}
}

// Solo smoke test (no bot needed): pretend the authority reported a monster at
// (player + offX, offY). The nearest hostile is targeted and slides there over
// the next second via the normal tick. Prints to WitcherOnline.log ("MonSync").
exec function testnudge(optional offX : float, optional offY : float)
{
	var client : r_MultiplayerClient;
	var target : Vector;
	var ok : bool;

	client = theGame.r_getMultiplayerClient();
	if(!client || !thePlayer)
	{
		return;
	}

	target = thePlayer.GetWorldPosition();
	target.X += offX;
	target.Y += offY;

	client.WO_ResetNudgeClaims();
	ok = client.WO_RecordMonsterTarget("none", target, 0, 0, true);

	if(ok)
	{
		theGame.GetGuiManager().ShowNotification("testnudge: target set (see WitcherOnline.log)");
	}
	else
	{
		theGame.GetGuiManager().ShowNotification("testnudge: no match (see WitcherOnline.log)");
	}
}

// Prints who the position authority currently is (and whether it is you).
exec function monauth()
{
	var client : r_MultiplayerClient;
	var members : array<r_RemotePlayer>;
	var a : string;

	client = theGame.r_getMultiplayerClient();
	if(!client)
	{
		return;
	}

	a = client.WO_MonsterAuthority();
	members = client.getPartyMembers();
	WO_Dbg("MonSync: authority='" + a + "' me='" + client.getUsername() + "' partyMembers=" + members.Size());
	theGame.GetGuiManager().ShowNotification("monster authority: " + a);
}
