// Witcher Online — reliable event channel (UPDATE4 fields 29-33).
//
// One-off events (a relayed hit today; quest updates, XP and loot later) must not
// be lost. The plain seq fields (kill, damage, dev) keep only the latest value:
// a second event before the first is forwarded, or one lost UDP packet followed
// by a newer event, silently drops the first.
//
// Here each game keeps a queue and sends only its oldest unacknowledged event,
// repeating it in every UPDATE4 until every present party member has acked it.
// Receivers ack in their own UPDATE4 (field 33: "sender:epoch:seq/..."), apply each
// seq exactly once and in order. `epoch` is random per game launch, so a restarted
// sender (seq back to 1) is recognised instead of being ignored as old.
//
// Delivery is given up after 5 s (the member left, or the area changed) and logged.
// Throughput is one event per ack round trip (~100 ms between two games).
//
// Wire (no spaces anywhere; payload fields are '|'-separated by convention):
//   29 evEpoch   int    sender's launch id
//   30 evSeq     int    seq of the event in this packet; 0 = none
//   31 evType    str    "hit", ... ; "none"
//   32 evPayload str    type-specific; "none"
//   33 evAck     str    "name:epoch:seq/name:epoch:seq" = highest seq applied per sender; "none"
//
// Types: focus, qlist, quest (partyFocus/partyQuests), hit (hitRelay), down, up (downed.ws).
//
// Adding an event type: WO_EventQueue("mytype", payload) on the sender, one branch
// in WO_DispatchEvent on the receiver.

@addField(r_MultiplayerClient)
var woEvEpoch : int;
@addField(r_MultiplayerClient)
var woEvNextSeq : int;
@addField(r_MultiplayerClient)
var woEvQSeq : array<int>;
@addField(r_MultiplayerClient)
var woEvQType : array<string>;
@addField(r_MultiplayerClient)
var woEvQPayload : array<string>;
@addField(r_MultiplayerClient)
var woEvQFirstSent : array<float>;   // 0 until first sent

@addField(r_RemotePlayer)
var woEvSeen : bool;
@addField(r_RemotePlayer)
var woEvEpochSeen : int;
@addField(r_RemotePlayer)
var woEvLastApplied : int;           // highest seq applied from this sender
@addField(r_RemotePlayer)
var woEvAckedOurs : int;             // highest of OUR seqs this member has acked

@addMethod(r_MultiplayerClient)
public function WO_EventEpoch() : int
{
	if(woEvEpoch <= 0)
	{
		woEvEpoch = 1 + RandRange(999999);
	}
	return woEvEpoch;
}

// Queue an event for every party member. Returns its seq.
@addMethod(r_MultiplayerClient)
public function WO_EventQueue(evType : string, payload : string) : int
{
	if(woEvQSeq.Size() >= 32)
	{
		WO_Dbg("Event: queue full, dropping oldest #" + woEvQSeq[0] + " " + woEvQType[0]);
		WO_EventPopHead();
	}

	woEvNextSeq += 1;
	woEvQSeq.PushBack(woEvNextSeq);
	woEvQType.PushBack(evType);
	if(payload == "") payload = "none";
	woEvQPayload.PushBack(payload);
	woEvQFirstSent.PushBack(0);
	return woEvNextSeq;
}

@addMethod(r_MultiplayerClient)
public function WO_EventPopHead()
{
	woEvQSeq.Erase(0);
	woEvQType.Erase(0);
	woEvQPayload.Erase(0);
	woEvQFirstSent.Erase(0);
}

// Drop the head once every present party member acked it, or after 5 s.
@addMethod(r_MultiplayerClient)
public function WO_EventAdvance()
{
	var members : array<r_RemotePlayer>;
	var now : float;
	var present : int;
	var pending : int;
	var i : int;

	now = theGame.GetEngineTimeAsSeconds();

	while(woEvQSeq.Size() > 0)
	{
		if(woEvQFirstSent[0] <= 0)
		{
			return;   // not sent yet
		}

		members = getPartyMembers();
		present = 0;
		pending = 0;
		for(i = 0; i < members.Size(); i += 1)
		{
			if(!members[i]) continue;
			if(now - members[i].lastUpdate > 3.0) continue;   // gone quiet: not waiting for them
			present += 1;
			if(members[i].woEvAckedOurs < woEvQSeq[0]) pending += 1;
		}

		if(present > 0 && pending == 0)
		{
			WO_EventPopHead();
			continue;
		}

		if(present == 0 || now - woEvQFirstSent[0] > 5.0)
		{
			WO_Dbg("Event: #" + woEvQSeq[0] + " " + woEvQType[0] + " given up (present=" + present + " pending=" + pending + ")");
			WO_EventPopHead();
			continue;
		}
		return;
	}
}

// Appended to UPDATE4 after the dev fields: "epoch seq type payload ack" (no leading space).
@addMethod(r_MultiplayerClient)
public function WO_GatherEvents() : string
{
	var s : string;

	WO_EventAdvance();

	s = "" + WO_EventEpoch() + " ";
	if(woEvQSeq.Size() > 0)
	{
		if(woEvQFirstSent[0] <= 0) woEvQFirstSent[0] = theGame.GetEngineTimeAsSeconds();
		s += "" + woEvQSeq[0] + " " + woEvQType[0] + " " + woEvQPayload[0] + " ";
	}
	else
	{
		s += "0 none none ";
	}
	s += WO_EventAckString();
	return s;
}

@addMethod(r_MultiplayerClient)
public function WO_EventAckString() : string
{
	var members : array<r_RemotePlayer>;
	var s : string;
	var i : int;

	s = "";
	members = getPartyMembers();
	for(i = 0; i < members.Size(); i += 1)
	{
		if(!members[i] || !members[i].woEvSeen) continue;
		if(s != "") s += "/";
		s += members[i].username + ":" + members[i].woEvEpochSeen + ":" + members[i].woEvLastApplied;
	}
	if(s == "") return "none";
	return s;
}

// Called from updatePlayerData4 with the sender resolved (fields 29-33 valid).
@addMethod(r_MultiplayerClient)
public function WO_HandleEvents(gp : r_RemotePlayer)
{
	var epoch : int;
	var seq : int;
	var evType : string;
	var payload : string;

	if(!gp) return;

	epoch = WO_Int(29);
	seq = WO_Int(30);
	evType = WO_Str(31);
	payload = WO_Str(32);

	WO_EventReadAcks(gp, WO_Str(33));

	if(epoch <= 0) return;

	// First sight, or the sender restarted: start from the event in hand. Senders
	// only keep events for 5 s, so it is recent enough to apply.
	if(!gp.woEvSeen || gp.woEvEpochSeen != epoch)
	{
		if(gp.woEvSeen)
		{
			WO_Dbg("Event: " + gp.username + " restarted (epoch " + gp.woEvEpochSeen + " -> " + epoch + ")");
		}
		gp.woEvSeen = true;
		gp.woEvEpochSeen = epoch;
		gp.woEvLastApplied = 0;
		if(seq > 0) gp.woEvLastApplied = seq - 1;
	}

	if(seq <= 0 || seq <= gp.woEvLastApplied)
	{
		return;   // nothing new (the sender repeats until we ack)
	}

	if(seq > gp.woEvLastApplied + 1)
	{
		WO_Dbg("Event: gap from " + gp.username + " (" + gp.woEvLastApplied + " -> " + seq + "), sender gave up on some");
	}
	gp.woEvLastApplied = seq;

	if(!WO_SamePartyAs(gp))
	{
		WO_Dbg("Event: #" + seq + " " + evType + " from " + gp.username + " -> BLOCKED not same party");
		return;
	}

	WO_DispatchEvent(gp, seq, evType, payload);
}

// Find our own entry ("myname:myepoch:seq") in a member's ack list.
@addMethod(r_MultiplayerClient)
public function WO_EventReadAcks(gp : r_RemotePlayer, ackStr : string)
{
	var rest : string;
	var ackItem : string;
	var who : string;
	var tail : string;
	var epochStr : string;
	var seqStr : string;
	var seq : int;

	if(ackStr == "" || ackStr == "none") return;

	rest = ackStr;
	while(rest != "")
	{
		if(!StrSplitFirst(rest, "/", ackItem, rest))
		{
			ackItem = rest;
			rest = "";
		}
		if(!StrSplitFirst(ackItem, ":", who, tail)) continue;
		if(who != getUsername()) continue;
		if(!StrSplitFirst(tail, ":", epochStr, seqStr)) continue;
		if(StringToInt(epochStr, -1) != WO_EventEpoch()) continue;   // ack for a previous launch of ours
		seq = StringToInt(seqStr, 0);
		if(seq > gp.woEvAckedOurs) gp.woEvAckedOurs = seq;
	}
}

@addMethod(r_MultiplayerClient)
public function WO_DispatchEvent(gp : r_RemotePlayer, seq : int, evType : string, payload : string)
{
	if(evType == "focus")
	{
		WO_OnFocusEvent(gp, seq, payload);
	}
	else if(evType == "qlist")
	{
		WO_OnQuestListEvent(gp, seq, payload);
	}
	else if(evType == "quest")
	{
		WO_OnQuestEvent(gp, seq, payload);
	}
	else if(evType == "hit")
	{
		WO_OnHitEvent(gp, seq, payload);
	}
	else if(evType == "cleared" || evType == "killed")
	{
		WO_OnClearedEvent(gp, evType, payload);
	}
	else if(evType == "need")
	{
		WO_OnNeedEvent(gp, payload);
	}
	else if(evType == "copy")
	{
		WO_OnCopyEvent(gp, payload);
	}
	else if(evType == "down" || evType == "up")
	{
		WO_OnDownEvent(gp, seq, evType, payload);
	}
	else
	{
		WO_Dbg("Event: #" + seq + " unknown type '" + evType + "' from " + gp.username);
	}
}
