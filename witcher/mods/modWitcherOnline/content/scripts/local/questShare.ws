// Witcher Online — quest visibility (quest co-op, step 1). Read-only.
//
// Each game tells its party which quest it tracks and which objective is
// highlighted, plus where that objective's map pin is. Partners see it as a
// notification and as a waypoint on their own map, and can track the same quest
// if their journal has it (`trackpartner`). Nothing here changes quest state.
//
// Transport: reliable "quest" event (eventChannel.ws), sent when the tracked
// quest / objective / pin changes and repeated every 15 s for late joiners.
// Payload (no spaces; titles have ' ' -> '~' and '|' -> '/'):
//   questKey|objectiveKey|questTitle|objectiveTitle|area|pinX|pinY|hasPin
// Keys are CJournalBase.baseName, resolved on the receiver with
// WO_FindQuestByKey (GetEntryByString, falling back to a scan of our quests).

@addField(r_MultiplayerClient)
var woQsNextCheck : float;
@addField(r_MultiplayerClient)
var woQsLastPayload : string;
@addField(r_MultiplayerClient)
var woQsLastSentAt : float;
@addField(r_MultiplayerClient)
var woQsLastKey : string;          // last tracked quest key (to end "following" on a switch)

@addField(r_RemotePlayer)
var woQsPayload : string;            // last quest payload received from this member

@addField(r_MultiplayerClient)
var woQsPinActive : bool;
@addField(r_MultiplayerClient)
var woQsPinPos : Vector;
@addField(r_MultiplayerClient)
var woQsPinArea : name;
@addField(r_MultiplayerClient)
var woQsPartnerQuestKey : string;    // for `trackpartner`
@addField(r_MultiplayerClient)
var woQsPartnerName : string;

function WO_QsEnc(s : string) : string
{
	if(s == "") return "-";
	s = StrReplaceAll(s, "|", "/");
	s = StrReplaceAll(s, " ", "~");
	return s;
}

function WO_QsDec(s : string) : string
{
	if(s == "-") return "";
	return StrReplaceAll(s, "~", " ");
}

// --- sender ---

@addMethod(r_MultiplayerClient)
public function WO_QsBuildPayload() : string
{
	var jm : CWitcherJournalManager;
	var tq : CJournalQuest;
	var obj : CJournalQuestObjective;
	var pins : array<SCommonMapPinInstance>;
	var pinPos : Vector;
	var hasPin : bool;
	var qKey : string;
	var oKey : string;
	var qTitle : string;
	var oTitle : string;
	var i : int;

	jm = theGame.GetJournalManager();
	if(!jm) return "";

	tq = jm.GetTrackedQuest();
	if(!tq) return "none";

	obj = jm.GetHighlightedObjective();
	qKey = tq.baseName;
	qTitle = GetLocStringById(tq.GetTitleStringId());
	oKey = "";
	oTitle = "";
	if(obj)
	{
		oKey = obj.baseName;
		oTitle = GetLocStringById(obj.GetTitleStringId());
	}

	hasPin = false;
	pins = theGame.GetCommonMapManager().GetMapPinInstances(theGame.GetWorld().GetDepotPath());
	for(i = 0; i < pins.Size(); i += 1)
	{
		if(pins[i].isHighlighted)
		{
			pinPos = pins[i].position;
			hasPin = true;
			break;
		}
	}

	return WO_QsEnc(qKey) + "|" + WO_QsEnc(oKey) + "|" + WO_QsEnc(qTitle) + "|" + WO_QsEnc(oTitle)
		+ "|" + NameToString(theGame.GetCommonMapManager().GetCurrentArea())
		+ "|" + FloatToStringPrec(pinPos.X, 1) + "|" + FloatToStringPrec(pinPos.Y, 1) + "|" + WO_B(hasPin);
}

// Called every 50 ms from the UPDATE4 gather; checks once a second.
@addMethod(r_MultiplayerClient)
public function WO_TickQuestShare()
{
	var now : float;
	var payload : string;
	var trackedKey : string;
	var payloadRest : string;
	var members : array<r_RemotePlayer>;

	now = theGame.GetEngineTimeAsSeconds();
	if(now < woQsNextCheck) return;
	woQsNextCheck = now + 1.0;

	members = getPartyMembers();
	if(!thePlayer || members.Size() == 0) return;

	payload = WO_QsBuildPayload();
	if(payload == "") return;

	if(payload != woQsLastPayload || now - woQsLastSentAt > 15.0)
	{
		if(StrSplitFirst(payload, "|", trackedKey, payloadRest))
		{
			if(trackedKey != woQsLastKey && woQsLastKey != "") WO_ClearFollow("tracked quest changed");
			woQsLastKey = trackedKey;
		}
		if(payload != woQsLastPayload)
		{
			WO_Dbg("QuestShare: tracking changed -> " + payload);
		}
		woQsLastPayload = payload;
		woQsLastSentAt = now;
		WO_EventQueue("quest", payload);
	}
}

// --- receiver ---

// Dispatched by eventChannel.ws for type "quest".
@addMethod(r_MultiplayerClient)
public function WO_OnQuestEvent(gp : r_RemotePlayer, seq : int, payload : string)
{
	var parts : array<string>;
	var rest : string;
	var left : string;
	var qKey : string;
	var oKey : string;
	var qTitle : string;
	var oTitle : string;
	var areaStr : string;
	var pos : Vector;
	var hasPin : bool;
	var mine : CJournalBase;
	var haveIt : string;

	if(payload == gp.woQsPayload) return;   // periodic repeat, nothing new
	gp.woQsPayload = payload;

	if(payload == "none")
	{
		WO_Dbg("QuestShare: " + gp.username + " tracks no quest");
		WO_QsClearPin();
		return;
	}

	rest = payload;
	while(StrSplitFirst(rest, "|", left, rest))
	{
		parts.PushBack(left);
	}
	parts.PushBack(rest);
	if(parts.Size() < 8)
	{
		WO_Dbg("QuestShare: bad payload from " + gp.username + ": " + payload);
		return;
	}

	qKey = WO_QsDec(parts[0]);
	oKey = WO_QsDec(parts[1]);
	qTitle = WO_QsDec(parts[2]);
	oTitle = WO_QsDec(parts[3]);
	areaStr = parts[4];
	pos.X = StringToFloat(parts[5], 0);
	pos.Y = StringToFloat(parts[6], 0);
	hasPin = false;
	if(parts[7] == "1") hasPin = true;

	woQsPartnerQuestKey = qKey;
	woQsPartnerName = gp.username;

	mine = WO_FindQuestByKey(qKey);
	haveIt = "no";
	if(mine)
	{
		haveIt = "yes, " + WO_QsStatusStr(theGame.GetJournalManager().GetEntryStatus(mine));
	}

	WO_Dbg("QuestShare: " + gp.username + " tracks '" + qTitle + "' (" + qKey + ") objective '" + oTitle
		+ "' pin=" + WO_B(hasPin) + " area=" + areaStr + " | in my journal: " + haveIt);
	theGame.GetGuiManager().ShowNotification(gp.username + ": " + qTitle + " - " + oTitle);

	WO_QsClearPin();
	if(hasPin && areaStr == NameToString(theGame.GetCommonMapManager().GetCurrentArea()))
	{
		WO_QsSetPin(pos);
	}
}

// Partner's objective on our map. Default: a real quest-style map pin, attached
// (EnableDynamicMappin, as vanilla quest functions do) to an invisible tagged
// entity spawned at the objective. Runtime switch `pinmode` (dev channel/console):
//   0 green user waypoint (default: the only style that shows)
//   1 'QuestObjective'   2 'QuestReturn'   3 'QuestAvailable' (experimental: a spawned plain entity
//   gets no map pin; vanilla attaches these to placed map-pin entities and quest NPCs)
@addField(r_MultiplayerClient)
var woQsPinMode : int;
@addField(r_MultiplayerClient)
var woQsPinEnt : CEntity;
@addField(r_MultiplayerClient)
var woQsPinHasLast : bool;
@addField(r_MultiplayerClient)
var woQsPinLast : Vector;

function WO_QsPinTypeName(mode : int) : name
{
	switch(mode)
	{
		case 2: return 'QuestReturn';
		case 3: return 'QuestAvailable';
	}
	return 'QuestObjective';
}

function WO_QsPinTag() : name
{
	return 'WO_PartnerPin';
}

@addMethod(r_MultiplayerClient)
public function WO_QsSetPin(pos : Vector)
{
	var idxAdd : int;
	var idxRemove : int;
	var area : name;
	var template : CEntityTemplate;
	var tags : array<name>;
	var rot : EulerAngles;
	var playerPos : Vector;

	woQsPinHasLast = true;
	woQsPinLast = pos;
	area = theGame.GetCommonMapManager().GetCurrentArea();

	if(woQsPinMode == 0)
	{
		pos.Z = 0;
		if(theGame.GetCommonMapManager().ToggleUserMapPin(area, pos, 0, false, true, idxAdd, idxRemove) != 0)
		{
			woQsPinActive = true;
			woQsPinPos = pos;
			woQsPinArea = area;
			WO_Dbg("QuestShare: partner waypoint set at (" + FloatToStringPrec(pos.X, 0) + "," + FloatToStringPrec(pos.Y, 0) + ")");
		}
		else
		{
			WO_Dbg("QuestShare: partner waypoint refused by the map");
		}
		return;
	}

	// Quest-style pin on an invisible marker entity (the mod's empty FX entity).
	playerPos = thePlayer.GetWorldPosition();
	pos.Z = playerPos.Z;
	template = (CEntityTemplate)LoadResource("dlc\dlc_mpmod\data\entities\fx_ent.w2ent", true);
	if(!template)
	{
		WO_Dbg("QuestShare: pin marker entity unavailable");
		return;
	}
	tags.PushBack(WO_QsPinTag());
	woQsPinEnt = theGame.CreateEntity(template, pos, rot, true, false, false, PM_DontPersist, tags);
	if(!woQsPinEnt)
	{
		WO_Dbg("QuestShare: could not spawn pin marker");
		return;
	}
	woQsPinEnt.AddTag(WO_QsPinTag());
	theGame.GetCommonMapManager().EnableDynamicMappin(WO_QsPinTag(), true, WO_QsPinTypeName(woQsPinMode), false, true);
	woQsPinActive = true;
	WO_Dbg("QuestShare: partner quest pin '" + WO_QsPinTypeName(woQsPinMode) + "' at (" + FloatToStringPrec(pos.X, 0) + "," + FloatToStringPrec(pos.Y, 0) + ")");
}

@addMethod(r_MultiplayerClient)
public function WO_QsClearPin()
{
	var idxAdd : int;
	var idxRemove : int;

	if(!woQsPinActive) return;
	woQsPinActive = false;

	if(woQsPinEnt)
	{
		theGame.GetCommonMapManager().EnableDynamicMappin(WO_QsPinTag(), false, WO_QsPinTypeName(woQsPinMode), false, true);
		woQsPinEnt.Destroy();
		woQsPinEnt = NULL;
		return;
	}
	theGame.GetCommonMapManager().ToggleUserMapPin(woQsPinArea, woQsPinPos, 0, false, true, idxAdd, idxRemove);
}

// Switch the pin style live and redraw the current pin.
@addMethod(r_MultiplayerClient)
public function WO_QsSetPinMode(mode : int)
{
	var hadPin : bool;

	if(mode < 0 || mode > 3) mode = 0;
	hadPin = woQsPinActive;
	WO_QsClearPin();
	woQsPinMode = mode;
	WO_Dbg("QuestShare: pin mode " + mode + " (0 waypoint, 1 QuestObjective, 2 QuestReturn, 3 QuestAvailable)");
	theGame.GetGuiManager().ShowNotification("partner pin mode " + mode);
	if(hadPin && woQsPinHasLast) WO_QsSetPin(woQsPinLast);
}

exec function pinmode(mode : int)
{
	var client : r_MultiplayerClient;
	client = theGame.r_getMultiplayerClient();
	if(client) client.WO_QsSetPinMode(mode);
}

// Track the quest the partner tracks, if our journal has it.
@addMethod(r_MultiplayerClient)
public function WO_TrackPartnerQuest()
{
	var mine : CJournalBase;

	if(woQsPartnerQuestKey == "")
	{
		theGame.GetGuiManager().ShowNotification("No partner quest received yet");
		return;
	}
	mine = WO_FindQuestByKey(woQsPartnerQuestKey);
	if(!mine)
	{
		WO_Dbg("QuestShare: trackpartner -> '" + woQsPartnerQuestKey + "' not found in my journal");
		theGame.GetGuiManager().ShowNotification("You don't have " + woQsPartnerName + "'s quest");
		return;
	}
	theGame.GetJournalManager().SetTrackedQuest(mine);
	WO_Dbg("QuestShare: trackpartner -> now tracking " + woQsPartnerQuestKey);
	theGame.GetGuiManager().ShowNotification("Tracking " + woQsPartnerName + "'s quest");
}

exec function trackpartner()
{
	var client : r_MultiplayerClient;
	client = theGame.r_getMultiplayerClient();
	if(client) client.WO_TrackPartnerQuest();
}

function WO_QsStatusStr(st : EJournalStatus) : string
{
	switch(st)
	{
		case JS_Inactive: return "inactive";
		case JS_Active: return "active";
		case JS_Success: return "done";
		case JS_Failed: return "failed";
	}
	return "?";
}

// Find one of our quests by its CJournalBase.baseName (the key sent over the wire).
// GetEntryByString finds some keys but not others (verified 2026-10-24: "Q001 Find
// Yennefer" found, "Q002 Griffin hunt" not), so fall back to scanning our quests.
function WO_FindQuestByKey(key : string) : CJournalBase
{
	var jm : CWitcherJournalManager;
	var entries : array<CJournalBase>;
	var tq : CJournalQuest;
	var hit : CJournalBase;
	var i : int;

	jm = theGame.GetJournalManager();
	if(!jm || key == "") return NULL;

	hit = jm.GetEntryByString(key);
	if(hit) return hit;

	jm.GetActivatedOfType('CJournalQuest', entries);
	for(i = 0; i < entries.Size(); i += 1)
	{
		tq = (CJournalQuest)entries[i];
		if(tq)
		{
			if(tq.baseName == key) return tq;
		}
	}
	return NULL;
}
