# Unraid Media Stack

Ein Script, das einen kompletten **Usenet-Streaming-Media-Stack** auf **Unraid** oder **Debian/Ubuntu** installiert, die Apps miteinander verbindet und so weit vorkonfiguriert, dass danach kaum noch Handarbeit nötig ist. Die Plattform erkennt das Script selbst.

| App | Aufgabe | Port |
|---|---|---|
| **InfiniDysk** (NzbDAV-Fork) | Bindet NZBs als WebDAV ein, ohne sie herunterzuladen, und stellt eine SABnzbd-kompatible API bereit | 3000 |
| **rclone** (Unraid-Plugin bzw. systemd-Dienst) | Hängt das WebDAV von InfiniDysk auf dem Host ein | – |
| **Prowlarr** | Verwaltet die Indexer und verteilt sie an Radarr/Sonarr | 9696 |
| **Radarr** | Filme | 7878 |
| **Sonarr** | Serien | 8989 |
| **Jellyfin** | Mediaserver | 8096 |
| **Seerr** | Anfragen für Filme und Serien | 5055 |
| **Recyclarr** | Überträgt die deutschen TRaSH-Profile (HD, UHD) plus „[German] Any“ in Radarr/Sonarr und gleicht sie täglich ab | – |

## So funktioniert es

```
Seerr ──► Radarr / Sonarr ──► Prowlarr (Indexer)
                │
                ▼  NZB über die SABnzbd-API
           InfiniDysk ──WebDAV──► rclone-Mount (/mnt/nzbdav)
                │                        ▲
                ▼                        │ Symlinks zeigen hierhin
   completed-symlinks ──► Import in /data/media ──► Jellyfin streamt
```

Es wird nichts heruntergeladen. Radarr und Sonarr importieren nur **Symlinks**, die auf den rclone-Mount zeigen. Jellyfin streamt die Datei beim Abspielen direkt vom Usenet-Provider.

## Voraussetzungen

- **Unraid** 6.12 oder neuer, Array gestartet, Docker aktiviert, **oder**
  **Debian** 12+ bzw. **Ubuntu** 22.04+ mit systemd. Docker, rclone und die übrigen Pakete installiert das Script.
- Zugang zu einem Usenet-Provider und mindestens ein Usenet-Indexer
- Root-Zugang (Unraid: SSH oder Web-Terminal · Debian/Ubuntu: `sudo`)
- Freie Ports: 3000, 5055, 7878, 8096, 8989, 9696

## Dashboard

Unter `http://<server-ip>:8090` liegt eine kleine Übersichtsseite (Container `dashboard`, nginx):

- Links zu Seerr, Jellyfin, Radarr, Sonarr, Prowlarr und InfiniDysk
- **API-Keys** verdeckt, mit Knöpfen zum Einblenden (👁) und **Kopieren**
- **Online-Status** je App (grün/rot) und **rclone-Mount-Status**

Der Status wird **auf dem Server** geprüft, nicht im Browser. Ein Job läuft jede Minute (`bash mediastack.sh dashboard-status`), fragt die Apps über `127.0.0.1` ab, prüft den Mount und schreibt das Ergebnis nach `status.json`. Die Seite liest nur diese Datei. Deshalb funktioniert sie lokal genauso wie über HTTPS oder einen Reverse Proxy. Der Job läuft unter Unraid per Cron (`/boot/config/plugins/dynamix/mediastack-dashboard.cron`), unter Debian/Ubuntu als `mediastack-dashboard.timer`. Ist der Status älter als 5 Minuten, zeigt die Seite graue Punkte und einen Hinweis.

> Die Seite hat **keinen Login**. Jeder im LAN kann die API-Keys sehen. Port 8090 deshalb **nicht** ins Internet freigeben und auch nicht über einen Reverse Proxy veröffentlichen.

Einstellungen: `DASHBOARD_ENABLED=true|false`, `P_DASHBOARD=8090`. Die Dateien liegen in `appdata/mediastack/dashboard/` (`index.html`, `apps.json`, `status.json`) und werden bei jedem Lauf des Scripts neu geschrieben.


### Aktionen im Dashboard

Oben im Dashboard steht die Script-Version. Gibt es auf GitHub eine neuere, siehst du **„Update verfügbar“**. Außerdem prüft der Agent alle 6 Stunden, ob es für die laufenden Container neue Images gibt, nach einem Full-Update sofort. Die Leiste zeigt dann z. B. „2 Image-Updates“, betroffene Karten bekommen ein Abzeichen **Image-Update**. Daneben liegen vier Knöpfe:

| Knopf | entspricht |
|---|---|
| Self-Update | `bash mediastack.sh self-update`: neues Script, danach Update (ohne Images) |
| Update | `bash mediastack.sh update`: geänderte Einstellungen übernehmen, ohne Image-Download |
| Full-Update | `bash mediastack.sh full-update`: alle genutzten Images neu laden, Container mit neuem Image neu anlegen |
| Doctor | `bash mediastack.sh doctor --yes`: Mount prüfen und automatisch reparieren |

Auf jeder Karte gibt es zusätzlich **↻ Neu starten** für den jeweiligen Dienst. In der iOS-App kann man außerdem einen einzelnen Container aktualisieren (`bash mediastack.sh update-ct NAME`): Image neu laden und den Container nur bei neuem Image neu anlegen. Die Ausgabe läuft live in einem Konsolenfenster mit.

- **Login:** Die Knöpfe verlangen den Admin-Login der Apps (`ADMIN_USER`/`ADMIN_PASS`). Links, Status und Keys bleiben wie bisher ohne Login sichtbar.
- **Nur im LAN:** nginx lässt `/api/` nur von privaten Adressen zu und lehnt Anfragen über einen Reverse Proxy ab (`X-Forwarded-For`). Über den Proxy siehst du das Dashboard, aber ohne Knöpfe.
- **LAN-Proxy freigeben** (z. B. Zoraxy mit Zertifikat): in der `mediastack.conf` die IP des Proxys eintragen, dann `bash mediastack.sh update`.
  ```bash
  DASHBOARD_TRUSTED_PROXY="192.168.1.125"   # mehrere mit Leerzeichen, Netze als CIDR
  ```
  Nur dieser Proxy darf `X-Forwarded-For` schicken. Die echte Client-IP daraus muss ebenfalls privat sein. Der Login klappt auch über HTTPS mit eigenem Hostnamen. **Der Proxy-Eintrag fürs Dashboard darf nicht aus dem Internet erreichbar sein.**
- **Per VPN von unterwegs** (z. B. Tailscale, das Adressen aus `100.64.0.0/10` vergibt): das Netz zusätzlich freigeben, dann `bash mediastack.sh update`. WireGuard mit einem privaten Netz (10.x, 172.16–31.x, 192.168.x) braucht das nicht.
  ```bash
  DASHBOARD_ALLOW_NETS="100.64.0.0/10"      # mehrere mit Leerzeichen
  ```
- **Anmeldung bleibt erhalten:** Sitzungen (nur Hashes der Tokens) liegen in `appdata/mediastack/agent/sessions.json` und überstehen Neustarts und Updates des Agents. Ein geänderter `ADMIN_PASS` meldet alle ab. Die iOS-App nutzt dieselbe API (`ios/`).
- **Erlaubte Aktionen:** nur diese fünf. `remove`, der Wechsel des Mediaservers und alles mit Rückfragen bleiben in der Konsole.
- **Technik:** Container `mediastack-agent` (Python, Docker-Socket). Jeder Lauf startet in einem kurzlebigen Container `mediastack-job` (`debian:stable-slim`, `nsenter` auf den Host). Er überlebt deshalb das Neuanlegen von Agent und Dashboard während eines Updates. Es läuft immer nur ein Lauf gleichzeitig. Das Protokoll des letzten Laufs liegt in `appdata/mediastack/agent/job.log`.

## Plattformen

Das Script erkennt die Plattform an `/etc/unraid-version` bzw. `/etc/os-release`. Erzwingen geht mit `PLATFORM=unraid|debian` in der `mediastack.conf`.

| | Unraid | Debian / Ubuntu |
|---|---|---|
| Configs (`APPDATA`) | `/mnt/user/appdata` | `/opt/mediastack` |
| Medien | `/mnt/user/data/media/{movies,tv}` | `/srv/media/{movies,tv}` |
| rclone-Mount | `/mnt/addons/nzbdav` | `/mnt/nzbdav` |
| Benutzer (PUID:PGID) | 99:100 | Benutzer hinter `sudo`, sonst 1000:1000 |
| rclone | Plugin aus den Community Apps | rclone.org-Paket, Dienst `mediastack-mount.service` |
| Start nach Neustart | Unraid-Hooks + go-Datei | systemd (nach Docker, wartet auf InfiniDysk) |
| Watchdog | Cron (`dynamix/mediastack.cron`) | systemd-Timer `mediastack-watchdog.timer` |
| Log | `grep mediastack /var/log/syslog` | `journalctl -t mediastack` |
| Docker | vorhanden | wird bei Bedarf aus dem offiziellen Docker-Repository installiert (`INSTALL_DOCKER=true`) |

Alle Werte lassen sich in der `mediastack.conf` überschreiben. Auf Debian/Ubuntu kommen automatisch hinzu: `curl`, `jq`, `fuse3`, `gnupg`, Docker CE samt Compose-Plugin und rclone.

## Installation

**Debian/Ubuntu:**
```bash
sudo mkdir -p /opt/mediastack-setup && cd /opt/mediastack-setup
sudo wget https://raw.githubusercontent.com/kernelguru/unraid-media-stack-/main/mediastack.sh
sudo bash mediastack.sh
```

**Unraid:**

```bash
cd /mnt/user/appdata
mkdir -p mediastack-setup && cd mediastack-setup
wget https://raw.githubusercontent.com/kernelguru/unraid-media-stack-/main/mediastack.sh
bash mediastack.sh
# danach liegt mediastack.conf mit allen Standardwerten im selben Ordner
```

> Das Script ist interaktiv. Bitte **nicht** über das User-Scripts-Plugin starten, sondern im Terminal.

### Ablauf

1. Das Script fragt nach einem **Admin-Passwort**. Es gilt für Radarr, Sonarr, Prowlarr, Jellyfin und Seerr.
2. Das Script startet InfiniDysk und **pausiert**. Öffne dann `http://<server-ip>:3000` → *Settings* und trage ein:
   - **Usenet:** Provider-Host, Port, SSL, Benutzer, Passwort, Anzahl der Verbindungen
   - **SABnzbd:** Categories `movies,tv` · Rclone Mount Directory `/mnt/nzbdav` · API-Key kopieren
   - **WebDAV:** Benutzer und Passwort festlegen
3. API-Key, WebDAV-Benutzer und WebDAV-Passwort ins Terminal einfügen.
4. Den Rest erledigt das Script.
5. Indexer in **Prowlarr** hinzufügen, falls du sie nicht über `INDEXERS` in der Konfig mitgegeben hast. Prowlarr verteilt sie automatisch an Radarr und Sonarr.

Fertig. In Seerr (`http://<server-ip>:5055`) kannst du jetzt Filme und Serien anfragen.

## Konfiguration (`mediastack.conf`)

Beim ersten Lauf, also bei der Installation oder beim ersten `update` bzw. `self-update`, legt das Script **neben `mediastack.sh`** eine `mediastack.conf` an. Darin steht jede Einstellung **auskommentiert mit dem Wert, den das Script gerade verwendet**, passend zur erkannten Plattform:

```bash
#APPDATA="/mnt/user/appdata"         # Container-Configs
#P_DASHBOARD=8090
#ARR_ALLOWED_HOSTS=""
```

Zum Ändern das `#` entfernen, den Wert anpassen und dann `bash mediastack.sh update` ausführen. Eine vorhandene `mediastack.conf` wird **nie** überschrieben, auch nicht durch `self-update`. Die Datei hat die Rechte 600, weil darin z. B. ein Passwort stehen kann.

Was das Script selbst erzeugt, also Passwort, API-Keys und WebDAV-Zugang, steht nicht dort, sondern in `appdata/mediastack/secrets.env`.

## Was automatisch konfiguriert wird

- **Ordner:** `/mnt/user/data/media/{movies,tv}` und appdata, mit den richtigen Rechten (99:100, für Seerr 1000:1000)
- **rclone:** WebDAV-Mount mit `--links` (damit die Symlinks funktionieren) und VFS-Cache. Er wird unter `/mnt/addons/nzbdav` mit Mount-Propagation in alle Container eingehängt.
- **Radarr / Sonarr:**
  - API-Keys werden vorab erzeugt, Login (Forms, für das lokale Netz deaktiviert) wird gesetzt
  - Root-Ordner `/data/media/movies` bzw. `/data/media/tv`
  - InfiniDysk ist als SABnzbd-Download-Client mit passender Kategorie eingetragen
  - Die Mediainfo-Analyse ist aus, damit gestreamte Dateien nicht angelesen werden
  - Jellyfin-Benachrichtigung: Bibliotheks-Scan nach Import, Upgrade, Umbenennen und Löschen
- **Prowlarr:** Radarr und Sonarr sind als Apps angelegt (Full Sync), optional auch Newznab-Indexer
- **Jellyfin:**
  - Einrichtungsassistent wird durchlaufen, Admin-Benutzer angelegt
  - Bibliotheken *Filme* und *Serien*. Trickplay- und Kapitelbilder sind aus, das ist beim Streaming wichtig.
  - API-Key für Radarr und Sonarr
  - Hardware-Transcoding über `/dev/dri`, sofern vorhanden
- **Seerr:** Login über Jellyfin, Bibliotheken aktiviert, Radarr und Sonarr als Standard-Server eingetragen
- **Unraid:** Die Container erscheinen im Docker-Tab mit WebUI-Link und Icon. Die Logs sind auf 30 MB pro Container begrenzt.

Zugangsdaten und API-Keys landen in `/mnt/user/appdata/mediastack/secrets.env` (Rechte 600).

## Befehle

```bash
bash mediastack.sh                    # installieren/konfigurieren – erneut ausführbar
bash mediastack.sh update             # geänderte Konfiguration übernehmen (ohne Image-Download)
bash mediastack.sh full-update        # zusätzlich alle genutzten Images neu laden
bash mediastack.sh self-update        # neue Script-Version von GitHub holen, danach automatisch "update"
bash mediastack.sh recreate jellyfin  # einzelne Container neu anlegen (mehrere möglich)
bash mediastack.sh status             # Status der Container + Script-Version
bash mediastack.sh mediaserver emby   # Mediaserver wechseln (jellyfin|emby)
bash mediastack.sh doctor             # rclone-Mount prüfen, Reparatur mit Rückfrage
bash mediastack.sh doctor --yes       # dasselbe ohne Rückfrage
bash mediastack.sh watchdog pause     # Mount-Überwachung pausieren (resume = fortsetzen)
bash mediastack.sh remove             # Container entfernen (Configs und Medien bleiben erhalten)
```

## InfiniDysk: Arr-Anbindung, Health-Checks und Reparatur

Das Script trägt in InfiniDysk automatisch ein (`INFINIDYSK_ARR=true`, Standard):

- **Arr-Instanzen:** Radarr und Sonarr mit ihren API-Keys. Damit laufen Arr-Health auf der Übersicht, das Queue-Management und Reparaturen über die Arr-Apps.
- **Reparatur** an (`repair.enable`), Bibliotheksverzeichnis `/data/media` (`media.library-dir`). Die Bibliothek wird dafür mit Schreibzugriff unter demselben Pfad wie in Radarr und Sonarr eingebunden.
- **Queue-Regeln** nach den Empfehlungen der InfiniDysk-Doku:

| Meldung in Radarr/Sonarr | Aktion |
|---|---|
| No files found are eligible for import · Sample · Unable to determine if file is a sample · No audio tracks detected · Found archive file | Entfernen, Blocklist, neu suchen |
| Not an upgrade (Film/Episode) · Not a Custom Format upgrade | Entfernen + Blocklist |
| Episode file already imported | Entfernen |
| ID-Abgleich, Ordnername, Staffel/Episode passt nicht | Nichts tun (manuell prüfen) |

Neue Suchen sind auf höchstens 3 innerhalb von 30 Minuten pro Film oder Episode begrenzt. Die Werte setzt das Script per `NZBDAV_CONFIG__…`. In der InfiniDysk-Oberfläche sind sie deshalb schreibgeschützt. Wer sie selbst pflegen will, setzt `INFINIDYSK_ARR=false`.

## Dashboard: Reiter und Einstellungen

Das Dashboard hat vier Reiter:
- **Übersicht:** Mount-Status und App-Karten, ohne Login
- **System:** Aktionen (Self-Update, Update, Full-Update, Doctor) sowie die Karten für Agent, Watchdog und Theme-Musik
- **Protokoll** (Login): Ausgabe des laufenden bzw. letzten Laufs, Eingriffe des Watchdogs
- **Einstellungen** (Login): rund 60 Optionen in Gruppen: Allgemein, Mediaserver, Qualität & TRaSH, rclone & InfiniDysk, Add-ons, Proxy, Benachrichtigungen, Watchdog, Erweitert

So funktioniert die Einstellungsseite:
- **Felder:** Jedes Feld zeigt eine Hilfe und was eine Änderung auslöst. Geänderte Felder sind markiert.
- **Prüfen & anwenden:** Zeigt erst die Liste der Änderungen (alt → neu, mit Auswirkung) und startet dann das Update. Die Ausgabe läuft im Protokoll-Reiter.
- **Mediaserver-Wechsel:** im Web möglich, mit Warnung, denn Seerr wird dabei neu eingerichtet.
- **Verlauf:** Die letzten 5 Stände bleiben gespeichert und lassen sich wiederherstellen.
- **Vorrang der Datei:** Werte, die in der `mediastack.conf` stehen, sind gesperrt. **Aus mediastack.conf übernehmen** (oder `bash mediastack.sh conf-migrate`) verschiebt sie ins Dashboard und kommentiert sie in der Datei aus (Sicherung `mediastack.conf.bak-<Datum>`).
- **Bleiben in der Datei:** Pfade und Plattform (`APPDATA`, `DATA`, Mount-Pfade, `PUID`/`PGID`, `PLATFORM`, `RCLONE_MODE`), `DASHBOARD_ENABLED`, `DASHBOARD_TRUSTED_PROXY` und `DASHBOARD_ALLOW_NETS`. Damit kann man sich im Web weder aussperren noch Daten verschieben.
- **Speicherort:** `appdata/mediastack/agent/settings.env` (Rechte 600), Verlauf in `agent/settings-history/`.

### NZBHydra2 (`NZBHYDRA_ENABLED`)
- Container `nzbhydra2` auf Port 5076. Login: Admin-Benutzer der Apps, Form-Login.
- **Indexer kommen aus Prowlarr:** Jeder aktive Usenet-Indexer wird als „Prowlarr: Name“ eingetragen, über seinen eigenen Prowlarr-Endpunkt (`http://<IP>:9696/<id>/api`). Eigene Indexer in Hydra bleiben erhalten.
- Der **Watchdog gleicht alle 5 Minuten ab.** Bei Änderungen in Prowlarr wird Hydra kurz gestoppt, die `nzbhydra.yml` angepasst und Hydra wieder gestartet.
- **Version** (`NZBHYDRA_VERSION`, ab Script 4.15.0): `latest` oder eine feste Version wie `8.9.0`, im Dashboard unter *Einstellungen → Erweitert*. Eine feste Version bleibt auch bei `full-update` stehen.
  - Vor jedem Versionswechsel sichert das Script die Daten. Startet die neue Version nicht, kommen bisherige Version und Daten zurück. Dieselbe Version wird erst nach einer neuen Auswahl oder mit einem neuen Image wieder probiert.
  - **Von 9.x auf 8.x** startet Hydra mit leerer Konfiguration, weil 8.x die Daten von 9.x nicht lesen kann. API-Key, Login und Prowlarr-Indexer trägt das Script neu ein. Verlauf und eigene Einstellungen liegen in `appdata/nzbhydra2.v<Version>-<Datum>`.
  - Alte Versionen bekommen keine Sicherheitskorrekturen, deshalb nur im LAN betreiben.

### Newznab-Proxy (`NEWZNAB_PROXY_ENABLED`, ab Script 4.14.0)
- Container `newznab-proxy` auf Port 5077, eigene Weboberfläche mit dem Admin-Login der Apps.
- Sitzt zwischen Prowlarr und den Indexern. Der **User-Agent** ist für Suche und Download getrennt einstellbar (SABnzbd, NZBGet, Prowlarr, Sonarr, eigener Text), auch pro Indexer.
- **Limits** pro Indexer (24 Stunden, pro Minute) und **Cache** für Suchen und NZBs, damit gleiche Anfragen den Indexer nur einmal erreichen.
- Indexer trägst du in der Oberfläche ein, **In Prowlarr anlegen** übernimmt sie nach Prowlarr. Den alten, direkten Eintrag dort danach deaktivieren.
- Anleitung und Betrieb ohne Media-Stack: [`newznab-proxy/`](newznab-proxy/README.md)

### AIOStreams (`AIOSTREAMS_ENABLED`)
- Container `aiostreams` auf Port 3100. Die nzbDAV-Zugangsdaten (InfiniDysk) sind fest vorgegeben und im UI versteckt (`FORCED_SERVICE_CREDENTIALS`). Mit NZBHydra2 ist es als eingebaute Quelle eingetragen (`BUILTIN_NZBHYDRA_*`).
- Das Script legt eine Konfiguration per API an (Dienst nzbDAV und Addon NZBHydra2, Passwort = Admin-Passwort). Den **Install-Link** (`…/manifest.json`) gibt es verdeckt auf der Dashboard-Karte, für die AIOStreams-App oder Stremio.
- Streams laufen über den eingebauten Proxy von AIOStreams (`AIOSTREAMS_AUTH` = Admin-Login). Die WebDAV-Zugangsdaten landen so nicht in Stream-Links.
- **TorBox + TorrentsDB** (`TORBOX_API_KEY`): Key im Dashboard eintragen, dann hinterlegt das Script TorBox als Dienst (fest, im UI versteckt) und aktiviert das Addon TorrentsDB. TorBox löst Torrents serverseitig auf und streamt – nichts läuft über deine IP.
- **Kein P2P über deine IP:** `DISABLED_STREAM_TYPES=p2p` ist fest gesetzt und die eingebaute Torrent-Engine (`TORRENT_ENGINE`) bleibt aus. Fällt TorBox aus, gibt es für den Treffer einfach keinen Stream – kein Rückfall auf Direktverbindung.
- Ändert sich die gewünschte Konfiguration (z. B. TorBox dazu), legt das Script sie neu an; der alte Benutzer bleibt dabei unangetastet.
- Die Apps brauchen meist **HTTPS**, dafür ist der Proxy da.

### Proxy mit HTTPS (`PROXY_ENABLED`)
- **Traefik** (`mediastack-proxy`), Zertifikate von Let's Encrypt. Alle Dienste sind **nur aus privaten Netzen** erreichbar.
- **Zertifikat über** (`PROXY_CHALLENGE`):
  - **DNS-01** (empfohlen): ein Wildcard-Zertifikat für die Stamm-Domain und `*.Stamm-Domain`, ohne Portfreigabe. Braucht die Zugangsdaten des DNS-Anbieters.
  - **TLS-ALPN-01**: ein Zertifikat pro Hostname. **Port 443 muss aus dem Internet auf den Proxy weitergeleitet sein.** Kein DNS-Anbieter nötig. Die Dienste bleiben trotzdem nur im LAN erreichbar, von außen kommt nur die Prüfung von Let's Encrypt durch.
- **DNS-Anbieter** als Auswahl (deSEC, Cloudflare, Hetzner, IONOS, netcup, PowerDNS, ALL-INKL, INWX, IPv64, Duck DNS, Dynu, Gandi, OVH, Route 53, DigitalOcean, Porkbun, Namecheap oder „Anderer“ mit lego-ID). Jeder Anbieter hat eigene, beschriftete Felder mit Hinweis, wo es den Wert gibt. Leere Felder bleiben unverändert. Bei deSEC und Cloudflare prüft **„Zugang prüfen & Domains laden“** den Zugang und füllt die Auswahl der Stamm-Domain.
- **Stamm-Domain** (`PROXY_DOMAIN`): Das Dashboard bekommt sie selbst, die Dienste bekommen Subdomains. Empfehlung: eine eigene Subdomain wie `media.example.de` statt der Haupt-Domain.
- **Subdomains** (`PROXY_SUBDOMAINS`), Vorschlag: Dashboard `@` (= Stamm-Domain), `seerr`, `emby`/`jellyfin`, `radarr`, `sonarr`, `prowlarr`, `hydra`, `aio`, `dav` (InfiniDysk). Jeder Dienst lässt sich umbenennen oder abschalten, die volle Adresse steht als Vorschau daneben.
- **Unraid:** eigene LAN-IP (`PROXY_IP`, Netz `br0`), denn 80/443 gehören der Unraid-Oberfläche. **Debian:** ohne `PROXY_IP` auf 80/443 des Servers.
- **A-Records** (`PROXY_DNS_RECORDS`, deSEC/Cloudflare): für alle eingeschalteten Hostnamen auf die Proxy-IP. **Vorhandene fremde Einträge werden nie überschrieben** (z. B. deine Webseite auf der Haupt-Domain). Das Script ändert nur Einträge, die es selbst angelegt hat (`appdata/mediastack/dns-managed`). Router mit DNS-Rebind-Schutz (FRITZ!Box): Domain als Ausnahme eintragen.
- **DNS-Prüfung** (`PROXY_DNS_RESOLVERS`): leer = Traefik nutzt den DNS deines Netzes und wartet fest `PROXY_DNS_WAIT` Sekunden (Standard 300; deSEC verteilt neue Einträge teils erst nach Minuten auf alle Nameserver), statt die Sichtbarkeit des TXT-Eintrags über öffentliche Resolver zu prüfen. Passt, wenn die Firewall DNS ins Internet blockt. Mit z. B. `1.1.1.1:53,9.9.9.9:53` wird geprüft.
- **deSEC-Token**: braucht Schreibrecht für `_acme-challenge.<Stamm-Subdomain>` (TXT), bei automatischen A-Records auch für deren Namen. Ohne Policies hat der Token vollen Zugriff.
- Das Dashboard ist über seine HTTPS-Adresse samt Knöpfen erreichbar, die App-Links zeigen auf die HTTPS-Adressen. Zoraxy läuft unabhängig daneben.

## Whisparr entdecken (TPDB)

`WHISPARR_DISCOVER=true` (nur mit Whisparr) blendet im Dashboard die Kachel **„Whisparr entdecken“** ein. Dahinter ein eigener Bereich mit Suche, „Neu“, Studios, Darstellern und Kategorien aus **ThePornDB (TPDB)** und einem Knopf **„Zu Whisparr“** (legt den Titel an, überwacht, Suche angestoßen).

- **Eigener Login:** Der Bereich ist über HTTP-Basic-Auth geschützt (`DISCOVER_USER`/`DISCOVER_PASS`), getrennt vom App-Admin. Beim Klick auf die Kachel kommt erst dieser Login.
- **TPDB-Token:** `TPDB_TOKEN` (kostenlos, theporndb.net → Konto → API Tokens; Whisparr selbst braucht keinen). Der Token bleibt serverseitig; der Agent ruft TPDB im Hintergrund auf.
- Standardmäßig **aus**. Nur im LAN erreichbar wie das übrige Dashboard.
- **Whisparr-Metadatenquelle:** In Whisparr unter Settings → General die Metadatenquelle für Filme auf **ThePornDB** stellen. Sonst sucht Whisparr bei TMDb und findet die meisten Titel nicht. „Zu Whisparr“ übergibt die TPDB-ID.
- Funktionen: Filme/Szenen, Sortierung „Neu erschienen“/„Neu bei TPDB“, Laufzeitfilter, echte Filter nach Studio, Darsteller und Kategorie, Nachladen beim Scrollen, Detailansicht, Lieblingsstudios (★) mit eigener Ansicht, Markierung „in Whisparr“. TPDB liefert keine Bewertungen, daher gibt es keine Sortierung nach Qualität.

## Plex (zusätzlich)

`PLEX_ENABLED=true` startet Plex **neben** Emby/Jellyfin. Seerr bleibt beim Hauptserver.

- **Anmelden:** Claim-Token von [plex.tv/claim](https://plex.tv/claim) holen und im Dashboard unter Einstellungen → Mediaserver eintragen. Der Token ist nur 4 Minuten gültig, also direkt vor dem Speichern holen. Danach wird er nicht mehr gebraucht.
- **Bibliotheken:** Filme, Serien, Musik, jeweils mit den lokalen Ordnern und den passenden SMB-Freigaben. Adult kommt nicht nach Plex.
- **Streaming-freundlich:** Abgeschaltet sind Vorschaubilder, Kapitelbilder, Intro-, Abspann- und Werbe-Erkennung, Lautstärke- und Musik-Analyse, die tiefe Medienanalyse und das Überwachen der Ordner. Auf dem Usenet-Mount würde sonst jede Datei einmal komplett gestreamt. Neue Dateien melden Radarr, Sonarr und Lidarr direkt an Plex.
- Plex läuft im Host-Netz (Port 32400) und bekommt eine vorhandene `/dev/dri` für Hardware-Transcoding durchgereicht. Das braucht bei Plex einen Plex Pass.
- **Plex-Watchlist → Seerr** (`PLEX_WATCHLIST=true`): Der Dashboard-Agent liest alle 2 Minuten die Watchlist deines Plex-Kontos und fragt neue Titel in Seerr an, Serien mit allen Staffeln. Die Anfragen laufen über den Seerr-API-Key, also als Admin, und sind damit automatisch freigegeben. Was schon vorhanden oder angefragt ist, wird übersprungen, jeder Titel nur einmal. Seerr bleibt dabei bei Emby/Jellyfin. Die Dashboard-Karte „Plex-Watchlist“ zeigt den letzten Abgleich und die zuletzt angefragten Titel, „Jetzt abgleichen“ startet ihn sofort.

## Musik und Lidarr

`LIDARR_ENABLED=true` startet Lidarr (Port 8686):

- Download über InfiniDysk mit der Kategorie `music`. Bei InfiniDysk 2.x wird sie automatisch angelegt, bei 1.x bitte im SABnzbd-Tab ergänzen.
- Ablage in `/data/media/music`. Musik wird kopiert, nicht verlinkt, und ist danach unabhängig vom Usenet-Mount.
- Prowlarr synchronisiert die Indexer, Emby/Jellyfin und Plex bekommen die Bibliothek **Musik**.

## Externe SMB-Freigaben

Im Dashboard unter **Einstellungen → SMB-Freigaben**: je Freigabe Name, Medientyp (Filme / Serien / Musik), Server, Freigabe, optional Unterordner, Benutzer und Passwort.

- Der Container `mediastack-smb` (rclone) hängt jede Freigabe **nur lesend** unter `/mnt/mediastack-smb/<name>` ein, auf Unraid unter `/mnt/remotes/mediastack-smb/<name>`. In den Mediaservern heißt sie `/mnt/smb/<name>`. Das geht auch im unprivilegierten LXC, FUSE reicht.
- Die Freigabe wird automatisch in die passende Bibliothek von Emby/Jellyfin **und** Plex eingetragen. Entfernst du sie, verschwindet sie dort wieder. Ordner, die du selbst hinzugefügt hast, bleiben unberührt.
- Alle 30 s wird geprüft und bei Bedarf neu eingehängt. Die Mediaserver binden den Elternordner ein und sehen einen neuen Mount ohne Neustart. Nicht erreichbare Freigaben zeigt das Dashboard, und Gotify meldet sie.
- Passwörter gehen nur über stdin an `rclone obscure` und stehen in `appdata/mediastack/smb/rclone.conf` (Rechte 600). In den Einstellungen sind sie maskiert, ein leeres Passwortfeld heißt „unverändert“.
- Radarr und Sonarr sehen die Freigaben nicht. Sie sind reine Bibliotheken für die Mediaserver.

## Such-Wrapper (Indexer-Stufen, deutsche Titel, Whisparr-Suche)

`SEARCH_WRAPPER=true` setzt einen kleinen Wrapper zwischen die Apps und Prowlarr:

```
Radarr/Sonarr/Lidarr/Whisparr ──► mediastack-search (:5078) ──► Prowlarr ──► Indexer
```

- **Spricht nur mit Prowlarr.** Die Indexer sehen weiter nur Prowlarr mit dessen User-Agent und Limits. Kein https→http, keine externe Titel-API. NZB-Downloads und Caps gehen unverändert durch, Redirects gibt der Wrapper an die App zurück.
- Das Script trägt in Prowlarr bei jeder App eine eigene Wrapper-Adresse ein (`…:5078/radarr`, `/sonarr`, `/lidarr`, `/whisparr`) und stößt einen Indexer-Sync an. Beim Ausschalten stellt es alles zurück.

### Indexer-Stufen

Im Dashboard unter **Einstellungen → Such-Wrapper → Indexer-Stufen**. Die Liste kommt live aus Prowlarr.

- **Stufe 1** wird immer zuerst gefragt, ihr RSS läuft normal. Bei **Stufe 2/3** fragt der Wrapper den RSS-Feed höchstens alle 6 Stunden echt ab und antwortet sonst aus dem Zwischenspeicher. Leer antwortet er nie, sonst scheitern die Tests der Apps beim Anlegen von Indexern.
- **Stufe 2** wird nur gefragt, wenn Stufe 1 nichts liefert. **Stufe 3** nur, wenn auch Stufe 2 nichts liefert. Die Anfragen an die anderen Stufen bekommen dann eine leere Antwort, bei deren Indexern kommt nichts an.
- **Eskalation an alle Stufen:**
  - Wird dieselbe Suche innerhalb von 30 Minuten wiederholt, etwa eine Interaktive Suche ein zweites Mal, geht sie an alle Stufen.
  - Holt Radarr bzw. Sonarr 4 Minuten nach einer Suche nichts aus den Treffern von Stufe 1, gibt der Wrapper den Titel frei und stößt die Suche in der App neu an.
- Ohne Indexer auf Stufe 1 sind die Stufen aus. Prowlarrs Verbindungstest (Test-Indexer 0) geht immer unverändert durch.

So sehen die Indexer weniger Anfragen ohne Grab, die bei vielen Indexern wie Streaming aussehen.

### Deutsche Titel und Umlaute

- Heißt ein Release nach dem deutschen Titel (`Haus.des.Geldes.S01E01.German…`), bekommt es für Sonarr den Titel, den Sonarr kennt (`Money Heist S01E01 German…`). Bei Radarr genauso. Die Titel kommen aus der App selbst (alternative Titel) und deutsch aus TMDB über Seerr.
- „Brücke“ und „Bruecke“ gelten als gleich.
- Textsuchen ohne Treffer werden mit Umlaut-Varianten wiederholt (ä → ae / a, ß → ss), höchstens 2 Zusatzsuchen.

### Whisparr-Suche

- Ordnet den Suchtext dem Film bzw. der Szene in Whisparr zu (Titel, Jahr, Studio, Datum, alternative Titel) und prüft die Treffer: Nummer (04 = 4), Jahr (±1), Studio, Datum. „Titel 2“ zählt nicht als „Titel“.
- Kommt nichts Passendes, probiert sie bessere Suchbegriffe: ohne Jahr, ohne Satzzeichen, ohne führende Null, Studio + Titel, bei Szenen `TabooHeat 26.12.28`.
- Benennt sicher passende Releases um (`Load.Sharing.4.XXX.1080p` → `Load Sharing 04 (2026) XXX 1080p`) und lernt, was wirkt.

**Status:** `http://<server-ip>:5078` (Login wie die Apps) zeigt die Stufen (gefragt, übersprungen, RSS übersprungen), die Zahlen je App, die Eskalationen und den Whisparr-Lernstand. Dieselben Zahlen gibt es als JSON unter `/api/stats` (gleicher Login), die iOS-App zeigt sie unter *Server → Such-Statistik*.

## Indexer-Statistik

Das Dashboard zeigt unter **Indexer** die Zahlen aus Prowlarr für 24 Stunden, 7 Tage oder 30 Tage:
- die Anteile an Anfragen und Grabs als Balken
- eine Tabelle mit Anfragen, RSS, Grabs, **Grabs je 100 Anfragen**, Fehlern und Antwortzeit, bei aktiven Stufen auch mit der Stufe

Suchen, die über NZBHydra2 laufen, sieht Prowlarr nicht. In der iOS-App steht dieselbe Statistik unter *Server → Such-Statistik*.

## InfiniDysk 2.x (Upgrade)

Standard ist weiterhin InfiniDysk 1.x. Den Umstieg auf 2.x (Neuentwicklung in Rust, Image `infinidysk-next`, ein Port, eingebauter FUSE-Mount) startest du im Dashboard unter *System → InfiniDysk 2.x* oder mit `bash mediastack.sh infinidysk-upgrade`.

**Ablauf (automatisch):**
1. InfiniDysk wird angehalten, `appdata/infinidysk` nach `appdata/infinidysk-2` kopiert. Die 1.x-Daten bleiben unverändert und sind der Rückweg.
2. Trockenlauf mit `import-report`, die Ausgabe steht im Protokoll. Meldet er einen Fehler, bleibt 1.x.
3. **Debian/Ubuntu:** rclone (Dienst bzw. Container) wird abgeschaltet, InfiniDysk 2.x hängt `MOUNT_HOST` selbst ein (`/dev/fuse`, `SYS_ADMIN`). **Unraid:** rclone bleibt, weil ein Mount aus einem Container dort nicht zuverlässig auf dem Host ankommt. 2.x liefert dann nur das WebDAV.
4. 2.x startet und übernimmt beim ersten Start Provider, Arr-Instanzen, Kategorien, API-Key, WebDAV- und Admin-Login, Bibliothek, Verlauf und Queue (bis zu 10 Min.).
5. Prüfung: WebDAV-Login, Mount auf dem Host und in Radarr/Sonarr/Mediaserver, ein Bibliotheks-Symlink lesbar. Schlägt etwas fehl, läuft automatisch wieder 1.x mit rclone, und Gotify meldet den Grund.

Radarr/Sonarr und AIOStreams nutzen weiter denselben Port, der API-Key bleibt. Arr-Instanzen und Bibliotheksordner setzt das Script per `INFINIDYSK__…`-Variablen (im UI gesperrt). Die Queue-Regeln von 1.x gibt es in 2.x so nicht mehr, 2.x räumt hängende Imports selbst auf (`arr.queue_management`).

**Updates mit automatischem Rollback (ab Script 4.11.0):** 2.x läuft auf `infinidysk-next:latest` statt auf einer festen Version. Wird ein neues Image gestartet (Update, Full-Update, `update-ct infinidysk`, Knopf in der App), sichert das Script vorher `appdata/infinidysk-2` nach `appdata/infinidysk-2.pre-update` und prüft danach bis zu 5 Minuten (`ND2_START_TIMEOUT`), ob der Container läuft, nicht neu startet und `/healthz` antwortet. Ein Image, das nicht `linux/amd64` ist (wie das kaputte ARM-Image), wird gar nicht erst gestartet.
- **Klappt der Start:** Das Image wird als stabil gemerkt (lokaler Tag `mediastack/infinidysk-next:stable`, Digest in `appdata/mediastack/infinidysk2.stable`), die Sicherung gelöscht.
- **Klappt er nicht:** Die Konfiguration von vor dem Update kommt zurück (der Stand der kaputten Version bleibt in `appdata/infinidysk-2.failed`), die letzte stabile Version startet wieder, und Gotify meldet den Grund. Das kaputte Image wird gemerkt und erst wieder probiert, wenn `latest` ein anderes Image liefert.
- Beim ersten Lauf gilt die bisher laufende Version als stabil. Fehlt der Tag (z. B. nach `docker image prune -a`), lädt das Script die stabile Version per Digest neu, notfalls `v2.1.0`.

**Versionsauswahl (ab Script 4.13.0):** Im Dashboard unter *System → InfiniDysk-Version* und in der App unter *Admin → InfiniDysk-Version* stehen `latest`, `nightly` und die Releases von ghcr.io zur Wahl (CLI: `bash mediastack.sh infinidysk-version latest|nightly|vX.Y.Z`). Die gewählte Version wird geladen, gestartet und geprüft, mit derselben Sicherung und demselben Rollback wie oben. Jeder Versuch landet im Verlauf (`appdata/mediastack/infinidysk2.history`), die Liste zeigt je Version „stabil“ oder „startete nicht“. Eine bewusst gewählte Version wird auch dann probiert, wenn sie früher nicht startete.
- Die Wahl gilt dauerhaft. `latest`/`nightly` folgen neuen Builds, ein Release-Tag bleibt fest.
- **Full-Update** aktualisiert InfiniDysk mit (`INFINIDYSK_AUTO_UPDATE=true`, Einstellungen → rclone & InfiniDysk). Aus = InfiniDysk ändert sich nur über die Versionsauswahl.
- Zurück auf eine ältere Version (oder von nightly auf latest) klappt nur, wenn sie die Datenbank lesen kann. Sonst greift der Rollback und die bisherige Version läuft weiter.
- `INFINIDYSK_CHANNEL` in der mediastack.conf ist nur der Startwert, die Auswahl hat Vorrang. Ein fest gesetztes `IMG_INFINIDYSK2` sperrt die Auswahl.

**Architektur:** Die Images sind Multi-Arch (amd64 und arm64). Das Script nimmt fest die Architektur des Docker-Hosts (`--platform linux/amd64` auf Unraid/x86, `linux/arm64` auf ARM) und startet ein Image nur, wenn es genau diese Architektur hat. Überschreiben mit `ND2_PLATFORM` in der mediastack.conf.

**Proxmox-LXC:** Im unprivilegierten LXC kann 2.x den FUSE-Readahead nicht setzen (Warnung beim Start, die Wiedergabe läuft trotzdem). Abhilfe auf dem **Proxmox-Host**: `extras/proxmox-infinidysk-tune.sh` herunterladen und `bash proxmox-infinidysk-tune.sh install <LXC-ID>` ausführen. Ein Timer setzt dann jede Minute für genau diesen Mount `read_ahead_kb=5000`, `max_background=64` und `congestion_threshold=48` (Preset „Balanced“). Kontrolle mit `… status`, entfernen mit `… uninstall`.

**Zurück:** *System → InfiniDysk 1.x* oder `bash mediastack.sh infinidysk-rollback`. Dann gilt wieder der Stand von vor dem Upgrade, was unter 2.x hinzukam, wird nicht übernommen.

## Benachrichtigungen (Gotify)

```bash
GOTIFY_URL="https://gotify.example.de"   # mediastack.conf
GOTIFY_TOKEN="A…"                        # Gotify → Apps → Create Application
#GOTIFY_PRIORITY=5                       # Ausfälle/Fehler bekommen +3
#GOTIFY_ARR=true                         # Radarr/Sonarr: Download/Upgrade melden
```
Test: `bash mediastack.sh notify-test`

| Ereignis | Wann |
|---|---|
| Watchdog | Container gestartet bzw. neu gestartet, aufgegeben (+3), läuft wieder |
| rclone-Mount | automatisch repariert, Ausfall ohne Reparatur (+3), wieder in Ordnung |
| Arr-Health | neuer Fehler bei Radarr, Sonarr oder Prowlarr (+3), behoben |
| Updates | neue Script-Version, neue Images (je einmal) |
| Läufe aus dem Dashboard | Update, Full-Update, Self-Update, Doctor fertig bzw. mit Fehler (+3) |
| Radarr/Sonarr (`GOTIFY_ARR`) | Film/Episode heruntergeladen, Upgrade. Die Nachrichten kommen direkt aus den Apps, Verbindung „mediastack Gotify“ |

Gemeldet wird nur bei Änderungen, nicht alle 5 Minuten erneut. Der Token geht per stdin an `curl` und taucht nicht in der Prozessliste auf.

## Theme-Musik für Filme und Serien

```bash
THEME_MUSIC=true        # in mediastack.conf, Standard: aus
#THEME_SERIES=true      # Serien
#THEME_MOVIES=true      # Filme
```
Der Container `mediastack-themes` prüft stündlich alle Serien (Sonarr) und Filme (Radarr). Fehlt eine `theme.mp3`, legt er sie in den Film- bzw. Serienordner. Emby und Jellyfin spielen sie beim Öffnen ab.

- **Serien:** Theme von Plex (`tvthemes.plexapp.com/<TVDB-ID>.mp3`). Hat Plex keins, wird ThemerrDB gefragt.
- **Filme:** ThemerrDB (LizardByte) liefert einen YouTube-Link, `yt-dlp` lädt den Ton als MP3. Höchstens 40 YouTube-Downloads pro Lauf, `yt-dlp` wird täglich aktualisiert.
- **Vorhandene Dateien:** Eine vorhandene `theme.mp3` bzw. ein vorhandener `theme-music`-Ordner wird nie überschrieben. Ohne Theme wird 30 Tage später erneut gefragt, nach Fehlern einen Tag später. Der Stand liegt in `appdata/mediastack/themes/state.json`.
- **Rechtliches:** Plex stellt die TV-Themes nur für die eigene Software bereit, und YouTube-Downloads widersprechen den YouTube-Nutzungsbedingungen. Gedacht ist das nur für den privaten Gebrauch, deshalb ist es standardmäßig aus.
- **Lautheit:** Alle geladenen Themes werden mit `ffmpeg` (`loudnorm`, EBU R128) auf `THEME_LOUDNESS` angeglichen, Standard −20 LUFS. Bereits geladene einmalig, neue direkt beim Download. Selbst abgelegte `theme.mp3` bleiben unverändert. `THEME_LOUDNESS=off` schaltet das ab.
- **Log:** `docker logs mediastack-themes`

## Theme-Videos (Hintergrund-Videos)

`THEME_VIDEOS=true` legt pro Film bzw. Serie ein kurzes Video in `backdrops/theme.mp4`. Emby und Jellyfin spielen es auf der Detailseite im Hintergrund ab. In Jellyfin musst du das pro Benutzer unter *Anzeige → Theme-Videos* einschalten, und nicht jede TV-App kann es.

- **Inhalt:** 4 Ausschnitte à 3 s (bei 15, 30, 45 und 60 % der Laufzeit) mit Überblendung, 960 px breit, ohne Ton (die Theme-Musik läuft weiter), 1–3 MB. Bei Serien aus der ersten Folge (S01E01, keine Specials). HDR wird auf SDR umgerechnet.
- **Leise:** nur im Zeitfenster `THEME_VIDEOS_WINDOW` (Standard `02:00-05:30`), höchstens `THEME_VIDEOS_PER_NIGHT` Titel (Standard 20), einer nach dem anderen mit 60 s Pause. Der Container ist auf 1 CPU-Kern begrenzt und läuft mit niedrigster Priorität. Mit Intel-/AMD-GPU (`/dev/dri`) wird per VAAPI dekodiert und skaliert, sonst per CPU. Solange jemand im Mediaserver ein Video schaut, wartet der Job.
- **Reihenfolge:** neueste Titel zuerst. Datenmenge aus dem Usenet grob 50–150 MB pro Titel.
- **Vorhandene Videos** in `backdrops/` bleiben unangetastet. Fehler (auch Dateien, die nach 4 Minuten pro Ausschnitt noch nichts liefern) werden nach 7 Tagen erneut versucht, zu kurze Titel (< 2 Min.) nach 60 Tagen. Stand: `appdata/mediastack/themes/backdrops.json`.
- **Dashboard:** Karte *Theme-Videos* unter System mit Fortschritt. *Jetzt starten* erzeugt sofort bis zu `THEME_VIDEOS_PER_NIGHT` Videos, ohne aufs Zeitfenster zu warten.
- **Log:** `docker logs mediastack-backdrops`

## Mediaserver: Jellyfin oder Emby

Bei der **Erstinstallation** fragt das Script, welcher Mediaserver installiert werden soll. Standard ist Jellyfin. Fest vorgeben lässt er sich mit `MEDIASERVER=jellyfin|emby` in der `mediastack.conf`.

| | Jellyfin | Emby |
|---|---|---|
| Kosten | kostenlos | Grundfunktionen kostenlos |
| Hardware-Transcoding | ja, wird automatisch eingerichtet | nur mit **Emby Premiere**. Die GPU wird durchgereicht, einschalten musst du es in Emby |
| Bibliothek „Adult“ nur für Admins | automatisch | von Hand einrichten |

Eingerichtet werden bei beiden: Admin-Konto, die Bibliotheken *Filme* und *Serien*, API-Key, die Benachrichtigung aus Radarr und Sonarr, Seerr und das Dashboard.

**Emby:** Nach der Meldung von Radarr bzw. Sonarr frischt Emby die Bibliothek nur teilweise auf und übergeht dabei neue Ordner. Deshalb legt das Script zusätzlich einen Webhook **„Emby-Scan“** an. Er startet nach Import, Upgrade, Umbenennen und Löschen einen vollständigen Bibliotheksscan (`/emby/Library/Refresh`). Beide nutzen Port 8096. Es läuft immer nur einer.

**Netzwerk:** Der Mediaserver läuft im Host-Netzwerk (`MEDIASERVER_HOST_NET=true`). Nur so finden die Emby- bzw. Jellyfin-Apps den Server im LAN automatisch (7359/udp), DLNA (1900/udp) funktioniert, und der Server meldet seine echte LAN-Adresse statt `172.17.x.x`. Voraussetzung ist Port 8096. Mit einem anderen `P_JELLYFIN` bleibt das Script beim Bridge-Netz.

**Wechsel nach der Installation:**
```bash
bash mediastack.sh mediaserver emby       # bzw. jellyfin
```
1. Der bisherige Container wird entfernt. Seine Daten bleiben in `appdata/jellyfin` bzw. `appdata/emby`, ein Zurückwechseln findet also alles wieder.
2. **Seerr wird neu eingerichtet**, denn Seerr kann nur einen Mediaserver. Bisherige Anfragen und Seerr-Benutzer gehen dabei verloren. Die alte Konfiguration bleibt als `appdata/seerr.bak-<Datum>` liegen.
3. Radarr, Sonarr (Benachrichtigung) und das Dashboard werden auf den neuen Server umgestellt.
4. Gesehen-Status und Wiedergabefortschritt werden **nicht** übertragen.

## Hardware-Beschleunigung (Jellyfin)

Mit `JELLYFIN_HWACCEL=auto` (Standard) erkennt das Script die GPU, reicht sie an den Jellyfin-Container durch und stellt Jellyfin passend ein (*Dashboard → Wiedergabe → Transcoding*):

| GPU | Jellyfin | Container |
|---|---|---|
| Intel (iGPU/Arc) | **QSV** inkl. HDR-Tonemapping | `--device /dev/dri` + linuxserver-Mod `jellyfin-opencl-intel` |
| AMD | **VAAPI** | `--device /dev/dri` |
| NVIDIA | **NVENC** inkl. Tonemapping | `--runtime=nvidia`, alle GPUs |

Aktiviert werden Hardware-Encoding und -Decoding für H.264, HEVC (auch 10 Bit), MPEG-2, VC-1 und VP9 (auch 10 Bit).

- **NVIDIA auf Debian/Ubuntu:** Der NVIDIA-Treiber muss installiert sein (`nvidia-smi` funktioniert). Das *NVIDIA Container Toolkit* installiert das Script dann selbst und richtet die Docker-Runtime ein.
- **NVIDIA auf Unraid:** Dafür braucht es das Plugin *Nvidia Driver* aus den Community Apps.
- Ist in Jellyfin schon eine Beschleunigung eingestellt, bleibt sie unverändert. Überschreiben geht mit `JELLYFIN_HWACCEL_FORCE=true`.
- Erzwingen oder abschalten geht mit `JELLYFIN_HWACCEL=qsv|vaapi|nvenc|none`.

## rclone: Plugin oder Container

Unter Unraid ist das **rclone-Plugin** aus den Community Apps ([Waseh/rclone-unraid](https://github.com/Waseh/rclone-unraid)) der zuverlässige Weg. rclone läuft dabei direkt auf dem Host, der Mount entsteht also genau dort, wo Radarr, Sonarr und Jellyfin ihn brauchen. Ein Mount, der in einem Container entsteht, kommt unter Unraid oft nicht auf dem Host an.

**Standard: `RCLONE_MODE="plugin"`.** Das Script

1. installiert das Plugin, falls es fehlt (`plugin install …/rclone.plg`, also genau wie über die Community Apps). Es erscheint danach normal unter *Plugins*.
2. trägt das Remote `nzbdav` in die Plugin-Konfiguration `/boot/config/plugins/rclone/.rclone.conf` ein. Andere Remotes in der Datei bleiben unangetastet.
3. hängt das WebDAV als Daemon unter `/mnt/addons/nzbdav` ein. Log: `appdata/mediastack/rclone.log`.
4. hängt den Mount nach jedem Neustart automatisch wieder ein. Ein Unraid-Hook (`started`) wartet nach dem Array-Start auf InfiniDysk und mountet dann. Fällt der Mount später aus, holt ihn der Watchdog innerhalb von 5 Minuten zurück.

Ein vorhandener Container `rclone-nzbdav` wird im Plugin-Modus entfernt.

> Hast du das Plugin schon und hängst eigene Remotes per User Scripts ein, ist das kein Problem: Das Script nutzt nur das Remote `nzbdav` (änderbar über `RCLONE_REMOTE`). Hängt dein eigenes Skript **dasselbe** WebDAV ein, deaktiviere es, damit es nicht doppelt gemountet wird.

**Debian/Ubuntu: `RCLONE_MODE="systemd"` (Standard dort).** rclone läuft vom Host als Dienst `mediastack-mount.service`. Er startet nach Docker, wartet bis zu 15 Minuten auf InfiniDysk und startet rclone bei Fehlern neu. Wichtige Befehle: `systemctl status mediastack-mount`, `journalctl -u mediastack-mount`. Konfiguration: `/opt/mediastack/rclone-nzbdav/rclone.conf`.

**Alternative: `RCLONE_MODE="container"`.** rclone läuft dann im Container `rclone-nzbdav` (`--privileged --pid=host`, Mount per `nsenter` im Host-Namespace). Das ist nur sinnvoll, wenn du kein Plugin installieren willst.

## rclone-Einstellungen (nach InfiniDysk-Doku)

Die Mount-Optionen folgen dem InfiniDysk-Guide *Mount WebDAV with rclone*:

| Option | Wert | Warum |
|---|---|---|
| `--links` | – | `.rclonelink` → echte Symlinks |
| `--use-cookies` | – | keine erneute Anmeldung bei jeder Anfrage |
| `--vfs-cache-mode` | `full` | Lese-Cache auf der Platte, flüssiges Spulen |
| `--vfs-cache-max-size` | `50G` (`RCLONE_CACHE_SIZE`) | Obergrenze des Caches |
| `--vfs-cache-max-age` | `1w` (`RCLONE_CACHE_MAX_AGE`) | wie lange Cache-Daten bleiben |
| `--buffer-size` | `0` | kein doppeltes Puffern neben dem VFS-Cache |
| `--vfs-read-ahead` | `512M` (`RCLONE_READ_AHEAD`) | Vorlauf für Bitraten-Spitzen |
| `--dir-cache-time` | `20s`, mit RC `1w` + `--poll-interval=0` | aktuelle Verzeichnislisten |

Der Cache liegt in `appdata/rclone-nzbdav/cache`. Ändert sich eine Einstellung, hängt `update` den Mount automatisch neu ein.

**Backend-Port statt Port 3000:** Laut Doku soll rclone das WebDAV direkt über den Backend-Port **8080** von InfiniDysk ansprechen. Port 3000 ist der Proxy der Weboberfläche: langsamer beim Streaming, und InfiniDysk zeigt dann eine Warnung an. Das Script veröffentlicht Port 8080 als `127.0.0.1:18080` (`P_WEBDAV`), also nur für den Host und nicht im LAN, und nutzt ihn automatisch. Hast du InfiniDysk selbst angelegt (eigene Unraid-Vorlage), füge dort einen Port hinzu: Container-Port `8080` → Host-Port `18080`. `doctor` zeigt, welcher Weg aktiv ist, und stellt rclone bei Bedarf um.

**Segment Cache:** Bei Symlink-Bibliotheken übernimmt rclone das Caching, deshalb sollte der Segment Cache in InfiniDysk aus sein (*Settings → Streaming*). Bei vom Script angelegtem InfiniDysk setzt es das per `NZBDAV_CONFIG__USENET__SEGMENT_CACHE__ENABLED=false`.

**RC-Benachrichtigungen (optional, `RCLONE_RC=true`):** InfiniDysk meldet neue und entfernte Dateien direkt an rclone (`vfs/forget`). Dann darf der Verzeichnis-Cache eine Woche gelten, das bedeutet weniger WebDAV-Anfragen. rclone lauscht dafür auf Port 5572, und zwar nur auf der Server-IP. Benutzer und Passwort legst du mit `RC_USER` und `RC_PASS` in der `mediastack.conf` fest. Lässt du sie leer, ist der Benutzer `rclone` und das Passwort zufällig (`RC_PASS` in `secrets.env`). Das Dashboard zeigt dann eine Karte „rclone RC“ mit Adresse, Benutzer und Passwort, das Passwort verdeckt. Hat das Script InfiniDysk angelegt, trägt es die RC-Daten per Umgebungsvariablen ein. Sonst trägst du sie selbst ein, unter *Settings → Rclone Server*: Notifications an, Host `http://<server-ip>:5572`, Benutzer und Passwort, dann **Test**. Erst danach `RCLONE_RC=true` setzen, sonst sieht rclone neue Dateien bis zu einer Woche lang nicht.

> **Jellyfin und STRM:** InfiniDysk empfiehlt für Emby und Jellyfin eigentlich STRM-Dateien statt Symlinks. Der Nachteil laut Doku: Jellyfin zeigt dann Laufzeit und Tonspuren erst nach dem ersten Abspielen. Dieser Stack nutzt Symlinks mit rclone-Mount, die Doku nennt das als gleichwertige Alternative.

## rclone-Mount: Diagnose, Reparatur und Watchdog

`bash mediastack.sh doctor` prüft die ganze Kette der Reihe nach und hält beim ersten Fehler an:

| # | Prüfung | Reparatur (nach Rückfrage) |
|---|---|---|
| 1 | InfiniDysk läuft und antwortet | starten bzw. neu starten |
| 2 | WebDAV-Login (PROPFIND → 207) | Zugangsdaten neu eingeben, `rclone.conf` neu schreiben |
| 3 | **Plugin:** Plugin installiert, kein alter Container parallel · **Container:** `rclone-nzbdav` läuft im Host-Modus | Plugin installieren bzw. alten Container entfernen · Container neu anlegen |
| 4 | rclone erreicht das WebDAV | Remote bzw. `rclone.conf` aus `secrets.env` neu schreiben |
| 5 | rclone-Mount läuft | Mount (neu) starten |
| 6 | Mount auf dem Host mit Inhalt, Mountpunkt *shared* | toten Mount aufräumen, Mountpunkt *shared* machen, neu mounten, Apps neu starten |
| 7 | Mount in Radarr, Sonarr und Jellyfin sichtbar | betroffene Container neu starten |

Nach jeder Reparatur beginnt die Prüfung von vorn. Nach höchstens 5 Durchläufen ist Schluss.

**Watchdog:** Mit `WATCHDOG_ENABLED=true` (Standard) läuft dieselbe Prüfung alle 5 Minuten im Hintergrund und repariert ohne Rückfrage. Ist alles in Ordnung, passiert nichts. Reparaturen und Probleme landen im Unraid-Syslog:

```bash
grep mediastack /var/log/syslog
```

- Der Watchdog fragt nie nach Zugangsdaten und führt keine Installation aus. Solche Fälle meldet er nur im Syslog.
- Läuft Docker nicht (Array gestoppt), tut er nichts. Zwei Läufe gleichzeitig verhindert ein Lock.
- Für Wartungsarbeiten: `bash mediastack.sh watchdog pause`, danach `bash mediastack.sh watchdog resume`.

**Cron unter Unraid:** `/etc/cron.d` liegt im RAM. `update_cron` baut die Datei bei jedem Boot neu, und zwar nur aus `*.cron`-Dateien von *installierten* Plugins. `mediastack` ist kein Plugin, deshalb liegt der Job in `/boot/config/plugins/dynamix/mediastack.cron`. Den Ordner von Unraid selbst liest `update_cron` immer ein. Prüfen: `grep mediastack /etc/cron.d/root`. Abschalten: `WATCHDOG_ENABLED=false` in `mediastack.conf`, dann `bash mediastack.sh update`.

**Nach einem Neustart** sorgen drei Stufen dafür, dass der Mount wieder da ist:
1. **Hook `disks_mounted`** (vor Docker): Er macht den Mountpunkt *shared*.
2. **Hook `started`** (Array und Docker laufen) und zusätzlich ein **Boot-Wächter aus der go-Datei**: Beide starten den Watchdog im Boot-Modus. Der wartet bis zu 15 Minuten auf InfiniDysk und hängt dann ein. Ein Lock verhindert, dass beide gleichzeitig laufen.
3. **Watchdog-Cron** alle 5 Minuten als Rückfallebene.

Was beim Booten passiert ist: `grep mediastack /var/log/syslog`. `doctor` prüft am Ende auch, ob Hooks, go-Eintrag und Cron vollständig sind, und richtet sie bei Bedarf neu ein.


### Watchdog: Container und Arr-Health

Neben dem Mount prüft der Watchdog alle 5 Minuten:

- **Container des Stacks** (alle vom Script angelegten, außer `rclone-nzbdav`, um den sich der Doctor kümmert): Ist einer gestoppt oder abgestürzt, wird er **gestartet**.
- **Erreichbarkeit** der Apps über dieselben Adressen wie die Statuspunkte im Dashboard: Antwortet eine App **3 Prüfungen in Folge** nicht (15 Minuten), wird sie **neu gestartet**. In den ersten 5 Minuten nach einem Start zählt das noch nicht als Fehler.
- **Bremse:** höchstens 3 Starts bzw. Neustarts pro Container und Stunde. Danach gibt der Watchdog auf und meldet das, bis der Container wieder läuft.
- **Health-Meldungen** von Radarr, Sonarr, Prowlarr (und Whisparr), z. B. ausgefallene Indexer oder ein nicht erreichbarer Download-Client. Die werden nur angezeigt, nicht repariert.
- **Während `install`/`update`** greift er nicht ein.

Ausnahmen, z. B. für Container, die du absichtlich gestoppt lässt:
```bash
WATCHDOG_IGNORE="seerr whisparr"     # mediastack.conf
```
Ganz anhalten: `bash mediastack.sh watchdog pause` (bzw. `resume`). Eingriffe stehen im Syslog (`logger -t mediastack`) und auf der Dashboard-Karte **Watchdog** (letzte Prüfung, Health-Meldungen, letzte Eingriffe).

## TRaSH-Guides (deutsche Profile)

[Recyclarr](https://recyclarr.dev) überträgt Qualitätsprofile und Custom Formats aus den [TRaSH-Guides](https://trash-guides.info) nach Radarr und Sonarr und gleicht sie täglich ab (`RECYCLARR_SCHEDULE`).

**Standard:** In Radarr und Sonarr gibt es drei Profile:

| Profil | Herkunft | Inhalt |
|---|---|---|
| **[German] HD Bluray + WEB** | TRaSH | 720p/1080p, Bluray + WEB, deutsche Releases bevorzugt. **Standard in Seerr** |
| **[German] UHD Bluray + WEB** | TRaSH | 2160p, Bluray + WEB |
| **[German] Any** | mediastack | jede Qualität (SD bis 1080p), **nur mit deutscher Tonspur**, Upgrades bis 1080p |

Profile wählen in `mediastack.conf`:
```bash
TRASH_PROFILES=(german-hd-bluray-web german-uhd-bluray-web)   # das erste ist das Haupt-Profil
TRASH_ANY_GERMAN=true                                          # [German] Any an/aus
SEERR_PROFILE="[German] HD Bluray + WEB"                       # Standard für Anfragen
```
Verfügbar sind `german-hd-bluray-web`, `german-hd-remux-web`, `german-uhd-bluray-web`, `german-uhd-bluray-web-alternative`, `german-uhd-remux-web` und `german-anime-hd-bluray-web`.

**[German] Any** nutzt dieselben Custom Formats und Bewertungen wie *[German] HD Bluray + WEB* (Score-Set `german`) plus die Standard-Formate aus *[Unwanted] Unwanted Formats German*. Damit fliegen etwa LQ, Microsized, Mic-Dubbed und Upscaled raus. Die Mindestbewertung von **5000** erzwingt die deutsche Tonspur: *German* bringt +10.000, *German DL* +11.000, ein rein englisches Release erreicht höchstens rund 2.500. Upgrades laufen bis zur Qualitätsgruppe 1080p bzw. bis 35.000 Punkte.

**So entsteht die Konfiguration:** Das Script erzeugt `appdata/recyclarr/configs/radarr.yml` und `sonarr.yml` selbst. Die Profil- und Gruppen-IDs holt es aus den offiziellen [recyclarr/config-templates](https://github.com/recyclarr/config-templates), dazu kommen die standardmäßig aktiven Custom-Format-Gruppen aller gewählten Profile. Die erste Zeile enthält einen Fingerabdruck (`# mediastack-generated: …`):
- Ändern sich `TRASH_PROFILES` oder `TRASH_ANY_GERMAN`, erzeugt `update` die Datei neu und sichert die alte als `.yml.bak`.
- Bleibt die Auswahl gleich, bleiben deine eigenen Anpassungen in der Datei erhalten, etwa zusätzlich aktivierte Gruppen.

Ein Abgleich von Hand geht mit `docker exec recyclarr recyclarr sync`, das Ergebnis steht in `appdata/recyclarr/last-sync.log`.

**Seerr** fordert standardmäßig mit `SEERR_PROFILE` an. Als Admin kannst du bei einer Anfrage unter *Erweitert* jedes andere Profil wählen, also UHD oder Any. Ein eigener „In 4K anfragen“-Knopf bräuchte eine zweite Radarr- bzw. Sonarr-Instanz.

**Hinweise:**
- Vorhandene Filme und Serien behalten ihr Profil. Umstellen kannst du sie in Radarr und Sonarr über *Bibliothek bearbeiten* mit Mehrfachauswahl.
- `reset_unmatched_scores` setzt Bewertungen von Custom Formats, die nicht zum Profil gehören, auf 0.
- **Profil-Sprache in Radarr:** Bei den [German]-Profilen regeln die Custom Formats die Sprache, die Profil-Sprache muss deshalb **„Any“** sein. Die TRaSH-Profile bringen das mit. Für „[German] Any“ kann Recyclarr v8 die Sprache noch nicht setzen, das kommt erst mit v9. Deshalb setzt das Script sie nach jedem Abgleich selbst, und der Watchdog prüft sie alle 5 Minuten. Mit „Original“ würde Radarr deutsche Releases englischer Originalfilme ablehnen.
- Die Any-Custom-Formats sind im Script hinterlegt (`ANY_CF_RADARR` und `ANY_CF_SONARR`). Benennt TRaSH ein Format um oder entfernt es, meldet Recyclarr das im Sync-Log.


### Nur deutsche Releases (`TRASH_GERMAN_ONLY`)

Die deutschen TRaSH-Profile haben die Mindestpunktzahl 0. Ein rein englisches Release (0 Punkte) ist damit erlaubt, als Lückenfüller, bis eine deutsche Fassung erscheint. Ein französisches **MULTi**-Release mit englischer Tonspur rutscht ebenfalls durch, denn *Not German or English* (−35000) greift nur, wenn weder Deutsch noch Englisch erkannt wird.

```bash
TRASH_GERMAN_ONLY=true        # in mediastack.conf
```
Damit setzt das Script bei allen deutschen Profilen in Radarr und Sonarr über Recyclarr `min_format_score: 5000`. German (+10000) und German DL (+11000) kommen durch, Englisch und MULTi ohne Deutsch nicht. Für Filme und Serien ohne deutsche Fassung wartet Radarr bzw. Sonarr dann, statt etwas anderes zu laden.

## Zusätzliche Volumes (z. B. ein weiterer Ordner für Jellyfin)

Liegt der Ordner unter `/mnt/user/data/media`, sieht Jellyfin ihn schon als `/data/media/...`. Dafür brauchst du kein extra Volume.

Für andere Pfade trägst du die Volumes in `mediastack.conf` ein:

```bash
JELLYFIN_EXTRA_VOLUMES=(
  "/mnt/user/Fotos:/data/fotos:ro"
  "/mnt/user/Musik:/data/musik:ro"
)
```

Dann ausführen:

```bash
bash mediastack.sh update
```

Das Script erkennt die geänderte Konfiguration und legt **nur Jellyfin** neu an. Bibliotheken, Benutzer und Einstellungen bleiben erhalten, denn sie liegen in appdata. Danach in Jellyfin eine Bibliothek mit dem Pfad `/data/fotos` hinzufügen.

Die gleiche Variable gibt es für jeden Container: `RADARR_`, `SONARR_`, `PROWLARR_`, `SEERR_`, `INFINIDYSK_` und `RCLONE_NZBDAV_EXTRA_VOLUMES`.

## Updates

```bash
bash mediastack.sh self-update
```

1. Das Script lädt die neueste `mediastack.sh` von GitHub, prüft die Syntax und ersetzt sich selbst. Die alte Version bleibt als `mediastack.sh.bak` liegen.
2. **Deine `mediastack.conf` wird nie angefasst.** Neue Variablen haben im Script Standardwerte. Willst du einen davon ändern, trägst du die Variable einfach in deine Konfig ein (siehe `mediastack.conf.example`).
3. Danach läuft automatisch `update`:
   - Die Images werden aktualisiert.
   - Nur Container, deren Image oder Konfiguration sich geändert hat, werden neu angelegt. Alle anderen bleiben unangetastet.
   - Zugangsdaten und API-Keys kommen aus `secrets.env`, es wird also nichts erneut abgefragt.
   - Bestehende Einstellungen in den Apps werden nicht überschrieben, fehlende werden ergänzt.

Willst du nur die Images aktualisieren, ohne das Script zu ändern: `bash mediastack.sh full-update`.

Zurück zur alten Script-Version: `mv mediastack.sh.bak mediastack.sh`

> **Erkennung:** Jeder Container bekommt ein Label `mediastack.hash`, einen Fingerabdruck seiner Konfiguration. Container ohne dieses Label wurden nicht vom Script angelegt (oder von Version 1.0). `update` lässt sie in Ruhe. Mit `bash mediastack.sh recreate <name>` übernimmt das Script sie ausdrücklich.

### Umstieg von Version 1.0

Container aus Version 1.0 haben das Label noch nicht. Deshalb übernimmt sie das Script einmalig mit `recreate`:

```bash
bash mediastack.sh self-update
bash mediastack.sh recreate rclone-nzbdav prowlarr radarr sonarr jellyfin seerr
```

`infinidysk` nur hinzufügen, wenn das Script ihn auch angelegt hat. Die Daten bleiben in jedem Fall erhalten.


### Privates Repo (`GITHUB_TOKEN`)

Ist das Repo privat, brauchen `self-update` und der Versionscheck im Dashboard einen Token:

1. In GitHub unter *Settings → Developer settings → Personal access tokens → Fine-grained tokens → Generate new token*:
   - **Repository access:** *Only select repositories* und dieses Repo auswählen
   - **Permissions:** *Contents: Read-only*
2. In die `mediastack.conf` eintragen (Rechte 600, nur root kann sie lesen):
   ```bash
   GITHUB_TOKEN="github_pat_…"
   ```
3. `bash mediastack.sh self-update`

Mit Token lädt das Script über die GitHub-API (`api.github.com/repos/…/contents/…`). Der Token geht über stdin an `curl` und taucht deshalb nicht in der Prozessliste auf.

**Mitbenutzer:** im Repo unter *Settings → Collaborators → Add people* einladen. Er klont einmal mit seinem Zugang (`git clone https://github.com/<owner>/<repo>.git`, als Passwort den Token) und trägt dann seinen eigenen Token in seine `mediastack.conf` ein.

## Wichtige Hinweise

- **Image von InfiniDysk:** Standard ist `ghcr.io/infinidysk/infinidysk:latest`. Bitte prüfen und bei Bedarf über `IMG_INFINIDYSK` anpassen.
- **rclone:** siehe *rclone: Plugin oder Container*. Standard ist das Unraid-Plugin.
- **Mount-Propagation (Unraid-spezifisch):** Damit der Mount in Radarr, Sonarr und Jellyfin ankommt, muss `/mnt/addons/nzbdav` ein *shared*-Mountpunkt sein, und zwar **bevor** Docker startet. Unraid hat kein systemd, das das von sich aus erledigt. Deshalb:
  - legt das Script einen Unraid-Event-Hook an (`disks_mounted`, läuft nach dem Einhängen der Platten und vor Docker), Quelle: `/boot/config/plugins/mediastack/mount-prep.sh`
  - legt einen zweiten Hook an (`started`, läuft nach dem Start von Array und Docker), der den rclone-Mount einhängt, sobald InfiniDysk antwortet
  - ergänzt einen markierten Block in `/boot/config/go` (`# >>> mediastack v5`), der die Hooks bei jedem Boot installiert, den Boot-Wächter startet und den Watchdog-Cron lädt
  - prüft das Script bei jedem Lauf, ob der Mountpunkt *shared* ist. Wenn nicht, repariert es ihn und startet rclone, Radarr, Sonarr und Jellyfin neu.

  Zum Deinstallieren den Block aus der go-Datei und den Ordner `/boot/config/plugins/mediastack` entfernen.
- **Netzwerk:** Die Container sprechen über `http://<server-ip>:<port>` miteinander statt über ein eigenes Docker-Netz, denn Unraid löscht eigene Netze standardmäßig beim Neustart von Docker. Der Server sollte deshalb eine **feste IP** haben.
- **Keine Unraid-Vorlagen:** Die Container werden per `docker run` angelegt. Starten, Stoppen, Logs und WebUI funktionieren im Docker-Tab, *Edit* aber nicht. Änderungen deshalb in `mediastack.conf` vornehmen und `bash mediastack.sh update` ausführen.
- **Bestehende Container:** Gibt es schon einen Container mit gleichem Namen (z. B. `jellyfin`), wird er nicht angefasst. Die Jellyfin-Automatik funktioniert dann nur, wenn Benutzer und Passwort übereinstimmen.
- **Login für Radarr, Sonarr und Prowlarr:** Im LAN gibt es keinen Login (*Disabled for Local Addresses*), von außen gilt Benutzer und Passwort. Neuere Versionen verlangen dafür *Allowed Hosts*, also die Adressen, unter denen du die Apps aufrufst. Es zählt der Hostname im Browser, nicht die IP des Clients, und CIDR geht nicht. Automatisch eingetragen werden Server-IP, Hostname, `Hostname.local`, `localhost`, `127.0.0.1` und bei aktivem Proxy dessen Hostnamen (z. B. `radarr.media.example.com`); bei einer Änderung startet das Script die App neu. Weitere Adressen, etwa die Domain eines Reverse Proxys, kommen kommagetrennt in `ARR_ALLOWED_HOSTS` (Platzhalter wie `*.example.com` gehen). Fehlt eine Adresse, antwortet die App dort mit „Invalid Hostname“.
- **Sicherheit:** Die Apps sind ohne Reverse Proxy nur für das LAN gedacht. Für den Zugriff von außen bitte einen Reverse Proxy (z. B. Nginx Proxy Manager, SWAG) oder ein VPN (z. B. Tailscale, WireGuard) verwenden.

## Fehlersuche

| Problem | Lösung |
|---|---|
| `Invalid Hostname` beim Aufruf von Radarr/Sonarr/Prowlarr | Adresse fehlt in *Allowed Hosts* → in `ARR_ALLOWED_HOSTS` ergänzen, dann `bash mediastack.sh` ausführen |
| `Port … ist belegt` | Port in `mediastack.conf` ändern oder den anderen Container stoppen |
| Mount leer / nicht sichtbar | `bash mediastack.sh doctor` |
| WebDAV liefert nicht 207 | `bash mediastack.sh doctor` → Zugangsdaten neu eingeben |
| Importe in Radarr/Sonarr schlagen fehl | Kategorien in InfiniDysk (`movies,tv`) und Rclone Mount Directory (`/mnt/nzbdav`) prüfen |
| `.rclonelink`-Dateien statt Symlinks | rclone muss mit `--links` laufen (Standard im Script) |
| Seerr nicht eingerichtet | Einrichtung unter `:5055` kurz manuell durchklicken, Jellyfin-Host `http://<server-ip>:8096` |
