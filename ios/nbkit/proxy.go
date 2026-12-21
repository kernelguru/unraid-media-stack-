package nbkit

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"
)

var transport = &http.Transport{
	DialContext:           dial,
	Proxy:                 nil,
	MaxIdleConnsPerHost:   8,
	IdleConnTimeout:       60 * time.Second,
	ResponseHeaderTimeout: 0,
	ExpectContinueTimeout: time.Second,
	// Antworten unverändert durchreichen (URLSession entpackt selbst).
	DisableCompression: true,
}

var hopHeaders = []string{
	"Connection", "Proxy-Connection", "Keep-Alive", "Proxy-Authenticate",
	"Proxy-Authorization", "Te", "Trailer", "Transfer-Encoding", "Upgrade",
}

var (
	errMu   sync.Mutex
	errList []string
)

// noteError merkt sich einen fehlgeschlagenen Verbindungsaufbau (für die App-Anzeige).
func noteError(target string, err error) {
	line := fmt.Sprintf("%s %s: %v", time.Now().Format("15:04:05"), target, err)
	logf("%s", line)
	errMu.Lock()
	errList = append(errList, line)
	if len(errList) > 20 {
		errList = errList[len(errList)-20:]
	}
	errMu.Unlock()
}

// ProxyErrors liefert die letzten fehlgeschlagenen Verbindungen (neueste zuletzt).
func ProxyErrors() string {
	errMu.Lock()
	defer errMu.Unlock()
	return strings.Join(errList, "\n")
}

// LastProxyError liefert den letzten Fehler (leer, wenn keiner).
func LastProxyError() string {
	errMu.Lock()
	defer errMu.Unlock()
	if len(errList) == 0 {
		return ""
	}
	return errList[len(errList)-1]
}

func serveProxy(l net.Listener) {
	srv := &http.Server{
		Handler:           http.HandlerFunc(handle),
		ReadHeaderTimeout: 30 * time.Second,
	}
	for {
		err := srv.Serve(l)
		// iOS kann den Socket einer pausierten App schließen (oder RestartProxy hat ihn
		// geschlossen): am selben Port neu öffnen, damit die URLSessions ihren Proxy behalten.
		addr := l.Addr().String()
		logf("Proxy beendet (%v), öffne %s neu", err, addr)
		for {
			nl, lerr := net.Listen("tcp", addr)
			if lerr == nil {
				proxyMu.Lock()
				curListener = nl
				proxyRestarts++
				proxyMu.Unlock()
				l = nl
				break
			}
			time.Sleep(200 * time.Millisecond)
		}
	}
}

// ProxyHealthy prüft, ob der Proxy auf seinem Port antwortet.
func ProxyHealthy() bool {
	proxyMu.Lock()
	port := proxyPort
	proxyMu.Unlock()
	if port == 0 {
		return false
	}
	c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), 300*time.Millisecond)
	if err != nil {
		return false
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(700 * time.Millisecond))
	if _, err := io.WriteString(c, "GET /__health HTTP/1.1\r\nHost: nbkit\r\nConnection: close\r\n\r\n"); err != nil {
		return false
	}
	buf := make([]byte, 32)
	n, _ := io.ReadAtLeast(c, buf, 12)
	return strings.HasPrefix(string(buf[:n]), "HTTP/1.1 204")
}

// EnsureProxy prüft den Proxy und öffnet ihn neu, wenn er nicht antwortet
// (z. B. nachdem iOS den Socket im Hintergrund geschlossen hat). true = läuft.
func EnsureProxy() bool {
	if ProxyHealthy() {
		return true
	}
	logf("Proxy antwortet nicht, starte ihn neu")
	proxyMu.Lock()
	l := curListener
	proxyMu.Unlock()
	if l != nil {
		_ = l.Close()
	}
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		time.Sleep(100 * time.Millisecond)
		if ProxyHealthy() {
			return true
		}
	}
	logf("Proxy startet nicht neu")
	return false
}

// ProxyRestarts zählt, wie oft der Proxy neu geöffnet wurde.
func ProxyRestarts() int {
	proxyMu.Lock()
	defer proxyMu.Unlock()
	return proxyRestarts
}

func handle(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodConnect {
		handleConnect(w, r)
		return
	}
	if !r.URL.IsAbs() {
		if r.URL.Path == "/__health" {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		http.Error(w, "nur Proxy-Anfragen", http.StatusBadRequest)
		return
	}
	out := r.Clone(r.Context())
	out.RequestURI = ""
	removeHop(out.Header)
	if r.ContentLength == 0 {
		out.Body = nil
	}
	resp, err := transport.RoundTrip(out)
	if err != nil {
		if r.Context().Err() != nil {
			// Die App hat die Anfrage selbst abgebrochen (Ansicht gewechselt, Timeout)
			logf("%s: von der App abgebrochen", r.URL.Host)
			return
		}
		noteError(r.URL.Host, err)
		status := http.StatusBadGateway
		if errors.Is(err, context.DeadlineExceeded) {
			status = http.StatusGatewayTimeout
		}
		http.Error(w, err.Error(), status)
		return
	}
	defer resp.Body.Close()
	removeHop(resp.Header)
	for k, v := range resp.Header {
		w.Header()[k] = v
	}
	w.WriteHeader(resp.StatusCode)
	flusher, _ := w.(http.Flusher)
	buf := make([]byte, 32<<10)
	for {
		n, rerr := resp.Body.Read(buf)
		if n > 0 {
			if _, werr := w.Write(buf[:n]); werr != nil {
				return
			}
			if flusher != nil {
				flusher.Flush()
			}
		}
		if rerr != nil {
			return
		}
	}
}

func handleConnect(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 45*time.Second)
	remote, err := dial(ctx, "tcp", r.Host)
	cancel()
	if err != nil {
		if r.Context().Err() != nil {
			logf("%s: von der App abgebrochen", r.Host)
			return
		}
		noteError(r.Host, err)
		http.Error(w, err.Error(), http.StatusBadGateway)
		return
	}
	hj, ok := w.(http.Hijacker)
	if !ok {
		remote.Close()
		http.Error(w, "kein Hijack", http.StatusInternalServerError)
		return
	}
	local, rw, err := hj.Hijack()
	if err != nil {
		remote.Close()
		return
	}
	_, _ = local.Write([]byte("HTTP/1.1 200 Connection Established\r\n\r\n"))
	// Schon gepufferte Bytes des Clients zuerst weitergeben.
	if n := rw.Reader.Buffered(); n > 0 {
		b, _ := rw.Reader.Peek(n)
		_, _ = remote.Write(b)
	}
	done := make(chan struct{}, 2)
	go func() { _, _ = io.Copy(remote, local); closeWrite(remote); done <- struct{}{} }()
	go func() { _, _ = io.Copy(local, remote); closeWrite(local); done <- struct{}{} }()
	<-done
	<-done
	local.Close()
	remote.Close()
}

func closeWrite(c net.Conn) {
	if cw, ok := c.(interface{ CloseWrite() error }); ok {
		_ = cw.CloseWrite()
		return
	}
	_ = c.Close()
}

func removeHop(h http.Header) {
	if c := h.Get("Connection"); c != "" {
		for _, f := range strings.Split(c, ",") {
			h.Del(strings.TrimSpace(f))
		}
	}
	for _, k := range hopHeaders {
		h.Del(k)
	}
}
