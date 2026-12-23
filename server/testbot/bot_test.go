package main

import (
	"strings"
	"testing"
	"time"
)

// Field numbers here are the ones in docs/PROTOCOL.md.
func TestLeaderReportsMonsters(t *testing.T) {
	sent := map[string][]string{}
	b := newBot("AAABot", func(msg string) {
		parts := strings.Split(msg, "\t")
		sent[parts[0]] = parts[2:] // op, name, fields
	})
	now := time.Now()
	b.packet("MOVE\t5\tKim\t1\t10\t20\t3\t1\t0\t0\t4", now)
	b.command("lead")
	b.command("spawnmon wolf 5 0 2 90")
	b.command("dmg 80")
	b.command("hitme 150")
	b.tick(now)

	f := sent["UPDATE4"]
	for i, want := range map[int]string{
		0: "true", 1: "AAABot", 16: "0", 21: "1", 26: "80", 30: "1", 31: "hit",
		32: "Kim|1:150|none|10|20|3", 34: "1", 35: "wolf", 39: "90", 40: "2",
	} {
		if f[i] != want {
			t.Errorf("UPDATE4 field %d = %q, want %q", i, f[i], want)
		}
	}
	if len(f) != 41 {
		t.Errorf("UPDATE4 has %d fields, want 41", len(f))
	}
	if n := len(sent["UPDATE1A"]) - 2; n != 69 {
		t.Errorf("UPDATE1 has %d fields, want 69", n)
	}
}

func TestEventRepeatsUntilAcked(t *testing.T) {
	b := newBot("AAABot", func(string) {})
	b.epoch = 9
	now := time.Now()
	b.queueEvent("hit", "a")
	b.queueEvent("hit", "b")
	head := func() string { return strings.Split(b.eventFields(now), "\t")[3] }

	if head() != "a" || head() != "a" {
		t.Fatal("the first event must repeat until it is acked")
	}
	fields := make([]string, 34)
	fields[29], fields[30], fields[31], fields[32], fields[33] = "77", "3", "quest", "p", "Other:9:5/AAABot:9:1"
	b.readEvents("Kim", fields, now)
	if head() != "b" {
		t.Fatal("the second event must follow the ack of the first")
	}
	if b.peerSeq != 3 {
		t.Errorf("acked their seq %d, want 3", b.peerSeq)
	}
	now = now.Add(6 * time.Second)
	if head() != "none" {
		t.Error("an unacked event must be given up after 5 s")
	}
}
