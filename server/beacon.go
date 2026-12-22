package main

import (
	"fmt"
	"net"
	"time"
)

const (
	beaconPort     = 40001
	beaconInterval = 2 * time.Second
)

func beaconMessage(lobbyName string, port, players int) string {
	return fmt.Sprintf("WOLOBBY\t1\t%s\t%d\t%d", escapeField(lobbyName), port, players)
}

// announce broadcasts the lobby on the local network so games can list it.
func (r *relay) announce(conn *net.UDPConn, lobbyName string, port int, done <-chan struct{}) {
	to := &net.UDPAddr{IP: net.IPv4bcast, Port: beaconPort}
	ticker := time.NewTicker(beaconInterval)
	defer ticker.Stop()

	failed := false
	for {
		players, _, _ := r.snapshot()
		_, err := conn.WriteToUDP([]byte(beaconMessage(lobbyName, port, len(players))), to)
		if err != nil && !failed {
			logf("LAN announcement failed: %v", err)
		}
		failed = err != nil

		select {
		case <-done:
			return
		case <-ticker.C:
		}
	}
}
