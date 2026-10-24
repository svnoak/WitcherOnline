// Witcher Online — downed state, revive and respawn (lobby with others only).
//
// In a lobby with other players a lethal hit no longer kills you: you are knocked down
// with 1 HP, cannot act and cannot be hurt. Then:
//   - a partner who stands within 2 m of you for 3 s revives you at 30% health;
//   - after 30 s of bleeding out a 15 s respawn countdown runs (no revive any more),
//     then you stand up next to a partner in your area (or where you are) at 50% health;
//   - if nobody else is left in the lobby, you die the vanilla way (death screen, load).
//     Everyone down is NOT a death: a load resets only that player's world (enemies come
//     back on one side only; seen 2026-10-24), so everyone bleeds out and respawns instead.
// Alone, or outside a lobby, nothing here does anything.
//
// Your own game decides your state: it measures partner ghosts' distance itself, so no
// "I am reviving you" message is needed. Partners learn about it over the event channel
// ("down" / "up", eventChannel.ws) to show a notice, and so nobody counts a downed
// partner as a reviver or a respawn point.
//
// Kills that vanilla never lets the Undying skill save (quest, kill trigger, trap,
// falling) stay real deaths.

@addField(r_MultiplayerClient)
var woDownPhase : int;               // 0 standing, 1 bleeding out (revivable), 2 respawn countdown
@addField(r_MultiplayerClient)
var woDownSince : float;             // engine time the current phase began
@addField(r_MultiplayerClient)
var woDownReviveTime : float;        // seconds a partner has stood next to us
@addField(r_MultiplayerClient)
var woDownLastTick : float;
@addField(r_MultiplayerClient)
var woDownLastNotice : int;          // last countdown second announced
@addField(r_MultiplayerClient)
var woDownAllowDeath : bool;         // set while we kill the player on purpose
@addField(r_MultiplayerClient)
var woDownedNames : array<string>;   // partners who told us they are down
@addField(r_MultiplayerClient)
var woDownRevivingName : string;     // partner we are standing next to (notice only)

function WO_DownBleedOutSeconds() : float  { return 30.0; }
function WO_DownRespawnSeconds() : float   { return 15.0; }
function WO_DownReviveSeconds() : float    { return 3.0; }
function WO_DownReviveRange() : float      { return 2.0; }

function WO_DownNotice(text : string)
{
	GetWitcherPlayer().DisplayHudMessage(text);
}

@addMethod(r_MultiplayerClient)
public function WO_IsDowned() : bool
{
	return woDownPhase > 0;
}

// Called before the damage is applied: should this hit down us instead of killing us?
@addMethod(r_MultiplayerClient)
public function WO_DownShouldCatch(action : W3DamageAction) : bool
{
	var src : string;

	if(woDownAllowDeath) return false;
	if(woDownPhase > 0) return false;   // already down: invulnerable, nothing to catch
	if(action.processedDmg.vitalityDamage < thePlayer.GetStat(BCS_Vitality)) return false;

	src = action.GetBuffSourceName();
	if(src == "Quest" || src == "Kill Trigger" || src == "Trap" || src == "FallingDamage") return false;

	if(!WO_InLobbyWithOthers()) return false;
	return true;
}

@addMethod(r_MultiplayerClient)
public function WO_EnterDowned(action : W3DamageAction)
{
	var attackerName : string;
	var attackerActor : CActor;

	woDownPhase = 1;
	woDownSince = theGame.GetEngineTimeAsSeconds();
	woDownReviveTime = 0;
	woDownLastNotice = -1;

	thePlayer.SetImmortalityMode(AIM_Invulnerable, AIC_Cheat);
	thePlayer.BlockAllActions('WO_Downed', true);
	thePlayer.AddEffectDefault(EET_Knockdown, thePlayer, "WO_Downed");

	attackerName = "?";
	attackerActor = (CActor)action.attacker;
	if(attackerActor) attackerName = attackerActor.GetDisplayName();
	WO_Dbg("Downed: knocked down (hp=" + FloatToStringPrec(thePlayer.GetStat(BCS_Vitality), 0) + " src=" + action.GetBuffSourceName() + " by " + attackerName + ")");
	WO_DownNotice("You are down! A partner can revive you by standing next to you.");
	WO_EventQueue("down", "1");
}

// Back on your feet: revive (30%) or respawn (50%).
@addMethod(r_MultiplayerClient)
public function WO_DownStandUp(healthFraction : float, why : string)
{
	woDownPhase = 0;
	woDownReviveTime = 0;
	thePlayer.BlockAllActions('WO_Downed', false);
	thePlayer.SetImmortalityMode(AIM_None, AIC_Cheat);
	thePlayer.ForceSetStat(BCS_Vitality, thePlayer.GetStatMax(BCS_Vitality) * healthFraction);
	WO_Dbg("Downed: stood up (" + why + ", hp=" + FloatToStringPrec(thePlayer.GetStat(BCS_Vitality), 0) + ")");
	WO_EventQueue("up", StrReplaceAll(why, " ", "~"));   // payloads cannot contain spaces
}

// Real death: nobody is left to help.
@addMethod(r_MultiplayerClient)
public function WO_DownDie(why : string)
{
	WO_Dbg("Downed: dying for real (" + why + ")");
	woDownPhase = 0;
	woDownReviveTime = 0;
	thePlayer.BlockAllActions('WO_Downed', false);
	thePlayer.SetImmortalityMode(AIM_None, AIC_Cheat);
	WO_EventQueue("up", "died");
	woDownAllowDeath = true;
	thePlayer.Kill('WO_Downed', true);
	woDownAllowDeath = false;
}

// A standing partner whose ghost is within revive range, or NULL.
@addMethod(r_MultiplayerClient)
public function WO_DownReviverNear() : r_RemotePlayer
{
	var area : array<r_RemotePlayer>;
	var me : Vector;
	var them : Vector;
	var i : int;

	me = thePlayer.GetWorldPosition();
	area = getPlayers();
	for(i = 0; i < area.Size(); i += 1)
	{
		if(!area[i] || !area[i].ghost) continue;
		if(woDownedNames.Contains(area[i].username)) continue;
		them = area[i].ghost.GetWorldPosition();
		if(VecDistance(me, them) <= WO_DownReviveRange()) return area[i];
	}
	return NULL;
}

// Every gather tick (client.ws).
@addMethod(r_MultiplayerClient)
public function WO_TickDowned()
{
	var now : float;
	var dt : float;
	var left : int;
	var reviver : r_RemotePlayer;

	now = theGame.GetEngineTimeAsSeconds();
	dt = now - woDownLastTick;
	woDownLastTick = now;
	if(dt < 0 || dt > 1.0) dt = 0;   // first tick, or a pause/load in between

	WO_TickDownedPartnerNotice();

	if(woDownPhase == 0) return;

	if(!thePlayer.IsAlive())
	{
		woDownPhase = 0;   // something else killed us (quest, script); nothing to undo
		return;
	}
	if(!WO_InLobbyWithOthers())
	{
		WO_DownDie("nobody else in the lobby");
		return;
	}

	if(woDownPhase == 1)
	{
		reviver = WO_DownReviverNear();
		if(reviver)
		{
			if(woDownReviveTime == 0)
			{
				WO_Dbg("Downed: " + reviver.username + " is reviving");
				WO_DownNotice(reviver.username + " is reviving you...");
			}
			woDownReviveTime += dt;
			if(woDownReviveTime >= WO_DownReviveSeconds())
			{
				WO_DownNotice(reviver.username + " revived you.");
				WO_DownStandUp(0.3, "revived by " + reviver.username);
				return;
			}
		}
		else
		{
			woDownReviveTime = 0;   // they must stay next to you for the whole 3 s
		}

		left = CeilF(WO_DownBleedOutSeconds() - (now - woDownSince));
		if(left <= 0)
		{
			woDownPhase = 2;
			woDownSince = now;
			woDownLastNotice = -1;
			WO_Dbg("Downed: bled out, respawning in " + FloatToStringPrec(WO_DownRespawnSeconds(), 0) + " s");
			WO_DownNotice("You bled out. Respawning next to a partner in " + FloatToStringPrec(WO_DownRespawnSeconds(), 0) + " seconds.");
			return;
		}
		if((left == 20 || left == 10 || left == 5) && left != woDownLastNotice)
		{
			woDownLastNotice = left;
			WO_DownNotice("Bleeding out: " + left + " seconds.");
		}
		return;
	}

	// woDownPhase == 2: respawn countdown
	left = CeilF(WO_DownRespawnSeconds() - (now - woDownSince));
	if(left <= 0)
	{
		WO_DownRespawn();
		return;
	}
	if((left == 10 || left == 5) && left != woDownLastNotice)
	{
		woDownLastNotice = left;
		WO_DownNotice("Respawning in " + left + " seconds.");
	}
}

// Stand up next to a standing partner in our area, or in place if none is here.
@addMethod(r_MultiplayerClient)
public function WO_DownRespawn()
{
	var area : array<r_RemotePlayer>;
	var target : r_RemotePlayer;
	var refused : string;
	var i : int;

	area = getPlayers();
	for(i = 0; i < area.Size(); i += 1)
	{
		if(!area[i] || !area[i].ghost) continue;
		if(woDownedNames.Contains(area[i].username)) continue;
		target = area[i];
		break;
	}

	// Unblock first: travel checks that fast travel is allowed.
	WO_DownStandUp(0.5, "respawned");
	if(target)
	{
		refused = WO_TravelToPlayerNum(target.playerNum, target.pos, true);
		if(refused != "") WO_Dbg("Downed: respawn travel refused: " + refused);
		WO_DownNotice("You respawned next to " + target.username + ".");
	}
	else
	{
		WO_Dbg("Downed: no standing partner in this area, respawned in place");
		WO_DownNotice("You respawned.");
	}
}

// Partner side: notice when we stand next to a downed partner.
@addMethod(r_MultiplayerClient)
public function WO_TickDownedPartnerNotice()
{
	var area : array<r_RemotePlayer>;
	var me : Vector;
	var near : string;
	var i : int;

	if(woDownedNames.Size() == 0)
	{
		woDownRevivingName = "";
		return;
	}

	near = "";
	me = thePlayer.GetWorldPosition();
	area = getPlayers();
	for(i = 0; i < area.Size(); i += 1)
	{
		if(!area[i] || !area[i].ghost) continue;
		if(!woDownedNames.Contains(area[i].username)) continue;
		if(VecDistance(me, area[i].ghost.GetWorldPosition()) <= WO_DownReviveRange()) near = area[i].username;
	}
	if(near != "" && near != woDownRevivingName)
	{
		WO_DownNotice("Reviving " + near + "... stay close.");
	}
	woDownRevivingName = near;
}

// Event channel: "down" / "up" from a partner.
@addMethod(r_MultiplayerClient)
public function WO_OnDownEvent(gp : r_RemotePlayer, seq : int, evType : string, payload : string)
{
	if(evType == "down")
	{
		if(!woDownedNames.Contains(gp.username)) woDownedNames.PushBack(gp.username);
		WO_Dbg("Downed: #" + seq + " " + gp.username + " is down");
		WO_DownNotice(gp.username + " is down! Stand next to them to revive them.");
	}
	else
	{
		woDownedNames.Remove(gp.username);
		WO_Dbg("Downed: #" + seq + " " + gp.username + " is up (" + payload + ")");
		if(StrBeginsWith(payload, "revived")) WO_DownNotice(gp.username + " is back on their feet.");
	}
}

// The lethal hit. Vanilla's own lethal check (the Undying skill) sits in this event.
@wrapMethod(W3PlayerWitcher)
function OnTakeDamage(action : W3DamageAction)
{
	var client : r_MultiplayerClient;
	var caught : bool;
	var r : bool;

	client = theGame.r_getMultiplayerClient();
	caught = false;
	if(client && client.WO_DownShouldCatch(action))
	{
		action.processedDmg.vitalityDamage = MaxF(0, GetStat(BCS_Vitality) - 1);
		caught = true;
	}
	r = wrappedMethod(action);
	if(caught) client.WO_EnterDowned(action);
	return r;
}

// Console test: take a lethal hit (only in a lobby with others; alone it would kill you).
exec function wodown()
{
	if(!WO_InLobbyWithOthers())
	{
		WO_DownNotice("wodown: only in a lobby with other players.");
		return;
	}
	thePlayer.Kill('WO_TestDown', false);
}
