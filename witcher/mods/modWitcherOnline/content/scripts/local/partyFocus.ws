// Witcher Online — party focus quest ("In progress"), quest co-op.
//
// The party leader picks one quest for the whole party by pressing Track on it in
// the quest journal: their own quest, or any party member's quest (partyQuests.ws).
// Every member then sees it in an "In progress" category at the top of the
// journal, and anyone who has that quest gets it tracked automatically. The owner
// tracking it means their objective pin reaches everyone through questShare.ws.
//
// Transport: reliable "focus" event (eventChannel.ws) from the leader only:
//   questKey|questTitle|owner      (text encoded like qlist: WO_QlEnc / WO_QlDec)
// Receivers ignore focus events from anyone but their party leader.

@addField(r_MultiplayerClient)
var woFocusKey : string;
@addField(r_MultiplayerClient)
var woFocusTitle : string;
@addField(r_MultiplayerClient)
var woFocusOwner : string;
@addField(r_MultiplayerClient)
var woFocusLeader : string;

@addMethod(r_MultiplayerClient)
public function WO_PartyLeaderName() : string
{
	if(getInParty() && getJoinedParty() != "" && getJoinedParty() != "none")
	{
		return getJoinedParty();
	}
	return getUsername();
}

@addMethod(r_MultiplayerClient)
public function WO_AmPartyLeader() : bool
{
	var members : array<r_RemotePlayer>;

	members = getPartyMembers();
	if(members.Size() == 0) return false;
	return WO_PartyLeaderName() == getUsername();
}

@addMethod(r_MultiplayerClient)
public function WO_FocusKey() : string
{
	return woFocusKey;
}

@addMethod(r_MultiplayerClient)
public function WO_FocusTitle() : string
{
	return woFocusTitle;
}

@addMethod(r_MultiplayerClient)
public function WO_FocusOwner() : string
{
	return woFocusOwner;
}

@addMethod(r_MultiplayerClient)
public function WO_FocusLeader() : string
{
	return woFocusLeader;
}

// Leader side: set the focus for everyone (including ourselves).
@addMethod(r_MultiplayerClient)
public function WO_SetPartyFocus(key : string, title : string, owner : string)
{
	if(!WO_AmPartyLeader()) return;
	if(key == woFocusKey) return;   // already the focus

	WO_ApplyFocus(key, title, owner, getUsername(), false);
	WO_EventQueue("focus", WO_QlEnc(key) + "|" + WO_QlEnc(title) + "|" + owner);
}

// Store the focus; track it if our journal has the quest. `autoTrack` is false on
// the leader, whose own Track press already tracked it (or it isn't theirs).
@addMethod(r_MultiplayerClient)
public function WO_ApplyFocus(key : string, title : string, owner : string, leader : string, autoTrack : bool)
{
	var mine : CJournalBase;
	var tracked : string;

	woFocusKey = key;
	woFocusTitle = title;
	woFocusOwner = owner;
	woFocusLeader = leader;

	tracked = "not in my journal";
	mine = WO_FindQuestByKey(key);
	if(mine)
	{
		tracked = "in my journal";
		if(autoTrack)
		{
			theGame.GetJournalManager().SetTrackedQuest(mine);
			tracked = "tracked";
		}
		WO_ClearFollow("focus is a quest I have");
	}
	else if(autoTrack)
	{
		tracked = "following (not in my journal)";
		WO_SetFollow(key, title, owner);
	}

	WO_Dbg("PartyFocus: '" + title + "' (" + key + ", " + owner + "'s quest) set by " + leader + " -> " + tracked);
	theGame.GetGuiManager().ShowNotification("Party focus: " + title);
}

// Dispatched by eventChannel.ws for type "focus".
@addMethod(r_MultiplayerClient)
public function WO_OnFocusEvent(gp : r_RemotePlayer, seq : int, payload : string)
{
	var key : string;
	var title : string;
	var owner : string;
	var rest : string;

	if(gp.username != WO_PartyLeaderName())
	{
		WO_Dbg("PartyFocus: ignored focus from " + gp.username + " (leader is " + WO_PartyLeaderName() + ")");
		return;
	}
	if(!StrSplitFirst(payload, "|", key, rest)) return;
	if(!StrSplitFirst(rest, "|", title, owner)) return;

	WO_ApplyFocus(WO_QlDec(key), WO_QlDec(title), owner, gp.username, true);
}

// Dev/test: apply a focus as if the leader sent it (the bot cannot be our leader).
@addMethod(r_MultiplayerClient)
public function WO_FocusTest(key : string, title : string, owner : string)
{
	WO_ApplyFocus(StrReplaceAll(key, "~", " "), StrReplaceAll(title, "~", " "), owner, "test", true);
}

// --- journal: the "In progress" entry ---

function WO_FocusTag() : name
{
	return 'WO_PQFocus';
}

@addMethod(CR4JournalQuestMenu)
function WO_AppendFocusQuest(out arr : CScriptedFlashArray)
{
	var client : r_MultiplayerClient;
	var obj : CScriptedFlashObject;
	var area : name;
	var isFollowed : bool;
	var trackedQ : CJournalQuest;

	client = theGame.r_getMultiplayerClient();
	if(!client || client.WO_FocusKey() == "") return;
	// A shortcut either way: our real entry (if we have the quest) stays in its category.

	theGame.GetCommonMapManager().GetCurrentJournalArea(area);

	obj = m_flashValueStorage.CreateTempFlashObject();
	obj.SetMemberFlashString("title", client.WO_FocusTitle());
	obj.SetMemberFlashString("description", "");
	obj.SetMemberFlashUInt("tag", NameToFlashUInt(WO_FocusTag()));
	obj.SetMemberFlashString("dropDownLabel", "In progress");
	obj.SetMemberFlashUInt("dropDownTag", NameToFlashUInt('WO_PartyFocus'));
	obj.SetMemberFlashBool("dropDownOpened", true);
	obj.SetMemberFlashBool("selected", false);
	obj.SetMemberFlashInt("originalCat", -1);   // before Main Quests (0)
	obj.SetMemberFlashInt("originalId", questCountIncremental);
	obj.SetMemberFlashInt("isStory", 0);
	obj.SetMemberFlashInt("epIndex", 0);
	obj.SetMemberFlashString("iconPath", GetQuestIconByType((eQuestType)0, 0));
	obj.SetMemberFlashBool("isNew", false);
	obj.SetMemberFlashUInt("questWorld", NameToFlashUInt(area));
	obj.SetMemberFlashUInt("curWorld", NameToFlashUInt(area));
	obj.SetMemberFlashInt("status", JS_Active);
	obj.SetMemberFlashString("questArea", "");
	isFollowed = false;
	if(client.WO_FollowKey() == client.WO_FocusKey()) isFollowed = true;
	trackedQ = NULL;
	if(client.WO_FollowKey() == "") trackedQ = theGame.GetJournalManager().GetTrackedQuest();
	if(trackedQ)
	{
		if(trackedQ.baseName == client.WO_FocusKey()) isFollowed = true;
	}
	obj.SetMemberFlashBool("tracked", isFollowed);
	obj.SetMemberFlashString("label", client.WO_FocusTitle());
	obj.SetMemberFlashString("secondLabel", client.WO_FocusOwner());
	obj.SetMemberFlashString("area", "");
	obj.SetMemberFlashString("reqdifficulty", "");
	obj.SetMemberFlashBool("isdeadlydifficulty", false);
	arr.PushBackFlashObject(obj);
	questCountIncremental += 1;
}

@addMethod(CR4JournalQuestMenu)
function WO_ShowFocusDetails()
{
	var client : r_MultiplayerClient;
	var mine : CJournalBase;
	var text : string;
	var i : int;

	client = theGame.r_getMultiplayerClient();
	if(!client || client.WO_FocusKey() == "") return;

	// A party member's quest we do not have: reuse its party entry (their objectives).
	mine = WO_FindQuestByKey(client.WO_FocusKey());
	if(!mine)
	{
		for(i = 0; i < client.WO_PqCount(); i += 1)
		{
			if(client.WO_PqKeyAt(i) == client.WO_FocusKey())
			{
				WO_ShowPartyQuestDetails(i);
				return;
			}
		}
	}

	text = "The party is on this quest (focus set by " + client.WO_FocusLeader() + ", " + client.WO_FocusOwner() + "'s quest).";
	if(mine)
	{
		text += "<br><br>You have it: it is tracked for you.";
	}
	m_fxSetTitle.InvokeSelfOneArg(FlashArgString(client.WO_FocusTitle()));
	m_fxSetText.InvokeSelfOneArg(FlashArgString(text));
	if(mine)
	{
		UpdateObjectives(mine.GetUniqueScriptTag());
	}
}

exec function focustest(key : string, title : string, owner : string)
{
	var client : r_MultiplayerClient;
	client = theGame.r_getMultiplayerClient();
	if(client) client.WO_FocusTest(key, title, owner);
}

// --- following a quest that is not in our journal ---
// The minimap quest tracker (CR4HudModuleQuests) only knows our journal. While we
// follow a party member's quest we do not have, it shows that quest's title and
// active objectives from their quest list instead. Pressing Track on a quest of our own
// in the journal ends following; the game re-tracking a quest by itself does not.

@addField(r_MultiplayerClient)
var woFollowKey : string;
@addField(r_MultiplayerClient)
var woFollowTitle : string;
@addField(r_MultiplayerClient)
var woFollowOwner : string;

@addMethod(r_MultiplayerClient)
public function WO_FollowKey() : string
{
	return woFollowKey;
}

@addMethod(r_MultiplayerClient)
public function WO_FollowTitle() : string
{
	return woFollowTitle;
}

@addMethod(r_MultiplayerClient)
public function WO_SetFollow(key : string, title : string, owner : string)
{
	var ownTracked : CJournalQuest;

	woFollowKey = key;
	woFollowTitle = title;
	woFollowOwner = owner;

	// Gameplay ticks pause while the journal is open, so questShare.ws only notices
	// earlier tracking changes after the menu closes, and would read them as "tracked
	// a quest of my own" and end this follow. Mark the current tracking as seen.
	ownTracked = theGame.GetJournalManager().GetTrackedQuest();
	if(ownTracked) woQsLastKey = ownTracked.baseName;

	WO_Dbg("PartyFocus: following " + owner + "'s quest '" + title + "' (not in my journal)");
	theGame.GetGuiManager().ShowNotification("Following " + owner + "'s quest: " + title);
	WO_RefreshQuestHud();
}

@addMethod(r_MultiplayerClient)
public function WO_ClearFollow(why : string)
{
	if(woFollowKey == "") return;
	WO_Dbg("PartyFocus: stopped following '" + woFollowTitle + "' (" + why + ")");
	woFollowKey = "";
	woFollowTitle = "";
	woFollowOwner = "";
	WO_RefreshQuestHud();
}

// The followed quest's objectives ("status@title#...") from whichever member has it.
@addMethod(r_MultiplayerClient)
public function WO_FollowObjectives() : string
{
	var members : array<r_RemotePlayer>;
	var m : int;
	var q : int;

	members = getPartyMembers();
	for(m = 0; m < members.Size(); m += 1)
	{
		if(!members[m]) continue;
		for(q = 0; q < members[m].WO_QlCount(); q += 1)
		{
			if(members[m].WO_QlKey(q) == woFollowKey) return members[m].WO_QlObjs(q);
		}
	}
	return "-";
}

@addMethod(r_MultiplayerClient)
public function WO_RefreshQuestHud()
{
	var hud : CR4ScriptedHud;
	var module : CR4HudModuleQuests;

	hud = (CR4ScriptedHud)theGame.GetHud();
	if(!hud) return;
	module = (CR4HudModuleQuests)hud.GetHudModule("QuestsModule");
	if(module) module.WO_Refresh();
}

@addMethod(CR4HudModuleQuests)
public function WO_Refresh()
{
	UpdateQuest();
}

// While following: the partner's quest instead of our journal's tracked quest.
@wrapMethod(CR4HudModuleQuests)
function UpdateQuest()
{
	var client : r_MultiplayerClient;
	var list : CScriptedFlashArray;
	var objFlash : CScriptedFlashObject;
	var rest : string;
	var item : string;
	var stStr : string;
	var objTitle : string;
	var shown : int;
	var following : bool;
	var firstObj : bool;

	following = false;
	client = theGame.r_getMultiplayerClient();
	if(client)
	{
		if(client.WO_FollowKey() != "") following = true;
	}

	if(following)
	{
		m_fxSetSystemQuestInfo.InvokeSelfThreeArgs(FlashArgString(client.WO_FollowTitle()), FlashArgInt(client.WO_FollowColor()), FlashArgBool(false));

		list = GetModuleFlashValueStorage().CreateTempFlashArray();
		shown = 0;
		rest = client.WO_FollowObjectives();
		while(rest != "" && rest != "-")
		{
			if(!StrSplitFirst(rest, "#", item, rest))
			{
				item = rest;
				rest = "";
			}
			if(!StrSplitFirst(item, "@", stStr, objTitle)) continue;
			if(StringToInt(stStr, 0) != 1) continue;   // active objectives only, like vanilla

			objFlash = GetModuleFlashValueStorage().CreateTempFlashObject();
			objFlash.SetMemberFlashString("name", WO_QlDec(objTitle));
			firstObj = false;
			if(shown == 0) firstObj = true;
			objFlash.SetMemberFlashBool("isHighlighted", firstObj);
			objFlash.SetMemberFlashBool("isMutuallyExclusive", false);
			objFlash.SetMemberFlashBool("isNew", false);
			list.PushBackFlashObject(objFlash);
			shown += 1;
		}
		GetModuleFlashValueStorage().SetFlashArray("hud.quest.system.objectives", list);
		m_fxShowTrackedQuestSFF.InvokeSelfOneArg(FlashArgBool(true));
		return;
	}

	wrappedMethod();
}

// Title colour for the followed quest, as vanilla GetColorByQuestType: gold for
// main quests, bronze for chapter quests, silver otherwise (an RGB value).
@addMethod(r_MultiplayerClient)
public function WO_FollowColor() : int
{
	var members : array<r_RemotePlayer>;
	var qType : int;
	var m : int;
	var q : int;

	qType = 2;
	members = getPartyMembers();
	for(m = 0; m < members.Size(); m += 1)
	{
		if(!members[m]) continue;
		for(q = 0; q < members[m].WO_QlCount(); q += 1)
		{
			if(members[m].WO_QlKey(q) == woFollowKey) qType = members[m].WO_QlType(q);
		}
	}
	if(qType == 0) return 0xffcc00;
	if(qType == 1) return 0xbb8237;
	return 0xc0c0c0;
}
