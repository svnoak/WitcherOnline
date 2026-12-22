package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"strconv"
	"strings"
)

const (
	defaultPort       = 40000
	defaultStatusPort = 40001
)

type config struct {
	port       int
	whitelist  bool
	svgEnabled bool
	svgPort    int
	lobbyName  string // announced on the LAN; empty: not announced
	hostName   string // the player who hosts; guests join this player's party
}

// loadConfig reads server.properties (key=value lines). A missing file means defaults.
func loadConfig(path string) (config, error) {
	cfg := config{port: defaultPort, svgPort: defaultStatusPort}

	data, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return cfg, nil
	}
	if err != nil {
		return cfg, err
	}

	for i, line := range strings.Split(string(data), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || line[0] == '#' || line[0] == '!' {
			continue
		}
		key, value, ok := strings.Cut(line, "=")
		if !ok {
			return cfg, fmt.Errorf("%s:%d: expected key=value", path, i+1)
		}
		value = strings.TrimSpace(value)

		var err error
		switch strings.TrimSpace(key) {
		case "port":
			cfg.port, err = parsePort(value)
		case "svgPort":
			cfg.svgPort, err = parsePort(value)
		case "whitelist":
			cfg.whitelist = isTrue(value)
		case "svgEnabled":
			cfg.svgEnabled = isTrue(value)
		case "lobbyName":
			cfg.lobbyName = value
		case "hostName":
			cfg.hostName = value
		}
		if err != nil {
			return cfg, fmt.Errorf("%s:%d: %w", path, i+1, err)
		}
	}
	return cfg, nil
}

func parsePort(text string) (int, error) {
	port, err := strconv.ParseUint(text, 10, 16)
	if err != nil || port == 0 {
		return 0, fmt.Errorf("invalid port %q", text)
	}
	return int(port), nil
}

func isTrue(value string) bool {
	switch strings.ToLower(value) {
	case "true", "1", "yes", "on":
		return true
	}
	return false
}
