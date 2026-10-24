// Lobbies: host a game from inside the game, join one by address or from the LAN list.
// The relay and LAN discovery live in WitcherOnlineClient.asi (HostRelay.cpp); script only
// sends commands through the WO_Lobby native and shows the answers.
//   host [port]  join <ip> [port]  joinlan <index>  leave  list  status

import function WO_Lobby(command : string) : string;

function WO_LobbyCmd(command : string) : string
{
	var answer : string;

	answer = WO_Lobby(command);
	WO_Dbg("Lobby: " + command + " -> " + answer);
	return answer;
}

// "name|ip|port|players;..." -> readable lines for a notification.
function WO_LobbyListText(list : string) : string
{
	var rest : string;
	var item : string;
	var lobbyName : string;
	var addr : string;
	var portStr : string;
	var players : string;
	var mine : string;
	var tail : string;
	var text : string;
	var i : int;

	if(list == "") return "No lobbies found on your network.";
	text = "";
	rest = list;
	i = 0;
	while(rest != "")
	{
		if(!StrSplitFirst(rest, ";", item, rest))
		{
			item = rest;
			rest = "";
		}
		if(!StrSplitFirst(item, "|", lobbyName, tail)) continue;
		if(!StrSplitFirst(tail, "|", addr, tail)) continue;
		if(!StrSplitFirst(tail, "|", portStr, tail)) continue;
		mine = "0";
		if(!StrSplitFirst(tail, "|", players, mine)) players = tail;
		if(text != "") text += "<br>";
		if(mine == "1") lobbyName = "Your lobby: " + lobbyName;
		text += "" + i + ": " + lobbyName + " (" + players + " players) " + addr + ":" + portStr;
		i += 1;
	}
	return text;
}

function WO_LobbyNotify(text : string)
{
	theGame.GetGuiManager().ShowNotification(text);
}

exec function wohost()
{
	WO_LobbyNotify(WO_LobbyCmd("host"));
}

exec function wohostport(port : int)
{
	WO_LobbyNotify(WO_LobbyCmd("host " + port));
}

exec function wojoin(address : string)
{
	WO_LobbyNotify(WO_LobbyCmd("join " + address));
}

exec function wojoinport(address : string, port : int)
{
	WO_LobbyNotify(WO_LobbyCmd("join " + address + " " + port));
}

exec function wolobbies()
{
	WO_LobbyNotify(WO_LobbyListText(WO_LobbyCmd("list")));
}

exec function wojoinlan(index : int)
{
	WO_LobbyCmd("list");
	WO_LobbyNotify(WO_LobbyCmd("joinlan " + index));
}

exec function woleave()
{
	WO_LobbyNotify(WO_LobbyCmd("leave"));
}

exec function wostatus()
{
	WO_LobbyNotify(WO_LobbyCmd("status"));
}

// Dev channel verb "lobby": args are the words of the lobby command.
@addMethod(r_MultiplayerClient)
public function WO_DevLobby(args : array<string>)
{
	var command : string;
	var i : int;

	command = "";
	for(i = 0; i < args.Size(); i += 1)
	{
		if(command != "") command += " ";
		command += args[i];
	}
	if(command == "") command = "status";

	if(command == "list")
	{
		WO_LobbyNotify(WO_LobbyListText(WO_LobbyCmd("list")));
		return;
	}
	WO_LobbyNotify(WO_LobbyCmd(command));
}

// --- main menu ---------------------------------------------------------------
// "Lobby" (main menu only) lists the lobbies found on the LAN:
//   Host a lobby                 open a lobby in this game, then continue the last save
//   Join <name> (<n> players)    join that lobby, then continue the last save
//   Refresh                      rebuild the menu with a fresh list
// "Continue" also opens a lobby, unless we have just joined someone else's.

function WO_LobbyMaxListed() : int
{
	return 8;
}

function WO_LobbyJoinTag(i : int) : int
{
	switch(i)
	{
		case 0: return NameToFlashUInt('WO_LobbyJoin0');
		case 1: return NameToFlashUInt('WO_LobbyJoin1');
		case 2: return NameToFlashUInt('WO_LobbyJoin2');
		case 3: return NameToFlashUInt('WO_LobbyJoin3');
		case 4: return NameToFlashUInt('WO_LobbyJoin4');
		case 5: return NameToFlashUInt('WO_LobbyJoin5');
		case 6: return NameToFlashUInt('WO_LobbyJoin6');
	}
	return NameToFlashUInt('WO_LobbyJoin7');
}

function WO_LobbyJoinIndex(tag : int) : int
{
	var i : int;
	for(i = 0; i < WO_LobbyMaxListed(); i += 1)
	{
		if(WO_LobbyJoinTag(i) == tag) return i;
	}
	return -1;
}

@addMethod(IngameMenuStructureCreator)
function WO_LobbyEntry(id : string, label : string, description : string, tag : int, type : int) : CScriptedFlashObject
{
	var obj : CScriptedFlashObject;

	obj = CreateMenuItem(id, id, tag, type, true);
	obj.SetMemberFlashString("label", label);
	obj.SetMemberFlashString("listTitle", label);
	obj.SetMemberFlashString("description", description);
	return obj;
}

@addMethod(IngameMenuStructureCreator)
function WO_LobbyMenuItem() : CScriptedFlashObject
{
	var holder : CScriptedFlashObject;
	var children : CScriptedFlashArray;
	var list : string;
	var rest : string;
	var item : string;
	var lobbyName : string;
	var addr : string;
	var portStr : string;
	var players : string;
	var mine : string;
	var tail : string;
	var leafType : int;
	var i : int;

	// Leaves use the Continue action type: Flash treats them as plain buttons that
	// report OnItemActivated, and our wrapper acts before the save loads.
	leafType = IGMActionType_LoadLastSave;
	children = m_flashValueStorage.CreateTempFlashArray();

	children.PushBackFlashObject(WO_LobbyEntry("wo_lobby_host", "Host a lobby",
		"Open a lobby in your game and continue your last save. Friends on your network see it here; others join with your IP address.",
		NameToFlashUInt('WO_LobbyHost'), leafType));

	list = WO_LobbyCmd("list");
	rest = list;
	i = 0;
	while(rest != "" && i < WO_LobbyMaxListed())
	{
		if(!StrSplitFirst(rest, ";", item, rest))
		{
			item = rest;
			rest = "";
		}
		if(!StrSplitFirst(item, "|", lobbyName, tail)) continue;
		if(!StrSplitFirst(tail, "|", addr, tail)) continue;
		if(!StrSplitFirst(tail, "|", portStr, tail)) continue;
		mine = "0";
		if(!StrSplitFirst(tail, "|", players, mine)) players = tail;
		if(mine == "1")
		{
			children.PushBackFlashObject(WO_LobbyEntry("wo_lobby_join" + i,
				"Your lobby (" + players + ")",
				"You are hosting this lobby on port " + portStr + ". Continue your last save in it.",
				WO_LobbyJoinTag(i), leafType));
		}
		else
		{
			children.PushBackFlashObject(WO_LobbyEntry("wo_lobby_join" + i,
				"Join " + lobbyName + " (" + players + ")",
				"Join this lobby at " + addr + ":" + portStr + " and continue your last save. You keep your own save and quests.",
				WO_LobbyJoinTag(i), leafType));
		}
		i += 1;
	}
	if(i == 0)
	{
		children.PushBackFlashObject(WO_LobbyEntry("wo_lobby_none", "No lobbies found yet",
			"No lobby answered on your network. Choose Refresh to look again.",
			NameToFlashUInt('WO_LobbyRefresh'), leafType));
	}
	children.PushBackFlashObject(WO_LobbyEntry("wo_lobby_refresh", "Refresh",
		"Look for lobbies on your network again.", NameToFlashUInt('WO_LobbyRefresh'), leafType));

	holder = CreateMenuItem("wo_lobby", "wo_lobby", NameToFlashUInt('WO_Lobby'), IGMActionType_MenuHolder, false);
	holder.SetMemberFlashString("label", "Lobby");
	holder.SetMemberFlashString("listTitle", "Lobby");
	holder.SetMemberFlashArray("subElements", children);
	return holder;
}

@wrapMethod(IngameMenuStructureCreator)
function PopulateMenuData() : CScriptedFlashArray
{
	var arr : CScriptedFlashArray;
	var withLobby : CScriptedFlashArray;
	var i : int;

	arr = wrappedMethod();
	if(!parentMenu.isMainMenu || !hasSaveDataToLoad()) return arr;

	// Insert "Lobby" right after "Continue" (the first entry).
	withLobby = m_flashValueStorage.CreateTempFlashArray();
	for(i = 0; i < arr.GetLength(); i += 1)
	{
		withLobby.PushBackFlashObject(arr.GetElementFlashObject(i));
		if(i == 0) withLobby.PushBackFlashObject(WO_LobbyMenuItem());
	}
	if(arr.GetLength() == 0) withLobby.PushBackFlashObject(WO_LobbyMenuItem());
	return withLobby;
}

@wrapMethod(CR4IngameMenu)
function OnItemActivated(actionType : int, menuTag : int)
{
	var joinIndex : int;
	var status : string;

	if(!ignoreInput && isMainMenu)
	{
		if(menuTag == NameToFlashUInt('WO_LobbyRefresh'))
		{
			ReopenMenu();
			return true;
		}
		joinIndex = WO_LobbyJoinIndex(menuTag);
		if(joinIndex >= 0)
		{
			WO_LobbyCmd("list");
			if(StrBeginsWith(WO_LobbyCmd("joinlan " + joinIndex), "error"))
			{
				ReopenMenu();
				return true;
			}
		}
		else if(menuTag == NameToFlashUInt('WO_LobbyHost'))
		{
			WO_LobbyCmd("host");
		}
		else if(menuTag == NameToFlashUInt('Continue'))
		{
			// Continue opens a lobby, unless we just joined someone else's.
			status = WO_LobbyCmd("status");
			if(!StrBeginsWith(status, "lobby")) WO_LobbyCmd("host");
		}
	}
	wrappedMethod(actionType, menuTag);
	return true;
}
