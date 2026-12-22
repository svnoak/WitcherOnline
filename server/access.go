package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net/netip"
	"os"
	"slices"
	"strings"
	"sync"
)

// ipSet is a set of addresses stored as a JSON string array.
type ipSet struct {
	path string
	ips  map[netip.Addr]bool
}

func loadIPSet(path string) (*ipSet, error) {
	s := &ipSet{path: path, ips: map[netip.Addr]bool{}}
	data, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	var list []string
	if err := json.Unmarshal(data, &list); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	for _, text := range list {
		ip, ok := parseIP(text)
		if !ok {
			return nil, fmt.Errorf("%s: %q is not an IP address", path, text)
		}
		s.ips[ip] = true
	}
	return s, nil
}

func (s *ipSet) save() error {
	list := []string{}
	for ip := range s.ips {
		list = append(list, ip.String())
	}
	slices.Sort(list)
	data, err := json.MarshalIndent(list, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(s.path, append(data, '\n'), 0o644)
}

// accessList decides which addresses may play.
type accessList struct {
	mu            sync.Mutex
	banned        *ipSet
	whitelisted   *ipSet
	whitelistOnly bool
}

func (a *accessList) reject(ip netip.Addr) string {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.banned.ips[ip] {
		return "BANNED"
	}
	if a.whitelistOnly && !a.whitelisted.ips[ip] {
		return "NOT_WHITELISTED"
	}
	return ""
}

func (a *accessList) setWhitelistOnly(on bool) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.whitelistOnly = on
}

// set adds or removes an address and saves the list. It reports whether that changed
// anything.
func (a *accessList) set(s *ipSet, ip netip.Addr, member bool) (bool, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if s.ips[ip] == member {
		return false, nil
	}
	if member {
		s.ips[ip] = true
	} else {
		delete(s.ips, ip)
	}
	return true, s.save()
}

// parseIP accepts an address with or without a port.
func parseIP(text string) (netip.Addr, bool) {
	text = strings.TrimSpace(text)
	if ap, err := netip.ParseAddrPort(text); err == nil {
		return ap.Addr().Unmap(), true
	}
	ip, err := netip.ParseAddr(strings.Trim(text, "[]"))
	return ip.Unmap(), err == nil
}
