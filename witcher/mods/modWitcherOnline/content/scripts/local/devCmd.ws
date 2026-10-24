// Witcher Online — dev command channel (TEST TOOLING ONLY).
//
// Lets the headless test bot drive a real game remotely, so one person can play
// while the bot (or whoever writes botcmd.txt) issues test actions. The bot
// sends {devSeq, devCmd} on UPDATE4 fields 27/28; a real client always sends
// "0 none". Applied once per seq increase, same-party senders only, and only
// while WO_DevCommandsEnabled() is true — set it to false before any release.
//
// Command grammar: verb|arg|arg|... ('|'-separated; the wire has no spaces).
// Verbs are dispatched in WO_RunDevCmd; each reads its own parameters with
// defaults, so new mechanisms are one branch + one line in the bot's help.
//   spawn|<template=wolf>|<count=1>|<distance=4>  spawn hostile NPCs in front of the player
//   dbg|<text>                                    echo to WitcherOnline.log (channel ping)
//   nudgetest|<offX>|<offY>                       one monsterSync nudge step toward player+offset
//   killnearest|<hint>                            kill-sync receive path at the player
//   dmgnearest|<amount=50>|<hint>                 damage-sync receive path at the player
//   aggro|<0-3>                                   shared aggro on party ghosts (sharedAggro.ws)
//   aggroprobe                                    log hostiles' targets/attitudes toward ghosts

function WO_DevCommandsEnabled() : bool
{
	return true;
}

@addField(r_RemotePlayer)
var woDevSeqSeen : bool;

@addField(r_RemotePlayer)
var woDevSeqApplied : int;

// Called from updatePlayerData4 with the sender already resolved (same path as
// kill/damage sync), while the WO_* field accessors are still valid.
@addMethod(r_MultiplayerClient)
public function WO_HandleDevCmd(gp : r_RemotePlayer)
{
	var devSeq : int;
	var devCmd : string;

	if(!gp)
	{
		return;
	}

	devSeq = WO_Int(27);
	devCmd = WO_Str(28);

	// Baseline on first sight so commands issued before we met are not replayed.
	// A sender idling at 0 baselines at 0, so its very first command is applied.
	if(!gp.woDevSeqSeen)
	{
		gp.woDevSeqSeen = true;
		gp.woDevSeqApplied = devSeq;
		return;
	}

	if(devSeq <= 0 || devCmd == "" || devCmd == "none")
	{
		return;
	}

	if(devSeq <= gp.woDevSeqApplied)
	{
		return;
	}
	gp.woDevSeqApplied = devSeq;

	if(!WO_DevCommandsEnabled())
	{
		return;
	}

	if(!WO_SamePartyAs(gp))
	{
		WO_Dbg("DevCmd #" + devSeq + " from " + gp.username + " '" + devCmd + "' -> BLOCKED not same party");
		return;
	}

	WO_Dbg("DevCmd #" + devSeq + " from " + gp.username + ": '" + devCmd + "'");
	WO_RunDevCmd(devCmd);
}

// Splits "verb|a|b|c" into verb + args. Missing args read as "" — use the
// WO_DevArg* helpers with a default for each parameter.
function WO_DevSplit(cmd : string, out verb : string, out args : array<string>)
{
	var left : string;
	var rest : string;

	args.Clear();

	if(!StrSplitFirst(cmd, "|", verb, rest))
	{
		verb = cmd;
		return;
	}

	while(StrSplitFirst(rest, "|", left, rest))
	{
		args.PushBack(left);
	}
	if(rest != "")
	{
		args.PushBack(rest);
	}
}

function WO_DevArgStr(args : array<string>, i : int, fallback : string) : string
{
	if(i < args.Size() && args[i] != "") return args[i];
	return fallback;
}

function WO_DevArgInt(args : array<string>, i : int, fallback : int) : int
{
	if(i < args.Size() && args[i] != "") return StringToInt(args[i], fallback);
	return fallback;
}

function WO_DevArgFloat(args : array<string>, i : int, fallback : float) : float
{
	if(i < args.Size() && args[i] != "") return StringToFloat(args[i], fallback);
	return fallback;
}

// Dispatcher. To add a verb: add a branch here; the bot forwards anything
// typed as `cmd <verb> <args...>` verbatim, so no bot change is needed.
@addMethod(r_MultiplayerClient)
public function WO_RunDevCmd(cmd : string)
{
	var verb : string;
	var args : array<string>;
	var target : Vector;

	WO_DevSplit(cmd, verb, args);

	if(verb == "dbg")
	{
		// dbg|<text>
		WO_Dbg("DevCmd dbg: " + WO_DevArgStr(args, 0, ""));
		theGame.GetGuiManager().ShowNotification("[bot] " + WO_DevArgStr(args, 0, ""));
	}
	else if(verb == "spawn")
	{
		// spawn|<template>|<count=1>|<distance=4>|[immortal]
		WO_DevSpawn(WO_DevArgStr(args, 0, "wolf"), WO_DevArgInt(args, 1, 1), WO_DevArgFloat(args, 2, 4.0), WO_DevArgStr(args, 3, "") == "immortal");
	}
	else if(verb == "nudgetest")
	{
		// nudgetest|<offX=0>|<offY=0>
		if(!thePlayer) return;
		target = thePlayer.GetWorldPosition();
		target.X += WO_DevArgFloat(args, 0, 0);
		target.Y += WO_DevArgFloat(args, 1, 0);
		WO_ResetNudgeClaims();
		WO_RecordMonsterTarget("none", target, 0, 0, true);
	}
	else if(verb == "puppet")
	{
		// puppet|<0/1> — rung-4 monster puppeting on/off (monsterPuppet.ws)
		WO_SetPuppetEnabled(WO_DevArgInt(args, 0, 0) != 0);
	}
	else if(verb == "puppetmode")
	{
		// puppetmode|<0-4> — which forced-tree recipe the puppet uses (see monsterPuppet.ws)
		WO_SetPuppetMode(WO_DevArgInt(args, 0, 0));
	}
	else if(verb == "atkmode")
	{
		// atkmode|<0-3> — which attack recipe the puppet uses when the authority attacks
		WO_SetPuppetAtkMode(WO_DevArgInt(args, 0, 0));
	}
	else if(verb == "evtprobe")
	{
		// evtprobe — log which candidate behaviour events the first puppet / nearest hostile accepts
		WO_PuppetProbeFirst();
	}
	else if(verb == "atktest")
	{
		// atktest — force the current attack recipe on the nearest non-puppeted hostile
		WO_PuppetAttackTest();
	}
	else if(verb == "aggro")
	{
		// aggro|<0-3> — shared aggro on party ghosts (sharedAggro.ws): 0 off, 1 vanilla, 2 split, 3 all
		WO_SetAggroMode(WO_DevArgInt(args, 0, 0));
	}
	else if(verb == "aggroprobe")
	{
		// aggroprobe — log every nearby hostile's target and attitude toward each party ghost
		WO_AggroProbe();
	}
	else if(verb == "focustest")
	{
		// focustest|<questKey>|<title>|<owner> — apply a party focus as if the leader sent it (partyFocus.ws; ~ = space)
		WO_FocusTest(WO_DevArgStr(args, 0, "bot_side_1"), WO_DevArgStr(args, 1, "The~Bot's~Errand"), WO_DevArgStr(args, 2, "AAABot"));
	}
	else if(verb == "lobby")
	{
		// lobby|<host|join|joinlan|leave|list|status>|<args...> (bot: cmd lobby host 40010)
		// The dev channel rides the current server: after host/join the bot must
		// reconnect to the new address to keep driving.
		WO_DevLobby(args);
	}
	else if(verb == "pinmode")
	{
		// pinmode|<0-3> — partner pin style (questShare.ws): 0 waypoint (default), 1-3 quest pins on an entity (do not show), 4-6 on an invisible NPC
		WO_QsSetPinMode(WO_DevArgInt(args, 0, 0));
	}
	else if(verb == "trackpartner")
	{
		// trackpartner — track the quest the partner tracks, if our journal has it (questShare.ws)
		WO_TrackPartnerQuest();
	}
	else if(verb == "killnearest")
	{
		// killnearest|<hint=""> — through the kill-sync receive path at the player
		if(!thePlayer) return;
		WO_ApplySyncedKill(thePlayer.GetWorldPosition(), WO_DevArgStr(args, 0, ""));
	}
	else if(verb == "dmgnearest")
	{
		// dmgnearest|<amount=50>|<hint=""> — through the damage-sync receive path
		if(!thePlayer) return;
		WO_ApplySyncedDamage(thePlayer.GetWorldPosition(), WO_DevArgStr(args, 1, ""), WO_DevArgFloat(args, 0, 50));
	}
	else
	{
		WO_Dbg("DevCmd: unknown verb '" + verb + "' (" + args.Size() + " args)");
	}
}

// Mirrors the vanilla console `spawn` (game/temp.ws): resolve the template by
// alias, then by monsters\<name>.w2ent, then monsters\<name>_lvl1.w2ent; place
// <count> copies ~<distance> m in front of the camera, snapped to the ground,
// and force them hostile to the player.
@addMethod(r_MultiplayerClient)
public function WO_DevSpawn(templateName : string, count : int, distance : float, optional immortal : bool)
{
	var template : CEntityTemplate;
	var ent : CEntity;
	var actor : CActor;
	var pos : Vector;
	var playerPos : Vector;
	var cameraDir : Vector;
	var posFin : Vector;
	var posTemp : Vector;
	var normal : Vector;
	var rot : EulerAngles;
	var resourcePath : string;
	var i : int;
	var spawned : int;

	if(!thePlayer)
	{
		return;
	}

	if(count < 1) count = 1;
	if(count > 10) count = 10;
	if(distance <= 0) distance = 4;

	// A literal cannot end in a backslash (it escapes the quote), so the name
	// is substituted into the middle of a full path instead. (No string->name
	// conversion exists in script, so the vanilla alias lookup is skipped.)
	resourcePath = StrReplace("characters\npc_entities\monsters\TEMPLATE.w2ent", "TEMPLATE", templateName);
	template = (CEntityTemplate)LoadResource(resourcePath, true);
	if(!template)
	{
		resourcePath = StrReplace("characters\npc_entities\monsters\TEMPLATE_lvl1.w2ent", "TEMPLATE", templateName);
		template = (CEntityTemplate)LoadResource(resourcePath, true);
	}
	if(!template)
	{
		WO_Dbg("DevSpawn: no template for '" + templateName + "' (tried monsters/" + templateName + ".w2ent and _lvl1)");
		theGame.GetGuiManager().ShowNotification("[bot] spawn failed: " + templateName);
		return;
	}

	rot = thePlayer.GetWorldRotation();
	rot.Yaw += 180;

	cameraDir = theCamera.GetCameraDirection();
	cameraDir.X *= distance;
	cameraDir.Y *= distance;

	playerPos = thePlayer.GetWorldPosition();
	pos = playerPos + cameraDir;
	pos.Z = playerPos.Z;

	for(i = 0; i < count; i += 1)
	{
		posFin = pos;
		posFin.X += (RandF() - 0.5) * 2.0 * count;
		posFin.Y += (RandF() - 0.5) * 2.0 * count;

		if(theGame.GetWorld().StaticTrace(posFin + Vector(0, 0, 5), posFin - Vector(0, 0, 5), posTemp, normal))
		{
			posFin = posTemp;
		}

		ent = theGame.CreateEntity(template, posFin, rot);
		actor = (CActor)ent;
		if(actor)
		{
			actor.SetTemporaryAttitudeGroup('hostile_to_player', AGP_Default);
			// Test dummy: keeps attacking but cannot die (live-menu and downed tests).
			if(immortal) actor.SetImmortalityMode(AIM_Immortal, AIC_Default);
			spawned += 1;
		}
	}

	WO_Dbg("DevSpawn: '" + templateName + "' x" + count + " at " + FloatToStringPrec(distance, 0) + "m -> " + spawned + " actors (" + resourcePath + ")" + WO_DevImmortalTag(immortal));
	theGame.GetGuiManager().ShowNotification("[bot] spawned " + spawned + " x " + templateName);
}

function WO_DevImmortalTag(immortal : bool) : string
{
	if(immortal) return " immortal";
	return "";
}
