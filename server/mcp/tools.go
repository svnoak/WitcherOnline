package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"regexp"
	"strings"
	"time"
)

const botCommands = `Send commands to a test bot, in order, and get its answer. A bot is a fake partner following the player.
In the player's game (they must be in the bot's party):
  spawn [template] [count] [dist]    hostile monsters in front of the player, e.g. "spawn wolf 2 8"
  say <text>                         message on the player's screen
  cmd <verb> [args...]               other dev commands: monlist, aggro <0-3>, aggroprobe, dmgnearest <amount>, killnearest, atktest, evtprobe, lobby status (all in devCmd.ws)
As the partner:
  offset <x> <y>                     where the bot stands relative to the player, in metres
  assist on|off [damage]             hit the player's target every 2 s (off after start_bot)
  dmg <amount> | kill                hit or kill the monster nearest to the player
  hitme <amount>                     a hit on the player from their nearest enemy
  lead                               lead its own party, so the game treats the bot as leader
As the owner of a monster (the player's nearest copy of that name follows the bot's report):
  spawnmon [name] [x] [y] [state] [heading], stopmon    run one at player + (x, y); state 0 idle, 1 moving, 2 attacking, 3 dead
  monmove <x> <y> | monstate <0-3> | monheading <deg> | monhp <0..1>
  take on|off                        accept monsters the player's game hands over
  give                               hand the bot's monsters to the player
As someone who was there before:
  cleared [marker] [x] [y]           the bot cleared a camp at player + (x, y); the player's monsters there die
  killed <monster> [x] [y]           the bot killed one monster there
Quests: questme [key] [objective...], questlistme. Other: follow <name>, party <name>, gear on|off, lobbies, status, help.`

const logArgs = `"source":{"type":"string","description":"game, server or a bot's name; default any"},"since":{"type":"integer","description":"only lines after this number; default: after the last line these tools showed you"}`

func schema(props string, required ...string) json.RawMessage {
	if required == nil {
		required = []string{}
	}
	req, _ := json.Marshal(required)
	return json.RawMessage(`{"type":"object","additionalProperties":false,"properties":{` + props + `},"required":` + string(req) + `}`)
}

// typed decodes a tool's arguments into T, on top of its defaults.
func typed[T any](defaults T, run func(ctx context.Context, a T) (string, error)) func(context.Context, json.RawMessage) (string, error) {
	return func(ctx context.Context, raw json.RawMessage) (string, error) {
		a := defaults
		if len(raw) > 0 {
			if err := json.Unmarshal(raw, &a); err != nil {
				return "", fmt.Errorf("bad arguments: %w", err)
			}
		}
		return run(ctx, a)
	}
}

type logQuery struct {
	Source  string `json:"source"`
	Pattern string `json:"pattern"`
	Since   *int   `json:"since"`
	Limit   int    `json:"limit"`
	Timeout int    `json:"timeout_seconds"`
}

func (s *session) tools() []tool {
	type none struct{}
	type serverArgs struct {
		Port  int    `json:"port"`
		Lobby string `json:"lobby"`
		Host  string `json:"host"`
	}
	type botArgs struct {
		Name   string `json:"name"`
		Host   string `json:"host"`
		Port   int    `json:"port"`
		Follow string `json:"follow"`
	}
	type commandArgs struct {
		Bot      string   `json:"bot"`
		Commands []string `json:"commands"`
	}

	return []tool{
		{"status", "What is running: the server, the bots, and whether the game writes its log.",
			schema(``), typed(none{}, func(context.Context, none) (string, error) { return s.status(), nil })},

		{"start_server", "Build and start the relay server. Not needed when the player's game hosts the lobby. To let a bot host and lead: lobby \"Bot lobby\", host = the bot's name, then start_bot and its command \"lead\"; the player joins with \"wojoin 127.0.0.1\" in the console. If the game itself already hosts on port 40000, use another port; a bot in that lobby can move the game over with \"cmd lobby join 127.0.0.1 <port>\", after which it must be started again on the new port.",
			schema(`"port":{"type":"integer","default":40000},"lobby":{"type":"string","description":"announce it on the LAN under this name"},"host":{"type":"string","description":"name of the player whose party guests join"}`),
			typed(serverArgs{Port: 40000}, func(_ context.Context, a serverArgs) (string, error) {
				if err := s.startServer(a.Port, a.Lobby, a.Host); err != nil {
					return "", err
				}
				return s.status(), nil
			})},

		{"stop_server", "Stop the server started with start_server.",
			schema(``), typed(none{}, func(context.Context, none) (string, error) { return "stopped", s.stopServer() })},

		{"start_bot", "Build and start a test bot: a fake partner that connects to the server or to the player's lobby, follows the first player it sees and joins their party. For a second bot, give the player's name in follow, or it may follow the first bot.",
			schema(`"name":{"type":"string","default":"AAABot"},"host":{"type":"string","default":"127.0.0.1"},"port":{"type":"integer","default":40000},"follow":{"type":"string","description":"the player to follow; default: the first one seen"}`),
			typed(botArgs{Name: "AAABot", Host: "127.0.0.1", Port: 40000}, func(ctx context.Context, a botArgs) (string, error) {
				from := s.log.position()
				if err := s.startBot(a.Name, a.Host, a.Port); err != nil {
					return "", err
				}
				commands := []string{"assist off"}
				if a.Follow != "" {
					commands = append(commands, "follow "+a.Follow, "party "+a.Follow)
				}
				if _, err := s.tell(a.Name, commands); err != nil {
					return "", err
				}
				return s.answer(ctx, a.Name, from, time.Second), nil
			})},

		{"stop_bot", "Stop a test bot.",
			schema(`"name":{"type":"string","description":"default: the only one running"}`),
			typed(botArgs{}, func(_ context.Context, a botArgs) (string, error) { return "stopped", s.stopBot(a.Name) })},

		{"bot_command", botCommands,
			schema(`"commands":{"type":"array","items":{"type":"string"},"minItems":1},"bot":{"type":"string","description":"default: the only one running"}`, "commands"),
			typed(commandArgs{}, func(ctx context.Context, a commandArgs) (string, error) {
				from := s.log.position()
				name, err := s.tell(a.Bot, a.Commands)
				if err != nil {
					return "", err
				}
				return s.answer(ctx, name, from, 700*time.Millisecond), nil
			})},

		{"read_logs", "Read the merged log of the game, the server and the bots. Without since, continues where you stopped reading; a read with source or pattern does not count as reading the rest.",
			schema(logArgs + `,"pattern":{"type":"string","description":"regular expression to filter by"},"limit":{"type":"integer","default":150,"description":"newest lines to return"}`),
			typed(logQuery{Limit: 150}, s.readLogs)},

		{"wait_for_log", "Wait until a log line matches, then return everything that led up to it. Use it to follow a fight live: wait, react with bot_command, wait again. It also sees lines that arrived since you last read, so nothing is missed in between. In the game: \"Mon:\" (who runs which monster), \"World:\" (cleared places and created copies), \"Puppet:\", \"Aggro:\", \"HitRelay:\", \"KillSync:\", \"Downed:\".",
			schema(logArgs+`,"pattern":{"type":"string","description":"regular expression, e.g. Mon: (TAKE|claim)"},"timeout_seconds":{"type":"integer","default":45,"maximum":300}`, "pattern"),
			typed(logQuery{Limit: 60, Timeout: 45}, s.waitForLog)},
	}
}

func (s *session) status() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	var b strings.Builder
	if s.server != nil && s.server.running() {
		fmt.Fprintf(&b, "server: running (%s)\n", s.server.about)
	} else {
		b.WriteString("server: not started here (the player's game may host the lobby)\n")
	}
	fmt.Fprintf(&b, "bots: %v\n", s.runningBots())
	if info, err := os.Stat(s.gameLog); err != nil {
		fmt.Fprintf(&b, "game log: %v (is -game in .mcp.json right?)\n", err)
	} else {
		fmt.Fprintf(&b, "game log: %s, last written %s ago\n", s.gameLog, time.Since(info.ModTime()).Round(time.Second))
	}
	fmt.Fprintf(&b, "newest log line: %d, unread since %d", s.log.position(), s.log.unread())
	return b.String()
}

// answer collects what a bot says in the moment after a command. It does not mark the
// timeline as read: the game's reaction is in between.
func (s *session) answer(ctx context.Context, bot string, from int, wait time.Duration) string {
	select {
	case <-time.After(wait):
	case <-ctx.Done():
	}
	lines, _, _ := s.log.after(from, bot, nil)
	return format(lines)
}

func (s *session) query(q logQuery) (since int, pattern *regexp.Regexp, err error) {
	since = s.log.unread()
	if q.Since != nil {
		since = *q.Since
	}
	if q.Pattern != "" {
		if pattern, err = regexp.Compile(q.Pattern); err != nil {
			return 0, nil, fmt.Errorf("bad pattern: %w", err)
		}
	}
	return since, pattern, nil
}

func (s *session) readLogs(_ context.Context, q logQuery) (string, error) {
	since, pattern, err := s.query(q)
	if err != nil {
		return "", err
	}
	lines, last, _ := s.log.after(since, q.Source, pattern)
	if q.Source == "" && pattern == nil {
		s.log.markRead(last)
	}
	return newest(lines, q.Limit), nil
}

func (s *session) waitForLog(ctx context.Context, q logQuery) (string, error) {
	since, pattern, err := s.query(q)
	if err != nil {
		return "", err
	}
	if pattern == nil {
		return "", fmt.Errorf("pattern is missing")
	}
	deadline := time.After(time.Duration(min(max(q.Timeout, 1), 300)) * time.Second)
	for {
		lines, last, grown := s.log.after(since, "", nil)
		for i, l := range lines {
			if (q.Source == "" || l.source == q.Source) && pattern.MatchString(l.text) {
				s.log.markRead(l.seq)
				return "matched:\n" + newest(lines[:i+1], q.Limit), nil
			}
		}
		select {
		case <-grown:
		case <-ctx.Done():
			return "", ctx.Err()
		case <-deadline:
			s.log.markRead(last)
			return fmt.Sprintf("no match within %d s. What came in:\n%s", q.Timeout, newest(lines, q.Limit)), nil
		}
	}
}

func newest(lines []logLine, limit int) string {
	limit = min(max(limit, 1), 1000)
	if skipped := len(lines) - limit; skipped > 0 {
		return fmt.Sprintf("(%d earlier lines left out; read_logs with since shows them)\n%s", skipped, format(lines[skipped:]))
	}
	return format(lines)
}

func format(lines []logLine) string {
	if len(lines) == 0 {
		return "(no lines)"
	}
	out := make([]string, len(lines))
	for i, l := range lines {
		out[i] = l.String()
	}
	return strings.Join(out, "\n")
}
