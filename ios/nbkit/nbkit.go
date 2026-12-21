// Package nbkit bettet den NetBird-Client in die Mediastack-App ein (ohne
// VPN-Profil, Userspace-Netstack). Ein lokaler HTTP-Proxy auf 127.0.0.1 leitet
// Anfragen an private Adressen (Heimnetz über NetBird-Subnetz-Routen, Peers im
// Overlay) über NetBird, alles andere direkt ins Internet. Exportiert über
// gomobile. Übernommen aus Shellwave (poc/nbkit) und um den Proxy ergänzt.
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
	"runtime/debug"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/netbirdio/netbird/client/embed"
	_ "golang.org/x/mobile/bind"
)

// Node ist ein eingebetteter NetBird-Peer.
type Node struct {
	client *embed.Client
}

var (
	logMu   sync.Mutex
	logFile *os.File
)

// SetupLogging leitet Go-Panics und das NetBird-Log in Dateien unter dir um.
// Eine Absturzmeldung aus dem letzten Lauf wird nach go-crash-last.log verschoben.
func SetupLogging(dir string) error {
	logMu.Lock()
	defer logMu.Unlock()
	if logFile != nil {
		return nil
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	crash := filepath.Join(dir, "go-crash.log")
	if st, err := os.Stat(crash); err == nil && st.Size() > 0 {
		_ = os.Rename(crash, filepath.Join(dir, "go-crash-last.log"))
	}
	cf, err := os.Create(crash)
	if err != nil {
		return err
	}
	if err := debug.SetCrashOutput(cf, debug.CrashOptions{}); err != nil {
		return err
	}
	_ = cf.Close()

	logPath := filepath.Join(dir, "go.log")
	if st, err := os.Stat(logPath); err == nil && st.Size() > 2<<20 {
		_ = os.Rename(logPath, filepath.Join(dir, "go.prev.log"))
	}
	f, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	logFile = f
	return nil
}

func logf(format string, args ...any) {
	logMu.Lock()
	defer logMu.Unlock()
	if logFile == nil {
		return
	}
	fmt.Fprintf(logFile, "%s mediastack: %s\n", time.Now().Format(time.RFC3339), fmt.Sprintf(format, args...))
}

// LastCrash liefert die Absturzmeldung des letzten Laufs (leer, wenn keine).
func LastCrash(dir string) string {
	b, err := os.ReadFile(filepath.Join(dir, "go-crash-last.log"))
	if err != nil {
		return ""
	}
	return string(b)
}

// ClearCrash löscht die gespeicherte Absturzmeldung.
func ClearCrash(dir string) {
	_ = os.Remove(filepath.Join(dir, "go-crash-last.log"))
}

// LogTail liefert die letzten maxBytes des NetBird-Logs.
func LogTail(dir string, maxBytes int) string {
	b, err := os.ReadFile(filepath.Join(dir, "go.log"))
	if err != nil {
		return ""
	}
	if maxBytes > 0 && len(b) > maxBytes {
		b = b[len(b)-maxBytes:]
	}
	return string(b)
}

// NewNode legt einen Peer an. Entweder setupKey oder jwt angeben (oder keins,
// wenn der Peer schon registriert ist). In dir liegt die Peer-Konfiguration
// (WireGuard-Schlüssel), damit jeder Start derselbe Peer bleibt.
func NewNode(managementURL, setupKey, jwt, deviceName, dir string) (*Node, error) {
	if err := SetupLogging(dir); err != nil {
		return nil, fmt.Errorf("log: %w", err)
	}
	SetDataDir(dir)
	opts := embed.Options{
		DeviceName:    deviceName,
		SetupKey:      setupKey,
		JWTToken:      jwt,
		ManagementURL: managementURL,
		ConfigPath:    filepath.Join(dir, "netbird.json"),
		LogLevel:      "info",
	}
	// Schon registriert (weder Setup-Key noch Login): mit dem gespeicherten
	// WireGuard-Schlüssel anmelden. embed verlangt sonst einen Setup-Key oder ein
	// Token und würde den Peer neu registrieren.
	if setupKey == "" && jwt == "" {
		key, err := storedPrivateKey(opts.ConfigPath)
		if err != nil {
			return nil, fmt.Errorf("peer not registered yet, login required: %w", err)
		}
		opts.PrivateKey = key
	}
	logMu.Lock()
	if logFile != nil {
		opts.LogOutput = logFile
	}
	logMu.Unlock()
	c, err := embed.New(opts)
	if err != nil {
		return nil, fmt.Errorf("netbird: %w", err)
	}
	return &Node{client: c}, nil
}

// storedPrivateKey liest den WireGuard-Schlüssel aus der Peer-Konfiguration.
func storedPrivateKey(path string) (string, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	var cfg struct{ PrivateKey string }
	if err := json.Unmarshal(b, &cfg); err != nil {
		return "", err
	}
	if cfg.PrivateKey == "" {
		return "", fmt.Errorf("kein Schlüssel in %s", filepath.Base(path))
	}
	return cfg.PrivateKey, nil
}

// HasStoredPeer meldet, ob in dir schon eine Peer-Konfiguration mit Schlüssel liegt.
func HasStoredPeer(dir string) bool {
	_, err := storedPrivateKey(filepath.Join(dir, "netbird.json"))
	return err == nil
}

// Start verbindet mit dem Management-Server und baut das Overlay auf.
func (n *Node) Start(timeoutSeconds int) error {
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(timeoutSeconds)*time.Second)
	defer cancel()
	return n.client.Start(ctx)
}

// Stop baut das Overlay ab. Ist der Peer im Proxy aktiv, wird er dort entfernt.
func (n *Node) Stop() error {
	activeMu.Lock()
	if active == n {
		active = nil
	}
	activeMu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	return n.client.Stop(ctx)
}

// StatusJSON liefert den Zustand (eigene IP, Peers mit ihren Routen) als JSON.
func (n *Node) StatusJSON() (string, error) {
	st, err := n.client.Status()
	if err != nil {
		return "", err
	}
	type peer struct {
		FQDN   string   `json:"fqdn"`
		IP     string   `json:"ip"`
		Status string   `json:"status"`
		Routes []string `json:"routes"`
	}
	out := struct {
		IP         string `json:"ip"`
		FQDN       string `json:"fqdn"`
		Management bool   `json:"management"`
		Signal     bool   `json:"signal"`
		Peers      []peer `json:"peers"`
	}{
		IP:         st.LocalPeerState.IP,
		FQDN:       st.LocalPeerState.FQDN,
		Management: st.ManagementState.Connected,
		Signal:     st.SignalState.Connected,
	}
	for _, p := range st.Peers {
		routes := make([]string, 0)
		for r := range p.GetRoutes() {
			routes = append(routes, r)
		}
		sort.Strings(routes)
		out.Peers = append(out.Peers, peer{FQDN: p.FQDN, IP: p.IP, Status: p.ConnStatus.String(), Routes: routes})
	}
	b, err := json.Marshal(out)
	return string(b), err
}

// URLOpener wird aufgerufen, wenn der Nutzer sich im Browser anmelden muss.
type URLOpener interface {
	Open(url string, userCode string)
}

var (
	jwtMu     sync.Mutex
	jwtCancel context.CancelFunc
	jwtGen    int
)

// RequestJWT führt den originalen NetBird-Login aus (PKCE im Browser, sonst
// Device-Code; Parameter kommen vom Management-Server) und liefert das Token.
func RequestJWT(managementURL string, opener URLOpener, timeoutSeconds int) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(timeoutSeconds)*time.Second)
	jwtMu.Lock()
	if jwtCancel != nil {
		jwtCancel()
	}
	jwtCancel = cancel
	jwtGen++
	gen := jwtGen
	jwtMu.Unlock()
	defer func() {
		cancel()
		jwtMu.Lock()
		if jwtGen == gen {
			jwtCancel = nil
		}
		jwtMu.Unlock()
	}()
	return embed.RequestJWT(ctx, managementURL, "", func(url, code string) {
		if opener != nil {
			opener.Open(url, code)
		}
	})
}

// CancelJWTRequest bricht einen laufenden Login ab und gibt den
// Redirect-Port (localhost:53000) wieder frei.
func CancelJWTRequest() {
	jwtMu.Lock()
	defer jwtMu.Unlock()
	if jwtCancel != nil {
		jwtCancel()
		jwtCancel = nil
	}
}

// ProbeDirect prüft, ob address (host:port) ohne NetBird per TCP erreichbar ist.
func ProbeDirect(address string, timeoutMs int) bool {
	c, err := net.DialTimeout("tcp", address, time.Duration(timeoutMs)*time.Millisecond)
	if err != nil {
		return false
	}
	_ = c.Close()
	return true
}

// MARK: Overlay-Auswahl für den Proxy

var (
	activeMu sync.Mutex
	active   *Node
	// activeSince: seit wann der Peer aktiv ist (Routen kommen erst kurz nach dem Start).
	activeSince time.Time
	// starting: Overlay startet gerade; Verbindungen ins Heimnetz warten darauf.
	startingUntil time.Time
	// routed: Netze, die NetBird-Peers als Subnetz-Route anbieten.
	routed []netip.Prefix
)

// SetActive macht n zum Peer, über den der Proxy private Adressen leitet.
func SetActive(n *Node) {
	activeMu.Lock()
	active = n
	activeSince = time.Now()
	startingUntil = time.Time{}
	activeMu.Unlock()
	if n != nil {
		n.RefreshRoutes()
	}
}

// ClearActive leitet ab sofort alles direkt (Overlay aus).
func ClearActive() {
	activeMu.Lock()
	active = nil
	startingUntil = time.Time{}
	routed = nil
	activeMu.Unlock()
}

// SetStarting meldet einen laufenden Overlay-Start (seconds = 0 beendet die Wartezeit).
// So lange warten neue Verbindungen ins Heimnetz, statt direkt zu scheitern.
func SetStarting(seconds int) {
	activeMu.Lock()
	if seconds <= 0 {
		startingUntil = time.Time{}
	} else {
		startingUntil = time.Now().Add(time.Duration(seconds) * time.Second)
	}
	activeMu.Unlock()
}

// RefreshRoutes liest die Subnetz-Routen der Peers neu ein (kommen kurz nach dem Start).
func (n *Node) RefreshRoutes() {
	st, err := n.client.Status()
	if err != nil {
		return
	}
	var list []netip.Prefix
	for _, p := range st.Peers {
		for r := range p.GetRoutes() {
			if pf, err := netip.ParsePrefix(r); err == nil {
				list = append(list, pf.Masked())
			}
		}
	}
	activeMu.Lock()
	if active == n {
		routed = list
	}
	activeMu.Unlock()
}

var privateNets = []netip.Prefix{
	netip.MustParsePrefix("10.0.0.0/8"),
	netip.MustParsePrefix("172.16.0.0/12"),
	netip.MustParsePrefix("192.168.0.0/16"),
	netip.MustParsePrefix("100.64.0.0/10"), // NetBird-Overlay (CGNAT)
	netip.MustParsePrefix("169.254.0.0/16"),
	netip.MustParsePrefix("fc00::/7"),
}

func isPrivate(ip netip.Addr) bool {
	ip = ip.Unmap()
	for _, p := range privateNets {
		if p.Contains(ip) {
			return true
		}
	}
	activeMu.Lock()
	defer activeMu.Unlock()
	for _, p := range routed {
		if p.Contains(ip) {
			return true
		}
	}
	return false
}

// overlayNode liefert den aktiven Peer; startet das Overlay gerade, wird gewartet.
func overlayNode(ctx context.Context) *Node {
	for {
		activeMu.Lock()
		n, until := active, startingUntil
		activeMu.Unlock()
		if n != nil || until.IsZero() || time.Now().After(until) {
			return n
		}
		select {
		case <-ctx.Done():
			return nil
		case <-time.After(200 * time.Millisecond):
		}
	}
}

// dial wählt den Weg: private Ziele über NetBird (wenn das Overlay läuft),
// alles andere direkt.
func dial(ctx context.Context, network, address string) (net.Conn, error) {
	c, via, err := pickDial(ctx, network, address)
	recordRoute(address, via, err)
	return c, err
}

// pickDial verbindet und meldet, welcher Weg genommen wurde.
func pickDial(ctx context.Context, network, address string) (net.Conn, string, error) {
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return nil, "", err
	}
	var direct net.Dialer

	ip, ipErr := netip.ParseAddr(host)
	if ipErr != nil {
		resolved, err := resolveHost(ctx, host)
		var oe *overlayNameError
		if errors.As(err, &oe) {
			if n := overlayNode(ctx); n != nil {
				c, derr := overlayDial(ctx, n, network, address)
				if derr == nil {
					return c, "NetBird (NetBird-DNS)", nil
				}
				return nil, "NetBird", fmt.Errorf("%v; NetBird-DNS: %v", oe, derr)
			}
		}
		if err != nil {
			return nil, "", err
		}
		ip = resolved
	}
	target := net.JoinHostPort(ip.Unmap().String(), port)
	if isPrivate(ip) {
		if n := overlayNode(ctx); n != nil {
			c, err := overlayDial(ctx, n, network, target)
			if err == nil {
				return c, "NetBird " + target, nil
			}
			// Vielleicht sind wir doch im Heimnetz: kurz direkt versuchen.
			dctx, cancel := context.WithTimeout(ctx, 2*time.Second)
			dc, derr := direct.DialContext(dctx, network, target)
			cancel()
			if derr == nil {
				logf("%s: über NetBird nicht erreichbar (%v), direkt verbunden", target, err)
				return dc, "direkt " + target + " (NetBird gescheitert)", nil
			}
			return nil, "NetBird " + target, err
		}
	}
	c, err := direct.DialContext(ctx, network, target)
	return c, "direkt " + target, err
}

var (
	routeMu  sync.Mutex
	routeLog = map[string]string{}
)

func recordRoute(address, via string, err error) {
	line := time.Now().Format("15:04:05") + " " + via
	if err != nil {
		line += " – Fehler: " + err.Error()
	}
	routeMu.Lock()
	routeLog[address] = line
	routeMu.Unlock()
}

// ProxyRoutes liefert je Ziel den zuletzt genommenen Weg ("ziel\tzeit weg").
func ProxyRoutes() string {
	routeMu.Lock()
	defer routeMu.Unlock()
	keys := make([]string, 0, len(routeLog))
	for k := range routeLog {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	for _, k := range keys {
		b.WriteString(k + "\t" + routeLog[k] + "\n")
	}
	return strings.TrimSuffix(b.String(), "\n")
}

// overlayDial verbindet über NetBird. Direkt nach dem Start fehlen oft noch Routen
// oder die Verbindung zum Routing-Peer: dann bis zu 20 s lang wiederholen.
func overlayDial(ctx context.Context, n *Node, network, address string) (net.Conn, error) {
	for attempt := 1; ; attempt++ {
		c, err := n.client.Dial(ctx, network, address)
		if err == nil {
			if attempt > 1 {
				logf("%s: verbunden nach %d Versuchen", address, attempt)
			}
			return c, nil
		}
		activeMu.Lock()
		young := active == n && time.Since(activeSince) < 20*time.Second
		activeMu.Unlock()
		if !young || ctx.Err() != nil {
			return nil, fmt.Errorf("über NetBird: %w", err)
		}
		n.RefreshRoutes()
		select {
		case <-ctx.Done():
			return nil, fmt.Errorf("über NetBird: %w", err)
		case <-time.After(time.Second):
		}
	}
}

// MARK: Lokaler HTTP-Proxy

var (
	proxyMu       sync.Mutex
	proxyPort     int
	curListener   net.Listener
	proxyRestarts int
)

// StartProxy öffnet den lokalen HTTP-Proxy (CONNECT und normale HTTP-Anfragen)
// auf 127.0.0.1 und liefert seinen Port. Mehrfacher Aufruf liefert denselben Port.
func StartProxy() (int, error) {
	proxyMu.Lock()
	defer proxyMu.Unlock()
	if proxyPort != 0 {
		return proxyPort, nil
	}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	proxyPort = l.Addr().(*net.TCPAddr).Port
	curListener = l
	go serveProxy(l)
	return proxyPort, nil
}
