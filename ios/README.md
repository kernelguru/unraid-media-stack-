# Mediastack iOS-App

SwiftUI-App für den Media-Stack aus `mediastack.sh`. Aktuelle Version: 0.9.0 (Build 15), steht unten in der Übersicht. Die IPA aus GitHub Actions heißt `Mediastack-<Version>-<Build>-unsigned.ipa`.

**IPA-Source (AltStore, SideStore, Feather, ESign …):** Jeder Build auf main legt ein Release `ios-v<Version>-<Build>` mit der IPA und einer `source.json` an. In der Sideload-App einmal diese Source eintragen, neue Versionen erscheinen dann als Update:

```
https://github.com/kernelguru/unraid-media-stack-/releases/latest/download/source.json
```

Für ein neues Release `MARKETING_VERSION` bzw. `CURRENT_PROJECT_VERSION` im Xcode-Projekt hochzählen; eine schon veröffentlichte Version wird nicht noch einmal angelegt.

## Öffnen und starten

1. `ios/Mediastack.xcodeproj` in Xcode 26 (für Liquid Glass) oder Xcode 16 öffnen.
2. Unter *Signing & Capabilities* dein Team auswählen (Bundle-ID ggf. anpassen, Standard `de.kernelguru.mediastack`).
3. Auf dem iPhone starten. Beim ersten Verbinden fragt iOS nach dem Zugriff auf das lokale Netzwerk: erlauben.

Mindestversion: iOS 18. Unter iOS 26 nutzen die Karten Liquid Glass.

## Was die App macht

- **Einrichtung:** IP des Servers eingeben (oder `IP:Port` bzw. eine volle URL). Die App lädt `apps.json` und `status.json` vom Dashboard (Port 8090), zeigt die gefundenen Dienste und speichert erst nach Bestätigung.
- **Schlüssel:** Die Keys aus `apps.json` werden ausschließlich in der Keychain gespeichert (`AfterFirstUnlockThisDeviceOnly`, kein iCloud-Backup). In UserDefaults liegen nur die Server-Adresse und die App-Liste ohne Keys.
- **Server** (Status und Admin in einem Tab, damit das iPhone ohne „Mehr“ auskommt). **Status:** Welche Dienste online sind und ob der rclone-Mount läuft, aus `status.json`. Aktualisiert alle 30 Sekunden, *Ziehen zum Aktualisieren* lädt auch `apps.json` neu. Älter als 5 Minuten gilt wie im Web-Dashboard als veraltet.
- **Übersicht (live):** Kacheln für Dienste, laufende Streams, InfiniDysk-Warteschlange und Log. Aktualisiert sich selbst, solange sie offen ist: InfiniDysk-Live-Werte alle 2 s, Streams alle 4 s, der Rest alle 16 s. Steht oben *Warnung* oder *Störung*, nennt die Karte darunter jeden Grund mit Quelle (Dienste, Mount, InfiniDysk, rclone).
- **InfiniDysk live (nur 2.x):** Lesedurchsatz, Download von den Providern, aktive Lesevorgänge (Datei, Client, Rate, Fortschritt), je Provider Rate, Verbindungen aktiv/max, Abruffehler pro Minute und Zustand (verbunden, pausiert, Login abgelehnt). Quelle ist `GET /api/v1/live` der InfiniDysk-Admin-API mit `X-Api-Key`; den Key setzt mediastack ab 4.10.0 (`ND_ADMIN_KEY`) und liefert ihn in `apps.json` als `admin_key` mit.
- **Design (aus InfiniStream):** Farbverlauf-Hintergrund, Glas-Karten mit getönten Symbolen, Kennzahl-Kacheln und Sparklines. Bausteine in `Design/DesignSystem.swift` (`GlassCard`, `CardHeader`, `StatTile`, `StatusPill`, `appBackground()` …). Listen und Formulare zeigen ihre Zeilen in Glas (`glassRows()`) statt grauer Zellen, Badges und Chips sind Glas-Kapseln (`glassCapsule()`, `GlassChip`, ab iOS 26 Liquid Glass).
- **Streaming (aus InfiniStream):** InfiniDysk 1.x und 2.x im Detail (System, Live, Wiedergaben, Provider, Warteschlange, Gesundheit, Cache, Import-Verlauf, Arr), rclone (Transfers, VFS-Cache, Remotes, System) und Statistik (Server-Auswertung und lokaler Live-Verlauf bis ca. 24 Std). Adressen und Schlüssel kommen automatisch aus `apps.json` (InfiniDysk: `key` bzw. `admin_key`, rclone aus „rclone RC“, nur mit `RCLONE_RC=true`); im Zahnrad lassen sie sich auch von Hand setzen.
- **Anfragen (Seerr):** Trending, Suche und **Filme/Serien nach Genre** (Genre-Chips, sortierbar nach Beliebtheit, Bewertung oder Neueste; `GET /genres/movie|tv`, `GET /discover/movies|tv?genre=…&sortBy=…`), Anfrage mit wählbarem **Qualitätsprofil** (Profile des Standard-Radarr/Sonarr aus Seerr, `GET /service/radarr|sonarr`). **Manuell suchen und auswählen** legt den Titel ohne automatische Suche direkt in Radarr bzw. Sonarr an, zeigt alle Treffer der Indexer in einem Fenster (Qualität, Größe, Indexer, Alter, Ablehnungsgründe) und lädt genau den gewählten; laufende Downloads desselben Titels bzw. derselben Staffel werden dabei ersetzt.
- **Bibliothek:** Filme (Radarr) und Serien (Sonarr) durchsuchen und filtern (fehlend, vorhanden, nicht überwacht). Pro Titel: überwachen an/aus, Qualitätsprofil, automatische oder manuelle Suche (bei Serien je Staffel), aktualisieren und Ordner scannen, entfernen (wahlweise mit Dateien). Oben rechts der **Bibliotheks-Scan** von Emby bzw. Jellyfin: alle oder einzelne Bibliotheken, mit Fortschritt.
- **Plex** (Tab Server → Plex, ab mediastack mit `PLEX_ENABLED=true`): Anmeldung per Code auf plex.tv/link, das Konto-Token liegt nur in der Keychain (nicht in `apps.json`). **Läuft gerade** mit Direct Play, Direct Stream oder Transcode (Codec alt → neu, Auflösung, Hardware/Software, Bitrate, Heimnetz/Internet, gedrosselt), **Watchlist** ansehen, per Wischen entfernen und über die Plex-Suche hinzufügen (auch oben rechts im Tab Anfragen), dazu der Stand des Abgleichs Watchlist → Seerr mit *Jetzt abgleichen* (Admin-Login). Außerdem **Zuletzt hinzugefügt**, **Verlauf** (wer was wann), **Bibliotheken scannen** mit Fortschritt und **Server-Info**. Plex-Streams erscheinen zusätzlich in der Übersicht neben Emby/Jellyfin. Stream beenden fehlt bewusst, das braucht einen Plex Pass.
- **Such-Statistik** (Tab Server): Prowlarr-Indexer über 24 h, 7 oder 30 Tage (Aufrufe = Suchen + RSS, Grabs, Grabs je 100, Fehler, Antwortzeit) als Anteilsbalken mit fester Farbe je Indexer, und mit aktivem Such-Wrapper dessen Zahlen: Stufen (gefragt, mit Treffern, übersprungen, RSS aus Speicher), je App (umbenannt, Umlaut, erneut gesucht), Whisparr und die letzten Anfragen. Quelle: `GET /api/indexerstats` des Agents und `GET /api/stats` des Wrappers (Admin-Login, ab mediastack 4.21.7).
- **Bibliotheks-Scan:** oben rechts im Tab Bibliothek das Menü *Scan* mit Emby/Jellyfin und (angemeldet) Plex.
- **Admin** (im Tab Server unter dem Status): Anmeldung mit dem Admin-Login der Apps (`ADMIN_USER`/`ADMIN_PASS`, nur in der Keychain). Update, Full-Update, Doctor und Self-Update starten, das Protokoll live mitlesen und Container einzeln neu starten oder aktualisieren (Image laden, ab mediastack 4.9.0). Container-Liste und dauerhafte Anmeldung brauchen mediastack 4.8.0. **InfiniDysk-Version** (ab mediastack 4.13.0, nur 2.x): latest, nightly oder ein Release wählen; der Server testet die Version und rollt bei Problemen zurück, der Verlauf zeigt, was stabil lief. Von unterwegs per Tailscale: auf dem Server `DASHBOARD_ALLOW_NETS="100.64.0.0/10"` setzen.
- **NetBird (von unterwegs, ohne VPN-App):** eingebetteter NetBird-Client wie in Shellwave (`client/embed`, Userspace-Netstack, kein VPN-Profil). Einstellen unter *Server → NetBird* oder schon in der Einrichtung. Modus *Automatisch*: beim Öffnen prüft die App, ob das Dashboard direkt erreichbar ist, und verbindet sich sonst über NetBird; *Immer* nutzt NetBird auch zuhause. Anmeldung per Setup-Key oder mit dem originalen NetBird-Login im Browser (einmalig, danach bleibt der Peer `mediastack-<gerät>`). Alle Anfragen der App laufen dann über einen lokalen Proxy (127.0.0.1): private Adressen (10/8, 172.16/12, 192.168/16, 100.64/10 und alle NetBird-Routen) gehen über das Overlay, der Rest direkt. So bleibt die gewohnte LAN-Adresse (z. B. `192.168.1.10:8090`) gültig, wenn in NetBird unter *Networks* eine **Subnetz-Route** fürs Heimnetz mit dem Unraid-Server (oder einem anderen Gerät im LAN) als Routing-Peer angelegt ist. Die Anzeige zeigt, über welche Route der Server erreicht wird. Ohne Route geht nur die NetBird-IP des Servers; dann braucht der Agent `DASHBOARD_ALLOW_NETS="100.64.0.0/10"`. Namen, die es nur im Heimnetz-DNS gibt (z. B. Traefik-Subdomains), merkt sich die App zuhause; unterwegs fragt sie den *DNS im Heimnetz* über NetBird (einstellbar, sonst die Router-Adressen aus den Routen) und zuletzt den NetBird-DNS. Alternative ohne App: in NetBird unter *DNS → Nameservers* den Heim-DNS mit der Domain als Match-Domain eintragen. Links, die Safari öffnet (Dienst-Webseiten), laufen nicht über NetBird. Go-Teil in `ios/nbkit` (NetBird-Patches aus Shellwave), CI baut daraus `NBKit.xcframework`.
- **Server trennen** (Menü oben rechts) löscht Adresse und alle Keys.

Alles läuft nur im Heimnetz oder per VPN, wie der Stack selbst.

## Aufbau

Das Projekt nutzt synchronisierte Ordner (Xcode 16): jede `.swift`-Datei unter `ios/Mediastack/` gehört automatisch zum Target, die `project.pbxproj` muss für neue Dateien nicht angefasst werden.

```
Mediastack/
  MediastackApp.swift        App-Einstieg, ServerStore und MonitorStore in die Umgebung
  RootView.swift             Einrichtung oder Tabs (neue Tabs hier anhängen)
  Core/
    ServerConfig.swift       Dashboard-URL, Eingabe parsen, UserDefaults
    KeychainStore.swift      get/set/delete in der Keychain
    DashboardModels.swift    AppCatalog/DashboardApp (apps.json), ServiceStatus (status.json)
    DashboardClient.swift    Laden der beiden JSON-Dateien, Fehlertexte
    ServerStore.swift        @Observable-Zustand, ServiceEndpoint für Features
  Design/                    Design-System aus InfiniStream (Karten, Kacheln, Charts, Fmt)
  Features/
    Streaming/               InfiniDysk/rclone/Statistik aus InfiniStream (MonitorStore, Clients, Ansichten)
    Overview/                Übersicht mit Kacheln
    Seerr/                   Anfragen (Qualitätsprofil, Start der manuellen Suche)
    Arr/                     ArrClient für Radarr/Sonarr (/api/v3), Modelle, Fenster der manuellen Suche
    Library/                 Tab Bibliothek (Filme, Serien, Bearbeiten) und Emby/Jellyfin-Scan
    Plex/                    Plex-Anmeldung (Code), Server-API, Watchlist, Läuft gerade, Verlauf, Scan
    Search/                  Such-Statistik (Prowlarr-Indexer, Such-Wrapper)
    Setup/                   Einrichtung
    Status/                  Bausteine für den Status-Teil (Mount, App-Zeilen)
    Admin/                   Tab Server (ServerView: Status + Admin), AgentClient, Live-Protokoll
```

Features greifen über `ServerStore` auf Dienste zu:

```swift
@Environment(ServerStore.self) private var serverStore

if let seerr = serverStore.endpoint(named: "Seerr") {
    // seerr.baseURL, seerr.apiKey (live aus der Keychain)
}
```

`ATS`: http-Verbindungen zu IP-Adressen sind von App Transport Security ausgenommen, `NSAllowsLocalNetworking` erlaubt zusätzlich `.local`- und einfache Hostnamen (`Mediastack-Info.plist`).

Agent-Aktionen gehen über `serverStore.agent` (ein `actor AgentClient`, pro Server geteilt):

```swift
let tail = try await serverStore.agent?.tailLog(maxLines: 8)   // letzte Zeilen + Job-Zustand
// AgentError.notLoggedIn -> Login im Tab Server nötig
```

## App-Icon

Das Icon ist das Logo von [infinidysk](https://github.com/infinidysk/infinidysk) (MIT, Hinweis in `AppIcon-LICENSE.txt`). Quelle: `AppIcon.svg`, gerendert als `Mediastack/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` (1024×1024, ohne Transparenz, iOS rundet die Ecken selbst).
