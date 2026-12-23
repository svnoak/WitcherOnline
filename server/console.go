package main

import (
	"bufio"
	"fmt"
	"io"
	"strings"
	"time"
)

const helpText = `--------- Help: Index ---------
kick <name|ip>            - remove a player and send a kick notice
ban <name|ip>             - ban by name/ip and prevent future updates
unban <ip>                - remove IP from ban list
whitelist on|off|<ip>     - toggle whitelist or add IP to whitelist
whitelist remove <ip>     - remove IP from whitelist
list                      - list connected players
stats                     - show broadcast/server health counters
stop                      - stop server
help                      - show this help`

// console runs admin commands from in. It returns true on "stop" and false when the
// input ends, which must not stop a server that runs without a terminal.
func console(r *relay, in io.Reader) bool {
	scanner := bufio.NewScanner(in)
	for scanner.Scan() {
		words := strings.Fields(scanner.Text())
		if len(words) == 0 {
			continue
		}
		if words[0] == "stop" {
			return true
		}
		logf("%s", runCommand(r, words[0], words[1:]))
	}
	return false
}

func runCommand(r *relay, command string, args []string) string {
	arg := strings.Join(args, " ")
	switch command {
	case "list":
		return listPlayers(r)
	case "stats":
		players, reserved, s := r.snapshot()
		return fmt.Sprintf("players=%d reservedUsernames=%d broadcastTicks=%d packetsSent=%d sendFailures=%d lastTickAge=%s",
			len(players), reserved, s.ticks, s.sent, s.failures, r.now().Sub(s.lastTick).Round(time.Millisecond))
	case "kick":
		if arg == "" {
			return "Usage: kick <name|ip>"
		}
		p, ok := r.kick(arg)
		if !ok {
			return fmt.Sprintf("No connected player matches %q.", arg)
		}
		return fmt.Sprintf("Kicked %s (%s)", p.username, p.addr)
	case "ban":
		return ban(r, arg)
	case "unban":
		return changeList(r, r.access.banned, arg, false, "Usage: unban <ip>", "ban list")
	case "whitelist":
		return whitelist(r, args)
	case "help", "?":
		return helpText
	}
	return fmt.Sprintf("Unknown command: %s (type 'help')", command)
}

func listPlayers(r *relay) string {
	players, _, _ := r.snapshot()
	var b strings.Builder
	fmt.Fprintf(&b, "---- Connected players (%d) ----", len(players))
	for _, p := range players {
		// UPDATE1A: sequence, movement sequence, x, y, z, w, heading, speed, area, ...
		u := p.state[slotUpdate1A]
		fmt.Fprintf(&b, "\nname=%q ip=%s location=%s coords=(%s, %s, %s) lastSeen=%s ago",
			p.username, p.addr, regionName(field(u, 8)), field(u, 2), field(u, 3), field(u, 4),
			r.now().Sub(p.lastSeen).Truncate(time.Second))
	}
	return b.String()
}

func ban(r *relay, arg string) string {
	if arg == "" {
		return "Usage: ban <name|ip>"
	}
	ip, ok := r.addrOf(arg)
	if !ok {
		if ip, ok = parseIP(arg); !ok {
			return fmt.Sprintf("Could not resolve %q to an IP address to ban.", arg)
		}
	}
	result := changeList(r, r.access.banned, ip.String(), true, "", "ban list")
	if names := r.kickIP(ip, "Banned by server"); len(names) > 0 {
		result += " Removed " + strings.Join(names, ", ") + "."
	}
	return result
}

func whitelist(r *relay, args []string) string {
	const usage = "Usage: whitelist on|off|<ip> or whitelist remove <ip>"
	list := r.access.whitelisted
	switch {
	case len(args) == 1 && args[0] == "on":
		r.access.setWhitelistOnly(true)
		return "The whitelist is now enabled."
	case len(args) == 1 && args[0] == "off":
		r.access.setWhitelistOnly(false)
		return "The whitelist is now disabled."
	case len(args) == 1:
		return changeList(r, list, args[0], true, usage, "whitelist")
	case len(args) == 2 && args[0] == "remove":
		return changeList(r, list, args[1], false, usage, "whitelist")
	}
	return usage
}

func changeList(r *relay, list *ipSet, arg string, add bool, usage, label string) string {
	ip, ok := parseIP(arg)
	if !ok {
		return usage
	}
	changed, err := r.access.set(list, ip, add)
	switch {
	case err != nil:
		return fmt.Sprintf("Changed the %s, but could not save it: %v", label, err)
	case !changed && add:
		return fmt.Sprintf("IP %s is already in the %s.", ip, label)
	case !changed:
		return fmt.Sprintf("IP %s is not in the %s.", ip, label)
	case add:
		return fmt.Sprintf("Added IP %s to the %s.", ip, label)
	}
	return fmt.Sprintf("Removed IP %s from the %s.", ip, label)
}

func regionName(area string) string {
	switch area {
	case "1", "9":
		return "Novigrad/Velen"
	case "2":
		return "Skellige"
	case "3":
		return "Kaer Morhen"
	case "4", "8":
		return "White Orchard"
	case "5":
		return "Vizima"
	case "6":
		return "Isle of Mists"
	case "7":
		return "Spiral"
	case "11":
		return "Toussaint"
	}
	return "Unknown"
}
