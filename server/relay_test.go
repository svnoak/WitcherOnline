package main

import (
	"net/netip"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

var (
	alice = netip.MustParseAddrPort("10.0.0.1:1000")
	bob   = netip.MustParseAddrPort("10.0.0.2:2000")
	carol = netip.MustParseAddrPort("10.0.0.3:3000")
)

type harness struct {
	*relay
	t     *testing.T
	clock time.Time
	sent  map[netip.AddrPort][]string
}

func newHarness(t *testing.T) *harness {
	t.Helper()
	h := &harness{t: t, clock: time.Unix(1000, 0), sent: map[netip.AddrPort][]string{}}
	access := &accessList{}
	for name, set := range map[string]**ipSet{"b.json": &access.banned, "w.json": &access.whitelisted} {
		loaded, err := loadIPSet(filepath.Join(t.TempDir(), name))
		if err != nil {
			t.Fatal(err)
		}
		*set = loaded
	}
	h.relay = newRelay(func(data []byte, to netip.AddrPort) error {
		h.sent[to] = append(h.sent[to], string(data))
		return nil
	}, access, "Alice")
	h.now = func() time.Time { return h.clock }
	return h
}

// expect checks what an address received since the last call, then forgets it.
func (h *harness) expect(to netip.AddrPort, want ...string) {
	h.t.Helper()
	if got := h.sent[to]; !slices.Equal(got, want) {
		h.t.Errorf("%s received %q, want %q", to, got, want)
	}
	delete(h.sent, to)
}

func (h *harness) joinBoth() {
	h.handle(alice, "UPDATE3\tAlice\ta")
	h.handle(bob, "UPDATE3\tBob\tb")
}

func TestMoveIsForwardedAtOnceToEveryone(t *testing.T) {
	h := newHarness(t)
	h.joinBoth()
	h.handle(alice, "MOVE\t1\tAlice\t9\t1\t2\t3\t0\t90\t1\t4")
	want := "MOVE\t1\tAlice\t9\t1\t2\t3\t0\t90\t1\t4"
	h.expect(alice, want)
	h.expect(bob, want)

	h.handle(alice, "MOVE\t1\tAlice\ttoo\tshort")
	h.expect(bob)
}

func TestCombatStateDoesNotWaitForTick(t *testing.T) {
	h := newHarness(t)
	h.joinBoth()

	h.handle(alice, "UPDATE4\t1\tAlice\twolf\t1.5")
	h.expect(bob, "UPDATE4\t1\tAlice\twolf\t1.5")
	h.expect(alice)

	h.handle(alice, "UPDATE4\t1\tAlice\twolf\t1.5")
	h.expect(bob) // unchanged

	h.tick()
	if got := h.sent[bob]; !slices.Contains(got, "UPDATE4\t1\tAlice\twolf\t1.5") {
		t.Errorf("tick did not repeat UPDATE4: %q", got)
	}
}

func TestTickEchoesStateToSender(t *testing.T) {
	h := newHarness(t)
	h.handle(alice, "UPDATE1A\tAlice\t5\t6\tx")
	h.expect(alice)
	h.tick()
	h.expect(alice, "UPDATE1A\t1\tAlice\t5\t6\tx")
}

func TestFieldsAreRelayedVerbatim(t *testing.T) {
	h := newHarness(t)
	h.joinBoth()
	body := `chat\twith\\escapes` + "\t\tlast\xf6"
	h.handle(alice, "UPDATE4\t1\tAlice\t"+body)
	h.expect(bob, "UPDATE4\t1\tAlice\t"+body)
}

func TestUsernameOwnership(t *testing.T) {
	h := newHarness(t)
	h.handle(alice, "UPDATE3\tAlice\ta")

	h.handle(bob, "UPDATE3\tALICE\tb")
	h.expect(bob, "ERROR\tUSERNAME_TAKEN")

	h.clock = h.clock.Add(playerTimeout + time.Second)
	h.cleanup()
	h.handle(bob, "UPDATE3\tAlice\tb")
	h.expect(bob, "ERROR\tUSERNAME_TAKEN") // held for alice's address

	h.clock = h.clock.Add(usernameHold)
	h.handle(bob, "UPDATE3\tAlice\tb")
	h.expect(bob)
	if p := h.players["alice"]; p == nil || p.addr != bob {
		t.Errorf("name was not released: %+v", p)
	}
}

func TestReconnectFromSameAddress(t *testing.T) {
	h := newHarness(t)
	h.handle(alice, "UPDATE3\tAlice\ta")
	moved := netip.AddrPortFrom(alice.Addr(), 1001)
	h.handle(moved, "UPDATE3\tAlice\ta")
	h.tick()
	h.expect(alice)
	h.expect(moved, "UPDATE3\t1\tAlice\ta")
}

func TestPlayerIDs(t *testing.T) {
	h := newHarness(t)
	h.handle(alice, "UPDATE3\t7\tAlice\ta") // id from before a server restart
	h.handle(bob, "UPDATE3\tBob\tb")
	h.handle(carol, "UPDATE3\t7\tCarol\tc")
	h.expect(carol, "ERROR\tID_TAKEN")
	if h.players["alice"].id != 7 || h.players["bob"].id != 8 {
		t.Errorf("ids: alice=%d bob=%d", h.players["alice"].id, h.players["bob"].id)
	}
}

func TestLobbyInfo(t *testing.T) {
	h := newHarness(t)
	h.handle(bob, "WOINFO")
	h.expect(bob, "WOINFO\tAlice")
	if len(h.players) != 0 {
		t.Error("asking for lobby info created a player")
	}
	if got := beaconMessage("Alice's lobby", 40000, 2); got != "WOLOBBY\t1\tAlice's lobby\t40000\t2" {
		t.Errorf("beacon: %q", got)
	}
}

func TestBanPersistsAndKicks(t *testing.T) {
	h := newHarness(t)
	h.handle(bob, "UPDATE3\tBob\tb")
	runCommand(h.relay, "ban", []string{"bob"})
	h.expect(bob, "KICK\tBanned by server")
	h.handle(bob, "UPDATE3\tBob\tb")
	h.expect(bob, "ERROR\tBANNED")

	saved, err := loadIPSet(h.access.banned.path)
	if err != nil || !saved.ips[bob.Addr()] {
		t.Errorf("ban was not saved: %v %v", saved, err)
	}
	runCommand(h.relay, "unban", []string{bob.Addr().String()})
	h.handle(bob, "UPDATE3\tBob\tb")
	h.expect(bob)
}

func TestWhitelist(t *testing.T) {
	h := newHarness(t)
	runCommand(h.relay, "whitelist", []string{"on"})
	runCommand(h.relay, "whitelist", []string{alice.Addr().String()})
	h.handle(alice, "UPDATE3\tAlice\ta")
	h.handle(bob, "UPDATE3\tBob\tb")
	h.expect(alice)
	h.expect(bob, "ERROR\tNOT_WHITELISTED")
}

func TestJunkIsIgnored(t *testing.T) {
	h := newHarness(t)
	for _, msg := range []string{"", "MOVE", "HELLO\tAlice\tx", "\t\t\t", "UPDATE9\tAlice\tx"} {
		h.handle(alice, msg)
	}
	h.expect(alice)
	h.handle(alice, "UPDATE3\t \tx")
	h.expect(alice, "ERROR\tINVALID_USERNAME")
	if len(h.players) != 0 {
		t.Error("junk created a player")
	}
}

func TestConsoleKeepsServerRunningWithoutInput(t *testing.T) {
	h := newHarness(t)
	if console(h.relay, strings.NewReader("list\nstats\n")) {
		t.Error("end of input stopped the server")
	}
	if !console(h.relay, strings.NewReader("stop\n")) {
		t.Error("stop did not stop the server")
	}
}
