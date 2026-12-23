package main

import (
	"cmp"
	"errors"
	"net"
	"net/netip"
	"slices"
	"strings"
	"sync"
	"time"
)

const (
	playerTimeout     = 5 * time.Second
	usernameHold      = 60 * time.Second
	broadcastInterval = 100 * time.Millisecond
	heartbeatInterval = time.Minute
	largePacketBytes  = 1200 // above this a datagram risks IP fragmentation
)

type player struct {
	id       int
	username string
	addr     netip.AddrPort
	lastSeen time.Time
	state    [slotCount]string
	warned   [slotCount]bool // large-packet warning already logged
}

type reservation struct {
	username string
	ip       netip.Addr
	expires  time.Time
}

type relayStats struct {
	ticks, sent, failures uint64
	lastTick              time.Time
}

// relay forwards player state between clients. It does not interpret the state: who
// runs an enemy, takes a hit or leads a party is settled between the games.
//
// mu also covers sending. Otherwise a tick could send a snapshot it took just before a
// newer UPDATE4 was forwarded, and enemies would jump back for one tick.
type relay struct {
	send     func(data []byte, to netip.AddrPort) error
	now      func() time.Time
	access   *accessList
	hostName string // answered to WOINFO; empty if no player hosts the server

	mu       sync.Mutex
	players  map[string]*player     // by usernameKey
	reserved map[string]reservation // by usernameKey
	nextID   int
	stats    relayStats
}

func newRelay(send func([]byte, netip.AddrPort) error, access *accessList, hostName string) *relay {
	return &relay{
		send:     send,
		now:      time.Now,
		access:   access,
		hostName: hostName,
		players:  map[string]*player{},
		reserved: map[string]reservation{},
		nextID:   1,
	}
}

func usernameKey(username string) string {
	return strings.ToLower(strings.TrimSpace(username))
}

// handle processes one datagram from a client.
func (r *relay) handle(from netip.AddrPort, msg string) {
	r.mu.Lock()
	defer r.mu.Unlock()

	if code := r.access.reject(from.Addr()); code != "" {
		r.sendTo(from, "ERROR\t"+code)
		return
	}

	if msg == "WOINFO" {
		if r.hostName != "" {
			r.sendTo(from, "WOINFO\t"+escapeField(r.hostName))
		}
		return
	}

	pkt, ok := parsePacket(msg)
	if !ok {
		return
	}
	if pkt.username == "" {
		r.sendTo(from, "ERROR\tINVALID_USERNAME")
		return
	}

	p, code := r.admit(pkt, from)
	if code != "" {
		r.sendTo(from, "ERROR\t"+code)
		return
	}

	if pkt.opcode == opMove {
		if strings.Count(pkt.body, "\t") >= 7 {
			r.broadcast(buildPacket(opMove, p.id, p.username, pkt.body), netip.AddrPort{})
		}
		return
	}

	changed := p.state[pkt.slot] != pkt.body
	p.state[pkt.slot] = pkt.body

	// UPDATE4 carries combat state (attacks, hits, enemy positions), so it does not wait
	// for the next tick. The tick still repeats it, which covers a lost datagram.
	if pkt.slot == slotUpdate4 && changed && pkt.body != "" {
		r.broadcast(buildPacket(pkt.opcode, p.id, p.username, pkt.body), p.addr)
	}
}

// admit finds or creates the sender's player. A username belongs to the IP address that
// took it, until usernameHold after that player was last seen. A non-empty code means
// the packet is refused.
func (r *relay) admit(pkt packet, from netip.AddrPort) (*player, string) {
	key := usernameKey(pkt.username)
	now := r.now()

	if p := r.players[key]; p != nil {
		if p.addr.Addr() != from.Addr() {
			if now.Sub(p.lastSeen) > playerTimeout {
				r.timeOut(key, p, now)
			}
			logf("Rejected username %s from %s: owned by %s", pkt.username, from, p.addr)
			return nil, "USERNAME_TAKEN"
		}
		if p.addr != from {
			logf("Updated endpoint for %s from %s to %s", p.username, p.addr, from)
			p.addr = from
		}
		p.lastSeen = now
		return p, ""
	}

	if held, ok := r.reserved[key]; ok && now.Before(held.expires) {
		if held.ip != from.Addr() {
			logf("Rejected username %s from %s: reserved for %s", pkt.username, from, held.ip)
			return nil, "USERNAME_TAKEN"
		}
		logf("Restored reserved username %s for %s", pkt.username, from)
	}

	// A client that already has an id keeps it, so a server restart does not change ids.
	id := pkt.playerID
	if id > 0 {
		if owner := r.playerByID(id); owner != nil {
			logf("Rejected username %s from %s: id %d belongs to %s", pkt.username, from, id, owner.username)
			return nil, "ID_TAKEN"
		}
	} else {
		for r.playerByID(r.nextID) != nil {
			r.nextID++
		}
		id = r.nextID
	}
	r.nextID = max(r.nextID, id+1)

	delete(r.reserved, key)
	p := &player{id: id, username: pkt.username, addr: from, lastSeen: now}
	r.players[key] = p
	logf("Accepted username %s id=%d for %s", p.username, p.id, from)
	return p, ""
}

func (r *relay) playerByID(id int) *player {
	for _, p := range r.players {
		if p.id == id {
			return p
		}
	}
	return nil
}

func (r *relay) timeOut(key string, p *player, now time.Time) {
	delete(r.players, key)
	r.reserved[key] = reservation{username: p.username, ip: p.addr.Addr(), expires: now.Add(usernameHold)}
	logf("Timed out player %s; reserving username for %s to IP %s", p.username, usernameHold, p.addr.Addr())
}

// cleanup drops silent players and expired username reservations.
func (r *relay) cleanup() {
	r.mu.Lock()
	defer r.mu.Unlock()

	now := r.now()
	for key, p := range r.players {
		if now.Sub(p.lastSeen) > playerTimeout {
			r.timeOut(key, p, now)
		}
	}
	for key, held := range r.reserved {
		if !now.Before(held.expires) {
			delete(r.reserved, key)
			logf("Released reserved username %s for IP %s", held.username, held.ip)
		}
	}
}

// tick re-sends everyone's latest state to everyone, the sender included: a client
// learns its own id from its echo.
func (r *relay) tick() {
	r.mu.Lock()
	defer r.mu.Unlock()

	for _, p := range r.players {
		for slot, body := range p.state {
			if body == "" {
				continue
			}
			data := buildPacket(slotOpcodes[slot], p.id, p.username, body)
			if len(data) > largePacketBytes && !p.warned[slot] {
				p.warned[slot] = true
				logf("Large packet: opcode=%s user=%s bytes=%d (may be fragmented)", slotOpcodes[slot], p.username, len(data))
			}
			r.broadcast(data, netip.AddrPort{})
		}
	}
	r.stats.ticks++
	r.stats.lastTick = r.now()
}

// broadcast sends to every player except the one at skip (zero value: to everyone).
func (r *relay) broadcast(data []byte, skip netip.AddrPort) {
	for _, p := range r.players {
		if p.addr == skip {
			continue
		}
		if err := r.send(data, p.addr); err != nil {
			r.stats.failures++
			continue
		}
		r.stats.sent++
	}
}

func (r *relay) sendTo(to netip.AddrPort, text string) {
	if err := r.send([]byte(text), to); err != nil {
		r.stats.failures++
	}
}

// kick removes the player with this name, or else the first one with this IP.
func (r *relay) kick(who string) (*player, bool) {
	r.mu.Lock()
	defer r.mu.Unlock()

	p := r.find(who)
	if p == nil {
		return nil, false
	}
	r.remove(p, "Kicked by server")
	return p, true
}

// kickIP removes every player at an address and returns their names.
func (r *relay) kickIP(ip netip.Addr, reason string) []string {
	r.mu.Lock()
	defer r.mu.Unlock()

	var names []string
	for _, p := range r.players {
		if p.addr.Addr() == ip {
			names = append(names, p.username)
			r.remove(p, reason)
		}
	}
	return names
}

func (r *relay) remove(p *player, reason string) {
	delete(r.players, usernameKey(p.username))
	r.sendTo(p.addr, "KICK\t"+reason)
}

func (r *relay) find(who string) *player {
	if p := r.players[usernameKey(who)]; p != nil {
		return p
	}
	if ip, ok := parseIP(who); ok {
		for _, p := range r.players {
			if p.addr.Addr() == ip {
				return p
			}
		}
	}
	return nil
}

func (r *relay) addrOf(who string) (netip.Addr, bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if p := r.find(who); p != nil {
		return p.addr.Addr(), true
	}
	return netip.Addr{}, false
}

// snapshot returns copies of all players sorted by name, and the counters.
func (r *relay) snapshot() ([]player, int, relayStats) {
	r.mu.Lock()
	defer r.mu.Unlock()

	players := make([]player, 0, len(r.players))
	for _, p := range r.players {
		players = append(players, *p)
	}
	slices.SortFunc(players, func(a, b player) int {
		return cmp.Compare(usernameKey(a.username), usernameKey(b.username))
	})
	return players, len(r.reserved), r.stats
}

// receive feeds datagrams to the relay until the socket is closed.
func (r *relay) receive(conn *net.UDPConn) {
	buf := make([]byte, 65535)
	for {
		n, from, err := conn.ReadFromUDPAddrPort(buf)
		if errors.Is(err, net.ErrClosed) {
			return
		}
		if err != nil {
			// Windows reports an earlier send to a player who has left as a read error.
			time.Sleep(time.Millisecond)
			continue
		}
		r.handle(netip.AddrPortFrom(from.Addr().Unmap(), from.Port()), string(buf[:n]))
	}
}

// run drives the periodic work until done is closed.
func (r *relay) run(done <-chan struct{}) {
	broadcast := time.NewTicker(broadcastInterval)
	cleanup := time.NewTicker(time.Second)
	heartbeat := time.NewTicker(heartbeatInterval)
	defer broadcast.Stop()
	defer cleanup.Stop()
	defer heartbeat.Stop()

	for {
		select {
		case <-done:
			return
		case <-broadcast.C:
			r.tick()
		case <-cleanup.C:
			r.cleanup()
		case <-heartbeat.C:
			players, _, stats := r.snapshot()
			logf("Heartbeat: players=%d packetsSent=%d sendFailures=%d", len(players), stats.sent, stats.failures)
		}
	}
}
