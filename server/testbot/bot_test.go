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
		32: "Kim|1:150|none|10|20|3", 34: "1", 36: "1", 37: "none", 38: "wolf", 42: "90", 43: "2", 44: "1",
	} {
		if f[i] != want {
			t.Errorf("UPDATE4 field %d = %q, want %q", i, f[i], want)
		}
	}
	if len(f) != 45 {
		t.Errorf("UPDATE4 has %d fields, want 45", len(f))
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

func TestMonsterHandover(t *testing.T) {
	b := newBot("AAABot", func(string) {})
	now := time.Now()
	report := func(entry string) {
		f := strings.Split(strings.Repeat("0\t", 34)+"1\t"+entry, "\t")
		b.readMonsters("Kim", f, now)
	}

	report("Kim-7-1\t1\tAAABot\twolf\t10\t20\t3\t90\t2\t0.5")
	if len(b.mons) != 0 {
		t.Fatal("took a monster over without \"take on\"")
	}
	b.command("take on")
	report("Kim-7-1\t1\tAAABot\twolf\t10\t20\t3\t90\t2\t0.5")
	if len(b.mons) != 1 || b.mons[0].gen != 2 || b.mons[0].hp != 0.5 {
		t.Fatalf("after the offer the bot runs %+v", b.mons)
	}
	report("Kim-7-1\t1\tAAABot\twolf\t10\t20\t3\t90\t2\t0.5")
	if len(b.mons) != 1 {
		t.Fatal("a late report of the old owner must change nothing")
	}
	report("Kim-7-1\t3\tnone\twolf\t10\t20\t3\t90\t2\t0.5")
	if len(b.mons) != 0 {
		t.Fatal("a higher generation must take the monster back")
	}
}

func TestAnswersNeed(t *testing.T) {
	b := newBot("AAABot", func(string) {})
	b.follow = "Kim"
	b.command("spawnmon wolf 5 0")
	fields := make([]string, 34)
	fields[29], fields[30], fields[31], fields[32] = "77", "1", "need", "AAABot|"+b.mons[0].gid+"|none"
	b.readEvents("Kim", fields, time.Now())
	want := "Kim|" + b.mons[0].gid + `|characters\npc_entities\monsters\wolf_lvl1.w2ent|none`
	if len(b.queue) != 1 || b.queue[0].kind != "copy" || b.queue[0].payload != want {
		t.Errorf("queued %+v, want copy %s", b.queue, want)
	}
}

func TestClearedPlaceClaimsMonsters(t *testing.T) {
	b := newBot("AAABot", func(string) {})
	now := time.Now()
	b.packet("MOVE\t5\tKim\t1\t10\t20\t3\t1\t0\t0\t4", now)
	b.command("cleared camp 0 0")
	entry := "Kim-7-1\t1\tnone\twolf\t12\t20\t3\t90\t2\t1\tKim-7-2\t1\tnone\twolf\t900\t20\t3\t90\t2\t1"
	f := strings.Split(strings.Repeat("0\t", 34)+"2\t"+entry, "\t")
	b.readMonsters("Kim", f, now)
	b.readMonsters("Kim", f, now)
	if len(b.queue) != 2 || b.queue[0].kind != "cleared" || b.queue[1].payload != "Kim|Kim-7-1|camp" {
		t.Errorf("queued %+v", b.queue)
	}
}
