// Witcher Online — which body a player has: Geralt or Ciri (the two the base game can play).
//
// Decides the ghost template, emote variants, seat offsets and party portrait. Sent as the
// only field of UPDATE2 (docs/PROTOCOL.md). 0 must stay Geralt: it is what a sender that
// never sends UPDATE2 (the test bot) gets.

enum EWOPlayerType
{
	WOPT_Geralt,
	WOPT_Ciri
}

function WO_LocalPlayerType() : EWOPlayerType
{
	if(thePlayer && thePlayer.IsCiri()) return WOPT_Ciri;
	return WOPT_Geralt;
}
