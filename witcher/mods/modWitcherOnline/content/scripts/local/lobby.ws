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
// Continue stays single player. In game, the Escape menu offers "Open lobby" (or
// "Close lobby" / "Leave lobby"): a lobby changes gameplay (menus and alt-tab no longer
// pause while others are online), so it is opt-in.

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
	if(!parentMenu.isMainMenu)
	{
		// In game: "Open lobby" right after Resume (the first entry).
		withLobby = m_flashValueStorage.CreateTempFlashArray();
		for(i = 0; i < arr.GetLength(); i += 1)
		{
			withLobby.PushBackFlashObject(arr.GetElementFlashObject(i));
			if(i == 0) withLobby.PushBackFlashObject(WO_LobbyIngameItem());
		}
		return withLobby;
	}
	if(!hasSaveDataToLoad()) return arr;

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

	if(!ignoreInput && !isMainMenu)
	{
		if(menuTag == NameToFlashUInt('WO_LobbyOpen'))
		{
			status = WO_LobbyCmd("host");
			if(StrBeginsWith(status, "ok")) WO_LobbyNotify("Lobby open: friends on your network see it under Lobby in their main menu.");
			else WO_LobbyNotify("Could not open a lobby: " + status);
		}
		else if(menuTag == NameToFlashUInt('WO_LobbyClose') || menuTag == NameToFlashUInt('WO_LobbyLeave'))
		{
			WO_LobbyCmd("leave");
			WO_LobbyNotify("You left the lobby.");
		}
	}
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
	}
	wrappedMethod(actionType, menuTag);
	return true;
}

// In-game (Escape) menu entry: Open lobby / Close lobby / Leave lobby.
@addMethod(IngameMenuStructureCreator)
function WO_LobbyIngameItem() : CScriptedFlashObject
{
	var status : string;

	status = WO_LobbyCmd("status");
	if(StrBeginsWith(status, "host"))
	{
		return WO_LobbyEntry("wo_lobby_close", "Close lobby",
			"Close your lobby. Everyone in it drops out, and your game goes back to single player.",
			NameToFlashUInt('WO_LobbyClose'), IGMActionType_Close);
	}
	if(StrBeginsWith(status, "lobby"))
	{
		return WO_LobbyEntry("wo_lobby_leave", "Leave lobby",
			"Leave this lobby and its party, and keep playing on your own (offline).",
			NameToFlashUInt('WO_LobbyLeave'), IGMActionType_Close);
	}
	return WO_LobbyEntry("wo_lobby_open", "Open lobby",
		"Let friends join your game. Friends on your network find it under Lobby in their main menu; others join with your IP address (console: wojoin <ip>). Joining players are put in your party. While others are in it, menus and alt-tab no longer pause the game.",
		NameToFlashUInt('WO_LobbyOpen'), IGMActionType_Close);
}

// Co-op gameplay rules (menus and alt-tab do not pause, downed instead of dead) apply only
// in a lobby (hosted or joined, not the community server) with at least one other player.
function WO_InLobbyWithOthers() : bool
{
	var client : r_MultiplayerClient;
	var others : array<r_RemotePlayer>;
	var status : string;

	client = theGame.r_getMultiplayerClient();
	if(!client) return false;
	others = client.getGlobalPlayers();
	if(others.Size() == 0) return false;
	status = WO_Lobby("status");
	return StrBeginsWith(status, "host") || StrBeginsWith(status, "lobby");
}

// --- automatic party ---------------------------------------------------------
// Joining a lobby means playing together: join the host's party automatically (the
// host's name comes from its WOINFO reply, see HostRelay.cpp), and leave that party
// again when we leave the lobby. The host leads its own party, so it does nothing.

@addField(r_MultiplayerClient)
var woLobbyPartyNext : float;
@addField(r_MultiplayerClient)
var woLobbyPartyHost : string;       // host whose party we joined automatically
@addField(r_MultiplayerClient)
var woLobbyPartyWhy : string;        // last "cannot join yet" reason (logged once per change)

@addMethod(r_MultiplayerClient)
public function WO_LobbyPartyWait(why : string)
{
	if(why == woLobbyPartyWhy) return;
	woLobbyPartyWhy = why;
	WO_Dbg("Lobby: auto party waiting: " + why);
}

function WO_LobbyStatusHost(status : string) : string
{
	var a : string;
	var b : string;
	var rest : string;

	// "lobby|ip:port|players|host"
	if(!StrSplitFirst(status, "|", a, rest)) return "";
	if(!StrSplitFirst(rest, "|", a, rest)) return "";
	if(!StrSplitFirst(rest, "|", a, b)) return "";
	return b;
}

@addMethod(r_MultiplayerClient)
public function WO_TickLobbyParty()
{
	var now : float;
	var status : string;
	var host : string;

	now = theGame.GetEngineTimeAsSeconds();
	if(now < woLobbyPartyNext) return;
	woLobbyPartyNext = now + 2.0;

	status = WO_Lobby("status");
	if(StrBeginsWith(status, "lobby"))
	{
		host = WO_LobbyStatusHost(status);
		if(host == "")
		{
			WO_LobbyPartyWait("host name unknown (no WOINFO answer yet)");
			return;
		}
		if(host == getUsername()) return;
		if(getInParty() && getJoinedParty() == host) return;
		if(!getGlobalPlayerByUsername(host))   // any region: the host may be elsewhere in the world
		{
			WO_LobbyPartyWait("host '" + host + "' not seen yet");
			return;
		}
		joinParty(host);
		woLobbyPartyHost = host;
		WO_Dbg("Lobby: joined " + host + "'s party automatically");
		return;
	}

	// Left the lobby: leave the party we joined for it.
	if(woLobbyPartyHost != "")
	{
		if(getInParty() && getJoinedParty() == woLobbyPartyHost) leaveParty();
		WO_Dbg("Lobby: left " + woLobbyPartyHost + "'s party (left the lobby)");
		woLobbyPartyHost = "";
	}
}
