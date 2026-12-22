package main

import (
	"strconv"
	"strings"
)

// Wire format: OPCODE \t [playerId \t] username \t field \t field ...
// Tabs, newlines and backslashes inside a field are backslash-escaped, so the fields
// can be relayed verbatim without being decoded. New fields need no server change.

// State opcodes whose latest value is kept per player and re-sent on every tick.
const (
	slotUpdate1A = iota
	slotUpdate1B
	slotUpdate2A
	slotUpdate2B
	slotUpdate3
	slotUpdate4
	slotCount
)

const opMove = "MOVE"

var slotOpcodes = [slotCount]string{"UPDATE1A", "UPDATE1B", "UPDATE2A", "UPDATE2B", "UPDATE3", "UPDATE4"}

type packet struct {
	opcode   string
	slot     int // index into slotOpcodes, -1 for MOVE
	playerID int // 0 if the client does not know its id yet
	username string
	body     string // still-escaped fields, joined by tabs
}

// parsePacket reports false for anything that is not a player update. The username may
// be empty; the caller answers that with an error.
func parsePacket(msg string) (packet, bool) {
	opcode, rest, ok := strings.Cut(msg, "\t")
	if !ok {
		return packet{}, false
	}

	p := packet{opcode: opcode, slot: -1}
	if opcode != opMove {
		for i, name := range slotOpcodes {
			if name == opcode {
				p.slot = i
			}
		}
		if p.slot < 0 {
			return packet{}, false
		}
	}

	first, tail, more := strings.Cut(rest, "\t")
	if more && isInteger(strings.TrimSpace(first)) {
		id, err := strconv.ParseInt(strings.TrimSpace(first), 10, 32)
		if err == nil && id > 0 {
			p.playerID = int(id)
		}
		first, tail, _ = strings.Cut(tail, "\t")
	}

	p.username = strings.TrimSpace(unescapeField(first))
	p.body = tail
	return p, true
}

func buildPacket(opcode string, playerID int, username, body string) []byte {
	return []byte(opcode + "\t" + strconv.Itoa(playerID) + "\t" + escapeField(username) + "\t" + body)
}

func isInteger(s string) bool {
	s = strings.TrimPrefix(s, "-")
	if s == "" {
		return false
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

var fieldEscaper = strings.NewReplacer("\\", "\\\\", "\t", "\\t", "\n", "\\n", "\r", "\\r")
var fieldUnescaper = strings.NewReplacer("\\\\", "\\", "\\t", "\t", "\\n", "\n", "\\r", "\r")

func escapeField(s string) string   { return fieldEscaper.Replace(s) }
func unescapeField(s string) string { return fieldUnescaper.Replace(s) }

// field returns the i-th field of a body, or "" if there is none.
func field(body string, i int) string {
	fields := strings.Split(body, "\t")
	if i >= len(fields) {
		return ""
	}
	return strings.TrimSpace(unescapeField(fields[i]))
}
