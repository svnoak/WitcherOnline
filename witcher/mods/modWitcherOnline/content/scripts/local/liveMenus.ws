// Witcher Online — menus do not pause the world in a lobby with other players.
//
// As in The Division: opening the pause menu, inventory, journal or map leaves your
// character standing in a world that keeps running, so monsters can still hit you and
// partners keep seeing you live. Vanilla pauses through theGame.Pause(reason) in each
// menu's setup; we lift those reasons right after. The Escape menu's pause is applied by
// the engine under the menu's class name ("CR4CommonIngameMenu", found by probing), and
// some other screens (alchemy) follow the same "CR4<MenuName>" rule. The inventory stays
// paused (WO_LiveMenuKeepsPaused).
// Only in a lobby with other players (WO_InLobbyWithOthers, lobby.ws); otherwise vanilla.

function WO_LiveMenusWanted() : bool
{
	return WO_InLobbyWithOthers();
}

// Screens that must stay paused: the ones that render a 3D preview (GUI scene controller).
// The inventory (2026-10-24, both machines) and the bestiary froze the game (main thread
// spins in the engine, 100% of a core) when their pause was lifted; the others share the
// preview. Damage waits there until they close.
function WO_LiveMenuKeepsPaused(menuName : name) : bool
{
	return menuName == 'InventoryMenu' || menuName == 'GlossaryBestiaryMenu'
		|| menuName == 'JournalMonsterHuntingMenu' || menuName == 'PreparationMenu'
		|| menuName == 'TransmogMenu';
}

function WO_PauseState() : string
{
	var s : string;

	s = "paused=" + WO_B(theGame.IsPaused()) + " active=" + WO_B(theGame.IsActivelyPaused());
	if(theGame.IsPausedForReason("menus")) s += " menus";
	if(theGame.IsPausedForReason("IngameMenu")) s += " IngameMenu";
	if(theGame.IsPausedForReason("CommonIngameMenu")) s += " CommonIngameMenu";
	if(theGame.IsPausedForReason("MapMenuNotTraveling")) s += " MapMenuNotTraveling";
	if(theGame.IsPausedForReason("Popup")) s += " Popup";
	if(theGame.IsPausedForReason("MeditationLock")) s += " MeditationLock";
	if(theGame.IsPausedForReason("Constrained")) s += " Constrained(focus)";
	if(theGame.IsPausedForReason("CR4CommonIngameMenu")) s += " CR4CommonIngameMenu";
	return s;
}

function WO_LiveMenuLift(where : string, optional menuName : name)
{
	var before : string;

	if(!WO_LiveMenusWanted()) return;
	before = WO_PauseState();
	theGame.Unpause("menus");
	theGame.Unpause("MapMenuNotTraveling");
	theGame.Unpause("IngameMenu");
	theGame.Unpause("CommonIngameMenu");
	theGame.Unpause("CR4CommonIngameMenu");   // the Escape menu: engine pause under its class name (found 2026-10-24)
	if(menuName != '') theGame.Unpause("CR4" + NameToString(menuName));   // same rule for other screens (alchemy, ...)
	WO_Dbg("LiveMenus: " + where + " before: " + before + " | after: " + WO_PauseState());
}

@wrapMethod(CR4CommonIngameMenu)
function OnConfigUI()
{
	var r : bool;
	r = wrappedMethod();
	WO_LiveMenuLift("CommonIngameMenu.OnConfigUI");
	return r;
}

@wrapMethod(CR4IngameMenu)
function OnConfigUI()
{
	var r : bool;
	r = wrappedMethod();
	if(!isMainMenu) WO_LiveMenuLift("IngameMenu.OnConfigUI");
	return r;
}

@wrapMethod(CR4CommonMenu)
function OnConfigUI()
{
	var r : bool;
	r = wrappedMethod();
	WO_LiveMenuLift("CommonMenu.OnConfigUI");
	return r;
}

@wrapMethod(CR4CommonMenu)
function OnRequestMenu(MenuName : name, MenuState : string)
{
	var r : bool;
	r = wrappedMethod(MenuName, MenuState);
	if(WO_LiveMenuKeepsPaused(MenuName))
	{
		// The common menu lifted "menus" when it opened; put it back for this screen.
		if(WO_LiveMenusWanted())
		{
			theGame.Pause("menus");
			WO_Dbg("LiveMenus: " + NameToString(MenuName) + " stays paused | " + WO_PauseState());
		}
		return r;
	}
	WO_LiveMenuLift("CommonMenu.OnRequestMenu " + NameToString(MenuName));
	return r;
}

@wrapMethod(CR4MapMenu)
function OnConfigUI()
{
	var r : bool;
	r = wrappedMethod();
	WO_LiveMenuLift("MapMenu.OnConfigUI");
	return r;
}

// Every menu screen: the engine pauses some of them under "CR4<MenuName>".
@wrapMethod(CR4MenuBase)
function OnConfigUI()
{
	var r : bool;
	r = wrappedMethod();
	if(WO_LiveMenuKeepsPaused(GetMenuName())) return r;
	WO_LiveMenuLift("MenuBase.OnConfigUI " + NameToString(GetMenuName()), GetMenuName());
	return r;
}
