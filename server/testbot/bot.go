package main

import (
	"math"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

type vec struct{ x, y, z float64 }

type event struct {
	seq           int
	kind, payload string
}

// monster is a shared monster the bot runs (monsterSync.ws).
type monster struct {
	gid   string
	gen   int
	offer string // who should take it over
	hint  string
	off   vec // relative to the followed player
	head  float64
	act   int // 0 idle, 1 moving, 2 attacking, 3 dead
	hp    float64
	gone  time.Time // when it died; reported as dead for 2 s
}

// clearedPlace is a camp the bot pretends to have cleared in its own save.
type clearedPlace struct {
	marker string
	x, y   float64
}

type bot struct {
	name string
	send func(string)

	mu      sync.Mutex
	verbose bool

	// The followed player.
	follow, leader string
	pos            vec
	posW           float64
	heading        float64
	area           int
	hasPos         bool
	inCombat       bool
	packetsIn      int

	offset       vec // where the bot stands relative to them
	assisting    bool
	assistAmount float64

	mirrorGear     bool
	gear           string // 12 tab-joined item names, "" until captured
	half1A, half1B []string

	moveSeq, update1Seq      int
	lastUpdate1, lastUpdate4 time.Time

	killSeq, dmgSeq       int
	killFields, dmgFields string
	seenKill, seenDmg     int

	devSeq   int
	devCmd   string
	devQueue []string // one per UPDATE4, so quick commands do not overwrite each other

	mons       []*monster
	monCounter int
	taking     bool              // accept monsters the player offers
	theirs     map[string]string // last seen "gen offer" of each monster they run
	jitter     bool
	cleared    []clearedPlace
	needed     map[string]bool // monsters of theirs we already asked about

	// Reliable event channel (eventChannel.ws).
	epoch, nextSeq           int
	queue                    []event
	headSent                 time.Time
	peerAcked                int // highest of our seqs the followed player acked
	peerEpoch, peerSeq       int // their launch id, and the highest of their seqs we applied
	questListVer             int
	lastQuest, lastQuestList string // last quest and quest-list payloads, resent after their game restarts
}

func newBot(name string, send func(string)) *bot {
	// Time based, so a restarted bot is always above what a running game already applied.
	now := int(time.Now().Unix())
	return &bot{
		name: name, send: send,
		posW: 1, area: 1,
		offset:    vec{x: 3}, // far enough to tell a bite on the ghost from one on you
		assisting: true, assistAmount: 150,
		mirrorGear: true,
		moveSeq:    1, update1Seq: 1,
		killFields: "0\tnone\t0\t0\t0", dmgFields: "0\tnone\t0\t0\t0\t0",
		seenKill: -1, seenDmg: -1,
		devSeq: now % 100_000_000, devCmd: "none",
		theirs: map[string]string{}, needed: map[string]bool{},
		epoch: 1 + now%999_999, peerEpoch: -1,
	}
}

// ---------------------------------------------------------------- receiving

func (b *bot) packet(msg string, now time.Time) {
	parts := strings.Split(msg, "\t")
	b.mu.Lock()
	defer b.mu.Unlock()
	b.packetsIn++

	if len(parts) < 3 {
		if b.verbose || parts[0] == "ERROR" || parts[0] == "KICK" {
			logf("<< %s", msg)
		}
		return
	}
	opcode, user := parts[0], parts[2]
	if user == b.name {
		return // the server sends our own packets back too
	}
	if b.verbose {
		logf("<< %s", msg)
	}
	if b.follow == "" {
		b.follow = user
		logf("now following first seen player: %s", user)
	}
	if user != b.follow {
		return
	}
	if b.leader == "" {
		b.leader = user
		logf("party leader = %s", b.leader)
	}

	switch opcode {
	case "MOVE":
		// op id user seq x y z w heading speed area
		if len(parts) >= 11 {
			b.pos = vec{float(parts[4]), float(parts[5]), float(parts[6])}
			b.posW, b.heading, b.area = float(parts[7]), float(parts[8]), int(float(parts[10]))
			b.hasPos = true
		}
	case "UPDATE1A", "UPDATE1B":
		b.captureGear(opcode, parts)
		// op id user updSeq movSeq, then fields; field 10 is inCombat
		if opcode == "UPDATE1A" && len(parts) >= 16 {
			if combat := strings.EqualFold(parts[15], "true"); combat != b.inCombat {
				b.inCombat = combat
				logf("%s in combat: %v (assist %v)", user, combat, b.assisting)
			}
		}
	case "UPDATE4":
		// op id user, then fields: field k is parts[3+k]
		if len(parts) >= 30 {
			b.readCombat(user, parts[3:])
		}
		if len(parts) >= 37 {
			b.readEvents(user, parts[3:], now)
		}
		if len(parts) >= 38 {
			b.readMonsters(user, parts[3:], now)
		}
	}
}

func (b *bot) readCombat(user string, f []string) {
	if seq := integer(f[16]); seq != b.seenKill {
		if b.seenKill >= 0 && seq > 0 {
			logf("KILL report #%d from %s: %s at (%s,%s)", seq, user, f[17], f[18], f[19])
			if m := b.monsterByHint(f[17]); m != nil {
				m.act, m.hp, m.gone = 3, 0, time.Now()
			}
		}
		b.seenKill = seq
	}
	if seq := integer(f[21]); seq != b.seenDmg {
		if b.seenDmg >= 0 && seq > 0 {
			logf("DMG report #%d from %s: %s amount=%s", seq, user, f[22], f[26])
			if m := b.monsterByHint(f[22]); m != nil && m.act != 3 {
				m.hp = max(m.hp-0.1, 0.05) // the bot does not know its real health
			}
		}
		b.seenDmg = seq
	}
}

func (b *bot) monsterByHint(hint string) *monster {
	_, gid, _ := strings.Cut(hint, "#")
	for _, m := range b.mons {
		if m.gid == gid {
			return m
		}
	}
	return nil
}

// readMonsters logs who runs what, takes over offered monsters ("take on"), and lets go
// of ours when the player reports a higher generation.
func (b *bot) readMonsters(user string, f []string, now time.Time) {
	count := integer(f[34])
	seen := map[string]string{}
	for k := 0; k < count && len(f) >= 45+10*k; k++ {
		e := f[35+10*k : 45+10*k]
		gid, gen, offer := e[0], integer(e[1]), e[2]
		seen[gid] = e[1] + " " + offer
		if old, ok := b.theirs[gid]; !ok {
			logf("%s runs %s '%s' gen %d hp %s", user, gid, e[3], gen, e[9])
		} else if old != seen[gid] {
			logf("%s: %s gen %d offered to %s", user, gid, gen, offer)
		}

		if m := b.monsterByHint("#" + gid); m != nil {
			if gen > m.gen {
				logf("%s took %s over (gen %d -> %d)", user, gid, m.gen, gen)
				b.mons = slices.DeleteFunc(b.mons, func(o *monster) bool { return o == m })
			}
			continue
		}
		for _, c := range b.cleared {
			if !b.needed[gid] && e[8] != "3" && math.Hypot(float(e[4])-c.x, float(e[5])-c.y) < 45 {
				b.needed[gid] = true
				b.queueEvent("need", user+"|"+gid+"|"+c.marker)
			}
		}
		if b.taking && offer == b.name && e[8] != "3" {
			logf("taking %s over (gen %d)", gid, gen+1)
			b.mons = append(b.mons, &monster{
				gid: gid, gen: gen + 1, hint: e[3], act: 1, hp: float(e[9]), head: float(e[7]),
				off: vec{float(e[4]) - b.pos.x, float(e[5]) - b.pos.y, 0},
			})
		}
	}
	for gid := range b.theirs {
		if _, ok := seen[gid]; !ok {
			logf("%s no longer runs %s", user, gid)
		}
	}
	b.theirs = seen
}

func (b *bot) readEvents(user string, f []string, now time.Time) {
	for _, ack := range strings.Split(f[33], "/") {
		a := strings.Split(ack, ":")
		if len(a) == 3 && a[0] == b.name && a[1] == strconv.Itoa(b.epoch) {
			b.peerAcked = max(b.peerAcked, integer(a[2]))
		}
	}

	epoch, seq := integer(f[29]), integer(f[30])
	if epoch <= 0 {
		return
	}
	if epoch != b.peerEpoch {
		if b.peerEpoch > 0 {
			logf("%s restarted (event epoch %d -> %d)", user, b.peerEpoch, epoch)
			if b.lastQuestList != "" {
				b.queueQuestList()
			}
			if b.lastQuest != "" {
				b.queueEvent("quest", b.lastQuest)
			}
		}
		b.peerEpoch = epoch
		b.peerSeq = max(seq-1, 0)
	}
	if seq <= b.peerSeq {
		return
	}
	if seq > b.peerSeq+1 {
		logf("event gap from %s: %d -> %d", user, b.peerSeq, seq)
	}
	b.peerSeq = seq
	kind, payload := f[31], f[32]
	if hit, ok := strings.CutPrefix(payload, b.name+"|"); ok && kind == "hit" {
		logf("HIT on my ghost (event #%d from %s): %s", seq, user, hit)
		return
	}
	logf("EVENT #%d from %s: %s %s", seq, user, kind, payload)

	// They have no copy of a monster the bot runs: say how to create one, as a real
	// game does (clearedPlaces.ws).
	if need := strings.Split(payload, "|"); kind == "need" && len(need) == 3 && need[0] == b.name {
		if m := b.monsterByHint("#" + need[1]); m != nil && m.act != 3 {
			b.queueEvent("copy", user+"|"+m.gid+"|characters\\npc_entities\\monsters\\"+m.hint+"_lvl1.w2ent|none")
		}
	}
}

// captureGear copies the followed player's items (UPDATE1 fields 50-61): with none, the
// ghost in their game renders as a bare neck. The two halves share their sequence number.
func (b *bot) captureGear(opcode string, parts []string) {
	if opcode == "UPDATE1A" {
		b.half1A = parts
	} else {
		b.half1B = parts
	}
	if len(b.half1A) < 5 || len(b.half1B) < 5 || b.half1A[3] != b.half1B[3] {
		return
	}
	fields := append(append([]string{}, b.half1A[5:]...), b.half1B[5:]...)
	if len(fields) < 62 {
		return
	}
	if gear := strings.Join(fields[50:62], "\t"); gear != b.gear {
		b.gear = gear
		logf("mirroring gear: %s", strings.ReplaceAll(gear, "\t", " "))
	}
}

// ---------------------------------------------------------------- sending

func (b *bot) tick(now time.Time) {
	b.mu.Lock()
	defer b.mu.Unlock()

	if !b.hasPos {
		// The server only talks to endpoints it has heard from.
		if now.Sub(b.lastUpdate1) >= 500*time.Millisecond {
			b.lastUpdate1 = now
			b.send(join("MOVE", b.name, b.moveSeq, "0\t0\t0\t1\t0\t0\t1"))
			b.moveSeq++
		}
		return
	}

	pos := join(b.pos.x+b.offset.x, b.pos.y+b.offset.y, b.pos.z, b.posW)
	move := b.moveSeq
	b.moveSeq++
	b.send(join("MOVE", b.name, move, pos, b.heading, 0, b.area))

	if now.Sub(b.lastUpdate1) >= 500*time.Millisecond {
		b.lastUpdate1 = now
		b.send(join("UPDATE1A", b.name, b.update1Seq, move, b.update1Fields(pos)))
		b.send(join("UPDATE1B", b.name, b.update1Seq, move))
		b.update1Seq++
	}
	if now.Sub(b.lastUpdate4) >= 250*time.Millisecond && b.leader != "" {
		b.lastUpdate4 = now
		b.send(b.update4(now))
	}
}

// update1Fields is the full player state (WO_ApplyUpdate1 in client.ws). UPDATE1 is the
// only packet that makes a game create the remote player.
func (b *bot) update1Fields(pos string) string {
	gear := b.gear
	if !b.mirrorGear || gear == "" {
		gear = strings.TrimSuffix(strings.Repeat("none\t", 12), "\t")
	}
	return join(
		pos, 0, 0, b.area, // 0-6: position heading speed area
		"true\tnone\tnone\tfalse\tfalse\tExploration\t0",   // 7-13: inGame held offhand inCombat swimming state lastJump
		"0\t0\tfalse\tfalse\t0\t0\t0\t0\tfalse",            // 14-22: jump climb diving falling light heavy dodge roll guarded
		"0\t0\t0\tfalse\t0\t0",                             // 23-28: hit parry finisher finisherMonster sign lastSign
		"false\tfalse\t0\tfalse\tfalse\tnone\tfalse\ttrue", // 29-36: sailing mounted horseSpeed crossbow ladder state bomb alive
		"-1\t0\t0\tnone\tnone",                             // 37-41: emote emoteTime chatTime chat (unused)
		"0\t100\tfalse\tfalse\tfalse\tnone\t0\t0",          // 42-49: yaw stamina swirl rend channel menu actionTime action
		gear,                               // 50-61
		"false\t0\tnone\tnone\t0\t0\tnone", // 62-68: riding ridingId tradeTo tradeItem price flag horse
	)
}

func (b *bot) update4(now time.Time) string {
	if len(b.devQueue) > 0 {
		b.devSeq++
		b.devCmd, b.devQueue = b.devQueue[0], b.devQueue[1:]
		logf("dev cmd #%d sent: %s", b.devSeq, b.devCmd)
	}
	b.mons = slices.DeleteFunc(b.mons, func(m *monster) bool {
		return m.act == 3 && now.Sub(m.gone) > 2*time.Second
	})
	// The game drops an UPDATE4 equal to the previous one, so a fixed report would go
	// silent: move it 1 cm back and forth.
	wobble := 0.01
	if b.jitter = !b.jitter; b.jitter {
		wobble = -wobble
	}
	monsters := strconv.Itoa(len(b.mons))
	for _, m := range b.mons {
		monsters = join(monsters, m.gid, m.gen, orDefault(m.offer, "none"), m.hint,
			b.pos.x+m.off.x+wobble, b.pos.y+m.off.y, b.pos.z, m.head, m.act, m.hp)
	}
	return join("UPDATE4", b.name,
		"true", b.leader, "none", 0, 0, 0, 0, // 0-6: inParty joinedParty weather day hour minute second
		"-1\t0\tnone\tfalse", "0\t0\t0\t0\t100", // 7-15: dialog, dyes, health
		b.killFields, b.dmgFields, b.devSeq, b.devCmd, // 16-28
		b.eventFields(now), monsters) // 29-33, 34+
}

// eventFields repeats the oldest event until it is acked or 5 s old.
func (b *bot) eventFields(now time.Time) string {
	for len(b.queue) > 0 && !b.headSent.IsZero() {
		head := b.queue[0]
		if b.peerAcked >= head.seq {
			logf("event #%d acked by %s", head.seq, b.follow)
		} else if now.Sub(b.headSent) > 5*time.Second {
			logf("event #%d given up (no ack in 5 s)", head.seq)
		} else {
			break
		}
		b.queue, b.headSent = b.queue[1:], time.Time{}
	}
	head := "0\tnone\tnone"
	if len(b.queue) > 0 {
		if b.headSent.IsZero() {
			b.headSent = now
		}
		head = join(b.queue[0].seq, b.queue[0].kind, b.queue[0].payload)
	}
	ack := "none"
	if b.peerEpoch > 0 {
		ack = b.follow + ":" + strconv.Itoa(b.peerEpoch) + ":" + strconv.Itoa(b.peerSeq)
	}
	return join(b.epoch, head, ack)
}

func (b *bot) queueEvent(kind, payload string) {
	b.nextSeq++
	b.queue = append(b.queue, event{b.nextSeq, kind, payload})
	logf("event #%d queued: %s %s", b.nextSeq, kind, payload)
}

func (b *bot) queueQuestList() {
	b.questListVer++
	b.queueEvent("qlist", strconv.Itoa(b.questListVer)+b.lastQuestList)
}

func (b *bot) assist() {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.assisting && b.inCombat && b.hasPos {
		b.emitDamage(b.assistAmount)
	}
}

func (b *bot) emitKill() {
	b.killSeq++
	b.killFields = join(b.killSeq, "none", b.pos.x, b.pos.y, b.pos.z)
	logf("kill event #%d at followed position", b.killSeq)
}

func (b *bot) emitDamage(amount float64) {
	b.dmgSeq++
	b.dmgFields = join(b.dmgSeq, "none", b.pos.x, b.pos.y, b.pos.z, amount)
	logf("damage event #%d (%s) at followed position", b.dmgSeq, num(amount))
}

// ---------------------------------------------------------------- commands

const help = `commands:
  follow <name> | party <name> | lead | offset <x> <y> | gear on|off
  kill | dmg <amount> | killin <sec> | dmgin <sec> <amount> | assist on|off [amount]
  spawnmon [hint] [offX] [offY] [state] [heading] | monmove <x> <y> | monstate <0|1|2|3> | monheading <deg> | monhp <0..1> | stopmon
  take on|off   take over monsters the player offers
  cleared [marker] [x] [y] | killed <monster> [x] [y]   report a cleared place or a kill at player + offset
  give          offer all the bot's monsters to the player
  hitme <amount> | questme [key] [objective...] | questlistme
  say <text>    show a message in the player's game
  spawn [template] [count] [dist] | cmd <verb> [args...] | lobbies | log on|off | status | quit
dev verbs (devCmd.ws): spawn, dbg, nudgetest, killnearest, dmgnearest, puppet, puppetmode, aggro, ...`

func (b *bot) command(line string) {
	args := strings.Fields(line)
	if len(args) == 0 {
		return
	}
	verb := strings.ToLower(args[0])
	args = args[1:]
	arg := func(i int, def string) string {
		if i < len(args) {
			return args[i]
		}
		return def
	}
	number := func(i int, def float64) float64 {
		v, err := strconv.ParseFloat(arg(i, num(def)), 64)
		if err != nil {
			logf("'%s' is not a number, using %s", arg(i, ""), num(def))
			return def
		}
		return v
	}

	b.mu.Lock()
	defer b.mu.Unlock()

	switch verb {
	case "kill", "dmg", "killin", "dmgin", "hitme", "questme":
		if !b.hasPos {
			logf("no position known yet")
			return
		}
	}

	switch verb {
	case "quit", "exit":
		os.Exit(0)
	case "follow":
		b.follow = arg(0, b.follow)
		logf("following %s", b.follow)
	case "party":
		b.leader = arg(0, b.leader)
		logf("party leader = %s", b.leader)
	case "lead":
		// Lead our own party: a game that joins it takes the guest side of a fight.
		b.leader = b.name
		logf("leading my own party")
	case "offset":
		b.offset.x, b.offset.y = number(0, b.offset.x), number(1, b.offset.y)
		logf("follow offset = (%s,%s)", num(b.offset.x), num(b.offset.y))
	case "gear":
		b.mirrorGear = !strings.EqualFold(arg(0, "on"), "off")
		logf("gear mirroring %v", b.mirrorGear)

	case "kill":
		b.emitKill()
	case "dmg":
		b.emitDamage(number(0, 100))
	case "killin":
		b.after(number(0, 5), b.emitKill)
	case "dmgin":
		amount := number(1, 100)
		b.after(number(0, 5), func() { b.emitDamage(amount) })
	case "assist":
		b.assisting = strings.EqualFold(arg(0, "off"), "on")
		b.assistAmount = number(1, b.assistAmount)
		logf("assist mode %v (%s damage every 2 s while you fight)", b.assisting, num(b.assistAmount))

	case "spawnmon":
		// The bot claims a monster; the game binds it to its nearest copy of that name.
		b.monCounter++
		m := &monster{
			gid: b.name + "-" + strconv.Itoa(b.epoch) + "-" + strconv.Itoa(b.monCounter), gen: 1,
			hint: arg(0, "none"), off: vec{x: number(1, 5), y: number(2, 0)},
			act: int(number(3, 0)), head: number(4, 0), hp: 1,
		}
		b.mons = append(b.mons, m)
		logf("running monster %s '%s' at player + (%s,%s) state=%d heading=%s", m.gid, m.hint, num(m.off.x), num(m.off.y), m.act, num(m.head))
	case "monstate", "monheading", "monhp":
		for _, m := range b.mons {
			switch verb {
			case "monstate":
				if m.act = int(number(0, 0)); m.act == 3 {
					m.hp, m.gone = 0, time.Now()
				}
			case "monheading":
				m.head = number(0, 0)
			case "monhp":
				m.hp = number(0, 1)
			}
		}
		logf("%s %s on %d monsters", verb, arg(0, ""), len(b.mons))
	case "monmove":
		for _, m := range b.mons {
			m.off.x, m.off.y = number(0, m.off.x), number(1, m.off.y)
		}
		logf("moved %d monsters to player + (%s,%s)", len(b.mons), arg(0, "?"), arg(1, "?"))
	case "stopmon":
		b.mons = nil
		logf("stopped running monsters")
	case "cleared", "killed":
		// Tell the player's game that the bot cleared a marker or killed one monster.
		if !b.hasPos {
			logf("no position known yet")
			return
		}
		what := arg(0, "bot_camp")
		x, y := b.pos.x+number(1, 0), b.pos.y+number(2, 0)
		b.queueEvent(verb, b.follow+"|"+what+"|"+num(x)+"|"+num(y)+"|"+num(b.pos.z))
		if verb == "cleared" {
			b.cleared = append(b.cleared, clearedPlace{what, x, y})
		}
	case "take":
		b.taking = strings.EqualFold(arg(0, "on"), "on")
		logf("taking offered monsters: %v", b.taking)
	case "give":
		for _, m := range b.mons {
			m.offer = b.follow
		}
		logf("offering %d monsters to %s", len(b.mons), b.follow)

	case "hitme":
		// A physical hit (type code 1) by whatever hostile is nearest to the player.
		b.queueEvent("hit", b.follow+"|1:"+num(number(0, 100))+"|none|"+b.at(0))
	case "questme":
		// Pretend the bot tracks a quest with a pin 20 m east of the player (questShare.ws).
		key := arg(0, "bot_fake_quest")
		title := map[string]string{"bot_side_1": "The~Bot's~Errand", "bot_contract_1": "Contract:~Wolves~of~the~Bot"}[key]
		objective := "Follow~the~bot"
		if len(args) > 1 {
			objective = strings.Join(args[1:], "~")
		}
		b.lastQuest = key + "|bot_fake_objective|" + orDefault(title, "Bot~Test~Quest") + "|" + objective + "|" + areaName(b.area) +
			"|" + num(b.pos.x+20) + "|" + num(b.pos.y) + "|1"
		b.queueEvent("quest", b.lastQuest)
	case "questlistme":
		// Three active quests: one the player shares, two only the bot has (partyQuests.ws).
		b.lastQuestList = "|0|1|" +
			"Q001~Find~Yennefer^Lilac~and~Gooseberries^0;" +
			"bot_side_1^The~Bot's~Errand^2^2@Find~the~bot's~sword#1@Return~the~sword~to~the~bot;" +
			"bot_contract_1^Contract:~Wolves~of~the~Bot^3^1@Kill~wolves~2/5"
		b.queueQuestList()

	case "spawn":
		b.dev("spawn", arg(0, "wolf"), arg(1, "1"), arg(2, "4"))
	case "say":
		// Shown in the player's game; the wire has no spaces.
		b.dev("dbg", strings.ReplaceAll(strings.Join(args, "~"), "|", "/"))
	case "cmd":
		if len(args) == 0 {
			logf("usage: cmd <verb> [args...]")
			return
		}
		b.dev(args...)
	case "lobbies":
		go listLobbies(3 * time.Second)
	case "log":
		b.verbose = strings.EqualFold(arg(0, "off"), "on")
		logf("full logging %v", b.verbose)
	case "status":
		logf("follow=%s party=%s pos=(%s) area=%d offset=(%s,%s) packetsIn=%d", b.follow, b.leader, b.at(0), b.area, num(b.offset.x), num(b.offset.y), b.packetsIn)
	case "help":
		logf("%s", help)
	default:
		logf("unknown command (try 'help')")
	}
}

// dev queues a command for the game to run (devCmd.ws).
func (b *bot) dev(args ...string) {
	if b.leader == "" {
		logf("dev cmd ignored: not in a party yet (no player followed)")
		return
	}
	b.devQueue = append(b.devQueue, strings.Join(args, "|"))
	logf("dev cmd queued: %s (%d pending)", strings.Join(args, "|"), len(b.devQueue))
}

func (b *bot) after(seconds float64, do func()) {
	logf("in %s s: alt-tab into the game!", num(seconds))
	time.AfterFunc(time.Duration(seconds*float64(time.Second)), func() {
		b.mu.Lock()
		defer b.mu.Unlock()
		do()
	})
}

func (b *bot) at(east float64) string {
	return num(b.pos.x+east) + "|" + num(b.pos.y) + "|" + num(b.pos.z)
}

// areaName maps the wire's area number to the name the Remastered scripts use.
func areaName(area int) string {
	names := map[int]string{
		1: "AN_NMLandNovigrad", 2: "AN_Skellige_ArdSkellig", 3: "AN_Kaer_Morhen", 4: "AN_Prologue_Village",
		5: "AN_Wyzima", 6: "AN_Island_of_Myst", 7: "AN_Spiral", 8: "AN_Prologue_Village_Winter", 9: "AN_Velen", 11: "AN_Bob",
	}
	return orDefault(names[area], "none")
}

func join(parts ...any) string {
	out := make([]string, len(parts))
	for i, p := range parts {
		switch v := p.(type) {
		case string:
			out[i] = v
		case int:
			out[i] = strconv.Itoa(v)
		case float64:
			out[i] = num(v)
		}
	}
	return strings.Join(out, "\t")
}

func float(s string) float64 { v, _ := strconv.ParseFloat(s, 64); return v }
func integer(s string) int   { v, _ := strconv.Atoi(s); return v }
