// Witcher Online — fast travel to another player from the world map.
//
// The mod already shows every player as a "Player" map pin (remotePlayer.ws createPin,
// sharedutils/mappins). Clicking it used to teleport to the player's reported X/Y at the
// reported height, which put you inside terrain, and it ignored combat. Its onPinUsed
// now calls WO_TravelToPlayerNum: refused while that player is in a fight, otherwise you
// land on the ground two metres behind them. Works from anywhere, no signpost needed.

// Returns "" on success, else the reason travel was refused. `forced` (respawn after
// being downed, downed.ws) skips the combat and fast-travel checks.
@addMethod(r_MultiplayerClient)
public function WO_TravelToPlayerNum(playerNum : int, fallback : Vector, optional forced : bool) : string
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

	if(!forced && p && p.inCombat) return p.username + " is in a fight. You cannot travel to them right now.";
	if(!forced && !thePlayer.IsActionAllowed(EIAB_FastTravel)) return "You cannot travel right now.";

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

// Players in other regions. The mod pins only players in our area (remotePlayer.ws
// createPin); everyone else lives only in the global list, which still carries their
// position and region. Give each of them a pin in their region, so the world map shows
// them when you look at that region. Clicking one cannot travel (another world).

@addField(r_MultiplayerClient)
var woRegionPinNext : float;
@addField(r_MultiplayerClient)
var woRegionPinIds : array<int>;

// Pin ids live above the area pins' player numbers.
function WO_RegionPinId(serverPlayerId : int) : int
{
	return 100000 + serverPlayerId;
}

// Once a second (client.ws gather tick).
@addMethod(r_MultiplayerClient)
public function WO_TickRegionPins()
{
	var all : array<r_RemotePlayer>;
	var want : array<int>;
	var pin : MP_SU_MapPin;
	var now : float;
	var currentArea : int;
	var pinId : int;
	var i : int;

	now = theGame.GetEngineTimeAsSeconds();
	if(now < woRegionPinNext) return;
	woRegionPinNext = now + 1.0;

	currentArea = (int)WO_AreaNameToType(theGame.GetCommonMapManager().GetCurrentArea());
	all = getGlobalPlayers();
	for(i = 0; i < all.Size(); i += 1)
	{
		if(!all[i] || all[i].username == getUsername()) continue;
		if(currentArea == all[i].area) continue;          // same area: it has its own pin
		if(now - all[i].lastUpdate > 10.0) continue;      // gone

		pinId = WO_RegionPinId(all[i].serverPlayerId);
		want.PushBack(pinId);

		pin = MP_SUMP_getCustomPinByPlayerId(pinId);
		if(!pin)
		{
			pin = new MP_SU_MapPin in this;
			pin.tag = "MPRegion_" + all[i].id;
			pin.pin_tag = all[i].idName;
			pin.playerId = pinId;
			pin.type = "Player";
			pin.radius = 0;
			pin.appears_on_minimap = false;
			pin.highlighted = false;
			pin.pointed_by_arrow = false;
			pin.is_fast_travel = true;
			pin.position = all[i].pos;
			pin.region = all[i].area;
			pin.label = all[i].username;
			pin.description = all[i].username + GetLocStringById(2111114265);
			MP_SUMP_addCustomPin(pin);
			if(!woRegionPinIds.Contains(pinId)) woRegionPinIds.PushBack(pinId);   // the pin list can be reset under us (load, travel)
			WO_Dbg("RegionPins: pin for " + all[i].username + " in " + AreaTypeToName(all[i].area));
		}
		pin.position = all[i].pos;
		pin.region = all[i].area;
		pin.label = all[i].username;
	}

	for(i = woRegionPinIds.Size() - 1; i >= 0; i -= 1)
	{
		if(want.Contains(woRegionPinIds[i])) continue;
		MP_SU_removeCustomPinByPlayerId(woRegionPinIds[i]);
		WO_Dbg("RegionPins: removed pin " + woRegionPinIds[i]);
		woRegionPinIds.Erase(i);
	}
}
