// Command testbot is a headless fake player for testing multiplayer features alone. It
// follows a real player, joins their party (or leads one, see "lead"), and sends kill,
// damage, monster and event reports on command.
//
//	testbot [-attached] [host] [port] [botName]
//
// Commands come from the terminal and from tools/botcmd.txt; see docs/TESTING.md.
package main

import (
	"bufio"
	"flag"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

func logf(format string, args ...any) {
	fmt.Printf("[%s] %s\n", time.Now().Format("15:04:05.000"), fmt.Sprintf(format, args...))
}

func main() {
	attached := flag.Bool("attached", false, "take commands from standard input only, and quit when it closes")
	flag.Parse()
	args := append(flag.Args(), "", "", "")
	host, port, name := orDefault(args[0], "127.0.0.1"), orDefault(args[1], "40000"), orDefault(args[2], "TestBot")

	conn, err := net.Dial("udp", net.JoinHostPort(host, port))
	if err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
	b := newBot(name, func(msg string) { conn.Write([]byte(msg)) })
	logf("test bot '%s' -> %s:%s", name, host, port)
	logf("waiting for a player to follow... (type 'help' for commands)")

	go receive(conn, b)
	go func() {
		for range time.Tick(100 * time.Millisecond) {
			b.tick(time.Now())
		}
	}()
	go func() {
		for range time.Tick(2 * time.Second) {
			b.assist()
		}
	}()
	if !*attached {
		go watchCommandFile(b)
	}

	in := bufio.NewScanner(os.Stdin)
	for in.Scan() {
		b.command(in.Text())
	}
	if *attached {
		return
	}
	select {} // started without a terminal: botcmd.txt still works, "quit" exits
}

func orDefault(s, def string) string {
	if s == "" {
		return def
	}
	return s
}

func receive(conn net.Conn, b *bot) {
	buf := make([]byte, 65535)
	for {
		n, err := conn.Read(buf)
		if err != nil {
			// The server is not up (yet): Windows reports that on the next read.
			time.Sleep(500 * time.Millisecond)
			continue
		}
		b.packet(string(buf[:n]), time.Now())
	}
}

// watchCommandFile runs the lines someone writes to botcmd.txt, then empties the file.
func watchCommandFile(b *bot) {
	path := "botcmd.txt"
	for _, dir := range []string{"server/tools", "tools"} {
		if info, err := os.Stat(dir); err == nil && info.IsDir() {
			path = filepath.Join(dir, "botcmd.txt")
			break
		}
	}
	logf("watching command file: %s", path)

	for range time.Tick(500 * time.Millisecond) {
		data, err := os.ReadFile(path)
		if err != nil || len(data) == 0 {
			continue
		}
		if err := os.Truncate(path, 0); err != nil {
			logf("command file: %v", err)
			continue
		}
		for _, line := range strings.Split(string(data), "\n") {
			if line = strings.TrimSpace(strings.TrimPrefix(line, "\ufeff")); line != "" {
				logf("[file] %s", line)
				b.command(line)
			}
		}
	}
}

func num(v float64) string { return strconv.FormatFloat(v, 'f', -1, 64) }
