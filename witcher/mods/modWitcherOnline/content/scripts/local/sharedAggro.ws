// Witcher Online — shared aggro prototype (rung 4, hard problem #4).
//
// The game that runs a monster's real AI must be able to pick a remote party
// member's ghost (the 'MPEntity' CNewNPC from remotePlayer.ws) as a combat
// target, or the friend can never be attacked. Out of the box the ghost is
// unreachable for monster AI on three counts:
//   - it is in 'friendly_to_player', so a wolf does not consider it dangerous;
//   - SetGameplayVisibility(false): btTicket/btTaskAttack refuse invisible targets;
//   - nobody ever noticed it, so it is not in the wolf's noticed-object list.
// Vanilla target selection (CBehTreeCombatTargetSelectionTask) also adds +600 to
// thePlayer, so without forcing, a ghost only wins when it is >6 m closer.
//
// Recipe = vanilla ForceTargetQuest (quests/attitude/quest_attitude.ws):
//   npc.SetAttitude(ghost, AIA_Hostile); npc.NoticeActor(ghost);
//   npc.SignalGameplayEventParamObject('ForceTarget', ghost)   // forced modes only
// Undo: 'UnforceTarget', ForgetActor, ResetAttitude, ghost visibility off.
//
// Runtime toggle only (dev channel `aggro|<mode>` or console `aggro <mode>`):
//   0 off (restores everything)
//   1 vanilla   — ghost is a legal hostile with the player's score bonus, and a
//                 friend's synced hit makes the monster re-evaluate (see bottom)
//   2 split     — test: every second linked monster is forced onto the ghost
//   3 all       — test: every linked monster is forced onto the ghost
// The ghost stays invulnerable. In a lobby a monster that turns to a ghost is handed to
// that player's game (authority.ws); until then, bites on the ghost are relayed
// (hitRelay.ws).
//
// Log lines are prefixed "Aggro:". Each monster's target is traced on change
// only, plus attack start/stop while it targets a ghost.

@addField(r_MultiplayerClient)
var woAggroMode : int;
@addField(r_MultiplayerClient)
var woAggroNextScan : float;
@addField(r_MultiplayerClient)
var woAggroLinked : int;                 // lifetime link count (decides split parity)

@addField(r_MultiplayerClient)
var woAggroNpc : array<CNewNPC>;
@addField(r_MultiplayerClient)
var woAggroGhost : array<CActor>;        // ghost this monster was pointed at
@addField(r_MultiplayerClient)
var woAggroForced : array<bool>;
@addField(r_MultiplayerClient)
var woAggroLastTgt : array<string>;      // last traced target label
@addField(r_MultiplayerClient)
var woAggroLastAtk : array<bool>;        // last traced IsAttacking() while on a ghost

@addField(r_MultiplayerClient)
var woAggroVisGhost : array<CActor>;     // ghosts we made gameplay-visible

// `obj != NULL` does not compile (no OperatorNotEqual for handle vs void); test with if(obj).
function WO_HasActor(a : CActor) : string
{
	if(a) return "1";
	return "0";
}

function WO_HasRP(p : r_RemotePlayer) : string
{
	if(p) return "1";
	return "0";
}

function WO_AttStr(att : EAIAttitude) : string
{
	switch(att)
	{
		case AIA_Hostile: return "hostile";
		case AIA_Neutral: return "neutral";
		case AIA_Friendly: return "friendly";
	}
	return "?";
}

// getPartyMembers() returns the global (party) entries, which carry no ghost.
// The spawned ghost lives on the visible-player entry with the same server id.
@addMethod(r_MultiplayerClient)
public function WO_AggroGhostOf(member : r_RemotePlayer) : CActor
{
	var p : r_RemotePlayer;

	if(!member) return NULL;
	if(member.ghost) return member.ghost;
	p = getPlayerByServerId(member.serverPlayerId);
	if(!p) return NULL;
	return p.ghost;
}

// Human-readable label for a target: "player", "ghost:<name>", display name or "none".
@addMethod(r_MultiplayerClient)
public function WO_AggroLabel(a : CActor) : string
{
	var members : array<r_RemotePlayer>;
	var i : int;

	if(!a) return "none";
	if(a == thePlayer) return "player";
	if(a.HasTag('MPEntity'))
	{
		members = getPartyMembers();
		for(i = 0; i < members.Size(); i += 1)
		{
			if(members[i] && WO_AggroGhostOf(members[i]) == a) return "ghost:" + members[i].username;
		}
		return "ghost:?";
	}
	return a.GetDisplayName();
}

@addMethod(r_MultiplayerClient)
public function WO_AggroSlot(npc : CNewNPC) : int
{
	var i : int;
	for(i = 0; i < woAggroNpc.Size(); i += 1)
	{
		if(woAggroNpc[i] == npc) return i;
	}
	return -1;
}

// Party ghosts within range of the player; made gameplay-visible when makeVisible.
@addMethod(r_MultiplayerClient)
public function WO_AggroCollectGhosts(out ghosts : array<CActor>, range : float, makeVisible : bool)
{
	var members : array<r_RemotePlayer>;
	var g : CActor;
	var i : int;

	ghosts.Clear();
	members = getPartyMembers();
	for(i = 0; i < members.Size(); i += 1)
	{
		if(!members[i] || woDownedNames.Contains(members[i].username)) continue;
		g = WO_AggroGhostOf(members[i]);
		if(!g) continue;
		if(VecDistance(g.GetWorldPosition(), thePlayer.GetWorldPosition()) > range) continue;

		ghosts.PushBack(g);
		if(makeVisible && !woAggroVisGhost.Contains(g))
		{
			g.SetGameplayVisibility(true);
			woAggroVisGhost.PushBack(g);
			WO_Dbg("Aggro: ghost '" + members[i].username + "' made gameplay-visible dist=" + FloatToStringPrec(VecDistance(g.GetWorldPosition(), thePlayer.GetWorldPosition()), 1));
		}
	}
}

@addMethod(r_MultiplayerClient)
public function WO_AggroUnlink(slot : int, why : string)
{
	var npc : CNewNPC;
	var g : CActor;

	npc = woAggroNpc[slot];
	g = woAggroGhost[slot];
	if(npc)
	{
		if(woAggroForced[slot]) npc.SignalGameplayEvent('UnforceTarget');
		if(g)
		{
			npc.ForgetActor(g);
			npc.ResetAttitude(g);
			g.ResetAttitude(npc);   // the ghost's own AI can set the pair from its side too
		}
		WO_Dbg("Aggro: unlinked '" + npc.GetDisplayName() + "' (" + why + ")");
	}

	woAggroNpc.EraseFast(slot);
	woAggroGhost.EraseFast(slot);
	woAggroForced.EraseFast(slot);
	woAggroLastTgt.EraseFast(slot);
	woAggroLastAtk.EraseFast(slot);
}

@addMethod(r_MultiplayerClient)
public function WO_AggroReleaseAll()
{
	var i : int;

	for(i = woAggroNpc.Size() - 1; i >= 0; i -= 1)
	{
		WO_AggroUnlink(i, "aggro off");
	}
	for(i = 0; i < woAggroVisGhost.Size(); i += 1)
	{
		if(woAggroVisGhost[i]) woAggroVisGhost[i].SetGameplayVisibility(false);
	}
	woAggroVisGhost.Clear();
}

@addMethod(r_MultiplayerClient)
public function WO_AggroLink(npc : CNewNPC, g : CActor)
{
	var forced : bool;

	npc.SetAttitude(g, AIA_Hostile);
	npc.NoticeActor(g);

	forced = (woAggroMode == 3) || (woAggroMode == 2 && (woAggroLinked % 2) == 0);
	if(forced)
	{
		npc.SignalGameplayEventParamObject('ForceTarget', g);
	}
	woAggroLinked += 1;

	woAggroNpc.PushBack(npc);
	woAggroGhost.PushBack(g);
	woAggroForced.PushBack(forced);
	woAggroLastTgt.PushBack("");
	woAggroLastAtk.PushBack(false);

	WO_Dbg("Aggro: linked '" + npc.GetDisplayName() + "' -> " + WO_AggroLabel(g)
		+ " forced=" + WO_B(forced)
		+ " att=" + WO_AttStr(npc.GetAttitude(g))
		+ " dangerous=" + WO_B(npc.IsDangerous(g))
		+ " dPlayer=" + FloatToStringPrec(VecDistance(npc.GetWorldPosition(), thePlayer.GetWorldPosition()), 1)
		+ " dGhost=" + FloatToStringPrec(VecDistance(npc.GetWorldPosition(), g.GetWorldPosition()), 1));
}

// Called every 50 ms from the UPDATE4 gather (after WO_TickMonsters).
@addMethod(r_MultiplayerClient)
public function WO_TickSharedAggro()
{
	var ghosts : array<CActor>;
	var ents : array<CGameplayEntity>;
	var npc : CNewNPC;
	var g : CActor;
	var tgt : CActor;
	var label : string;
	var atk : bool;
	var now : float;
	var best : float;
	var d : float;
	var i : int;
	var j : int;

	if(woAggroMode <= 0 || !thePlayer)
	{
		return;
	}

	// Per-tick: trace target changes and attacks on ghosts.
	for(i = woAggroNpc.Size() - 1; i >= 0; i -= 1)
	{
		npc = woAggroNpc[i];
		if(!npc || !npc.IsAlive() || !woAggroGhost[i] || WO_IsPuppet(npc))
		{
			WO_AggroUnlink(i, "dead, ghost gone or puppeted");
			continue;
		}

		tgt = npc.GetTarget();
		label = WO_AggroLabel(tgt);
		if(label != woAggroLastTgt[i])
		{
			WO_Dbg("Aggro: '" + npc.GetDisplayName() + "' target " + woAggroLastTgt[i] + " -> " + label
				+ " forced=" + WO_B(woAggroForced[i])
				+ " inCombat=" + WO_B(npc.IsInCombat())
				+ " ghostInCombat=" + WO_B(woAggroGhost[i].IsInCombat()));
			woAggroLastTgt[i] = label;
		}

		atk = false;
		if(tgt)
		{
			if(tgt.HasTag('MPEntity') && npc.IsAttacking()) atk = true;
		}
		if(atk != woAggroLastAtk[i])
		{
			if(atk) WO_Dbg("Aggro: '" + npc.GetDisplayName() + "' ATTACKING " + label);
			else WO_Dbg("Aggro: '" + npc.GetDisplayName() + "' attack on ghost ended");
			woAggroLastAtk[i] = atk;
		}
	}

	WO_AggroTickCredits();

	// Once a second: link new hostiles to their nearest party ghost.
	now = theGame.GetEngineTimeAsSeconds();
	if(now < woAggroNextScan)
	{
		return;
	}
	woAggroNextScan = now + 1.0;

	WO_AggroCollectGhosts(ghosts, 40, true);
	if(ghosts.Size() == 0)
	{
		return;
	}

	FindGameplayEntitiesInSphere(ents, thePlayer.GetWorldPosition(), 30, 40, , FLAG_OnlyAliveActors);
	for(i = 0; i < ents.Size(); i += 1)
	{
		npc = (CNewNPC)ents[i];
		if(!WO_IsNudgeableMonster(npc) || WO_IsPuppet(npc) || WO_AggroSlot(npc) >= 0)
		{
			continue;
		}

		g = ghosts[0];
		best = VecDistance(npc.GetWorldPosition(), g.GetWorldPosition());
		for(j = 1; j < ghosts.Size(); j += 1)
		{
			d = VecDistance(npc.GetWorldPosition(), ghosts[j].GetWorldPosition());
			if(d < best)
			{
				best = d;
				g = ghosts[j];
			}
		}
		WO_AggroLink(npc, g);
	}
}

@addMethod(r_MultiplayerClient)
public function WO_SetAggroMode(mode : int)
{
	if(mode < 0) mode = 0;
	if(mode > 3) mode = 3;

	// Links were made under the old mode's forcing rule; start clean.
	WO_AggroReleaseAll();
	woAggroMode = mode;
	woAggroLinked = 0;
	woAggroNextScan = 0;

	WO_Dbg("Aggro: mode " + mode + " (0 off, 1 vanilla, 2 split, 3 all)");
	theGame.GetGuiManager().ShowNotification("shared aggro mode " + mode);
}

// One-shot dump of every hostile near the player and how it sees each ghost.
@addMethod(r_MultiplayerClient)
public function WO_AggroProbe()
{
	var members : array<r_RemotePlayer>;
	var ghosts : array<CActor>;
	var ents : array<CGameplayEntity>;
	var npc : CNewNPC;
	var line : string;
	var i : int;
	var j : int;
	var n : int;

	if(!thePlayer) return;

	members = getPartyMembers();
	for(j = 0; j < members.Size(); j += 1)
	{
		if(!members[j]) continue;
		WO_Dbg("Aggro:   member '" + members[j].username + "' sid=" + members[j].serverPlayerId
			+ " ownGhost=" + WO_HasActor(members[j].ghost)
			+ " visibleEntry=" + WO_HasRP(getPlayerByServerId(members[j].serverPlayerId))
			+ " ghost=" + WO_HasActor(WO_AggroGhostOf(members[j])));
	}

	WO_AggroCollectGhosts(ghosts, 40, false);   // probe reports only
	WO_Dbg("Aggro: probe mode=" + woAggroMode + " ghosts=" + ghosts.Size() + " linked=" + woAggroNpc.Size());
	for(j = 0; j < ghosts.Size(); j += 1)
	{
		WO_Dbg("Aggro:   " + WO_AggroLabel(ghosts[j])
			+ " visible=" + WO_B(ghosts[j].GetGameplayVisibility())
			+ " inCombat=" + WO_B(ghosts[j].IsInCombat())
			+ " dPlayer=" + FloatToStringPrec(VecDistance(ghosts[j].GetWorldPosition(), thePlayer.GetWorldPosition()), 1));
	}

	FindGameplayEntitiesInSphere(ents, thePlayer.GetWorldPosition(), 30, 40, , FLAG_OnlyAliveActors);
	n = 0;
	for(i = 0; i < ents.Size(); i += 1)
	{
		npc = (CNewNPC)ents[i];
		if(!WO_IsNudgeableMonster(npc)) continue;
		n += 1;

		line = "Aggro:   '" + npc.GetDisplayName() + "' target=" + WO_AggroLabel(npc.GetTarget())
			+ " linked=" + WO_B(WO_AggroSlot(npc) >= 0)
			+ " puppet=" + WO_B(WO_IsPuppet(npc))
			+ " inCombat=" + WO_B(npc.IsInCombat())
			+ " dPlayer=" + FloatToStringPrec(VecDistance(npc.GetWorldPosition(), thePlayer.GetWorldPosition()), 1);
		for(j = 0; j < ghosts.Size(); j += 1)
		{
			line += " | " + WO_AggroLabel(ghosts[j])
				+ " att=" + WO_AttStr(npc.GetAttitude(ghosts[j]))
				+ " dangerous=" + WO_B(npc.IsDangerous(ghosts[j]))
				+ " d=" + FloatToStringPrec(VecDistance(npc.GetWorldPosition(), ghosts[j].GetWorldPosition()), 1);
		}
		WO_Dbg(line);
	}
	if(n == 0) WO_Dbg("Aggro:   no hostile within 30 m");
}

exec function aggro(mode : int)
{
	var client : r_MultiplayerClient;
	client = theGame.r_getMultiplayerClient();
	if(client)
	{
		client.WO_SetAggroMode(mode);
	}
}

exec function aggroprobe()
{
	var client : r_MultiplayerClient;
	client = theGame.r_getMultiplayerClient();
	if(client)
	{
		client.WO_AggroProbe();
	}
}

// ---------------------------------------------------------------------------
// Mode 1 = vanilla-parity aggro. No forcing: vanilla target selection decides,
// with two changes so a party ghost competes on equal terms with thePlayer:
//   1. Score parity: vanilla gives thePlayer +600 (playerPriority) and gives any
//      NPC target whose attitude to the player differs from the owner's +10. A
//      party ghost gets the same +600 and loses that +10, so it scores exactly
//      like the player would at the same distance.
//   2. Hit credit: damage sync applies a friend's hit with thePlayer as the
//      attacker (keeps the damage math unchanged), so vanilla's BeingHit would
//      credit *us*. WO_AggroCreditHit rewrites lastAttacker to the sender's
//      ghost, which makes vanilla re-evaluate targets with +100 for the ghost.
// ---------------------------------------------------------------------------

@addField(r_MultiplayerClient)
var woAggroCreditNpc : array<CNewNPC>;
@addField(r_MultiplayerClient)
var woAggroCreditGhost : array<CActor>;
@addField(r_MultiplayerClient)
var woAggroCreditUntil : array<float>;

@addMethod(r_MultiplayerClient)
public function WO_AggroVanilla() : bool
{
	return woAggroMode == 1;
}

@addMethod(r_MultiplayerClient)
public function WO_AggroCreditHit(npc : CNewNPC, fromGp : r_RemotePlayer)
{
	var g : CActor;
	var was : string;

	if(woAggroMode != 1 || !npc || !fromGp || !npc.IsAlive())
	{
		return;
	}

	g = WO_AggroGhostOf(fromGp);
	if(!g)
	{
		WO_Dbg("Aggro: hit credit from '" + fromGp.username + "' skipped (no ghost)");
		return;
	}

	// The ghost must be a legal target before it can be credited.
	if(!woAggroVisGhost.Contains(g))
	{
		g.SetGameplayVisibility(true);
		woAggroVisGhost.PushBack(g);
	}
	if(WO_AggroSlot(npc) < 0)
	{
		WO_AggroLink(npc, g);
	}

	was = WO_AggroLabel(npc.lastAttacker);
	npc.lastAttacker = g;

	woAggroCreditNpc.PushBack(npc);
	woAggroCreditGhost.PushBack(g);
	woAggroCreditUntil.PushBack(theGame.GetEngineTimeAsSeconds() + 0.3);

	WO_Dbg("Aggro: hit credit '" + npc.GetDisplayName() + "' <- " + WO_AggroLabel(g)
		+ " (lastAttacker was " + was + ") target=" + WO_AggroLabel(npc.GetTarget()));

	WO_AggroReevalOnHit(npc, g);
}

// Called from WO_TickSharedAggro. If vanilla's BeingHit handler ran after our
// rewrite and put thePlayer back, restore the ghost for a short window.
@addMethod(r_MultiplayerClient)
public function WO_AggroTickCredits()
{
	var now : float;
	var npc : CNewNPC;
	var i : int;

	now = theGame.GetEngineTimeAsSeconds();
	for(i = woAggroCreditNpc.Size() - 1; i >= 0; i -= 1)
	{
		npc = woAggroCreditNpc[i];
		if(npc && woAggroCreditGhost[i] && npc.lastAttacker == thePlayer && now < woAggroCreditUntil[i])
		{
			npc.lastAttacker = woAggroCreditGhost[i];
			WO_Dbg("Aggro: hit credit reasserted on '" + npc.GetDisplayName() + "' (vanilla had written player)");
		}
		if(!npc || now >= woAggroCreditUntil[i])
		{
			woAggroCreditNpc.EraseFast(i);
			woAggroCreditGhost.EraseFast(i);
			woAggroCreditUntil.EraseFast(i);
		}
	}
}

// Re-evaluate on hit, with vanilla's scoring done in script.
// Verified 2026-10-24: wolves pick targets natively. The script task
// CBehTreeCombatTargetSelectionTask never ran on them (our BeingHit never set
// lastAttacker; a credited lastAttacker sat unread for 30 s; UnforceTarget did not
// change the target). What does work on them is 'ForceTarget'/'UnforceTarget'.
// So on every hit (ours or a friend's synced one) we score thePlayer and each party
// ghost with vanilla's EvaluatePotentialTarget formula and apply the winner:
//   1000 * (1 - dist2D / 10)   distance
//   + 600                      a player (party ghosts count as players)
//   + 100                      the one who just hit this monster
//   + 50                       its current target
// Ghost wins -> ForceTarget(ghost). Player wins while forced -> UnforceTarget
// (native selection takes over again). Throttled to once per second per monster.
@addField(r_MultiplayerClient)
var woAggroReNpc : array<CNewNPC>;
@addField(r_MultiplayerClient)
var woAggroReTime : array<float>;

@addMethod(r_MultiplayerClient)
public function WO_AggroScore(npc : CNewNPC, cand : CActor, hitter : CActor, current : CActor, currentBonus : float) : float
{
	var s : float;

	s = 1000.0 * (1.0 - VecDistance2D(npc.GetWorldPosition(), cand.GetWorldPosition()) / 10.0);
	s += 600.0;
	if(cand == hitter) s += 100.0;
	if(cand == current) s += currentBonus;
	return s;
}

@addMethod(r_MultiplayerClient)
public function WO_AggroReevalOnHit(npc : CNewNPC, hitter : CActor)
{
	var now : float;
	var i : int;

	if(woAggroMode != 1 || !npc || !npc.IsAlive() || WO_AggroSlot(npc) < 0)
	{
		return;
	}

	now = theGame.GetEngineTimeAsSeconds();
	i = woAggroReNpc.FindFirst(npc);
	if(i >= 0)
	{
		if(now - woAggroReTime[i] < 1.0) return;   // combo hits: once per second
		woAggroReTime[i] = now;
	}
	else
	{
		if(woAggroReNpc.Size() >= 32)
		{
			woAggroReNpc.Erase(0);
			woAggroReTime.Erase(0);
		}
		woAggroReNpc.PushBack(npc);
		woAggroReTime.PushBack(now);
	}

	WO_AggroReeval(npc, hitter, 50.0);
}

// Score everyone and turn the monster to the winner. `hitter` may be NULL (the owner's
// once-a-second check, monsterSync.ws); currentBonus is how firmly it sticks to its target.
@addMethod(r_MultiplayerClient)
public function WO_AggroReeval(npc : CNewNPC, hitter : CActor, currentBonus : float)
{
	var ghosts : array<CActor>;
	var current : CActor;
	var best : CActor;
	var bestScore : float;
	var score : float;
	var line : string;
	var slot : int;
	var i : int;

	slot = WO_AggroSlot(npc);
	if(woAggroMode != 1 || slot < 0) return;

	current = npc.GetTarget();
	WO_AggroCollectGhosts(ghosts, 40, false);

	best = NULL;
	bestScore = 0;
	line = "";
	if(thePlayer.IsAlive() && !WO_IsDowned() && npc.IsDangerous(thePlayer))
	{
		bestScore = WO_AggroScore(npc, thePlayer, hitter, current, currentBonus);
		best = thePlayer;
		line += " player=" + FloatToStringPrec(bestScore, 0);
	}
	for(i = 0; i < ghosts.Size(); i += 1)
	{
		if(!ghosts[i].IsAlive() || !npc.IsDangerous(ghosts[i])) continue;
		score = WO_AggroScore(npc, ghosts[i], hitter, current, currentBonus);
		line += " " + WO_AggroLabel(ghosts[i]) + "=" + FloatToStringPrec(score, 0);
		if(!best || score > bestScore)
		{
			bestScore = score;
			best = ghosts[i];
		}
	}

	if(hitter || best != current) WO_Dbg("Aggro: re-eval '" + npc.GetDisplayName() + "' hit by " + WO_AggroLabel(hitter)
		+ " current=" + WO_AggroLabel(current) + " scores:" + line + " -> " + WO_AggroLabel(best));

	if(!best) return;

	if(best.HasTag('MPEntity'))
	{
		if(current != best)
		{
			npc.SignalGameplayEventParamObject('ForceTarget', best);
			woAggroForced[slot] = true;
		}
	}
	else if(woAggroForced[slot])
	{
		npc.SignalGameplayEvent('UnforceTarget');
		woAggroForced[slot] = false;
	}
	else if(current && current.HasTag('MPEntity'))
	{
		npc.SignalGameplayEventParamObject('ForceTarget', best);
	}
}

@wrapMethod(CBehTreeCombatTargetSelectionTask)
function EvaluatePotentialTarget( target : CActor) : float
{
	var score : float;
	var client : r_MultiplayerClient;
	var owner : CNewNPC;
	var npcTarget : CNewNPC;
	var trace : bool;

	score = wrappedMethod(target);

	client = theGame.r_getMultiplayerClient();
	if(!client || !target)
	{
		return score;
	}
	if(!client.WO_AggroVanilla())
	{
		return score;
	}

	owner = GetNPC();

	if(score > 0 && target.HasTag('MPEntity'))
	{
		npcTarget = (CNewNPC)target;
		if(npcTarget && owner.GetAttitude(thePlayer) != npcTarget.GetAttitude(thePlayer))
		{
			score -= 10.0;   // vanilla's "different side" bonus, which the player never gets
		}
		if(RandRange(100) < playerPriority)
		{
			score += 600.0;  // the player bonus, for a party member's ghost
		}
	}

	// Trace every candidate of a re-evaluation triggered by a credited ghost hit
	// (lastAttacker is a ghost only between WO_AggroCreditHit and FindTarget).
	trace = false;
	if(owner.lastAttacker)
	{
		if(owner.lastAttacker.HasTag('MPEntity')) trace = true;
	}
	if(trace)
	{
		WO_Dbg("Aggro: eval '" + owner.GetDisplayName() + "' cand=" + client.WO_AggroLabel(target)
			+ " score=" + FloatToStringPrec(score, 0)
			+ " d=" + FloatToStringPrec(VecDistance2D(owner.GetWorldPosition(), target.GetWorldPosition()), 1)
			+ " current=" + client.WO_AggroLabel(GetCombatTarget()));
	}
	return score;
}
