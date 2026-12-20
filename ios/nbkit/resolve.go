package nbkit

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// Namen auflösen, die es nur im DNS des Heimnetzes gibt (z. B. Traefik-Subdomains):
//  1. normal (System-DNS); private Treffer merkt sich die App (hosts.json),
//  2. unterwegs: gemerkte Adresse, dann der Heim-DNS über NetBird
//     (eingestellt, sonst geraten aus den Routen), zuletzt der NetBird-DNS.

var (
	hostsMu   sync.Mutex
	hostsDir  string
	hosts     = map[string]string{}
	homeDNS   []string
	hostsLoad bool
)

// SetDataDir legt fest, wo gelernte Namen gespeichert werden (hosts.json).
func SetDataDir(dir string) {
	hostsMu.Lock()
	defer hostsMu.Unlock()
	if hostsDir == dir && hostsLoad {
		return
	}
	hostsDir = dir
	hostsLoad = true
	if b, err := os.ReadFile(filepath.Join(dir, "hosts.json")); err == nil {
		_ = json.Unmarshal(b, &hosts)
	}
}

// SetHomeDNS setzt die DNS-Server im Heimnetz (Komma-getrennt, leer = raten).
func SetHomeDNS(list string) {
	var out []string
	for _, s := range strings.Split(list, ",") {
		s = strings.TrimSpace(s)
		if s == "" {
			continue
		}
		if _, _, err := net.SplitHostPort(s); err != nil {
			s = net.JoinHostPort(s, "53")
		}
		out = append(out, s)
	}
	hostsMu.Lock()
	homeDNS = out
	hostsMu.Unlock()
}

// LearnedHosts liefert die gemerkten Namen als "name ip" pro Zeile.
func LearnedHosts() string {
	hostsMu.Lock()
	defer hostsMu.Unlock()
	var lines []string
	for k, v := range hosts {
		lines = append(lines, k+" "+v)
	}
	return strings.Join(lines, "\n")
}

// ForgetHosts löscht die gemerkten Namen.
func ForgetHosts() {
	hostsMu.Lock()
	defer hostsMu.Unlock()
	hosts = map[string]string{}
	if hostsDir != "" {
		_ = os.Remove(filepath.Join(hostsDir, "hosts.json"))
	}
}

func learn(host string, ip netip.Addr) {
	hostsMu.Lock()
	defer hostsMu.Unlock()
	if hosts[host] == ip.String() {
		return
	}
	hosts[host] = ip.String()
	if hostsDir != "" {
		if b, err := json.Marshal(hosts); err == nil {
			_ = os.WriteFile(filepath.Join(hostsDir, "hosts.json"), b, 0o600)
		}
	}
}

func learned(host string) (netip.Addr, bool) {
	hostsMu.Lock()
	defer hostsMu.Unlock()
	ip, err := netip.ParseAddr(hosts[host])
	return ip, err == nil
}

// dnsCandidates: eingestellte Heim-DNS, sonst /32-Routen und die .1 jeder Route.
func dnsCandidates() []string {
	hostsMu.Lock()
	list := append([]string(nil), homeDNS...)
	hostsMu.Unlock()
	if len(list) > 0 {
		return list
	}
	activeMu.Lock()
	defer activeMu.Unlock()
	seen := map[string]bool{}
	add := func(a netip.Addr) {
		s := net.JoinHostPort(a.String(), "53")
		if !seen[s] {
			seen[s] = true
			list = append(list, s)
		}
	}
	for _, p := range routed {
		if p.Addr().Is4() && p.Bits() == 32 {
			add(p.Addr())
		}
	}
	for _, p := range routed {
		if p.Addr().Is4() && p.Bits() >= 16 && p.Bits() < 32 {
			add(p.Addr().Next())
		}
	}
	return list
}

func resolveHost(ctx context.Context, host string) (netip.Addr, error) {
	name := strings.TrimSuffix(strings.ToLower(host), ".")
	n := activeNodeNow()

	// Unterwegs mit Overlay: gemerkte Adresse zuerst (spart die vergebliche System-Abfrage).
	if n != nil {
		if ip, ok := learned(name); ok {
			return ip, nil
		}
	}

	rctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	addrs, err := net.DefaultResolver.LookupNetIP(rctx, "ip", host)
	cancel()
	if err == nil && len(addrs) > 0 {
		ip := pickAddr(addrs)
		if isPrivate(ip) {
			learn(name, ip)
		}
		return ip, nil
	}
	sysErr := err

	if n == nil {
		n = overlayNode(ctx)
	}
	if n == nil {
		if ip, ok := learned(name); ok {
			return ip, nil
		}
		return netip.Addr{}, fmt.Errorf("%s nicht auflösbar: %w", host, sysErr)
	}
	if ip, ok := learned(name); ok {
		return ip, nil
	}

	var errs []string
	for _, server := range dnsCandidates() {
		ip, err := lookupVia(ctx, n, server, host)
		if err == nil {
			logf("%s -> %s (Heim-DNS %s über NetBird)", host, ip, server)
			learn(name, ip)
			return ip, nil
		}
		errs = append(errs, fmt.Sprintf("%s: %v", server, err))
	}
	// Zuletzt der NetBird-DNS (Peer-Namen, in NetBird eingetragene Nameserver):
	// dial verbindet dann mit dem Namen über das Overlay.
	return netip.Addr{}, &overlayNameError{host: host, tried: errs}
}

// overlayNameError: Name nur noch über den NetBird-DNS des Netstacks auflösbar.
type overlayNameError struct {
	host  string
	tried []string
}

func (e *overlayNameError) Error() string {
	msg := e.host + " nicht auflösbar"
	if len(e.tried) > 0 {
		msg += " (" + strings.Join(e.tried, "; ") + ")"
	}
	return msg + ". Heim-DNS in den NetBird-Einstellungen der App eintragen oder in NetBird unter DNS einen Nameserver für die Domain anlegen"
}

func activeNodeNow() *Node {
	activeMu.Lock()
	defer activeMu.Unlock()
	return active
}

func pickAddr(addrs []netip.Addr) netip.Addr {
	for _, a := range addrs {
		if a.Unmap().Is4() {
			return a.Unmap()
		}
	}
	return addrs[0]
}

// lookupVia fragt server (host:53) über das Overlay.
func lookupVia(ctx context.Context, n *Node, server, host string) (netip.Addr, error) {
	r := &net.Resolver{
		PreferGo: true,
		Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
			return n.client.Dial(ctx, network, server)
		},
	}
	lctx, cancel := context.WithTimeout(ctx, 2500*time.Millisecond)
	defer cancel()
	addrs, err := r.LookupNetIP(lctx, "ip4", host)
	if err != nil {
		return netip.Addr{}, err
	}
	if len(addrs) == 0 {
		return netip.Addr{}, errors.New("keine Adresse")
	}
	return addrs[0], nil
}
