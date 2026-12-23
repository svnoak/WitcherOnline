// Command server relays player state between Witcher Online clients over UDP.
package main

import (
	"context"
	"flag"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/signal"
	"path/filepath"
	"time"
)

func logf(format string, args ...any) {
	fmt.Printf("["+time.Now().Format("15:04:05")+" INFO]: "+format+"\n", args...)
}

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}

func run() error {
	defaultDir := "."
	if exe, err := os.Executable(); err == nil {
		defaultDir = filepath.Dir(exe)
	}
	dir := flag.String("dir", defaultDir, "folder with server.properties and the ban and whitelist files")
	port := flag.Int("port", 0, "UDP port (default: server.properties, then 40000)")
	lobby := flag.String("lobby", "", "announce the server on the LAN under this name")
	host := flag.String("host", "", "username of the hosting player, whose party guests join")
	attached := flag.Bool("attached", false, "stop when standard input closes")
	flag.Parse()

	cfg, err := loadConfig(filepath.Join(*dir, "server.properties"))
	if err != nil {
		return err
	}
	if *port != 0 {
		cfg.port = *port
	}
	if *lobby != "" {
		cfg.lobbyName = *lobby
	}
	if *host != "" {
		cfg.hostName = *host
	}

	banned, err := loadIPSet(filepath.Join(*dir, "banned-players.json"))
	if err != nil {
		return err
	}
	whitelisted, err := loadIPSet(filepath.Join(*dir, "whitelisted-players.json"))
	if err != nil {
		return err
	}

	conn, err := net.ListenUDP("udp", &net.UDPAddr{Port: cfg.port})
	if err != nil {
		return err
	}
	defer conn.Close()

	send := func(data []byte, to netip.AddrPort) error {
		_, err := conn.WriteToUDPAddrPort(data, to)
		return err
	}
	access := &accessList{banned: banned, whitelisted: whitelisted, whitelistOnly: cfg.whitelist}
	r := newRelay(send, access, cfg.hostName)

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()

	if cfg.svgEnabled {
		listener, err := net.Listen("tcp", fmt.Sprintf(":%d", cfg.svgPort))
		if err != nil {
			return err
		}
		font := filepath.Join(*dir, "assets", "status", "status-font.woff2")
		status := &http.Server{Handler: statusHandler(r, font), ReadHeaderTimeout: 5 * time.Second}
		go status.Serve(listener)
		defer status.Close()
		logf("Status: http://127.0.0.1:%d/status.svg", cfg.svgPort)
	}

	if cfg.lobbyName != "" {
		beacon, err := net.ListenUDP("udp4", nil)
		if err != nil {
			return err
		}
		defer beacon.Close()
		go r.announce(beacon, cfg.lobbyName, cfg.port, ctx.Done())
		logf("Announcing lobby %q on the local network", cfg.lobbyName)
	}

	go r.receive(conn)
	go r.run(ctx.Done())
	go func() {
		if console(r, os.Stdin) || *attached {
			stop()
		}
	}()

	logf("Witcher Online server on *:%d. Type \"help\" for commands.", cfg.port)
	<-ctx.Done()
	logf("Shutting down")
	return nil
}
