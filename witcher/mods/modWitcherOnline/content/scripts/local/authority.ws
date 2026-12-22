// Witcher Online — party leader is the combat authority (lobby with others only).
//
// The split common to host-run co-op games (Souls, Monster Hunter, Borderlands):
//   - enemy AI is the leader's: the authority (party leader; in a lobby the host, as
//     everyone auto-joins) reports its hostiles every UPDATE4 (monsterSync.ws) and
//     re-targets them between the player and party ghosts (sharedAggro.ws, mode 1);
//     a guest's matched copies are puppets that follow those positions and play those
//     attacks (monsterPuppet.ws);
//   - "did an enemy hit me?" is decided by the player being hit, on their own screen:
//     a puppet's swing is real damage through vanilla, so dodge, block, parry and Quen
//     work as usual and there is no network delay. Hits on ghosts are not relayed;
//   - "did my hit land?" is decided by the attacker, immediately (damage sync);
//   - enemy health and death belong to the leader (phase 2, not built yet).
// Outside a lobby with others the dev toggles (`puppet`, `aggro`, MPGhosts_MonsterSync)
// work as before.

@addField(r_MultiplayerClient)
var woCoopActive : bool;              // cached WO_InLobbyWithOthers(), refreshed once a second
@addField(r_MultiplayerClient)
var woCoopCheckedAt : float;
@addField(r_MultiplayerClient)
var woCoopRole : int;                 // 0 off, 1 authority, 2 guest (what the tick last applied)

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

@addMethod(r_MultiplayerClient)
public function WO_IsAuthority() : bool
{
	return WO_MonsterAuthority() == getUsername();
}

// Every gather tick (client.ws): switch roles when the lobby or the leader changes.
@addMethod(r_MultiplayerClient)
public function WO_TickCoopAuthority()
{
	var role : int;

	role = 0;
	if(WO_CoopActive())
	{
		role = 2;
		if(WO_IsAuthority()) role = 1;
	}
	if(role == woCoopRole) return;

	WO_Dbg("Authority: role " + woCoopRole + " -> " + role + " (0 off, 1 authority, 2 guest; leader '" + WO_MonsterAuthority() + "')");

	if(role == 1)
	{
		woPuppetEnabled = false;
		WO_PuppetReleaseAll();
		woAggroMode = 1;
	}
	else if(role == 2)
	{
		WO_AggroReleaseAll();
		woAggroMode = 0;
		woPuppetMode = 0;
		woPuppetEnabled = true;
	}
	else if(woCoopRole != 0)
	{
		// left the lobby: back to plain single player
		woPuppetEnabled = false;
		WO_PuppetReleaseAll();
		WO_AggroReleaseAll();
		woAggroMode = 0;
	}
	woCoopRole = role;
}
