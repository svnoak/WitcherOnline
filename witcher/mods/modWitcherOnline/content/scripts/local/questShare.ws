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
// GetEntryByString (unverified which string that accepts: logged either way).

@addField(r_MultiplayerClient)
var woQsNextCheck : float;
@addField(r_MultiplayerClient)
var woQsLastPayload : string;
@addField(r_MultiplayerClient)
var woQsLastSentAt : float;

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

	mine = theGame.GetJournalManager().GetEntryByString(qKey);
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

// Partner's objective as a waypoint on our map (vanilla user pin, toggled).
@addMethod(r_MultiplayerClient)
public function WO_QsSetPin(pos : Vector)
{
	var idxAdd : int;
	var idxRemove : int;
	var area : name;

	area = theGame.GetCommonMapManager().GetCurrentArea();
	pos.Z = 0;
	if(theGame.GetCommonMapManager().ToggleUserMapPin(area, pos, 0, false, true, idxAdd, idxRemove) != 0)
	{
		woQsPinActive = true;
		woQsPinPos = pos;
		woQsPinArea = area;
		WO_Dbg("QuestShare: partner pin set at (" + FloatToStringPrec(pos.X, 0) + "," + FloatToStringPrec(pos.Y, 0) + ") add=" + idxAdd + " remove=" + idxRemove);
	}
	else
	{
		WO_Dbg("QuestShare: partner pin refused by the map");
	}
}

@addMethod(r_MultiplayerClient)
public function WO_QsClearPin()
{
	var idxAdd : int;
	var idxRemove : int;

	if(!woQsPinActive) return;
	woQsPinActive = false;
	theGame.GetCommonMapManager().ToggleUserMapPin(woQsPinArea, woQsPinPos, 0, false, true, idxAdd, idxRemove);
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
	mine = theGame.GetJournalManager().GetEntryByString(woQsPartnerQuestKey);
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
