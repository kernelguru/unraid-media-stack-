# nbkit – NetBird für die Mediastack-App

Go-Paket, das per `gomobile bind` zu `NBKit.xcframework` wird (macht die CI, siehe
`.github/workflows/ios-ipa.yml`). Übernommen aus Shellwave (`poc/nbkit`):

- `prepare-netbird.sh` lädt NetBird in der Version aus `go.mod` und wendet `patches/` an
  (eingebetteter Client ohne NEPacketTunnelProvider auf iOS, Login über NetBirds OAuth).
- `nbkit.go`: Peer starten/stoppen, Status mit Subnetz-Routen, Browser-Login, Diagnose.
- `proxy.go`: lokaler HTTP-Proxy (CONNECT und normale Anfragen) auf 127.0.0.1. Private
  Ziele und NetBird-Routen gehen über das Overlay, alles andere direkt.

Lokal bauen (macOS, Xcode, Go 1.26):

```sh
go install golang.org/x/mobile/cmd/gomobile@latest golang.org/x/mobile/cmd/gobind@latest
gomobile init
./prepare-netbird.sh && go get golang.org/x/mobile/bind && go mod tidy
gomobile bind -target ios -iosversion 17.0 -o NBKit.xcframework .
```
