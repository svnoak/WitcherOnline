#define ASIO_STANDALONE
#include <asio.hpp>

#include "HostRelay.h"
#include "NativeBridge.h"

#include <atomic>
#include <chrono>
#include <map>
#include <mutex>
#include <sstream>
#include <thread>
#include <vector>

namespace wo_host
{
	using Clock = std::chrono::steady_clock;
	using udp = asio::ip::udp;

	static constexpr auto kPlayerTimeout = std::chrono::seconds(5);
	static constexpr auto kSnapshotInterval = std::chrono::milliseconds(100);
	static constexpr auto kBeaconInterval = std::chrono::seconds(1);
	static constexpr auto kLobbyExpiry = std::chrono::seconds(4);
	static const char *kBeaconTag = "WOLOBBY";
	static const char *kBeaconVersion = "1";

	// ---------------------------------------------------------------- relay

	struct Session
	{
		int id = 0;
		std::string username; // as sent (usernames are [A-Za-z0-9_], escaping is a no-op)
		udp::endpoint endpoint;
		Clock::time_point lastSeen;
		// Raw, still-escaped field text after the header ("f1\tf2\t..."), last value wins.
		std::string update1A, update1B, update2A, update2B, update3;
	};

	static asio::io_context g_io;
	static std::mutex g_mutex; // guards everything below
	static std::unique_ptr<udp::socket> g_socket;
	static std::map<std::string, Session> g_sessions; // key: lower-case username
	static int g_nextId = 1;
	static unsigned short g_port = 0;
	static std::string g_lobbyName;
	static std::string g_hostUsername; // answered to "WOINFO" so joiners can join the host's party
	static std::atomic<bool> g_running{false};
	static std::atomic<int> g_generation{0}; // bumps on every Start, retires old threads

	static std::string Lower(const std::string &s)
	{
		std::string out = s;
		for (char &c : out)
			c = static_cast<char>(tolower(static_cast<unsigned char>(c)));
		return out;
	}

	static bool ParseInt(const std::string &s, int &out)
	{
		if (s.empty())
			return false;
		size_t i = (s[0] == '-') ? 1 : 0;
		if (i == s.size())
			return false;
		for (; i < s.size(); ++i)
			if (s[i] < '0' || s[i] > '9')
				return false;
		try
		{
			out = std::stoi(s);
		}
		catch (...)
		{
			return false;
		}
		return true;
	}

	static bool IsUpdateOpcode(const std::string &op)
	{
		return op == "MOVE" || op == "UPDATE1A" || op == "UPDATE1B" || op == "UPDATE2A" || op == "UPDATE2B" || op == "UPDATE3" || op == "UPDATE4";
	}

	static std::string Packet(const std::string &op, const Session &s, const std::string &fields)
	{
		return op + "\t" + std::to_string(s.id) + "\t" + s.username + "\t" + fields;
	}

	// Caller holds g_mutex.
	static void SendToAll(const std::string &packet)
	{
		if (!g_socket)
			return;
		for (auto &kv : g_sessions)
		{
			asio::error_code ec;
			g_socket->send_to(asio::buffer(packet), kv.second.endpoint, 0, ec);
		}
	}

	static void SendTo(const udp::endpoint &to, const std::string &text)
	{
		if (!g_socket)
			return;
		asio::error_code ec;
		g_socket->send_to(asio::buffer(text), to, 0, ec);
	}

	static int IdOwner(int id, const std::string &exceptKey)
	{
		for (auto &kv : g_sessions)
			if (kv.second.id == id && kv.first != exceptKey)
				return 1;
		return 0;
	}

	// Caller holds g_mutex.
	static void HandlePacket(const std::string &msg, const udp::endpoint &from)
	{
		// "WOINFO": a joining game asks who hosts this lobby (auto party).
		if (msg == "WOINFO")
		{
			SendTo(from, std::string("WOINFO\t") + g_hostUsername);
			return;
		}

		// header: OPCODE \t [id \t] username \t fields...
		size_t p1 = msg.find('\t');
		if (p1 == std::string::npos)
			return;
		std::string op = msg.substr(0, p1);
		if (!IsUpdateOpcode(op))
			return;

		size_t p2 = msg.find('\t', p1 + 1);
		std::string second = msg.substr(p1 + 1, p2 == std::string::npos ? std::string::npos : p2 - p1 - 1);
		int requestedId = 0;
		std::string username;
		std::string fields;

		int asInt = 0;
		if (p2 != std::string::npos && ParseInt(second, asInt))
		{
			requestedId = asInt;
			size_t p3 = msg.find('\t', p2 + 1);
			username = msg.substr(p2 + 1, p3 == std::string::npos ? std::string::npos : p3 - p2 - 1);
			fields = p3 == std::string::npos ? std::string() : msg.substr(p3 + 1);
		}
		else
		{
			username = second;
			fields = p2 == std::string::npos ? std::string() : msg.substr(p2 + 1);
		}

		if (username.empty())
		{
			SendTo(from, "ERROR\tINVALID_USERNAME");
			return;
		}

		const std::string key = Lower(username);
		const auto now = Clock::now();
		auto it = g_sessions.find(key);

		if (it != g_sessions.end())
		{
			Session &s = it->second;
			if (s.endpoint != from)
			{
				const bool sameIp = s.endpoint.address() == from.address();
				const bool expired = (now - s.lastSeen) > kPlayerTimeout;
				if (sameIp || expired)
				{
					wo_native::DebugLog("host: " + username + " moved to " + from.address().to_string() + ":" + std::to_string(from.port()));
					s.endpoint = from;
				}
				else
				{
					SendTo(from, "ERROR\tUSERNAME_TAKEN");
					return;
				}
			}
		}
		else
		{
			Session s;
			if (requestedId > 0 && !IdOwner(requestedId, key))
			{
				s.id = requestedId;
				if (g_nextId <= requestedId)
					g_nextId = requestedId + 1;
			}
			else
			{
				while (IdOwner(g_nextId, key))
					++g_nextId;
				s.id = g_nextId++;
			}
			s.username = username;
			s.endpoint = from;
			it = g_sessions.emplace(key, s).first;
			wo_native::DebugLog("host: " + username + " joined as id " + std::to_string(s.id) + " from " + from.address().to_string() + ":" + std::to_string(from.port()) + " (" + std::to_string(g_sessions.size()) + " players)");
		}

		Session &s = it->second;
		s.lastSeen = now;

		if (op == "MOVE")
		{
			// The Java server requires at least 8 fields for MOVE.
			size_t tabs = 0;
			for (char c : fields)
				if (c == '\t')
					++tabs;
			if (fields.empty() || tabs + 1 < 8)
				return;
			SendToAll(Packet(op, s, fields));
		}
		else if (op == "UPDATE4")
		{
			// Forwarded on receipt: it carries seq-numbered events (see ARCHITECTURE.md).
			if (!fields.empty())
				SendToAll(Packet(op, s, fields));
		}
		else if (op == "UPDATE1A")
			s.update1A = fields;
		else if (op == "UPDATE1B")
			s.update1B = fields;
		else if (op == "UPDATE2A")
			s.update2A = fields;
		else if (op == "UPDATE2B")
			s.update2B = fields;
		else if (op == "UPDATE3")
			s.update3 = fields;
	}

	static void ReceiveLoop(int generation)
	{
		std::vector<char> buf(8192);
		while (g_running.load() && g_generation.load() == generation)
		{
			udp::socket *sock = nullptr;
			{
				std::lock_guard<std::mutex> lock(g_mutex);
				sock = g_socket.get();
			}
			if (!sock)
				break;

			asio::error_code ec;
			udp::endpoint from;
			size_t len = sock->receive_from(asio::buffer(buf), from, 0, ec);
			if (ec)
			{
				// Windows reports ICMP port-unreachable from a vanished client as a receive error.
				if (!g_running.load() || g_generation.load() != generation)
					break;
				std::this_thread::sleep_for(std::chrono::milliseconds(5));
				continue;
			}

			std::lock_guard<std::mutex> lock(g_mutex);
			if (g_generation.load() != generation)
				break;
			HandlePacket(std::string(buf.data(), len), from);
		}
	}

	static void BeaconSend(const std::string &text)
	{
		try
		{
			asio::io_context io;
			udp::socket b(io);
			b.open(udp::v4());
			b.set_option(asio::socket_base::broadcast(true));
			asio::error_code ec;
			b.send_to(asio::buffer(text), udp::endpoint(asio::ip::address_v4::broadcast(), kDiscoveryPort), 0, ec);
			// Also to loopback, so a second game or the bot on this machine hears it.
			b.send_to(asio::buffer(text), udp::endpoint(asio::ip::address_v4::loopback(), kDiscoveryPort), 0, ec);
		}
		catch (...)
		{
		}
	}

	static void TickLoop(int generation)
	{
		auto nextBeacon = Clock::now();
		while (g_running.load() && g_generation.load() == generation)
		{
			std::string beacon;
			{
				std::lock_guard<std::mutex> lock(g_mutex);
				const auto now = Clock::now();

				for (auto it = g_sessions.begin(); it != g_sessions.end();)
				{
					if ((now - it->second.lastSeen) > kPlayerTimeout)
					{
						wo_native::DebugLog("host: " + it->second.username + " timed out");
						it = g_sessions.erase(it);
					}
					else
						++it;
				}

				for (auto &kv : g_sessions)
				{
					const Session &s = kv.second;
					if (!s.update1A.empty())
						SendToAll(Packet("UPDATE1A", s, s.update1A));
					if (!s.update1B.empty())
						SendToAll(Packet("UPDATE1B", s, s.update1B));
					if (!s.update2A.empty())
						SendToAll(Packet("UPDATE2A", s, s.update2A));
					if (!s.update2B.empty())
						SendToAll(Packet("UPDATE2B", s, s.update2B));
					if (!s.update3.empty())
						SendToAll(Packet("UPDATE3", s, s.update3));
				}

				if (now >= nextBeacon)
				{
					nextBeacon = now + kBeaconInterval;
					beacon = std::string(kBeaconTag) + "\t" + kBeaconVersion + "\t" + g_lobbyName + "\t" + std::to_string(g_port) + "\t" + std::to_string(g_sessions.size());
				}
			}
			if (!beacon.empty())
				BeaconSend(beacon);
			std::this_thread::sleep_for(kSnapshotInterval);
		}
	}

	std::string Start(unsigned short port, const std::string &lobbyName, const std::string &hostUsername)
	{
		std::lock_guard<std::mutex> lock(g_mutex);
		if (g_running.load())
			return g_port == port ? std::string() : "already hosting on port " + std::to_string(g_port);

		try
		{
			auto sock = std::make_unique<udp::socket>(g_io);
			sock->open(udp::v4());
			sock->bind(udp::endpoint(udp::v4(), port));

			// Without this, a client that vanishes makes Windows fail the next receive
			// with WSAECONNRESET (ICMP port unreachable) on a UDP server socket.
			DWORD off = FALSE;
			DWORD bytes = 0;
			WSAIoctl(sock->native_handle(), _WSAIOW(IOC_VENDOR, 12) /* SIO_UDP_CONNRESET */, &off, sizeof(off), nullptr, 0, &bytes, nullptr, nullptr);

			g_socket = std::move(sock);
		}
		catch (const std::exception &e)
		{
			return std::string("cannot open port ") + std::to_string(port) + ": " + e.what();
		}

		g_sessions.clear();
		g_nextId = 1;
		g_port = port;
		g_lobbyName = lobbyName;
		g_hostUsername = hostUsername;
		g_running.store(true);
		const int generation = ++g_generation;
		std::thread(ReceiveLoop, generation).detach();
		std::thread(TickLoop, generation).detach();
		wo_native::DebugLog("host: lobby '" + lobbyName + "' open on UDP port " + std::to_string(port));
		return std::string();
	}

	void Stop()
	{
		std::lock_guard<std::mutex> lock(g_mutex);
		if (!g_running.load())
			return;
		g_running.store(false);
		++g_generation;
		// Tell clients the lobby closed, then close the socket (unblocks the receiver).
		for (auto &kv : g_sessions)
		{
			asio::error_code ec;
			g_socket->send_to(asio::buffer(std::string("KICK\tLobby closed")), kv.second.endpoint, 0, ec);
		}
		g_sessions.clear();
		asio::error_code ec;
		g_socket->close(ec);
		// The receiver may still be returning from receive_from on this socket; keep the
		// object alive (leak one small socket per stop) rather than racing its destruction.
		g_socket.release();
		wo_native::DebugLog("host: lobby closed");
	}

	bool IsRunning()
	{
		return g_running.load();
	}

	unsigned short Port()
	{
		return g_port;
	}

	int PlayerCount()
	{
		std::lock_guard<std::mutex> lock(g_mutex);
		return static_cast<int>(g_sessions.size());
	}

	// ---------------------------------------------------------------- discovery

	struct Lobby
	{
		std::string name;
		std::string ip;
		int port = 0;
		int players = 0;
		Clock::time_point heard;
	};

	static std::mutex g_lobbyMutex;
	static std::map<std::string, Lobby> g_lobbies; // key: ip:port
	static std::atomic<bool> g_discoveryStarted{false};

	static std::vector<std::string> SplitTabs(const std::string &s)
	{
		std::vector<std::string> out;
		size_t start = 0;
		while (true)
		{
			size_t t = s.find('\t', start);
			out.push_back(s.substr(start, t == std::string::npos ? std::string::npos : t - start));
			if (t == std::string::npos)
				break;
			start = t + 1;
		}
		return out;
	}

	static void DiscoveryLoop()
	{
		asio::io_context io;
		udp::socket sock(io);
		try
		{
			sock.open(udp::v4());
			// Several games (or the bot) on one machine may all listen.
			sock.set_option(asio::socket_base::reuse_address(true));
			sock.bind(udp::endpoint(udp::v4(), kDiscoveryPort));
		}
		catch (const std::exception &e)
		{
			wo_native::DebugLog(std::string("lan discovery unavailable: ") + e.what());
			return;
		}
		wo_native::DebugLog("lan discovery listening on UDP port " + std::to_string(kDiscoveryPort));

		std::vector<char> buf(1024);
		while (true)
		{
			asio::error_code ec;
			udp::endpoint from;
			size_t len = sock.receive_from(asio::buffer(buf), from, 0, ec);
			if (ec)
			{
				std::this_thread::sleep_for(std::chrono::milliseconds(200));
				continue;
			}
			auto parts = SplitTabs(std::string(buf.data(), len));
			if (parts.size() < 5 || parts[0] != kBeaconTag || parts[1] != kBeaconVersion)
				continue;
			int port = 0, players = 0;
			if (!ParseInt(parts[3], port) || !ParseInt(parts[4], players) || port <= 0 || port > 65535)
				continue;

			Lobby l;
			l.name = parts[2];
			l.ip = from.address().to_string();
			l.port = port;
			l.players = players;
			l.heard = Clock::now();

			std::lock_guard<std::mutex> lock(g_lobbyMutex);
			const std::string key = l.ip + ":" + std::to_string(port);
			// The same lobby arrives via broadcast and loopback: prefer the LAN address.
			if (l.ip == "127.0.0.1")
			{
				bool seenOnLan = false;
				for (auto &kv : g_lobbies)
					if (kv.second.ip != "127.0.0.1" && kv.second.port == port && kv.second.name == l.name && (l.heard - kv.second.heard) < kLobbyExpiry)
						seenOnLan = true;
				if (seenOnLan)
					continue;
			}
			else
			{
				g_lobbies.erase("127.0.0.1:" + std::to_string(port));
			}
			g_lobbies[key] = l;
		}
	}

	void StartDiscovery()
	{
		if (g_discoveryStarted.exchange(true))
			return;
		std::thread(DiscoveryLoop).detach();
	}

	static std::string Clean(const std::string &s)
	{
		std::string out;
		for (char c : s)
			if (c != '|' && c != ';')
				out += c;
		return out;
	}

	std::string ListLobbies()
	{
		std::lock_guard<std::mutex> lock(g_lobbyMutex);
		const auto now = Clock::now();
		std::string out;
		for (auto it = g_lobbies.begin(); it != g_lobbies.end();)
		{
			if ((now - it->second.heard) > kLobbyExpiry)
			{
				it = g_lobbies.erase(it);
				continue;
			}
			if (!out.empty())
				out += ";";
			const bool mine = g_running.load() && it->second.port == g_port && it->second.name == g_lobbyName;
			out += Clean(it->second.name) + "|" + it->second.ip + "|" + std::to_string(it->second.port) + "|" + std::to_string(it->second.players) + "|" + (mine ? "1" : "0");
			++it;
		}
		return out;
	}
} // namespace wo_host
