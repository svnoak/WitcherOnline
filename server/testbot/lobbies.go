package main

import (
	"context"
	"net"
	"strings"
	"syscall"
	"time"
)

const discoveryPort = ":40001"

// listLobbies prints the lobby beacons heard on the LAN. The address is shared, because a
// game on this machine listens on the same port.
func listLobbies(wait time.Duration) {
	lc := net.ListenConfig{Control: func(_, _ string, c syscall.RawConn) error {
		var err error
		if e := c.Control(func(fd uintptr) { err = reuseAddress(fd) }); e != nil {
			return e
		}
		return err
	}}
	conn, err := lc.ListenPacket(context.Background(), "udp4", discoveryPort)
	if err != nil {
		logf("lobbies: %v", err)
		return
	}
	defer conn.Close()
	conn.SetReadDeadline(time.Now().Add(wait))

	seen := map[string]bool{}
	buf := make([]byte, 1024)
	for {
		n, from, err := conn.ReadFrom(buf)
		if err != nil {
			break
		}
		line := strings.ReplaceAll(string(buf[:n]), "\t", "|")
		if !seen[line] {
			seen[line] = true
			logf("lobby beacon: %s -> %s", from, line)
		}
	}
	if len(seen) == 0 {
		logf("lobby beacon: none heard")
	}
}
