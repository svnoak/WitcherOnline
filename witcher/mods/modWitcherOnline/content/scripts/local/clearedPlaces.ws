// Witcher Online — no shadow fights: both worlds agree on which monsters exist.
//
// Each player has their own save, so one may meet monsters the other's world does not have.
//
//   1. A partner cleared the place: the monsters die here too. Killed, not removed, so that
//      our own quests, nests and map markers see a cleared camp the way vanilla does.
//      No XP: neither of us fought here. What counts as cleared:
//        - a camp, nest or guarded treasure whose map marker is disabled in the partner's
//          save. That includes everything they cleared before this session;
//        - any other monster they killed this session while we were not there.
//      The partner's game knows where we are and tells us before we arrive.
//   2. Nobody cleared it, only one world spawned it: the game that lacks the monster asks
//      its owner for the template and creates a copy, which then behaves like any other
//      shared monster (monsterSync.ws).
//
// Events (eventChannel.ws), first field = who it is for:
//   cleared  to|marker|x|y|z             a cleared map marker near you
//   killed   to|hint|x|y|z               a monster I killed near where you are now
//   need     to|gid|marker               I have no copy of your monster; marker = the cleared
//                                        place it stands in here, or "none"
//   copy     to|gid|template|appearance  how to create it (space sent as ~)
//
// Trace: "World:" in WitcherOnline.log.

function WO_ClearRadius() : float { return 45.0; }   // how far a camp reaches from its marker
function WO_ClearAhead() : float  { return 150.0; }  // told when you are this close
function WO_CopyRange() : float   { return 60.0; }   // copies are created up to this distance

class WO_Site
{
	var pos : Vector;
	var area : int;
	var hintName : string;     // a single kill: the monster's name; "" for a marker
	var pin : name;            // a marker: our own marker of that name
	var until : float;         // when it stops counting: a received kill after 10 minutes, a
	                           // marker 5 minutes after the first monster died
	var told : string;         // a kill of ours: "|name|name|" of partners who know
	var announced : bool;
}

class WO_Missing
{
	var gid : string;
	var ownerName : string;
	var gen : int;
	var pos : Vector;
	var since : float;
	var seen : float;
	var asked : float;
}

@addField(r_MultiplayerClient)
var woOurKills : array<WO_Site>;      // what we killed this session
@addField(r_MultiplayerClient)
var woSites : array<WO_Site>;         // what partners told us is cleared
@addField(r_MultiplayerClient)
var woMissing : array<WO_Missing>;    // partners' monsters we have no copy of
@addField(r_MultiplayerClient)
var woPinTold : array<string>;        // "name:epoch:marker" we already sent
@addField(r_MultiplayerClient)
var woPinCache : array<SEntityMapPinInfo>;   // our cleared fight markers in woPinArea
@addField(r_MultiplayerClient)
var woPinArea : int;
@addField(r_MultiplayerClient)
var woPinCachedAt : float;
@addField(r_MultiplayerClient)
var woClearNext : float;

function WO_SplitPipe(payload : string) : array<string>
{
	var parts : array<string>;
	var left : string;
	var rest : string;

	rest = payload;
	while(StrSplitFirst(rest, "|", left, rest))
	{
		parts.PushBack(left);
	}
	parts.PushBack(rest);
	return parts;
}

// Markers that stand for a fight. (Not places of power, treasure hunts and the like.)
function WO_IsFightPin(type : name) : bool
{
	switch(type)
	{
		case 'MonsterNest':
		case 'InfestedVineyard':
		case 'SpoilsOfWar':
		case 'BanditCamp':
		case 'BanditCampfire':
		case 'BossAndTreasure':
		case 'Contraband':
		case 'ContrabandShip':
		case 'RescuingTown':
		case 'DungeonCrawl':
		case 'Hideout':
		case 'KnightErrant':
		case 'WineContract':
			return true;
	}
	return false;
}

function WO_OurArea() : int
{
	return (int)WO_AreaNameToType(theGame.GetCommonMapManager().GetCurrentArea());
}

// Our cleared fight markers of an area, also one we are not in.
@addMethod(r_MultiplayerClient)
public function WO_CachePins(area : int, now : float)
{
	var pins : array<SEntityMapPinInfo>;
	var mgr : CCommonMapManager;
	var i : int;

	if(area == woPinArea && now - woPinCachedAt < 15.0 && now >= woPinCachedAt) return;
	woPinArea = area;
	woPinCachedAt = now;
	woPinCache.Clear();

	mgr = theGame.GetCommonMapManager();
	pins = mgr.GetEntityMapPins(mgr.GetWorldPathFromAreaType(WO_AreaTypeToAreaName((EAreaName)area)));
	for(i = 0; i < pins.Size(); i += 1)
	{
		if(WO_IsFightPin(pins[i].entityType) && mgr.IsEntityMapPinDisabled(pins[i].entityName))
		{
			woPinCache.PushBack(pins[i]);
		}
	}
}

// Our own marker of that name in our current area, or ''. (Script cannot turn a string
// into a name, so it is looked up.)
function WO_FindPin(pinName : string) : name
{
	var pins : array<SEntityMapPinInfo>;
	var mgr : CCommonMapManager;
	var i : int;

	mgr = theGame.GetCommonMapManager();
	pins = mgr.GetEntityMapPins(mgr.GetWorldPathFromAreaType(mgr.GetCurrentArea()));
	for(i = 0; i < pins.Size(); i += 1)
	{
		if(NameToString(pins[i].entityName) == pinName) return pins[i].entityName;
	}
	return '';
}

@addMethod(r_MultiplayerClient)
public function WO_PartnerNear(pos : Vector, range : float) : bool
{
	var members : array<r_RemotePlayer>;
	var i : int;

	members = getPartyMembers();
	for(i = 0; i < members.Size(); i += 1)
	{
		if(members[i] && (int)members[i].area == WO_OurArea() && VecDistance2D(members[i].pos, pos) < range) return true;
	}
	return false;
}

// Kill a monster because its place is cleared: no XP for us, no report to the others.
@addMethod(r_MultiplayerClient)
public function WO_KillCleared(npc : CNewNPC, why : string)
{
	WO_Dbg("World: '" + npc.GetDisplayName() + "' dies here too (" + why + ")");
	WO_PuppetRelease(npc);
	woApplyingSyncedDamage = true;
	npc.Kill('WO_Cleared');
	woApplyingSyncedDamage = false;
}

// --- telling partners what we cleared ---

// Every monster we killed ourselves (killSync.ws, OnDeath).
@addMethod(r_MultiplayerClient)
public function WO_RememberKill(npc : CNewNPC)
{
	var members : array<r_RemotePlayer>;
	var site : WO_Site;
	var i : int;

	site = new WO_Site in this;
	site.pos = npc.GetWorldPosition();
	site.area = WO_OurArea();
	site.hintName = WO_KillHintFor(npc);
	site.told = "|";

	// Partners who are here got the kill itself.
	members = getPartyMembers();
	for(i = 0; i < members.Size(); i += 1)
	{
		if(members[i] && (int)members[i].area == site.area && VecDistance2D(members[i].pos, site.pos) < WO_ClearAhead())
		{
			site.told += members[i].username + "|";
		}
	}

	if(woOurKills.Size() >= 200) woOurKills.Erase(0);
	woOurKills.PushBack(site);
}

// One event per partner and tick at most, so the channel stays free for hits.
@addMethod(r_MultiplayerClient)
public function WO_TellCleared(p : r_RemotePlayer, now : float)
{
	var key : string;
	var i : int;

	WO_CachePins((int)p.area, now);
	for(i = 0; i < woPinCache.Size(); i += 1)
	{
		if(VecDistance2D(woPinCache[i].entityPosition, p.pos) > WO_ClearAhead()) continue;
		key = p.username + ":" + p.woEvEpochSeen + ":" + NameToString(woPinCache[i].entityName);
		if(woPinTold.Contains(key)) continue;
		woPinTold.PushBack(key);
		WO_EventQueue("cleared", p.username + "|" + NameToString(woPinCache[i].entityName) + "|" + WO_PosText(woPinCache[i].entityPosition));
		return;
	}

	for(i = 0; i < woOurKills.Size(); i += 1)
	{
		if(woOurKills[i].area != (int)p.area || VecDistance2D(woOurKills[i].pos, p.pos) > WO_ClearAhead()) continue;
		if(StrContains(woOurKills[i].told, "|" + p.username + "|")) continue;
		woOurKills[i].told += p.username + "|";
		WO_EventQueue("killed", p.username + "|" + woOurKills[i].hintName + "|" + WO_PosText(woOurKills[i].pos));
		return;
	}
}

function WO_PosText(pos : Vector) : string
{
	return FloatToStringPrec(pos.X, 1) + "|" + FloatToStringPrec(pos.Y, 1) + "|" + FloatToStringPrec(pos.Z, 1);
}

// --- tick (called every 50 ms, works once a second) ---

@addMethod(r_MultiplayerClient)
public function WO_TickClearedPlaces()
{
	var members : array<r_RemotePlayer>;
	var now : float;
	var i : int;

	if(!thePlayer || !WO_CoopActive()) return;
	now = theGame.GetEngineTimeAsSeconds();
	if(now < woClearNext && woClearNext - now < 5.0) return;
	woClearNext = now + 1.0;

	members = getPartyMembers();
	for(i = 0; i < members.Size(); i += 1)
	{
		if(members[i] && members[i].woEvSeen && now - members[i].lastUpdate < 3.0) WO_TellCleared(members[i], now);
	}

	for(i = woSites.Size() - 1; i >= 0; i -= 1)
	{
		if(WO_SweepSite(woSites[i], now)) woSites.Erase(i);
	}
	for(i = woMissing.Size() - 1; i >= 0; i -= 1)
	{
		if(now - woMissing[i].seen > 3.0 || now < woMissing[i].seen) woMissing.Erase(i);
	}
}

// --- making a place cleared here ---

@addMethod(r_MultiplayerClient)
public function WO_OnClearedEvent(gp : r_RemotePlayer, evType : string, payload : string)
{
	var parts : array<string>;
	var site : WO_Site;

	parts = WO_SplitPipe(payload);
	if(parts.Size() < 5 || parts[0] != getUsername()) return;

	site = new WO_Site in this;
	site.area = WO_OurArea();
	site.pos.X = StringToFloat(parts[2], 0);
	site.pos.Y = StringToFloat(parts[3], 0);
	site.pos.Z = StringToFloat(parts[4], 0);
	site.pin = '';

	if(evType == "killed")
	{
		site.hintName = parts[1];
		site.until = theGame.GetEngineTimeAsSeconds() + 600.0;
	}
	else
	{
		site.pin = WO_FindPin(parts[1]);
		if(IsNameValid(site.pin) && theGame.GetCommonMapManager().IsEntityMapPinDisabled(site.pin)) return;   // cleared here as well
	}
	woSites.PushBack(site);
	WO_Dbg("World: " + gp.username + " " + evType + " '" + parts[1] + "' at " + parts[2] + "," + parts[3]);
}

// Returns true when the site is done with.
@addMethod(r_MultiplayerClient)
public function WO_SweepSite(site : WO_Site, now : float) : bool
{
	var ents : array<CGameplayEntity>;
	var npc : CNewNPC;
	var nest : CMonsterNestEntity;
	var m : WO_Monster;
	var range : float;
	var i : int;

	if(site.area != WO_OurArea()) return false;   // for when we come back
	if(IsNameValid(site.pin) && theGame.GetCommonMapManager().IsEntityMapPinDisabled(site.pin))
	{
		WO_Dbg("World: '" + NameToString(site.pin) + "' is now cleared here too");
		return true;
	}
	if(site.until > 0 && now > site.until)
	{
		// Everyone there is dead, but the game did not mark it by itself. Do that, so that
		// monsters who come by later are left alone.
		if(IsNameValid(site.pin)) theGame.GetCommonMapManager().SetEntityMapPinDisabled(site.pin, true);
		return true;
	}
	if(VecDistance2D(site.pos, thePlayer.GetWorldPosition()) > WO_ClearAhead() + 50.0) return false;

	range = WO_ClearRadius();
	if(site.hintName != "") range = 25.0;

	FindGameplayEntitiesInSphere(ents, site.pos, range, 100, , FLAG_OnlyAliveActors);
	for(i = 0; i < ents.Size(); i += 1)
	{
		npc = (CNewNPC)ents[i];
		if(!WO_IsNudgeableMonster(npc)) continue;
		if(site.hintName != "" && WO_KillHintFor(npc) != site.hintName) continue;

		// A monster someone is fighting right now exists for them: leave it to "need".
		m = WO_MonsterByNpc(npc);
		if(m)
		{
			if(m.ownerName != getUsername() || WO_PartnerNear(site.pos, WO_CopyRange())) continue;
		}

		if(!site.announced && site.hintName == "")
		{
			site.announced = true;
			site.until = now + 300.0;
			theGame.GetGuiManager().ShowNotification("Your partner has already cleared this place.");
		}
		WO_KillCleared(npc, "place cleared");
		if(site.hintName != "") return true;   // one kill, one monster
	}

	if(site.hintName == "")
	{
		// A nest keeps spawning until it is destroyed.
		ents.Clear();
		FindGameplayEntitiesInSphere(ents, site.pos, 6.0, 100);
		for(i = 0; i < ents.Size(); i += 1)
		{
			nest = (CMonsterNestEntity)ents[i];
			if(nest) nest.WO_DestroyCleared();
		}
	}
	return false;
}

// What vanilla's OnFireHit does, whatever the nest normally needs.
@addMethod(CMonsterNestEntity)
public function WO_DestroyCleared()
{
	if(wasExploded) return;
	WO_Dbg("World: nest '" + NameToString(entityName) + "' destroyed here too");
	GetEncounter();
	wasExploded = true;
	if(interactionComponent) interactionComponent.SetEnabled(false);
	airDmg = false;
	addExpOnlyOnce = true;   // these two: no XP, we did not do it
	expWasAdded = true;
	GotoState('Explosion');
}

// --- a partner's monster that we do not have ---

// monsterSync.ws found no copy for a reported monster.
@addMethod(r_MultiplayerClient)
public function WO_NoteMissing(gid : string, gen : int, ownerName : string, pos : Vector, now : float)
{
	var e : WO_Missing;
	var i : int;

	if(woMonDone.Contains(gid) || VecDistance2D(pos, thePlayer.GetWorldPosition()) > WO_CopyRange()) return;

	for(i = 0; i < woMissing.Size(); i += 1)
	{
		if(woMissing[i].gid == gid) e = woMissing[i];
	}
	if(!e)
	{
		e = new WO_Missing in this;
		e.gid = gid;
		e.since = now;
		woMissing.PushBack(e);
	}
	e.ownerName = ownerName;
	e.gen = gen;
	e.pos = pos;
	e.seen = now;

	// Wait a moment: ours may still be spawning, or both of us claimed the same one.
	if(now - e.since < 1.5 || (e.asked > 0 && now - e.asked < 10.0)) return;
	e.asked = now;
	WO_EventQueue("need", ownerName + "|" + gid + "|" + WO_ClearedPinAt(pos, now));
}

// Name of our cleared marker this position belongs to, or "none".
@addMethod(r_MultiplayerClient)
public function WO_ClearedPinAt(pos : Vector, now : float) : string
{
	var i : int;

	WO_CachePins(WO_OurArea(), now);
	for(i = 0; i < woPinCache.Size(); i += 1)
	{
		if(VecDistance2D(woPinCache[i].entityPosition, pos) < WO_ClearRadius()) return NameToString(woPinCache[i].entityName);
	}
	return "none";
}

// We own the monster and a partner lacks it.
@addMethod(r_MultiplayerClient)
public function WO_OnNeedEvent(gp : r_RemotePlayer, payload : string)
{
	var parts : array<string>;
	var m : WO_Monster;
	var pin : name;
	var path : string;

	parts = WO_SplitPipe(payload);
	if(parts.Size() < 3 || parts[0] != getUsername()) return;
	m = WO_MonsterByGid(parts[1]);
	if(!m) return;
	if(!m.npc || !m.npc.IsAlive() || m.ownerName != getUsername()) return;

	if(parts[2] != "none")
	{
		// They cleared this place. If we have not, it is their clearing that counts. If we
		// have too, this monster is something new, and they should see it. (A marker we do
		// not know can only be the test bot's.)
		pin = WO_FindPin(parts[2]);
		if(!IsNameValid(pin) || !theGame.GetCommonMapManager().IsEntityMapPinDisabled(pin))
		{
			WO_KillCleared(m.npc, gp.username + " cleared " + parts[2]);
			return;
		}
	}

	path = m.npc.GetReadableName();
	if(!StrContains(path, ".w2ent"))
	{
		WO_Dbg("World: cannot share '" + m.npc.GetDisplayName() + "', no template in '" + path + "'");
		return;
	}
	WO_EventQueue("copy", gp.username + "|" + m.gid + "|" + StrReplaceAll(path, " ", "~") + "|" + NameToString(m.npc.GetAppearance()));
}

@addMethod(r_MultiplayerClient)
public function WO_OnCopyEvent(gp : r_RemotePlayer, payload : string)
{
	var parts : array<string>;
	var looks : array<name>;
	var template : CEntityTemplate;
	var npc : CNewNPC;
	var m : WO_Monster;
	var e : WO_Missing;
	var rot : EulerAngles;
	var path : string;
	var i : int;

	parts = WO_SplitPipe(payload);
	if(parts.Size() < 4 || parts[0] != getUsername() || WO_MonsterByGid(parts[1])) return;
	for(i = 0; i < woMissing.Size(); i += 1)
	{
		if(woMissing[i].gid == parts[1]) e = woMissing[i];
	}
	if(!e) return;   // over in the meantime
	woMissing.Remove(e);

	path = StrReplaceAll(parts[2], "~", " ");
	template = (CEntityTemplate)LoadResource(path, true);
	if(template)
	{
		npc = (CNewNPC)theGame.CreateEntity(template, e.pos, rot, true, false, false, PM_DontPersist);
	}
	if(!npc)
	{
		WO_Dbg("World: could not create '" + path + "' for " + gp.username);
		return;
	}

	npc.SetTemporaryAttitudeGroup('hostile_to_player', AGP_Default);
	GetAppearanceNames(template, looks);
	for(i = 0; i < looks.Size(); i += 1)
	{
		if(NameToString(looks[i]) == parts[3]) npc.SetAppearance(looks[i]);
	}

	m = WO_MonsterAdd(npc, e.gid, e.gen, e.ownerName);
	m.created = true;
	m.pos = e.pos;
	WO_Dbg("World: created '" + npc.GetDisplayName() + "' " + e.gid + " of " + gp.username + " from " + path);
}
