#pragma once

#include <string>

// In-game lobby host: a port of the WitcherServer relay core (register by username,
// assign ids, forward MOVE/UPDATE4 on receipt, rebroadcast UPDATE1/2/3 every 100 ms,
// drop players silent for 5 s) running inside the game process, plus LAN discovery.
// Deliberately left out vs the Java server: bans, whitelist, username reservation,
// status page, console. The host's own game joins it as an ordinary client on 127.0.0.1.
namespace wo_host
{
	constexpr unsigned short kDiscoveryPort = 40001;

	// Start relaying on 0.0.0.0:port and announcing "<lobbyName>" on the LAN.
	// Returns "" on success, otherwise a human-readable error.
	std::string Start(unsigned short port, const std::string &lobbyName, const std::string &hostUsername);
	void Stop();
	bool IsRunning();
	unsigned short Port();
	int PlayerCount();

	// LAN discovery listener (any game, host or not). Safe to call more than once.
	void StartDiscovery();
	// Lobbies heard in the last few seconds: "name|ip|port|players|mine;..." (mine: 1 = the one we host)
	std::string ListLobbies();
} // namespace wo_host
