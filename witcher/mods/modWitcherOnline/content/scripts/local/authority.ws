// Witcher Online — who runs which monster (lobby with others only).
//
// Every monster in a fight has exactly one owner: the player it is fighting. Nobody owns
// a whole fight, so one player can have two wolves and the partner three, side by side or
// at opposite ends of the map.
//
//   - the owner's game runs the monster's real AI and reports it every UPDATE4
//     (monsterSync.ws). The owner is its target, so bites, dodges, parries and Quen are
//     plain vanilla for the player who is actually being attacked;
//   - on every other game that monster is a puppet: it follows the reported position and
//     plays the reported attacks (monsterPuppet.ws), but its swings do no damage;
//   - whoever gets into combat with a monster first (or hits it first) claims it;
//   - when a monster turns to a partner (sharedAggro.ws: nearer, or just hit it), the
//     owner offers it to that partner, whose game takes it over. The same happens when the
//     owner goes down, walks away, pauses or disconnects;
//   - a swing that also catches a partner standing close is relayed to them (hitRelay.ws);
//   - the owner's health value counts. Others send their hits to the owner (killSync.ws).

@addField(r_MultiplayerClient)
var woCoopActive : bool;              // cached WO_InLobbyWithOthers(), refreshed once a second
@addField(r_MultiplayerClient)
var woCoopCheckedAt : float;
@addField(r_MultiplayerClient)
var woCoopApplied : bool;             // what the tick last applied

@addMethod(r_MultiplayerClient)
public function WO_CoopActive() : bool
{
	var now : float;

	now = theGame.GetEngineTimeAsSeconds();
	if(now - woCoopCheckedAt >= 1.0 || now < woCoopCheckedAt)
	{
		woCoopCheckedAt = now;
		woCoopActive = WO_InLobbyWithOthers();
	}
	return woCoopActive;
}

// Every gather tick (client.ws): switch the machinery on and off with the lobby.
@addMethod(r_MultiplayerClient)
public function WO_TickCoopAuthority()
{
	if(WO_CoopActive() == woCoopApplied) return;
	woCoopApplied = !woCoopApplied;

	WO_Dbg("Authority: per-monster ownership " + WO_B(woCoopApplied));

	WO_MonsterForgetAll();
	WO_AggroReleaseAll();
	woPuppetMode = 0;
	woPuppetEnabled = woCoopApplied;
	woAggroMode = 0;
	if(woCoopApplied) woAggroMode = 1;
}

// Two games can claim the same monster in the same moment. Both see both claims and must
// pick the same winner: the later generation, then the party leader, then the name.
@addMethod(r_MultiplayerClient)
public function WO_ClaimBeats(gen : int, claimant : string, otherGen : int, other : string) : bool
{
	var leader : string;

	if(gen != otherGen) return gen > otherGen;

	leader = getUsername();
	if(getInParty() && getJoinedParty() != "" && getJoinedParty() != "none")
	{
		leader = getJoinedParty();
	}
	if(claimant == leader) return true;
	if(other == leader) return false;
	return StrCmp(claimant, other) < 0;
}
