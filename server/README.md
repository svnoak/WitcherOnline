# Witcher Online server

A UDP relay written in Go, using only the standard library. It speaks the same protocol as
the earlier Java server. Players in one lobby need the same version of the mod.

```
cd server
go build .                         # GOOS=windows go build .  for server.exe
./server -port 40000
go test ./...
```

`testbot/` is a fake player for testing alone: `go run ./testbot`, see `docs/TESTING.md`.
`mcp/` lets Claude Code run the server and bots and follow the logs, see the same file.

| Flag | `server.properties` | Meaning |
|---|---|---|
| `-port` | `port` | UDP port, default 40000 |
| `-lobby` | `lobbyName` | announce this lobby on the LAN (UDP 40001) |
| `-host` | `hostName` | username of the hosting player, answered to `WOINFO` |
| | `whitelist` | `true`: only addresses in `whitelisted-players.json` may join |
| | `svgEnabled`, `svgPort` | status page at `/status.svg` and `/status.json`, default TCP port 40001 |
| `-dir` | | folder with `server.properties`, `banned-players.json` and `whitelisted-players.json`; default: next to the binary |

Type `help` in the server's terminal for the admin commands.

## What it does with packets

- `MOVE` is forwarded at once.
- `UPDATE4` (combat state) is forwarded at once when it changes, and repeated every 100 ms in
  case a datagram was lost.
- `UPDATE1A` to `UPDATE3` are sent every 100 ms.

Fields are relayed without being read, so scripts can add fields without a server change.
The server does not decide anything about a fight; that is settled between the games.
