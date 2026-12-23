package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type client struct {
	t       *testing.T
	in      io.WriteCloser
	replies chan map[string]any
	ended   chan struct{}
	gameLog string
}

func newClient(t *testing.T) *client {
	s := newSession("..", filepath.Join(t.TempDir(), "WitcherOnline.log"))
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	c := &client{t: t, in: inW, replies: make(chan map[string]any, 10), ended: make(chan struct{}), gameLog: s.gameLog}
	ctx, cancel := context.WithCancel(context.Background())
	go s.followGameLog(ctx)
	go func() {
		defer close(c.ended)
		defer outW.Close()
		serve(ctx, inR, outW, s.tools())
		s.stopAll()
	}()
	go func() {
		lines := bufio.NewScanner(outR)
		lines.Buffer(nil, 1<<20)
		for lines.Scan() {
			var m map[string]any
			if err := json.Unmarshal(lines.Bytes(), &m); err != nil {
				t.Errorf("not JSON: %s", lines.Text())
			}
			c.replies <- m
		}
	}()
	t.Cleanup(func() { inW.Close(); <-c.ended; cancel() })
	return c
}

func (c *client) send(id int, method string, params any) {
	data, _ := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": id, "method": method, "params": params})
	fmt.Fprintf(c.in, "%s\n", data)
}

func (c *client) reply() map[string]any {
	c.t.Helper()
	select {
	case m := <-c.replies:
		return m
	case <-time.After(60 * time.Second):
		c.t.Fatal("no reply")
		return nil
	}
}

func (c *client) startCall(id int, tool string, args map[string]any) {
	c.send(id, "tools/call", map[string]any{"name": tool, "arguments": args})
}

func text(m map[string]any) string {
	r, _ := m["result"].(map[string]any)
	if r == nil {
		return fmt.Sprint(m)
	}
	s := r["content"].([]any)[0].(map[string]any)["text"].(string)
	if r["isError"] == true {
		return "ERROR " + s
	}
	return s
}

func (c *client) call(tool string, args map[string]any) string {
	c.t.Helper()
	c.startCall(1, tool, args)
	return text(c.reply())
}

func (c *client) want(got, part string) {
	c.t.Helper()
	if !strings.Contains(got, part) {
		c.t.Fatalf("want %q in:\n%s", part, got)
	}
}

func (c *client) gameWrites(line string) {
	f, err := os.OpenFile(c.gameLog, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		c.t.Fatal(err)
	}
	defer f.Close()
	fmt.Fprint(f, line)
}

func TestHandshake(t *testing.T) {
	c := newClient(t)
	c.send(1, "initialize", map[string]any{"protocolVersion": "2025-06-18"})
	c.want(fmt.Sprint(c.reply()), "protocolVersion:2025-06-18")
	fmt.Fprintln(c.in, `{"jsonrpc":"2.0","method":"notifications/initialized"}`)
	c.send(2, "tools/list", nil)
	c.want(fmt.Sprint(c.reply()), "wait_for_log")
	c.send(3, "nonsense", nil)
	c.want(fmt.Sprint(c.reply()), "unknown method")
	c.want(c.call("bot_command", map[string]any{"commands": []string{"kill"}}), "ERROR no such bot")
}

func TestFollowsGameLog(t *testing.T) {
	c := newClient(t)

	// A waiting call must not hold up the others.
	c.startCall(7, "wait_for_log", map[string]any{"pattern": "Mon: TAKE", "source": "game"})
	c.want(c.call("status", nil), "game log")
	c.gameWrites("Mon: claim\r\nMon: TA")
	time.Sleep(250 * time.Millisecond)
	c.gameWrites("KE 'Wolf'\r\nlater\r\n")
	got := text(c.reply())
	c.want(got, "[game] Mon: claim")
	c.want(got, "[game] Mon: TAKE 'Wolf'")

	c.want(c.call("wait_for_log", map[string]any{"pattern": "later"}), "matched") // arrived before the call
	c.want(c.call("wait_for_log", map[string]any{"pattern": "claim", "timeout_seconds": 1}), "no match")
	c.want(c.call("read_logs", map[string]any{"since": 0, "pattern": "claim"}), "Mon: claim")

	os.Truncate(c.gameLog, 0)
	c.gameWrites("startup\n")
	c.want(c.call("wait_for_log", map[string]any{"pattern": "startup"}), "restarted")
}

func TestServerAndBot(t *testing.T) {
	probe, err := net.ListenUDP("udp", &net.UDPAddr{})
	if err != nil {
		t.Fatal(err)
	}
	port := probe.LocalAddr().(*net.UDPAddr).Port
	c := newClient(t)

	c.want(c.call("start_server", map[string]any{"port": port}), "ERROR server did not start") // taken by probe
	probe.Close()
	c.want(c.call("start_server", map[string]any{"port": port}), "server: running")
	c.want(c.call("start_server", map[string]any{"port": port}), "already running")
	c.want(c.call("start_bot", map[string]any{"port": port}), "assist mode false")

	player, err := net.Dial("udp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		t.Fatal(err)
	}
	defer player.Close()
	done := make(chan struct{})
	defer close(done)
	got := make(chan string, 1000)
	go func() {
		for i := 1; ; i++ {
			select {
			case <-done:
				return
			case <-time.After(50 * time.Millisecond):
				fmt.Fprintf(player, "MOVE\tKim\t%d\t10\t20\t3\t1\t0\t0\t4", i)
			}
		}
	}()
	go func() {
		buf := make([]byte, 65535)
		for {
			n, err := player.Read(buf)
			if err != nil {
				return
			}
			select {
			case got <- string(buf[:n]):
			default:
			}
		}
	}()
	c.want(c.call("wait_for_log", map[string]any{"pattern": "party leader = Kim"}), "matched")
	c.want(c.call("bot_command", map[string]any{"commands": []string{"spawn wolf 2 8", "say wolves coming"}}), "dev cmd queued: spawn|wolf|2|8")

	seen := ""
	for timeout := time.After(10 * time.Second); !strings.Contains(seen, "spawn|wolf|2|8") || !strings.Contains(seen, "dbg|wolves~coming"); {
		select {
		case p := <-got:
			if strings.HasPrefix(p, "UPDATE4") {
				seen += p + "\n"
			}
		case <-timeout:
			t.Fatal("the commands did not reach the player's game")
		}
	}

	// Closing stdin ends everything, so the port is free again.
	c.in.Close()
	select {
	case <-c.ended:
	case <-time.After(10 * time.Second):
		t.Fatal("did not end")
	}
	again, err := net.ListenUDP("udp", &net.UDPAddr{Port: port})
	if err != nil {
		t.Fatal("the server outlived the session: ", err)
	}
	again.Close()
}
