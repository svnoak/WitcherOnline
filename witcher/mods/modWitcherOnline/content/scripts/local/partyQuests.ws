// Witcher Online — party members' quests in the quest journal (quest co-op).
//
// Each game sends its full list of active quests to the party; the quest journal
// then shows one extra category per party member ("Kim's quests") with their
// quests, sorted into the unused category slot 4 (after treasure hunts, before the
// expansions / Completed / Failed). Selecting an entry shows who is on it, their
// current objective if it is the quest they track, and whether we have it too;
// "Track" on it tracks our own copy if our journal has the quest. Read-only.
//
// Transport: reliable "qlist" events (eventChannel.ws), versioned and split into
// chunks of 6 quests: payload ver|part|parts|key^title^type;key^title^type...
// (text with ' ' -> '~', '|' -> '/', ';' -> ',', '^' -> '''). Sent when the list
// changes (checked every 5 s) and repeated every 60 s for late joiners.
//
// Journal list entries are identified by a `name` tag and script cannot build
// names at runtime, so partner entries use a fixed pool WO_PQ0..WO_PQ39.

// --- shared helpers ---

function WO_QlEnc(s : string) : string
{
	if(s == "") return "-";
	s = StrReplaceAll(s, "|", "/");
	s = StrReplaceAll(s, ";", ",");
	s = StrReplaceAll(s, "^", "'");
	s = StrReplaceAll(s, "#", "+");
	s = StrReplaceAll(s, "@", "a");
	s = StrReplaceAll(s, " ", "~");
	return s;
}

// A quest's non-inactive objectives as "status@title#status@title" ("-" if none),
// in journal order, at most 8. Status: the EJournalStatus value (1 active,
// 2 success, 3 failed). Counted objectives carry " n/m" in the title.
function WO_QlObjectives(jm : CWitcherJournalManager, tq : CJournalQuest) : string
{
	var phase : CJournalQuestPhase;
	var obj : CJournalQuestObjective;
	var enc : string;
	var title : string;
	var st : int;
	var n : int;
	var i : int;
	var j : int;

	enc = "";
	n = 0;
	for(i = 0; i < tq.GetNumChildren() && n < 8; i += 1)
	{
		phase = (CJournalQuestPhase)tq.GetChild(i);
		if(!phase) continue;
		for(j = 0; j < phase.GetNumChildren() && n < 8; j += 1)
		{
			obj = (CJournalQuestObjective)phase.GetChild(j);
			if(!obj) continue;
			st = jm.GetEntryStatus(obj);
			if(st == 0) continue;
			title = GetLocStringById(obj.GetTitleStringId());
			if(obj.GetCount() > 0)
			{
				title += " " + jm.GetQuestObjectiveCount(obj.guid) + "/" + obj.GetCount();
			}
			if(enc != "") enc += "#";
			enc += "" + st + "@" + WO_QlEnc(title);
			n += 1;
		}
	}
	if(enc == "") return "-";
	return enc;
}

function WO_QlDec(s : string) : string
{
	if(s == "-") return "";
	return StrReplaceAll(s, "~", " ");
}

function WO_PqTagCount() : int
{
	return 40;
}

function WO_PqTag(i : int) : name
{
	switch(i)
	{
		case 0: return 'WO_PQ0';   case 1: return 'WO_PQ1';   case 2: return 'WO_PQ2';   case 3: return 'WO_PQ3';
		case 4: return 'WO_PQ4';   case 5: return 'WO_PQ5';   case 6: return 'WO_PQ6';   case 7: return 'WO_PQ7';
		case 8: return 'WO_PQ8';   case 9: return 'WO_PQ9';   case 10: return 'WO_PQ10'; case 11: return 'WO_PQ11';
		case 12: return 'WO_PQ12'; case 13: return 'WO_PQ13'; case 14: return 'WO_PQ14'; case 15: return 'WO_PQ15';
		case 16: return 'WO_PQ16'; case 17: return 'WO_PQ17'; case 18: return 'WO_PQ18'; case 19: return 'WO_PQ19';
		case 20: return 'WO_PQ20'; case 21: return 'WO_PQ21'; case 22: return 'WO_PQ22'; case 23: return 'WO_PQ23';
		case 24: return 'WO_PQ24'; case 25: return 'WO_PQ25'; case 26: return 'WO_PQ26'; case 27: return 'WO_PQ27';
		case 28: return 'WO_PQ28'; case 29: return 'WO_PQ29'; case 30: return 'WO_PQ30'; case 31: return 'WO_PQ31';
		case 32: return 'WO_PQ32'; case 33: return 'WO_PQ33'; case 34: return 'WO_PQ34'; case 35: return 'WO_PQ35';
		case 36: return 'WO_PQ36'; case 37: return 'WO_PQ37'; case 38: return 'WO_PQ38'; case 39: return 'WO_PQ39';
	}
	return 'WO_PQX';
}

function WO_PqIndexOf(tag : name) : int
{
	var i : int;
	for(i = 0; i < WO_PqTagCount(); i += 1)
	{
		if(WO_PqTag(i) == tag) return i;
	}
	return -1;
}

// Category tag per party member (one dropdown each).
function WO_PqCategoryTag(memberIdx : int) : name
{
	switch(memberIdx)
	{
		case 0: return 'WO_PartyQuests0';
		case 1: return 'WO_PartyQuests1';
		case 2: return 'WO_PartyQuests2';
		case 3: return 'WO_PartyQuests3';
	}
	return 'WO_PartyQuestsX';
}

// --- sender ---

@addField(r_MultiplayerClient)
var woQlNextCheck : float;
@addField(r_MultiplayerClient)
var woQlLastSig : string;
@addField(r_MultiplayerClient)
var woQlLastSentAt : float;
@addField(r_MultiplayerClient)
var woQlVer : int;

@addMethod(r_MultiplayerClient)
public function WO_TickPartyQuestList()
{
	var jm : CWitcherJournalManager;
	var entries : array<CJournalBase>;
	var members : array<r_RemotePlayer>;
	var items : array<string>;
	var tq : CJournalQuest;
	var qType : int;
	var sig : string;
	var body : string;
	var now : float;
	var parts : int;
	var p : int;
	var i : int;

	now = theGame.GetEngineTimeAsSeconds();
	if(now < woQlNextCheck) return;
	woQlNextCheck = now + 5.0;

	members = getPartyMembers();
	if(!thePlayer || members.Size() == 0) return;

	jm = theGame.GetJournalManager();
	if(!jm) return;

	jm.GetActivatedOfType('CJournalQuest', entries);
	for(i = 0; i < entries.Size(); i += 1)
	{
		tq = (CJournalQuest)entries[i];
		if(!tq) continue;
		if(jm.GetEntryStatus(tq) != JS_Active) continue;
		qType = tq.GetType();
		items.PushBack(WO_QlEnc(tq.baseName) + "^" + WO_QlEnc(GetLocStringById(tq.GetTitleStringId())) + "^" + qType + "^" + WO_QlObjectives(jm, tq));
	}

	sig = "";
	for(i = 0; i < items.Size(); i += 1)
	{
		sig += items[i] + ";";
	}

	if(sig == woQlLastSig && now - woQlLastSentAt < 60.0) return;

	if(sig != woQlLastSig)
	{
		WO_Dbg("QuestList: my active quests changed, " + items.Size() + " quests");
	}
	woQlLastSig = sig;
	woQlLastSentAt = now;
	woQlVer += 1;

	parts = (items.Size() + 2) / 3;   // 3 quests per chunk: objectives make entries long
	if(parts < 1) parts = 1;
	for(p = 0; p < parts; p += 1)
	{
		body = "";
		for(i = p * 3; i < items.Size() && i < (p + 1) * 3; i += 1)
		{
			if(body != "") body += ";";
			body += items[i];
		}
		if(body == "") body = "-";
		WO_EventQueue("qlist", "" + woQlVer + "|" + p + "|" + parts + "|" + body);
	}
}

// --- receiver ---
// Script cannot modify an array that belongs to another object, so every list
// is changed only through methods of the class that owns it.

@addField(r_RemotePlayer)
var woQlVer : int;
@addField(r_RemotePlayer)
var woQlParts : array<string>;
@addField(r_RemotePlayer)
var woQlKeys : array<string>;
@addField(r_RemotePlayer)
var woQlTitles : array<string>;
@addField(r_RemotePlayer)
var woQlTypes : array<int>;
@addField(r_RemotePlayer)
var woQlObjs : array<string>;

// Store one chunk; returns true once every chunk of this version is present.
@addMethod(r_RemotePlayer)
public function WO_QlStorePart(ver : int, part : int, parts : int, body : string) : bool
{
	var i : int;

	if(ver != woQlVer || woQlParts.Size() != parts)
	{
		woQlVer = ver;
		woQlParts.Clear();
		for(i = 0; i < parts; i += 1)
		{
			woQlParts.PushBack("");
		}
	}
	woQlParts[part] = body;

	for(i = 0; i < parts; i += 1)
	{
		if(woQlParts[i] == "") return false;
	}
	return true;
}

@addMethod(r_RemotePlayer)
public function WO_QlParse()
{
	var p : int;
	var rest : string;
	var item : string;
	var key : string;
	var title : string;
	var typeStr : string;
	var tail : string;
	var objs : string;
	var typeHead : string;

	woQlKeys.Clear();
	woQlTitles.Clear();
	woQlTypes.Clear();
	woQlObjs.Clear();

	for(p = 0; p < woQlParts.Size(); p += 1)
	{
		rest = woQlParts[p];
		if(rest == "-") continue;
		while(rest != "")
		{
			if(!StrSplitFirst(rest, ";", item, rest))
			{
				item = rest;
				rest = "";
			}
			if(!StrSplitFirst(item, "^", key, tail)) continue;
			if(!StrSplitFirst(tail, "^", title, typeStr)) continue;
			objs = "-";
			if(StrSplitFirst(typeStr, "^", typeHead, objs)) typeStr = typeHead;
			woQlKeys.PushBack(WO_QlDec(key));
			woQlTitles.PushBack(WO_QlDec(title));
			woQlTypes.PushBack(StringToInt(typeStr, 2));
			woQlObjs.PushBack(objs);
		}
	}
}

@addMethod(r_RemotePlayer)
public function WO_QlCount() : int
{
	return woQlKeys.Size();
}

@addMethod(r_RemotePlayer)
public function WO_QlKey(i : int) : string
{
	return woQlKeys[i];
}

@addMethod(r_RemotePlayer)
public function WO_QlType(i : int) : int
{
	return woQlTypes[i];
}

@addMethod(r_RemotePlayer)
public function WO_QlTitle(i : int) : string
{
	return woQlTitles[i];
}

@addMethod(r_RemotePlayer)
public function WO_QlObjs(i : int) : string
{
	return woQlObjs[i];
}

// Dispatched by eventChannel.ws for type "qlist".
@addMethod(r_MultiplayerClient)
public function WO_OnQuestListEvent(gp : r_RemotePlayer, seq : int, payload : string)
{
	var verStr : string;
	var partStr : string;
	var partsStr : string;
	var body : string;
	var rest : string;
	var part : int;
	var parts : int;

	if(!StrSplitFirst(payload, "|", verStr, rest)) return;
	if(!StrSplitFirst(rest, "|", partStr, rest)) return;
	if(!StrSplitFirst(rest, "|", partsStr, body)) return;
	part = StringToInt(partStr, 0);
	parts = StringToInt(partsStr, 1);
	if(parts < 1 || parts > 20 || part < 0 || part >= parts) return;

	if(gp.WO_QlStorePart(StringToInt(verStr, 0), part, parts, body))
	{
		gp.WO_QlParse();
		WO_Dbg("QuestList: " + gp.username + " has " + gp.WO_QlCount() + " active quests (version " + verStr + ")");
		if(WO_FollowKey() != "") WO_RefreshQuestHud();   // followed quest may have new objectives
	}
}

// The objective a member currently highlights, if questKey is their tracked quest.
@addMethod(r_MultiplayerClient)
public function WO_PartnerObjectiveFor(gp : r_RemotePlayer, questKey : string) : string
{
	var qKey : string;
	var oKey : string;
	var qTitle : string;
	var oTitle : string;
	var rest : string;

	if(gp.woQsPayload == "" || gp.woQsPayload == "none") return "";
	if(!StrSplitFirst(gp.woQsPayload, "|", qKey, rest)) return "";
	if(WO_QsDec(qKey) != questKey) return "";
	if(!StrSplitFirst(rest, "|", oKey, rest)) return "";
	if(!StrSplitFirst(rest, "|", qTitle, rest)) return "";
	if(!StrSplitFirst(rest, "|", oTitle, rest)) return "";
	return WO_QsDec(oTitle);
}

// --- journal rows: built and owned by the client, read by the menu ---

@addField(r_MultiplayerClient)
var woPqKey : array<string>;
@addField(r_MultiplayerClient)
var woPqTitle : array<string>;
@addField(r_MultiplayerClient)
var woPqOwner : array<string>;
@addField(r_MultiplayerClient)
var woPqObjective : array<string>;
@addField(r_MultiplayerClient)
var woPqShared : array<bool>;
@addField(r_MultiplayerClient)
var woPqMember : array<int>;
@addField(r_MultiplayerClient)
var woPqObjs : array<string>;

// Shared quests (we have it too) are merged by key; the rest stay per member.
@addMethod(r_MultiplayerClient)
public function WO_BuildPartyQuestRows()
{
	var jm : CWitcherJournalManager;
	var members : array<r_RemotePlayer>;
	var key : string;
	var objective : string;
	var mine : CJournalBase;
	var haveIt : bool;
	var found : int;
	var i : int;
	var m : int;
	var q : int;

	woPqKey.Clear();
	woPqTitle.Clear();
	woPqOwner.Clear();
	woPqObjective.Clear();
	woPqShared.Clear();
	woPqMember.Clear();
	woPqObjs.Clear();

	jm = theGame.GetJournalManager();
	members = getPartyMembers();

	for(m = 0; m < members.Size() && m < 4; m += 1)
	{
		if(!members[m]) continue;
		for(q = 0; q < members[m].WO_QlCount(); q += 1)
		{
			if(woPqKey.Size() >= WO_PqTagCount()) break;

			key = members[m].WO_QlKey(q);
			objective = WO_PartnerObjectiveFor(members[m], key);
			mine = WO_FindQuestByKey(key);
			haveIt = false;
			if(mine) haveIt = true;

			if(haveIt)
			{
				found = -1;
				for(i = 0; i < woPqKey.Size(); i += 1)
				{
					if(woPqShared[i] && woPqKey[i] == key)
					{
						found = i;
						break;
					}
				}
				if(found >= 0)
				{
					woPqOwner[found] = woPqOwner[found] + ", " + members[m].username;
					if(woPqObjective[found] == "") woPqObjective[found] = objective;
					continue;
				}
			}

			woPqKey.PushBack(key);
			woPqTitle.PushBack(members[m].WO_QlTitle(q));
			woPqOwner.PushBack(members[m].username);
			woPqObjective.PushBack(objective);
			woPqShared.PushBack(haveIt);
			woPqMember.PushBack(m);
			woPqObjs.PushBack(members[m].WO_QlObjs(q));
		}
	}
}

@addMethod(r_MultiplayerClient)
public function WO_PqCount() : int
{
	return woPqKey.Size();
}

@addMethod(r_MultiplayerClient)
public function WO_PqKeyAt(i : int) : string
{
	return woPqKey[i];
}

@addMethod(r_MultiplayerClient)
public function WO_PqTitleAt(i : int) : string
{
	return woPqTitle[i];
}

@addMethod(r_MultiplayerClient)
public function WO_PqOwnerAt(i : int) : string
{
	return woPqOwner[i];
}

@addMethod(r_MultiplayerClient)
public function WO_PqObjectiveAt(i : int) : string
{
	return woPqObjective[i];
}

@addMethod(r_MultiplayerClient)
public function WO_PqSharedAt(i : int) : bool
{
	return woPqShared[i];
}

@addMethod(r_MultiplayerClient)
public function WO_PqObjsAt(i : int) : string
{
	return woPqObjs[i];
}

@addMethod(r_MultiplayerClient)
public function WO_PqMemberAt(i : int) : int
{
	return woPqMember[i];
}

// --- journal menu ---

// Categories, both sorted below Completed (7) and Failed (8):
//   9  "Party quests"       quests we have AND a member has (listed once, owners joined)
//   10 "<name>'s quests"    quests only that member has (one category per member)
@addMethod(CR4JournalQuestMenu)
function WO_AppendPartyQuests(out arr : CScriptedFlashArray)
{
	var client : r_MultiplayerClient;
	var area : name;
	var shown : int;
	var n : int;
	var i : int;

	client = theGame.r_getMultiplayerClient();
	if(!client) return;

	// Rows were built at the start of PopulateData. Shared quests get a shortcut entry
	// here too (our real entry stays in its vanilla category); the focus quest is
	// shown under "In progress" instead, so it is skipped.
	n = client.WO_PqCount();
	if(n == 0) return;

	theGame.GetCommonMapManager().GetCurrentJournalArea(area);
	shown = 0;
	for(i = 0; i < n; i += 1)
	{
		if(client.WO_PqKeyAt(i) == client.WO_FocusKey()) continue;
		arr.PushBackFlashObject(WO_PartyQuestFlashObject(client, i, area));
		questCountIncremental += 1;
		shown += 1;
	}
	WO_Dbg("QuestList: journal shows " + shown + " party quest entries");
}
@addMethod(CR4JournalQuestMenu)
function WO_PartyQuestFlashObject(client : r_MultiplayerClient, i : int, area : name) : CScriptedFlashObject
{
	var obj : CScriptedFlashObject;
	var catTag : name;
	var catLabel : string;
	var catOrder : int;
	var qType : int;
	var isFollowed : bool;
	var trackedQ : CJournalQuest;

	qType = 2;
	catTag = 'WO_PartyShared';
	catLabel = "Party quests";
	catOrder = 9;
	if(!client.WO_PqSharedAt(i))
	{
		catOrder = 10;
		catLabel = client.WO_PqOwnerAt(i) + "'s quests";
		catTag = WO_PqCategoryTag(client.WO_PqMemberAt(i));
	}

	obj = m_flashValueStorage.CreateTempFlashObject();
	obj.SetMemberFlashString("title", client.WO_PqTitleAt(i));
	obj.SetMemberFlashString("description", "");
	obj.SetMemberFlashUInt("tag", NameToFlashUInt(WO_PqTag(i)));
	obj.SetMemberFlashString("dropDownLabel", catLabel);
	obj.SetMemberFlashUInt("dropDownTag", NameToFlashUInt(catTag));
	obj.SetMemberFlashBool("dropDownOpened", IsCategoryOpened(catTag));
	obj.SetMemberFlashBool("selected", false);
	obj.SetMemberFlashInt("originalCat", catOrder);
	obj.SetMemberFlashInt("originalId", questCountIncremental);
	obj.SetMemberFlashInt("isStory", qType);
	obj.SetMemberFlashInt("epIndex", 0);
	obj.SetMemberFlashString("iconPath", GetQuestIconByType((eQuestType)qType, 0));
	obj.SetMemberFlashBool("isNew", false);
	obj.SetMemberFlashUInt("questWorld", NameToFlashUInt(area));
	obj.SetMemberFlashUInt("curWorld", NameToFlashUInt(area));
	obj.SetMemberFlashInt("status", JS_Active);
	obj.SetMemberFlashString("questArea", "");
	isFollowed = false;
	if(client.WO_PqKeyAt(i) == client.WO_FollowKey()) isFollowed = true;
	if(client.WO_PqSharedAt(i) && client.WO_FollowKey() == "")
	{
		trackedQ = m_journalManager.GetTrackedQuest();
		if(trackedQ)
		{
			if(trackedQ.baseName == client.WO_PqKeyAt(i)) isFollowed = true;   // shortcut mirrors our tracked quest
		}
	}
	obj.SetMemberFlashBool("tracked", isFollowed);
	obj.SetMemberFlashString("label", client.WO_PqTitleAt(i));
	obj.SetMemberFlashString("secondLabel", client.WO_PqOwnerAt(i));
	obj.SetMemberFlashString("area", "");
	obj.SetMemberFlashString("reqdifficulty", "");
	obj.SetMemberFlashBool("isdeadlydifficulty", false);
	return obj;
}

@addMethod(CR4JournalQuestMenu)
function WO_ShowPartyQuestDetails(idx : int)
{
	var client : r_MultiplayerClient;
	var text : string;
	var owner : string;
	var list : CScriptedFlashArray;
	var objFlash : CScriptedFlashObject;
	var mine : CJournalBase;
	var rest : string;
	var item : string;
	var stStr : string;
	var objTitle : string;
	var order : int;
	var isTracked : bool;

	client = theGame.r_getMultiplayerClient();
	if(!client || idx < 0 || idx >= client.WO_PqCount()) return;

	owner = client.WO_PqOwnerAt(idx);
	if(client.WO_PqSharedAt(idx))
	{
		text = "You and " + owner + " are both on this quest. Track it to follow along together.";
	}
	else
	{
		text = owner + " is on this quest. You do not have it, but you can still join in: it is " + owner + "'s quest.";
	}
	if(client.WO_PqObjectiveAt(idx) != "")
	{
		text += "<br><br>" + owner + " is tracking it. Current objective:<br>" + client.WO_PqObjectiveAt(idx);
	}

	m_fxSetTitle.InvokeSelfOneArg(FlashArgString(client.WO_PqTitleAt(idx)));
	m_fxSetText.InvokeSelfOneArg(FlashArgString(text));

	// Shared quest: our own objectives, through vanilla (clicking one highlights it).
	if(client.WO_PqSharedAt(idx))
	{
		mine = WO_FindQuestByKey(client.WO_PqKeyAt(idx));
		if(mine)
		{
			UpdateObjectives(mine.GetUniqueScriptTag());
			return;
		}
	}

	// Partner-only quest: their objectives from the payload, read-only.
	list = m_flashValueStorage.CreateTempFlashArray();
	rest = client.WO_PqObjsAt(idx);
	order = 0;
	while(rest != "" && rest != "-")
	{
		if(!StrSplitFirst(rest, "#", item, rest))
		{
			item = rest;
			rest = "";
		}
		if(!StrSplitFirst(item, "@", stStr, objTitle)) continue;
		objTitle = WO_QlDec(objTitle);

		objFlash = m_flashValueStorage.CreateTempFlashObject();
		objFlash.SetMemberFlashUInt("tag", 0);
		objFlash.SetMemberFlashBool("isNew", false);
		isTracked = false;
		if(objTitle == client.WO_PqObjectiveAt(idx)) isTracked = true;
		objFlash.SetMemberFlashBool("tracked", isTracked);
		objFlash.SetMemberFlashBool("isLegend", false);
		objFlash.SetMemberFlashInt("status", StringToInt(stStr, 1));
		objFlash.SetMemberFlashString("label", objTitle);
		objFlash.SetMemberFlashInt("phaseIndex", 1);
		objFlash.SetMemberFlashInt("objectiveIndex", order);
		objFlash.SetMemberFlashBool("isMutuallyExclusive", false);
		list.PushBackFlashObject(objFlash);
		order += 1;
	}
	m_flashValueStorage.SetFlashArray(DATA_BINDING_NAME_SUBLIST, list);
	m_flashValueStorage.SetFlashString(DATA_BINDING_NAME_SUBLIST + ".questname", client.WO_PqTitleAt(idx));
}

@wrapMethod(CR4JournalQuestMenu)
function OnEntrySelected(tag : name)
{
	var client : r_MultiplayerClient;
	var mine : CJournalBase;
	var useTag : name;
	var idx : int;

	// Shortcut entries for quests we have pass through to vanilla with the real
	// tag (real description, objectives, highlighting). wrappedMethod is called once.
	useTag = tag;
	client = theGame.r_getMultiplayerClient();
	if(client)
	{
		if(tag == WO_FocusTag())
		{
			mine = WO_FindQuestByKey(client.WO_FocusKey());
			if(!mine)
			{
				currentTag = tag;
				WO_ShowFocusDetails();
				return true;
			}
			useTag = mine.GetUniqueScriptTag();
		}
		else
		{
			idx = WO_PqIndexOf(tag);
			if(idx >= 0 && idx < client.WO_PqCount())
			{
				mine = WO_FindQuestByKey(client.WO_PqKeyAt(idx));
				if(!mine)
				{
					currentTag = tag;
					WO_ShowPartyQuestDetails(idx);
					return true;
				}
				useTag = mine.GetUniqueScriptTag();
			}
		}
	}
	return wrappedMethod(useTag);
}

@wrapMethod(CR4JournalQuestMenu)
function OnTrackQuest(tag : name)
{
	var client : r_MultiplayerClient;
	var mine : CJournalBase;
	var own : CJournalQuest;
	var useTag : name;
	var key : string;
	var title : string;
	var owner : string;
	var idx : int;
	var isParty : bool;

	var res : bool;
	// wrappedMethod may be called only once per wrapper: decide the tag first,
	// call it once at the end.
	useTag = tag;
	client = theGame.r_getMultiplayerClient();
	if(client)
	{
		isParty = false;
		idx = WO_PqIndexOf(tag);
		if(tag == WO_FocusTag())
		{
			isParty = true;
			key = client.WO_FocusKey();
			title = client.WO_FocusTitle();
			owner = client.WO_FocusOwner();
		}
		else if(idx >= 0 && idx < client.WO_PqCount())
		{
			isParty = true;
			key = client.WO_PqKeyAt(idx);
			title = client.WO_PqTitleAt(idx);
			owner = client.WO_PqOwnerAt(idx);
		}

		if(isParty)
		{
			// The leader's Track picks the party focus, whoever owns the quest.
			client.WO_SetPartyFocus(key, title, owner);

			mine = WO_FindQuestByKey(key);
			if(!mine)
			{
				// Not in our journal: follow it on the minimap tracker instead.
				client.WO_SetFollow(key, title, owner);
				PopulateData();   // refresh categories and markers now, not on reopen
				return true;
			}
			useTag = mine.GetUniqueScriptTag();
		}
		else
		{
			own = (CJournalQuest)m_journalManager.GetEntryByTag(tag);
			if(own)
			{
				client.WO_SetPartyFocus(own.baseName, GetLocStringById(own.GetTitleStringId()), client.getUsername());
			}
		}
		client.WO_ClearFollow("tracked a quest of my own");
	}
	res = wrappedMethod(useTag);
	PopulateData();   // refresh categories and markers now, not on reopen
	return res;
}

// Vanilla PopulateData plus the party categories, appended before the list is bound.
@replaceMethod(CR4JournalQuestMenu)
function PopulateData()
{
	var l_questObj				: CScriptedFlashObject;
	var woClient				: r_MultiplayerClient;
	var l_questsFlashArray		: CScriptedFlashArray;
	var i, length				: int;
	var l_quest					: CJournalQuest;
	var l_questIsTracked		: bool;
	var l_questIsSelected		: bool;
	var l_questStatus			: EJournalStatus;
	var l_Tag					: name;
	var questLevel				: int;
	var journalInitData			: W3JournalInitData;

	questCountIncremental = 0;

	// Witcher Online: party rows first, so own entries can be placed by them.
	woClient = theGame.r_getMultiplayerClient();
	if(woClient) woClient.WO_BuildPartyQuestRows();

	journalInitData = (W3JournalInitData)GetMenuInitData();

	l_questsFlashArray = m_flashValueStorage.CreateTempFlashArray();
	length = allQuests.Size();

	for( i = 0; i < length; i+= 1 )
	{
		l_quest = allQuests[i];

		l_questStatus = m_journalManager.GetEntryStatus( l_quest );

		if( l_questStatus != JS_Inactive )
		{
			l_questObj = generateFlashObjectForQuest( l_quest, m_initSelection );
			// Witcher Online: while following a party quest, our journal still "tracks" its
			// last quest (it cannot track nothing); hide that marker.
			if(woClient)
			{
				if(woClient.WO_FollowKey() != "") l_questObj.SetMemberFlashBool( "tracked", false );
			}
			l_questsFlashArray.PushBackFlashObject( l_questObj );
			questCountIncremental += 1;

			l_questIsTracked = ( (m_journalManager.GetTrackedQuest().guid == l_quest.guid) && ( l_questStatus == JS_Active ) );
			l_Tag = l_quest.GetUniqueScriptTag();

			if( l_questIsTracked || l_questIsSelected )
			{
				if(!journalInitData)
					OnEntrySelected(l_Tag);
			}
			if(journalInitData && l_Tag == journalInitData.questTag)
			{
				OnEntrySelected(journalInitData.questTag);
			}
		}
	}

	WO_AppendFocusQuest(l_questsFlashArray);     // Witcher Online: focus quest we do not have ("In progress")
	WO_AppendPartyQuests(l_questsFlashArray);   // Witcher Online: party members' quests

	if( l_questsFlashArray.GetLength() > 0 )
	{
		m_flashValueStorage.SetFlashArray( DATA_BINDING_NAME, l_questsFlashArray );
		m_fxShowSecondaryModulesSFF.InvokeSelfOneArg(FlashArgBool(true));
	}
	else
	{
		m_fxShowSecondaryModulesSFF.InvokeSelfOneArg(FlashArgBool(false));
	}

	m_initSelection = false;
}

// --- shared quests: who else is on them (shortcuts point at our real entries) ---

// The party members who also have quest `key` ("" if none).
@addMethod(r_MultiplayerClient)
public function WO_SharedWith(key : string) : string
{
	var i : int;
	for(i = 0; i < woPqKey.Size(); i += 1)
	{
		if(woPqShared[i] && woPqKey[i] == key) return woPqOwner[i];
	}
	return "";
}

// Shared quests: vanilla description plus who else is on it.
@wrapMethod(CR4JournalQuestMenu)
function UpdateDescription(entryName : name)
{
	var client : r_MultiplayerClient;
	var tq : CJournalQuest;
	var sharers : string;
	var note : string;

	wrappedMethod(entryName);

	client = theGame.r_getMultiplayerClient();
	tq = (CJournalQuest)m_journalManager.GetEntryByTag(entryName);
	if(!client || !tq) return;

	note = "";
	sharers = client.WO_SharedWith(tq.baseName);
	if(sharers != "") note = "Also on this quest: " + sharers + ".";
	if(client.WO_FocusKey() != "" && tq.baseName == client.WO_FocusKey())
	{
		if(note != "") note += "<br>";
		note += "Party focus (set by " + client.WO_FocusLeader() + ").";
	}
	if(note != "")
	{
		m_fxSetText.InvokeSelfOneArg(FlashArgString(note + "<br><br>" + GetDescription(tq)));
	}
}
