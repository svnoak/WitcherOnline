// Witcher Online — fast travel to another player from the world map.
//
// The mod already shows every player as a "Player" map pin (remotePlayer.ws createPin,
// sharedutils/mappins). Clicking it used to teleport to the player's reported X/Y at the
// reported height, which put you inside terrain, and it ignored combat. Its onPinUsed
// now calls WO_TravelToPlayerNum: refused while that player is in a fight, otherwise you
// land on the ground two metres behind them. Works from anywhere, no signpost needed.

// Returns "" on success, else the reason travel was refused.
@addMethod(r_MultiplayerClient)
public function WO_TravelToPlayerNum(playerNum : int, fallback : Vector) : string
{
	var area : array<r_RemotePlayer>;
	var p : r_RemotePlayer;
	var pos : Vector;
	var ground : Vector;
	var normal : Vector;
	var rot : EulerAngles;
	var i : int;

	area = getPlayers();
	for(i = 0; i < area.Size(); i += 1)
	{
		if(area[i] && area[i].playerNum == playerNum) p = area[i];
	}

	if(p && p.inCombat) return p.username + " is in a fight. You cannot travel to them right now.";
	if(!thePlayer.IsActionAllowed(EIAB_FastTravel)) return "You cannot travel right now.";

	if(p && p.ghost)
	{
		pos = p.ghost.GetWorldPosition();
		rot = p.ghost.GetWorldRotation();
		pos = pos - VecFromHeading(rot.Yaw) * 2.0;   // arrive behind them, facing the same way
	}
	else
	{
		pos = fallback;
		rot = thePlayer.GetWorldRotation();
	}

	// Land on the ground: a reported height can be far off. Trace from well above so a
	// valley or hilltop between us and them does not matter.
	if(theGame.GetWorld().StaticTrace(pos + Vector(0, 0, 200), pos - Vector(0, 0, 200), ground, normal))
	{
		pos = ground;
	}
	else
	{
		WO_Dbg("Travel: no ground found under (" + FloatToStringPrec(pos.X, 0) + "," + FloatToStringPrec(pos.Y, 0) + "), keeping reported height");
	}

	thePlayer.TeleportWithRotation(pos, rot);
	if(p) WO_Dbg("Travel: travelled to " + p.username + " at (" + FloatToStringPrec(pos.X, 0) + "," + FloatToStringPrec(pos.Y, 0) + "," + FloatToStringPrec(pos.Z, 1) + ")");
	return "";
}
