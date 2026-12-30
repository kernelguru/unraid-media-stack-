#!/bin/bash
# =============================================================================
#  mediastack.sh – Usenet-Streaming-Media-Stack für Unraid und Debian/Ubuntu
#
#  Installiert und verbindet:
#    InfiniDysk (NzbDAV-Fork) + rclone-WebDAV-Mount
#    Prowlarr, Radarr, Sonarr, Jellyfin, Seerr
#
#  Aufruf (als root bzw. mit sudo, Unraid-Terminal oder SSH):
#    bash mediastack.sh                 -> installieren + konfigurieren (idempotent)
#    bash mediastack.sh update          -> geänderte Konfig/Script übernehmen (ohne Image-Download)
#    bash mediastack.sh full-update     -> zusätzlich alle genutzten Images neu laden
#    bash mediastack.sh self-update     -> Script von GitHub holen, danach "update"
#    bash mediastack.sh recreate NAME.. -> einzelne Container neu anlegen
#    bash mediastack.sh update-ct NAME.. -> Image einzelner Container neu laden, bei Änderung neu anlegen
#    bash mediastack.sh status          -> Container-Status anzeigen
#    bash mediastack.sh doctor [--yes]  -> rclone-Mount prüfen + reparieren
#    bash mediastack.sh notify-test     -> Gotify-Testnachricht
#    bash mediastack.sh conf-migrate    -> Werte aus mediastack.conf ins Dashboard übernehmen
#    bash mediastack.sh mediaserver jellyfin|emby -> Mediaserver wechseln
#    bash mediastack.sh infinidysk-upgrade [--yes]  -> InfiniDysk 1.x → 2.x (Config wird übernommen)
#    bash mediastack.sh infinidysk-rollback [--yes] -> zurück zu InfiniDysk 1.x
#    bash mediastack.sh infinidysk-version TAG [--yes] -> InfiniDysk 2.x: latest|nightly|vX.Y.Z testen, mit Rollback
#    bash mediastack.sh watchdog pause|resume -> Mount-Überwachung pausieren
#    bash mediastack.sh dashboard-status -> Status fürs Dashboard schreiben (läuft minütlich)
#    bash mediastack.sh remove          -> Container entfernen (Daten bleiben!)
#  Self-Update, Update, Doctor, Neustarts und update-ct gehen auch im Dashboard/in der App (Admin-Login, nur LAN).
#
#  Eigene Werte: entweder unten im Block "KONFIGURATION" ändern oder eine Datei
#  "mediastack.conf" neben das Script legen (wird automatisch geladen).
# =============================================================================
set -Eeuo pipefail
SCRIPT_VERSION="4.21.7"
REPO_RAW="https://raw.githubusercontent.com/kernelguru/unraid-media-stack-/main"

# ------------------------------- KONFIGURATION -------------------------------
# Privates GitHub-Repo: Fine-grained Token (nur dieses Repo, "Contents: Read-only")
# für self-update und den Versionscheck im Dashboard. Leer = öffentliches Repo.
GITHUB_TOKEN=""
FULL_UPDATE_MIN_GB=5                 # full-update: so viel freier Platz (GB) muss mind. da sein, sonst Abbruch

# Plattform: auto (erkennt Unraid bzw. Debian/Ubuntu) | unraid | debian
PLATFORM="auto"

SERVER_IP=""                         # leer = automatisch erkennen
TZ="Europe/Berlin"
UMASK=002

# Leer = Standard der Plattform:
#                 Unraid                  Debian/Ubuntu
#   PUID/PGID     99 / 100                Benutzer hinter sudo, sonst 1000 / 1000
#   APPDATA       /mnt/user/appdata       /opt/mediastack
#   DATA          /mnt/user/data          /srv          (Medien: $DATA/media/{movies,tv})
#   MOUNT_HOST    /mnt/addons/nzbdav      /mnt/nzbdav
#   RCLONE_MODE   plugin                  systemd
PUID=""
PGID=""
APPDATA=""                           # Container-Configs
DATA=""                              # Medienbibliothek
MOUNT_HOST=""                        # rclone-Mount auf dem Host
MOUNT_CT="/mnt/nzbdav"               # derselbe Mount in allen Containern

INSTALL_DOCKER=true                  # Debian/Ubuntu: Docker aus dem offiziellen Repo installieren

# Mediaserver: jellyfin | emby. Leer = bei der Erstinstallation fragen,
# danach gilt die gespeicherte Wahl. Wechsel: bash mediastack.sh mediaserver emby
# (Emby: Hardware-Transcoding nur mit Emby Premiere)
MEDIASERVER=""
# Host-Netzwerk für den Mediaserver: Apps finden ihn im LAN (7359/udp),
# DLNA (1900/udp) geht, er meldet seine echte LAN-Adresse. Nur mit Port 8096.
MEDIASERVER_HOST_NET=true
# Theme-Musik (theme.mp3 im Film-/Serienordner): Serien von Plex (TV-Themes),
# Filme und fehlende Serien über ThemerrDB (YouTube, yt-dlp). Prüft stündlich.
THEME_MUSIC=false
THEME_SERIES=true
THEME_MOVIES=true
# Lautheit der geladenen Themes angleichen (LUFS, z. B. -16 lauter, -24 leiser; off = aus)
THEME_LOUDNESS=-20
# Theme-Videos (backdrops/theme.mp4): 4 kurze Ausschnitte aus dem Film bzw. der ersten Folge
# einer Serie, nachts im Zeitfenster, leise (1 Kern, GPU wenn möglich), pausiert bei laufenden Streams
THEME_VIDEOS=false
THEME_VIDEOS_PER_NIGHT=20
THEME_VIDEOS_WINDOW="02:00-05:30"

# Hardware-Beschleunigung für den Mediaserver (Jellyfin):
#   auto  = erkennen (NVIDIA mit Docker-Runtime → nvenc, Intel → qsv, AMD → vaapi)
#   none | qsv | vaapi | nvenc
JELLYFIN_HWACCEL="auto"
JELLYFIN_HWACCEL_FORCE=false         # true = auch eine vorhandene Jellyfin-Einstellung überschreiben

ADMIN_USER="admin"                   # Login für Radarr/Sonarr/Prowlarr/Jellyfin/Seerr
ADMIN_PASS=""                        # leer = wird abgefragt
ADMIN_EMAIL="admin@mediastack.local" # nur für Seerr

# Radarr/Sonarr/Prowlarr: im LAN ohne Login. Neuere Versionen verlangen dafür
# "Allowed Hosts" = die Adressen, unter denen du die Apps aufrufst (Host-Header,
# keine Client-IPs, kein CIDR). Automatisch: Server-IP, Hostname, Hostname.local,
# localhost, 127.0.0.1. Eigene zusätzlich, kommagetrennt, z. B. Proxy-Domains:
#   ARR_ALLOWED_HOSTS="radarr.example.com,*.example.com"
ARR_ALLOWED_HOSTS=""

# Dashboard: kleine Webseite mit Links, API-Keys (verdeckt) und Status
DASHBOARD_ENABLED=true
# Reverse Proxy im LAN, über den die Dashboard-Knöpfe gehen dürfen (IPs/Netze, Leerzeichen)
DASHBOARD_TRUSTED_PROXY=""
# Zusätzliche Client-Netze für die Knöpfe/iOS-App, z. B. Tailscale "100.64.0.0/10" (CIDR, Leerzeichen)
DASHBOARD_ALLOW_NETS=""

LANG_CODE="de"                       # Jellyfin-UI/Metadaten
COUNTRY_CODE="DE"

CAT_MOVIES="movies"                  # Kategorien in InfiniDysk (SABnzbd-Tab)
CAT_TV="tv"
CAT_ADULT="adult"
CAT_MUSIC="music"                    # Lidarr
ADULT_LIB="Adult"
# rclone-Mount nach InfiniDysk-Doku (Guide "Mount WebDAV with rclone")
RCLONE_CACHE_SIZE="50G"              # --vfs-cache-max-size
RCLONE_CACHE_MAX_AGE="1w"            # --vfs-cache-max-age
RCLONE_READ_AHEAD="512M"             # --vfs-read-ahead (Puffer für hohe Bitraten)
# RC-Benachrichtigungen: InfiniDysk meldet neue/entfernte Dateien per
# vfs/forget an rclone. Dann darf der Verzeichnis-Cache lang sein (1w statt 20s).
# Nur einschalten, wenn InfiniDysk die RC-Daten auch kennt (s. README).
RCLONE_RC=false
# InfiniDysk: Radarr/Sonarr, Health-Checks, Reparatur und Queue-Regeln automatisch
# setzen (in der InfiniDysk-Oberfläche dann schreibgeschützt). false = selbst pflegen
INFINIDYSK_ARR=true
P_RCLONE_RC=5572
RC_USER=""                           # rclone RC: leer = "rclone"
RC_PASS=""                           # rclone RC: leer = zufällig (secrets.env)
# WebDAV über den Backend-Port 8080 von InfiniDysk (schneller als Port 3000).
# Host-Port, nur an 127.0.0.1 gebunden (rclone läuft auf dem Host).
P_WEBDAV=18080

# Wie rclone läuft (leer = Standard der Plattform):
#   plugin    = Unraid: rclone-Plugin aus den Community Apps (Waseh), Mount
#               direkt auf dem Host – unter Unraid der zuverlässige Weg
#   systemd   = Debian/Ubuntu: rclone vom Host als systemd-Dienst
#               (mediastack-mount.service)
#   container = Docker-Container rclone-nzbdav (nsenter in den Host-Namespace)
RCLONE_MODE=""
RCLONE_REMOTE="nzbdav"               # Remote-Name in der Plugin-Konfiguration
RCLONE_PLG_URL="https://raw.githubusercontent.com/Waseh/rclone-unraid/master/plugin/rclone.plg"
RCLONE_PLG_CONF="/boot/config/plugins/rclone/.rclone.conf"

# Images
IMG_INFINIDYSK="ghcr.io/infinidysk/infinidysk:latest"   # ggf. anpassen!
INFINIDYSK_CHANNEL="latest"             # InfiniDysk 2.x: Startwert latest|nightly|vX.Y.Z – die Auswahl im Dashboard/in der App hat Vorrang
INFINIDYSK_AUTO_UPDATE=true             # Full-Update lädt auch InfiniDysk 2.x neu (false = nur über die Versionsauswahl)
IMG_INFINIDYSK2=""                      # leer = ghcr.io/infinidysk/infinidysk-next:<gewählte Version>; startet ein neues Image nicht, Rollback auf das letzte stabile
IMG_RCLONE="rclone/rclone:latest"
IMG_PROWLARR="lscr.io/linuxserver/prowlarr:latest"
IMG_RADARR="lscr.io/linuxserver/radarr:latest"
IMG_SONARR="lscr.io/linuxserver/sonarr:latest"
IMG_JELLYFIN="lscr.io/linuxserver/jellyfin:latest"
IMG_EMBY="lscr.io/linuxserver/emby:latest"
IMG_SEERR="ghcr.io/seerr-team/seerr:latest"
IMG_RECYCLARR="ghcr.io/recyclarr/recyclarr:8"    # "latest" wird nicht mehr gepflegt
IMG_DASHBOARD="nginx:alpine"
IMG_AGENT="python:3-alpine"           # Dashboard-Aktionen
IMG_NZBHYDRA=""                         # leer = lscr.io/linuxserver/nzbhydra2:<NZBHYDRA_VERSION>
IMG_AIOSTREAMS="ghcr.io/viren070/aiostreams:latest"
IMG_TRAEFIK="traefik:v3"
IMG_JOB="debian:stable-slim"            # führt Script-Läufe aus (nsenter)
IMG_WHISPARR="ghcr.io/hotio/whisparr:v3"
IMG_PLEX="lscr.io/linuxserver/plex:latest"
IMG_LIDARR="lscr.io/linuxserver/lidarr:latest"

# Ports
P_INFINIDYSK=3000; P_PROWLARR=9696; P_RADARR=7878; P_DASHBOARD=8090
P_SONARR=8989;     P_JELLYFIN=8096; P_SEERR=5055; P_WHISPARR=6969

# TRaSH-Guides per Recyclarr (Qualitätsprofile + Custom Formats)
RECYCLARR_ENABLED=true
# TRaSH-Profile (beliebig viele, das erste ist das Haupt-Profil):
#   german-hd-bluray-web, german-hd-remux-web, german-uhd-bluray-web,
#   german-uhd-bluray-web-alternative, german-uhd-remux-web,
#   german-anime-hd-bluray-web
TRASH_PROFILES=()                    # leer = (german-hd-bluray-web german-uhd-bluray-web)
TRASH_PROFILE=""                     # alt (v1.2–1.8), wird noch ausgewertet
# Eigenes Profil "[German] Any": jede Qualität, aber nur mit deutscher Tonspur,
# Upgrades bis 1080p (Custom Formats/Scores wie [German] HD Bluray + WEB)
TRASH_ANY_GERMAN=true
# Nur Releases mit deutscher Tonspur (German / German DL): Mindestpunktzahl
# der TRaSH-Profile auf GERMAN_ONLY_MIN_SCORE. Ohne deutsche Fassung wird
# gewartet statt Englisch/MULTi zu laden.
TRASH_GERMAN_ONLY=false
GERMAN_ONLY_MIN_SCORE=5000
RECYCLARR_SCHEDULE="@daily"          # automatischer Abgleich (Cron-Syntax)
SEERR_USE_TRASH_PROFILE=true         # Seerr fordert mit SEERR_PROFILE an
SEERR_PROFILE="[German] HD Bluray + WEB"

# Watchdog: prüft den rclone-Mount alle 5 Minuten und repariert ihn still
# (Meldungen im Unraid-Syslog unter "mediastack")
WATCHDOG_ENABLED=true
# Watchdog prüft auch die Container: gestoppt -> starten, 3x keine Antwort
# (15 Min.) -> neu starten, max. 3 Neustarts/Stunde. Ausnahmen (Leerzeichen):
WATCHDOG_IGNORE=""
# ---- Add-ons (auch im Dashboard unter "Einstellungen" schaltbar) ----------
NZBHYDRA_VERSION="latest"            # latest oder feste Version, z. B. 8.9.0 (Wechsel mit Sicherung und Rückweg)
NZBHYDRA_ENABLED=false               # NZBHydra2, Indexer automatisch aus Prowlarr
NEWZNAB_PROXY_ENABLED=false          # Newznab-Proxy vor den Indexern, eigener User-Agent für Suche/Download
AIOSTREAMS_ENABLED=false             # AIOStreams (Stremio/AIOStreams-App) über InfiniDysk + NZBHydra2
TORBOX_API_KEY=""                    # AIOStreams: TorBox als Dienst + TorrentsDB-Addon (leer = aus)
WHISPARR_DISCOVER=false              # Dashboard-Bereich „Whisparr entdecken“ (TPDB), nur mit Whisparr
TPDB_TOKEN=""                        # ThePornDB-API-Token für „Whisparr entdecken“
DISCOVER_USER=""                     # eigener Login für „Whisparr entdecken“
DISCOVER_PASS=""
WHISPARR_SEARCH=false                # alt (bis 4.20): Such-Wrapper nur für Whisparr – wird zu SEARCH_WRAPPER
SEARCH_WRAPPER=""                    # Such-Wrapper zwischen allen Arrs und Prowlarr (Stufen, deutsche Titel, Whisparr-Suche)
SEARCH_TIERS=""                      # Indexer-Stufen: Prowlarr-ID=Stufe;… (1 zuerst + RSS, 2/3 Ersatz) – im Dashboard pflegen
PLEX_ENABLED=false                   # Plex zusätzlich zu Emby/Jellyfin (Filme, Serien, Musik – ohne Adult)
PLEX_CLAIM=""                        # einmalig: Claim-Token von https://plex.tv/claim (4 Min. gültig)
PLEX_WATCHLIST=false                 # Plex-Watchlist alle 2 Min. in Seerr anfragen (automatisch freigegeben)
LIDARR_ENABLED=false                 # Lidarr für Musik (InfiniDysk-Kategorie CAT_MUSIC, Ablage /data/media/music)
SMB_SHARES=""                        # externe SMB-Freigaben – im Dashboard pflegen (JSON, Base64)
SMB_HOST_DIR=""                      # Mount-Ordner auf dem Host (leer: /mnt/mediastack-smb, Unraid /mnt/remotes/mediastack-smb)
PROXY_ENABLED=false                  # Traefik mit Wildcard-Zertifikat per DNS-01 (deSEC), nur LAN
PROXY_DOMAIN=""                      # z. B. media.example.de -> seerr.media.example.de
PROXY_IP=""                          # eigene LAN-IP für den Proxy (Unraid: Pflicht)
PROXY_NETWORK=""                     # Docker-Netz für PROXY_IP (leer: Unraid br0)
PROXY_CHALLENGE="dns"                # dns = DNS-01 (Wildcard, nur LAN) | tls = TLS-ALPN-01 (443 von außen nötig)
PROXY_SUBDOMAINS=""                  # "dienst=sub;…" ("@" = Stamm-Domain, "-" = aus); leer = Vorschlag
PROXY_DNS_PROVIDER="desec"           # Traefik/lego-Anbieter: desec, cloudflare, hetzner, ionos, netcup, pdns, …
PROXY_DNS_CREDS=""                   # Zugangsdaten des Anbieters: "VAR=Wert;VAR2=Wert2"
DESEC_TOKEN=""                       # (älter) deSEC-Token, gilt wenn PROXY_DNS_CREDS leer
PROXY_ACME_EMAIL=""                  # optional, für Let's Encrypt
PROXY_DNS_WAIT=300                   # DNS-01 ohne Resolver: Sekunden Wartezeit vor der Prüfung (deSEC verteilt teils erst nach Minuten)
PROXY_DNS_RESOLVERS=""               # DNS-01: Resolver für die Sichtbarkeitsprüfung, z. B. "1.1.1.1:53,9.9.9.9:53"; leer = DNS des Netzes, feste Wartezeit
PROXY_DNS_RECORDS=true               # A-Records der Hostnamen bei deSEC anlegen
P_NZBHYDRA=5076
P_NEWZNAB_PROXY=5077
P_AIOSTREAMS=3100
P_WHISPARR_SEARCH=5078
P_LIDARR=8686
P_PLEX=32400                         # Plex läuft im Host-Netz, Port fest

# Benachrichtigungen per Gotify (leer = aus). Token: Gotify -> Apps -> Create Application
GOTIFY_URL=""
GOTIFY_TOKEN=""
GOTIFY_PRIORITY=5                    # normale Meldungen; Ausfälle +3
GOTIFY_ARR=true                      # Radarr/Sonarr melden Downloads/Upgrades selbst an Gotify
TEMPLATES_RAW="https://raw.githubusercontent.com/recyclarr/config-templates/master"

# Zusätzliche Volumes pro Container ("host:container[:optionen]")
# Gibt es für jeden Container: JELLYFIN_, RADARR_, SONARR_, PROWLARR_, SEERR_,
# INFINIDYSK_, RCLONE_NZBDAV_, RECYCLARR_EXTRA_VOLUMES
JELLYFIN_EXTRA_VOLUMES=(
  # "/mnt/user/Fotos:/data/fotos:ro"
)
RADARR_EXTRA_VOLUMES=()
SONARR_EXTRA_VOLUMES=()

# Optional: Usenet-Indexer, die automatisch in Prowlarr angelegt werden
# Format: "Name|https://indexer.tld|APIKEY"
INDEXERS=(
  # "NZBgeek|https://api.nzbgeek.info|DEIN_API_KEY"
)
# -----------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -f "$SCRIPT_DIR/mediastack.conf" ]] && source "$SCRIPT_DIR/mediastack.conf"
# Abwärtskompatibel: einzelnes TRASH_PROFILE aus älteren Konfigurationen
if (( ${#TRASH_PROFILES[@]} == 0 )); then
  if [[ -n $TRASH_PROFILE ]]; then TRASH_PROFILES=("$TRASH_PROFILE")
  else TRASH_PROFILES=(german-hd-bluray-web german-uhd-bluray-web); fi
fi

# ---- Plattform erkennen und Standardwerte setzen -------------------------------
if [[ $PLATFORM == auto ]]; then
  if [[ -f /etc/unraid-version ]]; then PLATFORM=unraid
  elif [[ -r /etc/os-release ]] && grep -qiE '^(ID|ID_LIKE)=.*(debian|ubuntu)' /etc/os-release; then PLATFORM=debian
  else PLATFORM=unknown; fi
fi
case $PLATFORM in
  unraid)
    : "${PUID:=99}" "${PGID:=100}" "${APPDATA:=/mnt/user/appdata}" "${DATA:=/mnt/user/data}"
    : "${MOUNT_HOST:=/mnt/addons/nzbdav}" "${RCLONE_MODE:=plugin}"
    LOGHINT="grep mediastack /var/log/syslog" ;;
  *)
    if [[ -z $PUID ]]; then
      if [[ -n ${SUDO_USER:-} && $SUDO_USER != root ]] && id -u "$SUDO_USER" >/dev/null 2>&1; then
        PUID=$(id -u "$SUDO_USER"); PGID=$(id -g "$SUDO_USER")
      else PUID=1000; fi
    fi
    : "${PGID:=$PUID}" "${APPDATA:=/opt/mediastack}" "${DATA:=/srv}"
    : "${MOUNT_HOST:=/mnt/nzbdav}" "${RCLONE_MODE:=systemd}"
    LOGHINT="journalctl -t mediastack" ;;
esac
# rclone-Binary und -Konfiguration je nach Modus
case $RCLONE_MODE in
  plugin)  RCLONE_BIN=/usr/sbin/rcloneorig; RCLONE_CONF=$RCLONE_PLG_CONF ;;
  systemd) RCLONE_BIN=/usr/bin/rclone;      RCLONE_CONF=$APPDATA/rclone-nzbdav/rclone.conf ;;
  *)       RCLONE_BIN=/usr/sbin/rcloneorig; RCLONE_CONF=$APPDATA/rclone-nzbdav/rclone.conf ;;
esac
host_mode() { [[ $RCLONE_MODE == plugin || $RCLONE_MODE == systemd ]]; }
# InfiniDysk-Version (Zustand, kein Konfig-Wert): 2 nach "infinidysk-upgrade"
nd_ver() { cat "$STATE_DIR/infinidysk.ver" 2>/dev/null || echo 1; }
# 2.x mit eingebautem FUSE-Mount statt rclone. Unraid: Mount aus Containern kommt
# nicht zuverlässig auf dem Host an -> dort bleibt rclone, 2.x liefert nur WebDAV.
# Der Container bindet das Elternverzeichnis (wie von InfiniDysk empfohlen) -> der Ordnername
# muss auf Host und im Container gleich sein, und das Elternverzeichnis darf nicht / sein.
nd_fuse() { [[ $(nd_ver) == 2 && $PLATFORM != unraid && ${MOUNT_HOST##*/} == "${MOUNT_CT##*/}" \
               && ${MOUNT_HOST%/*} != "" && ${MOUNT_CT%/*} != "" ]]; }

STATE_DIR="$APPDATA/mediastack"
SECRETS="$STATE_DIR/secrets.env"

# ---- Einstellungen aus dem Dashboard -----------------------------------------
# Werte aus der Weboberfläche (settings.env, vom Agent geschrieben). Was in der
# mediastack.conf (nicht auskommentiert) steht, hat Vorrang und ist im Web gesperrt.
SETTINGS_FILE="$STATE_DIR/agent/settings.env"
SETTINGS_KEYS=(TZ LANG_CODE COUNTRY_CODE CAT_MOVIES CAT_TV MEDIASERVER_HOST_NET JELLYFIN_HWACCEL 
              RECYCLARR_ENABLED TRASH_PROFILES TRASH_ANY_GERMAN TRASH_GERMAN_ONLY 
              GERMAN_ONLY_MIN_SCORE SEERR_USE_TRASH_PROFILE SEERR_PROFILE RECYCLARR_SCHEDULE 
              RCLONE_CACHE_SIZE RCLONE_CACHE_MAX_AGE RCLONE_READ_AHEAD RCLONE_RC RC_USER RC_PASS 
              INFINIDYSK_ARR INFINIDYSK_AUTO_UPDATE NZBHYDRA_ENABLED NZBHYDRA_VERSION NEWZNAB_PROXY_ENABLED AIOSTREAMS_ENABLED TORBOX_API_KEY WHISPARR_DISCOVER TPDB_TOKEN DISCOVER_USER DISCOVER_PASS WHISPARR_SEARCH SEARCH_WRAPPER SEARCH_TIERS PLEX_ENABLED PLEX_CLAIM PLEX_WATCHLIST LIDARR_ENABLED SMB_SHARES THEME_MUSIC THEME_SERIES 
              THEME_MOVIES THEME_LOUDNESS THEME_VIDEOS THEME_VIDEOS_PER_NIGHT THEME_VIDEOS_WINDOW PROXY_ENABLED PROXY_DOMAIN PROXY_IP PROXY_NETWORK 
              PROXY_CHALLENGE PROXY_SUBDOMAINS PROXY_DNS_PROVIDER PROXY_DNS_CREDS PROXY_ACME_EMAIL PROXY_DNS_RESOLVERS PROXY_DNS_WAIT PROXY_DNS_RECORDS GOTIFY_URL 
              GOTIFY_TOKEN GOTIFY_PRIORITY GOTIFY_ARR WATCHDOG_ENABLED WATCHDOG_IGNORE P_DASHBOARD 
              P_SEERR P_JELLYFIN P_RADARR P_SONARR P_PROWLARR P_INFINIDYSK P_NZBHYDRA P_NEWZNAB_PROXY P_AIOSTREAMS 
              JELLYFIN_EXTRA_VOLUMES RADARR_EXTRA_VOLUMES SONARR_EXTRA_VOLUMES IMG_INFINIDYSK 
              IMG_JELLYFIN IMG_EMBY IMG_SEERR GITHUB_TOKEN DESEC_TOKEN FULL_UPDATE_MIN_GB)
SETTINGS_ARRAYS=(TRASH_PROFILES JELLYFIN_EXTRA_VOLUMES RADARR_EXTRA_VOLUMES SONARR_EXTRA_VOLUMES)   # in settings.env mit | getrennt
CONF_LOCKED=()
for _k in "${SETTINGS_KEYS[@]}"; do
  [[ -f $SCRIPT_DIR/mediastack.conf ]] && grep -qE "^[^#]*(^|[;[:space:]])$_k=" "$SCRIPT_DIR/mediastack.conf" && CONF_LOCKED+=("$_k")
done
if [[ -f $SETTINGS_FILE ]]; then
  while IFS= read -r _l; do
    # nur bekannte Schlüssel mit sicher gequotetem Wert
    [[ $_l =~ ^([A-Z_]+)=(\'[^\']*\'|[A-Za-z0-9._:/@+-]*)$ ]] || continue
    _k=${BASH_REMATCH[1]}
    [[ " ${SETTINGS_KEYS[*]} " == *" $_k "* && " ${CONF_LOCKED[*]} " != *" $_k "* ]] || continue
    if [[ " ${SETTINGS_ARRAYS[*]} " == *" $_k "* ]]; then
      _v=${BASH_REMATCH[2]}; _v=${_v#\'}; _v=${_v%\'}
      IFS='|' read -r -a "$_k" <<<"$_v"
    else
      eval "$_l"
    fi
  done < "$SETTINGS_FILE"
fi
(( ${#TRASH_PROFILES[@]} )) || TRASH_PROFILES=(german-hd-bluray-web german-uhd-bluray-web)
# InfiniDysk 2.x: IMG_INFINIDYSK2 aus der mediastack.conf > Auswahl im Dashboard/in der App > INFINIDYSK_CHANNEL
ND2_TAG_RE='^(latest|nightly|v[0-9]+(\.[0-9]+){0,2}(-[0-9A-Za-z.]+)?)$'
ND2_IMG_FIXED=${IMG_INFINIDYSK2:+1}
ND2_TARGET=$(cat "$STATE_DIR/infinidysk2.target" 2>/dev/null || true)
[[ $ND2_TARGET =~ $ND2_TAG_RE ]] || ND2_TARGET=${INFINIDYSK_CHANNEL:-latest}
[[ $ND2_TARGET =~ $ND2_TAG_RE ]] || ND2_TARGET=latest
[[ -n $IMG_INFINIDYSK2 ]] || IMG_INFINIDYSK2="ghcr.io/infinidysk/infinidysk-next:$ND2_TARGET"
[[ $NZBHYDRA_VERSION =~ ^(latest|[0-9]+\.[0-9]+\.[0-9]+)$ ]] || NZBHYDRA_VERSION=latest
[[ -n $IMG_NZBHYDRA ]] || IMG_NZBHYDRA="lscr.io/linuxserver/nzbhydra2:$NZBHYDRA_VERSION"
[[ -z $PROXY_NETWORK && $PLATFORM == unraid ]] && PROXY_NETWORK=br0
RC_USER=${RC_USER:-rclone}; RC_PASS_CONF=${RC_PASS:-}
# Mediaserver: mediastack.conf > gespeicherte Wahl > (Erstinstallation: Frage)
MS_STATE="$STATE_DIR/mediaserver"
MS_FROM_CONF=${MEDIASERVER:-}
[[ -z $MEDIASERVER && -f $MS_STATE ]] && MEDIASERVER=$(<"$MS_STATE")
set_mediaserver_vars() {
  case ${MEDIASERVER:-jellyfin} in
    emby) MS_CT=emby;     MS_LABEL=Emby;     MS_IMG=$IMG_EMBY;     MS_PING=/emby/System/Info/Public; MS_SEERR_TYPE=3 ;;
    *)    MS_CT=jellyfin; MS_LABEL=Jellyfin; MS_IMG=$IMG_JELLYFIN; MS_PING=/health;                  MS_SEERR_TYPE=2 ;;
  esac
}
set_mediaserver_vars

# Versteckter Schalter: bash mediastack.sh whisparr on|off
WHISPARR_ENABLED=false; [[ -f $STATE_DIR/.whisparr ]] && WHISPARR_ENABLED=true
CONTAINERS=(mediastack-proxy dashboard mediastack-agent mediastack-backdrops mediastack-themes aiostreams nzbhydra2 newznab-proxy mediastack-search seerr plex jellyfin emby recyclarr lidarr whisparr sonarr radarr prowlarr mediastack-smb rclone-nzbdav infinidysk)

# ---- Externe SMB-Freigaben ------------------------------------------------------
# SMB_SHARES: JSON-Liste [{name,type(movies|tv|music),host,share,path,user,pass}], im Dashboard als Base64
# gespeichert (passt so sicher in settings.env). Eingehängt werden sie vom Container mediastack-smb unter
# $SMB_HOST_DIR/<name>; die Apps sehen $SMB_CT/<name> (Elternordner mit rslave gebunden).
SMB_CT=/mnt/smb
# Such-Wrapper: aus der alten Whisparr-Suche übernehmen, solange nichts anderes eingestellt ist
[[ $SEARCH_WRAPPER == true || $SEARCH_WRAPPER == false ]] || { [[ $WHISPARR_SEARCH == true ]] && SEARCH_WRAPPER=true || SEARCH_WRAPPER=false; }
[[ $SEARCH_TIERS =~ ^([0-9]{1,5}=[1-3](\;[0-9]{1,5}=[1-3])*)?$ ]] || SEARCH_TIERS=""
[[ -n $SMB_HOST_DIR ]] || { [[ $PLATFORM == unraid ]] && SMB_HOST_DIR=/mnt/remotes/mediastack-smb || SMB_HOST_DIR=/mnt/mediastack-smb; }
smb_list() {  # gültige Freigaben als JSON (ungültige Einträge fallen still weg)
  local v=${SMB_SHARES:-}
  [[ -n $v ]] || { echo '[]'; return 0; }
  [[ $v == \[* ]] || v=$(base64 -d <<<"$v" 2>/dev/null) || { echo '[]'; return 0; }
  jq -c '[.[]? | select(type == "object")
          | select((.name // "") | test("^[a-z0-9][a-z0-9-]{0,30}$"))
          | select(.type == "movies" or .type == "tv" or .type == "music")
          | select((.host // "") | test("^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$"))
          | select((.share // "") | test("^[A-Za-z0-9$][A-Za-z0-9 ._$-]{0,79}$"))
          | select((.path // "") | test("^$|^[A-Za-z0-9 ._()&,+-]+(/[A-Za-z0-9 ._()&,+-]+)*$"))
          | select((.path // "") | test("(^|/)\\.\\.(/|$)") | not)
          | select((.user // "") | test("^[A-Za-z0-9._@-]{1,100}$"))
          | select((.pass // "") | test("^[^[:cntrl:]]{1,200}$"))] | unique_by(.name)' <<<"$v" 2>/dev/null || echo '[]'
}
smb_active() { [[ $(smb_list | jq length) -gt 0 ]]; }
smb_paths() { smb_list | jq -r --arg t "$1" --arg c "$SMB_CT" '.[] | select(.type == $t) | "\($c)/\(.name)"'; }
smb_bind() { smb_active && printf '%s\n' -v "$SMB_HOST_DIR:$SMB_CT:rslave"; return 0; }   # für Mediaserver
music_local() { [[ $LIDARR_ENABLED == true || -d $DATA/media/music ]]; }
managed_ct() { [[ $(docker inspect -f '{{index .Config.Labels "mediastack.hash"}}' "$1" 2>/dev/null) =~ ^[0-9a-f]{12}$ ]]; }
uenc() { jq -rn --arg s "$1" '$s | @uri'; }
plex_token() {  # leer, solange Plex nicht angemeldet ist – nie ein Fehlercode (pipefail)
  local t; t=$(grep -o 'PlexOnlineToken="[^"]*"' "$APPDATA/plex/Library/Application Support/Plex Media Server/Preferences.xml" 2>/dev/null \
               | head -1 | cut -d'"' -f2) || t=""
  printf '%s' "$t"
}

# ------------------------------- Hilfsfunktionen -----------------------------
c_g=$'\e[32m'; c_y=$'\e[33m'; c_r=$'\e[31m'; c_b=$'\e[1m'; c_0=$'\e[0m'
log()  { echo "${c_g}==>${c_0} $*"; }
warn() { echo "${c_y}[!]${c_0} $*" >&2; }
die()  { echo "${c_r}[x]${c_0} $*" >&2; exit 1; }
trap 'die "Abbruch in Zeile $LINENO: $BASH_COMMAND"' ERR

jq() {  # Unraid/Debian: meist installiert – sonst per Container
  if command -v jq >/dev/null 2>&1; then command jq "$@"
  else docker run --rm -i ghcr.io/jqlang/jq:latest "$@"; fi
}

genkey() { head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n'; }

exists() { docker container inspect "$1" >/dev/null 2>&1; }

# Datei aus dem Repo laden; mit GITHUB_TOKEN über die GitHub-API (private Repos).
# Der Token geht per stdin an curl, damit er nicht in der Prozessliste steht.
gh_fetch() {  # datei ziel
  if [[ -n ${GITHUB_TOKEN:-} ]]; then
    [[ $REPO_RAW =~ ^https://raw\.githubusercontent\.com/([^/]+)/([^/]+)/(.+)$ ]] \
      || die "REPO_RAW hat nicht die Form https://raw.githubusercontent.com/<owner>/<repo>/<branch>"
    printf 'Authorization: Bearer %s\nAccept: application/vnd.github.raw\nX-GitHub-Api-Version: 2022-11-28\n' \
        "$GITHUB_TOKEN" | curl -fsSL -H @- -o "$2" \
      "https://api.github.com/repos/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}/contents/$1?ref=${BASH_REMATCH[3]}"
  else
    curl -fsSL "$REPO_RAW/$1" -o "$2"
  fi
}

port_busy() { (echo >/dev/tcp/127.0.0.1/"$1") >/dev/null 2>&1; }

wait_http() {  # url [sekunden] – wartet auf 2xx/3xx/401 (z. B. nicht auf 503 "startet noch")
  local url=$1 t=${2:-300} i=0 code
  printf '    warte auf %s ' "$url"
  while :; do
    code=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$url" || true)
    [[ $code =~ ^[23] || $code == 401 ]] && break
    (( i++ >= t/3 )) && { echo " (HTTP ${code:-keine Antwort})"; return 1; }
    printf '.'; sleep 3
  done; echo " ok"
}

# Container sauber stoppen (rclone kann so den Mount aushängen), dann löschen
remove_ct() { docker stop -t 30 "$1" >/dev/null 2>&1 || true; docker rm -f "$1" >/dev/null; }

# Mountpunkt vorbereiten: toten FUSE-Mount aufräumen, Bind-Mount "shared" machen
prep_mount() {
  if awk -v m="$MOUNT_HOST" '$2==m && /fuse/' /proc/mounts | grep -q . \
     && ! ls "$MOUNT_HOST" >/dev/null 2>&1; then
    warn "Toter Mount unter $MOUNT_HOST – wird aufgeräumt"
    umount -l "$MOUNT_HOST" 2>/dev/null || fusermount -uz "$MOUNT_HOST" 2>/dev/null || true
  fi
  mkdir -p "$MOUNT_HOST"
  # Debian/Ubuntu: systemd macht / bereits "shared" – kein Bind-Mount nötig
  [[ $PLATFORM == unraid ]] || return 0
  # Ohne "shared" kommt der Mount aus dem rclone-Container nicht auf dem Host an
  if ! mountpoint -q "$MOUNT_HOST" \
     || ! findmnt -no PROPAGATION --target "$MOUNT_HOST" 2>/dev/null | head -1 | grep -q shared; then
    mountpoint -q "$MOUNT_HOST" || mount --bind "$MOUNT_HOST" "$MOUNT_HOST"
    mount --make-shared "$MOUNT_HOST"
    MOUNT_FIXED=1
  fi
}
MOUNT_FIXED=0

# HTTP-Aufruf mit Fehlertext statt stillem Scheitern
# http METHOD URL [DATA] [extra curl args...]
http() {
  local m=$1 u=$2 d=${3:-}; shift 3 || shift $#
  local args=(-sS -X "$m" -H "Content-Type: application/json" -w $'\n%{http_code}')
  [[ -n $d ]] && args+=(--data "$d")
  local out code
  out=$(curl "${args[@]}" "$@" "$u") || return 1
  code=${out##*$'\n'}; out=${out%$'\n'*}
  if (( code >= 400 )); then warn "HTTP $code bei $m $u: ${out:0:300}"; return 1; fi
  printf '%s' "$out"
}
arr() { local k=$1; shift; local m=$1 u=$2 d=${3:-}; http "$m" "$u" "$d" -H "X-Api-Key: $k"; }

# Atomar schreiben: neue Datei bauen und per mv ersetzen. So kann eine volle Platte die
# bestehende secrets.env nicht mehr zu Binärmüll zerschreiben (nur der Temp geht verloren).
save_secret() {  # name wert
  local tmp
  tmp=$(mktemp "$STATE_DIR/.secrets.XXXXXX" 2>/dev/null) || { warn "secrets.env: kein Schreibzugriff/Platz – $1 nur für diesen Lauf gesetzt"; return 1; }
  chmod 600 "$tmp"
  [[ -f $SECRETS ]] && grep -aE '^[A-Za-z_][A-Za-z0-9_]*=' "$SECRETS" 2>/dev/null | grep -av -- "^$1=" >> "$tmp"
  if ! printf '%s=%q\n' "$1" "$2" >> "$tmp"; then
    warn "secrets.env: Schreiben fehlgeschlagen (Platte voll?) – $1 nur für diesen Lauf gesetzt"; rm -f "$tmp"; return 1
  fi
  mv -f "$tmp" "$SECRETS" && chmod 600 "$SECRETS" && cp -p "$SECRETS" "$SECRETS.bak" 2>/dev/null || true
}

# secrets.env sicher laden statt blind zu sourcen: Binärmüll (volle Platte) erkennen, beiseitelegen,
# wenn möglich aus secrets.env.bak wiederherstellen und nur saubere KEY=wert-Zeilen übernehmen.
load_secrets() {
  [[ -f $SECRETS ]] || return 0
  if LC_ALL=C tr -d '\0' < "$SECRETS" 2>/dev/null | cmp -s - "$SECRETS"; then :; else
    warn "secrets.env ist beschädigt – gesichert als secrets.env.corrupt"
    mv -f "$SECRETS" "$SECRETS.corrupt" 2>/dev/null || true
    if [[ -f $SECRETS.bak ]] && LC_ALL=C tr -d '\0' < "$SECRETS.bak" 2>/dev/null | cmp -s - "$SECRETS.bak"; then
      cp -p "$SECRETS.bak" "$SECRETS"; warn "  letztes Backup (secrets.env.bak) eingespielt"
    fi
  fi
  [[ -f $SECRETS ]] || return 0
  local line
  while IFS= read -r line; do
    [[ $line =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] && eval "$line" 2>/dev/null || true
  done < <(grep -aE '^[A-Za-z_][A-Za-z0-9_]*=' "$SECRETS" 2>/dev/null)
}

# docker run mit Unraid-Labels (WebUI-Link + Icon im Docker-Tab).
# Jeder Container bekommt ein Label "mediastack.hash" mit einem Fingerabdruck
# seiner Konfiguration. So erkennt "update", ob er neu angelegt werden muss.
run_ct() {  # name webui-port icon-url -- docker-args...
  local name=$1 port=$2 icon=$3; shift 4

  # Extra-Volumes aus <NAME>_EXTRA_VOLUMES
  local var="${name//-/_}"; var="${var^^}_EXTRA_VOLUMES"
  local extra=() v host
  if declare -p "$var" >/dev/null 2>&1; then
    local ref="$var[@]"
    for v in "${!ref}"; do
      host=${v%%:*}
      [[ -e $host ]] || die "$var: Host-Pfad '$host' existiert nicht – bitte zuerst anlegen."
      extra+=(-v "$v")
    done
  fi

  local hash; hash=$(printf '%s\0' "$TZ" "${extra[@]}" "$@" | md5sum | cut -c1-12)

  if exists "$name"; then
    local old; old=$(docker inspect -f '{{index .Config.Labels "mediastack.hash"}}' "$name")
    [[ $old == "<no value>" ]] && old=""
    if [[ -z $old ]]; then
      log "$name existiert (nicht vom Script verwaltet) – übersprungen"
      return 0
    fi
    local cur_img new_img
    cur_img=$(docker inspect -f '{{.Image}}' "$name")
    new_img=$(docker image inspect -f '{{.Id}}' "$(docker inspect -f '{{.Config.Image}}' "$name")" 2>/dev/null || echo "$cur_img")
    if [[ $old == "$hash" && $cur_img == "$new_img" ]]; then
      log "$name ist aktuell"; return 0
    fi
    if (( APPLY )); then
      log "$name: Konfiguration/Image geändert → wird neu angelegt (Daten bleiben)"
      remove_ct "$name"
      [[ $name == rclone-nzbdav ]] && prep_mount
    else
      warn "$name: Konfiguration oder Image geändert – übernehmen mit: bash $SELF_NAME update"
      return 0
    fi
  fi

  if [[ -n $port ]] && port_busy "$port"; then die "Port $port ist belegt (für $name)"; fi
  log "Starte $name"
  local labels=(--label net.unraid.docker.managed=dockerman --label "mediastack.hash=$hash")
  [[ -n $port ]] && labels+=(--label "net.unraid.docker.webui=http://[IP]:[PORT:$port]/")
  [[ -n $icon ]] && labels+=(--label "net.unraid.docker.icon=$icon")
  docker run -d --name "$name" --restart unless-stopped \
    --log-opt max-size=10m --log-opt max-file=3 \
    -e TZ="$TZ" "${labels[@]}" "${extra[@]}" "$@" >/dev/null
}

ICON="https://cdn.jsdelivr.net/gh/selfhst/icons/png"

# ---- mediastack.conf mit Standardwerten anlegen (nur wenn sie fehlt) ----------
# Alle Einstellungen stehen auskommentiert mit dem Wert, den das Script gerade
# verwendet (für diese Plattform). Zum Ändern: "#" entfernen, Wert anpassen,
# danach "bash mediastack.sh update".
CONF_FILE="$SCRIPT_DIR/mediastack.conf"
write_default_conf() {
  [[ -e $CONF_FILE ]] && return 0
  local q='"'
  conf_arr() { local a; a=$(printf ' %s' "$@"); echo "(${a# })"; }
  local tmp="$CONF_FILE.tmp.$$"
  cat > "$tmp" <<EOF
# =============================================================================
#  mediastack.conf – eigene Einstellungen für mediastack.sh
#
#  Automatisch angelegt am $(date '+%d.%m.%Y %H:%M') (Script $SCRIPT_VERSION, Plattform: $PLATFORM).
#  Jede Zeile zeigt den aktuell verwendeten Standardwert. Zum Ändern das "#"
#  am Zeilenanfang entfernen, Wert anpassen und danach ausführen:
#      bash mediastack.sh update
#  Diese Datei wird von self-update und update nie überschrieben.
# =============================================================================

# ---- Plattform & System -------------------------------------------------------
#PLATFORM="$PLATFORM"                 # auto | unraid | debian
#SERVER_IP="$SERVER_IP"               # leer = automatisch erkennen
#TZ="$TZ"
#PUID=$PUID
#PGID=$PGID
#UMASK=$UMASK
#INSTALL_DOCKER=$INSTALL_DOCKER       # Debian/Ubuntu: Docker aus dem offiziellen Repo

# ---- Pfade --------------------------------------------------------------------
#APPDATA="$APPDATA"                   # Container-Configs
#DATA="$DATA"                         # Medien liegen in \$DATA/media/{movies,tv}
#MOUNT_HOST="$MOUNT_HOST"             # rclone-Mount auf dem Host
#MOUNT_CT="$MOUNT_CT"                 # derselbe Mount in den Containern

# ---- Zugangsdaten -------------------------------------------------------------
#ADMIN_USER="$ADMIN_USER"
#ADMIN_PASS=""                        # leer = wird abgefragt bzw. aus secrets.env
#ADMIN_EMAIL="$ADMIN_EMAIL"           # nur für Seerr
# Zusätzliche Adressen für Radarr/Sonarr/Prowlarr (z. B. Reverse-Proxy-Domains),
# kommagetrennt; Server-IP und Hostname sind automatisch enthalten
#ARR_ALLOWED_HOSTS="$ARR_ALLOWED_HOSTS"

# ---- Mediaserver ---------------------------------------------------------------
# Wechsel am besten mit: bash mediastack.sh mediaserver jellyfin|emby
#MEDIASERVER="$MEDIASERVER"          # jellyfin | emby
#MEDIASERVER_HOST_NET=$MEDIASERVER_HOST_NET    # Host-Netzwerk (Auto-Erkennung im LAN, DLNA)
#THEME_MUSIC=$THEME_MUSIC                  # theme.mp3 für Filme/Serien laden
#THEME_SERIES=$THEME_SERIES  THEME_MOVIES=$THEME_MOVIES
#THEME_LOUDNESS=$THEME_LOUDNESS           # Lautheit in LUFS, off = unverändert
#THEME_VIDEOS=$THEME_VIDEOS                # backdrops/theme.mp4 aus eigenen Filmen/Serien erzeugen
#THEME_VIDEOS_PER_NIGHT=$THEME_VIDEOS_PER_NIGHT  THEME_VIDEOS_WINDOW="$THEME_VIDEOS_WINDOW"
#LANG_CODE="$LANG_CODE"
#COUNTRY_CODE="$COUNTRY_CODE"
#JELLYFIN_HWACCEL="$JELLYFIN_HWACCEL" # auto | none | qsv | vaapi | nvenc
#JELLYFIN_HWACCEL_FORCE=$JELLYFIN_HWACCEL_FORCE

# ---- InfiniDysk & rclone ------------------------------------------------------
#CAT_MOVIES="$CAT_MOVIES"
#CAT_TV="$CAT_TV"
#RCLONE_MODE="$RCLONE_MODE"           # plugin (Unraid) | systemd (Debian) | container
#RCLONE_REMOTE="$RCLONE_REMOTE"
#RCLONE_CACHE_SIZE="$RCLONE_CACHE_SIZE"
#RCLONE_CACHE_MAX_AGE="$RCLONE_CACHE_MAX_AGE"
#RCLONE_READ_AHEAD="$RCLONE_READ_AHEAD"
#RCLONE_RC=$RCLONE_RC                 # erst true, wenn InfiniDysk die RC-Daten kennt (README)
#P_RCLONE_RC=$P_RCLONE_RC
#INFINIDYSK_ARR=$INFINIDYSK_ARR          # Arr-Instanzen, Reparatur, Queue-Regeln in InfiniDysk setzen
#RC_USER="$RC_USER"                  # Benutzer der rclone Remote Control
#RC_PASS=""                         # leer = zufällig, steht in secrets.env
#P_WEBDAV=$P_WEBDAV                   # Host-Port für InfiniDysk-Backend (8080)

# ---- TRaSH-Guides / Recyclarr -------------------------------------------------
#RECYCLARR_ENABLED=$RECYCLARR_ENABLED
#TRASH_PROFILES=$(conf_arr "${TRASH_PROFILES[@]}")
#TRASH_ANY_GERMAN=$TRASH_ANY_GERMAN
#TRASH_GERMAN_ONLY=$TRASH_GERMAN_ONLY      # true = nur Releases mit deutscher Tonspur
#GERMAN_ONLY_MIN_SCORE=$GERMAN_ONLY_MIN_SCORE
#RECYCLARR_SCHEDULE="$RECYCLARR_SCHEDULE"
#SEERR_USE_TRASH_PROFILE=$SEERR_USE_TRASH_PROFILE
#SEERR_PROFILE="$SEERR_PROFILE"

# ---- Watchdog & Dashboard -----------------------------------------------------
#WATCHDOG_ENABLED=$WATCHDOG_ENABLED
#WATCHDOG_IGNORE="$WATCHDOG_IGNORE"       # Container, die der Watchdog nie startet/neu startet
#GOTIFY_URL=""                       # z. B. https://gotify.example.de – Benachrichtigungen
#GOTIFY_TOKEN=""                     # App-Token aus Gotify
#GOTIFY_PRIORITY=$GOTIFY_PRIORITY  GOTIFY_ARR=$GOTIFY_ARR
# ---- Add-ons (auch im Dashboard → Einstellungen; Werte hier haben Vorrang) ----
#NEWZNAB_PROXY_ENABLED=$NEWZNAB_PROXY_ENABLED  # Newznab-Proxy, Port P_NEWZNAB_PROXY=$P_NEWZNAB_PROXY
#NZBHYDRA_VERSION="$NZBHYDRA_VERSION"          # latest oder z. B. 8.9.0
#NZBHYDRA_ENABLED=$NZBHYDRA_ENABLED  AIOSTREAMS_ENABLED=$AIOSTREAMS_ENABLED
#PROXY_ENABLED=$PROXY_ENABLED  PROXY_DOMAIN="$PROXY_DOMAIN"  PROXY_IP="$PROXY_IP"
#DESEC_TOKEN=""                      # deSEC-API-Token für DNS-01 und A-Records
#DASHBOARD_ENABLED=$DASHBOARD_ENABLED  # Seite ohne Login – nur im LAN!
#DASHBOARD_TRUSTED_PROXY="$DASHBOARD_TRUSTED_PROXY"  # LAN-Proxy für die Knöpfe, z. B. "192.168.1.125"
#DASHBOARD_ALLOW_NETS="$DASHBOARD_ALLOW_NETS"  # VPN-Netz für Knöpfe/App, z. B. Tailscale "100.64.0.0/10"
#GITHUB_TOKEN=""                     # privates Repo: Fine-grained Token (Contents: Read-only)

# ---- Ports --------------------------------------------------------------------
#P_INFINIDYSK=$P_INFINIDYSK
#P_PROWLARR=$P_PROWLARR
#P_RADARR=$P_RADARR
#P_SONARR=$P_SONARR
#P_JELLYFIN=$P_JELLYFIN
#P_SEERR=$P_SEERR
#P_DASHBOARD=$P_DASHBOARD

# ---- Images -------------------------------------------------------------------
#IMG_INFINIDYSK="$IMG_INFINIDYSK"
#IMG_RCLONE="$IMG_RCLONE"
#IMG_PROWLARR="$IMG_PROWLARR"
#IMG_RADARR="$IMG_RADARR"
#IMG_SONARR="$IMG_SONARR"
#IMG_JELLYFIN="$IMG_JELLYFIN"
#IMG_SEERR="$IMG_SEERR"
#IMG_RECYCLARR="$IMG_RECYCLARR"
#IMG_DASHBOARD="$IMG_DASHBOARD"

# ---- Zusätzliche Volumes ("host:container[:optionen]") ------------------------
# Gibt es für jeden Container: JELLYFIN_, RADARR_, SONARR_, PROWLARR_, SEERR_,
# INFINIDYSK_, RCLONE_NZBDAV_, RECYCLARR_, DASHBOARD_EXTRA_VOLUMES
#JELLYFIN_EXTRA_VOLUMES=(
#  "/pfad/auf/dem/host:/data/fotos:ro"
#)
#RADARR_EXTRA_VOLUMES=()
#SONARR_EXTRA_VOLUMES=()

# ---- Usenet-Indexer automatisch in Prowlarr anlegen ---------------------------
# Format: "Name|https://indexer.tld|APIKEY"
#INDEXERS=(
#  ${q}NZBgeek|https://api.nzbgeek.info|DEIN_API_KEY${q}
#)
EOF
  # nur eine vollständig geschriebene Datei übernehmen
  if [[ -s $tmp ]] && bash -n "$tmp"; then
    chmod 600 "$tmp"; mv -f "$tmp" "$CONF_FILE"
  else
    rm -f "$tmp"; unset -f conf_arr; warn "mediastack.conf konnte nicht angelegt werden"; return 0
  fi
  unset -f conf_arr
  log "mediastack.conf mit Standardwerten angelegt: $CONF_FILE"
}

# ---- Allowed Hosts für Radarr/Sonarr/Prowlarr ------------------------------------
arr_allowed_hosts() {
  local h=("$SERVER_IP" localhost 127.0.0.1) hn extra
  hn=$(hostname -s 2>/dev/null || hostname 2>/dev/null || true)
  [[ -n $hn ]] && h+=("$hn" "$hn.local")
  IFS=',; ' read -r -a extra <<<"$ARR_ALLOWED_HOSTS"
  h+=("${extra[@]}")
  if proxy_active; then   # Hostnamen des eigenen Proxys (Traefik)
    for svc in radarr sonarr prowlarr whisparr; do h+=("$(proxy_fqdn "$svc")"); done
  fi
  printf '%s\n' "${h[@]}" | awk 'NF && !seen[tolower($0)]++' | paste -sd, -
}

# ---- Dashboard ------------------------------------------------------------------
DASH_DIR="$STATE_DIR/dashboard"

# Ergebnis der letzten doctor/watchdog-Prüfung merken (Detailtext bei Fehlern)
# und status.json sofort aktualisieren
write_mount_status() {  # rc [detail]
  [[ $DASHBOARD_ENABLED == true && -d $DASH_DIR ]] || return 0
  jq -n --arg ok "$([[ $1 == 0 ]] && echo true || echo false)" --arg d "${2:-}" --arg t "$(date -Iseconds)" \
     '{ok: ($ok == "true"), detail: $d, checked: $t}' > "$DASH_DIR/.doctor.json.tmp" \
  && mv -f "$DASH_DIR/.doctor.json.tmp" "$DASH_DIR/.doctor.json"
  write_status_json
}

# status.json für das Dashboard – wird serverseitig erzeugt (minütlich per
# Cron/Timer), damit die Seite auch über HTTPS/Reverse Proxy funktioniert.
# Die Apps werden über 127.0.0.1 geprüft (in den Allowed Hosts enthalten).
dash_checks() {
  printf '%s\n' "Seerr|$P_SEERR|/" "$MS_LABEL|$P_JELLYFIN|$MS_PING" "Radarr|$P_RADARR|/ping" \
    "Sonarr|$P_SONARR|/ping" "Prowlarr|$P_PROWLARR|/ping" "InfiniDysk|$P_INFINIDYSK|/"
  [[ $WHISPARR_ENABLED == true ]] && echo "Whisparr|$P_WHISPARR|/ping"
  [[ $LIDARR_ENABLED == true ]] && echo "Lidarr|$P_LIDARR|/ping"
  [[ $PLEX_ENABLED == true ]] && echo "Plex|$P_PLEX|/identity"
  [[ $NZBHYDRA_ENABLED == true ]] && echo "NZBHydra2|$P_NZBHYDRA|/"
  [[ $NEWZNAB_PROXY_ENABLED == true ]] && echo "Newznab-Proxy|$P_NEWZNAB_PROXY|/ping"
  [[ $SEARCH_WRAPPER == true ]] && echo "Such-Wrapper|$P_WHISPARR_SEARCH|/ping"
  [[ $AIOSTREAMS_ENABLED == true ]] && echo "AIOStreams|$P_AIOSTREAMS|/api/v1/status"
  [[ $RCLONE_RC == true ]] && ! nd_fuse && echo "rclone RC|$P_RCLONE_RC|/|$SERVER_IP"
  return 0
}
write_status_json() {
  [[ $DASHBOARD_ENABLED == true && -d $DASH_DIR ]] || return 0
  local e name port path host code apps='{}' mok=false detail="" doc='{}'
  while IFS= read -r e; do
    IFS='|' read -r name port path host <<<"$e"
    code=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "http://${host:-127.0.0.1}:$port$path" 2>/dev/null || true)
    apps=$(jq -c --arg n "$name" --argjson up "$([[ $code =~ ^[2-4][0-9][0-9]$ ]] && echo true || echo false)" \
           '. + {($n): $up}' <<<"$apps")
  done < <(dash_checks)
  if host_healthy 2>/dev/null; then mok=true
  else
    [[ -f $DASH_DIR/.doctor.json ]] && detail=$(jq -r 'select(.ok|not) | .detail // empty' "$DASH_DIR/.doctor.json" 2>/dev/null || true)
    [[ -n $detail ]] || detail="Mount leer oder nicht vorhanden"
  fi
  [[ -f $DASH_DIR/.doctor.json ]] && doc=$(cat "$DASH_DIR/.doctor.json")
  jq -n --argjson apps "$apps" --argjson ok "$mok" --arg d "$detail" --arg m "$MOUNT_HOST" \
        --arg t "$(date -Iseconds)" --argjson doc "$doc" \
     '{checked: $t, apps: $apps, mount_ok: $ok, detail: (if $ok then "" else $d end), path: $m,
       watchdog_checked: ($doc.checked // null)}' > "$DASH_DIR/status.json.tmp" \
  && chmod 644 "$DASH_DIR/status.json.tmp" && mv -f "$DASH_DIR/status.json.tmp" "$DASH_DIR/status.json"
}

# ---- Dashboard-Aktionen (Agent) -------------------------------------------------
# Der Agent ist nur über das Dashboard-nginx (/api/, nur private Adressen,
# kein Reverse Proxy) erreichbar und verlangt den Admin-Login der Apps.
# Script-Läufe starten in einem eigenen Job-Container, damit sie das
# Neuanlegen von Agent/Dashboard während eines Updates überleben.
AGENT_APP="$STATE_DIR/agent-app"; AGENT_STATE="$STATE_DIR/agent"
write_agent() {
  mkdir -p "$AGENT_APP" "$AGENT_STATE" "$STATE_DIR/themes" "$PROXY_DIR"; chmod 700 "$AGENT_APP" "$AGENT_STATE"
  cat > "$AGENT_APP/agent.py" <<'PYAGENT'
#!/usr/bin/env python3
# mediastack-agent: Aktionen fürs Dashboard (nur über das Dashboard-nginx, nur LAN).
# Startet Script-Läufe in einem eigenen Job-Container (überlebt das Neuanlegen
# von Agent/Dashboard) und startet Container über die Docker-API neu.
import base64, hashlib, hmac, http.client, json, os, re, ssl, tempfile, secrets, shlex, shutil, socket, threading, time, urllib.error, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CONF = json.load(open(os.environ.get("AGENT_CONF", "/app/agent.json")))
STATE = "/state"                      # = CONF["state"] auf dem Host
JOB = "mediastack-job"
ACTIONS = {"self-update": ["self-update"], "update": ["update"], "full-update": ["full-update"],
           "doctor": ["doctor", "--yes"], "conf-migrate": ["conf-migrate"],
           "mediaserver-jellyfin": ["mediaserver", "jellyfin", "--yes"],
           "mediaserver-emby": ["mediaserver", "emby", "--yes"],
           "infinidysk-upgrade": ["infinidysk-upgrade", "--yes"], "infinidysk-rollback": ["infinidysk-rollback", "--yes"]}
IMG_TTL = 6 * 3600
images = {"t": 0, "items": [], "busy": False}
TTL = 8 * 3600
API_VERSION = 4                      # 2: Sitzungen überstehen Neustarts, /api/info mit containers; 3: run update-ct
                                     # 4: GET /api/infinidysk (Versionsauswahl), run infinidysk-version
sessions, lock, fails = {}, threading.Lock(), {"n": 0}
SESS_FILE = f"{STATE}/sessions.json"
# Sitzungen gelten nur für diese Zugangsdaten (Passwortwechsel meldet alle ab)
SESS_KEY = hashlib.sha256((CONF["user"] + "\0" + CONF["pass"]).encode()).hexdigest()
sess_saved = {"t": 0.0}


def tok_hash(t):
    return hashlib.sha256(t.encode()).hexdigest()


def load_sessions():
    """Sitzungen (nur Token-Hashes) vom letzten Lauf übernehmen – Login überlebt Agent-Neustarts/Updates."""
    try:
        d = json.load(open(SESS_FILE))
        if d.get("key") == SESS_KEY:
            now = time.time()
            sessions.update({h: float(e) for h, e in (d.get("sessions") or {}).items() if float(e) > now})
    except (OSError, ValueError, TypeError, AttributeError):
        pass


def save_sessions(force=False):
    """Unter lock aufrufen. Verlängerungen nur höchstens einmal pro Minute schreiben."""
    now = time.time()
    if not force and now - sess_saved["t"] < 60:
        return
    sess_saved["t"] = now
    for h in [h for h, e in sessions.items() if e <= now]:
        sessions.pop(h, None)
    try:
        tmp = SESS_FILE + ".tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump({"key": SESS_KEY, "sessions": sessions}, f)
        os.replace(tmp, SESS_FILE)
    except OSError:
        pass


load_sessions()
remote = {"t": 0, "v": None}


class Docker(http.client.HTTPConnection):
    def __init__(self):
        super().__init__("localhost", timeout=30)

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(120)
        self.sock.connect("/var/run/docker.sock")


def docker(method, path, body=None):
    c = Docker()
    data = json.dumps(body).encode() if body is not None else None
    c.request(method, path, data, {"Content-Type": "application/json"} if data else {})
    r = c.getresponse(); raw = r.read(); c.close()
    try:
        return r.status, json.loads(raw) if raw else None
    except ValueError:
        return r.status, raw.decode(errors="replace")


# ---- Whisparr entdecken: TPDB-Proxy + zu Whisparr hinzufügen ----------------------
TPDB_BASE = "https://api.theporndb.net"
TPDB_PATHS = ("scenes", "movies", "sites", "performers", "categories", "tags")
DISC_FAVS = "/state/discover-favs.json"
DISC_FILTERS = "/state/discover-filters.json"   # erkannte Filter-Schreibweisen (übersteht Neustarts)
TPDB_TTL, TPDB_GAP = 900, 0.6                 # Zwischenspeicher 15 Min., mind. 0,6 s zwischen Anfragen
tpdb_cache, tpdb_last = {}, {"t": 0.0}
tpdb_lock, tpdb_gate = threading.Lock(), threading.Lock()
disc_lock = threading.Lock()
disc_filter = {}                 # (kind, art) -> (variante, wertindex) oder None (kein Filter möglich)
disc_lib = {"t": 0, "ids": set(), "titles": set()}
DISC_VARIANTS = {
    "tag": ["tags[]={v}", "tags[{v}]={v}", "tags={v}", "tag_id={v}"],
    "site": ["site_id={v}", "sites[]={v}", "site={v}"],
    "perf": ["performers[]={v}", "performer_id={v}", "performers[{v}]={v}", "performer={v}"],
}


def tpdb_get(sub, query):
    tok = CONF.get("tpdb_token") or ""
    if not tok:
        return 503, {"error": "TPDB-Token fehlt (Einstellungen -> ThePornDB API-Token)"}
    parts = [x for x in (sub or "").strip("/").split("/") if x]
    if not parts or parts[0] not in TPDB_PATHS or len(parts) > 2:
        return 400, {"error": "Pfad nicht erlaubt"}
    url = TPDB_BASE + "/" + "/".join(urllib.parse.quote(x, safe="") for x in parts)
    if query:
        url += "?" + query
    now = time.time()
    with tpdb_lock:
        hit = tpdb_cache.get(url)
        if hit and now - hit[0] < TPDB_TTL:
            return 200, hit[1]
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + tok,
          "Accept": "application/json", "User-Agent": "mediastack-discover"})
    for attempt in range(3):
        with tpdb_gate:                      # nacheinander und mit Mindestabstand – TPDB drosselt (429)
            wait = TPDB_GAP - (time.time() - tpdb_last["t"])
            if wait > 0:
                time.sleep(wait)
            tpdb_last["t"] = time.time()
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                data = json.loads(r.read().decode(errors="replace") or "null")
            with tpdb_lock:
                if len(tpdb_cache) > 400:
                    for k in sorted(tpdb_cache, key=lambda k: tpdb_cache[k][0])[:100]:
                        tpdb_cache.pop(k, None)
                tpdb_cache[url] = (time.time(), data)
            return r.status, data
        except urllib.error.HTTPError as e:
            if e.code == 429 and attempt < 2:
                try:
                    ra = float(e.headers.get("Retry-After") or 0)
                except ValueError:
                    ra = 0
                time.sleep(min(max(ra, 2 * (attempt + 1)), 8))
                continue
            if e.code == 429:
                return 429, {"error": "TPDB bremst gerade (zu viele Anfragen) – kurz warten"}
            return e.code, {"error": "TPDB %s" % e.code}
        except Exception as e:
            return 502, {"error": str(e)[:200]}


def _ids(o):
    return {str(o.get(k)) for k in ("id", "_id") if isinstance(o, dict) and o.get(k) is not None}


def _disc_match(art, it, v):
    if art == "tag":
        return any(v in _ids(t) for t in it.get("tags") or [])
    if art == "site":
        s = it.get("site") or {}
        return v in ({str(it.get("site_id"))} | _ids(s) | {str(s.get("parent_id")), str(s.get("network_id"))})
    if art == "perf":
        return any(v in _ids(p) or v in _ids(p.get("parent") or {}) for p in it.get("performers") or [])
    return False


def _disc_q(base, extra):
    return "&".join(x for x in (base, extra) if x)


def disc_filters_save():
    try:
        with disc_lock:
            d = {"%s|%s" % k: v for k, v in disc_filter.items()}
        with open(DISC_FILTERS + ".tmp", "w") as f:
            json.dump(d, f)
        os.replace(DISC_FILTERS + ".tmp", DISC_FILTERS)
    except OSError:
        pass


def disc_filters_load():
    try:
        with open(DISC_FILTERS) as f:
            for k, v in json.load(f).items():
                kind, _, art = k.partition("|")
                disc_filter[(kind, art)] = tuple(v) if v else None
    except (OSError, ValueError):
        pass


def disc_filter_param(kind, art, vals):
    # TPDB dokumentiert die Filter nicht sauber: Varianten durchprobieren, die passende merken.
    with disc_lock:
        known = disc_filter.get((kind, art), "?")
    if known != "?":
        if known is None:
            return None
        var, idx = known
        v = vals[idx] if idx < len(vals) else vals[0]
        return var.replace("{v}", urllib.parse.quote(v, safe=""))
    for idx, v in enumerate(vals):
        for var in DISC_VARIANTS[art]:
            param = var.replace("{v}", urllib.parse.quote(v, safe=""))
            st, r = tpdb_get(kind, _disc_q("per_page=10", param))
            items = (r or {}).get("data") if isinstance(r, dict) else None
            if st == 200 and items:
                hits = sum(1 for it in items if any(_disc_match(art, it, x) for x in vals))
                if hits >= max(1, int(len(items) * 0.8)):
                    with disc_lock:
                        disc_filter[(kind, art)] = (var, idx)
                    disc_filters_save()
                    return param
            elif st == 429:
                return None                  # gedrosselt: nichts merken, später neu erkennen
    with disc_lock:
        disc_filter[(kind, art)] = None
    disc_filters_save()
    return None


disc_filters_load()


def _disc_img(it):
    p = it.get("posters") if isinstance(it.get("posters"), dict) else {}
    return p.get("large") or p.get("medium") or it.get("poster") or it.get("image") or it.get("background") or ""


def _disc_slim(it, lib):
    s = it.get("site") or {}
    title = it.get("title") or ""
    year = str(it.get("date") or "")[:4]
    ids = _ids(it)
    return {
        "id": it.get("id"), "_id": it.get("_id"), "title": title, "date": it.get("date"),
        "duration": it.get("duration"), "image": _disc_img(it),
        "background": it.get("background") or it.get("image") or _disc_img(it),
        "description": (it.get("description") or "")[:1200],
        "site": {"id": s.get("id"), "name": s.get("name")} if s else None,
        "performers": [{"id": p.get("id"), "_id": p.get("_id"), "name": p.get("name")}
                       for p in (it.get("performers") or [])[:10] if isinstance(p, dict)],
        "tags": [{"id": t.get("id"), "name": t.get("name")} for t in (it.get("tags") or [])[:20] if isinstance(t, dict)],
        "in_whisparr": bool(ids & lib["ids"]) or (title.lower(), year) in lib["titles"],
    }


def _wreq(method, path, body=None):
    base, key = CONF.get("whisparr_url") or "", CONF.get("whisparr_key") or ""
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(base + path, data=data, method=method,
          headers={"X-Api-Key": key, "Content-Type": "application/json", "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        raw = r.read().decode(errors="replace")
        return r.status, (json.loads(raw) if raw else None)


def disc_library(force=False):
    # was schon in Whisparr ist (TPDB-IDs + Titel/Jahr), 2 Minuten zwischengespeichert
    with disc_lock:
        if not force and time.time() - disc_lib["t"] < 120:
            return disc_lib
    ids, titles = set(), set()
    try:
        st, ms = _wreq("GET", "/api/v3/movie")
        for m in ms or []:
            for k in ("tpdbId", "foreignId", "stashId"):
                if m.get(k) not in (None, "", 0):
                    ids.add(str(m[k]))
            titles.add(((m.get("title") or "").lower(), str(m.get("year") or "")))
    except Exception:
        pass
    with disc_lock:
        disc_lib.update(t=time.time(), ids=ids, titles=titles)
        return disc_lib


def disc_list(qs):
    g = lambda k: (qs.get(k) or [""])[0].strip()
    kind = "scenes" if g("kind") == "scenes" else "movies"
    page = g("page") if g("page").isdigit() else "1"
    base = "per_page=25&page=" + page
    if g("order") != "added":
        base += "&orderBy=recently_released"
    q, fallback = g("q"), False
    extra = []
    for art in ("tag", "site", "perf"):
        vals = [x for x in g(art).split(",") if x][:2]
        if not vals:
            continue
        param = disc_filter_param(kind, art, vals)
        if param:
            extra.append(param)
        elif g(art + "_name"):
            q, fallback = g(art + "_name"), True
    if q:
        extra.append("q=" + urllib.parse.quote(q))
    st, r = tpdb_get(kind, _disc_q(base, "&".join(extra)))
    if st != 200 or not isinstance(r, dict):
        return st, r if isinstance(r, dict) else {"error": "TPDB %s" % st}
    items = r.get("data") or []
    meta = r.get("meta") or {}
    more = (meta.get("current_page") or 0) < (meta.get("last_page") or 0) if meta.get("last_page") else len(items) >= 25
    lib = disc_library()
    return 200, {"data": [_disc_slim(it, lib) for it in items if isinstance(it, dict)], "more": bool(more), "fallback": fallback}


def disc_favs():
    try:
        with open(DISC_FAVS) as f:
            d = json.load(f)
            return [x for x in d if isinstance(x, dict) and x.get("id")][:50]
    except (OSError, ValueError):
        return []


def disc_fav_set(fid, name, on):
    with disc_lock:
        favs = [x for x in disc_favs() if str(x["id"]) != str(fid)]
        if on:
            favs.append({"id": str(fid), "name": str(name)[:120]})
        tmp = DISC_FAVS + ".tmp"
        with open(tmp, "w") as f:
            json.dump(favs, f)
        os.replace(tmp, DISC_FAVS)
    return favs


def disc_favfeed(qs):
    kind = "scenes" if (qs.get("kind") or [""])[0] == "scenes" else "movies"
    favs = disc_favs()[:20]
    out, seen = [], set()
    res = {}

    def one(fv):
        res[fv["id"]] = disc_list({"kind": [kind], "site": [fv["id"]], "site_name": [fv["name"]]})
    ts = [threading.Thread(target=one, args=(fv,)) for fv in favs]
    for t in ts: t.start()
    for t in ts: t.join(40)
    for fv in favs:
        st, r = res.get(fv["id"], (0, {}))
        for it in (r or {}).get("data") or []:
            k = it.get("id") or it.get("title")
            if k not in seen:
                seen.add(k); out.append(it)
    out.sort(key=lambda x: str(x.get("date") or ""), reverse=True)
    return 200, {"data": out[:150], "more": False, "favs": favs}


def whisparr_add(tpdb_id, title, kind):
    if not CONF.get("whisparr_url") or not CONF.get("whisparr_key"):
        return 503, {"error": "Whisparr nicht konfiguriert"}
    tries = []
    if tpdb_id:
        if kind == "scenes":
            tries.append("tpdb:%s&itemType=scene" % tpdb_id)
        tries.append("tpdb:%s" % tpdb_id)
    if title:
        tries.append(title)
    m, tmdb_hint = None, False
    for t in tries:
        term, _, extra = t.partition("&")
        try:
            st, res = _wreq("GET", "/api/v3/movie/lookup?term=" + urllib.parse.quote(term) + ("&" + extra if extra else ""))
        except urllib.error.HTTPError as e:
            body = e.read().decode(errors="replace")
            if "TMDb" in body or "metadata source" in body:
                tmdb_hint = True
            continue
        except Exception as e:
            return 502, {"error": str(e)[:200]}
        if st == 200 and res:
            m = res[0]
            break
    if not m:
        if tmdb_hint:
            return 409, {"error": "Whisparr: Metadatenquelle auf ThePornDB stellen (Settings → General)"}
        return 404, {"error": "in Whisparr nicht gefunden"}
    if m.get("id"):
        return 200, {"ok": True, "title": m.get("title"), "already": True}
    try:
        st, rf = _wreq("GET", "/api/v3/rootfolder")
        st, qp = _wreq("GET", "/api/v3/qualityprofile")
        if not rf or not qp:
            return 500, {"error": "Root-Ordner oder Qualitätsprofil fehlen in Whisparr"}
        m["qualityProfileId"] = qp[0]["id"]
        m["rootFolderPath"] = rf[0]["path"]
        m["monitored"] = True
        m["addOptions"] = {"searchForMovie": True}
        st, _ = _wreq("POST", "/api/v3/movie", m)
        if st in (200, 201):
            disc_library(force=True)
            return 200, {"ok": True, "title": m.get("title")}
        return st, {"error": "Whisparr lehnt das Hinzufügen ab (%s)" % st}
    except urllib.error.HTTPError as e:
        return e.code, {"error": "Whisparr %s" % e.code}
    except Exception as e:
        return 502, {"error": str(e)[:200]}


def local_version():
    try:
        m = re.search(r'^SCRIPT_VERSION="([^"]+)"', open("/script/" + CONF["script_name"]).read(), re.M)
        return m.group(1) if m else None
    except OSError:
        return None


# ---- Prowlarr: Indexer-Statistik und -Liste ------------------------------------
ix_cache = {}


def prowlarr_api(path):
    req = urllib.request.Request((CONF.get("prowlarr_url") or "") + path,
                                 headers={"X-Api-Key": CONF.get("prowlarr_key") or "", "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read().decode(errors="replace") or "null")


def indexer_stats(days):
    days = days if days in (1, 7, 30) else 7
    hit = ix_cache.get(days)
    if hit and time.time() - hit[0] < 60:
        return hit[1]
    end = time.gmtime()
    start = time.gmtime(time.time() - days * 86400)
    fmt = "%Y-%m-%dT%H:%M:%SZ"
    d = prowlarr_api("/api/v1/indexerstats?startDate=%s&endDate=%s" % (time.strftime(fmt, start), time.strftime(fmt, end))) or {}
    tiers = {}
    for part in str(CONF.get("search_tiers") or "").split(";"):
        if re.match(r"^\d+=[1-3]$", part):
            i, t = part.split("="); tiers[int(i)] = int(t)
    out = {"days": days, "tiers_on": any(t == 1 for t in tiers.values()), "indexers": [
        {"id": x.get("indexerId"), "name": x.get("indexerName") or "?", "queries": x.get("numberOfQueries") or 0,
         "grabs": x.get("numberOfGrabs") or 0, "rss": x.get("numberOfRssQueries") or 0,
         "failed": (x.get("numberOfFailedQueries") or 0) + (x.get("numberOfFailedRssQueries") or 0),
         "avg_ms": x.get("averageResponseTime") or 0, "tier": tiers.get(x.get("indexerId"), 2)}
        for x in (d.get("indexers") or []) if isinstance(x, dict)]}
    ix_cache[days] = (time.time(), out)
    return out


# ---- Plex-Watchlist -> Seerr ------------------------------------------------------
# Alle 2 Minuten die Watchlist des Plex-Kontos lesen (Token des eigenen Plex-Servers) und neue
# Titel in Seerr anfragen. Über den API-Key = als Admin, daher automatisch freigegeben.
WL_STATE = "/state/watchlist.json"
WL_INTERVAL = int(CONF.get("watchlist_interval") or 120)
PLEX_DISCOVER = CONF.get("plex_discover") or "https://discover.provider.plex.tv"
wl_lock = threading.Lock()
wl_now = threading.Event()
WL = {"t": 0, "error": "", "count": 0, "requested": 0, "done": {}, "recent": []}


def wl_load():
    try:
        d = json.load(open(WL_STATE))
        WL["done"] = d.get("done") or {}
        WL["recent"] = d.get("recent") or []
        WL["requested"] = int(d.get("requested") or 0)
    except (OSError, ValueError):
        pass


def wl_save():
    tmp = WL_STATE + ".tmp"
    with wl_lock:
        data = {"done": WL["done"], "recent": WL["recent"][:30], "requested": WL["requested"]}
    with open(tmp, "w") as f:
        json.dump(data, f)
    os.replace(tmp, WL_STATE)


def plex_tv(url):
    req = urllib.request.Request(url, headers={"Accept": "application/json", "X-Plex-Token": CONF.get("plex_token") or "",
                                               "X-Plex-Product": "mediastack", "X-Plex-Client-Identifier": "mediastack-watchlist"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode(errors="replace") or "{}")


def wl_items():
    out, start = [], 0
    while start < 2000:
        r = plex_tv(f"{PLEX_DISCOVER}/library/sections/watchlist/all?includeGuids=1"
                    f"&X-Plex-Container-Start={start}&X-Plex-Container-Size=100")
        md = (r.get("MediaContainer") or {}).get("Metadata") or []
        out += [m for m in md if isinstance(m, dict)]
        if len(md) < 100:
            break
        start += 100
    return out


def wl_tmdb(it):
    guids = it.get("Guid") or []
    if not guids and it.get("ratingKey"):
        r = plex_tv(f"{PLEX_DISCOVER}/library/metadata/{urllib.parse.quote(str(it['ratingKey']))}?includeGuids=1")
        md = (r.get("MediaContainer") or {}).get("Metadata") or [{}]
        guids = md[0].get("Guid") or []
    for g in guids:
        m = re.match(r"^tmdb://(\d+)$", str(g.get("id", "") if isinstance(g, dict) else g))
        if m:
            return int(m[1])
    return None


def seerr_api(method, path, body=None):
    req = urllib.request.Request((CONF.get("seerr_url") or "") + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"X-Api-Key": CONF.get("seerr_key") or "", "Content-Type": "application/json",
                                          "Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            raw = r.read().decode(errors="replace")
            return r.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read().decode(errors="replace") or "{}")
        except ValueError:
            return e.code, {}


def wl_handle(it):
    """-> (Ergebnis, endgültig?)"""
    kind = {"movie": "movie", "show": "tv"}.get(it.get("type"))
    if not kind:
        return "kein Film/keine Serie", True
    tmdb = wl_tmdb(it)
    if not tmdb:
        return "ohne TMDB-ID", True
    st, m = seerr_api("GET", f"/api/v1/{kind}/{tmdb}")
    if st == 200:
        status = ((m or {}).get("mediaInfo") or {}).get("status")
        if status == 5:
            return "schon vorhanden", True
        if status in (2, 3, 4):
            return "schon angefragt", True
    elif st in (401, 403):
        return "Seerr lehnt den API-Key ab", False
    body = {"mediaType": kind, "mediaId": tmdb}
    if kind == "tv":
        body["seasons"] = "all"
    st, r = seerr_api("POST", "/api/v1/request", body)
    if st in (200, 201):
        return "angefragt", True
    if st == 409:
        return "schon angefragt", True
    return f"Seerr {st}: {str((r or {}).get('message') or '')[:120]}", False


def wl_cycle():
    items = wl_items()
    new = 0
    for it in items:
        key = str(it.get("ratingKey") or it.get("guid") or "")
        if not key or key in WL["done"]:
            continue
        title = "%s (%s)" % (it.get("title") or "?", it.get("year") or "–")
        res, final = wl_handle(it)
        with wl_lock:
            if final:
                WL["done"][key] = {"t": time.time(), "title": title, "res": res}
            if res == "angefragt":
                WL["requested"] += 1
                new += 1
                WL["recent"] = ([time.strftime("%d.%m. %H:%M") + "  " + title] + WL["recent"])[:30]
            elif not final:
                WL["error"] = f"{title}: {res}"
    with wl_lock:
        WL["t"], WL["count"] = time.time(), len(items)
        if all(str(i.get("ratingKey") or "") in WL["done"] for i in items):
            WL["error"] = ""
    if new or items:
        wl_save()
    return new


def wl_loop():
    wl_load()
    time.sleep(20)
    while True:
        if CONF.get("watchlist") and CONF.get("plex_token") and CONF.get("seerr_key"):
            try:
                wl_cycle()
            except urllib.error.HTTPError as e:
                with wl_lock:
                    WL["error"] = "plex.tv: Token abgelehnt" if e.code in (401, 403) else f"plex.tv HTTP {e.code}"
            except Exception as e:
                with wl_lock:
                    WL["error"] = str(e)[:200]
        wl_now.wait(WL_INTERVAL)
        wl_now.clear()


def remote_version():
    if time.time() - remote["t"] > 1800:
        try:
            tok = CONF.get("github_token")
            if tok:
                m = re.match(r"https://raw\.githubusercontent\.com/([^/]+)/([^/]+)/(.+)$", CONF["repo_raw"])
                req = urllib.request.Request(
                    f"https://api.github.com/repos/{m[1]}/{m[2]}/contents/mediastack.sh?ref={m[3]}",
                    headers={"Authorization": "Bearer " + tok, "Accept": "application/vnd.github.raw",
                             "X-GitHub-Api-Version": "2022-11-28"})
            else:
                req = CONF["repo_raw"] + "/mediastack.sh"
            txt = urllib.request.urlopen(req, timeout=10).read(8192).decode(errors="ignore")   # Schnitt kann mitten in einem Umlaut liegen
            m = re.search(r'^SCRIPT_VERSION="([^"]+)"', txt, re.M)
            remote["v"] = m.group(1) if m else None
        except Exception:
            pass
        remote["t"] = time.time()
    return remote["v"]


def newer(a, b):
    try:
        return tuple(map(int, a.split("."))) > tuple(map(int, b.split(".")))
    except Exception:
        return False


def notify(title, msg, extra=0):
    url, tok = CONF.get("gotify_url"), CONF.get("gotify_token")
    if not url or not tok:
        return
    try:
        body = json.dumps({"title": "mediastack: " + title, "message": msg,
                           "priority": int(CONF.get("gotify_priority", 5)) + extra}).encode()
        urllib.request.urlopen(urllib.request.Request(url.rstrip("/") + "/message", data=body,
                               headers={"X-Gotify-Key": tok, "Content-Type": "application/json"}), timeout=10)
    except Exception:
        pass


NSTATE = "/state/notified.json"


def nload():
    try:
        return json.load(open(NSTATE))
    except (OSError, ValueError):
        return {}


def nsave(d):
    json.dump(d, open(NSTATE + ".tmp", "w")); os.replace(NSTATE + ".tmp", NSTATE)


def notify_changes():
    """Script-/Image-Updates und fertige Läufe je einmal melden."""
    first = not os.path.exists(NSTATE)      # erster Start: nur Stand merken, nichts melden
    n = nload()
    lv, rv = local_version(), remote_version()
    if first:
        j = job_state()
        nsave({"script": rv, "images": sorted(i["container"] for i in images["items"] if i["update"]),
               "job": j["started"]})
        return
    if lv and rv and newer(rv, lv) and n.get("script") != rv:
        notify("Script-Update", f"Version {rv} verfügbar (installiert: {lv})"); n["script"] = rv
    if images["t"]:
        upd = sorted(i["container"] for i in images["items"] if i["update"])
        new = [c for c in upd if c not in n.get("images", [])]
        if new:
            notify("Image-Updates", "Neue Images für: " + ", ".join(new) + " – Full-Update im Dashboard")
        n["images"] = upd
    ps = proxy_status()
    if ps:
        state = "ok"
        if not ps["certs"]:
            state = "none" if not ps["error"] else "error:" + ps["error"]["text"][:80]
        elif min(c["days"] for c in ps["certs"]) < 14:
            state = "expiring"
        if state != n.get("proxy") and n.get("proxy") is not None:
            if state == "expiring":
                notify("Zertifikat", f"läuft in {min(c['days'] for c in ps['certs'])} Tagen ab – Erneuerung klemmt?", 3)
            elif state.startswith("error"):
                notify("Zertifikat", "Abruf fehlgeschlagen: " + ps["error"]["text"], 3)
            elif state == "ok":
                notify("Zertifikat", "gültig für " + ", ".join(ps["certs"][0]["names"][:3]))
        n["proxy"] = state
    j = job_state()
    if j["action"] and not j["running"] and j["rc"] is not None and n.get("job") != j["started"]:
        name = {"self-update": "Self-Update", "update": "Update", "full-update": "Full-Update",
                "doctor": "Doctor"}.get(j["action"], j["action"])
        if j["action"] == "update-ct":
            name = "Update " + str(j.get("target") or "Container")
        if j["rc"] == 0:
            notify(name, "erfolgreich abgeschlossen")
        else:
            notify(name, f"mit Fehler beendet (Exit {j['rc']}) – Ausgabe im Dashboard", 3)
        n["job"] = j["started"]
    nsave(n)


SETTINGS = "/state/settings.env"
HISTORY = "/state/settings-history"
SECRET_TYPES = ("secret", "kv", "creds")
CHECK = {
    "bool": r"^(true|false)$",
    "tiers": r"^(\d{1,5}=[1-3](;\d{1,5}=[1-3])*)?$",
    "domain": r"^$|^(?=.{1,200}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$",
    "ip": r"^$|^((25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(25[0-5]|2[0-4]\d|1?\d?\d)$",
    "text": r"^[A-Za-z0-9._-]{0,64}$",
    "resolvers": r"^$|^[A-Za-z0-9.:\[\]-]{1,60}(,[A-Za-z0-9.:\[\]-]{1,60}){0,3}$",
    "label": r"^[^'\n\r|;$`\\]{0,80}$",
    "email": r"^$|^[^@\s']{1,100}@[^@\s']{1,100}$",
    "url": r"^$|^https?://[^\s'\"|;]{1,300}$",
    "secret": r"^[^\s'\"\\|;]{0,300}$",
    "loudness": r"^(off|-?\d{1,2}(\.\d)?)$",
    "window": r"^([01]\d|2[0-3]):[0-5]\d-([01]\d|2[0-3]):[0-5]\d$",
    "words": r"^[a-z0-9 _-]{0,300}$",
    "tz": r"^[A-Za-z]+(/[A-Za-z0-9_+-]+){0,2}$",
    "lang": r"^[a-z]{2}$",
    "country": r"^[A-Z]{2}$",
    "size": r"^\d{1,6}[KMGT]?$",
    "duration": r"^\d{1,5}(s|m|h|d|w)$",
    "cron": r"^(@(hourly|daily|weekly|monthly)|([\d*/,-]+ ){4}[\d*/,-]+)$",
    "provider": r"^[a-z0-9]{2,30}$",
    "hydraver": r"^(latest|\d{1,3}\.\d{1,3}\.\d{1,3})$",
    "image": r"^[a-z0-9][a-z0-9._/:@-]{0,199}$",
    "zone": r"^$|^(?=.{1,200}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,}$",
    "subdomains": r"^([a-z0-9]{2,20}=(@|-|[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)(;|$))*$",
}


def settings_meta():
    try:
        return json.load(open("/app/settings-meta.json"))
    except (OSError, ValueError):
        return {"fields": [], "locked": [], "values": {}}


def settings_read(path=SETTINGS):
    d = {}
    try:
        for line in open(path):
            m = re.match(r"^([A-Z_0-9]+)='([^']*)'$", line.strip())
            if m:
                d[m[1]] = m[2]
    except OSError:
        pass
    return d


SHARE_RE = {
    "name": r"^[a-z0-9][a-z0-9-]{0,30}$",
    "host": r"^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$",
    "share": r"^[A-Za-z0-9$][A-Za-z0-9 ._$-]{0,79}$",
    "path": r"^$|^[A-Za-z0-9 ._()&,+-]+(/[A-Za-z0-9 ._()&,+-]+)*$",
    "user": r"^[A-Za-z0-9._@-]{1,100}$",
}
SHARE_TYPES = ("movies", "tv", "music")


def shares_decode(v):
    try:
        d = json.loads(v) if str(v).lstrip().startswith("[") else json.loads(base64.b64decode(v or "W10=").decode())
    except (ValueError, TypeError):
        return []
    return [x for x in d if isinstance(x, dict) and x.get("name")] if isinstance(d, list) else []


def shares_merge(new, old_encoded):
    """Neue Liste aus dem Webinterface prüfen; leeres Passwort = bisheriges behalten. -> Base64-JSON"""
    if not isinstance(new, list) or len(new) > 20:
        raise ValueError("höchstens 20 Freigaben")
    old = {x["name"]: x for x in shares_decode(old_encoded)}
    out, seen = [], set()
    for x in new:
        if not isinstance(x, dict):
            raise ValueError("ungültiger Eintrag")
        e = {k: str(x.get(k) or "").strip() for k in ("name", "type", "host", "share", "path", "user")}
        e["path"] = e["path"].strip("/")
        nm = e["name"] or "?"
        for k, rx in SHARE_RE.items():
            if not re.match(rx, e[k]):
                raise ValueError(f"{nm}: {k} ungültig")
        if any(part == ".." for part in e["path"].split("/")):
            raise ValueError(f"{nm}: Pfad ungültig")
        if e["type"] not in SHARE_TYPES:
            raise ValueError(f"{nm}: Medientyp ungültig")
        if e["name"] in seen:
            raise ValueError(f"Name {nm} doppelt")
        seen.add(e["name"])
        pw = str(x.get("pass") or "")
        if not pw:
            pw = old.get(e["name"], {}).get("pass", "")
        if not pw:
            raise ValueError(f"{nm}: Passwort fehlt")
        if len(pw) > 200 or re.search(r"[\x00-\x1f\x7f]", pw):
            raise ValueError(f"{nm}: Passwort ungültig")
        e["pass"] = pw
        out.append(e)
    return base64.b64encode(json.dumps(out, separators=(",", ":")).encode()).decode()


def masked(f, v):
    if f["type"] == "shares":
        return [{k: x.get(k, "") for k in ("name", "type", "host", "share", "path", "user")} | {"pass_set": bool(x.get("pass"))}
                for x in shares_decode(v)]
    if f["type"] == "secret":
        return {"set": bool(v)}
    if f["type"] in ("kv", "creds"):
        return {"set": bool(v), "keys": [x.split("=", 1)[0] for x in v.split(";") if x]}
    return v


def settings_get():
    meta, saved = settings_meta(), settings_read()
    vals = dict(meta.get("values", {}))
    for f in meta.get("fields", []):
        k = f["key"]
        if k in saved and k not in meta.get("locked", []):
            vals[k] = masked(f, saved[k])
    hist = sorted(os.listdir(HISTORY), reverse=True)[:5] if os.path.isdir(HISTORY) else []
    return {"fields": meta.get("fields", []), "locked": meta.get("locked", []), "values": vals,
            "platform": meta.get("platform"), "providers": meta.get("providers", []),
            "history": [h[:-4] for h in hist if h.endswith(".env")]}


def validate(f, v):
    """Gibt den zu speichernden String zurück oder wirft ValueError."""
    t = f["type"]
    if t in ("multi", "volumes"):
        items = v if isinstance(v, list) else [x for x in str(v).replace("|", "\n").splitlines()]
        items = [x.strip() for x in items if x.strip()]
        for x in items:
            if t == "multi" and x not in f.get("options", []):
                raise ValueError
            if t == "volumes" and not re.match(r"^/[^:'\s|;]+:/[^:'\s|;]+(:ro|:rw)?$", x):
                raise ValueError
        return "|".join(items)
    v = str(v).strip()
    if t == "select":
        if v not in f.get("options", []):
            raise ValueError
        return v
    if t in ("int", "port"):
        lo, hi = (1, 65535) if t == "port" else (f.get("min", 0), f.get("max", 10**9))
        if not re.match(r"^\d{1,6}$", v) or not lo <= int(v) <= hi:
            raise ValueError
        return v
    if t in ("kv", "creds"):
        parts = [x.strip() for x in v.replace(";", "\n").splitlines() if x.strip()]
        for x in parts:
            if not re.match(r"^[A-Z][A-Z0-9_]{1,60}=[^\s'\"\\|;]{1,300}$", x):
                raise ValueError
        return ";".join(parts)
    if not re.match(CHECK[t], v):
        raise ValueError
    return v


def write_settings(saved):
    os.makedirs(HISTORY, exist_ok=True)
    if os.path.exists(SETTINGS):       # alten Stand sichern, 5 behalten
        shutil.copyfile(SETTINGS, os.path.join(HISTORY, time.strftime("%Y%m%d-%H%M%S") + ".env"))
        for old in sorted(os.listdir(HISTORY))[:-5]:
            os.remove(os.path.join(HISTORY, old))
    tmp = SETTINGS + ".tmp"
    with open(tmp, "w") as fh:
        for k, v in saved.items():
            fh.write(f"{k}='{v}'\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, SETTINGS)


def settings_save(values):
    """-> (code, antwort, aktion) ; aktion = Job, der danach laufen soll"""
    meta, saved = settings_meta(), settings_read()
    fields = {f["key"]: f for f in meta.get("fields", [])}
    action = "update"
    for k, v in values.items():
        if k not in fields:
            return 400, {"error": f"unbekannte Einstellung {k}"}, None
        if k in meta.get("locked", []):
            if k == "MEDIASERVER" and v == meta.get("values", {}).get(k):
                continue
            return 400, {"error": f"{fields[k]['label']} ist in mediastack.conf festgelegt"}, None
        f = fields[k]
        if f["type"] == "shares":                       # Liste mit Passwörtern: eigene Prüfung/Zusammenführung
            try:
                saved[k] = shares_merge(v, saved.get(k, ""))
            except ValueError as e:
                return 400, {"error": f"{f['label']}: {e}"}, None
            continue
        if f["type"] in SECRET_TYPES and str(v).strip() == "":
            continue                                   # leer = unverändert
        try:
            val = validate(f, v)
        except ValueError:
            return 400, {"error": f"Ungültiger Wert für {f['label']}"}, None
        if f["type"] == "creds":                        # einzelne Variablen ergänzen/ersetzen
            cur = dict(x.split("=", 1) for x in saved.get(k, "").split(";") if "=" in x)
            cur.update(dict(x.split("=", 1) for x in val.split(";") if "=" in x))
            val = ";".join(f"{a}={b}" for a, b in cur.items())
        if k == "MEDIASERVER":                         # kein Wert in settings.env, sondern Wechsel
            if val != meta.get("values", {}).get("MEDIASERVER"):
                action = "mediaserver-" + val
            continue
        saved[k] = val
    write_settings(saved)
    return 200, {"ok": True}, action


def dns_zones(provider, creds):
    """Zonen von deSEC/Cloudflare; fehlende Werte aus den gespeicherten Zugangsdaten."""
    saved = settings_read()
    cur = dict(x.split("=", 1) for x in saved.get("PROXY_DNS_CREDS", "").split(";") if "=" in x)
    cur.update({k: v for k, v in (creds or {}).items() if v})
    if provider == "desec":
        tok = cur.get("DESEC_TOKEN") or saved.get("DESEC_TOKEN") or CONF.get("desec_token")
        if not tok:
            return 400, {"error": "API-Token fehlt"}
        req = urllib.request.Request("https://desec.io/api/v1/domains/", headers={"Authorization": "Token " + tok})
        names = [d["name"] for d in json.load(urllib.request.urlopen(req, timeout=15))]
    elif provider == "cloudflare":
        tok = cur.get("CF_DNS_API_TOKEN") or cur.get("CLOUDFLARE_DNS_API_TOKEN")
        if not tok:
            return 400, {"error": "API-Token fehlt"}
        req = urllib.request.Request("https://api.cloudflare.com/client/v4/zones?per_page=50",
                                     headers={"Authorization": "Bearer " + tok})
        names = [z["name"] for z in json.load(urllib.request.urlopen(req, timeout=15)).get("result", [])]
    else:
        return 400, {"error": "Für diesen Anbieter gibt es keine Zonenliste – Domain bitte eintragen"}
    return 200, {"zones": sorted(names)}


def settings_restore(stamp):
    f = os.path.join(HISTORY, stamp + ".env")
    if not re.match(r"^\d{8}-\d{6}$", stamp) or not os.path.isfile(f):
        return 404, {"error": "Stand nicht gefunden"}
    write_settings(settings_read(f))
    return 200, {"ok": True}


def docker_logs(name, tail=300):
    """stdout+stderr eines Containers (Docker-Multiplex-Format entpackt)."""
    c = Docker()
    c.request("GET", f"/containers/{name}/logs?stdout=1&stderr=1&tail={tail}")
    r = c.getresponse(); raw = r.read(); c.close()
    if r.status != 200:
        return ""
    out, i = [], 0
    while i + 8 <= len(raw) and raw[i] in (0, 1, 2):
        n = int.from_bytes(raw[i + 4:i + 8], "big"); out.append(raw[i + 8:i + 8 + n]); i += 8 + n
    return (b"".join(out) if out else raw).decode(errors="replace")


def proxy_status():
    px = CONF.get("proxy")
    if not px:
        return None
    st, info = docker("GET", "/containers/mediastack-proxy/json")
    res = {"running": st == 200 and isinstance(info, dict) and info.get("State", {}).get("Running", False),
           "started": (info or {}).get("State", {}).get("StartedAt") if st == 200 else None,
           "domain": px["domain"], "challenge": px["challenge"], "provider": px["provider"], "ip": px["ip"],
           "certs": [], "error": None}
    # Zertifikate aus acme.json (Resolver "le")
    try:
        acme = json.load(open("/proxy/acme.json"))
        for resolver in acme.values():
            for crt in (resolver or {}).get("Certificates") or []:
                pem = base64.b64decode(crt["certificate"])
                with tempfile.NamedTemporaryFile(suffix=".pem") as f:
                    f.write(pem.split(b"-----END CERTIFICATE-----")[0] + b"-----END CERTIFICATE-----\n"); f.flush()
                    d = ssl._ssl._test_decode_cert(f.name)
                exp = ssl.cert_time_to_seconds(d["notAfter"])
                names = [v for k, v in d.get("subjectAltName", ()) if k == "DNS"] or [crt["domain"]["main"]]
                res["certs"].append({"names": names, "expires": exp, "days": int((exp - time.time()) // 86400)})
    except (OSError, ValueError, KeyError):
        pass
    # letzter ACME-Fehler aus dem Log
    try:
        for line in reversed(docker_logs("mediastack-proxy", 2000).splitlines()):
            if ("level=error" in line or " ERR " in line) and ("acme" in line.lower() or "certificate" in line.lower()):
                m = re.search(r'error="((?:[^"\\]|\\.)*)"', line) or re.search(r'msg="((?:[^"\\]|\\.)*)"', line)
                t = m.group(1).replace('\\"', '"') if m else line
                # Kern der Meldung: Teil ab dem Anbieter-/Challenge-Fehler, z. B. "desec: … 401 … Invalid token"
                k = re.search(r'(?:dns01|tls-alpn-01): (?:error presenting token \([^)]*\): )?(.*?)\]*$', t)
                t = k.group(1) if k else t
                d = re.search(r'"detail":\s*"([^"]+)"', t)
                if d:
                    t = re.sub(r'body:\s*\{.*', d.group(1), t)
                res["error"] = {"text": t[:400]}
                break
    except Exception:
        pass
    if res["certs"]:          # ein Fehler vor dem letzten Zertifikat ist erledigt
        res["error"] = res["error"] if not res["certs"] or min(c["days"] for c in res["certs"]) < 14 else None
    return res


# ---- InfiniDysk 2.x: Versionsauswahl ------------------------------------------------
ND_TAG_RE = re.compile(r"^(latest|nightly|v\d+(\.\d+){0,2}(-[0-9A-Za-z.]+)?)$")
ND_SEMVER = re.compile(r"^v(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.]+))?$")
ND_TTL = 3600
nd_reg = {"t": 0, "repo": None, "tags": [], "digests": {}, "error": None}
ND_ACCEPT = ", ".join(["application/vnd.oci.image.index.v1+json",
                       "application/vnd.docker.distribution.manifest.list.v2+json",
                       "application/vnd.oci.image.manifest.v1+json",
                       "application/vnd.docker.distribution.manifest.v2+json"])


def nd_state():
    try:
        return json.load(open(f"{STATE}/infinidysk.json"))
    except (OSError, ValueError):
        return {}


def semver_key(tag):
    m = ND_SEMVER.match(tag)
    pre = m[4]
    return (int(m[1]), int(m[2]), int(m[3]), 0 if pre else 1,
            tuple((0, int(x), "") if x.isdigit() else (1, 0, x) for x in (pre or "").split(".")))


def nd_registry(repo):
    """Tags (latest, nightly, Releases) und ihre Digests von ghcr.io, 1 Std. zwischengespeichert."""
    if nd_reg["repo"] == repo and time.time() - nd_reg["t"] < ND_TTL:
        return nd_reg
    host, _, name = repo.partition("/")
    nd_reg.update(t=time.time(), repo=repo, error=None)
    if host != "ghcr.io":
        nd_reg.update(tags=[], digests={}, error="Versionsliste gibt es nur für Images auf ghcr.io")
        return nd_reg
    try:
        tok = json.load(urllib.request.urlopen(
            f"https://ghcr.io/token?scope=repository:{name}:pull", timeout=10))["token"]
        h = {"Authorization": "Bearer " + tok}
        tags = json.load(urllib.request.urlopen(urllib.request.Request(
            f"https://ghcr.io/v2/{name}/tags/list?n=1000", headers=h), timeout=15)).get("tags") or []
        sem = sorted((t for t in tags if ND_SEMVER.match(t)), key=semver_key, reverse=True)
        rel = [t for t in sem if not ND_SEMVER.match(t)[4]][:12]
        newest = semver_key(rel[0]) if rel else None
        pre = [t for t in sem if ND_SEMVER.match(t)[4] and (newest is None or semver_key(t) > newest)][:3]
        chans = [t for t in ("latest", "nightly") if t in tags]
        sel = chans + sorted(pre + rel, key=semver_key, reverse=True)
        dig = {}
        for t in sel:
            try:
                r = urllib.request.urlopen(urllib.request.Request(
                    f"https://ghcr.io/v2/{name}/manifests/{t}", method="HEAD",
                    headers={**h, "Accept": ND_ACCEPT}), timeout=10)
                dig[t] = r.headers.get("Docker-Content-Digest")
            except Exception:
                dig[t] = None
        nd_reg.update(tags=sel, digests=dig)
    except Exception as e:
        nd_reg["error"] = f"ghcr.io nicht erreichbar: {e}"[:200]
    return nd_reg


def nd_versions(refresh=False):
    st = nd_state()
    repo = st.get("repo") or "ghcr.io/infinidysk/infinidysk-next"
    if refresh:
        nd_reg["t"] = 0
    reg = nd_registry(repo)
    hist = st.get("history") or []
    by_digest = {}
    for h in reversed(hist):                    # älteste zuerst -> der letzte Eintrag gewinnt
        if h.get("digest"):
            by_digest[h["digest"]] = h
    cur = (st.get("running") or {}).get("digest")
    stable = (st.get("stable") or {}).get("digest")
    options = []
    for t in reg["tags"]:
        d = reg["digests"].get(t)
        same = [x for x in reg["tags"] if x != t and ND_SEMVER.match(x) and d and reg["digests"].get(x) == d]
        h = by_digest.get(d) if d else None
        m = ND_SEMVER.match(t)
        options.append({"tag": t, "kind": "channel" if not m else ("pre" if m[4] else "release"),
                         "digest": d, "resolves": same[0] if same else None,
                         "status": None if not h else ("ok" if h.get("ok") else "bad"),
                         "tested": h.get("at") if h else None, "why": h.get("why") if h else None,
                         "running": bool(d and d == cur), "stable": bool(d and d == stable)})
    return {"nd_ver": st.get("nd_ver", CONF.get("nd_ver", 1)), "target": st.get("target"),
            "image_fixed": st.get("image_fixed", False), "auto_update": st.get("auto_update", True),
            "platform": st.get("platform"), "running": st.get("running"), "stable": st.get("stable"),
            "history": hist[:15], "options": options, "checked": reg["t"] or None, "error": reg["error"],
            "job": job_state()}


def check_images():
    """Vergleicht je Container den lokalen Image-Digest mit der Registry (über den Docker-Daemon)."""
    items = []
    for c in CONF["containers"] + ["mediastack-agent"]:
        st, info = docker("GET", f"/containers/{c}/json")
        if st != 200 or not isinstance(info, dict):
            continue
        ref, iid = info["Config"]["Image"], info["Image"]
        st, img = docker("GET", f"/images/{iid}/json")
        local_idx = (img or {}).get("Descriptor", {}).get("digest") if st == 200 else None   # lokaler Index-Digest (Docker 25+)
        local = {d.split("@", 1)[1] for d in (img or {}).get("RepoDigests", []) if "@" in d} if st == 200 else set()
        st, dist = docker("GET", "/distribution/" + urllib.parse.quote(ref, safe="/:@") + "/json")
        if st != 200 or not isinstance(dist, dict):
            items.append({"container": c, "image": ref, "update": None}); continue
        remote = dist.get("Descriptor", {}).get("digest")
        if remote and local_idx:
            update = local_idx != remote                       # gleiche Digest-Art -> verlässlich
        elif remote and local:
            update = remote not in local                       # Fallback (ältere Daemons)
        else:
            update = None                                      # unklar -> kein Hinweis
        items.append({"container": c, "image": ref, "update": update})
    images.update(t=time.time(), items=items)


def image_loop():
    while True:
        try:
            if not images["busy"] and time.time() - images["t"] > IMG_TTL and not job_state()["running"]:
                images["busy"] = True
                check_images()
        except Exception:
            pass
        finally:
            images["busy"] = False
        try:
            notify_changes()
        except Exception:
            pass
        time.sleep(60)


def job_state():
    st, info = docker("GET", f"/containers/{JOB}/json")
    running = st == 200 and isinstance(info, dict) and info.get("State", {}).get("Running", False)
    meta = {}
    try:
        meta = json.load(open(f"{STATE}/job.json"))
    except (OSError, ValueError):
        pass
    rc = None
    try:
        rc = int(open(f"{STATE}/job.rc").read().strip())
    except (OSError, ValueError):
        pass
    if not running and rc is None and meta:
        rc = -1                      # Job-Container weg, ohne Exit-Code
    return {"running": running, "action": meta.get("action"), "target": meta.get("target"),
            "started": meta.get("started"), "rc": None if running else rc}


def start_job(action, target=None):
    """target: Container für update-ct (vorher gegen CONF["containers"] geprüft)."""
    if job_state()["running"]:
        return 409, {"error": "Es läuft bereits eine Aktion."}
    if action == "update-ct":
        argv = ["update-ct", target]
    elif action == "infinidysk-version":
        argv = ["infinidysk-version", target, "--yes"]
    else:
        argv = ACTIONS[action]
    args = " ".join(shlex.quote(a) for a in argv)
    hs = CONF["state"]; log, rcf = f"{hs}/job.log", f"{hs}/job.rc"
    for f in ("job.log", "job.rc"):
        try: os.remove(f"{STATE}/{f}")
        except OSError: pass
    json.dump({"action": action, "target": target, "started": time.strftime("%Y-%m-%dT%H:%M:%S%z")},
              open(f"{STATE}/job.json", "w"))
    script = (f"exec >{shlex.quote(log)} 2>&1 </dev/null; cd {shlex.quote(CONF['script_dir'])}; "
              f"echo \"### {action} – $(date '+%d.%m.%Y %H:%M:%S')\"; "
              f"bash {shlex.quote(CONF['self'])} {args}; rc=$?; echo; echo \"### Ende (Exit $rc)\"; "
              f"echo $rc > {shlex.quote(rcf)}")
    docker("DELETE", f"/containers/{JOB}?force=true")
    st, r = docker("POST", f"/containers/create?name={JOB}", {
        "Image": CONF["job_image"],
        "Cmd": ["nsenter", "-t", "1", "-m", "-u", "-i", "-n", "-p", "--", "/bin/bash", "-c", script],
        "Env": ["TERM=dumb", "TZ=" + CONF.get("tz", "UTC")], "Labels": {"mediastack.job": action},
        "HostConfig": {"Privileged": True, "PidMode": "host", "NetworkMode": "host", "AutoRemove": True}})
    if st != 201:
        return 500, {"error": f"Job-Container: {r}"}
    st, r = docker("POST", f"/containers/{JOB}/start")
    if st not in (204, 304):
        return 500, {"error": f"Start fehlgeschlagen: {r}"}
    return 200, {"ok": True}


class H(BaseHTTPRequestHandler):
    server_version = "mediastack-agent"

    def log_message(self, *a):
        pass

    def send(self, code, obj):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers(); self.wfile.write(b)

    def authed(self):
        t = self.headers.get("X-Auth-Token", "")
        if not t:
            return False
        h = tok_hash(t)
        with lock:
            exp = sessions.get(h)
            if exp and exp > time.time():
                sessions[h] = time.time() + TTL
                save_sessions()
                return True
        return False

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n > 16384:
            return None
        try:
            return json.loads(self.rfile.read(n) or b"{}")
        except ValueError:
            return None

    def csrf_ok(self):
        # Nur Anfragen der eigenen Seite: eigener Header + gleicher Origin
        if self.headers.get("X-Mediastack") != "1":
            return False
        o = self.headers.get("Origin")
        hosts = {self.headers.get("Host", ""), self.headers.get("X-Forwarded-Host", "")} - {""}
        return not o or re.sub(r"^https?://", "", o) in hosts

    def do_GET(self):
        p = self.path.split("?")[0]
        if p in ("/api/indexerstats", "/api/prowlarr/indexers"):
            if not CONF.get("prowlarr_key"):
                return self.send(404, {"error": "Prowlarr nicht eingerichtet"})
            try:
                if p == "/api/indexerstats":
                    q = urllib.parse.parse_qs(self.path.split("?", 1)[1] if "?" in self.path else "")
                    dv = (q.get("days") or ["7"])[0]
                    return self.send(200, indexer_stats(int(dv) if dv.isdigit() else 7))
                ix = prowlarr_api("/api/v1/indexer") or []
                return self.send(200, {"indexers": sorted([{"id": x.get("id"), "name": x.get("name") or "?", "enable": bool(x.get("enable")),
                                                            "protocol": x.get("protocol") or ""} for x in ix if isinstance(x, dict)],
                                                          key=lambda x: (x["name"] or "").lower())})
            except Exception as e:
                return self.send(502, {"error": "Prowlarr: %s" % str(e)[:150]})
        if p == "/api/info":
            lv, rv = local_version(), remote_version()
            system = {}
            ps = proxy_status()
            if ps:
                system["mediastack-proxy"] = ps
            if CONF.get("watchlist"):
                with wl_lock:
                    system["plex-watchlist"] = {"running": not WL["error"], "summary": {
                        "t": WL["t"], "count": WL["count"], "requested": WL["requested"], "error": WL["error"],
                        "recent": WL["recent"][:10], "interval": WL_INTERVAL}}
            for c in ("mediastack-themes", "mediastack-backdrops", "mediastack-agent"):
                st, info = docker("GET", f"/containers/{c}/json")
                if st == 200 and isinstance(info, dict):
                    system[c] = {"running": info.get("State", {}).get("Running", False),
                                 "started": info.get("State", {}).get("StartedAt")}
            try:
                if "mediastack-themes" in system:
                    system["mediastack-themes"]["summary"] = json.load(open("/themes/summary.json"))
            except (OSError, ValueError):
                pass
            try:
                if "mediastack-backdrops" in system:
                    system["mediastack-backdrops"]["summary"] = json.load(open("/themes/backdrops-summary.json"))
            except (OSError, ValueError):
                pass
            containers = []
            st, lst = docker("GET", "/containers/json?all=1")
            if st == 200 and isinstance(lst, list):
                have = {n.lstrip("/"): x for x in lst for n in x.get("Names", [])}
                for c in CONF["containers"] + ["mediastack-agent"]:
                    if c in have:
                        containers.append({"name": c, "running": have[c].get("State") == "running",
                                           "status": have[c].get("Status")})
            return self.send(200, {"api": API_VERSION, "system": system, "containers": containers,
                                   "nd_ver": CONF.get("nd_ver", 1), "local": lv, "remote": rv, "update": bool(lv and rv and newer(rv, lv)),
                                   "job": job_state(), "authed": self.authed(),
                                   "images": {"checked": images["t"] or None, "busy": images["busy"],
                                              "items": images["items"]}})
        if p == "/api/settings":
            if not self.authed():
                return self.send(401, {"error": "Anmeldung erforderlich"})
            return self.send(200, settings_get())
        if p == "/api/infinidysk":
            if not self.authed():
                return self.send(401, {"error": "Anmeldung erforderlich"})
            return self.send(200, nd_versions("refresh=1" in self.path))
        if p == "/api/log":
            if not self.authed():
                return self.send(401, {"error": "Anmeldung erforderlich"})
            try:
                off = int(self.path.split("offset=")[1].split("&")[0]) if "offset=" in self.path else 0
            except ValueError:
                off = 0
            data, size = "", 0
            try:
                with open(f"{STATE}/job.log", "rb") as f:
                    f.seek(0, 2); size = f.tell()
                    if off > size: off = 0
                    f.seek(off); data = f.read(256 * 1024).decode(errors="replace"); size = f.tell()
            except OSError:
                pass
            return self.send(200, {"data": data, "offset": size, "job": job_state()})
        if p in ("/api/discover/list", "/api/discover/favs", "/api/discover/favfeed"):
            if not self.discover_ok():
                return self.send(404, {"error": "unbekannt"})
            qd = urllib.parse.parse_qs(self.path.split("?", 1)[1] if "?" in self.path else "")
            if p == "/api/discover/favs":
                return self.send(200, {"favs": disc_favs()})
            return self.send(*(disc_list(qd) if p == "/api/discover/list" else disc_favfeed(qd)))
        if p == "/api/discover/tpdb":
            if not self.discover_ok():
                return self.send(404, {"error": "unbekannt"})
            q = self.path.split("?", 1)[1] if "?" in self.path else ""
            qs = urllib.parse.parse_qsl(q, keep_blank_values=True)
            sub = next((v for k, v in qs if k == "p"), "")
            rest = urllib.parse.urlencode([(k, v) for k, v in qs if k != "p"])
            st, data = tpdb_get(sub, rest)
            return self.send(st, data)
        self.send(404, {"error": "unbekannt"})

    def discover_ok(self):
        # nur über nginx /api/discover/ (dort Basic-Auth), nginx setzt den geheimen Schlüssel
        k = CONF.get("discover_key") or ""
        return bool(CONF.get("discover") and k) and hmac.compare_digest(
            self.headers.get("X-Discover-Key", "").encode(), k.encode())

    def do_POST(self):
        if not self.csrf_ok():
            return self.send(403, {"error": "Anfrage abgelehnt"})
        p, b = self.path.split("?")[0], self.body()
        if b is None:
            return self.send(400, {"error": "ungültig"})
        if p == "/api/login":
            ok = (hmac.compare_digest(str(b.get("user", "")).encode(), CONF["user"].encode())
                  & hmac.compare_digest(str(b.get("pass", "")).encode(), CONF["pass"].encode()))
            if not ok:
                with lock: fails["n"] += 1
                time.sleep(min(2 * fails["n"], 10))
                return self.send(401, {"error": "Benutzer oder Passwort falsch"})
            fails["n"] = 0
            t = secrets.token_urlsafe(32)
            with lock:
                sessions[tok_hash(t)] = time.time() + TTL
                save_sessions(force=True)
            return self.send(200, {"token": t, "ttl": TTL})
        if p == "/api/discover/add":   # eigener Login (nginx Basic-Auth), nicht der App-Admin
            if not self.discover_ok():
                return self.send(404, {"error": "unbekannt"})
            title = str(b.get("title") or b.get("term") or "").strip()[:300]
            tid = str(b.get("tpdb_id") or "").strip()
            if not re.fullmatch(r"[0-9A-Za-z-]{0,64}", tid):
                return self.send(400, {"error": "ungültig"})
            if not title and not tid:
                return self.send(400, {"error": "kein Titel"})
            return self.send(*whisparr_add(tid, title, "scenes" if b.get("kind") == "scenes" else "movies"))
        if p == "/api/discover/fav":
            if not self.discover_ok():
                return self.send(404, {"error": "unbekannt"})
            fid = str(b.get("id") or "").strip()
            if not re.fullmatch(r"[0-9A-Za-z-]{1,64}", fid):
                return self.send(400, {"error": "ungültig"})
            return self.send(200, {"favs": disc_fav_set(fid, b.get("name") or "", bool(b.get("on")))})
        if not self.authed():
            return self.send(401, {"error": "Anmeldung erforderlich"})
        if p == "/api/logout":
            with lock:
                sessions.pop(tok_hash(self.headers.get("X-Auth-Token", "")), None)
                save_sessions(force=True)
            return self.send(200, {"ok": True})
        if p == "/api/dns/zones":
            try:
                return self.send(*dns_zones(str(b.get("provider", "")), b.get("creds") or {}))
            except urllib.error.HTTPError as e:
                return self.send(400, {"error": f"Anbieter antwortet mit HTTP {e.code} – Token prüfen"})
            except Exception as e:
                return self.send(400, {"error": f"Anbieter nicht erreichbar: {e}"[:200]})
        if p in ("/api/settings", "/api/settings/restore"):
            if job_state()["running"]:
                return self.send(409, {"error": "Es läuft gerade eine Aktion – bitte warten."})
            if p == "/api/settings":
                vals = b.get("values")
                if not isinstance(vals, dict):
                    return self.send(400, {"error": "ungültig"})
                code, r, action = settings_save(vals)
            else:
                (code, r), action = settings_restore(str(b.get("id", ""))), "update"
            if code == 200 and b.get("apply"):
                jc, jr = start_job(action)
                r["job"] = action if jc == 200 else None
                if jc != 200:
                    r["error"] = jr.get("error")
            return self.send(code, r)
        if p == "/api/run":
            a = b.get("action")
            if a == "update-ct":
                c = b.get("container")
                if c not in CONF["containers"] + ["mediastack-agent"]:
                    return self.send(400, {"error": "unbekannter Container"})
                r = start_job(a, c)
                if r[0] == 200:
                    images["t"] = 0      # nach dem Lauf neu prüfen
                return self.send(*r)
            if a == "infinidysk-version":
                v = str(b.get("version", ""))
                if not ND_TAG_RE.match(v):
                    return self.send(400, {"error": "ungültige Version"})
                if nd_state().get("image_fixed"):
                    return self.send(409, {"error": "IMG_INFINIDYSK2 ist in der mediastack.conf fest gesetzt"})
                if CONF.get("nd_ver", 1) != 2:
                    return self.send(409, {"error": "Die Versionsauswahl gibt es nur für InfiniDysk 2.x"})
                r = start_job(a, v)
                if r[0] == 200:
                    images["t"] = 0
                return self.send(*r)
            if a not in ACTIONS:
                return self.send(400, {"error": "unbekannte Aktion"})
            r = start_job(a)
            if a in ("full-update", "self-update") and r[0] == 200:
                images["t"] = 0          # nach dem Lauf neu prüfen
            return self.send(*r)
        if p == "/api/restart":
            c = b.get("container")
            if c == "plex-watchlist":
                wl_now.set()
                return self.send(200, {"ok": True})
            if c == "mediastack-agent":
                # sich selbst neu starten: erst antworten, dann über die Docker-API
                threading.Timer(1.0, lambda: docker("POST", "/containers/mediastack-agent/restart?t=5")).start()
                return self.send(200, {"ok": True, "self": True})
            if c not in CONF["containers"]:
                return self.send(400, {"error": "unbekannter Container"})
            if c == "mediastack-backdrops":    # kein Neustart: Lauf außerhalb des Zeitfensters anstoßen
                st, ex = docker("POST", f"/containers/{c}/exec",
                                {"Cmd": ["touch", "/state/backdrops.run-now"], "AttachStdout": False, "AttachStderr": False})
                if st == 201 and isinstance(ex, dict):
                    st, r = docker("POST", f"/exec/{ex['Id']}/start", {"Detach": True})
                    if st in (200, 204):
                        return self.send(200, {"ok": True})
                return self.send(500, {"error": "Lauf konnte nicht gestartet werden"})
            st, r = docker("POST", f"/containers/{c}/restart?t=30")
            return self.send(200, {"ok": True}) if st == 204 else self.send(500, {"error": str(r)})
        self.send(404, {"error": "unbekannt"})


threading.Thread(target=image_loop, daemon=True).start()
threading.Thread(target=wl_loop, daemon=True).start()
ThreadingHTTPServer(("0.0.0.0", 8091), H).serve_forever()
PYAGENT
  local cts=() c dkey=""
  for c in "${CONTAINERS[@]}"; do [[ $c == mediastack-agent ]] || cts+=("$c"); done
  if [[ $WHISPARR_DISCOVER == true && $WHISPARR_ENABLED == true ]]; then
    [[ -s $STATE_DIR/discover.key ]] || { openssl rand -hex 32 > "$STATE_DIR/discover.key"; chmod 600 "$STATE_DIR/discover.key"; }
    dkey=$(tr -cd '0-9a-f' < "$STATE_DIR/discover.key")
  fi
  jq -n --arg u "$ADMIN_USER" --arg p "$ADMIN_PASS" --arg st "$AGENT_STATE" --arg self "$SELF" \
        --arg dir "$SCRIPT_DIR" --arg name "$(basename "$SELF")" --arg repo "$REPO_RAW" --arg img "$IMG_JOB" --arg tz "$TZ" --arg ght "${GITHUB_TOKEN:-}" \
        --arg gu "${GOTIFY_URL:-}" --arg gt "${GOTIFY_TOKEN:-}" --argjson gp "${GOTIFY_PRIORITY:-5}" \
        --arg tpdb "${TPDB_TOKEN:-}" --arg dk "$dkey" --arg wu "http://$SERVER_IP:$P_WHISPARR" \
        --arg wk "$(sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$APPDATA/whisparr/config.xml" 2>/dev/null)" \
        --argjson disc "$([[ $WHISPARR_DISCOVER == true && $WHISPARR_ENABLED == true ]] && echo true || echo false)" \
        --arg ptok "$([[ $PLEX_ENABLED == true ]] && plex_token)" --arg su "http://$SERVER_IP:$P_SEERR" \
        --arg sk "$(jq -r '.main.apiKey // empty' "$APPDATA/seerr/settings.json" 2>/dev/null || true)" \
        --argjson wlon "$([[ $PLEX_WATCHLIST == true && $PLEX_ENABLED == true ]] && echo true || echo false)" \
        --arg pru "http://$SERVER_IP:$P_PROWLARR" --arg prk "$(sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$APPDATA/prowlarr/config.xml" 2>/dev/null)" \
        --arg stiers "${SEARCH_TIERS:-}" \
        --argjson ndv "$(nd_ver)" --argjson px "$(proxy_active && jq -nc --arg d "$PROXY_DOMAIN" --arg c "$PROXY_CHALLENGE" --arg pv "$PROXY_DNS_PROVIDER" \
            --arg ip "${PROXY_IP:-$SERVER_IP}" '{domain:$d, challenge:$c, provider:$pv, ip:$ip}' || echo null)" \
        --args '{proxy:$px, user:$u, pass:$p, state:$st, self:$self, script_dir:$dir, script_name:$name,
                 repo_raw:$repo, github_token:$ght, gotify_url:$gu, gotify_token:$gt, gotify_priority:$gp, nd_ver:$ndv, job_image:$img, tz:$tz, tpdb_token:$tpdb, whisparr_url:$wu, whisparr_key:$wk, discover:$disc, discover_key:$dk, watchlist:$wlon, plex_token:$ptok, seerr_url:$su, seerr_key:$sk, prowlarr_url:$pru, prowlarr_key:$prk, search_tiers:$stiers, containers:$ARGS.positional}' "${cts[@]}" \
     > "$AGENT_APP/agent.json.tmp" && chmod 600 "$AGENT_APP/agent.json.tmp" \
     && mv -f "$AGENT_APP/agent.json.tmp" "$AGENT_APP/agent.json"
  # Einstellungsseite: Schema, DNS-Anbieter, gesperrte Schlüssel, aktuelle Werte
  cat > "$AGENT_APP/settings-schema.json" <<'SCHEMA'
[
 {
  "key": "TZ",
  "group": "Allgemein",
  "label": "Zeitzone",
  "type": "tz",
  "help": "z. B. Europe/Berlin",
  "effect": "alle Container werden neu angelegt"
 },
 {
  "key": "LANG_CODE",
  "group": "Allgemein",
  "label": "Sprache",
  "type": "lang",
  "help": "z. B. de – Metadaten-Sprache",
  "effect": "Mediaserver-Einstellungen"
 },
 {
  "key": "COUNTRY_CODE",
  "group": "Allgemein",
  "label": "Land",
  "type": "country",
  "help": "z. B. DE",
  "effect": "Mediaserver-Einstellungen"
 },
 {
  "key": "CAT_MOVIES",
  "group": "Allgemein",
  "label": "Kategorie Filme",
  "type": "text",
  "help": "Download-Kategorie in InfiniDysk",
  "effect": "Radarr/InfiniDysk"
 },
 {
  "key": "CAT_TV",
  "group": "Allgemein",
  "label": "Kategorie Serien",
  "type": "text",
  "help": "",
  "effect": "Sonarr/InfiniDysk"
 },
 {
  "key": "MEDIASERVER",
  "group": "Mediaserver",
  "label": "Mediaserver",
  "type": "select",
  "options": [
   "jellyfin",
   "emby"
  ],
  "warn": "Ein Wechsel entfernt den bisherigen Server-Container (Daten bleiben) und richtet Seerr NEU ein – Anfragen und Seerr-Benutzer gehen verloren.",
  "effect": "Mediaserver-Wechsel, Seerr wird zurückgesetzt"
 },
 {
  "key": "MEDIASERVER_HOST_NET",
  "group": "Mediaserver",
  "label": "Host-Netzwerk",
  "type": "bool",
  "help": "Auto-Erkennung der Apps im LAN, DLNA",
  "effect": "Mediaserver wird neu angelegt"
 },
 {
  "key": "PLEX_ENABLED",
  "group": "Mediaserver",
  "label": "Plex zusätzlich",
  "type": "bool",
  "help": "Plex neben Emby/Jellyfin mit Filme, Serien, Musik (ohne Adult). Analysen, die ganze Dateien lesen, werden abgeschaltet.",
  "effect": "Plex-Container + Bibliotheken"
 },
 {
  "key": "PLEX_CLAIM",
  "group": "Mediaserver",
  "label": "… Plex Claim-Token",
  "type": "secret",
  "help": "nur für die erste Anmeldung: plex.tv/claim – 4 Minuten gültig, also direkt vor dem Speichern holen",
  "effect": "Plex wird angemeldet"
 },
 {
  "key": "PLEX_WATCHLIST",
  "group": "Mediaserver",
  "label": "… Plex-Watchlist → Seerr",
  "type": "bool",
  "help": "Was du in Plex auf deine Watchlist setzt, wird alle 2 Minuten in Seerr angefragt und automatisch freigegeben (Serien mit allen Staffeln). Braucht ein angemeldetes Plex.",
  "effect": "Dashboard-Agent wird neu gestartet"
 },
 {
  "key": "JELLYFIN_HWACCEL",
  "group": "Mediaserver",
  "label": "Hardware-Beschleunigung",
  "type": "select",
  "options": [
   "auto",
   "none",
   "qsv",
   "vaapi",
   "nvenc"
  ],
  "help": "Emby: Transcoding nur mit Premiere",
  "effect": "Mediaserver wird neu angelegt"
 },
 {
  "key": "RECYCLARR_ENABLED",
  "group": "Qualität & TRaSH",
  "label": "TRaSH-Profile per Recyclarr",
  "type": "bool",
  "effect": "Recyclarr gleicht ab"
 },
 {
  "key": "TRASH_PROFILES",
  "group": "Qualität & TRaSH",
  "label": "Profile",
  "type": "multi",
  "options": [
   "german-hd-bluray-web",
   "german-hd-remux-web",
   "german-uhd-bluray-web",
   "german-uhd-bluray-web-alternative",
   "german-uhd-remux-web",
   "german-anime-hd-bluray-web"
  ],
  "help": "das erste ist das Haupt-Profil",
  "effect": "Recyclarr gleicht ab"
 },
 {
  "key": "TRASH_ANY_GERMAN",
  "group": "Qualität & TRaSH",
  "label": "Profil „[German] Any“",
  "type": "bool",
  "effect": "Recyclarr gleicht ab"
 },
 {
  "key": "TRASH_GERMAN_ONLY",
  "group": "Qualität & TRaSH",
  "label": "Nur deutsche Releases",
  "type": "bool",
  "help": "Englisch/MULTi ohne Deutsch werden abgelehnt",
  "effect": "Recyclarr gleicht ab"
 },
 {
  "key": "GERMAN_ONLY_MIN_SCORE",
  "group": "Qualität & TRaSH",
  "label": "Mindestpunktzahl dafür",
  "type": "int",
  "min": 0,
  "max": 100000,
  "effect": "Recyclarr gleicht ab"
 },
 {
  "key": "SEERR_USE_TRASH_PROFILE",
  "group": "Qualität & TRaSH",
  "label": "Seerr nutzt TRaSH-Profil",
  "type": "bool",
  "effect": "Seerr-Einstellungen"
 },
 {
  "key": "SEERR_PROFILE",
  "group": "Qualität & TRaSH",
  "label": "Standard-Profil in Seerr",
  "type": "label",
  "help": "z. B. [German] HD Bluray + WEB",
  "effect": "Seerr-Einstellungen"
 },
 {
  "key": "RECYCLARR_SCHEDULE",
  "group": "Qualität & TRaSH",
  "label": "Abgleich-Zeitplan",
  "type": "cron",
  "help": "Cron-Syntax oder @daily/@weekly",
  "effect": "Recyclarr wird neu angelegt"
 },
 {
  "key": "RCLONE_CACHE_SIZE",
  "group": "rclone & InfiniDysk",
  "label": "Cache-Größe",
  "type": "size",
  "help": "z. B. 50G",
  "effect": "rclone wird neu eingehängt"
 },
 {
  "key": "RCLONE_CACHE_MAX_AGE",
  "group": "rclone & InfiniDysk",
  "label": "Cache-Alter",
  "type": "duration",
  "help": "z. B. 1w, 48h",
  "effect": "rclone wird neu eingehängt"
 },
 {
  "key": "RCLONE_READ_AHEAD",
  "group": "rclone & InfiniDysk",
  "label": "Read-Ahead",
  "type": "size",
  "help": "z. B. 512M",
  "effect": "rclone wird neu eingehängt"
 },
 {
  "key": "RCLONE_RC",
  "group": "rclone & InfiniDysk",
  "label": "Remote Control",
  "type": "bool",
  "effect": "rclone neu eingehängt, InfiniDysk neu angelegt"
 },
 {
  "key": "RC_USER",
  "group": "rclone & InfiniDysk",
  "label": "RC-Benutzer",
  "type": "text",
  "help": "leer = rclone",
  "effect": "rclone neu eingehängt"
 },
 {
  "key": "RC_PASS",
  "group": "rclone & InfiniDysk",
  "label": "RC-Passwort",
  "type": "secret",
  "help": "leer lassen = unverändert",
  "effect": "rclone neu eingehängt"
 },
 {
  "key": "INFINIDYSK_ARR",
  "group": "rclone & InfiniDysk",
  "label": "Arr-Anbindung, Reparatur, Queue-Regeln",
  "type": "bool",
  "effect": "InfiniDysk wird neu angelegt"
 },
 {
  "key": "INFINIDYSK_AUTO_UPDATE",
  "group": "rclone & InfiniDysk",
  "label": "InfiniDysk 2.x bei Full-Update aktualisieren",
  "type": "bool",
  "help": "Full-Update lädt die gewählte Version (z. B. latest, nightly) neu und testet sie, mit Rollback. Aus = nur über System → InfiniDysk-Version",
  "effect": "beim nächsten Full-Update"
 },
 {
  "key": "NZBHYDRA_ENABLED",
  "group": "Add-ons",
  "label": "NZBHydra2",
  "type": "bool",
  "help": "Indexer automatisch aus Prowlarr",
  "effect": "Container wird angelegt/entfernt"
 },
 {
  "key": "NZBHYDRA_VERSION",
  "group": "Erweitert",
  "label": "NZBHydra2-Version",
  "type": "hydraver",
  "help": "latest oder eine feste Version, z. B. 8.9.0. Startet sie nicht, kommt die bisherige zurück.",
  "warn": "Von 9.x auf 8.x startet Hydra mit leerer Konfiguration (Sicherung bleibt). Alte Versionen haben keine neuen Sicherheitskorrekturen.",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "NEWZNAB_PROXY_ENABLED",
  "group": "Add-ons",
  "label": "Newznab-Proxy",
  "type": "bool",
  "help": "sitzt vor den Indexern, User-Agent für Suche und Download einstellbar (eigene Weboberfläche)",
  "effect": "Container wird angelegt/entfernt"
 },
 {
  "key": "AIOSTREAMS_ENABLED",
  "group": "Add-ons",
  "label": "AIOStreams",
  "type": "bool",
  "help": "Streams für Stremio / AIOStreams-App",
  "effect": "Container wird angelegt/entfernt"
 },
 {
  "key": "TORBOX_API_KEY",
  "group": "Add-ons",
  "label": "TorBox API-Key",
  "type": "secret",
  "help": "aktiviert in AIOStreams den Dienst TorBox und das Addon TorrentsDB (leer lassen = unverändert/aus). Kein P2P über deine IP.",
  "effect": "AIOStreams-Konfiguration"
 },
 {
  "key": "WHISPARR_DISCOVER",
  "group": "Add-ons",
  "label": "Whisparr entdecken",
  "type": "bool",
  "help": "Dashboard-Bereich mit TPDB-Suche, Neu, Studios, Darstellern, Kategorien und Knopf „Zu Whisparr“. Nur mit Whisparr, eigener Login.",
  "effect": "Dashboard wird neu geschrieben"
 },
 {
  "key": "TPDB_TOKEN",
  "group": "Add-ons",
  "label": "… ThePornDB API-Token",
  "type": "secret",
  "help": "kostenlos: theporndb.net → Konto → API Tokens (Whisparr selbst braucht keinen)",
  "effect": "Dashboard wird neu geschrieben"
 },
 {
  "key": "DISCOVER_USER",
  "group": "Add-ons",
  "label": "… Login Benutzer",
  "type": "text",
  "effect": "Dashboard wird neu geschrieben"
 },
 {
  "key": "DISCOVER_PASS",
  "group": "Add-ons",
  "label": "… Login Passwort",
  "type": "secret",
  "effect": "Dashboard wird neu geschrieben"
 },
 {
  "key": "LIDARR_ENABLED",
  "group": "Add-ons",
  "label": "Lidarr (Musik)",
  "type": "bool",
  "help": "Musik über InfiniDysk (Kategorie „music“), Ablage in /data/media/music, Bibliothek „Musik“ in den Mediaservern",
  "effect": "Lidarr-Container, Prowlarr, Bibliotheken"
 },
 {
  "key": "SMB_SHARES",
  "group": "SMB-Freigaben",
  "label": "Freigaben",
  "type": "shares",
  "help": "Externe SMB-Freigaben (nur lesend). Jede wird je Medientyp in Emby/Jellyfin und Plex eingetragen. Passwort leer = unverändert.",
  "effect": "Freigaben werden eingehängt, Bibliotheken angepasst"
 },
 {
  "key": "SEARCH_WRAPPER",
  "group": "Such-Wrapper",
  "label": "Such-Wrapper",
  "type": "bool",
  "help": "Sitzt zwischen Radarr/Sonarr/Lidarr/Whisparr und Prowlarr: Indexer-Stufen, deutsche Titel und Umlaute, Whisparr-Suche. Spricht nur mit Prowlarr, nie mit den Indexern.",
  "effect": "Container + Prowlarr-Einträge der Apps"
 },
 {
  "key": "SEARCH_TIERS",
  "group": "Such-Wrapper",
  "label": "Indexer-Stufen",
  "type": "tiers",
  "help": "Stufe 1 wird immer zuerst gefragt, ihr RSS läuft normal. Stufe 2/3 nur, wenn die Stufe davor nichts liefert; ihr RSS höchstens alle 6 Stunden. Ohne Indexer auf Stufe 1 sind die Stufen aus. Wiederholte Suchen und Suchen ohne Grab gehen an alle.",
  "effect": "Such-Wrapper wird neu gestartet"
 },
 {
  "key": "THEME_MUSIC",
  "group": "Add-ons",
  "label": "Theme-Musik",
  "type": "bool",
  "effect": "Container wird angelegt/entfernt"
 },
 {
  "key": "THEME_SERIES",
  "group": "Add-ons",
  "label": "… für Serien",
  "type": "bool",
  "effect": "Theme-Job"
 },
 {
  "key": "THEME_MOVIES",
  "group": "Add-ons",
  "label": "… für Filme (YouTube)",
  "type": "bool",
  "effect": "Theme-Job"
 },
 {
  "key": "THEME_LOUDNESS",
  "group": "Add-ons",
  "label": "Theme-Lautheit (LUFS)",
  "type": "loudness",
  "help": "z. B. -20, off = unverändert",
  "effect": "Themes werden neu angeglichen"
 },
 {
  "key": "THEME_VIDEOS",
  "group": "Add-ons",
  "label": "Theme-Videos",
  "type": "bool",
  "help": "kurze Hintergrund-Videos aus Filmen und Serien (Detailseite)",
  "effect": "Container wird angelegt/entfernt"
 },
 {
  "key": "THEME_VIDEOS_PER_NIGHT",
  "group": "Add-ons",
  "label": "… Titel pro Nacht",
  "type": "int", "min": 1, "max": 500,
  "effect": "Theme-Video-Job"
 },
 {
  "key": "THEME_VIDEOS_WINDOW",
  "group": "Add-ons",
  "label": "… Zeitfenster",
  "type": "window",
  "help": "z. B. 02:00-05:30",
  "effect": "Theme-Video-Job"
 },
 {
  "key": "PROXY_ENABLED",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "Proxy aktiv",
  "type": "bool",
  "help": "Traefik mit Wildcard-Zertifikat per DNS-01",
  "effect": "Proxy wird angelegt/entfernt"
 },
 {
  "key": "PROXY_CHALLENGE",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "Zertifikat über",
  "type": "select",
  "options": [
   "dns",
   "tls"
  ],
  "optlabels": {
   "dns": "DNS-01 – Wildcard, keine Portfreigabe (empfohlen)",
   "tls": "TLS-ALPN-01 – Port 443 muss aus dem Internet zum Proxy weitergeleitet sein"
  },
  "help": "Die Dienste bleiben in beiden Fällen nur aus dem LAN erreichbar",
  "effect": "Proxy wird neu angelegt"
 },
 {
  "key": "PROXY_DNS_PROVIDER",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "DNS-Anbieter",
  "type": "provider",
  "help": "bei TLS-ALPN-01 nur für automatische A-Records nötig",
  "effect": "Proxy wird neu angelegt"
 },
 {
  "key": "PROXY_DNS_CREDS",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "Zugangsdaten",
  "type": "creds",
  "help": "leere Felder = unverändert",
  "effect": "Proxy wird neu angelegt"
 },
 {
  "key": "PROXY_DOMAIN",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "Stamm-Domain",
  "type": "zone",
  "help": "z. B. example.de oder media.example.de – das Dashboard bekommt sie selbst, die Dienste Subdomains",
  "effect": "Proxy, Dashboard-Links"
 },
 {
  "key": "PROXY_SUBDOMAINS",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "Subdomains",
  "type": "subdomains",
  "help": "„@“ = Stamm-Domain selbst; Haken aus = nicht über den Proxy",
  "effect": "Proxy, DNS-Einträge, Dashboard-Links"
 },
 {
  "key": "PROXY_IP",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "Eigene LAN-IP",
  "type": "ip",
  "help": "Unraid: Pflicht (Netz br0). Debian: leer = Ports 80/443",
  "effect": "Proxy wird neu angelegt"
 },
 {
  "key": "PROXY_NETWORK",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "Docker-Netz für die IP",
  "type": "text",
  "help": "leer = br0 (Unraid)",
  "effect": "Proxy wird neu angelegt"
 },
 {
  "key": "PROXY_ACME_EMAIL",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "E-Mail für Let’s Encrypt",
  "type": "email",
  "help": "optional",
  "effect": "Proxy wird neu angelegt"
 },
 {
  "key": "PROXY_DNS_RESOLVERS",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "DNS-Resolver für DNS-01",
  "type": "resolvers",
  "help": "leer = DNS deines Netzes und feste Wartezeit (siehe unten) (wenn die Firewall DNS ins Internet blockt). Sonst z. B. 1.1.1.1:53,9.9.9.9:53 – Traefik prüft dann, ob der Eintrag sichtbar ist",
  "effect": "Proxy wird neu angelegt"
 },
 {
  "key": "PROXY_DNS_WAIT",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "DNS-01 Wartezeit (Sekunden)",
  "type": "int", "min": 30, "max": 900,
  "help": "nur ohne DNS-Resolver: so lange wartet Traefik nach dem Anlegen des TXT-Eintrags. deSEC braucht teils mehrere Minuten, bis alle Nameserver ihn kennen",
  "effect": "Proxy wird neu angelegt"
 },
 {
  "key": "PROXY_DNS_RECORDS",
  "group": "Proxy (HTTPS, nur LAN)",
  "label": "A-Records automatisch anlegen",
  "type": "bool",
  "help": "nur deSEC und Cloudflare; Router: DNS-Rebind-Schutz beachten",
  "effect": "DNS-Einträge"
 },
 {
  "key": "GOTIFY_URL",
  "group": "Benachrichtigungen",
  "label": "Gotify-URL",
  "type": "url",
  "help": "leer = aus",
  "effect": "Agent, Radarr/Sonarr"
 },
 {
  "key": "GOTIFY_TOKEN",
  "group": "Benachrichtigungen",
  "label": "Gotify-App-Token",
  "type": "secret",
  "help": "leer lassen = unverändert",
  "effect": "Agent, Radarr/Sonarr"
 },
 {
  "key": "GOTIFY_PRIORITY",
  "group": "Benachrichtigungen",
  "label": "Priorität",
  "type": "int",
  "min": 0,
  "max": 10,
  "help": "Ausfälle bekommen +3",
  "effect": "Agent"
 },
 {
  "key": "GOTIFY_ARR",
  "group": "Benachrichtigungen",
  "label": "Radarr/Sonarr melden Downloads",
  "type": "bool",
  "effect": "Radarr/Sonarr"
 },
 {
  "key": "WATCHDOG_ENABLED",
  "group": "Watchdog",
  "label": "Watchdog aktiv",
  "type": "bool",
  "help": "Mount, Container, Arr-Health alle 5 Min.",
  "effect": "Zeitplan"
 },
 {
  "key": "WATCHDOG_IGNORE",
  "group": "Watchdog",
  "label": "Ignorierte Container",
  "type": "words",
  "help": "mit Leerzeichen getrennt",
  "effect": "Watchdog"
 },
 {
  "key": "P_DASHBOARD",
  "group": "Erweitert",
  "label": "Port Dashboard",
  "type": "port",
  "warn": "Das Dashboard ist danach unter dem neuen Port erreichbar.",
  "effect": "Dashboard wird neu angelegt"
 },
 {
  "key": "P_SEERR",
  "group": "Erweitert",
  "label": "Port Seerr",
  "type": "port",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "P_JELLYFIN",
  "group": "Erweitert",
  "label": "Port Mediaserver",
  "type": "port",
  "help": "Host-Netzwerk nur mit 8096",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "P_RADARR",
  "group": "Erweitert",
  "label": "Port Radarr",
  "type": "port",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "P_SONARR",
  "group": "Erweitert",
  "label": "Port Sonarr",
  "type": "port",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "P_PROWLARR",
  "group": "Erweitert",
  "label": "Port Prowlarr",
  "type": "port",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "P_INFINIDYSK",
  "group": "Erweitert",
  "label": "Port InfiniDysk",
  "type": "port",
  "effect": "InfiniDysk neu, rclone neu eingehängt"
 },
 {
  "key": "P_NZBHYDRA",
  "group": "Erweitert",
  "label": "Port NZBHydra2",
  "type": "port",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "P_NEWZNAB_PROXY",
  "group": "Erweitert",
  "label": "Port Newznab-Proxy",
  "type": "port",
  "help": "danach die Adressen in Prowlarr anpassen",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "P_AIOSTREAMS",
  "group": "Erweitert",
  "label": "Port AIOStreams",
  "type": "port",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "JELLYFIN_EXTRA_VOLUMES",
  "group": "Erweitert",
  "label": "Zusätzliche Volumes Mediaserver",
  "type": "volumes",
  "help": "je Zeile host:container[:ro]",
  "effect": "Mediaserver wird neu angelegt"
 },
 {
  "key": "RADARR_EXTRA_VOLUMES",
  "group": "Erweitert",
  "label": "Zusätzliche Volumes Radarr",
  "type": "volumes",
  "help": "je Zeile host:container[:ro]",
  "effect": "Radarr wird neu angelegt"
 },
 {
  "key": "SONARR_EXTRA_VOLUMES",
  "group": "Erweitert",
  "label": "Zusätzliche Volumes Sonarr",
  "type": "volumes",
  "help": "je Zeile host:container[:ro]",
  "effect": "Sonarr wird neu angelegt"
 },
 {
  "key": "IMG_INFINIDYSK",
  "group": "Erweitert",
  "label": "Image InfiniDysk",
  "type": "image",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "IMG_JELLYFIN",
  "group": "Erweitert",
  "label": "Image Jellyfin",
  "type": "image",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "IMG_EMBY",
  "group": "Erweitert",
  "label": "Image Emby",
  "type": "image",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "IMG_SEERR",
  "group": "Erweitert",
  "label": "Image Seerr",
  "type": "image",
  "effect": "Container wird neu angelegt"
 },
 {
  "key": "GITHUB_TOKEN",
  "group": "Erweitert",
  "label": "GitHub-Token (privates Repo)",
  "type": "secret",
  "help": "leer lassen = unverändert",
  "effect": "Self-Update/Versionscheck"
 }
]
SCHEMA
  cat > "$AGENT_APP/dns-providers.json" <<'PROVIDERS'
[
 {"id":"desec","name":"deSEC","zones":true,"records":true,"guide":"desec.io → Token Management → neuen Token anlegen (Rechte auf die Domain)",
  "vars":[{"var":"DESEC_TOKEN","label":"API-Token"}]},
 {"id":"cloudflare","name":"Cloudflare","zones":true,"records":true,"guide":"Cloudflare → Profil → API-Tokens → Vorlage „Zone-DNS bearbeiten“",
  "vars":[{"var":"CF_DNS_API_TOKEN","label":"API-Token"}]},
 {"id":"hetzner","name":"Hetzner","guide":"Hetzner Console → Projekt → Sicherheit → API-Tokens (Lesen & Schreiben). Ältere Traefik: HETZNER_API_KEY aus dns.hetzner.com",
  "vars":[{"var":"HETZNER_API_TOKEN","label":"API-Token"}]},
 {"id":"ionos","name":"IONOS","guide":"developer.hosting.ionos.de → API-Key erzeugen; Format Präfix.Geheimnis",
  "vars":[{"var":"IONOS_API_KEY","label":"API-Key (präfix.geheimnis)"}]},
 {"id":"netcup","name":"netcup","guide":"netcup CCP → Stammdaten → API: API-Key und API-Passwort erzeugen",
  "vars":[{"var":"NETCUP_CUSTOMER_NUMBER","label":"Kundennummer"},{"var":"NETCUP_API_KEY","label":"API-Key"},{"var":"NETCUP_API_PASSWORD","label":"API-Passwort"}]},
 {"id":"pdns","name":"PowerDNS","guide":"Eigener PowerDNS: API in pdns.conf aktivieren (api=yes, api-key=…)",
  "vars":[{"var":"PDNS_API_URL","label":"API-URL (z. B. http://pdns:8081)"},{"var":"PDNS_API_KEY","label":"API-Key"}]},
 {"id":"allinkl","name":"ALL-INKL","guide":"KAS-Login (Benutzer und Passwort des KAS)",
  "vars":[{"var":"ALL_INKL_LOGIN","label":"KAS-Login"},{"var":"ALL_INKL_PASSWORD","label":"KAS-Passwort"}]},
 {"id":"inwx","name":"INWX","guide":"INWX-Zugang; bei aktivierter 2FA zusätzlich INWX_SHARED_SECRET über „Anderer“",
  "vars":[{"var":"INWX_USERNAME","label":"Benutzername"},{"var":"INWX_PASSWORD","label":"Passwort"}]},
 {"id":"ipv64","name":"IPv64","guide":"ipv64.net → Konto → API-Key",
  "vars":[{"var":"IPV64_API_KEY","label":"API-Key"}]},
 {"id":"duckdns","name":"Duck DNS","guide":"duckdns.org → Token oben auf der Seite",
  "vars":[{"var":"DUCKDNS_TOKEN","label":"Token"}]},
 {"id":"dynu","name":"Dynu","guide":"dynu.com → Control Panel → API Credentials",
  "vars":[{"var":"DYNU_API_KEY","label":"API-Key"}]},
 {"id":"gandiv5","name":"Gandi","guide":"Gandi → Konto → Sicherheit → Persönliches Zugriffstoken (Domains: DNS verwalten)",
  "vars":[{"var":"GANDIV5_PERSONAL_ACCESS_TOKEN","label":"Persönliches Zugriffstoken"}]},
 {"id":"ovh","name":"OVH","guide":"api.ovh.com/createToken – Endpunkt z. B. ovh-eu",
  "vars":[{"var":"OVH_ENDPOINT","label":"Endpunkt (z. B. ovh-eu)"},{"var":"OVH_APPLICATION_KEY","label":"Application Key"},{"var":"OVH_APPLICATION_SECRET","label":"Application Secret"},{"var":"OVH_CONSUMER_KEY","label":"Consumer Key"}]},
 {"id":"route53","name":"Amazon Route 53","guide":"IAM-Benutzer mit Route-53-Rechten",
  "vars":[{"var":"AWS_ACCESS_KEY_ID","label":"Access Key ID"},{"var":"AWS_SECRET_ACCESS_KEY","label":"Secret Access Key"},{"var":"AWS_REGION","label":"Region (z. B. eu-central-1)"}]},
 {"id":"digitalocean","name":"DigitalOcean","guide":"DigitalOcean → API → Tokens (Schreibrecht)",
  "vars":[{"var":"DO_AUTH_TOKEN","label":"API-Token"}]},
 {"id":"porkbun","name":"Porkbun","guide":"porkbun.com → Account → API Access; API-Zugriff je Domain einschalten",
  "vars":[{"var":"PORKBUN_API_KEY","label":"API-Key"},{"var":"PORKBUN_SECRET_API_KEY","label":"Secret API-Key"}]},
 {"id":"namecheap","name":"Namecheap","guide":"Profil → Tools → API Access; IP des Servers freischalten",
  "vars":[{"var":"NAMECHEAP_API_USER","label":"API-Benutzer"},{"var":"NAMECHEAP_API_KEY","label":"API-Key"}]}
]
PROVIDERS
  local _vals='{}' _k _v _locked=("${CONF_LOCKED[@]}")
  [[ -n $MS_FROM_CONF ]] && _locked+=(MEDIASERVER)
  for _k in "${SETTINGS_KEYS[@]}"; do
    if [[ " ${SETTINGS_ARRAYS[*]} " == *" $_k "* ]]; then
      local -n _arr=$_k; _v=$(IFS='|'; echo "${_arr[*]}"); unset -n _arr
    else _v=${!_k:-}; fi
    case $_k in
      DESEC_TOKEN|GOTIFY_TOKEN|RC_PASS|GITHUB_TOKEN|TORBOX_API_KEY|TPDB_TOKEN|DISCOVER_PASS|PLEX_CLAIM)
        _vals=$(jq --arg k "$_k" --argjson s "$([[ -n $_v ]] && echo true || echo false)" '.[$k] = {set: $s}' <<<"$_vals") ;;
      PROXY_DNS_CREDS)
        _vals=$(jq --arg k "$_k" --arg v "$_v" '.[$k] = {set: ($v != ""), keys: [$v | split(";")[] | select(. != "") | split("=")[0]]}' <<<"$_vals") ;;
      SMB_SHARES)
        _vals=$(jq --arg k "$_k" --argjson s "$(smb_list)" '.[$k] = [$s[] | {name, type, host, share, path: (.path // ""),
                  user: (.user // ""), pass_set: ((.pass // "") != "")}]' <<<"$_vals") ;;
      *) _vals=$(jq --arg k "$_k" --arg v "$_v" '.[$k] = $v' <<<"$_vals") ;;
    esac
  done
  _vals=$(jq --arg v "$MS_CT" '.MEDIASERVER = $v' <<<"$_vals")
  jq -n --argjson vals "$_vals" --slurpfile f "$AGENT_APP/settings-schema.json" \
        --slurpfile pv "$AGENT_APP/dns-providers.json" --arg plat "$PLATFORM" --args \
     '{locked: $ARGS.positional, values: $vals, platform: $plat, fields: $f[0], providers: $pv[0]}' \
     "${_locked[@]}" > "$AGENT_APP/settings-meta.json"
  chmod 600 "$AGENT_APP/settings-meta.json"

  # nginx: statische Seite + /api/ an den Agent – nur private Adressen.
  # Proxys werden abgelehnt, außer den in DASHBOARD_TRUSTED_PROXY genannten:
  # deren X-Forwarded-For liefert die echte Client-IP (muss ebenfalls privat sein).
  local ip realip="" trust="" allow="" _tp=$DASHBOARD_TRUSTED_PROXY
  # eigener Proxy: erreicht das Dashboard über das mediastack-Netz
  if proxy_active; then
    _tp+=" $(docker network inspect mediastack -f '{{(index .IPAM.Config 0).Subnet}}' 2>/dev/null)"
  fi
  for ip in $_tp; do
    [[ $ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$ ]] || { warn "DASHBOARD_TRUSTED_PROXY: '$ip' ist keine IPv4-Adresse – ignoriert"; continue; }
    realip+="set_real_ip_from $ip;"$'\n'; trust+="  $ip 1;"$'\n'
  done
  [[ -n $realip ]] && realip+=$'real_ip_header X-Forwarded-For;\nreal_ip_recursive on;\n'
  # zusätzliche Client-Netze (z. B. Tailscale 100.64.0.0/10) für Knöpfe und iOS-App
  for ip in $DASHBOARD_ALLOW_NETS; do
    [[ $ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$ ]] || { warn "DASHBOARD_ALLOW_NETS: '$ip' ist keine IPv4-Adresse – ignoriert"; continue; }
    allow+="allow $ip; "
  done
  # Whisparr entdecken: eigener Login über Basic-Auth, htpasswd immer vorhanden (für den Mount)
  local disc=""; : > "$STATE_DIR/discover.htpasswd"; chmod 640 "$STATE_DIR/discover.htpasswd" 2>/dev/null || true
  if [[ $WHISPARR_DISCOVER == true && $WHISPARR_ENABLED == true && -n $DISCOVER_USER && -n $DISCOVER_PASS && -n ${TPDB_TOKEN:-} ]]; then
    printf '%s:{SHA}%s\n' "$DISCOVER_USER" "$(printf '%s' "$DISCOVER_PASS" | openssl sha1 -binary | base64)" > "$STATE_DIR/discover.htpasswd"
    chmod 640 "$STATE_DIR/discover.htpasswd"
    chown 101:101 "$STATE_DIR/discover.htpasswd" 2>/dev/null || chmod 644 "$STATE_DIR/discover.htpasswd"  # nginx-Worker (UID 101) muss lesen
    disc="  location = /discover { return 301 /discover/; }
  location /discover/ {
    auth_basic \"Whisparr entdecken\"; auth_basic_user_file /etc/nginx/discover.htpasswd;
    alias /usr/share/nginx/html/discover/; index index.html;
  }
  location /api/discover/ {
    auth_basic \"Whisparr entdecken\"; auth_basic_user_file /etc/nginx/discover.htpasswd;
    allow 127.0.0.0/8; allow 10.0.0.0/8; allow 172.16.0.0/12; allow 192.168.0.0/16; ${allow}deny all;
    resolver 127.0.0.11 valid=10s ipv6=off;
    set \$agent http://mediastack-agent:8091;
    proxy_pass \$agent; proxy_set_header Host \$http_host; proxy_buffering off;
    proxy_set_header X-Discover-Key $dkey;
    proxy_read_timeout 60s; client_max_body_size 64k;
  }"
  fi
  {
    printf '%s' "$realip"
    printf 'geo $realip_remote_addr $ms_trusted {\n  default 0;\n%s}\n' "$trust"
    sed "s|@ALLOW@|$allow|" <<'NGX' | DISC_BLOCK="$disc" awk '/@DISCOVER@/{print ENVIRON["DISC_BLOCK"]; next} {print}'
map "$ms_trusted|$http_x_forwarded_host" $ms_fwdhost { default ""; "~^1\|(?<h>.+)$" $h; }
server {
  listen 80;
  root /usr/share/nginx/html;
  location / { try_files $uri $uri/ =404; }
  location /api/ {
    set $ms_block 0;
    if ($http_x_forwarded_for) { set $ms_block 1; }
    if ($http_forwarded)       { set $ms_block 1; }
    if ($ms_trusted)           { set $ms_block 0; }
    if ($ms_block)             { return 403; }
    allow 127.0.0.0/8; allow 10.0.0.0/8; allow 172.16.0.0/12; allow 192.168.0.0/16; @ALLOW@deny all;
    resolver 127.0.0.11 valid=10s ipv6=off;
    set $agent http://mediastack-agent:8091;
    proxy_pass $agent;
    proxy_set_header Host $http_host;
    proxy_set_header X-Forwarded-Host $ms_fwdhost;
    proxy_buffering off;
    proxy_read_timeout 120s;
    client_max_body_size 32k;
  }
  @DISCOVER@
}
NGX
  } > "$STATE_DIR/dashboard-nginx.conf"
  chmod 600 "$STATE_DIR/dashboard-nginx.conf"   # enthält den Discover-Schlüssel; nginx-Master liest als root
}

start_agent() {
  docker network inspect mediastack >/dev/null 2>&1 || docker network create mediastack >/dev/null
  docker image inspect "$IMG_JOB" >/dev/null 2>&1 || docker pull -q "$IMG_JOB" >/dev/null || warn "Pull fehlgeschlagen: $IMG_JOB"
  # Fingerabdruck von Code + Konfig -> Agent wird bei Änderungen neu angelegt
  local sig; sig=$(cat "$AGENT_APP/agent.py" "$AGENT_APP/agent.json" | md5sum | cut -c1-12)
  run_ct mediastack-agent "" "$ICON/python.png" -- \
    --network mediastack -e "AGENT_SIG=$sig" \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v "$AGENT_STATE:/state" -v "$AGENT_APP:/app:ro" -v "$SCRIPT_DIR:/script:ro" \
    -v "$STATE_DIR/themes:/themes:ro" -v "$PROXY_DIR:/proxy:ro" \
    "$IMG_AGENT" python3 -u /app/agent.py
}

# ---- NZBHydra2: Indexer aus Prowlarr ------------------------------------------
HYDRA_EDIT="$STATE_DIR/hydra-edit.py"
write_hydra_edit() {
  cat > "$HYDRA_EDIT" <<'PYHYDRA'
#!/usr/bin/env python3
# Passt nzbhydra.yml an: API-Key, Login (FORM), Indexer aus Prowlarr ("Prowlarr: ..."-Einträge).
# Eigene, von Hand angelegte Indexer bleiben erhalten.
import json, uuid, yaml

inp = json.load(open("/in/hydra-input.json"))
path = "/c/nzbhydra.yml"
c = yaml.safe_load(open(path)) or {}

c.setdefault("main", {})["apiKey"] = inp["apiKey"]
# NZBs lädt Hydra selbst (über Prowlarr) und reicht sie weiter – AIOStreams sieht nur Hydra
c.setdefault("searching", {})["nzbAccessType"] = "PROXY"

a = c.setdefault("auth", {})
a["authType"] = "FORM"
for k in ("restrictAdmin", "restrictSearch", "restrictStats", "restrictDetailsDl", "restrictIndexerSelection"):
    a[k] = True
# Hydra speichert Benutzernamen verschleiert ("{OBF}…") – unser Admin wird daher
# über eine feste ID erkannt. Erster Lauf mit fester ID: frühere, vom Script
# angelegte Admin-Duplikate (alle mit maySeeAdmin) entfernen.
MS_ID = "6d656469-6173-7461-636b-61646d696e31"
users = a.get("users") or []
if not any(u.get("id") == MS_ID for u in users):
    users = [u for u in users if not u.get("maySeeAdmin")]
users = [u for u in users if u.get("id") != MS_ID]
users.append({"id": MS_ID, "username": inp["user"], "password": "{noop}" + inp["pass"], "maySeeAdmin": True,
              "maySeeDetailsDl": True, "maySeeStats": True, "showIndexerSelection": True})
a["users"] = users

old = {i.get("name"): i for i in (c.get("indexers") or [])}
idx = [i for i in (c.get("indexers") or []) if not str(i.get("name", "")).startswith("Prowlarr: ")]
for d in inp["indexers"]:
    e = old.get(d["name"]) or {}
    e.update({
        "id": e.get("id") or str(uuid.uuid4()),
        "name": d["name"], "host": d["host"], "apiKey": d["apiKey"], "apiPath": None,
        "searchModuleType": "NEWZNAB", "backend": "NEWZNAB", "state": "ENABLED",
        "enabledForSearchSource": "BOTH", "configComplete": True,
        "preselect": e.get("preselect", True), "showOnSearch": e.get("showOnSearch", True),
        "score": e.get("score", 0),
        "supportedSearchIds": e.get("supportedSearchIds") or ["IMDB", "TMDB", "TVDB"],
        "supportedSearchTypes": e.get("supportedSearchTypes") or ["SEARCH", "TVSEARCH", "MOVIE"],
    })
    idx.append(e)
c["indexers"] = idx

with open(path + ".tmp", "w") as f:
    yaml.safe_dump(c, f, sort_keys=False, allow_unicode=True)
import os
os.replace(path + ".tmp", path)
print(f"nzbhydra.yml: {len(inp['indexers'])} Prowlarr-Indexer, Login {inp['user']}")
PYHYDRA
}

hydra_sync() {  # [force] – nur bei Änderung: Hydra stoppen, nzbhydra.yml anpassen, starten
  [[ $NZBHYDRA_ENABLED == true ]] && exists nzbhydra2 || return 0
  local kp idx desired sig f="$APPDATA/nzbhydra2/nzbhydra.yml" in="$STATE_DIR/hydra-in"
  kp=$(grep -oP '(?<=<ApiKey>)[^<]+' "$APPDATA/prowlarr/config.xml" 2>/dev/null) || return 0
  idx=$(curl -s -m 15 -H "X-Api-Key: $kp" "http://127.0.0.1:$P_PROWLARR/api/v1/indexer" 2>/dev/null) || return 0
  desired=$(jq -c --arg b "http://$SERVER_IP:$P_PROWLARR" --arg k "$kp" \
    '[.[] | select(.protocol == "usenet" and .enable) | {name: ("Prowlarr: " + .name), host: "\($b)/\(.id)", apiKey: $k}]
     | sort_by(.name)' <<<"$idx" 2>/dev/null) || return 0
  [[ -f $f ]] || return 1
  sig=$(printf '%s|%s|%s|%s' "$desired" "${NZBHYDRA_API_KEY:-}" "$ADMIN_USER" "$ADMIN_PASS" | md5sum | cut -c1-12)
  [[ ${1:-} != force && $(cat "$STATE_DIR/.hydra.sig" 2>/dev/null) == "v2|$sig" ]] && return 0
  [[ -f $HYDRA_EDIT ]] || write_hydra_edit
  mkdir -p "$in"; chmod 700 "$in"
  jq -n --arg k "${NZBHYDRA_API_KEY:-}" --arg u "$ADMIN_USER" --arg p "$ADMIN_PASS" --argjson i "$desired" \
    '{apiKey: $k, user: $u, pass: $p, indexers: $i}' > "$in/hydra-input.json"; chmod 600 "$in/hydra-input.json"
  docker stop -t 30 nzbhydra2 >/dev/null 2>&1
  if docker run --rm -v "$APPDATA/nzbhydra2:/c" -v "$in:/in:ro" -v "$HYDRA_EDIT:/e.py:ro" "$IMG_AGENT" \
       sh -c 'pip install -q --root-user-action=ignore pyyaml >/dev/null 2>&1; python3 /e.py'; then
    echo "v2|$sig" > "$STATE_DIR/.hydra.sig"
    chown "$PUID:$PGID" "$f" 2>/dev/null || true
    logger -t mediastack "NZBHydra2: Indexer aus Prowlarr abgeglichen ($(jq length <<<"$desired"))"
  else
    warn "  NZBHydra2-Konfiguration konnte nicht angepasst werden"
  fi
  rm -f "$in/hydra-input.json"
  docker start nzbhydra2 >/dev/null 2>&1
}

# ---- NZBHydra2: Versionswechsel mit Sicherung und Rückweg ----------------------
# Hydra 9 hat Datenbank und Konfiguration umgestellt, 8.x verweigert diese Daten. Zustand in $STATE_DIR:
#   nzbhydra.ver   zuletzt sauber gestartete Version
#   nzbhydra.bad   "Image-ID|Einstellung" einer Version, die nicht startete (neue Auswahl = neuer Versuch)
HY_DATA="$APPDATA/nzbhydra2"
HY_STABLE="mediastack/nzbhydra2:stable"
hy_id() { docker image inspect -f '{{.Id}}' "$1" 2>/dev/null; }
hy_ver() {  # image -> 8.9.0 (Label "Linuxserver.io version:- v8.9.0-ls104 …"), leer wenn unbekannt
  docker image inspect -f '{{index .Config.Labels "build_version"}}' "$1" 2>/dev/null \
    | sed -nE 's/.*version:- *v?([0-9]+\.[0-9]+\.[0-9]+).*/\1/p'
}
hy_older() { [[ $1 != "$2" && $(printf '%s\n' "$1" "$2" | sort -V | head -1) == "$1" ]]; }   # ist $1 älter als $2?

hy_prepare() {  # vor run_ct: Image holen, bei anderer Version Daten sichern
  HY_TRIAL=0; HY_BACKUP=""; HY_FRESH=0; HY_OLD=""; HY_NEW=""
  local id cur="" want=$IMG_NZBHYDRA cfg
  if ! hy_id "$IMG_NZBHYDRA" >/dev/null && ! docker pull -q "$IMG_NZBHYDRA" >/dev/null 2>&1; then
    warn "  $IMG_NZBHYDRA nicht ladbar (gibt es die Version?)"
    if exists nzbhydra2; then IMG_NZBHYDRA=$(docker inspect -f '{{.Config.Image}}' nzbhydra2)
    elif hy_id "$HY_STABLE" >/dev/null; then IMG_NZBHYDRA=$HY_STABLE
    else return 1; fi
    warn "  NZBHydra2 bleibt auf der bisherigen Version"; return 0
  fi
  id=$(hy_id "$IMG_NZBHYDRA")
  if [[ $(cat "$STATE_DIR/nzbhydra.bad" 2>/dev/null) == "$id|$want" ]] && hy_id "$HY_STABLE" >/dev/null; then
    log "  $want startete zuletzt nicht – bleibe auf $(hy_ver "$HY_STABLE")"
    IMG_NZBHYDRA=$HY_STABLE; return 0
  fi
  if exists nzbhydra2; then
    cur=$(docker inspect -f '{{.Image}}' nzbhydra2)
    [[ $cur == "$id" ]] && return 0
    (( APPLY )) || return 0                               # run_ct weist dann nur auf "update" hin
    [[ $(docker inspect -f '{{index .Config.Labels "mediastack.hash"}}' nzbhydra2) =~ ^[0-9a-f]{12}$ ]] || return 0   # fremder Container
  fi
  [[ -f $HY_DATA/nzbhydra.yml ]] || return 0              # noch keine Daten
  HY_NEW=$(hy_ver "$id")
  HY_OLD=$(cat "$STATE_DIR/nzbhydra.ver" 2>/dev/null || true)
  [[ -n $HY_OLD || -z $cur ]] || HY_OLD=$(hy_ver "$cur")
  if [[ -z $HY_OLD ]]; then                               # sonst am Konfig-Format erkennen (8.9 = 24)
    cfg=$(sed -nE 's/^ +configVersion: *"?([0-9]+).*/\1/p' "$HY_DATA/nzbhydra.yml" | head -1)
    (( ${cfg:-0} > 24 )) && HY_OLD=9.0.0 || HY_OLD=8.0.0
  fi
  [[ -n $HY_NEW && $HY_NEW == "$HY_OLD" ]] && return 0    # nur neu gebautes Image derselben Version
  [[ -z $cur ]] || docker tag "$cur" "$HY_STABLE"
  log "  Wechsel $HY_OLD → ${HY_NEW:-unbekannt}: sichere die Daten"
  exists nzbhydra2 && remove_ct nzbhydra2
  if [[ -n $HY_NEW ]] && hy_older "$HY_NEW" 9.0.0 && ! hy_older "$HY_OLD" 9.0.0; then
    HY_FRESH=1; HY_BACKUP="$HY_DATA.v$HY_OLD-$(date +%Y%m%d-%H%M%S)"
    mv "$HY_DATA" "$HY_BACKUP" || die "NZBHydra2: Sicherung nach $HY_BACKUP fehlgeschlagen"
    mkdir -p "$HY_DATA"; chown "$PUID:$PGID" "$HY_DATA"
    rm -f "$STATE_DIR/.hydra.sig"                         # Login, API-Key und Indexer neu eintragen
    log "  $HY_NEW kann Daten aus $HY_OLD nicht lesen – Start mit leerer Konfiguration"
  else
    HY_BACKUP="$HY_DATA.pre-update"; rm -rf "$HY_BACKUP"
    if ! cp -a "$HY_DATA" "$HY_BACKUP"; then
      rm -rf "$HY_BACKUP"; HY_BACKUP=""
      if hy_id "$HY_STABLE" >/dev/null; then
        warn "  Sicherung fehlgeschlagen (Platte voll?) – bleibe auf $HY_OLD"; IMG_NZBHYDRA=$HY_STABLE; return 0
      fi
      die "NZBHydra2: Sicherung fehlgeschlagen (Platte voll?)"
    fi
  fi
  HY_TRIAL=1
}

hy_run() {
  run_ct nzbhydra2 $P_NZBHYDRA "$ICON/nzbhydra2.png" -- \
    "${LSIO_ENV[@]}" -p $P_NZBHYDRA:5076 -v "$HY_DATA:/config" "$IMG_NZBHYDRA"
}

hy_up() {  # [sekunden] – läuft Hydra und ist die Konfiguration abgeglichen?
  local i
  for i in $(seq 1 60); do [[ -f $HY_DATA/nzbhydra.yml ]] && break; sleep 3; done
  wait_http "http://127.0.0.1:$P_NZBHYDRA/" "${1:-300}" || return 1
  # nur bei Änderung (Indexer, Key, Login) – sonst kein Hydra-Neustart bei jedem Update
  if hydra_sync; then log "  Indexer aus Prowlarr abgeglichen, Login $ADMIN_USER"; else warn "  Abgleich mit Prowlarr fehlgeschlagen"; fi
  wait_http "http://127.0.0.1:$P_NZBHYDRA/" "${1:-300}"
}

hy_ok() {  # Version merken, Kopie von vor dem Update aufräumen
  docker tag "$(docker inspect -f '{{.Image}}' nzbhydra2)" "$HY_STABLE" 2>/dev/null || true
  hy_ver "$HY_STABLE" > "$STATE_DIR/nzbhydra.ver" || true
  if (( HY_TRIAL )); then
    rm -f "$STATE_DIR/nzbhydra.bad"
    if (( HY_FRESH )); then log "  NZBHydra2 $HY_NEW läuft · alte Daten: $HY_BACKUP"
    else rm -rf "$HY_BACKUP"; log "  NZBHydra2 $HY_NEW läuft"; fi
  fi
}

hy_rollback() {
  warn "NZBHydra2 ${HY_NEW:-$IMG_NZBHYDRA} startet nicht:"
  docker logs --tail 15 nzbhydra2 2>&1 | sed 's/^/      /' >&2 || true
  if ! hy_id "$HY_STABLE" >/dev/null; then
    warn "  Kein Image für den Rückweg vorhanden · Daten von vorher: $HY_BACKUP"
    notify "NZBHydra2 startet nicht" "${HY_NEW:-$IMG_NZBHYDRA} – Daten von vorher: $HY_BACKUP" 3
    return 0
  fi
  echo "$(hy_id "$IMG_NZBHYDRA")|$IMG_NZBHYDRA" > "$STATE_DIR/nzbhydra.bad"
  remove_ct nzbhydra2
  rm -rf "$HY_DATA.failed"; mv "$HY_DATA" "$HY_DATA.failed"; mv "$HY_BACKUP" "$HY_DATA"
  rm -f "$STATE_DIR/.hydra.sig"
  local bad=${HY_NEW:-$IMG_NZBHYDRA}
  IMG_NZBHYDRA=$HY_STABLE; HY_TRIAL=0
  hy_run
  if hy_up; then
    hy_ok; log "  Rückweg: NZBHydra2 $HY_OLD läuft wieder"
    notify "NZBHydra2: Version zurückgenommen" "$bad startete nicht, $HY_OLD läuft wieder" 3
  else
    warn "  Auch $HY_OLD antwortet nicht – docker logs nzbhydra2"
    notify "NZBHydra2 startet nicht" "$bad und $HY_OLD – docker logs nzbhydra2" 3
  fi
}

# ---- Proxy (Traefik, DNS-01 über deSEC) ----------------------------------------
PROXY_DIR="$STATE_DIR/proxy"
# Zugangsdaten des DNS-Anbieters als Docker-Env (aus PROXY_DNS_CREDS, sonst DESEC_TOKEN)
proxy_dns_env() {
  local kv
  IFS=';' read -r -a _creds <<<"${PROXY_DNS_CREDS:-}"
  for kv in "${_creds[@]}"; do [[ $kv =~ ^[A-Z][A-Z0-9_]*=.+$ ]] && printf '%s\n' "$kv"; done
  [[ $PROXY_DNS_PROVIDER == desec && ${PROXY_DNS_CREDS:-} != *DESEC_TOKEN=* && -n ${DESEC_TOKEN:-} ]] && echo "DESEC_TOKEN=$DESEC_TOKEN"
  return 0
}
proxy_dns_var() { proxy_dns_env | sed -n "s/^$1=//p" | head -1; }
proxy_active() {
  [[ $PROXY_ENABLED == true && -n $PROXY_DOMAIN ]] || return 1
  [[ $PROXY_CHALLENGE == tls || -n $(proxy_dns_env) ]]
}
# Subdomain je Dienst: Vorschlag, überschreibbar mit PROXY_SUBDOMAINS ("dienst=sub;…", @ = Stamm, - = aus)
PROXY_SUB_DEFAULT="dashboard=@;seerr=seerr;emby=emby;jellyfin=jellyfin;radarr=radarr;sonarr=sonarr;prowlarr=prowlarr;whisparr=whisparr;nzbhydra=hydra;newznab=nzbproxy;aiostreams=aio;infinidysk=dav"
proxy_sub() {  # dienst -> sub (@, -, name)
  local kv v=""
  for kv in ${PROXY_SUB_DEFAULT//;/ } ${PROXY_SUBDOMAINS//;/ }; do [[ ${kv%%=*} == "$1" ]] && v=${kv#*=}; done
  echo "${v:--}"
}
proxy_fqdn() {  # dienst -> voller Hostname oder leer (aus)
  local sub; sub=$(proxy_sub "$1")
  case $sub in -) ;; @) echo "$PROXY_DOMAIN" ;; *) echo "$sub.$PROXY_DOMAIN" ;; esac
}
proxy_hosts() {  # "dienst|ziel|hostname" – nur eingeschaltete; Ziel über das Gateway des mediastack-Netzes
  local gw=$1 l d t h
  {
    echo "dashboard|http://dashboard:80"
    echo "seerr|http://$gw:$P_SEERR"
    echo "$MS_CT|http://$gw:$P_JELLYFIN"
    echo "radarr|http://$gw:$P_RADARR"
    echo "sonarr|http://$gw:$P_SONARR"
    echo "prowlarr|http://$gw:$P_PROWLARR"
    echo "infinidysk|http://$gw:$P_INFINIDYSK"
    [[ $WHISPARR_ENABLED == true ]] && echo "whisparr|http://$gw:$P_WHISPARR"
    [[ $NZBHYDRA_ENABLED == true ]] && echo "nzbhydra|http://$gw:$P_NZBHYDRA"
    [[ $NEWZNAB_PROXY_ENABLED == true ]] && echo "newznab|http://$gw:$P_NEWZNAB_PROXY"
    [[ $AIOSTREAMS_ENABLED == true ]] && echo "aiostreams|http://$gw:$P_AIOSTREAMS"
    true
  } | while IFS='|' read -r d t; do
    h=$(proxy_fqdn "$d"); if [[ -n $h ]]; then echo "$d|$t|$h"; fi
  done
  return 0
}
proxy_url() {  # dienst -> https-Adresse (oder leer); immer Exit 0 (set -e)
  local h
  if proxy_active; then h=$(proxy_fqdn "$1"); [[ -n $h ]] && echo "https://$h"; fi
  return 0
}

DNS_MANAGED="$STATE_DIR/dns-managed"   # vom Script angelegte Namen – nur diese dürfen geändert werden
dns_is_managed() { grep -qxF "$1" "$DNS_MANAGED" 2>/dev/null; }
dns_mark_managed() { dns_is_managed "$1" || echo "$1" >> "$DNS_MANAGED"; }

proxy_record_names() {  # volle Hostnamen
  local h; while IFS='|' read -r _ _ h; do echo "$h"; done < <(proxy_hosts x)
}

dns_records() {  # ip – A-Records beim DNS-Anbieter (deSEC, Cloudflare)
  case $PROXY_DNS_PROVIDER in
    desec) desec_records "$1" ;;
    cloudflare) cloudflare_records "$1" ;;
    *) log "  A-Records für $PROXY_DNS_PROVIDER bitte selbst anlegen: *.$PROXY_DOMAIN → $1" ;;
  esac
}

cloudflare_records() {  # ip
  local ip=$1 tok zone="" zid="" z n id body cur
  tok=$(proxy_dns_var CF_DNS_API_TOKEN); [[ -n $tok ]] || tok=$(proxy_dns_var CLOUDFLARE_DNS_API_TOKEN)
  [[ -n $tok ]] || { warn "  Cloudflare: CF_DNS_API_TOKEN fehlt"; return 1; }
  cf() { printf 'Authorization: Bearer %s\nContent-Type: application/json\n' "$tok" | curl -s -m 20 -H @- "$@"; }
  while read -r z id; do
    [[ $PROXY_DOMAIN == "$z" || $PROXY_DOMAIN == *".$z" ]] && (( ${#z} > ${#zone} )) && { zone=$z; zid=$id; }
  done < <(cf "https://api.cloudflare.com/client/v4/zones?per_page=50" | jq -r '.result[]? | "\(.name) \(.id)"')
  [[ -n $zid ]] || { warn "  Cloudflare: keine Zone passend zu $PROXY_DOMAIN (Token-Rechte: Zone.DNS Edit)"; return 1; }
  local cnt=0
  while read -r n; do
    body=$(jq -nc --arg n "$n" --arg ip "$ip" '{type: "A", name: $n, content: $ip, ttl: 1, proxied: false}')
    read -r id cur < <(cf "https://api.cloudflare.com/client/v4/zones/$zid/dns_records?type=A&name=$n" \
                         | jq -r '.result[0] | "\(.id // "") \(.content // "")"' 2>/dev/null) || true
    if [[ -n $id && $cur != "$ip" ]] && ! dns_is_managed "$n"; then
      warn "  Cloudflare: $n zeigt schon auf $cur (nicht vom Script) – nicht überschrieben"; continue
    fi
    dns_mark_managed "$n"
    if [[ -n $id ]]; then cf -X PUT --data-binary "$body" "https://api.cloudflare.com/client/v4/zones/$zid/dns_records/$id" >/dev/null
    else cf -X POST --data-binary "$body" "https://api.cloudflare.com/client/v4/zones/$zid/dns_records" >/dev/null; fi
    cnt=$((cnt + 1))
  done < <(proxy_record_names)
  log "  Cloudflare: $cnt A-Records in $zone → $ip"
}

desec_records() {  # ip – A-Records der Hostnamen in der passenden deSEC-Zone setzen
  local ip=$1 zones zone="" z sub body h DESEC_TOKEN
  DESEC_TOKEN=$(proxy_dns_var DESEC_TOKEN)
  zones=$(curl -s -m 15 -H "Authorization: Token $DESEC_TOKEN" https://desec.io/api/v1/domains/ | jq -r '.[].name' 2>/dev/null)
  for z in $zones; do   # längste passende Zone
    [[ $PROXY_DOMAIN == "$z" || $PROXY_DOMAIN == *".$z" ]] && (( ${#z} > ${#zone} )) && zone=$z
  done
  [[ -n $zone ]] || { warn "  deSEC: keine Zone passend zu $PROXY_DOMAIN gefunden (Token-Rechte?)"; return 1; }
  # vorhandene A-Records: fremde (nicht vom Script angelegte, andere IP) nie überschreiben
  local existing names=() n cur
  existing=$(curl -s -m 15 -H "Authorization: Token $DESEC_TOKEN" "https://desec.io/api/v1/domains/$zone/rrsets/?type=A" 2>/dev/null)
  jq -e 'type == "array"' >/dev/null 2>&1 <<<"$existing" || existing='[]'
  while IFS= read -r h; do
    sub=${h%"$zone"}; sub=${sub%.}
    cur=$(jq -r --arg s "$sub" '.[] | select(.subname == $s) | .records | join(",")' <<<"$existing")
    if [[ -n $cur && $cur != "$ip" ]] && ! dns_is_managed "$h"; then
      warn "  deSEC: $h zeigt schon auf $cur (nicht vom Script) – nicht überschrieben"; continue
    fi
    names+=("$sub"); dns_mark_managed "$h"
  done < <(proxy_record_names)
  (( ${#names[@]} )) || return 0
  body=$(printf '%s\n' "${names[@]}" | jq -R . | jq -sc --arg ip "$ip" '[.[] | {subname: ., type: "A", ttl: 3600, records: [$ip]}]')
  if printf 'Authorization: Token %s\nContent-Type: application/json\n' "$DESEC_TOKEN" \
     | curl -sf -m 20 -o /dev/null -H @- -X PATCH --data-binary "$body" "https://desec.io/api/v1/domains/$zone/rrsets/"; then
    log "  deSEC: ${#names[@]} A-Records in $zone → $ip"
  else
    warn "  deSEC: A-Records konnten nicht gesetzt werden"
  fi
}

# ---- Benachrichtigungen (Gotify) ------------------------------------------------
NOTIFY_STATE="$STATE_DIR/notify.json"
notify() {  # titel text [priorität-zuschlag]
  [[ -n ${GOTIFY_URL:-} && -n ${GOTIFY_TOKEN:-} ]] || return 0
  local body; body=$(jq -nc --arg t "$1" --arg m "$2" --argjson p "$(( ${GOTIFY_PRIORITY:-5} + ${3:-0} ))" \
                       '{title: ("mediastack: " + $t), message: $m, priority: $p}')
  # Token per stdin (nicht in der Prozessliste)
  printf 'X-Gotify-Key: %s\nContent-Type: application/json\n' "$GOTIFY_TOKEN" \
    | curl -s -o /dev/null -m 10 -H @- --data-binary "$body" "${GOTIFY_URL%/}/message" || true
}
notify_state_get() { jq -r --arg k "$1" '.[$k] // empty' "$NOTIFY_STATE" 2>/dev/null || true; }   # Datei fehlt -> leer
notify_state_set() {  # key json-wert
  local cur; cur=$(cat "$NOTIFY_STATE" 2>/dev/null || true); jq -e . >/dev/null 2>&1 <<<"$cur" || cur='{}'
  jq --arg k "$1" --argjson v "$2" '.[$k] = $v' <<<"$cur" > "$NOTIFY_STATE.tmp" && mv -f "$NOTIFY_STATE.tmp" "$NOTIFY_STATE"
}

# ---- Watchdog: Container und Arr-Health --------------------------------------
WD_STATE="$STATE_DIR/watchdog.json"
WD_MAX_RESTARTS=3; WD_FAILS=3; WD_GRACE=300     # Neustarts/Stunde, Fehlversuche, Schonzeit nach Start (s)

wd_action() {  # text [prio-zuschlag] – loggen, melden, fürs Dashboard merken
  logger -t mediastack "Watchdog: $1"
  notify "Watchdog" "$1" "${2:-0}"
  WD_JSON=$(jq --arg m "$1" '.actions = ([{t: now, msg: $m}] + (.actions // []))[:20]' <<<"$WD_JSON")
}

wd_restart_allowed() {  # ct – höchstens WD_MAX_RESTARTS pro Stunde
  local n; n=$(jq --arg c "$1" '[.restarts[$c][]? | select(. > now - 3600)] | length' <<<"$WD_JSON")
  (( n < WD_MAX_RESTARTS ))
}

wd_note_restart() {
  WD_JSON=$(jq --arg c "$1" '.restarts[$c] = ([(.restarts[$c] // [])[] | select(. > now - 3600)] + [now])
                             | .fails[$c] = 0 | del(.gaveup[$c])' <<<"$WD_JSON")
}

wd_giveup() {  # ct grund – einmal melden, dann in Ruhe lassen bis es wieder geht
  if [[ $(jq -r --arg c "$1" '.gaveup[$c] // empty' <<<"$WD_JSON") == "" ]]; then
    wd_action "$1: $2 – $WD_MAX_RESTARTS Neustarts in einer Stunde, gebe auf" 3
    WD_JSON=$(jq --arg c "$1" '.gaveup[$c] = now' <<<"$WD_JSON")
  fi
}

watchdog_apps() {
  local c st running started age url name port path host code health e key ver
  WD_JSON=$(cat "$WD_STATE" 2>/dev/null); jq -e . >/dev/null 2>&1 <<<"$WD_JSON" || WD_JSON='{}'
  # Health-Adressen aus den Dashboard-Checks: Container -> URL
  declare -A HURL=()
  while IFS='|' read -r name port path host; do
    case $name in
      Seerr) c=seerr ;; Radarr) c=radarr ;; Sonarr) c=sonarr ;; Prowlarr) c=prowlarr ;;
      InfiniDysk) c=infinidysk ;; Whisparr) c=whisparr ;; NZBHydra2) c=nzbhydra2 ;; Newznab-Proxy) c=newznab-proxy ;; AIOStreams) c=aiostreams ;;
      Lidarr) c=lidarr ;; Plex) c=plex ;; Such-Wrapper) c=mediastack-search ;;
      "$MS_LABEL") c=$MS_CT ;; *) continue ;;
    esac
    HURL[$c]="http://${host:-127.0.0.1}:$port$path"
  done < <(dash_checks)

  for c in "${CONTAINERS[@]}"; do
    [[ $c == rclone-nzbdav ]] && continue                      # Mount macht der Doctor
    [[ " $WATCHDOG_IGNORE " == *" $c "* ]] && continue
    exists "$c" || continue
    # nur vom Script angelegte Container
    [[ $(docker inspect -f '{{index .Config.Labels "mediastack.hash"}}' "$c" 2>/dev/null) =~ ^[0-9a-f]{12}$ ]] || continue
    read -r running st started < <(docker inspect -f '{{.State.Running}} {{.State.Status}} {{.State.StartedAt}}' "$c" 2>/dev/null)
    if [[ $running != true ]]; then
      [[ $st == paused ]] && continue
      if wd_restart_allowed "$c"; then
        docker start "$c" >/dev/null 2>&1 && wd_action "$c war gestoppt ($st) – gestartet" || wd_action "$c: Start fehlgeschlagen"
        wd_note_restart "$c"
      else wd_giveup "$c" "startet nicht"; fi
      continue
    fi
    url=${HURL[$c]:-}; [[ -n $url ]] || { WD_JSON=$(jq --arg c "$c" 'del(.gaveup[$c])' <<<"$WD_JSON"); continue; }
    age=$(( $(date +%s) - $(date -d "$started" +%s 2>/dev/null || echo 0) ))
    code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$url" 2>/dev/null || true)
    if [[ $code =~ ^[23] || $code == 401 ]]; then
      [[ -n $(jq -r --arg c "$c" '.gaveup[$c] // empty' <<<"$WD_JSON") ]] && wd_action "$c läuft wieder"
      WD_JSON=$(jq --arg c "$c" '.fails[$c] = 0 | del(.gaveup[$c])' <<<"$WD_JSON"); continue
    fi
    (( age < WD_GRACE )) && continue                            # startet gerade noch
    WD_JSON=$(jq --arg c "$c" '.fails[$c] = ((.fails[$c] // 0) + 1)' <<<"$WD_JSON")
    if (( $(jq --arg c "$c" '.fails[$c]' <<<"$WD_JSON") >= WD_FAILS )); then
      if wd_restart_allowed "$c"; then
        docker restart -t 30 "$c" >/dev/null 2>&1
        wd_action "$c antwortet seit $WD_FAILS Prüfungen nicht (HTTP ${code:-–}) – neu gestartet"
        wd_note_restart "$c"
      else wd_giveup "$c" "antwortet nicht"; fi
    fi
  done

  # Health-Meldungen von Radarr/Sonarr/Prowlarr(/Whisparr)
  WD_JSON=$(jq '.health = {}' <<<"$WD_JSON")
  for e in "radarr|$P_RADARR|v3" "sonarr|$P_SONARR|v3" "prowlarr|$P_PROWLARR|v1" "whisparr|$P_WHISPARR|v3" "lidarr|$P_LIDARR|v1"; do
    IFS='|' read -r c port ver <<<"$e"
    exists "$c" || continue
    key=$(grep -oP '(?<=<ApiKey>)[^<]+' "$APPDATA/$c/config.xml" 2>/dev/null) || continue
    health=$(curl -s -m 10 -H "X-Api-Key: $key" "http://127.0.0.1:$port/api/$ver/health" 2>/dev/null) || continue
    jq -e 'type == "array"' >/dev/null 2>&1 <<<"$health" || continue
    WD_JSON=$(jq --arg c "$c" --argjson h "$health" \
      '.health[$c] = [$h[] | {type, source, message}]' <<<"$WD_JSON")
  done
  # SMB-Freigaben: Status aus dem Container (alle 30 s geschrieben)
  if exists mediastack-smb && [[ -s $STATE_DIR/smb/status.json ]]; then
    WD_JSON=$(jq --slurpfile st "$STATE_DIR/smb/status.json" '
      [($st[0] // {}) | to_entries[] | select(.value != "ok")
        | {type: "error", source: .key, message: "SMB-Freigabe \(.key) nicht erreichbar: \(.value)"}] as $bad
      | if ($bad | length) > 0 then .health.smb = $bad else . end' <<<"$WD_JSON" 2>/dev/null || echo "$WD_JSON")
  fi
  WD_JSON=$(jq '.t = now' <<<"$WD_JSON")
  # Health-Fehler (type error) nur bei Änderung melden
  local now_err prev_err m
  now_err=$(jq -c '[.health | to_entries[] | .key as $a | .value[] | select(.type == "error") | "\($a): \(.message)"] | sort' <<<"$WD_JSON")
  prev_err=$(notify_state_get health_errors); [[ -n $prev_err ]] || prev_err='[]'
  if [[ $now_err != "$(jq -c . <<<"$prev_err")" ]]; then
    while IFS= read -r m; do [[ -n $m ]] && notify "Health-Fehler" "$m" 3; done \
      < <(jq -nr --argjson a "$now_err" --argjson b "$prev_err" '$a - $b | .[]')
    while IFS= read -r m; do [[ -n $m ]] && notify "Behoben" "$m"; done \
      < <(jq -nr --argjson a "$now_err" --argjson b "$prev_err" '$b - $a | .[]')
    notify_state_set health_errors "$now_err"
  fi
  printf '%s\n' "$WD_JSON" > "$WD_STATE.tmp" && mv -f "$WD_STATE.tmp" "$WD_STATE"
  # öffentliche Kopie fürs Dashboard (ohne Neustart-Zähler)
  if [[ -d ${DASH_DIR:-/nonexistent} ]]; then
    jq '{t, actions: (.actions // [])[:10], health: (.health // {}), gaveup: ((.gaveup // {}) | keys)}' <<<"$WD_JSON" \
      > "$DASH_DIR/watchdog.json.tmp" && chmod 644 "$DASH_DIR/watchdog.json.tmp" \
      && mv -f "$DASH_DIR/watchdog.json.tmp" "$DASH_DIR/watchdog.json"
  fi
}

# Minütlicher Status-Job: Unraid per Cron (dynamix-Ordner), sonst systemd-Timer
DASH_CRON=/boot/config/plugins/dynamix/mediastack-dashboard.cron
DASH_SERVICE=/etc/systemd/system/mediastack-dashboard.service
DASH_TIMER=/etc/systemd/system/mediastack-dashboard.timer
install_dashboard_job() {
  if [[ $PLATFORM == unraid ]]; then
    if [[ $DASHBOARD_ENABLED == true ]]; then
      {
        echo "# mediastack: Dashboard-Status jede Minute"
        printf '* * * * * [ -f %q ] && bash %q dashboard-status >/dev/null 2>&1\n' "$SELF" "$SELF"
      } > "$DASH_CRON"
    else
      rm -f "$DASH_CRON"
    fi
    /usr/local/sbin/update_cron >/dev/null 2>&1 || true
    return 0
  fi
  if [[ $DASHBOARD_ENABLED == true ]]; then
    cat > "$DASH_SERVICE" <<EOF
[Unit]
Description=mediastack: Dashboard-Status schreiben

[Service]
Type=oneshot
ExecStart=/bin/bash $SELF dashboard-status
EOF
    cat > "$DASH_TIMER" <<EOF
[Unit]
Description=mediastack: Dashboard-Status jede Minute

[Timer]
OnBootSec=1min
OnUnitActiveSec=1min
AccuracySec=5s

[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
    systemctl enable --now mediastack-dashboard.timer >/dev/null 2>&1 || true
  else
    systemctl disable --now mediastack-dashboard.timer >/dev/null 2>&1 || true
    rm -f "$DASH_SERVICE" "$DASH_TIMER"; systemctl daemon-reload 2>/dev/null || true
  fi
}

write_dashboard() {
  mkdir -p "$DASH_DIR"
  local seerr_key=""
  [[ -f $APPDATA/seerr/settings.json ]] && seerr_key=$(jq -r '.main.apiKey // empty' "$APPDATA/seerr/settings.json" 2>/dev/null || true)
  jq -n --arg ip "$SERVER_IP" --arg v "$SCRIPT_VERSION" --arg t "$(date '+%d.%m.%Y %H:%M')" \
        --arg icon "$ICON" --arg plat "$PLATFORM" --arg msn "$MS_LABEL" --arg msi "$MS_CT" --arg msp "$MS_PING" \
        --arg pse "$P_SEERR" --arg pjf "$P_JELLYFIN" --arg pra "$P_RADARR" \
        --arg pso "$P_SONARR" --arg ppr "$P_PROWLARR" --arg pnd "$P_INFINIDYSK" \
        --arg kse "$seerr_key" --arg kjf "${JF_KEY:-}" --arg kra "${KEY_RADARR:-}" \
        --arg kso "${KEY_SONARR:-}" --arg kpr "${KEY_PROWLARR:-}" --arg knd "${NZBDAV_API_KEY:-}" '
    def app(n; d; p; ping; ic; k): {name:n, desc:d, url:"http://\($ip):\(p)/", ping:"http://\($ip):\(p)\(ping)", icon:"\($icon)/\(ic).png", key:k};
    {generated:$t, version:$v, platform:$plat, apps:[
      app("Seerr";      "Filme & Serien anfragen";     $pse; "/";              "seerr";     $kse),
      app($msn;         "Mediaserver";                 $pjf; $msp;             $msi;        $kjf),
      app("Radarr";     "Filme";                       $pra; "/ping";          "radarr";    $kra),
      app("Sonarr";     "Serien";                      $pso; "/ping";          "sonarr";    $kso),
      app("Prowlarr";   "Indexer";                     $ppr; "/ping";          "prowlarr";  $kpr),
      app("InfiniDysk"; "Usenet-Streaming";          $pnd; "/";              "nzbget";    $knd)
    ]}' > "$DASH_DIR/apps.json"
  # InfiniDysk 2.x: Version und Admin-API-Key (Live-Werte in der iOS-App)
  if [[ $(nd_ver) == 2 ]]; then
    jq --arg k "${ND_ADMIN_KEY:-}" '.apps |= map(if .name == "InfiniDysk" then . + {nd_ver: 2}
                                       + (if $k != "" then {admin_key: $k} else {} end) else . end)' \
       "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  fi
  if [[ $WHISPARR_ENABLED == true ]]; then
    local wkey; wkey=$(sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$APPDATA/whisparr/config.xml" 2>/dev/null)
    jq --arg u "http://$SERVER_IP:$P_WHISPARR/" --arg i "$ICON/whisparr.png" --arg k "$wkey" \
       '.apps += [{name:"Whisparr", desc:"Adult", url:$u, ping:($u + "ping"), icon:$i, key:$k}]' \
       "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  fi
  # Whisparr entdecken: Kachel verlinkt auf /discover/ (eigener Login via Basic-Auth)
  if [[ $WHISPARR_DISCOVER == true && $WHISPARR_ENABLED == true && -n $DISCOVER_USER && -n $DISCOVER_PASS && -n ${TPDB_TOKEN:-} ]]; then
    mkdir -p "$DASH_DIR/discover"
    cat > "$DASH_DIR/discover/index.html" <<'DISCHTML'
<!DOCTYPE html>
<html lang="de">
<head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Whisparr entdecken</title>
<style>
  :root { color-scheme: dark; --bg:#14161a; --panel:#1b1e24; --line:#2a2e37; --in:#0f1115; --txt:#e8eaed; --dim:#9aa2ad; --acc:#3a6df0; --ok:#1f7a3d; --err:#7a1f28; --star:#f2b632; }
  * { box-sizing:border-box; }
  body { margin:0; font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif; background:var(--bg); color:var(--txt); }
  header { position:sticky; top:0; background:var(--panel); padding:10px 14px; border-bottom:1px solid var(--line); z-index:5; }
  h1 { font-size:16px; margin:0 0 8px; }
  .row { display:flex; gap:8px; flex-wrap:wrap; align-items:center; }
  .row + .row { margin-top:8px; }
  input[type=search], select { padding:8px 10px; border-radius:8px; border:1px solid #333a45; background:var(--in); color:var(--txt); font-size:14px; }
  input[type=search] { flex:1; min-width:160px; font-size:15px; }
  button { padding:8px 11px; border-radius:8px; border:1px solid #333a45; background:#232833; color:var(--txt); font-size:14px; cursor:pointer; }
  button.active { background:var(--acc); border-color:var(--acc); }
  button:disabled { opacity:.6; }
  .seg { display:inline-flex; }
  .seg button { border-radius:0; }
  .seg button:first-child { border-radius:8px 0 0 8px; }
  .seg button:last-child { border-radius:0 8px 8px 0; }
  .filt { display:flex; gap:6px; flex-wrap:wrap; }
  .filt span { background:#2b3a66; border-radius:14px; padding:5px 10px; font-size:13px; cursor:pointer; }
  main { padding:14px 14px 60px; }
  .msg { color:var(--dim); padding:10px 2px; }
  .grid { display:grid; grid-template-columns:repeat(auto-fill,minmax(150px,1fr)); gap:12px; }
  .card { background:var(--panel); border:1px solid var(--line); border-radius:10px; overflow:hidden; display:flex; flex-direction:column; position:relative; }
  .thumb { width:100%; aspect-ratio:2/3; object-fit:cover; background:var(--in); cursor:pointer; display:block; }
  .badge { position:absolute; top:6px; left:6px; background:var(--ok); font-size:11px; padding:3px 7px; border-radius:10px; }
  .card .b { padding:8px; display:flex; flex-direction:column; gap:5px; flex:1; }
  .t { font-size:13px; line-height:1.25; max-height:3.2em; overflow:hidden; cursor:pointer; }
  .m { font-size:11px; color:var(--dim); }
  .add { margin-top:auto; font-size:13px; padding:7px 8px; }
  .add.ok { background:var(--ok); border-color:var(--ok); }
  .add.err { background:var(--err); border-color:var(--err); font-size:11px; }
  .chips { display:flex; gap:8px; flex-wrap:wrap; }
  .chip { display:inline-flex; align-items:center; gap:6px; padding:7px 11px; border-radius:16px; background:#232833; border:1px solid #333a45; cursor:pointer; font-size:13px; }
  .star { color:#59606b; cursor:pointer; font-size:16px; line-height:1; }
  .star.on { color:var(--star); }
  #sentinel { height:40px; }
  .modal { position:fixed; inset:0; background:rgba(0,0,0,.75); display:none; z-index:20; overflow:auto; }
  .modal.open { display:block; }
  .sheet { max-width:820px; margin:30px auto; background:var(--panel); border-radius:12px; overflow:hidden; border:1px solid var(--line); }
  .hero { width:100%; max-height:420px; object-fit:cover; display:block; background:var(--in); }
  .sheet .c { padding:14px 16px 18px; display:flex; flex-direction:column; gap:10px; }
  .sheet h2 { margin:0; font-size:18px; }
  .sheet p { margin:0; color:#c9cdd3; font-size:14px; line-height:1.45; white-space:pre-line; }
  .x { position:sticky; top:8px; float:right; margin:8px; }
  .lbl { font-size:12px; color:var(--dim); }
</style>
</head>
<body>
<header>
  <h1>Whisparr entdecken</h1>
  <form class="row" id="sf">
    <input type="search" id="q" placeholder="Suchen…" autocomplete="off">
    <button type="submit">Suchen</button>
  </form>
  <div class="row">
    <span class="seg" id="kind"><button data-k="movies" class="active">Filme</button><button data-k="scenes">Szenen</button></span>
    <span class="seg" id="tabs">
      <button data-tab="browse" class="active">Entdecken</button>
      <button data-tab="favs">★ Studios</button>
      <button data-tab="sites">Studios</button>
      <button data-tab="performers">Darsteller</button>
      <button data-tab="tags">Kategorien</button>
    </span>
  </div>
  <div class="row" id="opts">
    <select id="order"><option value="released">Neu erschienen</option><option value="added">Neu bei TPDB</option></select>
    <select id="dur">
      <option value="0">jede Laufzeit</option><option value="30">ab 30 Min.</option><option value="60">ab 60 Min.</option>
      <option value="90">ab 90 Min.</option><option value="120">ab 120 Min.</option>
    </select>
    <label class="lbl"><input type="checkbox" id="hideown"> ohne Whisparr-Titel</label>
    <div class="filt" id="filt"></div>
  </div>
</header>
<main>
  <div id="msg" class="msg"></div>
  <input type="search" id="lq" placeholder="Liste filtern…" style="display:none;width:100%;margin-bottom:10px">
  <div id="chips" class="chips"></div>
  <div id="grid" class="grid"></div>
  <div id="sentinel"></div>
</main>
<div class="modal" id="modal"><div class="sheet" id="sheet"></div></div>
<script>
const API = "/api/discover";
const $ = id => document.getElementById(id);
const S = { kind: "movies", tab: "browse", q: "", filters: {}, page: 0, more: false, busy: false, gen: 0, favs: [], shown: 0, lpage: 0, lmore: false, lq: "" };

function esc(s) { return String(s == null ? "" : s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c])); }
function getj(path, params) {
  const u = new URLSearchParams(params || {});
  return fetch(API + path + "?" + u.toString(), { headers: { "Accept": "application/json" } })
    .then(r => r.json().catch(() => ({})).then(d => r.ok ? d : Promise.reject(d.error || ("HTTP " + r.status))));
}
function postj(path, body) {
  return fetch(API + path, { method: "POST", headers: { "Content-Type": "application/json", "X-Mediastack": "1" }, body: JSON.stringify(body) })
    .then(r => r.json().catch(() => ({})).then(d => ({ ok: r.ok, d })));
}
function mins(sec) { return sec ? Math.round(sec / 60) + " Min." : ""; }
function meta(it) { return [it.site && it.site.name, it.date && String(it.date).slice(0, 10), mins(it.duration)].filter(Boolean).join(" · "); }
function isFav(id) { return S.favs.some(f => String(f.id) === String(id)); }

function loadFavs() { return getj("/favs").then(d => { S.favs = d.favs || []; }).catch(() => {}); }
function toggleFav(id, name, el) {
  const on = !isFav(id);
  postj("/fav", { id: String(id), name, on }).then(({ ok, d }) => {
    if (ok) { S.favs = d.favs || []; document.querySelectorAll('.star[data-id="' + CSS.escape(String(id)) + '"]').forEach(s => s.classList.toggle("on", on)); }
  });
}
function starHtml(id, name) { return '<span class="star' + (isFav(id) ? " on" : "") + '" data-id="' + esc(id) + '" data-name="' + esc(name) + '" title="Lieblingsstudio">★</span>'; }
document.addEventListener("click", e => {
  const s = e.target.closest(".star");
  if (s) { e.stopPropagation(); toggleFav(s.dataset.id, s.dataset.name, s); }
}, true);

function addBtn(it, btn) {
  btn.disabled = true; btn.textContent = "…";
  postj("/add", { tpdb_id: it._id || it.id || "", title: it.title, kind: S.kind }).then(({ ok, d }) => {
    if (ok && d.ok) { btn.textContent = d.already ? "schon in Whisparr" : "hinzugefügt"; btn.className = "add ok"; it.in_whisparr = true; }
    else { btn.textContent = d.error || "Fehler"; btn.className = "add err"; btn.disabled = false; }
  }).catch(() => { btn.textContent = "Fehler"; btn.className = "add err"; btn.disabled = false; });
}

function card(it) {
  const c = document.createElement("div"); c.className = "card";
  c.innerHTML = (it.in_whisparr ? '<span class="badge">in Whisparr</span>' : "") +
    (it.image ? '<img class="thumb" loading="lazy" src="' + esc(it.image) + '">' : '<div class="thumb"></div>') +
    '<div class="b"><div class="t">' + esc(it.title) + '</div><div class="m">' + esc(meta(it)) + '</div>' +
    '<button class="add' + (it.in_whisparr ? " ok" : "") + '">' + (it.in_whisparr ? "in Whisparr" : "Zu Whisparr") + '</button></div>';
  c.querySelector(".thumb").onclick = () => detail(it);
  c.querySelector(".t").onclick = () => detail(it);
  const b = c.querySelector(".add");
  if (it.in_whisparr) b.disabled = true; else b.onclick = () => addBtn(it, b);
  return c;
}

function detail(it) {
  const sh = $("sheet");
  const site = it.site && it.site.name ? '<span class="chip" data-f="site">' + esc(it.site.name) + " " + starHtml(it.site.id, it.site.name) + "</span>" : "";
  sh.innerHTML = '<button class="x" id="mx">✕</button>' +
    (it.background ? '<img class="hero" src="' + esc(it.background) + '">' : "") +
    '<div class="c"><h2>' + esc(it.title) + '</h2><div class="m">' + esc(meta(it)) + "</div>" +
    (site ? '<div class="chips">' + site + "</div>" : "") +
    (it.performers && it.performers.length ? '<div class="lbl">Darsteller</div><div class="chips" id="dp"></div>' : "") +
    (it.tags && it.tags.length ? '<div class="lbl">Kategorien</div><div class="chips" id="dt"></div>' : "") +
    (it.description ? "<p>" + esc(it.description) + "</p>" : "") +
    '<button class="add" id="madd">' + (it.in_whisparr ? "in Whisparr" : "Zu Whisparr") + "</button></div>";
  const goto = (art, val, name) => { closeModal(); setFilter(art, val, name); };
  if (site) sh.querySelector('[data-f="site"]').onclick = () => goto("site", String(it.site.id), it.site.name);
  (it.performers || []).forEach(p => {
    const c = document.createElement("span"); c.className = "chip"; c.textContent = p.name;
    c.onclick = () => goto("perf", [p.id, p._id].filter(x => x != null).join(","), p.name); $("dp").appendChild(c);
  });
  (it.tags || []).forEach(t => {
    const c = document.createElement("span"); c.className = "chip"; c.textContent = t.name;
    c.onclick = () => goto("tag", String(t.id), t.name); $("dt").appendChild(c);
  });
  $("mx").onclick = closeModal;
  const mb = $("madd"); if (it.in_whisparr) mb.disabled = true; else mb.onclick = () => addBtn(it, mb);
  $("modal").classList.add("open");
}
function closeModal() { $("modal").classList.remove("open"); }
$("modal").onclick = e => { if (e.target.id === "modal") closeModal(); };
document.addEventListener("keydown", e => { if (e.key === "Escape") closeModal(); });

const ART_NAME = { site: "Studio", perf: "Darsteller", tag: "Kategorie" };
function renderFilters() {
  const f = $("filt"); f.innerHTML = "";
  Object.entries(S.filters).forEach(([art, v]) => {
    const s = document.createElement("span"); s.textContent = ART_NAME[art] + ": " + v.name + " ✕";
    s.onclick = () => { delete S.filters[art]; renderFilters(); startBrowse(); }; f.appendChild(s);
  });
  if (S.q) {
    const s = document.createElement("span"); s.textContent = "Suche: " + S.q + " ✕";
    s.onclick = () => { S.q = ""; $("q").value = ""; renderFilters(); startBrowse(); }; f.appendChild(s);
  }
}
function setFilter(art, val, name) { S.filters[art] = { val, name }; setTab("browse", true); renderFilters(); startBrowse(); }

function passes(it) {
  const d = +$("dur").value;
  if (d && (!it.duration || it.duration < d * 60)) return false;
  if ($("hideown").checked && it.in_whisparr) return false;
  return true;
}

function startBrowse() {
  S.gen++; S.page = 0; S.more = true; S.shown = 0; S.busy = false;
  $("grid").innerHTML = ""; $("chips").innerHTML = ""; $("lq").style.display = "none"; $("msg").textContent = "Lädt…";
  if (S.tab === "favs") return loadFavFeed();
  loadMore();
}
function loadMore(batch) {
  if (S.busy || !S.more || (S.tab !== "browse")) return;
  S.busy = true; const gen = S.gen; batch = batch || 0;
  const p = { kind: S.kind, order: $("order").value, page: String(S.page + 1) };
  if (S.q) p.q = S.q;
  Object.entries(S.filters).forEach(([art, v]) => { p[art] = v.val; p[art + "_name"] = v.name; });
  getj("/list", p).then(d => {
    if (gen !== S.gen) return;
    S.page++; S.more = !!d.more; S.busy = false;
    let added = 0;
    (d.data || []).forEach(it => { if (passes(it)) { $("grid").appendChild(card(it)); added++; } });
    S.shown += added;
    const fb = d.fallback ? "Filter wird von TPDB nicht unterstützt – Treffer per Namenssuche. " : "";
    $("msg").textContent = fb + (S.shown ? "" : (S.more ? "Suche weiter…" : "Nichts gefunden."));
    // bei strengen Filtern automatisch weiter laden, bis genug da ist
    if (S.more && added < 8 && batch < 6) return loadMore(batch + 1);
    checkSentinel();
  }).catch(e => { if (gen === S.gen) { S.busy = false; $("msg").textContent = "Fehler: " + e; } });
}
function loadFavFeed() {
  const gen = S.gen; S.more = false;
  if (!S.favs.length) { $("msg").textContent = "Noch keine Lieblingsstudios. Markiere Studios mit ★ – im Tab „Studios“ oder in der Detailansicht."; return; }
  $("msg").textContent = "Lädt neue Titel aus " + S.favs.length + " Lieblingsstudios…";
  const ch = $("chips");
  S.favs.forEach(f => {
    const c = document.createElement("span"); c.className = "chip"; c.innerHTML = esc(f.name) + " " + starHtml(f.id, f.name);
    c.onclick = () => setFilter("site", String(f.id), f.name); ch.appendChild(c);
  });
  getj("/favfeed", { kind: S.kind }).then(d => {
    if (gen !== S.gen) return;
    let n = 0; (d.data || []).forEach(it => { if (passes(it)) { $("grid").appendChild(card(it)); n++; } });
    $("msg").textContent = n ? "" : "Nichts Neues gefunden.";
  }).catch(e => { if (gen === S.gen) $("msg").textContent = "Fehler: " + e; });
}

// Listen: Studios, Darsteller, Kategorien
function startList() {
  S.gen++; S.lpage = 0; S.lmore = true; S.busy = false;
  $("grid").innerHTML = ""; $("chips").innerHTML = ""; $("lq").style.display = ""; $("msg").textContent = "Lädt…";
  loadListMore();
}
function loadListMore() {
  if (S.busy || !S.lmore) return;
  S.busy = true; const gen = S.gen; const tab = S.tab;
  const p = { p: tab, per_page: "25", page: String(S.lpage + 1) };
  if (S.lq) p.q = S.lq;
  getj("/tpdb", p).then(r => {
    if (gen !== S.gen) return;
    S.busy = false; S.lpage++;
    const items = (r && r.data) || [];
    const m = (r && r.meta) || {};
    S.lmore = m.last_page ? m.current_page < m.last_page : items.length >= 25;
    items.forEach(it => {
      const name = it.name || it.title; if (!name) return;
      const c = document.createElement("span"); c.className = "chip";
      c.innerHTML = esc(name) + (tab === "sites" ? " " + starHtml(it.id, name) : "");
      const art = tab === "sites" ? "site" : tab === "performers" ? "perf" : "tag";
      const val = art === "perf" ? [it.id, it._id].filter(x => x != null).join(",") : String(it.id);
      c.onclick = () => setFilter(art, val, name);
      $("chips").appendChild(c);
    });
    $("msg").textContent = $("chips").children.length ? "Antippen zeigt passende " + (S.kind === "movies" ? "Filme" : "Szenen") + "." : "Nichts gefunden.";
    checkSentinel();
  }).catch(e => { if (gen === S.gen) { S.busy = false; $("msg").textContent = "Fehler: " + e; } });
}
let lqT; $("lq").addEventListener("input", () => {
  clearTimeout(lqT);
  lqT = setTimeout(() => {
    const v = $("lq").value.trim();
    if (v === S.lq || (v.length === 1)) return;   // erst ab 2 Zeichen, gleiche Eingabe nicht erneut
    S.lq = v; startList();
  }, 800);
});

function setTab(tab, silent) {
  S.tab = tab;
  document.querySelectorAll("#tabs button").forEach(b => b.classList.toggle("active", b.dataset.tab === tab));
  $("opts").style.display = (tab === "browse" || tab === "favs") ? "" : "none";
  if (silent) return;
  if (tab === "browse" || tab === "favs") startBrowse(); else { S.lq = ""; $("lq").value = ""; startList(); }
}
document.querySelectorAll("#tabs button").forEach(b => b.onclick = () => setTab(b.dataset.tab));
document.querySelectorAll("#kind button").forEach(b => b.onclick = () => {
  document.querySelectorAll("#kind button").forEach(x => x.classList.toggle("active", x === b));
  S.kind = b.dataset.k; setTab(S.tab);
});
["order", "dur", "hideown"].forEach(id => $(id).addEventListener("change", startBrowse));
$("sf").addEventListener("submit", e => {
  e.preventDefault(); S.q = $("q").value.trim(); setTab("browse", true); renderFilters(); startBrowse();
});

function checkSentinel() {
  const r = $("sentinel").getBoundingClientRect();
  if (r.top < window.innerHeight + 600) { if (S.tab === "browse") loadMore(); else if (S.tab !== "favs") loadListMore(); }
}
new IntersectionObserver(es => { if (es.some(e => e.isIntersecting)) checkSentinel(); }, { rootMargin: "600px" }).observe($("sentinel"));

loadFavs().then(() => startBrowse());
</script>
</body>
</html>
DISCHTML
    chmod 644 "$DASH_DIR/discover/index.html"
    jq --arg u "http://$SERVER_IP:$P_DASHBOARD/discover/" --arg i "$ICON/whisparr.png" \
       '.apps += [{name:"Whisparr entdecken", desc:"TPDB-Suche \u2192 zu Whisparr (eigener Login)", url:$u, ping:$u, icon:$i, discover:true}]' \
       "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  else
    rm -rf "$DASH_DIR/discover"
  fi
  if [[ $LIDARR_ENABLED == true ]]; then
    local lkey; lkey=$(sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$APPDATA/lidarr/config.xml" 2>/dev/null)
    jq --arg u "http://$SERVER_IP:$P_LIDARR/" --arg i "$ICON/lidarr.png" --arg k "$lkey" \
       '.apps += [{name:"Lidarr", desc:"Musik", url:$u, ping:($u + "ping"), icon:$i, key:$k}]' \
       "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  fi
  if [[ $PLEX_ENABLED == true ]]; then
    jq --arg u "http://$SERVER_IP:$P_PLEX/web" --arg p "http://$SERVER_IP:$P_PLEX/identity" --arg i "$ICON/plex.png" \
       '.apps += [{name:"Plex", desc:"Mediaserver (zusätzlich)", url:$u, ping:$p, icon:$i}]' \
       "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  fi
  if [[ $SEARCH_WRAPPER == true ]]; then
    jq --arg u "http://$SERVER_IP:$P_WHISPARR_SEARCH/" --arg i "$ICON/prowlarr.png" \
       '.apps += [{name:"Such-Wrapper", desc:"Indexer-Stufen, deutsche Titel, Whisparr-Suche (Login wie Apps)", url:$u, ping:($u + "ping"), icon:$i}]' \
       "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  fi
  # Mit dem eingebauten Mount von InfiniDysk 2.x läuft kein rclone -> kein Eintrag
  if [[ $RCLONE_RC == true ]] && ! nd_fuse; then
    jq --arg u "http://$SERVER_IP:$P_RCLONE_RC/" --arg i "$ICON/rclone.png" --arg usr "$RC_USER" --arg k "${RC_PASS:-}" \
       '.apps += [{name:"rclone RC", desc:"Remote Control", url:$u, ping:$u, icon:$i, user:$usr, key:$k, keyLabel:"Passwort"}]' \
       "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  fi
  if [[ $NZBHYDRA_ENABLED == true ]]; then
    jq --arg u "http://$SERVER_IP:$P_NZBHYDRA/" --arg i "$ICON/nzbhydra2.png" --arg k "${NZBHYDRA_API_KEY:-}" \
       '.apps += [{name:"NZBHydra2", desc:"Indexer-Suche (aus Prowlarr)", url:$u, ping:$u, icon:$i, key:$k}]' \
       "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  fi
  if [[ $NEWZNAB_PROXY_ENABLED == true ]]; then
    jq --arg u "http://$SERVER_IP:$P_NEWZNAB_PROXY/" --arg i "$ICON/python.png" --arg k "${NEWZNAB_PROXY_API_KEY:-}" \
       '.apps += [{name:"Newznab-Proxy", desc:"Indexer mit eigenem User-Agent", url:$u, ping:($u + "ping"), icon:$i, key:$k}]' \
       "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  fi
  if [[ $AIOSTREAMS_ENABLED == true ]]; then
    # mit angelegter Konfiguration direkt deren Einstellungsseite öffnen
    _aio_cfg="stremio/configure"
    [[ -n ${AIOSTREAMS_UUID:-} ]] && _aio_cfg="stremio/$AIOSTREAMS_UUID/$AIOSTREAMS_EPW/configure"
    jq --arg u "${AIO_URL:-http://$SERVER_IP:$P_AIOSTREAMS}/$_aio_cfg" --arg i "$ICON/aiostreams.png" \
       --arg k "${AIOSTREAMS_MANIFEST:-}" \
       '.apps += [{name:"AIOStreams", desc:"Streams für Stremio / AIOStreams-App", url:$u, ping:$u, icon:$i,
                   key:$k, keyLabel:"Install-Link"}]' \
       "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  fi
  # mit Proxy: Links auf die HTTPS-Adressen
  if proxy_active; then
    local _pm='{}' _d _u
    for _d in seerr radarr sonarr prowlarr infinidysk whisparr nzbhydra newznab aiostreams "$MS_CT"; do
      _u=$(proxy_url "$_d"); [[ -n $_u ]] && _pm=$(jq --arg k "$_d" --arg u "$_u" '.[$k] = $u' <<<"$_pm")
    done
    jq --argjson pm "$_pm" --arg d "$PROXY_DOMAIN" --arg msn "$MS_LABEL" --arg msc "$MS_CT" '
       ({Seerr:"seerr", Radarr:"radarr", Sonarr:"sonarr", Prowlarr:"prowlarr", InfiniDysk:"infinidysk",
         Whisparr:"whisparr", NZBHydra2:"nzbhydra", "Newznab-Proxy":"newznab", AIOStreams:"aiostreams"} + {($msn): $msc}) as $m
       | .apps |= map(if $m[.name] and $pm[$m[.name]] then
           .url = ($pm[$m[.name]] + "/" + (if .name == "AIOStreams" then (.url | sub("^https?://[^/]+/"; "")) else "" end))
         else . end)
       | .proxy = {domain: $d}' \
       "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  fi
  jq --arg msn "$MS_LABEL" --arg msc "$MS_CT" '
     ({Seerr:"seerr", Radarr:"radarr", Sonarr:"sonarr", Prowlarr:"prowlarr", InfiniDysk:"infinidysk",
       Whisparr:"whisparr", NZBHydra2:"nzbhydra2", "Newznab-Proxy":"newznab-proxy", AIOStreams:"aiostreams"} + {($msn): $msc}) as $m
     | .apps |= map(. + (if $m[.name] then {ct: $m[.name]} else {} end))' \
     "$DASH_DIR/apps.json" > "$DASH_DIR/apps.json.tmp" && mv -f "$DASH_DIR/apps.json.tmp" "$DASH_DIR/apps.json"
  chmod 644 "$DASH_DIR/apps.json"

  cat > "$DASH_DIR/index.html" <<'HTML'
<!DOCTYPE html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Media-Stack</title>
<style>
  :root { --bg:#f4f5f7; --card:#fff; --text:#1d2129; --muted:#6b7280; --line:#e5e7eb;
          --ok:#16a34a; --bad:#dc2626; --wait:#9ca3af; --accent:#2563eb; }
  @media (prefers-color-scheme: dark) {
    :root { --bg:#0f1115; --card:#181b21; --text:#e5e7eb; --muted:#9ca3af; --line:#262a33; --accent:#60a5fa; }
  }
  * { box-sizing:border-box; }
  body { margin:0; font:15px/1.45 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif; background:var(--bg); color:var(--text); }
  main { max-width:960px; margin:0 auto; padding:24px 16px 40px; }
  header { display:flex; align-items:baseline; justify-content:space-between; gap:12px; flex-wrap:wrap; margin-bottom:16px; }
  h1 { font-size:22px; margin:0; }
  .meta { color:var(--muted); font-size:13px; }
  .mount { display:flex; align-items:center; gap:10px; background:var(--card); border:1px solid var(--line);
           border-radius:12px; padding:12px 14px; margin-bottom:16px; }
  .grid { display:grid; grid-template-columns:repeat(auto-fill,minmax(280px,1fr)); gap:14px; }
  .card { background:var(--card); border:1px solid var(--line); border-radius:12px; padding:14px; display:flex; flex-direction:column; gap:10px; }
  /* Indexer-Statistik: Kategoriefarben (geprüfte Reihenfolge, Farbe folgt dem Indexer, nicht dem Rang) */
  .ixbox { --s1:#257de0; --s2:#f47230; --s3:#00b894; --s4:#f2a600; --s5:#ee7fac; --s6:#008a17; --s7:#6a4ce2; --s8:#ec4647; --other:#9ca3af; }
  @media (prefers-color-scheme: dark) {
    .ixbox { --s1:#338ced; --s2:#e76624; --s3:#00a888; --s4:#d28e05; --s5:#e24d8b; --s6:#0aac23; --s7:#9887ef; --s8:#eb6263; --other:#6b7280; } }
  .ixbox .ixhead { display:flex; align-items:center; gap:8px; flex-wrap:wrap; }
  .ixbox .ixhead .seg button { padding:4px 10px; font-size:13px; }
  .ixbox .ixhead .seg button.on { background:var(--accent); color:#fff; border-color:var(--accent); }
  .ixbar { display:flex; height:22px; gap:2px; border-radius:4px; overflow:hidden; }
  .ixbar span { display:block; height:100%; min-width:3px; }
  .ixrow { display:grid; grid-template-columns:110px 1fr; align-items:center; gap:10px; font-size:13px; }
  .ixrow .lab { color:var(--muted); }
  .ixleg { display:flex; flex-wrap:wrap; gap:4px 14px; font-size:12px; color:var(--muted); }
  .ixleg i, .ixtab i { display:inline-block; width:10px; height:10px; border-radius:2px; margin-right:6px; vertical-align:-1px; }
  .ixtab { width:100%; border-collapse:collapse; font-size:13px; }
  .ixtab th { text-align:right; color:var(--muted); font-weight:500; padding:4px 6px; border-bottom:1px solid var(--line); }
  .ixtab td { text-align:right; padding:5px 6px; border-bottom:1px solid var(--line); font-variant-numeric:tabular-nums; }
  .ixtab th:first-child, .ixtab td:first-child { text-align:left; }
  .ixtip { position:fixed; pointer-events:none; background:var(--card); color:var(--text); border:1px solid var(--line);
           border-radius:6px; padding:5px 8px; font-size:12px; box-shadow:0 4px 14px rgba(0,0,0,.2); z-index:50; display:none; }
  .top { display:flex; align-items:center; gap:12px; }
  .top img { width:40px; height:40px; border-radius:8px; object-fit:contain; }
  .name { font-weight:600; font-size:16px; }
  .desc { color:var(--muted); font-size:13px; }
  .dot { width:10px; height:10px; border-radius:50%; background:var(--wait); flex:none; margin-left:auto; }
  .dot.ok { background:var(--ok); } .dot.bad { background:var(--bad); }
  .mount .dot { margin-left:0; }
  a.open { color:var(--accent); text-decoration:none; font-size:14px; word-break:break-all; }
  a.open:hover { text-decoration:underline; }
  .key { display:flex; align-items:center; gap:6px; border-top:1px solid var(--line); padding-top:10px; }
  .key code { flex:1; font:13px ui-monospace,SFMono-Regular,Menlo,monospace; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
  .key .label { color:var(--muted); font-size:12px; }
  button { border:1px solid var(--line); background:transparent; color:var(--text); border-radius:8px; padding:4px 8px; font-size:13px; cursor:pointer; }
  button:hover { border-color:var(--accent); }
  footer { color:var(--muted); font-size:12px; margin-top:20px; text-align:center; }
  .ops { display:flex; align-items:center; gap:8px; flex-wrap:wrap; background:var(--card); border:1px solid var(--line);
         border-radius:12px; padding:10px 14px; margin-bottom:16px; }
  .ops #ver { flex:1; min-width:160px; font-size:14px; }
  .ops #ver.upd { color:var(--accent); font-weight:600; }
  button.primary { border-color:var(--accent); color:var(--accent); }
  button:disabled { opacity:.5; cursor:default; }
  h2.sys { font-size:15px; color:var(--muted); font-weight:600; margin:22px 0 10px; }
  .card .info { color:var(--muted); font-size:13px; }
  #ndcard .row { display:flex; gap:8px; align-items:center; flex-wrap:wrap; }
  #ndcard select { flex:1; min-width:180px; padding:6px 8px; border:1px solid var(--line); border-radius:8px; background:var(--bg); color:var(--text); font-size:14px; }
  #ndcard ul { margin:0; padding-left:18px; font-size:13px; color:var(--muted); }
  #ndcard li.bad { color:var(--bad); }
  .card ul { margin:0; padding-left:18px; font-size:13px; }
  .card li.error { color:var(--bad); } .card li.warning { color:var(--accent); }
  .dot.warn { background:var(--accent); }
  .acts { display:none; justify-content:flex-end; align-items:center; gap:8px; }
  .imgupd { font-size:12px; color:var(--accent); border:1px solid var(--accent); border-radius:999px; padding:1px 8px; }
  body.agent .acts { display:flex; }
  .console { background:#0b0d11; color:#d1d5db; border:1px solid var(--line); border-radius:12px; margin-bottom:16px; overflow:hidden; }
  .chead { display:flex; align-items:center; gap:8px; padding:8px 12px; border-bottom:1px solid #262a33; font-size:14px; }
  .chead span { flex:1; } .chead button { color:#d1d5db; }
  .console pre { margin:0; padding:10px 12px; max-height:55vh; overflow:auto; font:12px/1.4 ui-monospace,SFMono-Regular,Menlo,monospace; white-space:pre-wrap; word-break:break-word; }
  [hidden] { display:none !important; }
  nav.tabs { display:flex; gap:4px; align-items:center; border-bottom:1px solid var(--line); margin-bottom:16px; flex-wrap:wrap; }
  nav.tabs button { border:0; border-bottom:2px solid transparent; border-radius:0; background:none; padding:8px 12px; color:var(--muted); font-size:15px; }
  nav.tabs button.on { color:var(--text); border-bottom-color:var(--accent); font-weight:600; }
  nav.tabs .vers { margin-left:auto; font-size:13px; color:var(--muted); }
  nav.tabs .vers.upd { color:var(--accent); font-weight:600; }
  .needagent { display:none; }
  body.agent .needagent { display:inline-block; }
  .sgroups { display:flex; gap:6px; flex-wrap:wrap; padding:10px 14px 0; }
  .sgroups button.on { border-color:var(--accent); color:var(--accent); }
  .settings .warn { grid-column:2; color:var(--bad); font-size:12px; }
  .settings .chg { background:rgba(255,180,0,.08); border-radius:6px; }
  .settings .chead .note { flex:0 1 auto; font-size:12px; color:var(--muted); }
  .settings textarea { padding:6px 8px; border:1px solid var(--line); border-radius:8px; background:var(--bg); color:var(--text); font:13px ui-monospace,Menlo,monospace; min-height:54px; }
  .settings select, .settings input[type=number] { padding:6px 8px; border:1px solid var(--line); border-radius:8px; background:var(--bg); color:var(--text); font-size:14px; }
  .settings .multi { display:flex; flex-direction:column; gap:2px; font-size:13px; }
  .settings .multi label { display:flex; gap:6px; margin:0; }
  .settings .credrow { display:grid; grid-template-columns:minmax(110px,170px) 1fr auto; gap:6px; align-items:center; margin:4px 0; }
  .settings .credrow code { font-size:11px; color:var(--muted); }
  .settings table.subs { border-collapse:collapse; font-size:13px; }
  .settings table.subs td { padding:2px 6px; }
  .settings table.subs input[type=text] { width:110px; }
  #wdlog { font-size:13px; padding-left:18px; }
  .settings { background:var(--card); border:1px solid var(--line); border-radius:12px; margin-bottom:16px; }
  .settings form { padding:4px 14px; }
  .settings fieldset { border:0; border-top:1px solid var(--line); padding:10px 0; margin:0; }
  .settings legend { font-weight:600; font-size:14px; padding:0; }
  .settings label { display:grid; grid-template-columns:minmax(140px,220px) 1fr; gap:4px 12px; align-items:center; margin:8px 0; font-size:14px; }
  .settings input[type=text], .settings input[type=password] { padding:6px 8px; border:1px solid var(--line); border-radius:8px; background:var(--bg); color:var(--text); font-size:14px; }
  .settings .help { grid-column:2; color:var(--muted); font-size:12px; }
  .settings .lock { grid-column:2; color:var(--accent); font-size:12px; }
  .srow { display:flex; gap:8px; align-items:center; justify-content:flex-end; padding:10px 14px; border-top:1px solid var(--line); }
  .srow .err { flex:1; color:var(--bad); font-size:13px; }
  dialog { border:1px solid var(--line); border-radius:12px; background:var(--card); color:var(--text); padding:18px; width:min(340px,90vw); }
  dialog::backdrop { background:rgba(0,0,0,.45); }
  dialog input { width:100%; margin:4px 0 10px; padding:8px; border:1px solid var(--line); border-radius:8px; background:var(--bg); color:var(--text); font-size:15px; }
  dialog .err { color:var(--bad); font-size:13px; min-height:18px; }
  dialog .row { display:flex; justify-content:flex-end; gap:8px; }
</style>
</head>
<body>
<main>
  <header>
    <h1>Media-Stack</h1>
    <span class="meta" id="meta"></span>
  </header>
  <nav class="tabs" id="tabs">
    <button data-tab="overview" class="on">Übersicht</button>
    <button data-tab="system">System</button>
    <button data-tab="log" class="needagent">Protokoll</button>
    <button data-tab="settings" class="needagent">Einstellungen</button>
    <span class="vers" id="ver"></span>
  </nav>
  <dialog id="login">
    <form method="dialog" id="lform">
      <b>Anmelden</b><div class="desc" style="margin:4px 0 12px">Admin-Login der Apps</div>
      <label class="desc">Benutzer</label><input id="luser" autocomplete="username" autocapitalize="none" autocorrect="off" spellcheck="false">
      <label class="desc">Passwort</label><input id="lpass" type="password" autocomplete="current-password">
      <div class="err" id="lerr"></div>
      <div class="row"><button value="cancel" formnovalidate>Abbrechen</button><button class="primary" id="lok" value="ok">Anmelden</button></div>
    </form>
  </dialog>

  <section class="tab" id="tab-overview">
    <div class="mount"><span class="dot" id="mdot"></span><span id="mtext">rclone-Mount: Status wird geladen …</span></div>
    <div class="grid" id="grid"></div>
  </section>

  <section class="tab" id="tab-system" hidden>
    <div class="ops" id="ops" hidden>
      <span id="opsinfo">Aktionen</span>
      <button data-act="self-update" title="Script von GitHub holen, danach Update">Self-Update</button>
      <button data-act="update" title="Geänderte Einstellungen übernehmen (ohne Image-Download)">Update</button>
      <button data-act="full-update" title="Alle Images neu laden, Container mit neuem Image neu anlegen">Full-Update</button>
      <button data-act="doctor" title="rclone-Mount prüfen und automatisch reparieren">Doctor</button>
      <button data-act="infinidysk-upgrade" id="ndup" hidden title="InfiniDysk 1.x → 2.x, Konfiguration wird übernommen">InfiniDysk 2.x</button>
      <button data-act="infinidysk-rollback" id="ndrb" hidden title="Zurück zu InfiniDysk 1.x">InfiniDysk 1.x</button>
      <button id="logout" hidden>Abmelden</button>
    </div>
    <h2 class="sys" id="ixtitle" hidden>Indexer</h2>
    <div class="card ixbox" id="ixbox" hidden>
      <div class="ixhead"><span class="meta" id="ixsum"></span>
        <span class="seg" id="ixdays" style="margin-left:auto"><button data-d="1">24 h</button><button data-d="7" class="on">7 Tage</button><button data-d="30">30 Tage</button></span></div>
      <div class="ixrow"><span class="lab">API-Aufrufe</span><div class="ixbar" id="ixq"></div></div>
      <div class="ixrow"><span class="lab">Grabs</span><div class="ixbar" id="ixg"></div></div>
      <div class="ixleg" id="ixleg"></div>
      <div style="overflow-x:auto"><table class="ixtab" id="ixtab"></table></div>
    </div>
    <div class="ixtip" id="ixtip"></div>
    <h2 class="sys" id="systitle" hidden>System</h2>
    <div class="grid" id="sysgrid"><div class="card" id="ndcard" hidden></div><div class="card" id="wdcard" hidden></div></div>
  </section>

  <section class="tab" id="tab-log" hidden>
    <div class="console" id="console">
      <div class="chead"><span id="ctitle">Noch keine Aktion gelaufen</span><button id="creload">Neu laden</button></div>
      <pre id="clog"></pre>
    </div>
    <div class="card"><div class="name">Watchdog – letzte Eingriffe</div><ul id="wdlog"></ul></div>
  </section>

  <section class="tab" id="tab-settings" hidden>
    <div class="settings" id="settings">
      <div class="chead"><span>Einstellungen</span><span class="note" id="snote"></span></div>
      <div class="sgroups" id="sgroups"></div>
      <form id="sform"></form>
      <div class="srow">
        <span class="err" id="serr"></span>
        <button id="shist" type="button">Verlauf</button>
        <button id="smigrate" type="button" hidden>Aus mediastack.conf übernehmen</button>
        <button id="ssave" class="primary" type="button">Prüfen &amp; anwenden</button>
      </div>
    </div>
  </section>

  <footer id="foot">Status wird vom Server jede Minute geprüft</footer>
</main>
<script>
const MASK = '••••••••••••••••';
const grid = document.getElementById('grid');

function copyText(t) {
  if (navigator.clipboard && window.isSecureContext) return navigator.clipboard.writeText(t);
  const ta = document.createElement('textarea'); ta.value = t; ta.style.position = 'fixed'; ta.style.opacity = '0';
  document.body.appendChild(ta); ta.select(); try { document.execCommand('copy'); } finally { ta.remove(); }
  return Promise.resolve();
}

function card(a, i) {
  const el = document.createElement('div'); el.className = 'card';
  el.innerHTML = `
    <div class="top"><img alt="" src="${a.icon}" onerror="this.style.visibility='hidden'">
      <div><div class="name"></div><div class="desc"></div></div><span class="dot" id="d${i}" title="wird geprüft"></span></div>
    <a class="open" target="_blank" rel="noopener"></a>`;
  el.querySelector('.name').textContent = a.name;
  el.querySelector('.desc').textContent = a.desc;
  const link = el.querySelector('a.open'); link.href = a.url; link.textContent = a.url;
  if (a.ct) {
    el.dataset.ct = a.ct;
    const r = document.createElement('div'); r.className = 'acts';
    const b = document.createElement('button'); b.textContent = '↻ Neu starten';
    b.onclick = () => restart(a, b);
    r.appendChild(b); el.appendChild(r);
  }
  if (a.user) {
    const u = document.createElement('div'); u.className = 'key';
    u.innerHTML = '<span class="label">Benutzer</span><code></code>';
    u.querySelector('code').textContent = a.user;
    el.appendChild(u);
  }
  if (a.key) {
    const k = document.createElement('div'); k.className = 'key';
    k.innerHTML = '<span class="label"></span><code></code><button class="show" title="Anzeigen">👁</button><button class="copy">Kopieren</button>';
    k.querySelector('.label').textContent = a.keyLabel || 'API-Key';
    const code = k.querySelector('code'); code.textContent = MASK;
    k.querySelector('.show').onclick = () => { code.textContent = code.textContent === MASK ? a.key : MASK; };
    const cb = k.querySelector('.copy');
    cb.onclick = () => copyText(a.key).then(() => { cb.textContent = 'Kopiert ✓'; setTimeout(() => cb.textContent = 'Kopieren', 1500); });
    el.appendChild(k);
  }
  return el;
}

// Status kommt vollständig vom Server (status.json, minütlich erzeugt).
// Kein Zugriff vom Browser auf die Apps -> funktioniert auch über HTTPS/Proxy.
async function refreshStatus(apps) {
  const dot = document.getElementById('mdot'), txt = document.getElementById('mtext');
  let s;
  try { s = await (await fetch('status.json', { cache: 'no-store' })).json(); }
  catch {
    dot.className = 'dot'; txt.textContent = 'Status: noch keine Prüfung vorhanden';
    apps.forEach((a, i) => { const d = document.getElementById('d' + i); d.className = 'dot'; d.title = 'unbekannt'; });
    return;
  }
  const when = new Date(s.checked), age = (Date.now() - when.getTime()) / 1000, stale = age > 300;
  const whenTxt = when.toLocaleString('de-DE');
  apps.forEach((a, i) => {
    const d = document.getElementById('d' + i), up = s.apps ? s.apps[a.name] : undefined;
    if (stale || up === undefined) { d.className = 'dot'; d.title = 'unbekannt'; return; }
    d.className = 'dot ' + (up ? 'ok' : 'bad'); d.title = up ? 'online' : 'nicht erreichbar';
  });
  dot.className = 'dot ' + (stale ? '' : (s.mount_ok ? 'ok' : 'bad'));
  txt.textContent = s.mount_ok ? `rclone-Mount ${s.path}: in Ordnung · geprüft ${whenTxt}`
                               : `rclone-Mount ${s.path}: ${s.detail || 'Problem'} · geprüft ${whenTxt}`;
  document.getElementById('foot').textContent = stale
    ? `Status veraltet (letzte Prüfung ${whenTxt}) – läuft der Status-Job auf dem Server?`
    : 'Status wird vom Server jede Minute geprüft';
}

fetch('apps.json', { cache: 'no-store' }).then(r => r.json()).then(cfg => {
  document.getElementById('meta').textContent = `mediastack ${cfg.version} · ${cfg.platform} · erzeugt ${cfg.generated}`;
  cfg.apps.forEach((a, i) => grid.appendChild(card(a, i)));
  refreshStatus(cfg.apps);
  setInterval(() => refreshStatus(cfg.apps), 30000);
});

// ---- Aktionen (Agent unter /api/, nur LAN, Admin-Login) ----------------------
let token = null;
try { token = sessionStorage.getItem('mstok'); } catch {}
const $ = id => document.getElementById(id);
const strip = t => t.replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '').replace(/\r/g, '');
const NAMES = { 'self-update': 'Self-Update', update: 'Update', 'full-update': 'Full-Update', doctor: 'Doctor', 'update-ct': 'Container-Update',
                'conf-migrate': 'Übernahme aus mediastack.conf', 'mediaserver-emby': 'Wechsel zu Emby',
                'mediaserver-jellyfin': 'Wechsel zu Jellyfin', 'infinidysk-upgrade': 'Upgrade auf InfiniDysk 2.x',
                'infinidysk-rollback': 'Zurück zu InfiniDysk 1.x', 'infinidysk-version': 'InfiniDysk-Version' };

function setToken(t) {
  token = t;
  try { t ? sessionStorage.setItem('mstok', t) : sessionStorage.removeItem('mstok'); } catch {}
  $('logout').hidden = !t;
}

async function api(method, path, body) {
  const h = { 'X-Mediastack': '1' };
  if (body) h['Content-Type'] = 'application/json';
  if (token) h['X-Auth-Token'] = token;
  const r = await fetch('/api' + path, { method, headers: h, cache: 'no-store', body: body ? JSON.stringify(body) : undefined });
  let j = {}; try { j = await r.json(); } catch {}
  if (r.status === 401 && path !== '/login') setToken(null);
  return Object.assign({ status: r.status }, j);
}

function login() {
  return new Promise(resolve => {
    const d = $('login'); $('lerr').textContent = ''; $('lpass').value = '';
    d.showModal(); ($('luser').value ? $('lpass') : $('luser')).focus();
    $('lform').onsubmit = async ev => {
      if (ev.submitter && ev.submitter.value === 'cancel') return;
      ev.preventDefault(); $('lok').disabled = true; $('lerr').textContent = '';
      try {
        const r = await api('POST', '/login', { user: $('luser').value.trim(), pass: $('lpass').value });
        if (r.token) { setToken(r.token); d.close(); resolve(true); }
        else $('lerr').textContent = r.error || 'Anmeldung fehlgeschlagen';
      } catch { $('lerr').textContent = 'Agent nicht erreichbar'; }
      $('lok').disabled = false;
    };
    d.onclose = () => { if (!token) resolve(false); };
  });
}

async function withAuth(fn) {
  if (!token && !(await login())) return null;
  let r = await fn();
  if (r.status === 401 && (await login())) r = await fn();
  return r;
}

async function restart(a, b, label = '↻ Neu starten', ask = `${a.name} neu starten?`) {
  if (!confirm(ask)) return;
  b.disabled = true; b.textContent = 'Startet neu …';
  try {
    const r = await withAuth(() => api('POST', '/restart', { container: a.ct }));
    if (r && r.self) { setToken(null); b.textContent = 'Agent startet neu …'; setTimeout(() => location.reload(), 8000); return; }
    b.textContent = !r ? label : r.ok ? 'Erledigt ✓' : 'Fehler: ' + (r.error || r.status);
  } catch { b.textContent = 'Agent nicht erreichbar'; }
  setTimeout(() => { b.textContent = label; b.disabled = false; info(); }, 3000);
}

// ---- System-Karten (ohne Weboberfläche) ----------------------------------------
const SYS = {
  'mediastack-proxy':  { name: 'Proxy (Traefik)', desc: 'HTTPS für die Dienste, nur LAN',
                         btn: '↻ Neu starten', ask: 'Proxy neu starten? (neuer Zertifikatsversuch)' },
  'mediastack-themes': { name: 'Theme-Musik', desc: 'theme.mp3 für Filme und Serien', icon: 'icons/music.svg',
                         btn: '♪ Jetzt scannen', ask: 'Theme-Scan jetzt starten?' },
  'mediastack-backdrops': { name: 'Theme-Videos', desc: 'Hintergrund-Videos aus Filmen und Serien', icon: '',
                         btn: '▶ Jetzt starten', ask: 'Theme-Videos jetzt erzeugen (ohne Zeitfenster, max. Titel pro Nacht)?' },
  'plex-watchlist':    { name: 'Plex-Watchlist', desc: 'Watchlist → Anfrage in Seerr', icon: '',
                         btn: '⟳ Jetzt abgleichen', ask: 'Plex-Watchlist jetzt abgleichen?' },
  'mediastack-agent':  { name: 'Dashboard-Agent', desc: 'Aktionen, Versions- und Image-Check', icon: '',
                         btn: '↻ Neu starten', ask: 'Agent neu starten? Du musst dich danach neu anmelden.' },
};
function ago(t) {
  const m = Math.round((Date.now() / 1000 - t) / 60);
  return m < 1 ? 'gerade eben' : m < 60 ? `vor ${m} Min` : m < 1440 ? `vor ${Math.round(m / 60)} Std` : `vor ${Math.round(m / 1440)} Tagen`;
}
const OPEN = new Set();          // aufgeklappte Details über Neuzeichnen hinweg merken
function renderSystem(sys) {
  const g = $('sysgrid');
  g.querySelectorAll('.card:not(#wdcard):not(#ndcard)').forEach(e => e.remove());
  const names = Object.keys(sys || {}).filter(c => SYS[c]);
  if (names.length) $('systitle').hidden = false;
  names.forEach(c => {
    const d = SYS[c], s = sys[c], el = document.createElement('div');
    el.className = 'card'; el.dataset.ct = c;
    el.innerHTML = `<div class="top"><div><div class="name"></div><div class="desc"></div></div>
      <span class="dot ${s.running ? 'ok' : 'bad'}" title="${s.running ? 'läuft' : 'gestoppt'}"></span></div>
      <div class="info"></div>`;
    el.querySelector('.name').textContent = d.name;
    el.querySelector('.desc').textContent = d.desc;
    let txt = s.running ? 'läuft' : 'gestoppt';
    const sm = s.summary;
    if (sm && c === 'plex-watchlist') {
      txt = sm.t ? `zuletzt ${ago(sm.t)} · ${sm.count} auf der Watchlist · ${sm.requested} angefragt · alle ${Math.round(sm.interval / 60)} Min.`
                 : 'erster Abgleich in Kürze';
      if (sm.error) txt += ` · ${sm.error}`;
    } else if (sm && c === 'mediastack-backdrops') {
      const lr = sm.last_run;
      txt = `${sm.present} von ${sm.total} mit Video · ${sm.gpu ? 'GPU' : 'CPU'} · nachts ${sm.window}, max. ${sm.per_night}` +
            (lr ? ` · letzter Lauf ${ago(lr.t)}: ${lr.new} neu, ${lr.open} offen` : ' · noch kein Lauf') +
            (sm.error ? ` · ${sm.error} Fehler` : '');
    } else if (sm) txt = `Letzter Lauf ${ago(sm.t)} · ${sm.present + sm.new} Themes · ${sm.none} ohne Theme` +
                  (sm.error ? ` · ${sm.error} Fehler` : '') + (sm.missing ? ` · ${sm.missing} Ordner fehlen` : '');
    else if (s.started && s.running) txt = 'läuft seit ' + new Date(s.started).toLocaleString('de-DE');
    if (c === 'mediastack-proxy') {
      const min = s.certs.length ? Math.min(...s.certs.map(x => x.days)) : null;
      const lvl = !s.running || (!s.certs.length && s.error) ? 'bad' : (!s.certs.length || min < 14) ? 'warn' : 'ok';
      const dot = el.querySelector('.dot'); dot.className = 'dot ' + lvl;
      dot.title = { ok: 'Zertifikat gültig', warn: 'kein/bald ablaufendes Zertifikat', bad: 'Fehler' }[lvl];
      txt = `${s.running ? 'läuft' : 'gestoppt'} · ${s.ip} · ${s.challenge === 'tls' ? 'TLS-ALPN-01' : 'DNS-01 (' + s.provider + ')'}`;
      const ul = document.createElement('ul');
      if (!s.certs.length) { const li = document.createElement('li'); li.className = s.error ? 'error' : 'warning';
        li.textContent = s.error ? 'Noch kein Zertifikat' : s.challenge === 'tls' ? 'Noch kein Zertifikat – Traefik holt es beim ersten Aufruf' : 'Noch kein Zertifikat – Traefik holt es beim Start, DNS-01 braucht 1–3 Minuten'; ul.appendChild(li); }
      s.certs.forEach(x => { const li = document.createElement('li'); li.className = x.days < 14 ? 'warning' : '';
        li.textContent = `${x.names.join(', ')} · gültig bis ${new Date(x.expires * 1000).toLocaleDateString('de-DE')} (noch ${x.days} Tage)`; ul.appendChild(li); });
      el.appendChild(ul);
      if (s.error) { const d = document.createElement('details'); d.className = 'info';
        const su = document.createElement('summary'); su.textContent = 'Letzter Fehler'; d.appendChild(su);
        const pre = document.createElement('div'); pre.textContent = s.error.text; d.appendChild(pre); el.appendChild(d); }
    }
    el.querySelector('.info').textContent = txt;
    if (sm) {
      const add = (label, rows) => {
        if (!rows.length) return;
        const d = document.createElement('details'); d.className = 'info';
        const su = document.createElement('summary'); su.textContent = `${label} (${rows.length})`; d.appendChild(su);
        d.open = OPEN.has(c + label); d.ontoggle = () => d.open ? OPEN.add(c + label) : OPEN.delete(c + label);
        const ul = document.createElement('ul'); rows.forEach(t => { const li = document.createElement('li'); li.textContent = t; ul.appendChild(li); });
        d.appendChild(ul); el.appendChild(d);
      };
      add('Fehler', (sm.errors || []).map(e => `${e.title}: ${e.why || 'unbekannt'}`));
      add('Ordner fehlen', (sm.missing_list || []).map(m => `${m.title} – ${m.path}`));
      add('Ohne Theme', sm.nones || []);
      add('Zuletzt angefragt', sm.recent || []);
    }
    const r = document.createElement('div'); r.className = 'acts';
    const b = document.createElement('button'); b.textContent = d.btn;
    b.onclick = () => restart({ name: d.name, ct: c }, b, d.btn, d.ask);
    r.appendChild(b); el.appendChild(r); g.appendChild(el);
  });
}

let polling = false;
function busy(on) { document.querySelectorAll('[data-act]').forEach(b => b.disabled = on); }

async function follow(action) {
  if (polling) { showTab('log'); return; }
  polling = true; busy(true);
  const pre = $('clog'), title = $('ctitle');
  showTab('log'); pre.textContent = ''; title.textContent = `${NAMES[action] || action} läuft …`;
  let off = 0, done = 0, lost = 0;
  while (polling) {
    try {
      const r = await api('GET', '/log?offset=' + off);
      if (r.status === 401) { title.textContent = 'Anmeldung abgelaufen'; if (!(await login())) break; continue; }
      if (r.status !== 200) throw new Error(r.status);
      lost = 0;
      if (r.offset < off) pre.textContent = '';
      if (r.data) {
        const end = pre.scrollTop + pre.clientHeight >= pre.scrollHeight - 20;
        pre.textContent += strip(r.data);
        if (end) pre.scrollTop = pre.scrollHeight;
      }
      off = r.offset;
      const j = r.job || {};
      if (j.running) { done = 0; title.textContent = `${NAMES[j.action] || j.action} läuft …`; }
      else if (j.rc !== null && j.rc !== undefined && ++done >= 2) {
        title.textContent = j.rc === 0 ? `${NAMES[j.action] || j.action} fertig ✓` : `${NAMES[j.action] || j.action} beendet mit Fehler (Exit ${j.rc})`;
        break;
      }
    } catch {
      // Während eines Updates werden Dashboard/Agent neu angelegt – kurz warten
      title.textContent = ++lost > 3 ? 'Verbindung unterbrochen – Dashboard startet evtl. neu …' : title.textContent;
    }
    await new Promise(res => setTimeout(res, 1500));
  }
  polling = false; busy(false); info();
}

async function run(action) {
  const warn = { 'self-update': 'Script von GitHub holen und danach ein Update ausführen?',
                 update: 'Update ausführen? Geänderte Einstellungen werden übernommen (ohne Image-Download).',
                 'full-update': 'Full-Update ausführen? Alle Images werden neu geladen, Container mit neuem Image neu angelegt.',
                 doctor: 'Doctor ausführen? Gefundene Mount-Probleme werden automatisch repariert.',
                 'infinidysk-upgrade': 'Upgrade auf InfiniDysk 2.x?\n\nInfiniDysk wird angehalten, die Konfiguration kopiert und von 2.x übernommen (1.x bleibt als Rückweg). ' +
                   'rclone wird durch den eingebauten Mount ersetzt (Unraid: rclone bleibt). Schlägt die Prüfung danach fehl, läuft automatisch wieder 1.x. Streams sind kurz unterbrochen.',
                 'infinidysk-rollback': 'Zurück zu InfiniDysk 1.x?\n\nEs gilt wieder die Konfiguration von vor dem Upgrade; was unter 2.x neu hinzukam, wird nicht übernommen.' };
  if (!confirm(warn[action])) return;
  try {
    const r = await withAuth(() => api('POST', '/run', { action }));
    if (!r) return;
    if (r.ok || r.status === 409) follow(action);
    else alert(r.error || 'Fehler ' + r.status);
  } catch { alert('Agent nicht erreichbar'); }
}

async function info() {
  let r;
  try { r = await api('GET', '/info'); } catch { return; }
  if (r.status !== 200) return;              // kein Agent (z. B. über Reverse Proxy) -> keine Knöpfe
  document.body.classList.add('agent'); $('ops').hidden = false; $('logout').hidden = !token;
  const v = $('ver');
  if (r.update) { v.className = 'vers upd'; v.textContent = `Update verfügbar: ${r.local} → ${r.remote}`; }
  else { v.className = 'vers'; v.textContent = `Script ${r.local || '?'}` + (r.remote ? ' · aktuell' : ' · GitHub nicht erreichbar'); }
  $('ndup').hidden = r.nd_ver === 2; $('ndrb').hidden = r.nd_ver !== 2;
  renderSystem(r.system);
  renderNd(r);
  // Image-Updates
  const im = r.images || {}, upd = (im.items || []).filter(i => i.update);
  document.querySelectorAll('.imgupd').forEach(e => e.remove());
  if (im.checked) {
    v.textContent += upd.length ? ` · ${upd.length} Image-Update${upd.length > 1 ? 's' : ''}` : ' · Images aktuell';
    if (upd.length) v.className = 'vers upd';
    v.title = 'Images geprüft: ' + new Date(im.checked * 1000).toLocaleString('de-DE') +
              (upd.length ? '\nNeu: ' + upd.map(i => i.container).join(', ') : '');
    upd.forEach(i => {
      const card = document.querySelector(`.card[data-ct="${i.container}"] .acts`);
      if (card) { const s = document.createElement('span'); s.className = 'imgupd'; s.textContent = 'Image-Update'; card.prepend(s); }
    });
  } else if (im.busy) v.textContent += ' · Images werden geprüft …';
  const j = r.job || {};
  if (j.running && !polling && token) follow(j.action);
  if (!window.__tabInit) { window.__tabInit = true; const t = location.hash.slice(1);
    if (['system', 'log', 'settings'].includes(t)) showTab(t, false); }
  else if (j.running) { busy(true); v.textContent += ` · ${NAMES[j.action] || j.action} läuft`; }
}


// ---- InfiniDysk 2.x: Versionsauswahl (GET /api/infinidysk, ab API 4) ---------------
const ND_KIND = { channel: '', release: '', pre: ' (Vorabversion)' };
let ndLast = null;
function ndLabel(o) {
  const st = o.status === 'ok' ? ' ✓ stabil' : o.status === 'bad' ? ' ✗ startete nicht' : '';
  const name = o.tag === 'latest' ? `latest – neuestes Release${o.resolves ? ' (' + o.resolves + ')' : ''}`
             : o.tag === 'nightly' ? 'nightly – täglicher Build' : o.tag + ND_KIND[o.kind];
  return name + (o.running ? ' · läuft' : '') + st;
}
async function renderNd(info, refresh = false) {
  const el = $('ndcard');
  if (info.nd_ver !== 2 || (info.api || 0) < 4) { el.hidden = true; return; }
  el.hidden = false; $('systitle').hidden = false;
  if (!el.dataset.init) {
    el.dataset.init = 1;
    el.innerHTML = `<div class="top"><div><div class="name">InfiniDysk-Version</div>
      <div class="desc">Version wählen: wird geladen, gestartet und geprüft – startet sie nicht, läuft wieder die letzte stabile</div></div>
      <span class="dot"></span></div>
      <div class="info nd-cur"></div>
      <div class="row"><select class="nd-sel"></select><button class="nd-go" data-act="infinidysk-version">Installieren &amp; testen</button>
      <button class="nd-ref" title="Liste von ghcr.io neu laden">↻</button></div>
      <div class="info nd-note"></div><ul class="nd-hist"></ul>`;
    el.querySelector('.nd-go').onclick = ndInstall;
    el.querySelector('.nd-ref').onclick = () => renderNd(info, true);
  }
  if (!token) {
    el.querySelector('.nd-cur').textContent = 'Anmelden, um die Versionen zu laden.';
    el.querySelector('.nd-sel').innerHTML = ''; el.querySelector('.nd-go').textContent = 'Anmelden';
    return;
  }
  let r;
  try { r = await api('GET', '/infinidysk' + (refresh ? '?refresh=1' : '')); } catch { return; }
  if (r.status !== 200) return;
  ndLast = r; el.querySelector('.nd-go').textContent = 'Installieren & testen';
  const run = r.running || {}, stb = r.stable || {};
  el.querySelector('.dot').className = 'dot ' + (run.running ? 'ok' : 'bad');
  el.querySelector('.nd-cur').textContent =
    `Gewählt: ${r.target || '?'} · läuft: ${run.version || '?'}` + (stb.version ? ` · stabil: ${stb.version}` + (stb.since ? ` (seit ${stb.since})` : '') : '') +
    (r.auto_update ? ' · Full-Update aktualisiert mit' : ' · nicht bei Full-Update');
  const sel = el.querySelector('.nd-sel'), keep = sel.value || r.target;
  sel.innerHTML = '';
  (r.options || []).forEach(o => { const op = document.createElement('option'); op.value = o.tag; op.textContent = ndLabel(o); sel.appendChild(op); });
  if ([...sel.options].some(o => o.value === keep)) sel.value = keep;
  sel.disabled = !!r.image_fixed;
  el.querySelector('.nd-go').disabled = !!r.image_fixed || (r.job || {}).running;
  el.querySelector('.nd-note').textContent = r.image_fixed ? 'IMG_INFINIDYSK2 ist in der mediastack.conf fest gesetzt – Auswahl gesperrt.'
    : r.error ? r.error : (r.checked ? 'Liste von ghcr.io, ' + ago(r.checked) : '');
  const ul = el.querySelector('.nd-hist'); ul.innerHTML = '';
  (r.history || []).slice(0, 5).forEach(h => {
    const li = document.createElement('li'); li.className = h.ok ? '' : 'bad';
    li.textContent = `${h.at} · ${h.tag} (${h.version}) · ${h.ok ? 'stabil' : 'Rollback' + (h.why ? ': ' + h.why : '')}`;
    ul.appendChild(li);
  });
}
async function ndInstall() {
  if (!token) { if (await login()) info(); return; }
  const v = $('ndcard').querySelector('.nd-sel').value;
  if (!v) return;
  const o = ((ndLast || {}).options || []).find(x => x.tag === v) || {};
  if (!confirm(`InfiniDysk ${v} installieren?\n\nDie Konfiguration wird gesichert, das Image geladen und gestartet. Startet es nicht sauber, ` +
               `kommen die letzte stabile Version und die gesicherte Konfiguration automatisch zurück.` +
               (o.status === 'bad' ? '\n\nAchtung: diese Version startete beim letzten Versuch nicht.' : '') +
               (o.kind === 'pre' || v === 'nightly' ? '\n\nVorab-/Nightly-Builds können die Datenbank umbauen – zurück auf eine ältere Version klappt dann evtl. nicht.' : '') +
               '\n\nStreams sind kurz unterbrochen.')) return;
  try {
    const r = await withAuth(() => api('POST', '/run', { action: 'infinidysk-version', version: v }));
    if (!r) return;
    if (r.ok || r.status === 409) follow('infinidysk-version');
    else alert(r.error || 'Fehler ' + r.status);
  } catch { alert('Agent nicht erreichbar'); }
}

// ---- Watchdog-Karte (watchdog.json, alle 5 Min. vom Watchdog geschrieben) ------
async function renderWatchdog() {
  let w;
  try { w = await (await fetch('watchdog.json', { cache: 'no-store' })).json(); } catch { return; }
  const el = $('wdcard'); el.hidden = false; $('systitle').hidden = false;
  const stale = Date.now() / 1000 - w.t > 900;
  const issues = Object.entries(w.health || {}).flatMap(([app, hs]) => hs.map(h => ({ app, ...h })));
  el.innerHTML = `<div class="top"><div><div class="name">Watchdog</div><div class="desc">Mount, Container und Arr-Health alle 5 Min.</div></div>
    <span class="dot ${stale ? '' : (issues.some(i => i.type === 'error') || (w.gaveup || []).length ? 'bad' : 'ok')}"></span></div>
    <div class="info"></div><ul class="hl"></ul><div class="info acts-log"></div>`;
  el.querySelector('.info').textContent = (stale ? 'Letzte Prüfung ' : 'Geprüft ') + ago(w.t) +
    ((w.gaveup || []).length ? ` · aufgegeben: ${w.gaveup.join(', ')}` : '');
  const ul = el.querySelector('.hl');
  if (!issues.length) { const li = document.createElement('li'); li.textContent = 'Keine Health-Meldungen'; ul.appendChild(li); }
  issues.slice(0, 8).forEach(i => {
    const li = document.createElement('li'); li.className = i.type;
    li.textContent = `${i.app[0].toUpperCase() + i.app.slice(1)}: ${i.message}`; ul.appendChild(li);
  });
  const acts = (w.actions || []).slice(0, 5);
  el.querySelector('.acts-log').textContent = acts.length
    ? 'Zuletzt: ' + acts.map(a => `${new Date(a.t * 1000).toLocaleString('de-DE', { day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit' })} ${a.msg}`).join(' · ')
    : 'Keine Eingriffe';
}
renderWatchdog();
setInterval(renderWatchdog, 60000);

// ---- Reiter -------------------------------------------------------------------
const TAB_LOGIN = { log: true, settings: true };
async function showTab(name, push = true) {
  if (TAB_LOGIN[name] && !token && !(await login())) return;
  document.querySelectorAll('nav.tabs button[data-tab]').forEach(b => b.classList.toggle('on', b.dataset.tab === name));
  document.querySelectorAll('section.tab').forEach(t => t.hidden = t.id !== 'tab-' + name);
  if (push) history.replaceState(null, '', '#' + name);
  if (name === 'settings') loadSettings();
  if (name === 'log') { loadLog(); renderWdLog(); }
}
document.querySelectorAll('nav.tabs button[data-tab]').forEach(b => b.onclick = () => showTab(b.dataset.tab));

async function loadLog() {
  if (polling) return;
  try {
    const r = await api('GET', '/log?offset=0');
    if (r.status !== 200) return;
    $('clog').textContent = strip(r.data || '');
    const j = r.job || {};
    $('ctitle').textContent = !j.action ? 'Noch keine Aktion gelaufen'
      : j.running ? `${NAMES[j.action] || j.action} läuft …`
      : `${NAMES[j.action] || j.action} – ${j.rc === 0 ? 'fertig ✓' : 'beendet mit Fehler (Exit ' + j.rc + ')'}`;
    if (j.running) follow(j.action);
  } catch {}
}
$('creload').onclick = loadLog;
async function renderWdLog() {
  let w; try { w = await (await fetch('watchdog.json', { cache: 'no-store' })).json(); } catch { return; }
  const ul = $('wdlog'); ul.textContent = '';
  (w.actions || []).forEach(a => { const li = document.createElement('li');
    li.textContent = new Date(a.t * 1000).toLocaleString('de-DE') + ' – ' + a.msg; ul.appendChild(li); });
  if (!(w.actions || []).length) { const li = document.createElement('li'); li.textContent = 'Keine Eingriffe'; ul.appendChild(li); }
}

// ---- Einstellungen ------------------------------------------------------------
let SMETA = null, SGROUP = null;
// Passwortfelder: Browser/Schlüsselbund füllen gespeicherte Passwörter trotz autocomplete=off ein.
// Darum gilt ein Wert nur, wenn wirklich getippt oder eingefügt wurde.
function guardSecret(i) {
  i.autocomplete = 'new-password'; i.setAttribute('data-1p-ignore', ''); i.setAttribute('data-lpignore', 'true');
  const mark = () => { i.dataset.typed = '1'; };
  i.addEventListener('keydown', mark); i.addEventListener('paste', mark); i.addEventListener('drop', mark);
}
const typedVal = i => i && i.dataset.typed ? i.value.trim() : '';
const PRV = () => Object.fromEntries((SMETA.providers || []).map(p => [p.id, p]));
function fieldValue(fd) {
  const f = $('sform'), el = f.elements[fd.key];
  if (fd.type === 'provider') { const s = f.elements.__prov_sel.value; return s === '__other' ? f.elements.__prov_custom.value.trim() : s; }
  if (fd.type === 'creds') {
    if (currentProvider() === '__other' || !PRV()[currentProvider()]) return f.elements.__creds_kv.value.trim();
    return [...f.querySelectorAll('input[data-cred]')].filter(i => typedVal(i)).map(i => `${i.dataset.cred}=${typedVal(i)}`).join(';');
  }
  if (fd.type === 'zone') return f.elements.__zone.value.trim().toLowerCase();
  if (fd.type === 'tiers') {
    const rows = [...f.querySelectorAll('select[data-tier]')];
    if (!rows.length) { const raw = f.elements.__tiersraw; return raw ? raw.value.trim() : (original(fd) || ''); }
    return rows.map(s => `${s.dataset.tier}=${s.value}`).join(';');
  }
  if (fd.type === 'shares') return [...f.querySelectorAll('tr[data-share]')].map(r => {
    const g = n => r.querySelector(`[data-f="${n}"]`);
    return { name: g('name').value.trim().toLowerCase(), type: g('type').value, host: g('host').value.trim(),
             share: g('share').value.trim(), path: g('path').value.trim().replace(/^\/+|\/+$/g, ''),
             user: g('user').value.trim(), pass: typedVal(g('pass')) }; });
  if (fd.type === 'subdomains') return [...f.querySelectorAll('tr[data-svc]')].map(r => {
    const on = r.querySelector('input[type=checkbox]').checked, sub = r.querySelector('input[type=text]').value.trim().toLowerCase() || '@';
    return `${r.dataset.svc}=${on ? sub : '-'}`; }).join(';');
  if (fd.type === 'bool') return String(el.checked);
  if (fd.type === 'multi') return [...f.querySelectorAll(`input[data-multi="${fd.key}"]:checked`)].map(i => i.value);
  if (fd.type === 'volumes') return el.value.split('\n').map(x => x.trim()).filter(Boolean);
  if (fd.type === 'secret') return typedVal(el);
  return el.value.trim();
}
function original(fd) {
  const v = SMETA.values[fd.key];
  if (fd.type === 'multi' || fd.type === 'volumes') return (v || '').split('|').filter(Boolean);
  return v;
}
function changed(fd) {
  const nv = fieldValue(fd), ov = original(fd);
  if (fd.type === 'secret' || fd.type === 'kv' || fd.type === 'creds') return nv !== '';
  if (fd.type === 'subdomains') return nv !== subsString(ov || '');
  if (fd.type === 'tiers') {
    const norm = v => String(v || '').split(';').filter(x => /^\d+=[1-3]$/.test(x) && !x.endsWith('=2')).sort().join(';');
    return norm(nv) !== norm(ov);       // Stufe 2 ist der Standard und zählt nicht als Änderung
  }
  if (fd.type === 'shares') {
    const strip = a => JSON.stringify((a || []).map(x => [x.name, x.type, x.host, x.share, x.path || '', x.user || '']));
    return strip(nv) !== strip(ov) || nv.some(x => x.pass);
  }
  return JSON.stringify(nv) !== JSON.stringify(fd.type === 'bool' ? String(ov) : (ov ?? ''));
}
function markChanges() {
  SMETA.fields.forEach(fd => { const l = $('sform').querySelector(`label[data-key="${fd.key}"]`);
    if (l && !SMETA.locked.includes(fd.key)) l.classList.toggle('chg', changed(fd)); });
}
// --- Proxy: Anbieter, Zugangsdaten, Stamm-Domain, Subdomains ---
const SUB_DEFAULT = 'dashboard=@;seerr=seerr;emby=emby;jellyfin=jellyfin;radarr=radarr;sonarr=sonarr;prowlarr=prowlarr;whisparr=whisparr;nzbhydra=hydra;newznab=nzbproxy;aiostreams=aio;infinidysk=dav';
const SUB_LABEL = { dashboard: 'Dashboard', seerr: 'Seerr', emby: 'Emby', jellyfin: 'Jellyfin', radarr: 'Radarr', sonarr: 'Sonarr',
  prowlarr: 'Prowlarr', whisparr: 'Whisparr', nzbhydra: 'NZBHydra2', newznab: 'Newznab-Proxy', aiostreams: 'AIOStreams', infinidysk: 'InfiniDysk' };
function subsMap(str) { const m = {}; (SUB_DEFAULT + ';' + (str || '')).split(';').forEach(kv => { const [k, v] = kv.split('='); if (k && v) m[k] = v; }); return m; }
function subsString(str) { const m = subsMap(str); return Object.keys(SUB_LABEL).map(k => `${k}=${m[k] || '-'}`).join(';'); }
function currentProvider() { const f = $('sform'); return f.elements.__prov_sel ? f.elements.__prov_sel.value : ''; }
function renderProvider(fd, v, locked) {
  const w = document.createElement('span');
  const sel = document.createElement('select'); sel.name = '__prov_sel'; sel.disabled = locked;
  (SMETA.providers || []).forEach(p => { const o = document.createElement('option'); o.value = p.id; o.textContent = p.name; sel.appendChild(o); });
  const oth = document.createElement('option'); oth.value = '__other'; oth.textContent = 'Anderer (Traefik/lego-ID) …'; sel.appendChild(oth);
  const cust = document.createElement('input'); cust.type = 'text'; cust.name = '__prov_custom'; cust.placeholder = 'lego-ID, z. B. hostingde'; cust.disabled = locked;
  const known = PRV()[v || 'desec']; sel.value = known ? (v || 'desec') : '__other'; cust.value = known ? '' : (v || '');
  cust.hidden = sel.value !== '__other';
  sel.onchange = () => { cust.hidden = sel.value !== '__other'; renderCredsInto(); markChanges(); };
  cust.oninput = markChanges; w.appendChild(sel); w.appendChild(cust); return w;
}
function renderCreds(fd, v, locked) { const w = document.createElement('div'); w.id = 'credbox'; w.dataset.locked = locked ? '1' : ''; w._v = v; setTimeout(renderCredsInto); return w; }
function renderCredsInto() {
  const w = $('credbox'); if (!w) return; w.textContent = '';
  const v = w._v || {}, locked = !!w.dataset.locked, p = PRV()[currentProvider()];
  const isSet = k => (v.keys || []).includes(k);
  if (!p) {
    const ta = document.createElement('textarea'); ta.name = '__creds_kv'; ta.disabled = locked; ta.oninput = markChanges;
    ta.placeholder = (v.set ? `gesetzt: ${v.keys.join(', ')} – leer = unverändert\n` : '') + 'VARIABLE=Wert, je Zeile (siehe doc.traefik.io → HTTPS → ACME → Providers)';
    w.appendChild(ta); return;
  }
  const g = document.createElement('div'); g.className = 'help'; g.textContent = 'ℹ ' + p.guide; w.appendChild(g);
  p.vars.forEach(x => {
    const r = document.createElement('div'); r.className = 'credrow';
    const l = document.createElement('span'); l.textContent = x.label; r.appendChild(l);
    const i = document.createElement('input'); i.dataset.cred = x.var; i.disabled = locked; i.autocomplete = 'off';
    i.type = /URL|ENDPOINT|REGION|CUSTOMER|USER|LOGIN|ACCESS_KEY_ID/.test(x.var) ? 'text' : 'password';
    if (i.type === 'password') guardSecret(i); else i.dataset.typed = '1';
    i.placeholder = isSet(x.var) ? '•••••• gesetzt – leer = unverändert' : 'nicht gesetzt'; i.oninput = markChanges; r.appendChild(i);
    const n = document.createElement('code'); n.textContent = x.var; r.appendChild(n);
    w.appendChild(r);
  });
  if (p.zones) {
    const b = document.createElement('button'); b.type = 'button'; b.textContent = 'Zugang prüfen & Domains laden';
    b.onclick = loadZones; const st = document.createElement('span'); st.id = 'zonestat'; st.className = 'help';
    w.appendChild(b); w.appendChild(st);
  }
}
async function loadZones() {
  const creds = {}; $('sform').querySelectorAll('input[data-cred]').forEach(i => { if (typedVal(i)) creds[i.dataset.cred] = typedVal(i); });
  $('zonestat').textContent = ' prüfe …';
  const r = await withAuth(() => api('POST', '/dns/zones', { provider: currentProvider(), creds }));
  if (r && r.zones) {
    const dl = $('zonelist'); dl.textContent = '';
    r.zones.forEach(z => { const o = document.createElement('option'); o.value = z; dl.appendChild(o); });
    $('zonestat').textContent = ` ✓ Zugang ok – ${r.zones.length} Domain(s): ${r.zones.join(', ')}`;
    const zi = $('sform').elements.__zone; if (!zi.value && r.zones.length === 1) { zi.value = r.zones[0]; updateSubPreview(); markChanges(); }
  } else $('zonestat').textContent = ' ✘ ' + ((r && r.error) || 'Fehler');
}
function renderZone(fd, v, locked) {
  const w = document.createElement('span');
  const i = document.createElement('input'); i.type = 'text'; i.name = '__zone'; i.value = v || ''; i.disabled = locked;
  i.setAttribute('list', 'zonelist'); i.placeholder = 'example.de'; i.autocapitalize = 'none'; i.spellcheck = false;
  i.oninput = () => { updateSubPreview(); markChanges(); };
  const dl = document.createElement('datalist'); dl.id = 'zonelist';
  w.appendChild(i); w.appendChild(dl); return w;
}
function renderSubs(fd, v, locked) {
  const t = document.createElement('table'); t.className = 'subs'; const m = subsMap(v);
  Object.keys(SUB_LABEL).forEach(k => {
    const tr = document.createElement('tr'); tr.dataset.svc = k;
    const on = document.createElement('input'); on.type = 'checkbox'; on.checked = m[k] && m[k] !== '-'; on.disabled = locked;
    const sub = document.createElement('input'); sub.type = 'text'; sub.value = m[k] && m[k] !== '-' ? m[k] : ''; sub.disabled = locked;
    sub.placeholder = k === 'dashboard' ? '@' : k; sub.autocapitalize = 'none'; sub.spellcheck = false;
    const pv = document.createElement('td'); pv.className = 'help';
    [on, sub].forEach(e => e.oninput = e.onchange = () => { updateSubPreview(); markChanges(); });
    const c1 = document.createElement('td'); c1.appendChild(on); const c2 = document.createElement('td'); c2.textContent = SUB_LABEL[k];
    const c3 = document.createElement('td'); c3.appendChild(sub);
    tr.append(c1, c2, c3, pv); t.appendChild(tr);
  });
  const wrap = document.createElement('div'); wrap.appendChild(t);
  const aw = document.createElement('div'); aw.id = 'apexwarn'; aw.className = 'warn'; wrap.appendChild(aw);
  setTimeout(updateSubPreview); return wrap;
}
function updateSubPreview() {
  const f = $('sform'); const dom = f.elements.__zone ? f.elements.__zone.value.trim() || 'example.de' : 'example.de';
  const zones = [...($('zonelist') || { children: [] }).children].map(o => o.value);
  const st = $('apexwarn');
  if (st) st.textContent = zones.includes(dom) ? '⚠ ' + dom + ' ist die Haupt-Domain. Dienste mit „@“ bekämen sie selbst – vorhandene Einträge (z. B. deine Webseite) überschreibt das Script nicht, der Dienst wäre dann aber nicht erreichbar. Besser eine Subdomain als Stamm-Domain, z. B. media.' + dom : '';
  f.querySelectorAll('tr[data-svc]').forEach(r => {
    const on = r.querySelector('input[type=checkbox]').checked, sub = r.querySelector('input[type=text]').value.trim() || '@';
    r.lastChild.textContent = on ? 'https://' + (sub === '@' ? dom : `${sub}.${dom}`) : 'aus';
  });
}
// --- SMB-Freigaben: Liste mit Name, Typ, Server, Freigabe, Unterordner, Benutzer, Passwort ---
const SHARE_TYPES = { movies: 'Filme', tv: 'Serien', music: 'Musik' };
function shareRow(x, locked) {
  const tr = document.createElement('tr'); tr.dataset.share = '1';
  const cell = el => { const td = document.createElement('td'); td.appendChild(el); tr.appendChild(td); return el; };
  const inp = (f, val, ph, w) => { const i = document.createElement('input'); i.type = 'text'; i.dataset.f = f; i.value = val || '';
    i.placeholder = ph; i.disabled = locked; i.autocapitalize = 'none'; i.spellcheck = false; i.style.width = w; i.oninput = markChanges; return cell(i); };
  inp('name', x.name, 'nas-filme', '8em');
  const sel = document.createElement('select'); sel.dataset.f = 'type'; sel.disabled = locked; sel.onchange = markChanges;
  Object.entries(SHARE_TYPES).forEach(([k, l]) => { const o = document.createElement('option'); o.value = k; o.textContent = l; sel.appendChild(o); });
  sel.value = x.type || 'movies'; cell(sel);
  inp('host', x.host, '192.168.1.10', '9em'); inp('share', x.share, 'Filme', '7em'); inp('path', x.path, '(optional) Unterordner', '9em');
  inp('user', x.user, 'Benutzer', '7em');
  const pw = document.createElement('input'); pw.type = 'password'; pw.dataset.f = 'pass'; pw.disabled = locked; pw.style.width = '8em';
  pw.placeholder = x.pass_set ? '•••• gesetzt' : 'Passwort'; guardSecret(pw); pw.oninput = markChanges; cell(pw);
  const del = document.createElement('button'); del.type = 'button'; del.textContent = '✕'; del.title = 'Freigabe entfernen'; del.disabled = locked;
  del.onclick = () => { tr.remove(); markChanges(); }; cell(del);
  return tr;
}
function renderTiers(fd, v, locked) {
  const w = document.createElement('div');
  const cur = {}; String(v || '').split(';').forEach(x => { const m = /^(\d+)=([1-3])$/.exec(x); if (m) cur[m[1]] = m[2]; });
  w.textContent = 'Indexer werden aus Prowlarr geladen …';
  api('GET', '/prowlarr/indexers').then(r => {
    w.textContent = '';
    if (r.status !== 200 || !r.indexers) {
      w.textContent = 'Prowlarr nicht erreichbar – Stufen als Text (ID=Stufe;…): ';
      const i = document.createElement('input'); i.type = 'text'; i.name = '__tiersraw'; i.value = v || ''; i.disabled = locked; i.oninput = markChanges; w.appendChild(i);
      return;
    }
    const t = document.createElement('table'); t.className = 'subs';
    const hr = document.createElement('tr'); ['Indexer', 'Stufe'].forEach(h => { const th = document.createElement('th'); th.textContent = h; hr.appendChild(th); }); t.appendChild(hr);
    r.indexers.forEach(x => {
      const tr = document.createElement('tr'), a = document.createElement('td'), b = document.createElement('td');
      a.textContent = x.name + (x.enable ? '' : ' (aus)'); a.title = 'Prowlarr-ID ' + x.id;
      const sel = document.createElement('select'); sel.dataset.tier = x.id; sel.disabled = locked; sel.onchange = markChanges;
      [['1', 'Stufe 1 – zuerst, bekommt RSS'], ['2', 'Stufe 2 – wenn Stufe 1 nichts liefert'], ['3', 'Stufe 3 – wenn auch Stufe 2 nichts liefert']]
        .forEach(([k, l]) => { const o = document.createElement('option'); o.value = k; o.textContent = l; sel.appendChild(o); });
      sel.value = cur[x.id] || '2'; b.appendChild(sel); tr.append(a, b); t.appendChild(tr);
    });
    w.appendChild(t); markChanges();
  });
  return w;
}
function renderShares(fd, v, locked) {
  const w = document.createElement('div'); w.style.overflowX = 'auto';
  const t = document.createElement('table'); t.className = 'subs'; t.id = 'sharetab';
  const hr = document.createElement('tr');
  ['Name', 'Typ', 'Server', 'Freigabe', 'Unterordner', 'Benutzer', 'Passwort', ''].forEach(h => { const th = document.createElement('th'); th.textContent = h; hr.appendChild(th); });
  t.appendChild(hr);
  (Array.isArray(v) ? v : []).forEach(x => t.appendChild(shareRow(x, locked)));
  const add = document.createElement('button'); add.type = 'button'; add.textContent = '+ Freigabe'; add.disabled = locked;
  add.onclick = () => { t.appendChild(shareRow({}, locked)); markChanges(); };
  w.appendChild(t); w.appendChild(add); return w;
}
function providerHint() {}
function renderSettings() {
  const f = $('sform'); f.textContent = '';
  const groups = [...new Set(SMETA.fields.map(fd => fd.group))];
  if (!SGROUP || !groups.includes(SGROUP)) SGROUP = groups[0];
  const g = $('sgroups'); g.textContent = '';
  groups.forEach(name => { const b = document.createElement('button'); b.type = 'button'; b.textContent = name;
    b.className = name === SGROUP ? 'on' : ''; b.onclick = () => { SGROUP = name; renderSettings(); }; g.appendChild(b); });
  SMETA.fields.forEach(fd => {
    const lab = document.createElement('label'); lab.dataset.key = fd.key; lab.hidden = fd.group !== SGROUP;
    const sp = document.createElement('span'); sp.textContent = fd.label; lab.appendChild(sp);
    const v = SMETA.values[fd.key], locked = SMETA.locked.includes(fd.key);
    let inp;
    if (fd.type === 'bool') { inp = document.createElement('input'); inp.type = 'checkbox'; inp.checked = v === 'true'; }
    else if (fd.type === 'select') { inp = document.createElement('select');
      fd.options.forEach(o => { const op = document.createElement('option'); op.value = o; op.textContent = (fd.optlabels || {})[o] || o; inp.appendChild(op); }); inp.value = v || fd.options[0]; }
    else if (fd.type === 'provider') { inp = renderProvider(fd, v, locked); }
    else if (fd.type === 'creds') { inp = renderCreds(fd, v, locked); }
    else if (fd.type === 'zone') { inp = renderZone(fd, v, locked); }
    else if (fd.type === 'subdomains') { inp = renderSubs(fd, v, locked); }
    else if (fd.type === 'shares') { inp = renderShares(fd, v, locked); }
    else if (fd.type === 'tiers') { inp = renderTiers(fd, v, locked); }
    else if (fd.type === 'multi') { inp = document.createElement('div'); inp.className = 'multi';
      const sel = (v || '').split('|');
      fd.options.forEach(o => { const l = document.createElement('label'); const c = document.createElement('input'); c.type = 'checkbox';
        c.value = o; c.dataset.multi = fd.key; c.checked = sel.includes(o); c.disabled = locked; c.onchange = markChanges;
        l.appendChild(c); l.appendChild(document.createTextNode(o)); inp.appendChild(l); }); }
    else if (fd.type === 'volumes' || fd.type === 'kv') { inp = document.createElement('textarea');
      if (fd.type === 'volumes') inp.value = (v || '').split('|').filter(Boolean).join('\n');
      else inp.placeholder = v && v.set ? `gesetzt: ${v.keys.join(', ')} – leer lassen = unverändert` : 'VARIABLE=Wert (je Zeile)'; }
    else { inp = document.createElement('input');
      inp.type = fd.type === 'secret' ? 'password' : (fd.type === 'int' || fd.type === 'port') ? 'number' : 'text';
      if (fd.type === 'secret') { inp.placeholder = v && v.set ? '•••••• (gesetzt)' : 'nicht gesetzt'; guardSecret(inp); }
      else { inp.value = v ?? ''; inp.autocapitalize = 'none'; inp.spellcheck = false; } }
    if (!['multi', 'provider', 'creds', 'zone', 'subdomains', 'shares', 'tiers'].includes(fd.type)) { inp.name = fd.key; inp.disabled = locked; inp.oninput = inp.onchange = () => { markChanges(); if (fd.key === 'PROXY_DNS_PROVIDER') providerHint(); }; }
    lab.appendChild(inp);
    const help = document.createElement('span'); help.className = 'help';
    help.textContent = [fd.help, fd.effect ? '→ ' + fd.effect : ''].filter(Boolean).join('  ');
    lab.appendChild(help);
    if (fd.warn) { const w = document.createElement('span'); w.className = 'warn'; w.textContent = '⚠ ' + fd.warn; lab.appendChild(w); }
    if (locked) { const l = document.createElement('span'); l.className = 'lock'; l.textContent = 'in mediastack.conf festgelegt'; lab.appendChild(l); }
    f.appendChild(lab);
  });
  providerHint(); markChanges();
  $('smigrate').hidden = !SMETA.locked.filter(k => k !== 'MEDIASERVER').length;
  $('snote').textContent = SMETA.locked.length ? `${SMETA.locked.length} Werte aus mediastack.conf` : '';
}
async function loadSettings() {
  const r = await withAuth(() => api('GET', '/settings'));
  if (!r || r.status !== 200) return;
  SMETA = r; $('serr').textContent = ''; renderSettings();
}
async function saveSettings() {
  const values = {}, lines = [], warns = [];
  SMETA.fields.forEach(fd => {
    if (SMETA.locked.includes(fd.key) || !changed(fd)) return;
    values[fd.key] = fieldValue(fd);
    const show = v => Array.isArray(v) ? v.join(', ') || '–' : (v === '' || v == null ? '–' : v);
    const names = a => (a || []).map(x => x.name || '?').join(', ') || 'keine';
    lines.push(`• ${fd.label}: ` + (fd.type === 'secret' || fd.type === 'kv' ? 'neu gesetzt'
               : fd.type === 'shares' ? `${names(original(fd))} → ${names(values[fd.key])}`
               : `${show(original(fd))} → ${show(values[fd.key])}`) + (fd.effect ? `\n    (${fd.effect})` : ''));
    if (fd.warn) warns.push('⚠ ' + fd.warn);
  });
  if (!lines.length) { $('serr').textContent = 'Keine Änderungen'; return; }
  if (!confirm('Folgendes ändern und anwenden?\n\n' + lines.join('\n') + (warns.length ? '\n\n' + warns.join('\n') : ''))) return;
  $('ssave').disabled = true; $('serr').textContent = '';
  try {
    const r = await withAuth(() => api('POST', '/settings', { values, apply: true }));
    if (r && r.ok && r.job) follow(r.job);
    else if (r) $('serr').textContent = r.error || ('Fehler ' + r.status);
  } catch { $('serr').textContent = 'Agent nicht erreichbar'; }
  $('ssave').disabled = false;
}
async function showHistory() {
  const h = SMETA.history || [];
  if (!h.length) { alert('Noch keine früheren Stände gespeichert.'); return; }
  const fmt = id => `${id.slice(6, 8)}.${id.slice(4, 6)}.${id.slice(0, 4)} ${id.slice(9, 11)}:${id.slice(11, 13)}`;
  const pick = prompt('Früheren Stand wiederherstellen (Nummer eingeben):\n\n' + h.map((id, i) => `${i + 1}) ${fmt(id)}`).join('\n'));
  const id = h[parseInt(pick, 10) - 1]; if (!id) return;
  if (!confirm(`Einstellungen vom ${fmt(id)} wiederherstellen und anwenden?`)) return;
  const r = await withAuth(() => api('POST', '/settings/restore', { id, apply: true }));
  if (r && r.ok && r.job) follow(r.job); else if (r) $('serr').textContent = r.error || ('Fehler ' + r.status);
}
async function migrateConf() {
  if (!confirm('Alle web-fähigen Werte aus der mediastack.conf ins Dashboard übernehmen?\n\nSie werden in der Datei auskommentiert (mit Sicherung) und sind danach hier änderbar.')) return;
  const r = await withAuth(() => api('POST', '/run', { action: 'conf-migrate' }));
  if (r && r.ok) follow('conf-migrate'); else if (r) $('serr').textContent = r.error || ('Fehler ' + r.status);
}
$('ssave').onclick = saveSettings;
$('shist').onclick = showHistory;
$('smigrate').onclick = migrateConf;
document.querySelectorAll('[data-act]').forEach(b => b.onclick = () => run(b.dataset.act));
$('logout').onclick = async () => { try { await api('POST', '/logout', {}); } catch {} setToken(null); };
// ---- Indexer-Statistik (Prowlarr): Anteile als segmentierte Balken + Tabelle mit Grab-Quote ----
let IXDAYS = 7;
const fmtN = n => (n || 0).toLocaleString('de-DE');
function ixColors(list) {        // Farbe hängt am Indexer (nach ID sortiert), nicht am Rang
  const ids = list.map(x => x.id).sort((a, b) => a - b), m = {};
  ids.forEach((id, i) => { m[id] = i < 8 ? `var(--s${i + 1})` : 'var(--other)'; });
  return m;
}
function ixBar(el, list, field, col) {
  el.innerHTML = '';
  const total = list.reduce((a, x) => a + (x[field] || 0), 0);
  if (!total) { el.style.background = 'var(--line)'; el.title = 'noch keine'; return; }
  el.style.background = ''; el.title = '';
  list.filter(x => x[field] > 0).sort((a, b) => b[field] - a[field]).forEach(x => {
    const s = document.createElement('span'), pct = x[field] / total * 100;
    s.style.flex = `${x[field]} 0 0`; s.style.background = col[x.id];
    const tip = `${x.name}: ${fmtN(x[field])} (${pct.toLocaleString('de-DE', { maximumFractionDigits: 1 })} %)`;
    s.setAttribute('aria-label', tip);
    s.onmousemove = e => { const t = $('ixtip'); t.textContent = tip; t.style.display = 'block';
      t.style.left = Math.min(e.clientX + 12, innerWidth - t.offsetWidth - 8) + 'px'; t.style.top = (e.clientY + 14) + 'px'; };
    s.onmouseleave = () => { $('ixtip').style.display = 'none'; };
    el.appendChild(s);
  });
}
async function loadIx(days) {
  if (days) IXDAYS = days;
  let r; try { r = await api('GET', '/indexerstats?days=' + IXDAYS); } catch { return; }
  if (r.status !== 200 || !r.indexers || !r.indexers.length) return;
  $('ixtitle').hidden = false; $('ixbox').hidden = false;
  // Prowlarr zählt Suchen und RSS getrennt – der Indexer sieht beides als API-Aufruf
  const list = r.indexers.map(x => ({ ...x, calls: (x.queries || 0) + (x.rss || 0) })), col = ixColors(list);
  const q = list.reduce((a, x) => a + x.calls, 0), g = list.reduce((a, x) => a + x.grabs, 0);
  $('ixsum').textContent = `${fmtN(q)} API-Aufrufe · ${fmtN(g)} Grabs · ${q ? (g / q * 100).toLocaleString('de-DE', { maximumFractionDigits: 1 }) : 0} Grabs je 100 Aufrufe` +
                           (r.tiers_on ? ' · Stufen aktiv' : '');
  ixBar($('ixq'), list, 'calls', col); ixBar($('ixg'), list, 'grabs', col);
  const byId = [...list].sort((a, b) => a.id - b.id), lg = $('ixleg'); lg.innerHTML = '';
  byId.slice(0, 8).forEach(x => { const s = document.createElement('span'); s.innerHTML = `<i style="background:${col[x.id]}"></i>`; s.append(x.name); lg.appendChild(s); });
  if (byId.length > 8) { const s = document.createElement('span'); s.innerHTML = '<i style="background:var(--other)"></i>'; s.append('Weitere'); lg.appendChild(s); }
  const t = $('ixtab');
  t.innerHTML = '<tr><th>Indexer</th>' + (r.tiers_on ? '<th>Stufe</th>' : '') +
    '<th>Aufrufe</th><th>Suchen</th><th>RSS</th><th>Grabs</th><th title="Grabs je 100 API-Aufrufe (Suchen + RSS)">Grabs/100</th><th>Fehler</th><th>Ø Antwort</th></tr>';
  [...list].sort((a, b) => b.calls - a.calls).forEach(x => {
    const tr = document.createElement('tr'), rate = x.calls ? x.grabs / x.calls * 100 : 0;
    const cells = [x.calls, x.queries, x.rss, x.grabs, x.calls ? rate.toLocaleString('de-DE', { maximumFractionDigits: 1 }) : '–', x.failed, x.avg_ms ? fmtN(x.avg_ms) + ' ms' : '–'];
    const td0 = document.createElement('td'); td0.innerHTML = `<i style="background:${col[x.id]}"></i>`; td0.append(x.name); tr.appendChild(td0);
    if (r.tiers_on) { const td = document.createElement('td'); td.textContent = x.tier; tr.appendChild(td); }
    cells.forEach(c => { const td = document.createElement('td'); td.textContent = typeof c === 'number' ? fmtN(c) : c; tr.appendChild(td); });
    t.appendChild(tr);
  });
}
document.querySelectorAll('#ixdays button').forEach(b => b.onclick = () => {
  document.querySelectorAll('#ixdays button').forEach(x => x.classList.toggle('on', x === b)); loadIx(+b.dataset.d); });

info();
loadIx();
setInterval(() => { if (!polling) info(); }, 60000);
setInterval(() => loadIx(), 300000);
</script>
</body>
</html>
HTML
  chmod 644 "$DASH_DIR/index.html"
}

# ---- Radarr: Profil-Sprache für "[German] Any" ----------------------------------
# Die Sprache regeln bei den [German]-Profilen die Custom Formats; die
# Profil-Sprache muss deshalb "Any" sein (wie in den TRaSH-Profilen). Recyclarr v8
# kann die Sprache nur für TRaSH-Profile setzen, nicht für eigene – daher hier.
# Mit "Original" lehnt Radarr deutsche Releases englischer Originale ab.
ANY_LANG_PROFILE="[German] Any"
radarr_fix_profile_language() {  # [quiet]
  local key url profiles id name lang body
  key=$(sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$APPDATA/radarr/config.xml" 2>/dev/null)
  [[ -n $key && -n $SERVER_IP ]] || return 0
  url="http://$SERVER_IP:$P_RADARR/api/v3"
  profiles=$(curl -s -m 10 -H "X-Api-Key: $key" "$url/qualityprofile") || return 0
  jq -e 'type == "array"' >/dev/null 2>&1 <<<"$profiles" || return 0
  while IFS=$'\t' read -r id name lang; do
    [[ -n $id ]] || continue
    if [[ $name == "$ANY_LANG_PROFILE" ]]; then
      [[ $lang == Any ]] && continue
      body=$(jq -c --argjson id "$id" '.[] | select(.id == $id) | .language = {id: -1, name: "Any"}' <<<"$profiles")
      if curl -s -o /dev/null -m 10 -w '%{http_code}' -X PUT -H "X-Api-Key: $key" -H 'Content-Type: application/json' \
           --data "$body" "$url/qualityprofile/$id" | grep -q '^2'; then
        dmsg "  Radarr: Sprache von „$name“ von „$lang“ auf „Any“ gesetzt"
      else
        dmsg "  Radarr: Sprache von „$name“ konnte nicht gesetzt werden"
      fi
    elif [[ $name == "[German]"* && $lang != Any && ${1:-} != quiet ]]; then
      warn "  Radarr: Profil „$name“ hat Sprache „$lang“ statt „Any“ – deutsche Releases englischer Filme werden abgelehnt"
    fi
  done < <(jq -r '.[] | [.id, .name, (.language.name // "?")] | @tsv' <<<"$profiles")
}

# ---- Jellyfin: Bibliothek $ADULT_LIB nur für Administratoren ---------------------
# Neue Jellyfin-Benutzer sehen standardmäßig alle Bibliotheken. Deshalb wird bei
# jedem Lauf (und im Watchdog) für alle Nicht-Admins die Bibliothek entzogen.
jf_restrict_adult() {  # api-key|token
  local key=$1 jf="http://$SERVER_IP:$P_JELLYFIN" auth libs adult all users uid pol new
  [[ -n $key ]] || return 0
  auth="Authorization: MediaBrowser Client=\"mediastack\", Device=\"setup\", DeviceId=\"mediastack-setup\", Version=\"1.0\", Token=\"$key\""
  libs=$(curl -s -m 10 -H "$auth" "$jf/Library/VirtualFolders") || return 0
  jq -e 'type == "array"' >/dev/null 2>&1 <<<"$libs" || return 0
  adult=$(jq -r --arg n "$ADULT_LIB" '.[] | select(.Name == $n) | .ItemId | gsub("-"; "") | ascii_downcase' <<<"$libs")
  [[ -n $adult ]] || return 0
  all=$(jq -c '[.[].ItemId | gsub("-"; "") | ascii_downcase]' <<<"$libs")
  users=$(curl -s -m 10 -H "$auth" "$jf/Users") || return 0
  jq -e 'type == "array"' >/dev/null 2>&1 <<<"$users" || return 0
  while IFS=$'\t' read -r uid name; do
    [[ -n $uid ]] || continue
    pol=$(jq -c --arg id "$uid" '.[] | select(.Id == $id) | .Policy' <<<"$users")
    new=$(jq -c --arg a "$adult" --argjson all "$all" '
      def norm: map(gsub("-"; "") | ascii_downcase);
      if .EnableAllFolders then .EnableAllFolders = false | .EnabledFolders = ($all - [$a])
      elif ((.EnabledFolders // []) | norm | index($a)) then .EnabledFolders = ((.EnabledFolders // []) | norm | map(select(. != $a)))
      else empty end' <<<"$pol")
    [[ -n $new ]] || continue
    if curl -s -o /dev/null -m 10 -w '%{http_code}' -X POST -H "$auth" -H 'Content-Type: application/json' \
         --data "$new" "$jf/Users/$uid/Policy" | grep -q '^2'; then
      dmsg "  Jellyfin: Bibliothek „$ADULT_LIB“ für Benutzer „$name“ ausgeblendet"
    fi
  done < <(jq -r '.[] | select(.Policy.IsAdministrator | not) | [.Id, .Name] | @tsv' <<<"$users")
}

# ------------------------------- Mount-Diagnose / Reparatur ------------------
detect_ip() {
  [[ -n $SERVER_IP ]] || SERVER_IP=$(ip -4 route get 1.1.1.1 2>/dev/null \
    | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
}

# WebDAV-URL wählen: Backend-Port (empfohlen) oder Frontend-Port 3000 als Fallback
detect_dav() {
  local code i tries=1
  # Backend-Port veröffentlicht? Dann nach einem (Neu-)Start bis zu 90 s auf ihn
  # warten – das Backend ist oft erst nach dem Frontend bereit.
  docker port infinidysk 8080 2>/dev/null | grep -q ":$P_WEBDAV\$" && tries=30
  for (( i = 1; i <= tries; i++ )); do
    code=$(curl -s -o /dev/null -m 5 -w '%{http_code}' -X PROPFIND -H 'Depth: 0' \
           "http://127.0.0.1:$P_WEBDAV/" 2>/dev/null || true)
    [[ $code =~ ^[2-4][0-9][0-9]$ ]] && break
    (( i < tries )) && sleep 3
  done
  if [[ $code =~ ^[2-4][0-9][0-9]$ ]]; then
    DAV_URL="http://127.0.0.1:$P_WEBDAV/"; DAV_BACKEND=1
  else
    DAV_URL="http://$SERVER_IP:$P_INFINIDYSK/"; DAV_BACKEND=0
  fi
}

# Mount-Flags laut InfiniDysk-Doku; mit RC: langer Verzeichnis-Cache
build_rclone_flags() {
  # --allow-non-empty: Der Mountpunkt ist ein shared-Bind-Mount (für die
  # Propagation in die Container). Neuere rclone-Versionen verweigern sonst
  # mit "directory already mounted".
  RCLONE_FLAGS=(--allow-other --allow-non-empty --links --use-cookies
    --uid="$PUID" --gid="$PGID" --umask="$UMASK"
    --vfs-cache-mode=full --vfs-cache-max-size="$RCLONE_CACHE_SIZE"
    --vfs-cache-max-age="$RCLONE_CACHE_MAX_AGE" --buffer-size=0
    --vfs-read-ahead="$RCLONE_READ_AHEAD")
  if [[ $RCLONE_RC == true ]]; then
    detect_ip
    RCLONE_FLAGS+=(--dir-cache-time=1w --poll-interval=0
      --rc --rc-addr="${SERVER_IP}:$P_RCLONE_RC" --rc-user="$RC_USER" --rc-pass="${RC_PASS:-}")
  else
    RCLONE_FLAGS+=(--dir-cache-time=20s)
  fi
}

# Aktuell eingetragene WebDAV-URL des rclone-Remotes
conf_url() {
  if [[ $RCLONE_MODE == plugin ]]; then
    "$RCLONE_BIN" --config "$RCLONE_PLG_CONF" config show "$RCLONE_REMOTE" 2>/dev/null | sed -n 's/^url *= *//p'
  else
    sed -n 's/^url *= *//p' "$APPDATA/rclone-nzbdav/rclone.conf" 2>/dev/null
  fi
}

write_rclone_conf() {
  local dir="$APPDATA/rclone-nzbdav" obscured
  mkdir -p "$dir/cache"
  obscured=$(docker run --rm "$IMG_RCLONE" obscure "${WEBDAV_PASS:-}")
  cat > "$dir/rclone.conf" <<EOF
[nzbdav]
type = webdav
url = ${DAV_URL:-http://$SERVER_IP:$P_INFINIDYSK/}
vendor = other
user = ${WEBDAV_USER:-}
pass = $obscured
EOF
  chmod 600 "$dir/rclone.conf"
}

# ---- rclone über das Unraid-Plugin ------------------------------------------
# Das Plugin installiert das echte Binary als /usr/sbin/rcloneorig und einen
# Wrapper /usr/sbin/rclone, der immer --config $RCLONE_PLG_CONF setzt.
prclone() { "$RCLONE_BIN" --config "$RCLONE_CONF" "$@"; }

# ---- Debian/Ubuntu: Pakete, Docker, rclone, NVIDIA-Toolkit ---------------------
apt_install() {  # nur fehlende Pakete installieren
  local missing=() p
  for p in "$@"; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
  (( ${#missing[@]} )) || return 0
  log "Installiere Pakete: ${missing[*]}"
  DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}" >/dev/null
}

ensure_docker_debian() {
  if ! command -v docker >/dev/null 2>&1; then
    [[ $INSTALL_DOCKER == true ]] || die "Docker fehlt (INSTALL_DOCKER=false) – bitte selbst installieren."
    log "Installiere Docker aus dem offiziellen Repository"
    # shellcheck disable=SC1091
    . /etc/os-release
    local distro=debian codename=${VERSION_CODENAME:-}
    if [[ $ID == ubuntu || ${ID_LIKE:-} == *ubuntu* ]]; then distro=ubuntu; codename=${UBUNTU_CODENAME:-$codename}; fi
    [[ -n $codename ]] || die "Distribution nicht erkannt (VERSION_CODENAME fehlt)."
    apt_install ca-certificates curl gnupg
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL "https://download.docker.com/linux/$distro/gpg" -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/$distro $codename stable" \
      > /etc/apt/sources.list.d/docker.list
    DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker-ce docker-ce-cli containerd.io \
      docker-buildx-plugin docker-compose-plugin >/dev/null
  fi
  systemctl enable --now docker >/dev/null 2>&1 || true
  docker info >/dev/null 2>&1 || die "Docker läuft nicht – systemctl status docker"
  log "  $(docker --version)"
}

# rclone vom Host (aktuelle Version von rclone.org, Paket nur als Fallback)
ensure_rclone_host() {
  [[ -x $RCLONE_BIN ]] && return 0
  local arch tmp; arch=$(dpkg --print-architecture)
  log "Installiere rclone"
  if [[ $arch == amd64 || $arch == arm64 ]]; then
    tmp=$(mktemp --suffix=.deb)
    if curl -fsSL "https://downloads.rclone.org/rclone-current-linux-$arch.deb" -o "$tmp" \
       && dpkg -i "$tmp" >/dev/null; then rm -f "$tmp"; return 0; fi
    rm -f "$tmp"
  fi
  apt_install rclone
  [[ -x $RCLONE_BIN ]]
}

# NVIDIA: Treiber muss installiert sein; dann Container Toolkit + Docker-Runtime
ensure_nvidia_toolkit() {
  [[ $JELLYFIN_HWACCEL == auto || $JELLYFIN_HWACCEL == nvenc ]] || return 0
  command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1 || return 0
  docker info --format '{{json .Runtimes}}' 2>/dev/null | grep -q nvidia && return 0
  log "NVIDIA-GPU erkannt – installiere NVIDIA Container Toolkit"
  apt_install ca-certificates curl gnupg
  curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
    | gpg --dearmor --yes -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
  curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
    | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
    > /etc/apt/sources.list.d/nvidia-container-toolkit.list
  DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nvidia-container-toolkit >/dev/null
  nvidia-ctk runtime configure --runtime=docker >/dev/null
  systemctl restart docker
  docker info >/dev/null 2>&1 || die "Docker startet nach NVIDIA-Konfiguration nicht – systemctl status docker"
}

# ---- Hardware-Beschleunigung für Jellyfin --------------------------------------
# Setzt JF_HW_ARGS (docker run), JF_HW_TYPE (Jellyfin) und JF_HW_DEV (Gerät)
detect_hwaccel() {
  JF_HW_ARGS=(); JF_HW_TYPE=none; JF_HW_DEV=""
  local want=$JELLYFIN_HWACCEL has_nv=0 vendor
  [[ $want == none ]] && return 0
  command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1 && has_nv=1
  if [[ $want == nvenc || ( $want == auto && $has_nv == 1 ) ]]; then
    if docker info --format '{{json .Runtimes}}' 2>/dev/null | grep -q nvidia; then
      JF_HW_TYPE=nvenc
      JF_HW_ARGS=(--runtime=nvidia -e NVIDIA_VISIBLE_DEVICES=all -e NVIDIA_DRIVER_CAPABILITIES=all)
      return 0
    fi
    if [[ $PLATFORM == unraid ]]; then
      warn "NVIDIA-GPU ohne Docker-Runtime – bitte das Plugin \"Nvidia Driver\" (Community Apps) installieren."
    else
      warn "NVIDIA-GPU ohne Docker-Runtime – NVIDIA Container Toolkit fehlt."
    fi
    [[ $want == nvenc ]] && return 0
  fi
  if [[ -e /dev/dri/renderD128 ]]; then
    vendor=$(cat /sys/class/drm/renderD128/device/vendor 2>/dev/null || true)
    JF_HW_ARGS=(--device /dev/dri); JF_HW_DEV=/dev/dri/renderD128
    # Gruppen der GPU-Geräte (render/video) – sonst darf der Container-User sie nicht öffnen
    local g gids=()
    for d in /dev/dri/renderD* /dev/dri/card*; do
      [[ -e $d ]] || continue
      g=$(stat -c %g "$d"); [[ $g != 0 && " ${gids[*]} " != *" $g "* ]] && gids+=("$g")
    done
    for g in "${gids[@]}"; do JF_HW_ARGS+=(--group-add "$g"); done
    case $want in
      qsv|vaapi) JF_HW_TYPE=$want ;;
      *) if [[ $vendor == 0x8086 ]]; then JF_HW_TYPE=qsv; else JF_HW_TYPE=vaapi; fi ;;
    esac
    # Intel: OpenCL für HDR-Tonemapping (linuxserver-Mod)
    [[ $JF_HW_TYPE == qsv ]] && JF_HW_ARGS+=(-e DOCKER_MODS=linuxserver/mods:jellyfin-opencl-intel)
  fi
}

ensure_rclone_plugin() {
  [[ -x $RCLONE_BIN ]] && return 0
  log "Installiere rclone-Plugin (Community Apps, Waseh/rclone-unraid)"
  if ! /usr/local/sbin/plugin install "$RCLONE_PLG_URL" >/tmp/mediastack-plugin.log 2>&1; then
    tail -n 15 /tmp/mediastack-plugin.log | sed 's/^/      /' >&2
    return 1
  fi
  [[ -x $RCLONE_BIN ]]
}

# Remote [$RCLONE_REMOTE] in der Plugin-Konfiguration anlegen/aktualisieren.
# Andere Remotes in der Datei bleiben unangetastet.
write_plugin_remote() {
  local obs
  mkdir -p "$(dirname "$RCLONE_PLG_CONF")"; touch "$RCLONE_PLG_CONF"
  obs=$(prclone obscure "${WEBDAV_PASS:-}")
  prclone config delete "$RCLONE_REMOTE" >/dev/null 2>&1 || true
  prclone config create "$RCLONE_REMOTE" webdav \
    url="${DAV_URL:-http://$SERVER_IP:$P_INFINIDYSK/}" vendor=other \
    user="${WEBDAV_USER:-}" pass="$obs" --no-obscure >/dev/null
}

host_mounted() { awk -v m="$MOUNT_HOST" '$2==m && $3 ~ /^fuse/' /proc/mounts | grep -q .; }
host_healthy() { host_mounted && timeout 15 ls -A "$MOUNT_HOST" 2>/dev/null | grep -q completed-symlinks; }
# Erst alle rclone-Prozesse für diesen Mount beenden und WARTEN, bis sie weg
# sind: rclone hängt beim Beenden "seinen" Mount per Pfad aus. Läuft dann schon
# ein neuer Mount am selben Pfad, würde sonst der neue ausgehängt.
# Danach alle (ggf. gestapelten) FUSE-Mounts am Pfad entfernen.
host_unmount() {
  local pat="rcloneorig .*mount $RCLONE_REMOTE: $MOUNT_HOST" i
  if [[ $RCLONE_MODE == systemd ]]; then
    systemctl stop mediastack-mount.service >/dev/null 2>&1 || true
    pat="rclone mount $RCLONE_REMOTE: $MOUNT_HOST"
  fi
  if pgrep -f "$pat" >/dev/null 2>&1; then
    pkill -TERM -f "$pat" 2>/dev/null || true
    for i in $(seq 1 30); do pgrep -f "$pat" >/dev/null 2>&1 || break; sleep 1; done
    if pgrep -f "$pat" >/dev/null 2>&1; then pkill -KILL -f "$pat" 2>/dev/null || true; sleep 1; fi
  fi
  for i in 1 2 3 4 5; do
    host_mounted || break
    fusermount -uz "$MOUNT_HOST" 2>/dev/null || fusermount3 -uz "$MOUNT_HOST" 2>/dev/null \
      || umount -l "$MOUNT_HOST" 2>/dev/null || true
    sleep 1
  done
}

# Debian/Ubuntu: Mount als systemd-Dienst. Startet nach Docker, wartet bis
# InfiniDysk antwortet (bis 15 Min.) und startet rclone bei Fehlern neu.
MOUNT_UNIT=/etc/systemd/system/mediastack-mount.service
systemd_mount() {
  build_rclone_flags
  mkdir -p "$APPDATA/rclone-nzbdav/cache" "$STATE_DIR" "$MOUNT_HOST"
  local tmp i; tmp=$(mktemp)
  cat > "$tmp" <<EOF
[Unit]
Description=mediastack: rclone-Mount InfiniDysk-WebDAV ($MOUNT_HOST)
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=notify
ExecStartPre=/bin/mkdir -p $MOUNT_HOST
ExecStartPre=/bin/bash -c 'for i in \$\$(seq 1 180); do curl -s -o /dev/null -m 5 -X PROPFIND ${DAV_URL:-http://$SERVER_IP:$P_INFINIDYSK/} && exit 0; sleep 5; done; exit 1'
ExecStart=$RCLONE_BIN mount $RCLONE_REMOTE: $MOUNT_HOST --config $RCLONE_CONF ${RCLONE_FLAGS[*]} --cache-dir $APPDATA/rclone-nzbdav/cache --log-file $STATE_DIR/rclone.log --log-level NOTICE
ExecStop=/usr/bin/fusermount3 -uz $MOUNT_HOST
Restart=always
RestartSec=15
TimeoutStartSec=1200
TimeoutStopSec=60

[Install]
WantedBy=multi-user.target
EOF
  if ! cmp -s "$tmp" "$MOUNT_UNIT" || ! host_healthy; then
    install -m 644 "$tmp" "$MOUNT_UNIT"
    systemctl daemon-reload
    systemctl enable mediastack-mount.service >/dev/null 2>&1 || true
    MOUNT_FIXED=1
    systemctl restart mediastack-mount.service || { rm -f "$tmp"; return 1; }
  fi
  rm -f "$tmp"
  for i in $(seq 1 20); do host_healthy && return 0; sleep 3; done
  return 1
}

# Mount mit dem Plugin-rclone als Daemon direkt auf dem Host
host_mount() {
  [[ $RCLONE_MODE == systemd ]] && { systemd_mount; return; }
  build_rclone_flags
  # Fingerabdruck aus URL + Flags: geänderte Einstellungen -> neu mounten
  local sig; sig=$(printf '%s ' "${DAV_URL:-}" "${RCLONE_FLAGS[@]}" | md5sum | cut -c1-12)
  if host_healthy && [[ $(cat "$STATE_DIR/mount.sig" 2>/dev/null) == "$sig" ]]; then return 0; fi
  MOUNT_FIXED=1
  host_unmount
  prep_mount
  mkdir -p "$APPDATA/rclone-nzbdav/cache" "$STATE_DIR"
  echo "$sig" > "$STATE_DIR/mount.sig" 2>/dev/null || true
  prclone mount "$RCLONE_REMOTE:" "$MOUNT_HOST" --daemon "${RCLONE_FLAGS[@]}" \
    --cache-dir "$APPDATA/rclone-nzbdav/cache" \
    --log-file "$STATE_DIR/rclone.log" --log-level NOTICE || return 1
  local i
  for i in $(seq 1 20); do host_healthy && return 0; sleep 3; done
  return 1
}

# ---- InfiniDysk 2.x ---------------------------------------------------------------
# Arr-Instanzen brauchen feste IDs, sonst legt 2.x sie bei jedem Start neu an
ND2_ID_RADARR="6d656469-6173-4000-8000-000000000001"
ND2_ID_SONARR="6d656469-6173-4000-8000-000000000002"
ND2_ID_WHISPARR="6d656469-6173-4000-8000-000000000003"
nd_start2() {
  mkdir -p "$APPDATA/infinidysk-2"
  # Neuinstallation: Zugangsdaten selbst erzeugen; nach einem Upgrade sind es die übernommenen
  [[ -n ${NZBDAV_API_KEY:-} ]] || { NZBDAV_API_KEY=$(genkey); save_secret NZBDAV_API_KEY "$NZBDAV_API_KEY"; }
  [[ -n ${WEBDAV_USER:-} ]]    || { WEBDAV_USER=webdav;      save_secret WEBDAV_USER "$WEBDAV_USER"; }
  [[ -n ${WEBDAV_PASS:-} ]]    || { WEBDAV_PASS=$(genkey);   save_secret WEBDAV_PASS "$WEBDAV_PASS"; }
  # Admin-API-Key (X-Api-Key, getrennt vom SAB-Key): für die Live-Werte in der iOS-App (/api/v1/live)
  [[ -n ${ND_ADMIN_KEY:-} ]]   || { ND_ADMIN_KEY=$(genkey);  save_secret ND_ADMIN_KEY "$ND_ADMIN_KEY"; }
  local env=(-e "PUID=$PUID" -e "PGID=$PGID" -e "TZ=$TZ"
             -e "INFINIDYSK__MOUNT__DIR=$MOUNT_CT"
             -e "INFINIDYSK__SAB__API_KEY=$NZBDAV_API_KEY" -e "INFINIDYSK__AUTH__API_KEY=$ND_ADMIN_KEY"
             -e "INFINIDYSK__WEBDAV__USER=$WEBDAV_USER" -e "INFINIDYSK__WEBDAV__PASSWORD=$WEBDAV_PASS")
  local vol=(-v "$APPDATA/infinidysk-2:/config") cats
  # Admin-Konto nur, wenn noch keins existiert (Neuinstallation); mind. 8 Zeichen
  (( ${#ADMIN_PASS} >= 8 )) && env+=(-e "INFINIDYSK_ADMIN_USERNAME=$ADMIN_USER" -e "INFINIDYSK_ADMIN_PASSWORD=$ADMIN_PASS")
  cats=$(jq -nc --arg m "$CAT_MOVIES" --arg t "$CAT_TV" --arg a "$CAT_ADULT" --arg mu "$CAT_MUSIC" \
         --argjson w "$([[ $WHISPARR_ENABLED == true ]] && echo true || echo false)" \
         --argjson l "$([[ $LIDARR_ENABLED == true ]] && echo true || echo false)" \
         '[$m, $t] + (if $w then [$a] else [] end) + (if $l then [$mu] else [] end) | unique')
  env+=(-e "INFINIDYSK__SAB__CATEGORIES=$cats")
  if [[ $INFINIDYSK_ARR == true ]]; then
    env+=(-e "INFINIDYSK__ARR_INSTANCES=$(jq -nc --arg ra "http://$SERVER_IP:$P_RADARR" --arg rk "$KEY_RADARR" \
               --arg sa "http://$SERVER_IP:$P_SONARR" --arg sk "$KEY_SONARR" --arg ir "$ND2_ID_RADARR" --arg is "$ND2_ID_SONARR" \
               --arg wa "http://$SERVER_IP:$P_WHISPARR" --arg wk "${KEY_WHISPARR:-}" --arg iw "$ND2_ID_WHISPARR" \
               --argjson wh "$([[ $WHISPARR_ENABLED == true && -n ${KEY_WHISPARR:-} ]] && echo true || echo false)" \
               '[{id:$ir, name:"Radarr", profile:"radarr", url:$ra, api_key:$rk},
                 {id:$is, name:"Sonarr", profile:"sonarr", url:$sa, api_key:$sk}]
                + (if $wh then [{id:$iw, name:"Whisparr", profile:"whisparr", url:$wa, api_key:$wk}] else [] end)')"
          -e 'INFINIDYSK__IMPORTS__LIBRARY_DIRS=[{"path":"/data/media","arr_path":"/data/media"}]')
    vol+=(-v "$DATA/media:/data/media")
  fi
  if nd_fuse; then
    # eingebauter FUSE-Mount. Gebunden wird das ELTERNverzeichnis mit :rshared – den Mount-Ordner
    # selbst zu binden geht schief: 2.x räumt beim Start "alte" Mounts dort weg und erwischt dabei
    # den Bind, danach kommt der neue Mount nicht mehr auf dem Host an.
    vol+=(--device /dev/fuse --cap-add SYS_ADMIN --security-opt apparmor=unconfined
          -v "${MOUNT_HOST%/*}:${MOUNT_CT%/*}:rshared")
    # Readahead setzen dürfen (sonst nur Warnung) – nur wenn der Host das zulässt
    [[ -w /sys/devices/virtual/bdi ]] && vol+=(-v /sys/devices/virtual/bdi:/sys/devices/virtual/bdi:rw)
  else
    env+=(-e INFINIDYSK__MOUNT__FUSE=false)
    if [[ $RCLONE_RC == true ]]; then
      env+=(-e INFINIDYSK__RCLONE_RC__ENABLED=true -e "INFINIDYSK__RCLONE_RC__URL=http://$SERVER_IP:$P_RCLONE_RC"
            -e "INFINIDYSK__RCLONE_RC__FS=$RCLONE_REMOTE:" -e "INFINIDYSK__RCLONE_RC__USER=$RC_USER"
            -e "INFINIDYSK__RCLONE_RC__PASSWORD=$RC_PASS")
    fi
  fi
  run_ct infinidysk $P_INFINIDYSK "" -- \
    --platform "$ND2_PLATFORM" "${env[@]}" -p "$P_INFINIDYSK:3000" "${vol[@]}" \
    "${ND2_IMG:-$IMG_INFINIDYSK2}"
}

# ---- InfiniDysk 2.x: latest mit automatischem Rollback ---------------------------------
# 2.x läuft auf IMG_INFINIDYSK2 (latest oder nightly, INFINIDYSK_CHANNEL). Startet ein neues Image nicht sauber (Absturz, Neustart-
# Schleife, kein /healthz, falsche Architektur wie beim kaputten ARM-Image), kommt das zuletzt
# funktionierende zurück, samt der Konfiguration von vor dem Update (neue Versionen migrieren die DB).
#   ND2_STABLE_TAG             lokaler Tag des letzten Images, das sauber lief
#   infinidysk2.stable         id/digest/version davon – Rückweg, falls "docker image prune -a" den Tag löscht
#   infinidysk2.bad            Image-ID, die nicht startete -> wird erst wieder probiert, wenn latest sich ändert
#   infinidysk-2.pre-update    Konfiguration vor dem Start eines noch nicht erprobten Images
ND2_STABLE_TAG="mediastack/infinidysk-next:stable"
ND2_FALLBACK_IMG="ghcr.io/infinidysk/infinidysk-next:v2.1.0"   # bekannt gut, falls noch nichts gemerkt ist
ND2_BACKUP="$APPDATA/infinidysk-2.pre-update"
ND2_START_TIMEOUT=${ND2_START_TIMEOUT:-300}
ND2_TRIAL=0
# Architektur: die des Docker-Hosts (Unraid/x86 -> linux/amd64, ARM-Server -> linux/arm64). Die Images sind
# Multi-Arch (amd64 + arm64); fest angegeben, damit nie das falsche (z. B. kaputte ARM-)Image gezogen wird.
ND2_PLATFORM=${ND2_PLATFORM:-linux/$(docker version -f '{{.Server.Arch}}' 2>/dev/null || echo amd64)}
[[ $ND2_PLATFORM =~ ^linux/(amd64|arm64)$ ]] || ND2_PLATFORM=linux/amd64

nd2_id()  { docker image inspect -f '{{.Id}}' "$1" 2>/dev/null; }
nd2_arch_ok() { [[ $(docker image inspect -f '{{.Os}}/{{.Architecture}}' "$1" 2>/dev/null) == "$ND2_PLATFORM" ]]; }
nd2_repo() { local r=${IMG_INFINIDYSK2%%@*}; [[ ${r##*/} == *:* ]] && r=${r%:*}; echo "$r"; }
nd2_ver() {  # image -> Version (OCI-Label) oder kurze ID
  local v id; v=$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' "$1" 2>/dev/null || true)
  if [[ -z $v || $v == "<no value>" ]]; then id=$(nd2_id "$1" || true); id=${id#sha256:}; v=${id:0:12}; fi
  echo "${v:-?}"
}

nd2_digest() {  # image -> Registry-Digest (sha256:…) des Multi-Arch-Index, leer wenn unbekannt
  local d; d=$(docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' "$1" 2>/dev/null \
               | grep -m1 -F "$(nd2_repo)@" || true)
  echo "${d#*@}"
}
# Verlauf: jede erprobte Version mit Ergebnis (für die Auswahl im Dashboard/in der App)
nd2_hist() {  # image tag ok|bad [grund]
  local f="$STATE_DIR/infinidysk2.history"
  mkdir -p "$STATE_DIR"
  jq -nc --arg at "$(date '+%F %T')" --arg tag "$2" --arg v "$(nd2_ver "$1")" --arg d "$(nd2_digest "$1")" \
         --arg id "$(nd2_id "$1" || true)" --argjson ok "$([[ $3 == ok ]] && echo true || echo false)" --arg why "${4:-}" \
         '{at:$at, tag:$tag, version:$v, digest:$d, id:$id, ok:$ok, why:$why}' >> "$f" 2>/dev/null || true
  [[ $(wc -l < "$f") -gt 200 ]] && { tail -n 100 "$f" > "$f.tmp" && mv -f "$f.tmp" "$f"; }
  return 0
}
# Zustand für den Agent (Versionsauswahl): $AGENT_STATE/infinidysk.json
nd2_export() {
  [[ -d $AGENT_STATE ]] || return 0
  local cur="" ci="" bad st
  if exists infinidysk; then ci=$(docker inspect -f '{{.Image}}' infinidysk 2>/dev/null || true); fi
  [[ -n $ci ]] && cur=$(jq -nc --arg v "$(nd2_ver "$ci")" --arg d "$(nd2_digest "$ci")" --arg id "$ci" \
                     --arg img "$(docker inspect -f '{{.Config.Image}}' infinidysk 2>/dev/null)" \
                     --argjson run "$(running infinidysk && echo true || echo false)" \
                     '{version:$v, digest:$d, id:$id, image:$img, running:$run}')
  bad=$(cat "$STATE_DIR/infinidysk2.bad" 2>/dev/null || true)
  st=$(sed -n 's/^id=//p' "$STATE_DIR/infinidysk2.stable" 2>/dev/null || true)
  jq -n --argjson ndv "$(nd_ver)" --arg target "$ND2_TARGET" --arg repo "$(nd2_repo)" --arg plat "$ND2_PLATFORM" \
        --argjson fixed "$([[ -n $ND2_IMG_FIXED ]] && echo true || echo false)" \
        --argjson auto "$([[ $INFINIDYSK_AUTO_UPDATE == true ]] && echo true || echo false)" \
        --argjson cur "${cur:-null}" --arg bad "$bad" \
        --arg sid "$st" --arg sv "$(sed -n 's/^version=//p' "$STATE_DIR/infinidysk2.stable" 2>/dev/null || true)" \
        --arg sd "$(sed -n 's/^digest=//p' "$STATE_DIR/infinidysk2.stable" 2>/dev/null | sed 's/.*@//' || true)" \
        --arg since "$(sed -n 's/^since=//p' "$STATE_DIR/infinidysk2.stable" 2>/dev/null || true)" \
        --slurpfile hist <(cat "$STATE_DIR/infinidysk2.history" 2>/dev/null || true) \
        '{nd_ver:$ndv, target:$target, repo:$repo, platform:$plat, image_fixed:$fixed, auto_update:$auto, running:$cur,
          stable:(if $sid == "" then null else {id:$sid, version:$sv, digest:$sd, since:$since} end),
          bad_id:(if $bad == "" then null else $bad end),
          history:($hist | reverse | .[0:30]), t:now}' > "$AGENT_STATE/infinidysk.json.tmp" 2>/dev/null \
    && mv -f "$AGENT_STATE/infinidysk.json.tmp" "$AGENT_STATE/infinidysk.json" || rm -f "$AGENT_STATE/infinidysk.json.tmp"
  return 0
}

# Image als stabil merken (lokaler Tag + Digest in der Zustandsdatei)
nd2_mark_stable() {  # image
  local id dig; id=$(nd2_id "$1") || return 0
  [[ -n $id ]] || return 0
  docker tag "$id" "$ND2_STABLE_TAG" >/dev/null 2>&1 || return 0
  dig=$(docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' "$id" 2>/dev/null \
        | grep -m1 -F "$(nd2_repo)@" || true)
  mkdir -p "$STATE_DIR"
  printf 'id=%s\ndigest=%s\nversion=%s\nsince=%s\n' "$id" "$dig" "$(nd2_ver "$id")" "$(date '+%F %T')" \
    > "$STATE_DIR/infinidysk2.stable"
  [[ $(cat "$STATE_DIR/infinidysk2.bad" 2>/dev/null) == "$id" ]] && rm -f "$STATE_DIR/infinidysk2.bad"
  return 0
}

# Stabiles Image lokal bereitstellen (Tag, sonst per Digest, sonst die bekannt gute Version laden)
nd2_have_stable() {
  nd2_id "$ND2_STABLE_TAG" >/dev/null && return 0
  local ref dig; dig=$(sed -n 's/^digest=//p' "$STATE_DIR/infinidysk2.stable" 2>/dev/null || true)
  for ref in $dig "$ND2_FALLBACK_IMG"; do
    printf '    lade stabile InfiniDysk-Version %s ' "$ref"
    if docker pull -q --platform "$ND2_PLATFORM" "$ref" >/dev/null 2>&1 && nd2_arch_ok "$ref" \
       && docker tag "$ref" "$ND2_STABLE_TAG" >/dev/null 2>&1; then echo " ok"; return 0; fi
    echo " fehlgeschlagen"
  done
  return 1
}

# Welches Image starten? Setzt ND2_IMG (latest oder ND2_STABLE_TAG)
nd2_pick() {
  ND2_IMG=$IMG_INFINIDYSK2
  # erster Lauf mit dieser Logik: was gerade läuft (bisher fest gepinnt), gilt als stabil
  if ! nd2_id "$ND2_STABLE_TAG" >/dev/null && [[ ! -f $STATE_DIR/infinidysk2.stable ]] \
     && running infinidysk && [[ $(docker inspect -f '{{.Config.Image}}' infinidysk) == *infinidysk-next* ]]; then
    nd2_mark_stable "$(docker inspect -f '{{.Image}}' infinidysk)"
    nd2_hist "$ND2_STABLE_TAG" "$(docker inspect -f '{{.Config.Image}}' infinidysk | sed 's/.*://')" ok "lief bereits"
    log "InfiniDysk: $(nd2_ver "$ND2_STABLE_TAG") als stabile Version gemerkt (Rückweg)"
  fi
  if (( ${ND2_FORCE_PULL:-0} )) || ! nd2_id "$IMG_INFINIDYSK2" >/dev/null; then
    printf '    lade %s ' "$IMG_INFINIDYSK2"
    if docker pull -q --platform "$ND2_PLATFORM" "$IMG_INFINIDYSK2" >/dev/null 2>&1; then echo " ok"
    else
      echo " fehlgeschlagen"
      nd2_have_stable && { ND2_IMG=$ND2_STABLE_TAG; warn "InfiniDysk: $IMG_INFINIDYSK2 nicht ladbar – nehme die stabile Version"; }
      return 0
    fi
  fi
  local id; id=$(nd2_id "$IMG_INFINIDYSK2")
  if ! nd2_arch_ok "$id"; then
    warn "InfiniDysk: $IMG_INFINIDYSK2 ist kein $ND2_PLATFORM-Image ($(docker image inspect -f '{{.Os}}/{{.Architecture}}' "$id"))"
    echo "$id" > "$STATE_DIR/infinidysk2.bad"
  fi
  # bewusst in der Versionsauswahl gewählt: auch eine als defekt gemerkte Version noch einmal probieren
  (( ${ND2_FORCE_PULL:-0} )) && nd2_arch_ok "$id" && rm -f "$STATE_DIR/infinidysk2.bad"
  if [[ $(cat "$STATE_DIR/infinidysk2.bad" 2>/dev/null) == "$id" ]] && nd2_have_stable; then
    log "InfiniDysk: ${IMG_INFINIDYSK2##*:} ($(nd2_ver "$id")) ist als defekt gemerkt – bleibe auf $(nd2_ver "$ND2_STABLE_TAG")"
    ND2_IMG=$ND2_STABLE_TAG
  fi
  return 0
}

# Vor dem Start eines noch nicht erprobten Images: Container stoppen, Konfiguration sichern
nd2_prepare() {
  ND2_TRIAL=0
  local id stable; id=$(nd2_id "$ND2_IMG" || true); stable=$(nd2_id "$ND2_STABLE_TAG" || true)
  [[ -n $id && $id != "$stable" ]] || return 0
  [[ $(docker inspect -f '{{.Image}}' infinidysk 2>/dev/null) == "$id" ]] && return 0   # läuft schon
  ND2_TRIAL=1
  [[ -n $(ls -A "$APPDATA/infinidysk-2" 2>/dev/null) ]] || return 0
  log "InfiniDysk: neue Version $(nd2_ver "$id") – sichere die Konfiguration für den Rückweg"
  if exists infinidysk; then remove_ct infinidysk; nd_release_mount; fi
  rm -rf "$ND2_BACKUP"
  if ! cp -a "$APPDATA/infinidysk-2" "$ND2_BACKUP"; then
    rm -rf "$ND2_BACKUP"
    if nd2_have_stable; then warn "  Sicherung fehlgeschlagen – bleibe auf der stabilen Version"; ND2_IMG=$ND2_STABLE_TAG; ND2_TRIAL=0
    else warn "  Sicherung fehlgeschlagen – starte ohne Rückweg"; fi
  fi
  return 0
}

# Startet der Container sauber? /healthz antwortet und keine Neustarts/Abstürze
nd2_check() {
  ND_FAIL=""; local i=0 t=$ND2_START_TIMEOUT code st
  printf '    prüfe Start von InfiniDysk ' 
  while :; do
    st=$(docker inspect -f '{{.State.Status}} {{.RestartCount}}' infinidysk 2>/dev/null || echo "fehlt 0")
    if [[ $st != "running 0" && $st != "created 0" ]]; then
      echo " ($st)"; ND_FAIL="Container ${st% *}, Neustarts: ${st#* }"; return 1
    fi
    code=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$ND/healthz" || true)
    [[ $code =~ ^2 ]] && break
    (( i++ >= t/3 )) && { echo " (HTTP ${code:-keine Antwort})"; ND_FAIL="/healthz nach ${t}s: HTTP ${code:-keine Antwort}"; return 1; }
    printf '.'; sleep 3
  done
  sleep 15    # stürzt er kurz nach dem Start ab?
  st=$(docker inspect -f '{{.State.Status}} {{.RestartCount}}' infinidysk 2>/dev/null || echo "fehlt 0")
  [[ $st == "running 0" ]] || { echo " ($st)"; ND_FAIL="kurz nach dem Start: ${st% *}, Neustarts: ${st#* }"; return 1; }
  echo " ok"
}

# Neues Image startete nicht: merken, Konfiguration zurück, stabile Version starten
nd2_rollback() {
  local bad_ver why=$ND_FAIL; bad_ver=$(nd2_ver "$ND2_IMG")
  warn "InfiniDysk $bad_ver startet nicht sauber: $why"
  docker logs --tail 15 infinidysk 2>&1 | sed 's/^/      /' >&2 || true
  nd2_id "$ND2_IMG" > "$STATE_DIR/infinidysk2.bad" || true
  nd2_hist "$ND2_IMG" "$ND2_TARGET" bad "$why"
  if ! nd2_have_stable; then
    warn "Keine stabile Version für den Rückweg vorhanden – InfiniDysk bleibt auf $bad_ver"
    notify "InfiniDysk-Update fehlgeschlagen" "$bad_ver: $why – kein Rückweg vorhanden" 3
    return 1
  fi
  remove_ct infinidysk; nd_release_mount
  if [[ -d $ND2_BACKUP ]]; then
    rm -rf "$APPDATA/infinidysk-2.failed"
    mv "$APPDATA/infinidysk-2" "$APPDATA/infinidysk-2.failed" && mv "$ND2_BACKUP" "$APPDATA/infinidysk-2"
    log "  Konfiguration von vor dem Update zurückgeholt (Stand von $bad_ver: $APPDATA/infinidysk-2.failed)"
  fi
  ND2_IMG=$ND2_STABLE_TAG; ND2_TRIAL=0
  log "InfiniDysk: Rollback auf $(nd2_ver "$ND2_IMG")"
  nd_start2
  if nd2_check; then
    nd2_mark_stable "$ND2_IMG"
    notify "InfiniDysk-Update zurückgerollt" "$bad_ver: $why – $(nd2_ver "$ND2_IMG") läuft wieder" 3
  else
    warn "Auch die stabile Version startet nicht: $ND_FAIL"
    notify "InfiniDysk startet nicht" "$bad_ver und Rückweg $(nd2_ver "$ND2_IMG") fehlgeschlagen – docker logs infinidysk" 5
    return 1
  fi
}

# rclone abschalten, wenn InfiniDysk 2.x selbst mountet
nd_stop_rclone() {
  local did=0
  if exists rclone-nzbdav; then remove_ct rclone-nzbdav; did=1; fi
  if [[ $RCLONE_MODE == systemd ]] && { systemctl is-enabled -q mediastack-mount.service 2>/dev/null \
                                        || systemctl is-active -q mediastack-mount.service 2>/dev/null; }; then
    systemctl disable --now mediastack-mount.service >/dev/null 2>&1 || true; did=1
  fi
  if pgrep -f "rclone mount $RCLONE_REMOTE: $MOUNT_HOST" >/dev/null 2>&1 \
     || awk -v m="$MOUNT_HOST" '$2==m && $3=="fuse.rclone"' /proc/mounts | grep -q .; then
    host_unmount; did=1
  fi
  (( did )) && log "  rclone abgeschaltet – den Mount macht jetzt InfiniDysk"
  return 0
}

# Mount von 2.x lösen (rclone-Mounts bleiben unangetastet)
nd_release_mount() {
  local i
  for i in 1 2 3 4 5; do
    awk -v m="$MOUNT_HOST" '$2==m && $3 ~ /^fuse/ && $3 != "fuse.rclone"' /proc/mounts | grep -q . || break
    fusermount -uz "$MOUNT_HOST" 2>/dev/null || fusermount3 -uz "$MOUNT_HOST" 2>/dev/null || umount -l "$MOUNT_HOST" 2>/dev/null || true
    sleep 1
  done
  return 0
}

nd_migrate() {
  ND_FAIL=""
  log "InfiniDysk 1.x → 2.x"
  printf '    lade %s ' "$IMG_INFINIDYSK2"
  docker pull -q --platform "$ND2_PLATFORM" "$IMG_INFINIDYSK2" >/dev/null 2>&1 || { echo; ND_FAIL="Image $IMG_INFINIDYSK2 nicht ladbar"; return 1; }
  echo " ok"
  if [[ -f $APPDATA/infinidysk/db.sqlite || -n $(ls -A "$APPDATA/infinidysk" 2>/dev/null) ]]; then
    exists infinidysk && docker stop -t 60 infinidysk >/dev/null 2>&1
    rm -rf "$APPDATA/infinidysk-2"
    if ! cp -a "$APPDATA/infinidysk" "$APPDATA/infinidysk-2"; then
      ND_FAIL="Kopieren der Konfiguration fehlgeschlagen"; docker start infinidysk >/dev/null 2>&1 || true; return 1
    fi
    log "  Konfiguration kopiert nach $APPDATA/infinidysk-2 (1.x bleibt unverändert)"
    log "  Trockenlauf (import-report):"
    local rc=0
    docker run --rm --platform "$ND2_PLATFORM" -e "TZ=$TZ" -v "$APPDATA/infinidysk-2:/config" "$IMG_INFINIDYSK2" import-report 2>&1 \
      | sed 's/^/      /' || rc=$?
    if (( rc )); then
      ND_FAIL="import-report meldet einen Fehler (Exit $rc)"; docker start infinidysk >/dev/null 2>&1 || true; return 1
    fi
  else
    log "  keine 1.x-Daten – 2.x wird neu eingerichtet"
  fi
  echo 2 > "$STATE_DIR/infinidysk.ver"
  if nd_fuse; then nd_stop_rclone; fi
  return 0
}

# Nach dem ersten Start: WebDAV, Mount auf Host + in den Apps, ein Symlink lesbar
nd_verify() {
  ND_FAIL=""; local code c i l t
  code=$(curl -s -o /dev/null -m 15 -w '%{http_code}' -u "${WEBDAV_USER:-}:${WEBDAV_PASS:-}" \
         -X PROPFIND -H 'Depth: 1' "$ND/" || true)
  [[ $code == 207 ]] || { ND_FAIL="WebDAV-Login liefert HTTP ${code:-–}"; return 1; }
  log "  WebDAV ok"
  nd_fuse || return 0
  for i in $(seq 1 40); do host_healthy && break; sleep 3; done
  host_healthy || { ND_FAIL="Mount $MOUNT_HOST auf dem Host nicht sichtbar (/dev/fuse im Container verfügbar?)"; return 1; }
  log "  Mount auf dem Host ok"
  for c in radarr sonarr "$MS_CT" $([[ $WHISPARR_ENABLED == true ]] && echo whisparr) $(exists mediastack-backdrops && echo mediastack-backdrops) $(exists plex && echo plex) $(exists lidarr && echo lidarr); do
    exists "$c" && running "$c" || continue
    timeout 15 docker exec "$c" ls -A "$MOUNT_CT" 2>/dev/null | grep -q completed-symlinks && continue
    docker restart "$c" >/dev/null; sleep 8
    timeout 15 docker exec "$c" ls -A "$MOUNT_CT" 2>/dev/null | grep -q completed-symlinks \
      || { ND_FAIL="Mount in $c leer"; return 1; }
  done
  log "  Mount in den Apps ok"
  l=$(find "$DATA/media" -type l -print -quit 2>/dev/null || true)
  if [[ -n $l ]]; then
    t=$(readlink "$l"); t=${t/#$MOUNT_CT/$MOUNT_HOST}
    timeout 120 head -c 1048576 "$t" >/dev/null 2>&1 || { ND_FAIL="Bibliotheks-Symlink nicht lesbar: ${l#"$DATA"/media/}"; return 1; }
    log "  Symlink lesbar: ${l#"$DATA"/media/}"
  fi
  return 0
}

# ---- Neustartfest: Hooks + go-Eintrag ----------------------------------------
# 1. disks_mounted (nach dem Einhängen der Platten, VOR Docker): Mountpunkt
#    als shared-Bind-Mount vorbereiten.
# 2. started (Array + Docker laufen): Watchdog im Boot-Modus starten.
# 3. Zusätzlich startet die go-Datei einen Boot-Wächter im Hintergrund, der
#    wartet, bis das Array (und damit das Script) da ist – falls der started-
#    Hook nicht greift. Doppelte Läufe verhindert das Lock im Watchdog.
# Die Event-Verzeichnisse liegen im RAM; die go-Datei legt sie bei jedem Boot an.
HOOK_DIR=/boot/config/plugins/mediastack
HOOK_SRC=$HOOK_DIR/mount-prep.sh
HOOK_DST=/usr/local/emhttp/plugins/mediastack/event/disks_mounted
HOOK2_SRC=$HOOK_DIR/started.sh
HOOK2_DST=/usr/local/emhttp/plugins/mediastack/event/started
BOOT_SRC=$HOOK_DIR/boot-watch.sh
install_boot_hooks() {
  mkdir -p "$HOOK_DIR"
  cat > "$HOOK_SRC" <<EOF
#!/bin/bash
# mediastack: Mountpunkt für rclone "shared" machen
M="$MOUNT_HOST"
mkdir -p "\$M"
mountpoint -q "\$M" || mount --bind "\$M" "\$M"
mount --make-shared "\$M"
logger -t mediastack "Mountpunkt \$M vorbereitet (shared)"
EOF
  install -D -m 755 "$HOOK_SRC" "$HOOK_DST"

  cat > "$HOOK2_SRC" <<EOF
#!/bin/bash
# mediastack: rclone-Mount nach dem Array-Start einhängen
logger -t mediastack "Event started: starte Watchdog (boot)"
setsid nohup bash "$SELF" watchdog boot >/dev/null 2>&1 < /dev/null &
EOF
  install -D -m 755 "$HOOK2_SRC" "$HOOK2_DST"

  cat > "$BOOT_SRC" <<EOF
#!/bin/bash
# mediastack: Boot-Wächter – wartet bis zu 60 Min. auf Array + Docker,
# dann Watchdog im Boot-Modus (falls der started-Hook nicht gegriffen hat)
for i in \$(seq 1 360); do
  [ -f "$SELF" ] && docker info >/dev/null 2>&1 && break
  sleep 10
done
[ -f "$SELF" ] || { logger -t mediastack "Boot-Wächter: Script nicht gefunden ($SELF)"; exit 0; }
logger -t mediastack "Boot-Wächter: Array/Docker bereit, starte Watchdog (boot)"
exec bash "$SELF" watchdog boot
EOF

  local go=/boot/config/go
  if [[ -f $go ]] && ! grep -q '# >>> mediastack v5' "$go"; then
    log "Aktualisiere Boot-Eintrag in $go"
    sed -i '/# >>> mediastack/,/# <<< mediastack/d' "$go"
    cat >> "$go" <<EOF

# >>> mediastack v5 (rclone-Mount: Hooks, Boot-Wächter, Watchdog-Cron)
install -D -m 755 $HOOK_SRC $HOOK_DST
install -D -m 755 $HOOK2_SRC $HOOK2_DST
bash $HOOK_SRC
setsid nohup bash $BOOT_SRC >/dev/null 2>&1 < /dev/null &
/usr/local/sbin/update_cron
# <<< mediastack
EOF
  fi
}

# Status der Neustart-Absicherung (für doctor)
boot_status_ok() {
  if [[ $PLATFORM != unraid ]]; then
    if host_mode && ! nd_fuse; then systemctl is-enabled -q mediastack-mount.service 2>/dev/null || return 1; fi
    if [[ $WATCHDOG_ENABLED == true ]]; then systemctl is-active -q mediastack-watchdog.timer 2>/dev/null || return 1; fi
    return 0
  fi
  [[ -x $HOOK_DST && -x $HOOK2_DST && -f $BOOT_SRC ]] || return 1
  grep -q '# >>> mediastack v5' /boot/config/go 2>/dev/null || return 1
  if [[ $WATCHDOG_ENABLED == true ]]; then grep -qF "$(basename "$SELF") watchdog" /etc/cron.d/root 2>/dev/null || return 1; fi
  return 0
}

# Unraid: /etc/cron.d liegt im RAM. update_cron baut /etc/cron.d/root bei jedem
# Boot neu – aber nur aus *.cron-Dateien von INSTALLIERTEN Plugins. "mediastack"
# ist kein Plugin, deshalb liegt die Datei im dynamix-Ordner (Unraid selbst),
# der immer eingelesen wird.
CRON_FILE=/boot/config/plugins/dynamix/mediastack.cron
CRON_OLD=/boot/config/plugins/mediastack/mediastack.cron
WD_SERVICE=/etc/systemd/system/mediastack-watchdog.service
WD_TIMER=/etc/systemd/system/mediastack-watchdog.timer
install_watchdog_systemd() {
  if [[ $WATCHDOG_ENABLED == true ]]; then
    cat > "$WD_SERVICE" <<EOF
[Unit]
Description=mediastack: rclone-Mount prüfen und reparieren
After=docker.service

[Service]
Type=oneshot
ExecStart=/bin/bash $SELF watchdog
EOF
    cat > "$WD_TIMER" <<EOF
[Unit]
Description=mediastack: Watchdog alle 5 Minuten

[Timer]
OnBootSec=5min
OnUnitActiveSec=5min

[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
    systemctl enable --now mediastack-watchdog.timer >/dev/null 2>&1 || true
    log "Watchdog aktiv (systemd-Timer alle 5 Min., Log: $LOGHINT)"
  else
    systemctl disable --now mediastack-watchdog.timer >/dev/null 2>&1 || true
    rm -f "$WD_SERVICE" "$WD_TIMER"; systemctl daemon-reload
  fi
}

install_watchdog() {
  [[ $PLATFORM == unraid ]] || { install_watchdog_systemd; return; }
  rm -f "$CRON_OLD"
  mkdir -p "$(dirname "$CRON_FILE")"
  if [[ $WATCHDOG_ENABLED == true ]]; then
    {
      echo "# mediastack: rclone-Mount alle 5 Minuten prüfen und reparieren"
      printf '*/5 * * * * [ -f %q ] && bash %q watchdog >/dev/null 2>&1\n' "$SELF" "$SELF"
    } > "$CRON_FILE"
    log "Watchdog aktiv (alle 5 Min., Log: $LOGHINT)"
  else
    rm -f "$CRON_FILE"
  fi
  /usr/local/sbin/update_cron >/dev/null 2>&1 || true
}

DOC_AUTO=0    # 1 = ohne Rückfrage reparieren
DOC_QUIET=0   # 1 = nur Syslog (Watchdog)
dmsg() { if (( DOC_QUIET )); then logger -t mediastack "$*"; else echo "$*"; fi; }
ok()   { (( DOC_QUIET )) || echo "  ${c_g}✔${c_0} $*"; }
LAST_BAD=""
bad()  { LAST_BAD="$*"; if (( DOC_QUIET )); then logger -t mediastack "Problem: $*"; else echo "  ${c_r}✘${c_0} $*"; fi; }
ask()  { (( DOC_AUTO )) && return 0; local a; read -rp "    → $*? [J/n] " a; [[ -z $a || $a =~ ^[jJyY] ]]; }
running() { [[ $(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null) == true ]]; }
has_content() { grep -q 'completed-symlinks' <<<"$1"; }

# Prüft die Kette InfiniDysk → WebDAV → rclone → Container-Mount → Host → Apps.
# Beim ersten Fehler: FIX = Reparaturfunktion, FIX_DESC = Beschreibung.
check_chain() {
  FIX=""; FIX_DESC=""
  local out code c broken=()

  if ! exists infinidysk; then bad "Container infinidysk fehlt"; return 1; fi
  if ! running infinidysk; then
    bad "InfiniDysk läuft nicht"; FIX=fix_start_infinidysk; FIX_DESC="InfiniDysk starten"; return 1; fi
  code=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$ND/" || true)
  if [[ ! $code =~ ^[234] ]]; then
    bad "InfiniDysk antwortet nicht (HTTP ${code:-–})"
    FIX=fix_restart_infinidysk; FIX_DESC="InfiniDysk neu starten"; return 1; fi
  ok "InfiniDysk erreichbar ($ND)"

  detect_dav
  code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' -u "${WEBDAV_USER:-}:${WEBDAV_PASS:-}" \
         -X PROPFIND -H 'Depth: 1' "$DAV_URL" || true)
  if [[ $code != 207 ]]; then
    bad "WebDAV-Login fehlgeschlagen (HTTP $code)"
    FIX=fix_new_creds; FIX_DESC="WebDAV-Zugangsdaten neu eingeben"; return 1; fi
  if (( DAV_BACKEND )); then ok "WebDAV-Login (Backend-Port $P_WEBDAV)"
  elif [[ $(nd_ver) == 2 ]]; then ok "WebDAV-Login (2.x, Port $P_INFINIDYSK)"
  else
    ok "WebDAV-Login (Port $P_INFINIDYSK)"
    (( DOC_QUIET )) || echo "  ${c_y}!${c_0} WebDAV läuft über den Frontend-Proxy (langsamer). Empfohlen: InfiniDysk-Port 8080 als Host-Port $P_WEBDAV veröffentlichen."
  fi
  if ! nd_fuse; then
  if [[ $(conf_url) != "$DAV_URL" && -n $(conf_url) ]]; then
    bad "rclone nutzt $(conf_url), erwartet $DAV_URL"
    FIX=fix_rewrite_conf; FIX_DESC="rclone auf $DAV_URL umstellen und neu mounten"; return 1; fi

  if host_mode; then
    local what="rclone-Plugin"; [[ $RCLONE_MODE == systemd ]] && what="rclone"
    if exists rclone-nzbdav; then
      bad "Alter Container rclone-nzbdav läuft parallel zu $what"
      FIX=fix_remove_rclone_ct; FIX_DESC="Container rclone-nzbdav entfernen und per $what mounten"; return 1; fi
    if [[ ! -x $RCLONE_BIN ]]; then
      bad "$what nicht installiert"
      FIX=fix_install_plugin; FIX_DESC="$what installieren"; return 1; fi
    ok "$what installiert ($("$RCLONE_BIN" version 2>/dev/null | head -1))"
    if ! timeout 30 "$RCLONE_BIN" --config "$RCLONE_CONF" lsd "$RCLONE_REMOTE:" >/dev/null 2>&1; then
      bad "Remote '$RCLONE_REMOTE:' erreicht das WebDAV nicht"
      FIX=fix_rewrite_conf; FIX_DESC="Remote '$RCLONE_REMOTE' neu schreiben und neu mounten"; return 1; fi
    ok "Remote '$RCLONE_REMOTE:' erreicht das WebDAV"
    if ! host_mounted; then
      bad "rclone-Mount unter $MOUNT_HOST läuft nicht"
      FIX=fix_mount; FIX_DESC="rclone-Mount starten, danach Radarr/Sonarr/Jellyfin neu starten"; return 1; fi
  else
  if ! exists rclone-nzbdav; then
    bad "Container rclone-nzbdav fehlt"; FIX=fix_reinstall; FIX_DESC="Installation ausführen"; return 1; fi
  if ! running rclone-nzbdav; then
    bad "rclone-nzbdav läuft nicht"; FIX=fix_propagation; FIX_DESC="rclone-nzbdav starten"; return 1; fi
  ok "rclone-nzbdav läuft"

  if ! timeout 30 docker exec rclone-nzbdav rclone lsd nzbdav: --config /config/rclone/rclone.conf >/dev/null 2>&1; then
    bad "rclone erreicht das WebDAV nicht (rclone.conf veraltet?)"
    FIX=fix_rewrite_conf; FIX_DESC="rclone.conf neu schreiben und rclone neu starten"; return 1; fi
  ok "rclone erreicht das WebDAV"

  if [[ $(docker inspect -f '{{.HostConfig.PidMode}}' rclone-nzbdav 2>/dev/null) != host ]]; then
    bad "rclone-nzbdav ist noch im alten Modus (Mount nur im Container)"
    FIX=fix_reinstall; FIX_DESC="Update ausführen (rclone-nzbdav wird neu angelegt)"; return 1; fi
  fi
  fi   # ! nd_fuse

  if ! mountpoint -q "$MOUNT_HOST" \
     || ! findmnt -no PROPAGATION --target "$MOUNT_HOST" 2>/dev/null | head -1 | grep -q shared; then
    bad "$MOUNT_HOST ist nicht shared – Mount kommt nicht in den Containern an"
    FIX=fix_mount; FIX_DESC="Mountpunkt shared machen, rclone + Radarr/Sonarr/Jellyfin neu starten"; return 1; fi
  out=$(timeout 15 ls -A "$MOUNT_HOST" 2>&1 || true)
  if ! has_content "$out"; then
    bad "Mount auf dem Host leer oder tot"
    FIX=fix_mount; FIX_DESC="Mount aufräumen, rclone + Radarr/Sonarr/Jellyfin neu starten"; return 1; fi
  ok "Mount auf dem Host ($MOUNT_HOST)"

  for c in radarr sonarr "$MS_CT" $([[ $WHISPARR_ENABLED == true ]] && echo whisparr) $(exists mediastack-backdrops && echo mediastack-backdrops) $(exists plex && echo plex) $(exists lidarr && echo lidarr); do
    exists "$c" && running "$c" || continue
    out=$(timeout 15 docker exec "$c" ls -A "$MOUNT_CT" 2>&1 || true)
    if has_content "$out"; then ok "Mount in $c"; else bad "Mount in $c leer"; broken+=("$c"); fi
  done
  if (( ${#broken[@]} )); then
    FIX="fix_restart_apps ${broken[*]}"; FIX_DESC="${broken[*]} neu starten"; return 1; fi
  return 0
}

wait_ct_mount() {
  local i
  for i in $(seq 1 20); do
    timeout 10 ls -A "$MOUNT_HOST" 2>/dev/null | grep -q completed-symlinks && return 0
    sleep 3
  done
  return 1
}
fix_start_infinidysk()   { docker start infinidysk >/dev/null && wait_http "$ND" 120 >/dev/null; }
fix_restart_infinidysk() { docker restart infinidysk >/dev/null && wait_http "$ND" 120 >/dev/null; }
fix_restart_apps() {
  local c
  for c; do exists "$c" && docker restart "$c" >/dev/null && dmsg "    $c neu gestartet"; done
}
# rclone sauber stoppen, Mountpunkt aufräumen + shared machen, rclone starten,
# danach die Apps neu starten, damit sie den Mount sicher sehen
fix_propagation() {
  docker stop -t 30 rclone-nzbdav >/dev/null 2>&1 || true
  prep_mount
  docker start rclone-nzbdav >/dev/null || return 1
  wait_ct_mount || { dmsg "    rclone hat nicht gemountet – docker logs rclone-nzbdav"; return 1; }
  sleep 2
  fix_restart_apps radarr sonarr "$MS_CT" $([[ $WHISPARR_ENABLED == true ]] && echo whisparr) $(exists mediastack-backdrops && echo mediastack-backdrops) $(exists plex && echo plex) $(exists lidarr && echo lidarr)
}
# Plugin-Modus: Mount neu aufbauen, dann Apps neu starten
fix_host_mount() {
  host_unmount
  prep_mount
  host_mount || { dmsg "    rclone-Mount fehlgeschlagen – Log: $STATE_DIR/rclone.log"; return 1; }
  sleep 2
  fix_restart_apps radarr sonarr "$MS_CT" $([[ $WHISPARR_ENABLED == true ]] && echo whisparr) $(exists mediastack-backdrops && echo mediastack-backdrops) $(exists plex && echo plex) $(exists lidarr && echo lidarr)
}
# 2.x: Mount gehört zu InfiniDysk -> neu starten, warten, Apps neu starten
fix_nd_mount() {
  local i
  docker restart infinidysk >/dev/null || return 1
  for i in $(seq 1 40); do host_healthy && break; sleep 3; done
  host_healthy || { dmsg "    InfiniDysk hat nicht gemountet – docker logs infinidysk"; return 1; }
  fix_restart_apps radarr sonarr "$MS_CT" $([[ $WHISPARR_ENABLED == true ]] && echo whisparr) $(exists mediastack-backdrops && echo mediastack-backdrops) $(exists plex && echo plex) $(exists lidarr && echo lidarr)
}
fix_mount() { if nd_fuse; then fix_nd_mount; elif host_mode; then fix_host_mount; else fix_propagation; fi; }
write_conf() { if [[ $RCLONE_MODE == plugin ]]; then write_plugin_remote; else write_rclone_conf; fi; }
fix_rewrite_conf() { write_conf && fix_mount; }
fix_install_plugin() {
  (( DOC_QUIET )) && return 1
  if [[ $RCLONE_MODE == systemd ]]; then ensure_rclone_host && write_rclone_conf && fix_host_mount
  else ensure_rclone_plugin && write_plugin_remote && fix_host_mount; fi
}
fix_remove_rclone_ct() { remove_ct rclone-nzbdav && fix_host_mount; }
fix_new_creds() {
  (( DOC_QUIET )) && return 1
  read -rp  "    WebDAV-Benutzer: " WEBDAV_USER
  read -rsp "    WebDAV-Passwort: " WEBDAV_PASS; echo
  save_secret WEBDAV_USER "$WEBDAV_USER"; save_secret WEBDAV_PASS "$WEBDAV_PASS"
  write_conf && fix_mount
}
fix_reinstall() { (( DOC_QUIET )) && return 1; bash "$SELF" update; }

run_doctor() {
  detect_ip
  ND="http://$SERVER_IP:$P_INFINIDYSK"
  load_secrets
  [[ -n $RC_PASS_CONF ]] && RC_PASS=$RC_PASS_CONF
  local round
  for round in 1 2 3 4 5; do
    (( DOC_QUIET )) || echo "${c_b}── rclone-Mount: Prüfung $round ──${c_0}"
    if check_chain; then
      if (( ! DOC_QUIET )); then
        if boot_status_ok; then ok "Neustart-Absicherung (Hooks, go-Eintrag, Watchdog-Cron)"
        else
          bad "Neustart-Absicherung unvollständig (Hooks/go-Eintrag/Watchdog-Cron)"
          if ask "Hooks, go-Eintrag und Watchdog-Cron neu einrichten"; then
            if [[ $PLATFORM == unraid ]]; then install_boot_hooks
            elif host_mode; then systemctl enable mediastack-mount.service >/dev/null 2>&1 || true; fi
            install_watchdog
            boot_status_ok && ok "Neustart-Absicherung eingerichtet" || bad "Weiterhin unvollständig"
          fi
        fi
      fi
      (( round > 1 )) && DOC_REPAIRED=${DOC_LAST_FIX:-Reparatur}
      if (( DOC_QUIET )); then
        (( round > 1 )) && logger -t mediastack "rclone-Mount repariert"
      else
        log "rclone-Mount ist in Ordnung."
      fi
      return 0
    fi
    if [[ -z $FIX ]]; then dmsg "Keine automatische Reparatur möglich."; return 1; fi
    ask "$FIX_DESC" || return 1
    dmsg "    Repariere: $FIX_DESC"; DOC_LAST_FIX=$FIX_DESC
    $FIX || { dmsg "    Reparatur fehlgeschlagen: $FIX_DESC"; return 1; }
  done
  dmsg "Nach 5 Durchläufen weiterhin fehlerhaft – docker logs rclone-nzbdav prüfen."
  return 1
}

# ------------------------------- Sub-Kommandos -------------------------------
SELF="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
SELF_NAME="$(basename "$SELF")"
usage() { sed -n '/^#  Aufruf/,/^#$/p' "$SELF" | sed 's/^#//'; }

CMD=${1:-install}; shift || true
APPLY=0; PULL=0
case "$CMD" in
  status)
    docker ps -a --filter "name=^($(IFS='|'; echo "${CONTAINERS[*]}"))$" \
      --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
    echo "Script-Version: $SCRIPT_VERSION"; exit 0 ;;
  doctor|diagnose)
    [[ $EUID -eq 0 ]] || die "Bitte als root ausführen."
    [[ ${1:-} == -y || ${1:-} == --yes ]] && DOC_AUTO=1
    trap - ERR; set +e
    run_doctor; rc=$?; write_mount_status "$rc" "$LAST_BAD"; exit $rc ;;
  watchdog)
    case "${1:-run}" in
      pause)  mkdir -p "$STATE_DIR"; touch "$STATE_DIR/watchdog.paused"; log "Watchdog pausiert"; exit 0 ;;
      resume) rm -f "$STATE_DIR/watchdog.paused"; log "Watchdog wieder aktiv"; exit 0 ;;
    esac
    trap - ERR; set +e
    [[ -f $STATE_DIR/watchdog.paused ]] && exit 0
    if [[ ${1:-} == boot ]]; then                  # nach dem Array-Start: bis zu 15 Min. auf InfiniDysk warten
      detect_ip
      logger -t mediastack "Boot: warte auf InfiniDysk ($SERVER_IP:$P_INFINIDYSK)"
      for i in $(seq 1 180); do
        curl -s -o /dev/null -m 5 "http://$SERVER_IP:$P_INFINIDYSK/" && break; sleep 5
      done
      sleep 10                                     # InfiniDysk-Backend etwas Zeit geben
      logger -t mediastack "Boot: prüfe/hänge rclone-Mount ein"
    fi
    docker info >/dev/null 2>&1 || exit 0          # Array/Docker gestoppt
    exists infinidysk || exit 0
    exec 9>/var/run/mediastack-watchdog.lock
    flock -n 9 || exit 0                           # läuft schon
    DOC_AUTO=1; DOC_QUIET=1
    DOC_REPAIRED=""; run_doctor; rc=$?; write_mount_status "$rc" "$LAST_BAD"
    # Mount-Meldungen: Reparatur sofort, Ausfall/Erholung nur bei Änderung
    prev_mount=$(notify_state_get mount_ok)
    if (( rc == 0 )); then
      [[ -n $DOC_REPAIRED ]] && notify "rclone-Mount repariert" "$DOC_REPAIRED"
      [[ $prev_mount == false && -z $DOC_REPAIRED ]] && notify "rclone-Mount" "wieder in Ordnung"
      notify_state_set mount_ok true
    elif [[ $prev_mount != false ]]; then
      notify "rclone-Mount ausgefallen" "${LAST_BAD:-unbekannt} – automatische Reparatur fehlgeschlagen" 3
      notify_state_set mount_ok false
    fi
    if [[ -z $(find "$STATE_DIR/update.running" -mmin -120 2>/dev/null) ]]; then
      detect_ip; watchdog_apps
      load_secrets; hydra_sync
    fi
    [[ $RECYCLARR_ENABLED == true && $TRASH_ANY_GERMAN == true ]] && radarr_fix_profile_language quiet
    [[ $WHISPARR_ENABLED == true && $MS_CT == jellyfin ]] && jf_restrict_adult "${JF_KEY:-}"
    exit $rc ;;
  conf-migrate)
    # web-fähige Werte aus mediastack.conf in die Web-Einstellungen übernehmen
    [[ $EUID -eq 0 ]] || die "Bitte als root ausführen."
    CF="$SCRIPT_DIR/mediastack.conf"
    [[ -f $CF ]] || die "Keine mediastack.conf vorhanden"
    (( ${#CONF_LOCKED[@]} )) || { log "Nichts zu übernehmen – keine web-fähigen Werte in der mediastack.conf"; exit 0; }
    mkdir -p "$(dirname "$SETTINGS_FILE")"; touch "$SETTINGS_FILE"; chmod 600 "$SETTINGS_FILE"
    cp -p "$CF" "$CF.bak-$(date +%Y%m%d-%H%M%S)"
    for _k in "${CONF_LOCKED[@]}"; do
      if [[ " ${SETTINGS_ARRAYS[*]} " == *" $_k "* ]]; then
        declare -n _a=$_k; _v=$(IFS='|'; echo "${_a[*]}"); unset -n _a
      else _v=${!_k:-}; fi
      [[ $_v == *"'"* || $_v == *$'\n'* ]] && { warn "$_k enthält ' oder Zeilenumbruch – bleibt in der Datei"; continue; }
      grep -v "^$_k=" "$SETTINGS_FILE" > "$SETTINGS_FILE.tmp" || true
      printf "%s='%s'\n" "$_k" "$_v" >> "$SETTINGS_FILE.tmp"; mv -f "$SETTINGS_FILE.tmp" "$SETTINGS_FILE"
      if grep -qE "^[[:space:]]*$_k=" "$CF"; then
        sed -i -E "s/^([[:space:]]*)($_k=)/\1#ins Web übernommen: \2/" "$CF"
      else
        warn "  $_k steht zusammen mit anderen Werten in einer Zeile – bitte dort von Hand auskommentieren"
      fi
      log "  $_k → Web-Einstellungen"
    done
    chmod 600 "$SETTINGS_FILE"
    log "Übernommen. Sicherung: $CF.bak-*"
    # Werte bleiben gleich – Update nur, damit das Dashboard die neue Sperrliste kennt
    exec bash "$SELF" update ;;
  notify-test)
    [[ -n $GOTIFY_URL && -n $GOTIFY_TOKEN ]] || die "GOTIFY_URL und GOTIFY_TOKEN in mediastack.conf setzen"
    code=$(printf 'X-Gotify-Key: %s\nContent-Type: application/json\n' "$GOTIFY_TOKEN" \
      | curl -s -o /dev/null -w '%{http_code}' -m 10 -H @- \
          --data-binary "$(jq -nc --argjson p "$GOTIFY_PRIORITY" '{title:"mediastack: Test", message:"Benachrichtigungen funktionieren ✓", priority:$p}')" \
          "${GOTIFY_URL%/}/message")
    [[ $code == 200 ]] && log "Testnachricht gesendet" || die "Gotify antwortet mit HTTP ${code:-–} (URL/Token prüfen)"
    exit 0 ;;
  dashboard-status)
    trap - ERR; set +e
    [[ $DASHBOARD_ENABLED == true && -d $DASH_DIR ]] || exit 0
    exec 8>/var/run/mediastack-dashboard.lock
    flock -n 8 || exit 0
    detect_ip
    write_status_json; exit 0 ;;
  remove)
    rm -f "$CRON_FILE" "$CRON_OLD" "$DASH_CRON"; /usr/local/sbin/update_cron >/dev/null 2>&1 || true
    host_mode && host_unmount && log "rclone-Mount $MOUNT_HOST ausgehängt (rclone bleibt installiert)"
    if [[ $PLATFORM != unraid ]]; then
      systemctl disable --now mediastack-mount.service mediastack-watchdog.timer mediastack-dashboard.timer >/dev/null 2>&1 || true
      rm -f "$DASH_SERVICE" "$DASH_TIMER"
      rm -f "$MOUNT_UNIT" "$WD_SERVICE" "$WD_TIMER"; systemctl daemon-reload 2>/dev/null || true
    fi
    for c in "${CONTAINERS[@]}"; do exists "$c" && remove_ct "$c" && log "$c entfernt"; done
    log "Configs in $APPDATA und Medien in $DATA wurden NICHT gelöscht."; exit 0 ;;
  self-update)
    log "Lade neue Version von GitHub"
    new="$SELF.new"
    gh_fetch mediastack.sh "$new" || { rm -f "$new"; die "Download fehlgeschlagen${GITHUB_TOKEN:+ (Token gültig und für dieses Repo freigegeben?)}"; }
    bash -n "$new" || { rm -f "$new"; die "Heruntergeladenes Script ist fehlerhaft – nichts geändert."; }
    new_ver=$(sed -n 's/^SCRIPT_VERSION="\(.*\)"/\1/p' "$new")
    cp -p "$SELF" "$SELF.bak"
    chmod +x "$new"; mv -f "$new" "$SELF"     # atomar ersetzen
    log "Script $SCRIPT_VERSION → ${new_ver:-?} (Backup: $SELF_NAME.bak)"
    [[ -f "$SCRIPT_DIR/mediastack.conf" ]] && log "Deine mediastack.conf bleibt unverändert."
    exec bash "$SELF" update ;;
  update)      APPLY=1; PULL=0 ;;
  full-update) APPLY=1; PULL=1 ;;
  recreate)
    [[ $# -gt 0 ]] || die "Welche Container? z. B.: bash $SELF_NAME recreate jellyfin"
    for c in "$@"; do
      [[ " ${CONTAINERS[*]} " == *" $c "* ]] || die "Unbekannter Container: $c (${CONTAINERS[*]})"
      exists "$c" && remove_ct "$c" && log "$c entfernt – wird neu angelegt"
    done ;;
  update-ct)
    [[ $# -gt 0 ]] || die "Welche Container? z. B.: bash $SELF_NAME update-ct jellyfin"
    for c in "$@"; do
      [[ " ${CONTAINERS[*]} " == *" $c "* ]] || die "Unbekannter Container: $c (${CONTAINERS[*]})"
      exists "$c" || { warn "$c ist nicht angelegt – übersprungen"; continue; }
      _img=$(docker inspect -f '{{.Config.Image}}' "$c"); _old=$(docker inspect -f '{{.Image}}' "$c")
      _pf=()
      # InfiniDysk 2.x: immer gegen latest prüfen (auch wenn gerade die stabile Version läuft)
      if [[ $c == infinidysk && $(nd_ver) == 2 ]]; then _img=$IMG_INFINIDYSK2; _pf=(--platform "$ND2_PLATFORM"); fi
      [[ $c == nzbhydra2 ]] && _img=$IMG_NZBHYDRA         # auch wenn gerade der Rückweg läuft
      log "Hole $_img"
      docker pull -q "${_pf[@]}" "$_img" >/dev/null || die "Pull fehlgeschlagen: $_img"
      _new=$(docker image inspect -f '{{.Id}}' "$_img")
      if [[ $_new == "$_old" ]]; then
        log "$c: Image ist bereits aktuell"
      elif [[ $c == infinidysk && $(cat "$STATE_DIR/infinidysk2.bad" 2>/dev/null) == "$_new" ]]; then
        log "$c: $IMG_INFINIDYSK2 ist die Version, die zuletzt nicht startete – bleibt auf der stabilen"
      elif [[ $c == nzbhydra2 && $(cat "$STATE_DIR/nzbhydra.bad" 2>/dev/null) == "$_new|$_img" ]]; then
        log "$c: $_img startete zuletzt nicht – bleibt auf der bisherigen Version"
      else
        remove_ct "$c" && log "$c: neues Image – wird neu angelegt (Daten bleiben)"
      fi
    done ;;
  install)  ;;
  mediaserver)
    [[ $EUID -eq 0 ]] || die "Bitte als root ausführen."
    [[ ${1:-} == jellyfin || ${1:-} == emby ]] || die "Aufruf: bash $SELF_NAME mediaserver jellyfin|emby"
    [[ -z $MS_FROM_CONF || $MS_FROM_CONF == "$1" ]] \
      || die "In mediastack.conf steht MEDIASERVER=\"$MS_FROM_CONF\" – dort anpassen oder die Zeile auskommentieren."
    old=${MEDIASERVER:-jellyfin}
    if [[ $old == "$1" ]] && exists "$1"; then log "$MS_LABEL ist bereits der Mediaserver."; exit 0; fi
    cat <<EOF
${c_b}Wechsel: $old → $1${c_0}
  • Container $old wird entfernt (Daten bleiben in $APPDATA/$old)
  • Seerr wird NEU eingerichtet – bisherige Anfragen und Benutzer gehen verloren
    (Sicherung: $APPDATA/seerr.bak-<Datum>)
  • Radarr/Sonarr, Dashboard und Bibliotheken werden auf $1 umgestellt
$([[ $1 == emby ]] && echo "  • Emby: Hardware-Transcoding nur mit Emby Premiere")
EOF
    if [[ ${2:-} != --yes ]]; then read -rp "Fortfahren? [j/N] " a; [[ $a =~ ^[jJyY] ]] || exit 0; fi
    mkdir -p "$STATE_DIR"; echo "$1" > "$MS_STATE"
    exists "$old" && remove_ct "$old" && log "$old entfernt"
    if exists seerr; then remove_ct seerr; fi
    if [[ -d $APPDATA/seerr ]]; then
      mv "$APPDATA/seerr" "$APPDATA/seerr.bak-$(date +%Y%m%d-%H%M)" && log "Seerr-Konfiguration gesichert"
    fi
    MEDIASERVER=$1; set_mediaserver_vars ;;
  infinidysk-upgrade)
    [[ $EUID -eq 0 ]] || die "Bitte als root ausführen."
    [[ $(nd_ver) == 2 ]] && { log "InfiniDysk 2.x läuft bereits."; exit 0; }
    cat <<EOF
${c_b}InfiniDysk 1.x → 2.x${c_0}
  • InfiniDysk wird angehalten, die Konfiguration nach $APPDATA/infinidysk-2 kopiert
    (1.x bleibt unverändert in $APPDATA/infinidysk – das ist der Rückweg)
  • Trockenlauf (import-report), dann übernimmt 2.x beim ersten Start Provider, Arr-Instanzen,
    Kategorien, API-Key, Logins, Bibliothek, Verlauf und Queue
$(if [[ $PLATFORM != unraid ]]; then echo "  • rclone wird abgeschaltet, InfiniDysk hängt $MOUNT_HOST selbst ein (FUSE)"
  else echo "  • Unraid: rclone bleibt für den Mount, InfiniDysk 2.x liefert das WebDAV"; fi)
  • Danach Prüfung (Mount, Symlink, WebDAV) – schlägt sie fehl, startet automatisch wieder 1.x
  • Streams sind während der Umstellung kurz unterbrochen
EOF
    if [[ ${1:-} != --yes ]]; then read -rp "Fortfahren? [j/N] " a; [[ $a =~ ^[jJyY] ]] || exit 0; fi
    ND_MIGRATE=1; APPLY=1; PULL=0 ;;
  infinidysk-version)
    [[ $EUID -eq 0 ]] || die "Bitte als root ausführen."
    [[ $(nd_ver) == 2 ]] || die "Die Versionsauswahl gibt es nur für InfiniDysk 2.x (erst: bash $SELF_NAME infinidysk-upgrade)."
    [[ -z $ND2_IMG_FIXED ]] || die "IMG_INFINIDYSK2 ist in der mediastack.conf fest gesetzt – dort entfernen, um die Version hier zu wählen."
    _t=${1:-}
    [[ $_t =~ $ND2_TAG_RE ]] || die "Aufruf: bash $SELF_NAME infinidysk-version latest|nightly|vX.Y.Z [--yes]"
    echo "InfiniDysk 2.x → $_t: Image laden, starten, prüfen. Startet es nicht sauber, läuft wieder die letzte stabile Version."
    if [[ ${2:-} != --yes ]]; then read -rp "Fortfahren? [j/N] " a; [[ $a =~ ^[jJyY] ]] || exit 0; fi
    mkdir -p "$STATE_DIR"; echo "$_t" > "$STATE_DIR/infinidysk2.target"
    ND2_TARGET=$_t; IMG_INFINIDYSK2="$(nd2_repo):$_t"; ND2_FORCE_PULL=1
    log "InfiniDysk-Version: $_t"
    APPLY=1; PULL=0 ;;
  infinidysk-rollback)
    [[ $EUID -eq 0 ]] || die "Bitte als root ausführen."
    [[ $(nd_ver) == 2 ]] || { log "InfiniDysk 1.x läuft bereits."; exit 0; }
    [[ -d $APPDATA/infinidysk ]] || die "Keine 1.x-Konfiguration in $APPDATA/infinidysk – Rückweg nicht möglich."
    echo "Zurück zu InfiniDysk 1.x mit der Konfiguration von vor dem Upgrade."
    echo "Was unter 2.x neu hinzukam (Downloads, Einstellungen), wird nicht übernommen."
    if [[ ${1:-} != --yes ]]; then read -rp "Fortfahren? [j/N] " a; [[ $a =~ ^[jJyY] ]] || exit 0; fi
    ND_ROLLBACK=1; APPLY=1; PULL=0 ;;
  whisparr)
    [[ $EUID -eq 0 ]] || die "Bitte als root ausführen."
    case "${1:-}" in
      on)  mkdir -p "$STATE_DIR"; touch "$STATE_DIR/.whisparr"
           WHISPARR_ENABLED=true
           log "Whisparr wird eingerichtet" ;;
      off) rm -f "$STATE_DIR/.whisparr"; WHISPARR_ENABLED=false
           exists whisparr && remove_ct whisparr && log "whisparr entfernt (Daten bleiben in $APPDATA/whisparr)" ;;
      *)   die "Aufruf: bash $SELF_NAME whisparr on|off" ;;
    esac ;;
  help|-h|--help) usage; exit 0 ;;
  *) usage; die "Unbekannter Befehl: $CMD" ;;
esac

# ------------------------------- 0. Prüfungen --------------------------------
[[ $EUID -eq 0 ]] || die "Bitte als root ausführen (z. B. sudo bash $SELF_NAME)."
case $PLATFORM in
  unraid)
    log "Plattform: Unraid $(cat /etc/unraid-version 2>/dev/null | sed -n 's/version="\(.*\)"/\1/p')"
    docker info >/dev/null 2>&1 || die "Docker läuft nicht (Array gestartet? Docker aktiviert?)."
    [[ -d /mnt/user ]] || die "/mnt/user fehlt – ist das Array gestartet?" ;;
  debian)
    log "Plattform: $(. /etc/os-release; echo "${PRETTY_NAME:-Debian/Ubuntu}")"
    command -v systemctl >/dev/null 2>&1 || die "systemd wird benötigt."
    apt_install curl jq fuse3 ca-certificates gnupg procps util-linux
    ensure_docker_debian
    ensure_nvidia_toolkit ;;
  *) die "Plattform nicht unterstützt (nur Unraid und Debian/Ubuntu). Erzwingen: PLATFORM=unraid|debian" ;;
esac
log "Pfade: Configs $APPDATA · Medien $DATA/media · Mount $MOUNT_HOST · Benutzer $PUID:$PGID"
[[ -e /dev/fuse ]] || die "/dev/fuse fehlt – rclone-Mount nicht möglich."

[[ -n $SERVER_IP ]] || SERVER_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
[[ -n $SERVER_IP ]] || die "Server-IP nicht erkannt – bitte SERVER_IP setzen."
log "Server-IP: $SERVER_IP"
# Mediaserver wählen (nur bei Erstinstallation ohne Vorgabe)
if [[ -z $MEDIASERVER ]]; then
  if exists emby && ! exists jellyfin; then MEDIASERVER=emby
  elif exists jellyfin || [[ -f $SECRETS ]] || [[ ! -t 0 ]]; then MEDIASERVER=jellyfin
  else
    echo
    echo "${c_b}Welcher Mediaserver?${c_0}"
    echo "  1) Jellyfin  – kostenlos, inkl. Hardware-Transcoding (empfohlen)"
    echo "  2) Emby      – Hardware-Transcoding nur mit Emby Premiere"
    read -rp "Auswahl [1]: " a
    [[ $a == 2 ]] && MEDIASERVER=emby || MEDIASERVER=jellyfin
  fi
fi
[[ $MEDIASERVER == jellyfin || $MEDIASERVER == emby ]] || die "MEDIASERVER muss jellyfin oder emby sein."
mkdir -p "$STATE_DIR"; echo "$MEDIASERVER" > "$MS_STATE"
set_mediaserver_vars
log "Mediaserver: $MS_LABEL"
write_default_conf
# Während install/update keine Watchdog-Eingriffe (Container werden gerade neu angelegt)
mkdir -p "$STATE_DIR"; touch "$STATE_DIR/update.running"
trap 'rm -f "$STATE_DIR/update.running"' EXIT

if (( PULL )); then
  # Platzprüfung: eine volle Platte beim Image-Laden hat schon Daten zerschossen (secrets.env)
  [[ $FULL_UPDATE_MIN_GB =~ ^[0-9]+$ ]] || FULL_UPDATE_MIN_GB=5
  _droot=$(docker info -f '{{.DockerRootDir}}' 2>/dev/null); _droot=${_droot:-/var/lib/docker}
  _free=$(df -P -BG "$_droot" 2>/dev/null | awk 'NR==2{gsub("G","",$4); print $4+0}')
  if [[ -n $_free ]] && (( _free < FULL_UPDATE_MIN_GB )); then
    warn "Nur ${_free} GB frei unter $_droot – für full-update sind mind. ${FULL_UPDATE_MIN_GB} GB nötig."
    warn "Abbruch, damit die Platte nicht volläuft. Platz schaffen und erneut versuchen, z. B.:"
    warn "  docker image prune -a    (ungenutzte Images entfernen)"
    warn "Schwelle anpassbar über FULL_UPDATE_MIN_GB in der mediastack.conf."
    die "Zu wenig Plattenplatz für full-update."
  fi
  [[ -n $_free ]] && log "Freier Platz unter $_droot: ${_free} GB"
  log "Hole aktuelle Images"
  for v in ${!IMG_@}; do
    # nur Images, die in dieser Konfiguration auch laufen
    case $v in
      IMG_JELLYFIN)  [[ $MS_CT == jellyfin ]] || continue ;;
      IMG_INFINIDYSK)  [[ $(nd_ver) == 1 ]] || continue ;;
      IMG_INFINIDYSK2) [[ $(nd_ver) == 2 && $INFINIDYSK_AUTO_UPDATE == true ]] || continue ;;
      IMG_EMBY)      [[ $MS_CT == emby ]] || continue ;;
      IMG_WHISPARR)  [[ $WHISPARR_ENABLED == true ]] || continue ;;
      IMG_PLEX)      [[ $PLEX_ENABLED == true ]] || continue ;;
      IMG_LIDARR)    [[ $LIDARR_ENABLED == true ]] || continue ;;
      IMG_RECYCLARR) [[ $RECYCLARR_ENABLED == true ]] || continue ;;
      IMG_DASHBOARD|IMG_JOB) [[ $DASHBOARD_ENABLED == true ]] || continue ;;
      IMG_AGENT) [[ $DASHBOARD_ENABLED == true || $THEME_MUSIC == true || $THEME_VIDEOS == true || $NZBHYDRA_ENABLED == true || $NEWZNAB_PROXY_ENABLED == true || $SEARCH_WRAPPER == true ]] || continue ;;
      IMG_NZBHYDRA) [[ $NZBHYDRA_ENABLED == true ]] || continue ;;
      IMG_AIOSTREAMS) [[ $AIOSTREAMS_ENABLED == true ]] || continue ;;
      IMG_TRAEFIK) [[ $PROXY_ENABLED == true ]] || continue ;;
    esac
    _pf=(); [[ $v == IMG_INFINIDYSK2 ]] && _pf=(--platform "$ND2_PLATFORM")
    docker pull -q "${_pf[@]}" "${!v}" >/dev/null && echo "    ${!v}" || warn "Pull fehlgeschlagen: ${!v}"
  done
fi

mkdir -p "$STATE_DIR"
load_secrets
[[ -n $RC_PASS_CONF ]] && RC_PASS=$RC_PASS_CONF

if [[ -z $ADMIN_PASS ]]; then
  while :; do
    read -rsp "Admin-Passwort für alle Apps (User '$ADMIN_USER'): " ADMIN_PASS; echo
    read -rsp "Wiederholen: " p2; echo
    [[ ${#ADMIN_PASS} -ge 8 && $ADMIN_PASS == "$p2" ]] && break
    warn "Mind. 8 Zeichen und identisch, bitte nochmal."
  done
fi
save_secret ADMIN_USER "$ADMIN_USER"; save_secret ADMIN_PASS "$ADMIN_PASS"
[[ -n ${RC_PASS:-} ]] || RC_PASS=$(genkey)
save_secret RC_PASS "$RC_PASS"

# ------------------------------- 1. Ordner -----------------------------------
log "Lege Ordner an"
mkdir -p "$DATA/media/movies" "$DATA/media/tv" \
         "$APPDATA"/{infinidysk,rclone-nzbdav/cache,prowlarr,radarr,sonarr,seerr} "$APPDATA/$MS_CT"
chown "$PUID:$PGID" "$DATA" "$DATA/media" "$DATA/media/movies" "$DATA/media/tv"
chown -R "$PUID:$PGID" "$APPDATA"/{infinidysk,prowlarr,radarr,sonarr} "$APPDATA/$MS_CT"
chown -R 1000:1000 "$APPDATA/seerr"     # Seerr läuft als UID 1000
if [[ $WHISPARR_ENABLED == true ]]; then
  mkdir -p "$DATA/media/adult" "$APPDATA/whisparr"
  chown "$PUID:$PGID" "$DATA/media/adult"; chown -R "$PUID:$PGID" "$APPDATA/whisparr"
fi
if [[ $LIDARR_ENABLED == true ]]; then
  mkdir -p "$DATA/media/music" "$APPDATA/lidarr"
  chown "$PUID:$PGID" "$DATA/media/music"; chown -R "$PUID:$PGID" "$APPDATA/lidarr"
fi
if [[ $PLEX_ENABLED == true ]]; then
  mkdir -p "$APPDATA/plex"; chown "$PUID:$PGID" "$APPDATA/plex"
fi

# ------------------------------- 2. Mount-Propagation ------------------------
# Damit der rclone-Mount aus dem Container auf dem Host und in den anderen
# Containern sichtbar wird, muss der Mountpunkt "shared" sein.
prep_mount
[[ $PLATFORM == unraid ]] && install_boot_hooks

# ------------------------------- 2b. SMB-Freigaben ---------------------------
# Eigener rclone-Container, der jede Freigabe unter $SMB_HOST_DIR/<name> einhängt (nur lesend) und
# alle 30 s prüft. Kein Kernel-CIFS: geht so auch in einem unprivilegierten LXC (FUSE reicht).
smb_prep_dir() {  # Unraid: Ordner "shared" machen (Debian/Ubuntu: / ist schon shared)
  mkdir -p "$SMB_HOST_DIR"
  [[ $PLATFORM == unraid ]] || return 0
  if ! mountpoint -q "$SMB_HOST_DIR" \
     || ! findmnt -no PROPAGATION --target "$SMB_HOST_DIR" 2>/dev/null | head -1 | grep -q shared; then
    mountpoint -q "$SMB_HOST_DIR" || mount --bind "$SMB_HOST_DIR" "$SMB_HOST_DIR"
    mount --make-shared "$SMB_HOST_DIR"
  fi
}
smb_start() {
  local d="$STATE_DIR/smb" list sig row name host share path user ob conf="" mounts="" i st
  list=$(smb_list)
  if [[ $(jq length <<<"$list") -eq 0 ]]; then
    if exists mediastack-smb && managed_ct mediastack-smb; then
      remove_ct mediastack-smb; log "SMB-Freigaben: keine mehr eingetragen – Container entfernt"
    fi
    rm -f "$d/rclone.conf" "$d/mounts" "$d/status.json" "$d/sig"
    return 0
  fi
  log "SMB-Freigaben: $(jq -r '[.[].name] | join(", ")' <<<"$list")"
  mkdir -p "$d/log"; chmod 700 "$d"
  smb_prep_dir
  if [[ -f $SCRIPT_DIR/smb/smb-mount.sh ]]; then cp -f "$SCRIPT_DIR/smb/smb-mount.sh" "$d/smb-mount.sh.new"
  else gh_fetch smb/smb-mount.sh "$d/smb-mount.sh.new" || true; fi
  if grep -q 'rclone mount' "$d/smb-mount.sh.new" 2>/dev/null; then mv -f "$d/smb-mount.sh.new" "$d/smb-mount.sh"
  else rm -f "$d/smb-mount.sh.new"; fi
  [[ -f $d/smb-mount.sh ]] || { warn "  smb-mount.sh konnte nicht geladen werden"; return 1; }
  sig=$(printf '%s' "$list" | md5sum | cut -c1-12)
  if [[ $(cat "$d/sig" 2>/dev/null) != "$sig" || ! -s $d/rclone.conf ]]; then
    while IFS= read -r row; do
      name=$(jq -r .name <<<"$row"); host=$(jq -r .host <<<"$row"); share=$(jq -r .share <<<"$row")
      path=$(jq -r '.path // ""' <<<"$row"); user=$(jq -r .user <<<"$row")
      # Passwort nur über stdin an rclone (nie in der Befehlszeile)
      ob=$(jq -j .pass <<<"$row" | docker run --rm -i --entrypoint rclone "$IMG_RCLONE" obscure - 2>/dev/null) || ob=""
      [[ -n $ob ]] || { warn "  $name: Passwort konnte nicht verschlüsselt werden – übersprungen"; continue; }
      conf+="[smb-$name]"$'\n'"type = smb"$'\n'"host = $host"$'\n'"user = $user"$'\n'"pass = $ob"$'\n\n'
      mounts+="$name"$'\t'"smb-$name:$share${path:+/$path}"$'\n'
    done < <(jq -c '.[]' <<<"$list")
    ( umask 077
      printf '%s' "$conf" > "$d/rclone.conf.tmp" && mv -f "$d/rclone.conf.tmp" "$d/rclone.conf"
      printf '%s' "$mounts" > "$d/mounts.tmp" && mv -f "$d/mounts.tmp" "$d/mounts" )
    echo "$sig" > "$d/sig"; rm -f "$d/status.json"
  fi
  run_ct mediastack-smb "" "$ICON/rclone.png" -- \
    --device /dev/fuse --cap-add SYS_ADMIN --security-opt apparmor=unconfined \
    -e "PUID=$PUID" -e "PGID=$PGID" -e "SMB_SIG=$sig-$(md5sum < "$d/smb-mount.sh" | cut -c1-8)" \
    -v "$d:/config" -v "$SMB_HOST_DIR:$SMB_CT:rshared" \
    --entrypoint sh "$IMG_RCLONE" /config/smb-mount.sh
  for i in $(seq 1 20); do
    jq -e --argjson l "$list" '([$l[].name] - keys) == []' "$d/status.json" >/dev/null 2>&1 && break
    sleep 3
  done
  while IFS=$'\t' read -r name st; do
    [[ -n $name ]] || continue
    if [[ $st == ok ]]; then log "  $name → $SMB_CT/$name"; else warn "  $name: $st"; fi
  done < <(jq -r 'to_entries[] | "\(.key)\t\(.value)"' "$d/status.json" 2>/dev/null)
  return 0
}
smb_start || warn "SMB-Freigaben konnten nicht eingehängt werden"
mapfile -t SMB_BIND < <(smb_bind)

# ------------------------------- 3. *arr API-Keys vorbelegen -----------------
seed_arr() {  # name port -> setzt Variable KEY_<NAME>
  local name=$1 port=$2 cfg="$APPDATA/$1/config.xml" key
  if [[ -f $cfg ]]; then
    key=$(sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$cfg")
  else
    key=$(genkey)
    cat > "$cfg" <<EOF
<Config>
  <BindAddress>*</BindAddress>
  <Port>$port</Port>
  <UrlBase></UrlBase>
  <ApiKey>$key</ApiKey>
  <AuthenticationMethod>Forms</AuthenticationMethod>
  <AuthenticationRequired>DisabledForLocalAddresses</AuthenticationRequired>
  <AllowedHosts>$(arr_allowed_hosts)</AllowedHosts>
  <LaunchBrowser>False</LaunchBrowser>
  <UpdateMechanism>Docker</UpdateMechanism>
  <InstanceName>${name^}</InstanceName>
</Config>
EOF
    chown "$PUID:$PGID" "$cfg"
  fi
  [[ -n $key ]] || die "API-Key für $name nicht gefunden ($cfg)"
  printf -v "KEY_${name^^}" '%s' "$key"
}
seed_arr prowlarr $P_PROWLARR
seed_arr radarr   $P_RADARR
seed_arr sonarr   $P_SONARR
[[ $WHISPARR_ENABLED == true ]] && seed_arr whisparr $P_WHISPARR
[[ $LIDARR_ENABLED == true ]] && seed_arr lidarr $P_LIDARR

LSIO_ENV=(-e PUID="$PUID" -e PGID="$PGID" -e UMASK="$UMASK")

# ------------------------------- 4. InfiniDysk -------------------------------
# Symlink-Bibliothek: Caching macht rclone (VFS), Segment Cache von InfiniDysk aus
ND_ENV=(-e NZBDAV_CONFIG__USENET__SEGMENT_CACHE__ENABLED=false)
# Login über den eigenen Proxy: X-Forwarded-Host/-Proto (setzt Traefik) vertrauen, sonst lehnt die
# Origin-Prüfung den Login ab ("Action request origin rejected")
proxy_active && ND_ENV+=(-e TRUST_PROXY=1)
if [[ $RCLONE_RC == true ]]; then
  ND_ENV+=(-e NZBDAV_CONFIG__RCLONE__RC_ENABLED=true
           -e "NZBDAV_CONFIG__RCLONE__HOST=http://$SERVER_IP:$P_RCLONE_RC"
           -e "NZBDAV_CONFIG__RCLONE__USER=$RC_USER"
           -e "NZBDAV_CONFIG__RCLONE__PASS=$RC_PASS")
fi
# Arr-Anbindung: Health-Checks, Reparatur über Radarr/Sonarr, Queue-Management.
# Queue-Regeln nach den Empfehlungen der InfiniDysk-Doku; nicht aufgeführte
# Meldungen (ID-Abgleich, Ordnername, Staffel/Episode) bleiben "Nichts tun".
# Aktionen: 0 Nichts tun · 1 Entfernen · 2 + Blocklist · 3 + Blocklist + Suche
ND_VOL=()
if [[ $INFINIDYSK_ARR == true ]]; then
  ND_ARR=$(jq -nc --arg ra "http://$SERVER_IP:$P_RADARR" --arg rk "$KEY_RADARR" \
                  --arg sa "http://$SERVER_IP:$P_SONARR" --arg sk "$KEY_SONARR" '{
    RadarrInstances: [{Name:"Radarr", Host:$ra, ApiKey:$rk, Enabled:true}],
    SonarrInstances: [{Name:"Sonarr", Host:$sa, ApiKey:$sk, Enabled:true}],
    QueueRules: [
      {Message:"No files found are eligible for import",           Action:3},
      {Message:"Sample",                                           Action:3},
      {Message:"Unable to determine if file is a sample",          Action:3},
      {Message:"No audio tracks detected",                         Action:3},
      {Message:"Found archive file, might need to be extracted",   Action:3},
      {Message:"Not an upgrade for existing movie file",           Action:2},
      {Message:"Not an upgrade for existing episode file(s)",      Action:2},
      {Message:"Not a Custom Format upgrade",                      Action:2},
      {Message:"Episode file already imported",                    Action:1}
    ],
    QueueReplacementSearchLimit: 3,
    QueueReplacementSearchWindowMinutes: 30 }')
  ND_ENV+=(-e "NZBDAV_CONFIG__ARR__INSTANCES=$ND_ARR"
           -e NZBDAV_CONFIG__REPAIR__ENABLE=true
           -e NZBDAV_CONFIG__MEDIA__LIBRARY_DIR=/data/media)
  # Bibliothek unter demselben Pfad wie in Radarr/Sonarr (Symlinks → Reparatur)
  ND_VOL=(-v "$DATA/media:/data/media")
fi
nd_start1() {
  run_ct infinidysk $P_INFINIDYSK "" -- \
    "${LSIO_ENV[@]}" "${ND_ENV[@]}" \
    -p $P_INFINIDYSK:3000 -p "127.0.0.1:$P_WEBDAV:8080" \
    -v "$APPDATA/infinidysk:/config" "${ND_VOL[@]}" \
    "$IMG_INFINIDYSK"
}
ND="http://$SERVER_IP:$P_INFINIDYSK"
ND_MIGRATE=${ND_MIGRATE:-0}; ND_ROLLBACK=${ND_ROLLBACK:-0}; ND_MIGRATED=0
if (( ND_ROLLBACK )); then
  log "InfiniDysk: zurück zu 1.x"
  exists infinidysk && remove_ct infinidysk
  nd_release_mount
  echo 1 > "$STATE_DIR/infinidysk.ver"; MOUNT_FIXED=1     # Apps sehen den rclone-Mount erst nach Neustart
  notify "InfiniDysk" "zurück auf 1.x"
fi
if (( ND_MIGRATE )) && [[ $(nd_ver) == 1 ]]; then
  if nd_migrate; then ND_MIGRATED=1
  else warn "Upgrade abgebrochen – InfiniDysk 1.x bleibt"; notify "InfiniDysk-Upgrade abgebrochen" "${ND_FAIL:-siehe Protokoll}" 3; fi
fi
if [[ $(nd_ver) == 2 ]]; then
  nd2_pick
  (( ND_MIGRATED )) || nd2_prepare
  _nd_before=$(docker inspect -f '{{.Id}}' infinidysk 2>/dev/null || true)
  nd_start2
  _nd_after=$(docker inspect -f '{{.Id}}' infinidysk 2>/dev/null || true)
  if (( ! ND_MIGRATED )); then
    if [[ $_nd_after != "$_nd_before" ]] || (( ND2_TRIAL )); then
      # neu angelegt: erst als stabil merken, wenn er sauber hochkommt – sonst Rollback
      if nd2_check; then
        [[ $ND2_IMG == "$ND2_STABLE_TAG" ]] || nd2_mark_stable "$ND2_IMG"
        rm -rf "$ND2_BACKUP"
        (( ND2_TRIAL )) && { nd2_hist "$ND2_IMG" "$ND2_TARGET" ok
                             log "InfiniDysk $(nd2_ver "$ND2_IMG") läuft – als stabile Version gemerkt"; notify "InfiniDysk" "Update auf $(nd2_ver "$ND2_IMG") erfolgreich"; }
      elif [[ $ND2_IMG != "$ND2_STABLE_TAG" ]]; then
        nd2_rollback || true
      else
        warn "InfiniDysk (stabile Version) startet nicht sauber: $ND_FAIL"
      fi
    fi
  fi
  if (( ND_MIGRATED )); then
    # erster Start: 2.x importiert die 1.x-Daten (bis zu 10 Min.)
    if ! wait_http "$ND/healthz" 900 || ! nd_verify; then
      warn "2.x-Prüfung fehlgeschlagen: ${ND_FAIL:-unbekannt} – zurück zu 1.x"
      docker logs --tail 15 infinidysk 2>&1 | sed 's/^/      /' >&2 || true
      remove_ct infinidysk; nd_release_mount
      echo 1 > "$STATE_DIR/infinidysk.ver"; MOUNT_FIXED=1
      notify "InfiniDysk-Upgrade fehlgeschlagen" "${ND_FAIL:-unbekannt} – 1.x läuft wieder" 3
      nd_start1
    else
      log "InfiniDysk 2.x läuft – 1.x-Konfiguration bleibt als Rückweg in $APPDATA/infinidysk"; MOUNT_FIXED=1
      nd2_mark_stable "$ND2_IMG"; nd2_hist "$ND2_IMG" "$ND2_TARGET" ok "Upgrade von 1.x"
      notify "InfiniDysk" "Upgrade auf 2.x erfolgreich"
    fi
  fi
else
  nd_start1
fi
nd2_export
wait_http "$ND" || die "InfiniDysk antwortet nicht – Logs: docker logs infinidysk"

if [[ -z ${NZBDAV_API_KEY:-} || -z ${WEBDAV_USER:-} || -z ${WEBDAV_PASS:-} ]]; then
  cat <<EOF

${c_b}──────── Einmaliger Schritt in InfiniDysk ────────${c_0}
Öffne ${c_b}$ND${c_0} → Settings und trage ein:
  • Usenet:   Provider-Host, Port, SSL, User, Passwort, Verbindungen
  • SABnzbd:  Categories enthalten: ${c_b}$CAT_MOVIES,$CAT_TV${c_0}
              Rclone Mount Directory: ${c_b}$MOUNT_CT${c_0}
              API-Key kopieren
  • WebDAV:   Benutzer + Passwort festlegen
  → Speichern. Dann hier weitermachen.

EOF
  read -rp  "InfiniDysk API-Key (SABnzbd-Tab): " NZBDAV_API_KEY
  read -rp  "WebDAV-Benutzer: " WEBDAV_USER
  read -rsp "WebDAV-Passwort: " WEBDAV_PASS; echo
  save_secret NZBDAV_API_KEY "$NZBDAV_API_KEY"
  save_secret WEBDAV_USER "$WEBDAV_USER"
  save_secret WEBDAV_PASS "$WEBDAV_PASS"
fi

detect_dav
if (( DAV_BACKEND )); then
  log "WebDAV über Backend-Port: $DAV_URL"
elif [[ $(nd_ver) == 2 ]]; then
  log "WebDAV (2.x): $DAV_URL"
else
  warn "WebDAV läuft über Port $P_INFINIDYSK (Frontend-Proxy, langsamer)."
  warn "  Empfohlen: in InfiniDysk Container-Port 8080 als Host-Port $P_WEBDAV veröffentlichen"
  warn "  (wird vom Script automatisch gemacht, wenn es InfiniDysk selbst angelegt hat)."
fi
if [[ $RCLONE_RC == true ]] && ! docker inspect -f '{{index .Config.Labels "mediastack.hash"}}' infinidysk 2>/dev/null | grep -qv '<no value>'; then
  warn "RCLONE_RC=true: Bitte in InfiniDysk unter Settings → Rclone Server eintragen:"
  warn "  Notifications an · Host http://$SERVER_IP:$P_RCLONE_RC · User $RC_USER · Passwort: RC_PASS aus $SECRETS"
fi
code=$(curl -s -o /dev/null -w '%{http_code}' -u "$WEBDAV_USER:$WEBDAV_PASS" -X PROPFIND -H 'Depth: 1' "$DAV_URL" || true)
[[ $code == 207 ]] || warn "WebDAV-Login liefert HTTP $code (erwartet 207) – Zugangsdaten prüfen. Werte in $SECRETS löschen und Script neu starten."

# ------------------------------- 5. rclone-Mount -----------------------------
RC_DIR="$APPDATA/rclone-nzbdav"
if nd_fuse; then
  log "Mount: eingebaut in InfiniDysk 2.x ($MOUNT_HOST)"
  nd_stop_rclone
  if ! (( ND_MIGRATED )); then
    printf '    warte auf Mount '
    for i in $(seq 1 40); do host_healthy && { echo " ok"; break; }; printf '.'; sleep 3; done
    host_healthy || { echo; warn "Mount nicht sichtbar – docker logs infinidysk"; }
  fi
elif host_mode; then
  if exists rclone-nzbdav; then log "Entferne Container rclone-nzbdav ($RCLONE_MODE-Modus)"; remove_ct rclone-nzbdav; fi
  if [[ $RCLONE_MODE == plugin ]]; then
    log "rclone über das Unraid-Plugin"
    ensure_rclone_plugin || die "rclone-Plugin konnte nicht installiert werden – Log: /tmp/mediastack-plugin.log"
    write_plugin_remote
  else
    log "rclone als systemd-Dienst (mediastack-mount.service)"
    ensure_rclone_host || die "rclone konnte nicht installiert werden"
    write_rclone_conf
  fi
  log "  $("$RCLONE_BIN" version | head -1)"
  log "  Remote '$RCLONE_REMOTE' in $RCLONE_CONF eingetragen"
  printf '    hänge %s ein ' "$MOUNT_HOST"
  if host_mount; then echo " ok"
  else
    echo; warn "rclone-Mount fehlgeschlagen – Log: $STATE_DIR/rclone.log"
    tail -n 10 "$STATE_DIR/rclone.log" 2>/dev/null | sed 's/^/      /' >&2 || true
  fi
else
write_rclone_conf

# Unraid: Die Mount-Propagation aus einem Container zurück auf den Host ist
# unzuverlässig. Deshalb hängt rclone direkt im Mount-Namespace des Hosts ein
# (nsenter -t 1 -m). Der Container bleibt nur die Hülle: Start/Stopp/Logs/Update
# laufen weiter über Docker. Das Netzwerk bleibt das des Containers.
build_rclone_flags
RCLONE_HOST_CMD="cp $RC_DIR/rclone.bin /tmp/mediastack-rclone && chmod 755 /tmp/mediastack-rclone; \
  if mountpoint -q $MOUNT_HOST && grep -q ' $MOUNT_HOST fuse' /proc/mounts && ! ls $MOUNT_HOST >/dev/null 2>&1; then umount -l $MOUNT_HOST; fi; \
  exec /tmp/mediastack-rclone mount nzbdav: $MOUNT_HOST --config $RC_DIR/rclone.conf \
  ${RCLONE_FLAGS[*]} --cache-dir $RC_DIR/cache"
run_ct rclone-nzbdav "" "$ICON/rclone.png" -- \
  --privileged --pid=host --network host \
  -v "$RC_DIR:/config/rclone" \
  --entrypoint sh "$IMG_RCLONE" -c \
  "set -e; command -v nsenter >/dev/null || apk add --no-cache util-linux-misc >/dev/null; \
   cp /usr/local/bin/rclone /config/rclone/rclone.bin; \
   exec nsenter -t 1 -m -- /bin/sh -c \"$RCLONE_HOST_CMD\""

if (( MOUNT_FIXED )) && exists rclone-nzbdav; then
  log "Mountpunkt war nicht shared – starte rclone-nzbdav neu"
  docker restart -t 30 rclone-nzbdav >/dev/null
fi

printf '    warte auf rclone-Mount '
for i in $(seq 1 40); do
  awk -v m="$MOUNT_HOST" '$2==m && /fuse/' /proc/mounts | grep -q . && { echo " ok"; break; }
  printf '.'; sleep 3
  if [[ $i == 40 ]]; then
    echo; warn "rclone-Mount nicht sichtbar. Letzte Logs von rclone-nzbdav:"
    docker logs --tail 20 rclone-nzbdav 2>&1 | sed 's/^/      /' >&2 || true
    warn "Radarr/Sonarr/Jellyfin laufen weiter, Streams gehen aber erst mit Mount."
  fi
done
fi   # nd_fuse / RCLONE_MODE

# Container, die vor der Korrektur liefen, sehen den Mount erst nach Neustart
if (( MOUNT_FIXED )); then
  for c in radarr sonarr "$MS_CT" $([[ $WHISPARR_ENABLED == true ]] && echo whisparr) $(exists mediastack-backdrops && echo mediastack-backdrops) $(exists plex && echo plex) $(exists lidarr && echo lidarr); do
    exists "$c" && docker restart "$c" >/dev/null && log "$c neu gestartet (Mount)"
  done
fi

# ------------------------------- 6. Apps starten -----------------------------
run_ct prowlarr $P_PROWLARR "$ICON/prowlarr.png" -- \
  "${LSIO_ENV[@]}" -p $P_PROWLARR:9696 \
  -v "$APPDATA/prowlarr:/config" "$IMG_PROWLARR"

for app in radarr sonarr; do
  port_var="P_${app^^}"; img_var="IMG_${app^^}"
  run_ct "$app" "${!port_var}" "$ICON/$app.png" -- \
    "${LSIO_ENV[@]}" -p "${!port_var}:${!port_var}" \
    -v "$APPDATA/$app:/config" \
    -v "$DATA:/data" \
    -v "$MOUNT_HOST:$MOUNT_CT:rslave" \
    "${!img_var}"
done

if [[ $WHISPARR_ENABLED == true ]]; then
  run_ct whisparr "$P_WHISPARR" "$ICON/whisparr.png" -- \
    "${LSIO_ENV[@]}" -p "$P_WHISPARR:6969" \
    -v "$APPDATA/whisparr:/config" \
    -v "$DATA:/data" \
    -v "$MOUNT_HOST:$MOUNT_CT:rslave" \
    "$IMG_WHISPARR"
fi

if [[ $LIDARR_ENABLED == true ]]; then
  run_ct lidarr "$P_LIDARR" "$ICON/lidarr.png" -- \
    "${LSIO_ENV[@]}" -p "$P_LIDARR:$P_LIDARR" \
    -v "$APPDATA/lidarr:/config" \
    -v "$DATA:/data" \
    -v "$MOUNT_HOST:$MOUNT_CT:rslave" \
    "$IMG_LIDARR"
elif exists lidarr && managed_ct lidarr; then
  remove_ct lidarr && log "lidarr entfernt (Daten bleiben in $APPDATA/lidarr)"
fi

detect_hwaccel
log "$MS_LABEL Hardware-Beschleunigung: $JF_HW_TYPE${JF_HW_DEV:+ ($JF_HW_DEV)}"
# Emby: das OpenCL-Mod ist ein Jellyfin-Mod
if [[ $MS_CT == emby ]]; then
  _hw=(); for e in "${JF_HW_ARGS[@]}"; do [[ $e == DOCKER_MODS=* ]] && { unset '_hw[-1]'; continue; }; _hw+=("$e"); done
  JF_HW_ARGS=("${_hw[@]}")
fi
# Nur ein Mediaserver: den anderen (vom Script angelegten) entfernen
for _other in jellyfin emby; do
  [[ $_other == "$MS_CT" ]] && continue
  if exists "$_other" && [[ $(docker inspect -f '{{index .Config.Labels "mediastack.hash"}}' "$_other" 2>/dev/null) =~ ^[0-9a-f]{12}$ ]]; then
    remove_ct "$_other" && log "$_other entfernt (Mediaserver ist jetzt $MS_LABEL)"
  fi
done
# Netzwerk: Host-Modus (Erkennung im LAN/DLNA) oder Bridge mit Port-Freigabe
MS_NET=(-p "$P_JELLYFIN:8096")
if [[ $MEDIASERVER_HOST_NET == true ]]; then
  if [[ $P_JELLYFIN == 8096 ]]; then
    MS_NET=(--network host)
  else
    warn "$MS_LABEL: Host-Netzwerk braucht Port 8096 (P_JELLYFIN=$P_JELLYFIN) – bleibe beim Bridge-Netz"
  fi
fi
run_ct "$MS_CT" $P_JELLYFIN "$ICON/$MS_CT.png" -- \
  "${LSIO_ENV[@]}" "${JF_HW_ARGS[@]}" "${MS_NET[@]}" \
  -v "$APPDATA/$MS_CT:/config" \
  -v "$DATA/media:/data/media" \
  -v "$MOUNT_HOST:$MOUNT_CT:rslave" \
  "${SMB_BIND[@]}" \
  "$MS_IMG"

# Plex zusätzlich (Host-Netz, Port 32400). Der Claim-Token wird nur gebraucht, bis Plex angemeldet ist.
if [[ $PLEX_ENABLED == true ]]; then
  _plex_env=(-e VERSION=docker)
  [[ -z $(plex_token) && -n ${PLEX_CLAIM:-} ]] && _plex_env+=(-e "PLEX_CLAIM=$PLEX_CLAIM")
  _plex_dev=(); [[ -e /dev/dri ]] && _plex_dev=(--device /dev/dri)
  run_ct plex "$P_PLEX" "$ICON/plex.png" -- \
    "${LSIO_ENV[@]}" "${_plex_env[@]}" "${_plex_dev[@]}" --network host \
    -v "$APPDATA/plex:/config" \
    -v "$DATA/media:/data/media" \
    -v "$MOUNT_HOST:$MOUNT_CT:rslave" \
    "${SMB_BIND[@]}" \
    "$IMG_PLEX"
elif exists plex && managed_ct plex; then
  remove_ct plex && log "plex entfernt (Daten bleiben in $APPDATA/plex)"
fi

run_ct seerr $P_SEERR "$ICON/seerr.png" -- \
  --init -e LOG_LEVEL=info -p $P_SEERR:5055 \
  -v "$APPDATA/seerr:/app/config" "$IMG_SEERR"

PR="http://$SERVER_IP:$P_PROWLARR"; RA="http://$SERVER_IP:$P_RADARR"
SO="http://$SERVER_IP:$P_SONARR";   JF="http://$SERVER_IP:$P_JELLYFIN"
SE="http://$SERVER_IP:$P_SEERR"
wait_http "$PR/ping"; wait_http "$RA/ping"; wait_http "$SO/ping"
WH="http://$SERVER_IP:$P_WHISPARR"
[[ $WHISPARR_ENABLED == true ]] && wait_http "$WH/ping"
LI="http://$SERVER_IP:$P_LIDARR"
[[ $LIDARR_ENABLED == true ]] && wait_http "$LI/ping"

# ------------------------------- 7. *arr konfigurieren -----------------------
# Eintrag aus Schema anlegen, falls Name noch nicht existiert
# arr_add KEY BASE RESOURCE IMPLEMENTATION NAME FIELDS_JSON [TOP_JSON]
arr_add() {
  local key=$1 base=$2 res=$3 impl=$4 name=$5 fields=$6 top=${7:-'{}'} all cur id body
  all=$(arr "$key" GET "$base/$res") || { warn "  $res nicht lesbar"; return 1; }
  cur=$(jq -c --arg n "$name" 'map(select(.name==$n)) | .[0] // empty' <<<"$all")
  if [[ -n $cur ]]; then
    # vorhandenen Eintrag abgleichen: nur die von uns verwalteten Felder (u. a. apiKey) aktualisieren,
    # damit ein neu erzeugter InfiniDysk-/App-Key auch in Radarr/Sonarr/Prowlarr ankommt
    id=$(jq -r '.id' <<<"$cur")
    body=$(jq -c --argjson f "$fields" '.fields |= map(.name as $k | if ($f|has($k)) then .value=$f[$k] else . end)' <<<"$cur")
    arr "$key" PUT "$base/$res/$id" "$body" >/dev/null \
      && log "  $name in $res abgeglichen" || warn "  $name in $res – Abgleich fehlgeschlagen"
    return 0
  fi
  body=$(arr "$key" GET "$base/$res/schema" | jq -c --arg i "$impl" --arg n "$name" \
         --argjson f "$fields" --argjson t "$top" '
    [.[] | select(.implementation==$i)][0]
    | .name=$n | .enable=true
    | .fields |= map(.name as $k | if ($f|has($k)) then .value=$f[$k] else . end)
    | . + $t')
  [[ $body != null ]] || { warn "  Implementierung $impl nicht gefunden"; return 1; }
  arr "$key" POST "$base/$res" "$body" >/dev/null && log "  $name → $res angelegt"
}

ARR_RESTART=()
set_auth() {  # key base container
  local cfg old; cfg=$(arr "$1" GET "$2/config/host") || return 1
  old=$(jq -r '.allowedHosts // ""' <<<"$cfg")
  # Allowed Hosts wirken erst nach einem Neustart der App
  [[ ${old,,} != "$(arr_allowed_hosts | tr 'A-Z' 'a-z')" ]] && ARR_RESTART+=("$3")
  cfg=$(jq -c --arg u "$ADMIN_USER" --arg p "$ADMIN_PASS" --arg h "$(arr_allowed_hosts)" '
    .authenticationMethod="forms" | .authenticationRequired="disabledForLocalAddresses"
    | .allowedHosts=$h
    | .username=$u | .password=$p | .passwordConfirmation=$p' <<<"$cfg")
  arr "$1" PUT "$2/config/host/$(jq -r .id <<<"$cfg")" "$cfg" >/dev/null
}

for app in radarr sonarr; do
  if [[ $app == radarr ]]; then K=$KEY_RADARR; B="$RA/api/v3"; ROOT=/data/media/movies; CATF=movieCategory; CAT=$CAT_MOVIES
  else                          K=$KEY_SONARR; B="$SO/api/v3"; ROOT=/data/media/tv;     CATF=tvCategory;    CAT=$CAT_TV; fi
  log "Konfiguriere ${app^}"
  set_auth "$K" "$B" "$app" || warn "  Login konnte nicht gesetzt werden"

  if ! arr "$K" GET "$B/rootfolder" | jq -e --arg p "$ROOT" 'any(.[]; .path==$p)' >/dev/null; then
    arr "$K" POST "$B/rootfolder" "{\"path\":\"$ROOT\"}" >/dev/null && log "  Root-Ordner $ROOT"
  fi

  arr_add "$K" "$B" downloadclient Sabnzbd InfiniDysk \
    "$(jq -nc --arg h "$SERVER_IP" --argjson p $P_INFINIDYSK --arg k "$NZBDAV_API_KEY" \
           --arg cf "$CATF" --arg c "$CAT" '{host:$h,port:$p,apiKey:$k,useSsl:false,urlBase:""} + {($cf):$c}')" \
    '{"priority":1,"removeCompletedDownloads":true,"removeFailedDownloads":true}' || true

  # Streaming-freundlich: keine Mediainfo-Analyse (würde Dateien anlesen)
  mm=$(arr "$K" GET "$B/config/mediamanagement") && \
  arr "$K" PUT "$B/config/mediamanagement/$(jq -r .id <<<"$mm")" \
      "$(jq -c '.enableMediaInfo=false' <<<"$mm")" >/dev/null || warn "  Media-Management nicht gesetzt"
done

if [[ $WHISPARR_ENABLED == true ]]; then
  K=$KEY_WHISPARR; B="$WH/api/v3"
  log "Konfiguriere Whisparr"
  set_auth "$K" "$B" whisparr || warn "  Login konnte nicht gesetzt werden"
  if ! arr "$K" GET "$B/rootfolder" | jq -e 'any(.[]; .path=="/data/media/adult")' >/dev/null; then
    arr "$K" POST "$B/rootfolder" '{"path":"/data/media/adult"}' >/dev/null && log "  Root-Ordner /data/media/adult"
  fi
  # Kategorie-Feld je nach Whisparr-Version unterschiedlich benannt -> alle setzen
  arr_add "$K" "$B" downloadclient Sabnzbd InfiniDysk \
    "$(jq -nc --arg h "$SERVER_IP" --argjson p $P_INFINIDYSK --arg k "$NZBDAV_API_KEY" --arg c "$CAT_ADULT" \
         '{host:$h,port:$p,apiKey:$k,useSsl:false,urlBase:"",movieCategory:$c,tvCategory:$c,category:$c}')" \
    '{"priority":1,"removeCompletedDownloads":true,"removeFailedDownloads":true}' || true
  mm=$(arr "$K" GET "$B/config/mediamanagement") && \
  arr "$K" PUT "$B/config/mediamanagement/$(jq -r .id <<<"$mm")" \
      "$(jq -c '.enableMediaInfo=false' <<<"$mm")" >/dev/null || true
  warn "  In InfiniDysk (SABnzbd-Tab) die Kategorie „$CAT_ADULT“ ergänzen, falls noch nicht geschehen."
fi

if [[ $LIDARR_ENABLED == true ]]; then
  K=$KEY_LIDARR; B="$LI/api/v1"
  log "Konfiguriere Lidarr"
  set_auth "$K" "$B" lidarr || warn "  Login konnte nicht gesetzt werden"
  if ! arr "$K" GET "$B/rootfolder" | jq -e 'any(.[]; .path=="/data/media/music")' >/dev/null; then
    _qp=$(arr "$K" GET "$B/qualityprofile" | jq -r '.[0].id // empty')
    _mp=$(arr "$K" GET "$B/metadataprofile" | jq -r '([.[] | select(.name != "None")][0].id) // .[0].id // empty')
    if [[ -n $_qp && -n $_mp ]]; then
      arr "$K" POST "$B/rootfolder" "$(jq -nc --argjson q "$_qp" --argjson m "$_mp" '{name:"Musik", path:"/data/media/music",
          defaultQualityProfileId:$q, defaultMetadataProfileId:$m, defaultMonitorOption:"all",
          defaultNewItemMonitorOption:"all", defaultTags:[]}')" >/dev/null && log "  Root-Ordner /data/media/music" \
        || warn "  Root-Ordner /data/media/music konnte nicht angelegt werden"
    else
      warn "  Lidarr-Profile nicht lesbar – Root-Ordner /data/media/music bitte in Lidarr anlegen"
    fi
  fi
  # Musik wird von InfiniDysk kopiert (nicht verlinkt): klein genug und danach unabhängig vom Usenet-Mount
  arr_add "$K" "$B" downloadclient Sabnzbd InfiniDysk \
    "$(jq -nc --arg h "$SERVER_IP" --argjson p $P_INFINIDYSK --arg k "$NZBDAV_API_KEY" --arg c "$CAT_MUSIC" \
         '{host:$h,port:$p,apiKey:$k,useSsl:false,urlBase:"",musicCategory:$c}')" \
    '{"priority":1,"removeCompletedDownloads":true,"removeFailedDownloads":true}' || true
  [[ $(nd_ver) == 2 ]] || warn "  In InfiniDysk (SABnzbd-Tab) die Kategorie „$CAT_MUSIC“ ergänzen, falls noch nicht geschehen."
fi

log "Konfiguriere Prowlarr"
PB="$PR/api/v1"
set_auth "$KEY_PROWLARR" "$PB" prowlarr || warn "  Login konnte nicht gesetzt werden"
PR_APPS=(Radarr Sonarr); [[ $WHISPARR_ENABLED == true ]] && PR_APPS+=(Whisparr); [[ $LIDARR_ENABLED == true ]] && PR_APPS+=(Lidarr)
WS_URL="http://$SERVER_IP:$P_WHISPARR_SEARCH"
for app in "${PR_APPS[@]}"; do
  pu=$PR
  case $app in
    Radarr)   u=$RA; k=$KEY_RADARR ;;
    Sonarr)   u=$SO; k=$KEY_SONARR ;;
    Whisparr) u=$WH; k=$KEY_WHISPARR ;;
    Lidarr)   u=$LI; k=$KEY_LIDARR ;;
  esac
  [[ $SEARCH_WRAPPER == true ]] && running mediastack-search && pu="$WS_URL/${app,,}"
  arr_add "$KEY_PROWLARR" "$PB" applications "$app" "$app" \
    "$(jq -nc --arg pu "$pu" --arg bu "$u" --arg k "$k" '{prowlarrUrl:$pu,baseUrl:$bu,apiKey:$k}')" \
    '{"syncLevel":"fullSync"}' || true
done
# Whisparr/Lidarr abgeschaltet: App-Eintrag in Prowlarr entfernen
for _off in "Whisparr|$WH|$WHISPARR_ENABLED" "Lidarr|$LI|$LIDARR_ENABLED"; do
  IFS='|' read -r _n _u _on <<<"$_off"; [[ $_on == true ]] && continue
  for id in $(arr "$KEY_PROWLARR" GET "$PB/applications" | jq -r --arg n "$_n" --arg u "$_u" '.[] | select(.name==$n and ((.fields[]? | select(.name=="baseUrl") | .value) == $u)) | .id' 2>/dev/null); do
    arr "$KEY_PROWLARR" DELETE "$PB/applications/$id" >/dev/null && log "  $_n aus Prowlarr entfernt"
  done
done
for entry in "${INDEXERS[@]}"; do
  IFS='|' read -r iname iurl ikey <<<"$entry"
  if arr "$KEY_PROWLARR" GET "$PB/indexer" | jq -e --arg n "$iname" 'any(.[]; .name==$n)' >/dev/null; then continue; fi
  body=$(arr "$KEY_PROWLARR" GET "$PB/indexer/schema" | jq -c --arg n "$iname" --arg u "$iurl" --arg k "$ikey" '
    ([.[] | select(.implementation=="Newznab" and (.name|test("generic";"i")))] + [.[] | select(.implementation=="Newznab")])[0]
    | .name=$n | .enable=true | .appProfileId=1
    | .fields |= map(if .name=="baseUrl" then .value=$u elif .name=="apiKey" then .value=$k
                     elif .name=="apiPath" then .value="/api" else . end)')
  arr "$KEY_PROWLARR" POST "$PB/indexer" "$body" >/dev/null && log "  Indexer $iname angelegt" || warn "  Indexer $iname fehlgeschlagen"
done

if ((${#ARR_RESTART[@]})); then
  log "Allowed Hosts geändert – Neustart: ${ARR_RESTART[*]}"
  docker restart "${ARR_RESTART[@]}" >/dev/null || warn "  Neustart fehlgeschlagen"
  for _c in "${ARR_RESTART[@]}"; do   # warten, bis die API wieder antwortet (Recyclarr & Co. brauchen sie)
    case $_c in radarr) _p=$P_RADARR ;; sonarr) _p=$P_SONARR ;; prowlarr) _p=$P_PROWLARR ;; lidarr) _p=$P_LIDARR ;; *) _p=${P_WHISPARR:-} ;; esac
    for _i in $(seq 1 30); do curl -fs -m 3 "http://127.0.0.1:$_p/ping" >/dev/null 2>&1 && break; sleep 2; done
  done
fi

# ------------------------------- 7b. TRaSH-Guides (Recyclarr) ---------------
# Bevorzugt SEERR_PROFILE, dann ein "[German] HD"-Profil, dann irgendein
# "[German]"-Profil, sonst das erste vorhandene
pick_profile() {  # key base-url -> {"id":..,"name":..}
  arr "$1" GET "$2/api/v3/qualityprofile" | jq -c --arg p "$SEERR_PROFILE" '
    ([.[] | select(.name==$p)] + [.[] | select(.name|startswith("[German] HD"))]
     + [.[] | select(.name|startswith("[German]"))] + .)[0] | {id,name}'
}

# ---- Recyclarr-Konfiguration erzeugen ----------------------------------------
# Profil- und Gruppen-IDs kommen aus den offiziellen recyclarr/config-templates.
# "[German] Any" ist ein eigenes Profil mit den Custom Formats des TRaSH-Profils
# "[German] HD Bluray + WEB" (Score-Set "german") plus den Standard-Formaten der
# Gruppe "[Unwanted] Unwanted Formats German". Quelle: TRaSH-Guides JSON.
ANY_CF_RADARR=(
  3bc8df3a71baaac60a31ef696ea72d36 820b09bb9acbfde9c35c71e0e565dad8 b2be17d608fc88818940cd1833b0b24c
  86bc3115eb4e9873ac96904a4a68e19e f845be10da4f442654c13e1f2c3d6cd5 6aad77771dabe9d3e9d7be86f310b867
  4eadb75fb23d09dfc0a8e3f687e72287 54795711b78ea87e56127928c423689b 1bfc773c53283d47c68e535811da30b7
  aee01d40cd1bf4bcded81ee62f0f3659 a2ab25194f463f057a5559c03c84a3df 08d120d5a003ec4954b5b255c0691d79
  439f9d71becaed589058ec949e037ff3 2d136d4e33082fe573d06b1f237c40dd ed27ebfef2f323e964fb1f61391bcb35
  c20c8647f2746a1f4c4262b0fbbeeeae 5608c71bcebba0a5e666223bae8c9227 c20f169ef63c5f40c2def54abaf4438e
  403816d65392c79236dcb6dd591aeda4 af94e0fe497124d1f9ce732069ec8c3b e7718d7a3ce595f289bfee26adc178f5
  ae43b294509409a6a13919dedd4764c4 5caaaa1c08c1742aa4342d8c4cc463f2
  # Unwanted (German)
  b8cd450cbfa689c0259a01d9e29ba3d6 cae4ca30163749b891686f95532519bd cc444569854e9de0b084ab2b8b1532b2
  ed38b889b31be83fda192888e2286d83 0a3f082873eb454bde444150b70253cc 263943bc5d99550c68aad0c4278ba1c7
  a826ee9e46607bc61795c85a6f2b1279 03c430f326f10a27a9739b8bc83c30e4 c465ccc73923871b3eb1802042331306
  90a6f9a284dff5103f6346090e6280c8 e204b80c87be9497a8a6eaff48f72905 712d74cd88bceb883ee32f773656b1f5
  bfd8eb01832d646a0a89c4deb46f8564
)
ANY_CF_SONARR=(
  9aa0ca0d2d66b6f6ee51fc630f46cf6f 290078c8b266272a5cc8e251b5e2eb0b c99279ee27a154c2f20d1d505cc99e25
  8a9fcdbb445f2add0505926df3bb7b8a ed51973a811f51985f14e2f6f290e47a c5dd0fd675f85487ad5bdf97159180bd
  133589380b89f8f8394320901529bac1 7940b2fb0278f27cf4f70187f2be95d6 83b336a90d90d6b35ca673b007f80661
  d8f8e1539827967e0e564833e6c08d33 68be37323132b35cf333c81a2ac8fc16 f51b96a50b0e6196cb69724b7833d837
  bda67c2c0aae257308a4723d92475b86 c2eec878fa1989599c226ce4c287d6a7 d6819cba26b1a6508138d25fb5e32293
  c2216b7b8aa545dc1ce8388c618f8d57 e6258996055b9fbab7e9cb2f75819294 58790d4e2fdcd9733aa7ae68ba2bb503
  d84935abd3f8556dcd51d4f27e22d0a6 ec8fa7296b64e8cd390a1600981f3923 eb3d5cc0a2be0db205fb823640db6a3c
  44e7c4de10ae50265753082e5dc76047
  # Unwanted (German)
  15a05bc7c1a36e2b57fd628f8977e2fc 85c61753df5da1fb2aab6f2a47426b09 fbcb31d8dabd2a319072b84fc0b7249c
  a6a6c33d057406aaad978a6902823c35 d80c9f7cd2aad50271f1bd4e53125778 237eda4ef550a97da2c9d87b437e500b
  9c11cd3f07101cdba90a2d81cf0e56b4 e2315f990da2e2cbfc9fa5b7a6fcfe48 23297a736ca77c0fc8e70f8edd7ee56c
)
# Deutsche Tonspur erzwingen: "German" (+10000) bzw. "German DL" (+11000);
# rein englische Releases erreichen höchstens ~2500 Punkte.
ANY_MIN_SCORE=5000
ANY_UNTIL_SCORE=35000                # wie cutoffFormatScore der TRaSH-HD-Profile

# Fingerabdruck der gewünschten Konfiguration (Profile + Any + Version des Aufbaus)
recyclarr_sig() { printf '%s ' v1 "${TRASH_PROFILES[@]}" "$TRASH_ANY_GERMAN" "$ANY_MIN_SCORE" \
  $([[ $TRASH_GERMAN_ONLY == true ]] && echo "go:$GERMAN_ONLY_MIN_SCORE") | md5sum | cut -c1-12; }

# write_recyclarr_yml APP URL KEY DATEI
write_recyclarr_yml() {
  local app=$1 url=$2 key=$3 out=$4 prof tmp pid groups=() profiles=() g qdef ids
  [[ $app == radarr ]] && qdef=movie || qdef=series
  tmp=$(mktemp -d)
  for prof in "${TRASH_PROFILES[@]}"; do
    if ! curl -fsSL "$TEMPLATES_RAW/$app/templates/$prof.yml" -o "$tmp/$prof.yml"; then
      warn "  Vorlage '$prof' für $app nicht gefunden – TRASH_PROFILES prüfen"; continue
    fi
    # Profil-ID: erster Eintrag unter quality_profiles
    pid=$(awk '/^    quality_profiles:/{f=1;next} f && /^      - trash_id:/{print $3; exit}' "$tmp/$prof.yml")
    [[ -n $pid ]] && profiles+=("$pid|$(sed -n "s/^      - trash_id: $pid *# *//p" "$tmp/$prof.yml" | head -1)")
    # Standardmäßig aktive Gruppen (nicht auskommentiert) unter custom_format_groups.add
    while read -r g; do
      [[ -n $g && " ${groups[*]} " != *" $g|"* ]] && groups+=("$g|$(grep -m1 -o "trash_id: $g *#.*" "$tmp/$prof.yml" | sed 's/.*# *//')")
    done < <(awk '/^      add:/{f=1;next} f && /^      [a-z]/{f=0} f && /^        - trash_id:/{print $3}' "$tmp/$prof.yml")
  done
  rm -rf "$tmp"
  (( ${#profiles[@]} )) || return 1

  {
    echo "# mediastack-generated: $(recyclarr_sig)"
    echo "# Erzeugt von mediastack.sh. Wird neu erzeugt (mit .bak), wenn sich"
    echo "# TRASH_PROFILES/TRASH_ANY_GERMAN ändern. Eigene Anpassungen sonst erhalten."
    echo "# yaml-language-server: \$schema=https://schemas.recyclarr.dev/v8/config-schema.json"
    echo "$app:"
    echo "  $app-mediastack:"
    echo "    base_url: $url"
    echo "    api_key: $key"
    echo "    quality_definition:"
    echo "      type: $qdef"
    echo "    quality_profiles:"
    local e
    for e in "${profiles[@]}"; do
      echo "      - trash_id: ${e%%|*}  # ${e#*|}"
      echo "        reset_unmatched_scores:"
      echo "          enabled: true"
      # nur deutsche Profile: German +10000, German DL +11000, Englisch 0
      if [[ $TRASH_GERMAN_ONLY == true && ${e#*|} == *German* ]]; then
        echo "        min_format_score: $GERMAN_ONLY_MIN_SCORE   # TRASH_GERMAN_ONLY"
      fi
    done
    if [[ $TRASH_ANY_GERMAN == true ]]; then
      cat <<EOF
      - name: "[German] Any"
        score_set: german
        reset_unmatched_scores:
          enabled: true
        min_format_score: $ANY_MIN_SCORE
        upgrade:
          allowed: true
          until_quality: 1080p
          until_score: $ANY_UNTIL_SCORE
        quality_sort: top
        qualities:
          - name: 1080p
            qualities: [Bluray-1080p, WEBDL-1080p, WEBRip-1080p, HDTV-1080p]
          - name: 720p
            qualities: [Bluray-720p, WEBDL-720p, WEBRip-720p, HDTV-720p]
          - name: SD
            qualities: [Bluray-576p, Bluray-480p, WEBDL-480p, WEBRip-480p, DVD, SDTV]
EOF
    fi
    if (( ${#groups[@]} )); then
      echo "    custom_format_groups:"
      echo "      add:"
      for e in "${groups[@]}"; do echo "        - trash_id: ${e%%|*}  # ${e#*|}"; done
    fi
    if [[ $TRASH_ANY_GERMAN == true ]]; then
      [[ $app == radarr ]] && ids=("${ANY_CF_RADARR[@]}") || ids=("${ANY_CF_SONARR[@]}")
      echo "    custom_formats:"
      echo "      - trash_ids:"
      for e in "${ids[@]}"; do echo "          - $e"; done
      echo "        assign_scores_to:"
      echo '          - name: "[German] Any"'
    fi
  } > "$out"
}

if [[ $RECYCLARR_ENABLED == true ]]; then
  log "TRaSH-Guides über Recyclarr: ${TRASH_PROFILES[*]}$([[ $TRASH_ANY_GERMAN == true ]] && echo ' + [German] Any')"
  RC="$APPDATA/recyclarr"
  mkdir -p "$RC/configs"
  sig=$(recyclarr_sig)
  for app in radarr sonarr; do
    f="$RC/configs/$app.yml"
    if [[ -f $f ]] && grep -q "^# mediastack-generated: $sig" "$f"; then
      log "  $app.yml aktuell – deine Anpassungen bleiben"; continue
    fi
    if [[ $app == radarr ]]; then u=$RA; k=$KEY_RADARR; else u=$SO; k=$KEY_SONARR; fi
    [[ -f $f ]] && cp -p "$f" "$f.bak" && log "  alte $app.yml gesichert als $app.yml.bak"
    if write_recyclarr_yml "$app" "$u" "$k" "$f.new"; then
      mv -f "$f.new" "$f"; log "  $app.yml erzeugt"
    else
      rm -f "$f.new"; warn "  $app.yml konnte nicht erzeugt werden – bisherige Datei bleibt"
    fi
  done
  chown -R "$PUID:$PGID" "$RC"; chmod 600 "$RC"/configs/*.yml 2>/dev/null || true

  run_ct recyclarr "" "$ICON/recyclarr.png" -- \
    --user "$PUID:$PGID" -e CRON_SCHEDULE="$RECYCLARR_SCHEDULE" \
    -v "$RC:/config" "$IMG_RECYCLARR"

  sleep 3
  log "  Erster Abgleich (kann 1–2 Minuten dauern)"
  if docker exec recyclarr recyclarr sync >"$RC/last-sync.log" 2>&1; then
    log "  Profile und Custom Formats übernommen"
  else
    warn "  Recyclarr-Abgleich mit Fehlern – Details: $RC/last-sync.log"
    tail -n 15 "$RC/last-sync.log" | sed 's/^/      /' >&2 || true
  fi
  [[ $TRASH_ANY_GERMAN == true ]] && radarr_fix_profile_language
fi

# ----------------------------- 7c. Gotify (Arr) -------------------------------
# Radarr/Sonarr melden Download/Upgrade selbst an Gotify. Token kommt maskiert
# zurück -> Fingerabdruck von URL+Token merken, bei Änderung neu anlegen.
_gsig=""
if [[ -n $GOTIFY_URL && -n $GOTIFY_TOKEN && $GOTIFY_ARR == true ]]; then
  _gsig=$(printf '%s|%s' "$GOTIFY_URL" "$GOTIFY_TOKEN" | md5sum | cut -c1-12)
fi
for _a in "radarr|$KEY_RADARR|$RA/api/v3" "sonarr|$KEY_SONARR|$SO/api/v3"; do
  IFS='|' read -r _n _k _b <<<"$_a"
  _ids=$(arr "$_k" GET "$_b/notification" 2>/dev/null | jq -r '.[] | select(.implementation == "Gotify" and .name == "mediastack Gotify") | .id') || true
  if [[ -z $_gsig ]] || [[ $(notify_state_get "gotify_$_n") != "$_gsig" ]]; then
    for _id in $_ids; do arr "$_k" DELETE "$_b/notification/$_id" >/dev/null || true; done; _ids=""
  fi
  if [[ -n $_gsig && -z $_ids ]]; then
    arr_add "$_k" "$_b" notification Gotify "mediastack Gotify" \
      "$(jq -nc --arg s "${GOTIFY_URL%/}" --arg t "$GOTIFY_TOKEN" --argjson p "$GOTIFY_PRIORITY" '{server:$s, appToken:$t, priority:$p}')" \
      '{"onGrab":false,"onDownload":true,"onUpgrade":true,"onRename":false,"onHealthIssue":false,"onApplicationUpdate":false}' \
      && { notify_state_set "gotify_$_n" "\"$_gsig\""; log "  $_n meldet Downloads an Gotify"; } || true
  fi
  [[ -z $_gsig ]] && notify_state_set "gotify_$_n" '""'
done

# ------------------------------- 8. Jellyfin ---------------------------------
# HW-Beschleunigung in Jellyfin eintragen (Dashboard → Wiedergabe → Transcoding).
# Eine vorhandene Einstellung bleibt, außer JELLYFIN_HWACCEL_FORCE=true.
jf_set_hwaccel() {
  [[ $JF_HW_TYPE == none ]] && return 0
  local enc cur
  enc=$(jfc GET /System/Configuration/encoding) || return 1
  cur=$(jq -r '.HardwareAccelerationType // "none"' <<<"$enc")
  if [[ ${cur,,} != none && $JELLYFIN_HWACCEL_FORCE != true ]]; then
    log "  Hardware-Beschleunigung bereits eingestellt ($cur) – unverändert"; return 0
  fi
  enc=$(jq -c --arg t "$JF_HW_TYPE" --arg d "$JF_HW_DEV" '
    .HardwareAccelerationType = $t
    | .EnableHardwareEncoding = true
    | .HardwareDecodingCodecs = ["h264","hevc","mpeg2video","vc1","vp9"]
    | .EnableDecodingColorDepth10Hevc = true
    | .EnableDecodingColorDepth10Vp9 = true
    | (if $d != "" then .VaapiDevice = $d | .QsvDevice = $d else . end)
    | (if $t == "qsv" or $t == "nvenc" then .EnableTonemapping = true else . end)' <<<"$enc")
  jfc POST /System/Configuration/encoding "$enc" >/dev/null || return 1
  log "  Hardware-Beschleunigung: $JF_HW_TYPE${JF_HW_DEV:+ ($JF_HW_DEV)}"
}

# Ordner je Medientyp (lokal + SMB) – für Emby/Jellyfin und Plex
mapfile -t _smb_m < <(smb_paths movies); mapfile -t _smb_t < <(smb_paths tv); mapfile -t _smb_mu < <(smb_paths music)
MUSIC_PATHS=(); music_local && MUSIC_PATHS+=(/data/media/music); MUSIC_PATHS+=("${_smb_mu[@]}")

log "Konfiguriere $MS_LABEL"
# Jellyfin: Standard-Header "Authorization" (Jellyfin 12 lehnt die alten ab)
# Emby:     X-Emby-Authorization / X-Emby-Token, API unter /emby
[[ $MS_CT == emby ]] && JF="$JF/emby"
JF_AUTH='MediaBrowser Client="mediastack", Device="setup", DeviceId="mediastack-setup", Version="1.0"'
jfc() {
  local m=$1 u=$2 d=${3:-} h=()
  if [[ $MS_CT == emby ]]; then
    h=(-H "X-Emby-Authorization: $JF_AUTH"); [[ -n ${JF_TOKEN:-} ]] && h+=(-H "X-Emby-Token: $JF_TOKEN")
  else
    h=(-H "Authorization: $JF_AUTH${JF_TOKEN:+, Token=\"$JF_TOKEN\"}")
  fi
  http "$m" "$JF$u" "$d" "${h[@]}"
}
jf_login() {
  jfc POST /Users/AuthenticateByName \
    "$(jq -nc --arg u "$ADMIN_USER" --arg p "$ADMIN_PASS" '{Username:$u,Pw:$p}')" 2>/dev/null | jq -r '.AccessToken // empty'
}

JF_TOKEN=""
wait_http "$JF/System/Info/Public" || die "$MS_LABEL antwortet nicht – Logs: docker logs $MS_CT"
sleep 3
# Einrichtungsassistent nur, wenn der Admin-Login noch nicht funktioniert
if [[ -z $(jf_login) ]]; then
  jfc POST /Startup/Configuration "$(jq -nc --arg l "$LANG_CODE" --arg c "$COUNTRY_CODE" \
       '{UICulture:$l,MetadataCountryCode:$c,PreferredMetadataLanguage:$l}')" >/dev/null || true
  jfc GET  /Startup/User >/dev/null || true
  jfc POST /Startup/User "$(jq -nc --arg u "$ADMIN_USER" --arg p "$ADMIN_PASS" '{Name:$u,Password:$p}')" >/dev/null || true
  jfc POST /Startup/RemoteAccess '{"EnableRemoteAccess":true,"EnableAutomaticPortMapping":false}' >/dev/null 2>&1 || true
  jfc POST /Startup/Complete >/dev/null || true
  log "  Einrichtungsassistent abgeschlossen"
  sleep 3
fi

JF_TOKEN=$(jf_login) || JF_TOKEN=""
JF_KEY=""
if [[ -n $JF_TOKEN && $JF_TOKEN != null ]]; then
  existing=$(jfc GET /Library/VirtualFolders | jq -r '.[].Name')
  # Emby aktiviert bei Anlage per API keine Anbieter -> ausdrücklich setzen
  emby_type_options() {  # collectionType
    [[ $MS_CT == emby ]] || { echo '[]'; return; }
    jq -nc --arg t "$1" '
      def to(ty; m; i): {Type:ty, MetadataFetchers:m, MetadataFetcherOrder:m, ImageFetchers:i, ImageFetcherOrder:i};
      ["TheMovieDb","The Open Movie Database"] as $mm | ["TheMovieDb","FanArt"] as $im |
      ["TheMovieDb","TheTVDB","The Open Movie Database"] as $mt | ["TheMovieDb","TheTVDB","FanArt"] as $it |
      if $t == "movies" then [to("Movie"; $mm; $im), to("BoxSet"; ["TheMovieDb"]; $im)]
      elif $t == "tvshows" then [to("Series"; $mt; $it), to("Season"; ["TheMovieDb","TheTVDB"]; ["TheMovieDb","TheTVDB"]),
            to("Episode"; ["TheMovieDb","TheTVDB"]; ["TheMovieDb","TheTVDB"])]
      else [] end'
  }
  add_lib() {  # name type path
    grep -qx "$1" <<<"$existing" && return 0
    jfc POST "/Library/VirtualFolders?name=$1&collectionType=$2&refreshLibrary=true" \
      "$(jq -nc --arg p "$3" --arg l "$LANG_CODE" --arg c "$COUNTRY_CODE" --argjson to "$(emby_type_options "$2")" '{LibraryOptions:({
          PathInfos:[{Path:$p}], PreferredMetadataLanguage:$l, MetadataCountryCode:$c,
          EnableTrickplayImageExtraction:false, ExtractTrickplayImagesDuringLibraryScan:false,
          EnableChapterImageExtraction:false, ExtractChapterImagesDuringLibraryScan:false,
          EnableRealtimeMonitor:false } + (if ($to|length) > 0 then {TypeOptions:$to} else {} end))}')" >/dev/null && log "  Bibliothek $1 → $3"
  }
  # Bibliothek anlegen bzw. Ordner abgleichen: eigene Pfade ergänzen, nicht mehr eingetragene
  # SMB-Ordner entfernen. Ordner, die du selbst hinzugefügt hast, bleiben unberührt.
  jf_sync_lib() {  # name typ pfad...
    local name=$1 type=$2 cur p; shift 2
    (($#)) || return 0
    if ! grep -qx "$name" <<<"$existing"; then
      add_lib "$name" "$type" "$1"; existing+=$'\n'"$name"
    fi
    cur=$(jfc GET /Library/VirtualFolders | jq -r --arg n "$name" '.[] | select(.Name==$n) | .Locations[]?') || return 0
    for p in "$@"; do
      grep -qxF "$p" <<<"$cur" && continue
      jfc POST "/Library/VirtualFolders/Paths?refreshLibrary=true" \
        "$(jq -nc --arg n "$name" --arg p "$p" '{Name:$n, Path:$p, PathInfo:{Path:$p}}')" >/dev/null \
        && log "  $name: Ordner $p ergänzt" || warn "  $name: Ordner $p konnte nicht ergänzt werden (erreichbar?)"
    done
    while IFS= read -r p; do
      [[ $p == "$SMB_CT"/* ]] || continue
      printf '%s\n' "$@" | grep -qxF "$p" && continue
      jfc DELETE "/Library/VirtualFolders/Paths?name=$(uenc "$name")&path=$(uenc "$p")&refreshLibrary=true" >/dev/null \
        && log "  $name: Ordner $p entfernt" || warn "  $name: Ordner $p konnte nicht entfernt werden"
    done <<<"$cur"
  }
  jf_sync_lib Filme  movies  /data/media/movies "${_smb_m[@]}"
  jf_sync_lib Serien tvshows /data/media/tv     "${_smb_t[@]}"
  jf_sync_lib Musik  music   "${MUSIC_PATHS[@]}"
  [[ $WHISPARR_ENABLED == true ]] && add_lib "$ADULT_LIB" movies /data/media/adult
  if [[ $MS_CT == jellyfin ]]; then
    jf_set_hwaccel || warn "  Hardware-Beschleunigung konnte nicht gesetzt werden – Dashboard → Wiedergabe → Transcoding"
  elif [[ $JF_HW_TYPE != none ]]; then
    log "  GPU an Emby durchgereicht ($JF_HW_TYPE). Aktivieren: Emby → Einstellungen → Transcodierung (benötigt Emby Premiere)"
  fi

  JF_KEY=$(jfc GET /Auth/Keys | jq -r '[.Items[] | select(.AppName=="mediastack")][0].AccessToken // empty')
  if [[ -z $JF_KEY ]]; then
    jfc POST "/Auth/Keys?App=mediastack" >/dev/null
    JF_KEY=$(jfc GET /Auth/Keys | jq -r '[.Items[] | select(.AppName=="mediastack")][0].AccessToken // empty')
  fi
  [[ -n $JF_KEY ]] && save_secret JF_KEY "$JF_KEY"
  if [[ $WHISPARR_ENABLED == true ]]; then
    if [[ $MS_CT == jellyfin ]]; then jf_restrict_adult "$JF_KEY"
    else warn "  Emby: Bibliothek „$ADULT_LIB“ bitte selbst für Nicht-Admins ausblenden (Benutzer → Zugriff auf Bibliotheken)"; fi
  fi
else
  warn "  $MS_LABEL-Login fehlgeschlagen (bestehende Instanz mit anderem Passwort?) – Bibliotheken bitte manuell anlegen."
fi

NOTIF_TOP_PLEX='{"onDownload":true,"onUpgrade":true,"onRename":true,"onMovieDelete":true,"onMovieFileDelete":true,"onSeriesDelete":true,"onEpisodeFileDelete":true}'
if [[ -n $JF_KEY ]]; then
  NOTIF_TOP='{"onDownload":true,"onUpgrade":true,"onRename":true,"onMovieDelete":true,"onMovieFileDelete":true,"onSeriesDelete":true,"onEpisodeFileDelete":true}'
  NOTIF_F=$(jq -nc --arg h "$SERVER_IP" --argjson p $P_JELLYFIN --arg k "$JF_KEY" \
            '{host:$h,port:$p,useSsl:false,apiKey:$k,notify:false,updateLibrary:true}')
  # Emby übergeht neue Ordner bei der Teilaktualisierung nach "Library/Media/Updated"
  # -> zusätzlich Webhook, der nach Import/Upgrade/Umbenennen einen vollen Scan startet
  WEBHOOK_NAME="Emby-Scan"
  WEBHOOK_F=$(jq -nc --arg u "http://$SERVER_IP:$P_JELLYFIN/emby/Library/Refresh?api_key=$JF_KEY" '{url:$u, method:1}')
  WEBHOOK_TOP='{"onGrab":false,"onDownload":true,"onUpgrade":true,"onRename":true,"onMovieFileDelete":true,"onEpisodeFileDelete":true}'
  # Radarr/Sonarr geben den Key nur maskiert zurück -> zuletzt verwendeten Key merken
  _prev=$(cat "$STATE_DIR/.notif_key" 2>/dev/null || true)
  _arrs=("$KEY_RADARR|$RA/api/v3" "$KEY_SONARR|$SO/api/v3")
  [[ $LIDARR_ENABLED == true ]] && _arrs+=("$KEY_LIDARR|$LI/api/v1")
  for _a in "${_arrs[@]}"; do
    _k=${_a%%|*}; _b=${_a#*|}
    # Einträge des anderen Mediaservers entfernen; eigene bei geändertem Key erneuern
    for _id in $(arr "$_k" GET "$_b/notification" | jq -r --arg n "$MS_LABEL" --arg ms "$MS_CT" \
                   --argjson renew "$([[ $_prev == "$JF_KEY" ]] && echo false || echo true)" --arg wh "$WEBHOOK_NAME" '
        .[] | select(
              (.implementation == "MediaBrowser" and (.name == "Jellyfin" or .name == "Emby")
                 and (.name != $n or $renew))
           or (.implementation == "Webhook" and .name == $wh and ($ms != "emby" or $renew))) | .id' 2>/dev/null); do
      arr "$_k" DELETE "$_b/notification/$_id" >/dev/null || true
    done
    _nt=$NOTIF_TOP; _wt=$WEBHOOK_TOP
    if [[ $_b == */api/v1 ]]; then     # Lidarr: andere Namen für die Auslöser
      _nt='{"onReleaseImport":true,"onUpgrade":true,"onRename":true}'
      _wt='{"onGrab":false,"onReleaseImport":true,"onUpgrade":true,"onRename":true}'
    fi
    arr_add "$_k" "$_b" notification MediaBrowser "$MS_LABEL" "$NOTIF_F" "$_nt" || true
    if [[ $MS_CT == emby ]]; then
      arr_add "$_k" "$_b" notification Webhook "$WEBHOOK_NAME" "$WEBHOOK_F" "$_wt" || true
    fi
  done
  echo "$JF_KEY" > "$STATE_DIR/.notif_key"; chmod 600 "$STATE_DIR/.notif_key"
fi

# ------------------------------- 8b. Plex ------------------------------------
plexc() {  # METHOD PFAD -> JSON (Token im Header)
  curl -fsS -m 30 -X "$1" -H "X-Plex-Token: $PLEX_TOKEN" -H 'Accept: application/json' "http://127.0.0.1:$P_PLEX$2"
}
plex_try() {  # METHOD PFAD -> 0/1, bei Fehler Plex' Antwort in PLEX_ERR (statt sie wie curl -f zu verschlucken)
  local out code
  out=$(curl -sS -m 30 -X "$1" -H "X-Plex-Token: $PLEX_TOKEN" -H 'Accept: application/json' \
        -w $'\n%{http_code}' "http://127.0.0.1:$P_PLEX$2" 2>&1) || { PLEX_ERR=$out; return 1; }
  code=${out##*$'\n'}; out=${out%$'\n'*}
  [[ $code =~ ^2 ]] && return 0
  PLEX_ERR="HTTP $code: $(tr -s '\n\t ' ' ' <<<"$out" | sed 's/<[^>]*>/ /g' | tr -s ' ' | cut -c1-200)"
  return 1
}
plex_prefs() {  # Analysen aus, die ganze Dateien lesen würden (auf dem Usenet-Mount = komplettes Streamen)
  local kv n=0 skip=()
  for kv in GenerateBIFBehavior=never GenerateChapterThumbBehavior=never LoudnessAnalysisBehavior=never \
            GenerateIntroMarkerBehavior=never GenerateCreditsMarkerBehavior=never GenerateAdMarkerBehavior=never \
            GenerateVADBehavior=never MusicAnalysisBehavior=never ButlerTaskDeepMediaAnalysis=0 \
            FSEventLibraryUpdatesEnabled=0 FSEventLibraryPartialScanEnabled=0; do
    if plexc PUT "/:/prefs?$kv" >/dev/null 2>&1; then n=$((n+1)); else skip+=("${kv%%=*}"); fi
  done
  log "  Analysen abgeschaltet, die ganze Dateien lesen ($n Einstellungen)"
  ((${#skip[@]})) && log "  (in dieser Plex-Version nicht vorhanden: ${skip[*]})"
  return 0
}
plex_lib() {  # titel typ agent scanner pfad...
  local title=$1 type=$2 agent=$3 scanner=$4 secs key cur q p all=(); shift 4
  (($#)) || return 0
  secs=$(plexc GET /library/sections) || { warn "  Plex-Bibliotheken nicht lesbar"; return 1; }
  key=$(jq -r --arg t "$title" --arg ty "$type" '.MediaContainer.Directory[]? | select(.title==$t and .type==$ty) | .key' <<<"$secs" | head -1)
  if [[ -z $key ]]; then
    local loc="" lang
    for p in "$@"; do loc+="&location=$(uenc "$p")"; done
    # Plex' neue Agenten wollen die Sprache als de-DE; notfalls ohne Sprache (dann Server-Standard)
    for lang in "${LANG_CODE}-${COUNTRY_CODE}" ""; do
      q="name=$(uenc "$title")&type=$type&agent=$(uenc "$agent")&scanner=$(uenc "$scanner")${lang:+&language=$(uenc "$lang")}$loc"
      if plex_try POST "/library/sections?$q"; then log "  Plex-Bibliothek $title → $*"; return 0; fi
    done
    warn "  Plex-Bibliothek $title konnte nicht angelegt werden – $PLEX_ERR"
    return 0
  fi
  cur=$(jq -r --arg k "$key" '.MediaContainer.Directory[] | select(.key==$k) | .Location[]?.path' <<<"$secs")
  all=("$@")
  while IFS= read -r p; do      # eigene Ordner (nicht unter /mnt/smb) behalten
    [[ -n $p && $p != "$SMB_CT"/* ]] || continue
    printf '%s\n' "${all[@]}" | grep -qxF "$p" || all+=("$p")
  done <<<"$cur"
  if [[ $(printf '%s\n' "${all[@]}" | sort) != "$(grep -v '^$' <<<"$cur" | sort)" ]]; then
    q="agent=$(uenc "$agent")"; for p in "${all[@]}"; do q+="&location=$(uenc "$p")"; done
    plexc PUT "/library/sections/$key?$q" >/dev/null && plexc GET "/library/sections/$key/refresh" >/dev/null 2>&1 \
      && log "  Plex-Bibliothek $title: Ordner abgeglichen" || warn "  Plex-Bibliothek $title: Ordner nicht abgeglichen"
  fi
  return 0
}
PLEX_TOKEN=""
if [[ $PLEX_ENABLED == true ]] && exists plex; then
  log "Konfiguriere Plex"
  for _i in $(seq 1 40); do curl -fs -m 3 "http://127.0.0.1:$P_PLEX/identity" >/dev/null 2>&1 && break; sleep 3; done
  for _i in $(seq 1 20); do PLEX_TOKEN=$(plex_token); [[ -n $PLEX_TOKEN || -z ${PLEX_CLAIM:-} ]] && break; sleep 3; done
  if [[ -z $PLEX_TOKEN ]]; then
    warn "  Plex ist noch nicht angemeldet: Claim-Token von https://plex.tv/claim holen und im Dashboard"
    warn "  unter Einstellungen → Mediaserver eintragen und speichern (der Token gilt nur 4 Minuten)."
  else
    plex_prefs
    plex_lib Filme  movie  tv.plex.agents.movie  "Plex Movie"     /data/media/movies "${_smb_m[@]}"
    plex_lib Serien show   tv.plex.agents.series "Plex TV Series" /data/media/tv     "${_smb_t[@]}"
    plex_lib Musik  artist tv.plex.agents.music  "Plex Music"     "${MUSIC_PATHS[@]}"
    # Radarr/Sonarr/Lidarr melden neue Dateien direkt an Plex (Teil-Scan des Ordners)
    _pf=$(jq -nc --arg h "$SERVER_IP" --argjson p "$P_PLEX" --arg t "$PLEX_TOKEN" '{host:$h,port:$p,useSsl:false,authToken:$t,updateLibrary:true}')
    _arrs=("$KEY_RADARR|$RA/api/v3|$NOTIF_TOP_PLEX" "$KEY_SONARR|$SO/api/v3|$NOTIF_TOP_PLEX")
    [[ $LIDARR_ENABLED == true ]] && _arrs+=("$KEY_LIDARR|$LI/api/v1|{\"onReleaseImport\":true,\"onUpgrade\":true,\"onRename\":true}")
    for _a in "${_arrs[@]}"; do
      IFS='|' read -r _k _b _top <<<"$_a"
      arr_add "$_k" "$_b" notification PlexServer Plex "$_pf" "$_top" || true
    done
  fi
else
  # Plex aus: Benachrichtigungen an Plex wieder entfernen
  for _a in "$KEY_RADARR|$RA/api/v3" "$KEY_SONARR|$SO/api/v3" $([[ $LIDARR_ENABLED == true ]] && echo "$KEY_LIDARR|$LI/api/v1"); do
    _k=${_a%%|*}; _b=${_a#*|}
    for _id in $(arr "$_k" GET "$_b/notification" 2>/dev/null | jq -r '.[] | select(.implementation=="PlexServer" and .name=="Plex") | .id' 2>/dev/null); do
      arr "$_k" DELETE "$_b/notification/$_id" >/dev/null && log "  Plex-Benachrichtigung aus ${_b%/api*} entfernt" || true
    done
  done
fi

# ------------------------------- 9. Seerr ------------------------------------
log "Konfiguriere Seerr"
wait_http "$SE/"
JAR=$(mktemp)
se() { local m=$1 u=$2 d=${3:-}; http "$m" "$SE/api/v1$u" "$d" -b "$JAR" -c "$JAR"; }

# Jellyfin-Bibliotheken in Seerr synchronisieren und alle aktivieren
# (Seerr >= 3.x: POST .../library/sync + PUT .../library/<id>; ältere: GET ?sync/&enable)
seerr_libraries() {
  local libs id ids
  if libs=$(se POST /settings/jellyfin/library/sync 2>/dev/null); then
    [[ $(jq length <<<"$libs") -gt 0 ]] || { warn "  $MS_LABEL hat keine Film-/Serien-Bibliotheken"; return 1; }
    for id in $(jq -r '.[].id' <<<"$libs"); do
      se PUT "/settings/jellyfin/library/$id" '{"enabled":true}' >/dev/null || return 1
    done
  else
    ids=$(se GET "/settings/jellyfin/library?sync=true" | jq -r '[.[].id] | join(",")') || return 1
    se GET "/settings/jellyfin/library?enable=$ids" >/dev/null || return 1
  fi
  log "  Seerr: $MS_LABEL-Bibliotheken aktiviert"
}

seerr_setup() {
  # Anmelden. Ist der Jellyfin-Host schon gespeichert (halb abgeschlossene
  # Einrichtung), lehnt Seerr "hostname" ab -> dann ohne Host erneut.
  se POST /auth/jellyfin "$(jq -nc --arg u "$ADMIN_USER" --arg p "$ADMIN_PASS" --arg h "$SERVER_IP" \
     --argjson port $P_JELLYFIN --arg e "$ADMIN_EMAIL" \
     --argjson st "$MS_SEERR_TYPE" \
     '{username:$u,password:$p,hostname:$h,port:$port,useSsl:false,urlBase:"",email:$e,serverType:$st}')" >/dev/null 2>&1 \
  || se POST /auth/jellyfin "$(jq -nc --arg u "$ADMIN_USER" --arg p "$ADMIN_PASS" '{username:$u,password:$p}')" >/dev/null \
  || return 1
  seerr_libraries || return 1

  rp=$(pick_profile "$KEY_RADARR" "$RA") || return 1
  se POST /settings/radarr "$(jq -nc --arg h "$SERVER_IP" --argjson port $P_RADARR --arg k "$KEY_RADARR" --argjson qp "$rp" '{
      name:"Radarr", hostname:$h, port:$port, apiKey:$k, useSsl:false, baseUrl:"",
      activeProfileId:$qp.id, activeProfileName:$qp.name, activeDirectory:"/data/media/movies",
      is4k:false, minimumAvailability:"released", tags:[], isDefault:true,
      externalUrl:"", syncEnabled:true, preventSearch:false }')" >/dev/null || return 1

  sp=$(pick_profile "$KEY_SONARR" "$SO") || return 1
  se POST /settings/sonarr "$(jq -nc --arg h "$SERVER_IP" --argjson port $P_SONARR --arg k "$KEY_SONARR" --argjson qp "$sp" '{
      name:"Sonarr", hostname:$h, port:$port, apiKey:$k, useSsl:false, baseUrl:"",
      activeProfileId:$qp.id, activeProfileName:$qp.name, activeDirectory:"/data/media/tv",
      activeAnimeProfileId:$qp.id, activeAnimeProfileName:$qp.name, activeAnimeDirectory:"/data/media/tv",
      seriesType:"standard", animeSeriesType:"anime", tags:[], animeTags:[],
      is4k:false, isDefault:true, enableSeasonFolders:true,
      externalUrl:"", syncEnabled:true, preventSearch:false }')" >/dev/null || return 1

  se POST /settings/initialize >/dev/null
}

seerr_use_profile() {  # Standard-Server in Seerr auf das TRaSH-Profil umstellen
  se POST /auth/jellyfin "$(jq -nc --arg u "$ADMIN_USER" --arg p "$ADMIN_PASS" '{username:$u,password:$p}')" >/dev/null || return 1
  local svc key base qp servers id body
  for svc in radarr sonarr; do
    if [[ $svc == radarr ]]; then key=$KEY_RADARR; base=$RA; else key=$KEY_SONARR; base=$SO; fi
    qp=$(pick_profile "$key" "$base") || return 1
    [[ $(jq -r .name <<<"$qp") == "[German]"* ]] || continue
    servers=$(se GET "/settings/$svc") || return 1
    for id in $(jq -r --arg n "$(jq -r .name <<<"$qp")" '.[] | select(.is4k|not) | select(.activeProfileName != $n) | .id' <<<"$servers"); do
      body=$(jq -c --argjson id "$id" --argjson qp "$qp" '.[] | select(.id==$id)
              | .activeProfileId=$qp.id | .activeProfileName=$qp.name' <<<"$servers")
      se PUT "/settings/$svc/$id" "$body" >/dev/null && log "  Seerr ($svc) nutzt jetzt Profil $(jq -r .name <<<"$qp")"
    done
  done
}

if [[ $(se GET /settings/public | jq -r .initialized) == true ]]; then
  log "  Seerr ist bereits eingerichtet"
  if [[ $RECYCLARR_ENABLED == true && $SEERR_USE_TRASH_PROFILE == true ]]; then
    seerr_use_profile || warn "  Seerr-Profil konnte nicht umgestellt werden (Login?) – in Seerr unter Einstellungen → Dienste anpassen."
  fi
elif seerr_setup; then
  log "  Seerr mit $MS_LABEL, Radarr und Sonarr verbunden"
else
  warn "  Seerr-Automatik fehlgeschlagen – Assistent unter $SE kurz manuell durchklicken ($MS_LABEL: http://$SERVER_IP:$P_JELLYFIN)."
fi
rm -f "$JAR"

install_watchdog

# ------------------------------ 9b. Theme-Musik ------------------------------
THEMES_APP="$STATE_DIR/themes-app"; THEMES_STATE="$STATE_DIR/themes"
if [[ $THEME_MUSIC == true ]]; then
  log "Theme-Musik"
  mkdir -p "$THEMES_APP" "$THEMES_STATE"; chmod 700 "$THEMES_APP"
  cat > "$THEMES_APP/themes.py" <<'PYTHEMES'
#!/usr/bin/env python3
# mediastack-themes: legt theme.mp3 in Film- und Serienordner (Emby/Jellyfin spielen sie ab).
# Serien: Plex TV-Themes (TVDB-ID), sonst ThemerrDB. Filme: ThemerrDB (YouTube via yt-dlp).
import json, os, shutil, subprocess, tempfile, time, urllib.error, urllib.request

CONF = json.load(open(os.environ.get("THEMES_CONF", "/app/themes.json")))
STATE = "/state/state.json"
UA = "mediastack-themes/1.0"
RETRY_NONE, RETRY_ERR = 30 * 86400, 86400      # kein Theme: 30 Tage, Fehler: 1 Tag
MAX_YT_PER_RUN = 40                            # YouTube schonen
EXISTING = ("theme.mp3", "theme.m4a", "theme.flac", "theme.ogg", "theme-music")


def log(*a):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), *a, flush=True)


def get(url, key=None, timeout=30):
    h = {"User-Agent": UA}
    if key:
        h["X-Api-Key"] = key
    return urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=timeout)


def jget(url, key=None):
    with get(url, key) as r:
        return json.load(r)


STATE_VER = 2          # v1 fragte eine nicht mehr gültige ThemerrDB-Adresse ab


def load_state():
    try:
        st = json.load(open(STATE))
    except (OSError, ValueError):
        return {"_v": STATE_VER}
    if st.get("_v") != STATE_VER:   # "kein Theme"-Einträge der alten Version verwerfen
        st = {k: v for k, v in st.items() if k != "_v" and v.get("s") == "ok"}
        st["_v"] = STATE_VER
    return st


def save_state(st):
    tmp = STATE + ".tmp"
    json.dump(st, open(tmp, "w"), indent=1)
    os.replace(tmp, STATE)


def due(e):
    if not e:
        return True
    if e["s"] == "ok":
        return False
    return time.time() - e["t"] > (RETRY_NONE if e["s"] == "none" else RETRY_ERR)


def place(src, dest):
    part = dest + ".part"
    shutil.copyfile(src, part)
    os.chmod(part, 0o644)
    try:
        os.chown(part, CONF["puid"], CONF["pgid"])
    except OSError:
        pass
    os.replace(part, dest)


def plex_theme(tvdb, dest):
    for scheme in ("https", "http"):
        try:
            with get(f"{scheme}://tvthemes.plexapp.com/{tvdb}.mp3") as r:
                data = r.read()
            if len(data) < 10000:            # leere/defekte Antworten
                return False
            with tempfile.NamedTemporaryFile(dir="/state", delete=False) as f:
                f.write(data)
            place(f.name, dest); os.remove(f.name)
            return True
        except urllib.error.HTTPError as e:
            # fehlende Themes beantwortet Plex mit 403 (S3 "AccessDenied") statt 404
            if e.code in (403, 404, 410):
                return False
        except Exception:
            continue
    raise RuntimeError("Plex nicht erreichbar")


THEMERR = ("https://raw.githubusercontent.com/LizardByte/ThemerrDB/database",   # Datenbank-Branch
           "https://app.lizardbyte.dev/ThemerrDB")


def themerr_url(kind, tmdb):
    last = None
    for base in THEMERR:
        try:
            return jget(f"{base}/{kind}/themoviedb/{tmdb}.json").get("youtube_theme_url")
        except urllib.error.HTTPError as e:
            if e.code != 404:
                last = e
        except Exception as e:
            last = e
    if last:
        raise last
    return None


def youtube(url, dest):
    with tempfile.TemporaryDirectory(dir="/state") as d:
        cmd = ["yt-dlp", "-q", "--no-warnings", "--no-playlist", "-f", "bestaudio/best",
               "-x", "--audio-format", "mp3", "--audio-quality", "192K",
               "--match-filter", "duration < 900", "-o", f"{d}/theme.%(ext)s", url]
        r = subprocess.run(cmd, timeout=900, capture_output=True, text=True)
        f = os.path.join(d, "theme.mp3")
        if r.returncode == 0 and os.path.isfile(f) and os.path.getsize(f) > 10000:
            place(f, dest)
            return True, ""
        errs = [l for l in (r.stderr or "").splitlines() if "ERROR" in l] or (r.stderr or "").strip().splitlines()
        why = (errs[-1] if errs else f"yt-dlp Exit {r.returncode}").replace("ERROR: ", "")
        if r.returncode == 0:
            why = "keine passende Tonspur (evtl. länger als 15 Min.)"
        return False, why[:200]


LOUD = CONF.get("loudness")          # Ziel in LUFS oder None
MAX_NORM_PER_RUN = 100


def normalize(path):
    """Lautheit per ffmpeg loudnorm angleichen (EBU R128), Datei an Ort und Stelle ersetzen."""
    with tempfile.TemporaryDirectory(dir="/state") as d:
        out = os.path.join(d, "n.mp3")
        r = subprocess.run(["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", path,
                            "-af", f"loudnorm=I={LOUD}:TP=-1.5:LRA=11", "-ar", "44100",
                            "-c:a", "libmp3lame", "-b:a", "192k", out], capture_output=True, text=True, timeout=300)
        if r.returncode != 0 or not os.path.isfile(out) or os.path.getsize(out) < 10000:
            raise RuntimeError("ffmpeg: " + (r.stderr.strip().splitlines() or ["?"])[-1][:150])
        place(out, path)


def has_theme(path):
    return any(os.path.exists(os.path.join(path, n)) for n in EXISTING)


def run_once():
    st, yt = load_state(), 0
    items = []
    if CONF.get("series"):
        try:
            for s in jget(CONF["sonarr"] + "/api/v3/series", CONF["sonarr_key"]):
                items.append(("tv", s.get("title"), s.get("path"), s.get("tvdbId"), s.get("tmdbId")))
        except Exception as e:
            log("Sonarr nicht erreichbar:", e)
    if CONF.get("movies"):
        try:
            for m in jget(CONF["radarr"] + "/api/v3/movie", CONF["radarr_key"]):
                if m.get("hasFile"):
                    items.append(("movie", m.get("title"), m.get("path"), None, m.get("tmdbId")))
        except Exception as e:
            log("Radarr nicht erreichbar:", e)
    new, missing, present, missing_list, normed = 0, 0, 0, [], 0
    for kind, title, path, tvdb, tmdb in items:
        if not path or not os.path.isdir(path):
            missing += 1; missing_list.append({"title": title, "path": path}); continue
        key = f"{kind}:{tvdb or tmdb}"
        if has_theme(path):
            present += 1
            # nur selbst geladene Themes (Stand "ok") einmalig angleichen
            e, f = st.get(key), os.path.join(path, "theme.mp3")
            if (LOUD is not None and e and e.get("s") == "ok" and e.get("ln") != LOUD
                    and os.path.isfile(f) and normed < MAX_NORM_PER_RUN):
                try:
                    normalize(f); e["ln"] = LOUD; normed += 1; save_state(st)
                except Exception as ex:
                    log(f"Lautheit {title}: {ex}"); e["ln"] = LOUD; save_state(st)
            continue
        if not due(st.get(key)):
            continue
        dest, res, why = os.path.join(path, "theme.mp3"), "none", ""
        try:
            if kind == "tv" and tvdb and plex_theme(tvdb, dest):
                res = "ok"; src = "Plex"
            else:
                url = themerr_url("tv_shows" if kind == "tv" else "movies", tmdb) if tmdb else None
                if url and yt < MAX_YT_PER_RUN:
                    yt += 1; src = "ThemerrDB"
                    ok, why = youtube(url, dest)
                    res = "ok" if ok else "error"
                    time.sleep(3)
                elif url:
                    continue                    # Limit erreicht – nächster Lauf
        except Exception as e:
            res, why = "error", str(e)[:200]
        st[key] = {"s": res, "t": time.time(), "title": title}
        if why:
            st[key]["why"] = why
        if res == "ok" and LOUD is not None:
            try:
                normalize(dest); st[key]["ln"] = LOUD
            except Exception as ex:
                log(f"Lautheit {title}: {ex}")
        if res == "ok":
            new += 1; log(f"♪ {title} ({src})")
        elif res == "error":
            log(f"✘ {title}: {why}")
        save_state(st)
    vals = [e for k, e in st.items() if k != "_v"]
    summ = {"t": time.time(), "new": new, "present": present, "missing": missing,
            "none": sum(1 for e in vals if e["s"] == "none"), "error": sum(1 for e in vals if e["s"] == "error"),
            "errors": [{"title": e.get("title"), "why": e.get("why", "")} for e in vals if e["s"] == "error"][:30],
            "nones": sorted(e.get("title") or "?" for e in vals if e["s"] == "none")[:100],
            "missing_list": missing_list[:30]}
    for m in missing_list[:10]:
        log(f"Ordner fehlt: {m['title']} ({m['path']})")
    if normed:
        log(f"Lautheit angeglichen: {normed} vorhandene Themes ({LOUD} LUFS)")
    tmp = "/state/summary.json.tmp"; json.dump(summ, open(tmp, "w")); os.replace(tmp, "/state/summary.json")
    log(f"Lauf fertig: {new} neu · {present} vorhanden · {summ['none']} ohne Theme · "
        f"{summ['error']} Fehler · {missing} Ordner fehlen")


def update_ytdlp():
    subprocess.run(["pip", "install", "-q", "-U", "--root-user-action=ignore", "yt-dlp[default]"], timeout=600)


last_pip = 0
while True:
    if time.time() - last_pip > 86400:
        try:
            update_ytdlp()
        except Exception as e:
            log("yt-dlp-Update fehlgeschlagen:", e)
        last_pip = time.time()
    try:
        run_once()
    except Exception as e:
        log("Lauf abgebrochen:", e)
    time.sleep(CONF.get("interval", 3600))
PYTHEMES
  jq -n --arg ra "http://$SERVER_IP:$P_RADARR" --arg rk "$KEY_RADARR" \
        --arg sa "http://$SERVER_IP:$P_SONARR" --arg sk "$KEY_SONARR" \
        --argjson pu "$PUID" --argjson pg "$PGID" \
        --argjson se "$([[ $THEME_SERIES == true ]] && echo true || echo false)" \
        --argjson mo "$([[ $THEME_MOVIES == true ]] && echo true || echo false)" \
        --argjson ln "$([[ $THEME_LOUDNESS =~ ^-?[0-9]+(\.[0-9]+)?$ ]] && echo "$THEME_LOUDNESS" || echo null)" \
     '{radarr:$ra, radarr_key:$rk, sonarr:$sa, sonarr_key:$sk, puid:$pu, pgid:$pg,
       series:$se, movies:$mo, loudness:$ln, interval:3600}' > "$THEMES_APP/themes.json.tmp" \
     && chmod 600 "$THEMES_APP/themes.json.tmp" && mv -f "$THEMES_APP/themes.json.tmp" "$THEMES_APP/themes.json"
  _tsig=$(cat "$THEMES_APP/themes.py" "$THEMES_APP/themes.json" | md5sum | cut -c1-12)
  run_ct mediastack-themes "" "$ICON/python.png" -- \
    -e "THEMES_SIG=$_tsig" -e "TZ=$TZ" \
    -v "$THEMES_APP:/app:ro" -v "$THEMES_STATE:/state" -v "$DATA/media:/data/media" \
    "$IMG_AGENT" sh -c 'apk add --no-cache -q ffmpeg && (apk add --no-cache -q deno 2>/dev/null || true) && exec python3 -u /app/themes.py'
  log "  Serien: ${THEME_SERIES} · Filme: ${THEME_MOVIES} · Log: docker logs mediastack-themes"
elif exists mediastack-themes; then
  remove_ct mediastack-themes
fi

# ------------------------------ 9b2. Theme-Videos -----------------------------
BACKDROPS_APP="$STATE_DIR/backdrops-app"
if [[ $THEME_VIDEOS == true ]]; then
  log "Theme-Videos"
  mkdir -p "$BACKDROPS_APP" "$THEMES_STATE"; chmod 700 "$BACKDROPS_APP"
  cat > "$BACKDROPS_APP/backdrops.py" <<'PYBACKDROPS'
#!/usr/bin/env python3
# mediastack-backdrops: kurze Hintergrund-Videos (backdrops/theme.mp4) aus dem eigenen Film bzw. der
# ersten Folge einer Serie. Emby/Jellyfin spielen sie auf der Detailseite ab.
# Leise: nachts im Zeitfenster, ein Titel nach dem anderen, 1 CPU-Kern, GPU (VAAPI) zum Dekodieren wenn möglich,
# wartet, solange jemand im Mediaserver schaut.
import json, os, shutil, subprocess, tempfile, time, urllib.request

CONF = json.load(open(os.environ.get("BACKDROPS_CONF", "/app/backdrops.json")))
STATE, SUMMARY, RUN_NOW = "/state/backdrops.json", "/state/backdrops-summary.json", "/state/backdrops.run-now"
CLIPS = (0.15, 0.30, 0.45, 0.60)      # Positionen in der Laufzeit (Ende wegen Spoilern/Abspann nicht)
CLIP_LEN, FADE, WIDTH, MIN_LEN = 3.0, 0.5, 960, 120
RETRY_ERR, RETRY_NONE = 7 * 86400, 60 * 86400
PAUSE = 60
CLIP_TIMEOUT = 240            # liefert die Datei so lange nichts, ist sie gerade zu langsam (Usenet)
VIDEO_EXT = (".mkv", ".mp4", ".m4v", ".avi", ".mov", ".webm", ".ts")
DEV = "/dev/dri/renderD128"
MOUNT = os.environ.get("MOUNT_CT", "/mnt/nzbdav")
MOUNT_ERR = ("Socket not connected", "Transport endpoint is not connected", "Errno 107", "Errno 57")


def mount_ok():
    # Ein toter FUSE-Mount ist kein Fehler des Titels: dann den Lauf anhalten statt Titel zu sperren
    try:
        return "completed-symlinks" in os.listdir(MOUNT)
    except OSError:
        return False


def log(*a):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), *a, flush=True)


def jget(url, headers=None):
    h = {"User-Agent": "mediastack-backdrops/1.0"}
    h.update(headers or {})
    with urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=30) as r:
        return json.load(r)


def arr(app, path):
    return jget(CONF[app] + "/api/v3" + path, {"X-Api-Key": CONF[app + "_key"]})


def load_state():
    try:
        st = json.load(open(STATE))
    except (OSError, ValueError):
        return {}
    # Titel, die nur am toten Mount scheiterten, sofort wieder freigeben
    bad = [k for k, e in st.items() if e.get("s") == "error" and any(m in e.get("why", "") for m in MOUNT_ERR)]
    for k in bad:
        st.pop(k, None)
    if bad:
        log(f"{len(bad)} Titel nach Mount-Ausfall wieder freigegeben")
        save_json(STATE, st)
    return st


def save_json(path, data):
    tmp = path + ".tmp"
    json.dump(data, open(tmp, "w"), indent=1)
    os.replace(tmp, path)


# ---- Zeitfenster ------------------------------------------------------------------
def _mins(hm):
    h, m = hm.split(":")
    return int(h) * 60 + int(m)


def night_id():
    """Datum, an dem das aktuelle Zeitfenster begann (Fenster über Mitternacht zählt zum Vortag)."""
    a, b = (_mins(x) for x in CONF["window"].split("-"))
    t = time.localtime(); now = t.tm_hour * 60 + t.tm_min
    back = 86400 if a > b and now < b else 0
    return time.strftime("%Y-%m-%d", time.localtime(time.time() - back))


def in_window():
    a, b = (_mins(x) for x in CONF["window"].split("-"))
    t = time.localtime(); now = t.tm_hour * 60 + t.tm_min
    return a <= now < b if a < b else (now >= a or now < b)


# ---- läuft gerade ein Stream? ---------------------------------------------------------
def streaming():
    ms = CONF.get("mediaserver")
    if not ms or not ms.get("key"):
        return False
    try:
        if ms["type"] == "emby":
            s = jget(ms["url"] + "/emby/Sessions", {"X-Emby-Token": ms["key"]})
        else:
            s = jget(ms["url"] + "/Sessions?activeWithinSeconds=120",
                     {"Authorization": f'MediaBrowser Token="{ms["key"]}"'})
        return any(x.get("NowPlayingItem") and (x.get("NowPlayingItem", {}).get("MediaType") or "Video") != "Audio"
                   for x in s)
    except Exception:
        return False          # im Zweifel nicht blockieren


def refresh_library():
    ms = CONF.get("mediaserver")
    if not ms or not ms.get("key"):
        return
    try:
        if ms["type"] == "emby":
            req = urllib.request.Request(ms["url"] + "/emby/Library/Refresh", method="POST",
                                         headers={"X-Emby-Token": ms["key"]})
        else:
            req = urllib.request.Request(ms["url"] + "/Library/Refresh", method="POST",
                                         headers={"Authorization": f'MediaBrowser Token="{ms["key"]}"'})
        urllib.request.urlopen(req, timeout=30).close()
        log("Bibliothek wird aktualisiert")
    except Exception as e:
        log("Bibliothek aktualisieren fehlgeschlagen:", e)


# ---- Titel sammeln (neueste zuerst) ------------------------------------------------------
def items():
    out = []
    if CONF.get("movies"):
        try:
            for m in arr("radarr", "/movie"):
                f = m.get("movieFile") or {}
                if m.get("hasFile") and f.get("path") and m.get("path"):
                    out.append({"key": f"movie:{m.get('tmdbId')}", "title": m.get("title"), "dir": m["path"],
                                "file": f["path"], "added": f.get("dateAdded") or m.get("added") or ""})
        except Exception as e:
            log("Radarr nicht erreichbar:", e)
    if CONF.get("series"):
        try:
            for s in arr("sonarr", "/series"):
                if (s.get("statistics") or {}).get("episodeFileCount", 0) and s.get("path"):
                    out.append({"key": f"tv:{s.get('tvdbId')}", "title": s.get("title"), "dir": s["path"],
                                "series_id": s["id"], "added": s.get("added") or ""})
        except Exception as e:
            log("Sonarr nicht erreichbar:", e)
    out.sort(key=lambda x: x["added"], reverse=True)
    return out


def first_episode(series_id):
    """Datei der ersten vorhandenen regulären Folge (S01E01 bevorzugt, keine Specials)."""
    eps = [e for e in arr("sonarr", f"/episode?seriesId={series_id}") if e.get("hasFile") and e.get("episodeFileId")]
    eps.sort(key=lambda e: (e.get("seasonNumber", 0) == 0, e.get("seasonNumber", 0), e.get("episodeNumber", 0)))
    if not eps:
        return None
    return arr("sonarr", f"/episodefile/{eps[0]['episodeFileId']}").get("path")


def has_backdrop(d):
    bd = os.path.join(d, "backdrops")
    try:
        return any(n.lower().endswith(VIDEO_EXT) for n in os.listdir(bd))
    except OSError:
        return False


# ---- ffmpeg ---------------------------------------------------------------------------
def run(cmd, timeout=900):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, preexec_fn=lambda: os.nice(19))
    if r.returncode != 0:
        raise RuntimeError((r.stderr.strip().splitlines() or [f"Exit {r.returncode}"])[-1][:200])
    return r.stdout


def probe(path):
    j = json.loads(run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                        "stream=width,height,color_transfer,pix_fmt:format=duration", "-of", "json", path], 300))
    s = (j.get("streams") or [{}])[0]
    return {"dur": float(j.get("format", {}).get("duration") or 0), "w": s.get("width") or 0, "h": s.get("height") or 0,
            "trc": s.get("color_transfer") or "", "ten": "10" in (s.get("pix_fmt") or "")}


def filters_available():
    try:
        out = run(["ffmpeg", "-hide_banner", "-filters"], 60)
        return {"zscale": " zscale " in out, "xfade": " xfade " in out}
    except Exception:
        return {"zscale": False, "xfade": False}


def vaapi_ok():
    if not os.path.exists(DEV):
        return False
    try:
        run(["ffmpeg", "-hide_banner", "-v", "error", "-init_hw_device", f"vaapi=va:{DEV}",
             "-f", "lavfi", "-i", "nullsrc=s=64x64:d=0.1", "-f", "null", "-"], 60)
        return True
    except Exception:
        return False


FILT, GPU = {}, False


def clip(src, info, t, out, gpu):
    h = max(2, round(WIDTH * info["h"] / info["w"] / 2) * 2) if info["w"] else 540
    hdr = info["trc"] in ("smpte2084", "arib-std-b67")
    tone = ""
    if hdr and FILT.get("zscale"):
        tone = (f",zscale=tin={info['trc']}:min=bt2020nc:pin=bt2020:rin=tv:t=linear:npl=100,format=gbrpf32le,"
                "zscale=p=bt709,tonemap=tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv")
    tail = f"{tone},fps=24,format=yuv420p,setsar=1"
    base = ["ffmpeg", "-nostdin", "-hide_banner", "-v", "error", "-y", "-threads", "1", "-filter_threads", "1"]
    if gpu:
        fmt = "p010" if info["ten"] else "nv12"
        cmd = base + ["-hwaccel", "vaapi", "-hwaccel_device", DEV, "-hwaccel_output_format", "vaapi",
                      "-ss", f"{t:.2f}", "-t", f"{CLIP_LEN}", "-i", src, "-an", "-sn", "-dn",
                      "-vf", f"scale_vaapi=w={WIDTH}:h={h}:format={fmt},hwdownload,format={fmt}{'le' if fmt == 'p010' else ''}{tail}"]
    else:
        cmd = base + ["-ss", f"{t:.2f}", "-t", f"{CLIP_LEN}", "-i", src, "-an", "-sn", "-dn",
                      "-vf", f"scale={WIDTH}:{h}:flags=bilinear{tail}"]
    run(cmd + ["-c:v", "libx264", "-preset", "veryfast", "-crf", "20", "-x264-params", "threads=1", out], CLIP_TIMEOUT)


def make_backdrop(src, dest_dir):
    info = probe(src)
    if info["dur"] < MIN_LEN:
        return "none", "zu kurz"
    with tempfile.TemporaryDirectory(dir="/state") as d:
        parts, gpu_used, slow = [], False, 0
        for i, p in enumerate(CLIPS):
            out = os.path.join(d, f"c{i}.mp4")
            t0, err = time.time(), None
            for gpu in ((True, False) if GPU else (False,)):
                try:
                    clip(src, info, info["dur"] * p, out, gpu)
                    if os.path.getsize(out) > 2000:
                        parts.append(out); gpu_used |= gpu
                    err = None
                    break
                except subprocess.TimeoutExpired:
                    err = f"nach {CLIP_TIMEOUT} s keine Daten"; slow += 1
                    break                      # liegt an der Datei, nicht an der GPU – nicht mit CPU wiederholen
                except Exception as e:
                    err = e
            log(f"  Ausschnitt {i + 1}/{len(CLIPS)}: " + (f"fehlgeschlagen: {err}" if err else f"{int(time.time() - t0)} s"))
            if slow >= 2:
                return "error", "Datei liefert zu langsam (Usenet/InfiniDysk) – nächster Versuch in 7 Tagen"
        if len(parts) < 2:
            return "error", "keine Ausschnitte (Datei nicht lesbar?)"
        durs = [float(run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", f], 60))
                for f in parts]
        final = os.path.join(d, "theme.mp4")
        inp = sum((["-i", f] for f in parts), [])
        if FILT.get("xfade"):
            chain, prev, off = [], "[0:v]", 0.0
            for i in range(1, len(parts)):
                off += durs[i - 1] - FADE
                chain.append(f"{prev}[{i}:v]xfade=transition=fade:duration={FADE}:offset={off:.2f}[x{i}]")
                prev = f"[x{i}]"
            total = sum(durs) - FADE * (len(parts) - 1)
            chain.append(f"{prev}fade=t=in:d={FADE},fade=t=out:st={total - FADE:.2f}:d={FADE},format=yuv420p[v]")
        else:
            chain = ["".join(f"[{i}:v]" for i in range(len(parts))) + f"concat=n={len(parts)}:v=1:a=0,format=yuv420p[v]"]
        run(["ffmpeg", "-nostdin", "-hide_banner", "-v", "error", "-y", "-threads", "1", "-filter_threads", "1"] + inp +
            ["-filter_complex", ";".join(chain), "-map", "[v]", "-an", "-c:v", "libx264", "-preset", "veryfast",
             "-crf", "26", "-x264-params", "threads=1", "-movflags", "+faststart", final])
        bd = os.path.join(dest_dir, "backdrops")
        os.makedirs(bd, exist_ok=True)
        part = os.path.join(bd, ".theme.mp4.part")
        shutil.copyfile(final, part); os.chmod(part, 0o644)
        for p in (bd, part):
            try:
                os.chown(p, CONF["puid"], CONF["pgid"])
            except OSError:
                pass
        os.replace(part, os.path.join(bd, "theme.mp4"))
        return "ok", "GPU" if gpu_used else "CPU"


# ---- Ablauf -------------------------------------------------------------------------------
def due(e):
    if not e or e["s"] == "ok":
        return not e
    return time.time() - e["t"] > (RETRY_NONE if e["s"] == "none" else RETRY_ERR)


def write_summary(st, total, present, last=None):
    vals = list(st.values())
    old = {}
    try:
        old = json.load(open(SUMMARY))
    except (OSError, ValueError):
        pass
    summ = {"t": time.time(), "total": total, "present": present,
            "none": sum(1 for e in vals if e["s"] == "none"), "error": sum(1 for e in vals if e["s"] == "error"),
            "errors": [{"title": e.get("title"), "why": e.get("why", "")} for e in vals if e["s"] == "error"][:30],
            "gpu": GPU, "window": CONF["window"], "per_night": CONF["per_night"],
            "last_run": last or old.get("last_run")}
    save_json(SUMMARY, summ)


def scan(st):
    todo, present, total = [], 0, 0
    for it in items():
        if not os.path.isdir(it["dir"]):
            continue
        total += 1
        if has_backdrop(it["dir"]):
            present += 1
        elif due(st.get(it["key"])):
            todo.append(it)
    return todo, present, total


def night(st, forced):
    todo, present, total = scan(st)
    log(f"{'Manueller' if forced else 'Nächtlicher'} Lauf: {len(todo)} offen, {present} von {total} haben ein Video")
    done = new = 0
    for it in todo:
        if done >= CONF["per_night"] or (not forced and not in_window()):
            break
        waited = False
        while streaming():                     # niemanden beim Schauen stören
            if not waited:
                log("Warte – im Mediaserver läuft gerade ein Video"); waited = True
            if not forced and not in_window():
                break
            time.sleep(60)
        if not forced and not in_window():
            break
        if not mount_ok():
            log(f"Mount {MOUNT} nicht erreichbar – Lauf angehalten (der Watchdog startet den Container neu)")
            break
        t0 = time.time()
        log(f"Bearbeite {it['title']} …")
        try:
            src = it.get("file") or first_episode(it["series_id"])
            if not src:
                res, why = "none", "keine Folge vorhanden"
            else:
                res, why = make_backdrop(src, it["dir"])
        except Exception as e:
            res, why = "error", str(e)[:200]
        if res == "error" and (any(m in why for m in MOUNT_ERR) or not mount_ok()):
            log(f"Mount {MOUNT} ausgefallen bei {it['title']} – Lauf angehalten, Titel bleibt offen")
            break
        st[it["key"]] = {"s": res, "t": time.time(), "title": it["title"]}
        if res == "ok":
            new += 1; present += 1
            log(f"▶ {it['title']} ({why}, {int(time.time() - t0)} s)")
        else:
            st[it["key"]]["why"] = why
            log(f"✘ {it['title']}: {why}")
        save_json(STATE, st)
        done += 1
        write_summary(st, total, present)
        time.sleep(PAUSE)
    write_summary(st, total, present, {"t": time.time(), "new": new, "open": max(0, len(todo) - done)})
    log(f"Lauf fertig: {new} neu · {present} von {total} haben ein Video · {max(0, len(todo) - done)} offen")
    if new:
        refresh_library()


def main():
    global FILT, GPU
    os.nice(19)
    FILT, GPU = filters_available(), vaapi_ok()
    log(f"Start · Zeitfenster {CONF['window']} · max. {CONF['per_night']} pro Nacht · "
        f"{'GPU (VAAPI)' if GPU else 'nur CPU'} · Tonemapping {'ja' if FILT.get('zscale') else 'nein'}")
    st, last_night = load_state(), None
    try:
        _, present, total = scan(st); write_summary(st, total, present)
    except Exception as e:
        log("Erster Überblick fehlgeschlagen:", e)
    while True:
        forced = os.path.exists(RUN_NOW)
        today = night_id()
        if forced or (in_window() and last_night != today):
            if forced:
                os.remove(RUN_NOW)
            else:
                last_night = today
            try:
                night(st, forced)
            except Exception as e:
                log("Lauf abgebrochen:", e)
        time.sleep(30)


if __name__ == "__main__":
    main()
PYBACKDROPS
  [[ $THEME_VIDEOS_WINDOW =~ ^([01][0-9]|2[0-3]):[0-5][0-9]-([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || THEME_VIDEOS_WINDOW="02:00-05:30"
  [[ $THEME_VIDEOS_PER_NIGHT =~ ^[0-9]{1,3}$ && $THEME_VIDEOS_PER_NIGHT -gt 0 ]] || THEME_VIDEOS_PER_NIGHT=20
  jq -n --arg ra "http://$SERVER_IP:$P_RADARR" --arg rk "$KEY_RADARR" \
        --arg sa "http://$SERVER_IP:$P_SONARR" --arg sk "$KEY_SONARR" \
        --arg mu "http://$SERVER_IP:$P_JELLYFIN" --arg mt "$MS_CT" --arg mk "${JF_KEY:-}" \
        --argjson pu "$PUID" --argjson pg "$PGID" --arg w "$THEME_VIDEOS_WINDOW" --argjson n "$THEME_VIDEOS_PER_NIGHT" \
     '{radarr:$ra, radarr_key:$rk, sonarr:$sa, sonarr_key:$sk, puid:$pu, pgid:$pg, movies:true, series:true,
       window:$w, per_night:$n, mediaserver:{url:$mu, type:$mt, key:$mk}}' > "$BACKDROPS_APP/backdrops.json.tmp" \
     && chmod 600 "$BACKDROPS_APP/backdrops.json.tmp" && mv -f "$BACKDROPS_APP/backdrops.json.tmp" "$BACKDROPS_APP/backdrops.json"
  _bsig=$(cat "$BACKDROPS_APP/backdrops.py" "$BACKDROPS_APP/backdrops.json" | md5sum | cut -c1-12)
  _bhw=(); [[ -e /dev/dri/renderD128 ]] && _bhw=(--device /dev/dri)   # Intel/AMD: Dekodieren per VAAPI
  run_ct mediastack-backdrops "" "$ICON/python.png" -- \
    -e "BACKDROPS_SIG=$_bsig" -e "TZ=$TZ" -e "MOUNT_CT=$MOUNT_CT" --cpus 1 --cpu-shares 128 "${_bhw[@]}" \
    -v "$BACKDROPS_APP:/app:ro" -v "$THEMES_STATE:/state" -v "$DATA/media:/data/media" \
    -v "$MOUNT_HOST:$MOUNT_CT:ro,rslave" \
    "$IMG_AGENT" sh -c 'apk add --no-cache -q ffmpeg && (apk add --no-cache -q intel-media-driver mesa-va-gallium 2>/dev/null || true) && exec python3 -u /app/backdrops.py'
  log "  nachts $THEME_VIDEOS_WINDOW, max. $THEME_VIDEOS_PER_NIGHT Titel · $([[ ${#_bhw[@]} -gt 0 ]] && echo "GPU (VAAPI) wenn möglich" || echo "nur CPU") · Log: docker logs mediastack-backdrops"
elif exists mediastack-backdrops; then
  remove_ct mediastack-backdrops
fi

# ------------------------------ 9b2. Newznab-Proxy ---------------------------
NP_APP="$STATE_DIR/newznab-proxy"
if [[ $NEWZNAB_PROXY_ENABLED == true ]]; then
  log "Newznab-Proxy"
  mkdir -p "$APPDATA/newznab-proxy" "$NP_APP"
  chown "$PUID:$PGID" "$APPDATA/newznab-proxy" "$NP_APP"; chmod 700 "$NP_APP"
  # Programm: aus dem Repo-Ordner neben dem Script, sonst von GitHub. Ohne Netz läuft die alte Fassung weiter.
  if [[ -f $SCRIPT_DIR/newznab-proxy/proxy.py ]]; then cp -f "$SCRIPT_DIR/newznab-proxy/proxy.py" "$NP_APP/proxy.py.new"
  else gh_fetch newznab-proxy/proxy.py "$NP_APP/proxy.py.new" || true; fi
  if grep -q 'serve_forever' "$NP_APP/proxy.py.new" 2>/dev/null; then mv -f "$NP_APP/proxy.py.new" "$NP_APP/proxy.py"
  else rm -f "$NP_APP/proxy.py.new"; warn "  proxy.py konnte nicht geladen werden"; fi
  if [[ -f $NP_APP/proxy.py ]]; then
    [[ -n ${NEWZNAB_PROXY_API_KEY:-} ]] || { NEWZNAB_PROXY_API_KEY=$(genkey); save_secret NEWZNAB_PROXY_API_KEY "$NEWZNAB_PROXY_API_KEY" || true; }
    # Zugangsdaten als Dateien, damit sie nicht in "docker inspect" stehen
    ( umask 077
      printf '%s' "$ADMIN_PASS" > "$NP_APP/admin_pass"
      printf '%s' "$NEWZNAB_PROXY_API_KEY" > "$NP_APP/api_key"
      printf '%s' "$KEY_PROWLARR" > "$NP_APP/prowlarr_key" )
    chown "$PUID:$PGID" "$NP_APP"/*
    _npsig=$(cat "$NP_APP"/{proxy.py,admin_pass,api_key,prowlarr_key} | md5sum | cut -c1-12)
    run_ct newznab-proxy $P_NEWZNAB_PROXY "$ICON/python.png" -- \
      --user "$PUID:$PGID" -e "APP_SIG=$_npsig" -e "ADMIN_USER=$ADMIN_USER" -e ADMIN_PASS_FILE=/app/admin_pass \
      -e PROXY_API_KEY_FILE=/app/api_key -e PROWLARR_API_KEY_FILE=/app/prowlarr_key \
      -e "PROWLARR_URL=http://$SERVER_IP:$P_PROWLARR" -e "PUBLIC_URL=http://$SERVER_IP:$P_NEWZNAB_PROXY" \
      -p "$P_NEWZNAB_PROXY:5077" -v "$NP_APP:/app:ro" -v "$APPDATA/newznab-proxy:/data" \
      "$IMG_AGENT" python3 -u /app/proxy.py
    wait_http "http://127.0.0.1:$P_NEWZNAB_PROXY/ping" || warn "  Newznab-Proxy antwortet nicht – docker logs newznab-proxy"
    log "  Indexer eintragen: http://$SERVER_IP:$P_NEWZNAB_PROXY (Login $ADMIN_USER)"
  fi
elif exists newznab-proxy; then
  remove_ct newznab-proxy
fi

# ------------------------------ 9b3. Such-Wrapper ---------------------------
# Wrapper zwischen den Arrs und Prowlarr. Jede App bekommt in Prowlarr eine eigene Wrapper-Adresse
# (…/radarr, …/sonarr, …): Prowlarr trägt sie bei der Synchronisierung in die Indexer der App ein.
ws_prowlarr_url() {  # baseUrl-der-app ziel-url [force] – App in Prowlarr umstellen, Indexer neu synchronisieren
  local apps id cur body
  apps=$(arr "$KEY_PROWLARR" GET "$PR/api/v1/applications") || return 1
  id=$(jq -r --arg u "$1" '[.[] | select(any(.fields[]?; .name=="baseUrl" and .value==$u))][0].id // empty' <<<"$apps")
  [[ -n $id ]] || return 0
  cur=$(jq -r --argjson i "$id" '.[] | select(.id==$i) | .fields[] | select(.name=="prowlarrUrl") | .value' <<<"$apps")
  if [[ $cur != "$2" ]]; then
    body=$(jq -c --argjson i "$id" --arg u "$2" '.[] | select(.id==$i) | .fields |= map(if .name=="prowlarrUrl" then .value=$u else . end)' <<<"$apps")
    arr "$KEY_PROWLARR" PUT "$PR/api/v1/applications/$id?forceSave=true" "$body" >/dev/null || return 1
  elif [[ ${3:-} != force ]]; then
    return 0
  fi
  WS_SYNC=1
  log "  Prowlarr: $(jq -r --argjson i "$id" '.[] | select(.id==$i) | .name' <<<"$apps") sucht über $2"
}
ws_apps() {  # "Name|baseUrl" der eingeschalteten Apps
  echo "Radarr|$RA"; echo "Sonarr|$SO"
  [[ $WHISPARR_ENABLED == true ]] && echo "Whisparr|$WH"
  [[ $LIDARR_ENABLED == true ]] && echo "Lidarr|$LI"
  return 0
}
WS_APP="$STATE_DIR/search"; WS_SYNC=0
# Umzug von der alten Whisparr-Suche (bis 4.20): Lernstand übernehmen, alten Container entfernen
if exists whisparr-search && managed_ct whisparr-search; then
  remove_ct whisparr-search && log "whisparr-search ersetzt durch den Such-Wrapper"
fi
if [[ -d $APPDATA/whisparr-search && ! -d $APPDATA/mediastack-search ]]; then
  mv "$APPDATA/whisparr-search" "$APPDATA/mediastack-search"
fi
if [[ $SEARCH_WRAPPER == true ]]; then
  log "Such-Wrapper"
  mkdir -p "$APPDATA/mediastack-search" "$WS_APP"
  chown "$PUID:$PGID" "$APPDATA/mediastack-search" "$WS_APP"; chmod 700 "$WS_APP"
  if [[ -f $SCRIPT_DIR/search/search.py ]]; then cp -f "$SCRIPT_DIR/search/search.py" "$WS_APP/search.py.new"
  else gh_fetch search/search.py "$WS_APP/search.py.new" || true; fi
  if grep -q 'serve_forever' "$WS_APP/search.py.new" 2>/dev/null; then mv -f "$WS_APP/search.py.new" "$WS_APP/search.py"
  else rm -f "$WS_APP/search.py.new"; warn "  search.py konnte nicht geladen werden"; fi
  if [[ -f $WS_APP/search.py ]]; then
    _seerr_key=$(jq -r '.main.apiKey // empty' "$APPDATA/seerr/settings.json" 2>/dev/null || true)
    ( umask 077
      printf '%s' "$ADMIN_PASS" > "$WS_APP/admin_pass"
      printf '%s' "$KEY_RADARR" > "$WS_APP/radarr_key"
      printf '%s' "$KEY_SONARR" > "$WS_APP/sonarr_key"
      printf '%s' "${KEY_WHISPARR:-}" > "$WS_APP/whisparr_key"
      printf '%s' "${KEY_LIDARR:-}" > "$WS_APP/lidarr_key"
      printf '%s' "$_seerr_key" > "$WS_APP/seerr_key"
      printf '%s' "$KEY_PROWLARR" > "$WS_APP/prowlarr_key" )
    chown "$PUID:$PGID" "$WS_APP"/*
    _wssig=$(cat "$WS_APP"/{search.py,admin_pass,radarr_key,sonarr_key,whisparr_key,lidarr_key,seerr_key,prowlarr_key} | md5sum | cut -c1-12)
    _wsenv=(-e "PROWLARR_URL=$PR" -e "RADARR_URL=$RA" -e "SONARR_URL=$SO" -e "SEERR_URL=http://$SERVER_IP:$P_SEERR"
            -e RADARR_KEY_FILE=/app/radarr_key -e SONARR_KEY_FILE=/app/sonarr_key -e SEERR_KEY_FILE=/app/seerr_key
            -e PROWLARR_KEY_FILE=/app/prowlarr_key
            -e "SEARCH_TIERS=$SEARCH_TIERS")
    [[ $WHISPARR_ENABLED == true ]] && _wsenv+=(-e "WHISPARR_URL=$WH" -e WHISPARR_KEY_FILE=/app/whisparr_key) || _wsenv+=(-e "WHISPARR_URL=")
    [[ $LIDARR_ENABLED == true ]] && _wsenv+=(-e "LIDARR_URL=$LI" -e LIDARR_KEY_FILE=/app/lidarr_key)
    run_ct mediastack-search $P_WHISPARR_SEARCH "$ICON/prowlarr.png" -- \
      --user "$PUID:$PGID" -e "APP_SIG=$_wssig" -e "TZ=$TZ" -e "ADMIN_USER=$ADMIN_USER" -e ADMIN_PASS_FILE=/app/admin_pass \
      "${_wsenv[@]}" -e DATA_DIR=/data \
      -p "$P_WHISPARR_SEARCH:8080" -v "$WS_APP:/app:ro" -v "$APPDATA/mediastack-search:/data" \
      "$IMG_AGENT" python3 -u /app/search.py
    if wait_http "http://127.0.0.1:$P_WHISPARR_SEARCH/ping"; then
      while IFS='|' read -r _n _u; do
        ws_prowlarr_url "$_u" "$WS_URL/${_n,,}" || warn "  Prowlarr-Eintrag für $_n nicht umgestellt"
      done < <(ws_apps)
      _tiers=$(tr ';' '\n' <<<"$SEARCH_TIERS" | grep -c '=1$' || true)
      log "  Stufen: $([[ $_tiers -gt 0 ]] && echo "$_tiers Indexer auf Stufe 1, RSS nur dort" || echo "aus (kein Indexer auf Stufe 1)")"
      log "  Status: http://$SERVER_IP:$P_WHISPARR_SEARCH (Login $ADMIN_USER)"
    else
      warn "  Such-Wrapper antwortet nicht – docker logs mediastack-search"
      while IFS='|' read -r _n _u; do ws_prowlarr_url "$_u" "$PR" force || true; done < <(ws_apps)   # lieber direkt suchen
    fi
  fi
elif exists mediastack-search; then
  # erst die Apps wieder direkt an Prowlarr hängen (immer neu synchronisieren), dann den Wrapper entfernen
  while IFS='|' read -r _n _u; do ws_prowlarr_url "$_u" "$PR" force || warn "  Prowlarr-Eintrag für $_n nicht zurückgestellt"; done < <(ws_apps)
fi
if ((WS_SYNC)); then
  arr "$KEY_PROWLARR" POST "$PR/api/v1/command" '{"name":"ApplicationIndexerSync"}' >/dev/null || true
  [[ $SEARCH_WRAPPER == true ]] || sleep 10            # Sync abwarten, bevor der Wrapper verschwindet
fi
[[ $SEARCH_WRAPPER == true ]] || { exists mediastack-search && remove_ct mediastack-search; }

# ------------------------------ 9c. NZBHydra2 --------------------------------
if [[ $NZBHYDRA_ENABLED == true ]]; then
  log "NZBHydra2"
  mkdir -p "$APPDATA/nzbhydra2"; chown "$PUID:$PGID" "$APPDATA/nzbhydra2"
  [[ -n ${NZBHYDRA_API_KEY:-} ]] || { NZBHYDRA_API_KEY=$(genkey); save_secret NZBHYDRA_API_KEY "$NZBHYDRA_API_KEY"; }
  write_hydra_edit
  if hy_prepare; then
    hy_run
    if hy_up $(( HY_TRIAL ? 600 : 300 )); then hy_ok      # Datenbank-Umstellung kann dauern
    elif (( HY_TRIAL )); then hy_rollback
    else warn "  NZBHydra2 antwortet nicht – docker logs nzbhydra2"; fi
  fi
elif exists nzbhydra2; then
  remove_ct nzbhydra2
fi

# ------------------------------ 9d. AIOStreams -------------------------------
AIO_URL=""
if [[ $AIOSTREAMS_ENABLED == true ]]; then
  log "AIOStreams"
  mkdir -p "$APPDATA/aiostreams"
  _s=${AIOSTREAMS_SECRET:-}
  (( ${#_s} == 64 )) || { AIOSTREAMS_SECRET=$(genkey)$(genkey); save_secret AIOSTREAMS_SECRET "$AIOSTREAMS_SECRET"; }
  AIO_URL=$(proxy_url aiostreams); [[ -n $AIO_URL ]] || AIO_URL="http://$SERVER_IP:$P_AIOSTREAMS"
  # nzbDAV-Zugang für alle Konfigurationen fest vorgeben (im UI versteckt)
  # nzbDAV-Zugang fest vorgeben (Feld-IDs laut AIOStreams: url, apiKey, username, password, aiostreamsAuth)
  _aio_creds="nzbdav.url=http://$SERVER_IP:$P_INFINIDYSK"
  [[ -n ${NZBDAV_API_KEY:-} ]] && _aio_creds+=$'\n'"nzbdav.apiKey=$NZBDAV_API_KEY"
  [[ -n ${WEBDAV_USER:-} ]]    && _aio_creds+=$'\n'"nzbdav.username=$WEBDAV_USER"
  [[ -n ${WEBDAV_PASS:-} ]]    && _aio_creds+=$'\n'"nzbdav.password=$WEBDAV_PASS"
  _aio_creds+=$'\n'"nzbdav.aiostreamsAuth=$ADMIN_USER:$ADMIN_PASS"
  [[ -n ${TORBOX_API_KEY:-} ]] && _aio_creds+=$'\n'"torbox.apiKey=$TORBOX_API_KEY"
  _aio_env=(-e "BASE_URL=$AIO_URL" -e "SECRET_KEY=$AIOSTREAMS_SECRET" -e "DATABASE_URI=sqlite://./data/db.sqlite"
            -e "AIOSTREAMS_AUTH=$ADMIN_USER:$ADMIN_PASS" -e "FORCED_SERVICE_CREDENTIALS=$_aio_creds"
            -e "DISABLED_STREAM_TYPES=p2p")   # kein Direkt-Streaming aus dem Schwarm über deine IP
  if [[ $NZBHYDRA_ENABLED == true ]]; then
    _aio_env+=(-e "BUILTIN_NZBHYDRA_URL=http://$SERVER_IP:$P_NZBHYDRA" -e "BUILTIN_NZBHYDRA_API_KEY=${NZBHYDRA_API_KEY:-}")
  fi
  run_ct aiostreams $P_AIOSTREAMS "$ICON/aiostreams.png" -- \
    -e "TZ=$TZ" "${_aio_env[@]}" -p $P_AIOSTREAMS:3000 -v "$APPDATA/aiostreams:/app/data" "$IMG_AIOSTREAMS"
  wait_http "http://127.0.0.1:$P_AIOSTREAMS/api/v1/status" || warn "  AIOStreams antwortet nicht – docker logs aiostreams"
  # Konfiguration per API anlegen (nzbDAV + optional NZBHydra2 + optional TorBox/TorrentsDB).
  # Bei Änderung der gewünschten Konfiguration (Signatur) neu anlegen – der alte Benutzer bleibt harmlos liegen.
  _tb=$([[ -n ${TORBOX_API_KEY:-} ]] && echo true || echo false)
  _cfg=$(jq -nc --argjson hy "$([[ $NZBHYDRA_ENABLED == true ]] && echo true || echo false)" --argjson tb "$_tb" '{
      formatter: {id: "gdrive"},
      preferredLanguages: ["German", "English"],
      excludedQualities: ["CAM", "SCR", "TS", "TC"],
      excludedVisualTags: ["3D"],
      sortCriteria: {global: ([
        "cached", "library", "language", "resolution", "quality", "streamExpressionScore", "regexPatterns",
        "streamType", "visualTag", "audioTag", "audioChannel", "encode", "subtitle", "size"]
        | map({key: ., direction: "desc"}))},
      services: ([{id: "nzbdav", enabled: true, credentials: {}}]
                 + (if $tb then [{id: "torbox", enabled: true, credentials: {}}] else [] end)),
      presets: ((if $hy then [{type: "nzbhydra", instanceId: "hydra", enabled: true,
                               options: {name: "NZBHydra2", services: ["nzbdav"], mediaTypes: [], timeout: 15000}}] else [] end)
                + (if $tb then [{type: "torrents-db", instanceId: "torrentsdb", enabled: true,
                               options: {name: "TorrentsDB", services: ["torbox"], mediaTypes: [], timeout: 15000,
                                         includeP2P: false, useMultipleInstances: false}}] else [] end))}')
  _sig=$(printf '%s' "$_cfg" | md5sum | cut -c1-12)
  if [[ -z ${AIOSTREAMS_UUID:-} || ${AIOSTREAMS_CFGSIG:-} != "$_sig" ]]; then
    _r=$(curl -s -m 30 -H 'Content-Type: application/json' -X POST \
           --data-binary "$(jq -nc --argjson c "$_cfg" --arg p "$ADMIN_PASS" '{config: $c, password: $p}')" \
           "http://127.0.0.1:$P_AIOSTREAMS/api/v1/user" 2>/dev/null || true)
    if [[ $(jq -r '.success // false' <<<"$_r" 2>/dev/null) == true ]]; then
      AIOSTREAMS_UUID=$(jq -r '.data.uuid' <<<"$_r"); AIOSTREAMS_EPW=$(jq -r '.data.encryptedPassword' <<<"$_r")
      save_secret AIOSTREAMS_UUID "$AIOSTREAMS_UUID"; save_secret AIOSTREAMS_EPW "$AIOSTREAMS_EPW"; save_secret AIOSTREAMS_CFGSIG "$_sig"
      log "  Konfiguration angelegt (nzbDAV$([[ $NZBHYDRA_ENABLED == true ]] && echo " + NZBHydra2")$([[ $_tb == true ]] && echo " + TorBox/TorrentsDB"))"
    else
      warn "  AIOStreams-Konfiguration nicht automatisch angelegt: $(jq -r '.error.message // .detail // empty' <<<"$_r" 2>/dev/null | head -c 200)"
      warn "  Bitte unter $AIO_URL/stremio/configure die Dienste/Addons selbst aktivieren und speichern."
    fi
  fi
  [[ -n ${AIOSTREAMS_UUID:-} ]] && AIOSTREAMS_MANIFEST="$AIO_URL/stremio/$AIOSTREAMS_UUID/$AIOSTREAMS_EPW/manifest.json"
  [[ $AIO_URL == http://* ]] && warn "  AIOStreams läuft ohne HTTPS – Apps brauchen meist HTTPS (PROXY_ENABLED)."
elif exists aiostreams; then
  remove_ct aiostreams
fi

# ------------------------------ 9e. Proxy (Traefik) --------------------------
if proxy_active; then
  [[ ${PROXY_DNS_WAIT:-} =~ ^[0-9]{2,3}$ ]] || PROXY_DNS_WAIT=300
  log "Proxy (Traefik, $PROXY_DOMAIN, $([[ $PROXY_CHALLENGE == tls ]] && echo TLS-ALPN-01 || echo "DNS-01 über $PROXY_DNS_PROVIDER"))"
  docker network inspect mediastack >/dev/null 2>&1 || docker network create mediastack >/dev/null
  PROXY_GW=$(docker network inspect mediastack -f '{{(index .IPAM.Config 0).Gateway}}')
  mkdir -p "$PROXY_DIR/dynamic"; chmod 700 "$PROXY_DIR"; touch "$PROXY_DIR/acme.json"; chmod 600 "$PROXY_DIR/acme.json"
  cat > "$PROXY_DIR/traefik.yml" <<EOF
entryPoints:
  web:
    address: ":80"
    http:
      redirections:
        entryPoint: { to: websecure, scheme: https }
  websecure:
    address: ":443"
    http:
      middlewares: [lan-only@file]
      tls:
        certResolver: le
$( [[ $PROXY_CHALLENGE == dns ]] && printf '        domains:\n          - main: "%s"\n            sans: ["*.%s"]\n' "$PROXY_DOMAIN" "$PROXY_DOMAIN" || true )
providers:
  file: { directory: /etc/traefik/dynamic, watch: true }
certificatesResolvers:
  le:
    acme:
${PROXY_ACME_EMAIL:+      email: "$PROXY_ACME_EMAIL"}
      storage: /data/acme.json
$( if [[ $PROXY_CHALLENGE == dns ]]; then
     printf '      dnsChallenge:\n        provider: %s\n' "$PROXY_DNS_PROVIDER"
     if [[ -n ${PROXY_DNS_RESOLVERS:-} ]]; then   # Sichtbarkeit über diese Resolver prüfen
       printf '        resolvers: [%s]\n' "$(sed 's/[^,]*/"&"/g; s/,/, /g' <<<"$PROXY_DNS_RESOLVERS")"
     else                                        # DNS des Netzes; Prüfung aus, fest warten (Firewall blockt oft DNS nach außen)
       printf '        propagation:\n          disableChecks: true\n          delayBeforeChecks: %ss\n' "${PROXY_DNS_WAIT:-300}"
     fi
   else
     printf '      tlsChallenge: {}\n'
   fi )
log: { level: INFO }
EOF
  {
    echo "http:"
    echo "  middlewares:"
    echo "    lan-only:"
    echo "      ipAllowList: { sourceRange: [\"10.0.0.0/8\", \"172.16.0.0/12\", \"192.168.0.0/16\", \"127.0.0.0/8\"] }"
    echo "  routers:"
    while IFS='|' read -r _d _t _h; do
      if [[ $PROXY_CHALLENGE == dns ]]; then   # ein Wildcard-Zertifikat für alle statt eines je Dienst
        echo "    $_d: { rule: \"Host(\`$_h\`)\", entryPoints: [websecure], service: $_d, tls: { certResolver: le, domains: [ { main: \"$PROXY_DOMAIN\", sans: [\"*.$PROXY_DOMAIN\"] } ] } }"
      else
        echo "    $_d: { rule: \"Host(\`$_h\`)\", entryPoints: [websecure], service: $_d, tls: { certResolver: le } }"
      fi
    done < <(proxy_hosts "$PROXY_GW")
    echo "  services:"
    while IFS='|' read -r _d _t _h; do
      echo "    $_d: { loadBalancer: { servers: [ { url: \"$_t\" } ] } }"
    done < <(proxy_hosts "$PROXY_GW")
  } > "$PROXY_DIR/dynamic/mediastack.yml"
  # eigene LAN-IP (macvlan/ipvlan) oder Ports 80/443 auf dem Host
  _pnet=(--network mediastack -p 80:80 -p 443:443); PROXY_LAN_IP=$SERVER_IP
  if [[ -n $PROXY_IP ]]; then
    docker network inspect "$PROXY_NETWORK" >/dev/null 2>&1 \
      || die "Docker-Netz '$PROXY_NETWORK' für PROXY_IP fehlt (Unraid: Einstellungen → Docker → benutzerdefiniertes Netz br0)"
    _pnet=(--network "$PROXY_NETWORK" --ip "$PROXY_IP"); PROXY_LAN_IP=$PROXY_IP
  elif [[ $PLATFORM == unraid ]]; then
    die "Proxy unter Unraid braucht eine eigene LAN-IP: PROXY_IP setzen (Dashboard → Einstellungen)"
  fi
  _pport=443; [[ -n $PROXY_IP ]] && _pport=""
  _penv=(); while IFS= read -r _e; do _penv+=(-e "$_e"); done < <(proxy_dns_env)
  _pcfg=$(sha1sum "$PROXY_DIR/traefik.yml" | cut -c1-12)   # geänderte statische Konfig -> neu anlegen
  run_ct mediastack-proxy "$_pport" "$ICON/traefik.png" -- \
    "${_pnet[@]}" "${_penv[@]}" -e "TZ=$TZ" --label "mediastack.cfg=$_pcfg" \
    -v "$PROXY_DIR/traefik.yml:/etc/traefik/traefik.yml:ro" -v "$PROXY_DIR/dynamic:/etc/traefik/dynamic:ro" \
    -v "$PROXY_DIR/acme.json:/data/acme.json" "$IMG_TRAEFIK"
  # zusätzlich ans mediastack-Netz (Backends über das Gateway, Dashboard per Name)
  [[ -n $PROXY_IP ]] && { docker network connect mediastack mediastack-proxy 2>/dev/null || true; }
  if [[ $PROXY_DNS_RECORDS == true && -n $(proxy_dns_env) ]]; then dns_records "$PROXY_LAN_IP"
  elif [[ $PROXY_DNS_RECORDS == true ]]; then log "  A-Records: ohne Zugangsdaten des DNS-Anbieters bitte selbst anlegen → $PROXY_LAN_IP"; fi
  [[ $PROXY_CHALLENGE == tls ]] && log "  TLS-ALPN-01: Port 443 aus dem Internet muss auf $PROXY_LAN_IP:443 zeigen"
  log "  $(proxy_url dashboard) · Zertifikat: $([[ $PROXY_CHALLENGE == dns ]] && echo "holt Traefik beim Start (1–3 Min.)" || echo "holt Traefik beim ersten Aufruf") – Status im Dashboard"
elif exists mediastack-proxy; then
  remove_ct mediastack-proxy
  [[ $PROXY_ENABLED == true ]] && warn "Proxy: Stamm-Domain und (bei DNS-01) Zugangsdaten des DNS-Anbieters setzen (Dashboard → Einstellungen)"
fi

# ------------------------------- 10. Dashboard -------------------------------
if [[ $DASHBOARD_ENABLED == true ]]; then
  log "Dashboard"
  write_dashboard
  if host_healthy 2>/dev/null; then write_mount_status 0; else write_mount_status 1 "Mount bei der Installation nicht sichtbar"; fi
  write_agent
  start_agent
  run_ct dashboard "$P_DASHBOARD" "$ICON/homepage.png" -- \
    --network mediastack -p "$P_DASHBOARD:80" -v "$DASH_DIR:/usr/share/nginx/html:ro" \
    -v "$STATE_DIR/dashboard-nginx.conf:/etc/nginx/conf.d/default.conf:ro" \
    -v "$STATE_DIR/discover.htpasswd:/etc/nginx/discover.htpasswd:ro" "$IMG_DASHBOARD"
  # geänderte nginx-Konfig übernehmen (Datei ist eingebunden, ändert den Hash nicht)
  docker exec dashboard nginx -s reload >/dev/null 2>&1 \
    || warn "  nginx konnte die Konfiguration nicht laden – Prüfen: docker exec dashboard nginx -t"
  install_dashboard_job
  log "  Status-Job aktiv (jede Minute) · Aktionen mit Admin-Login"
else
  exists dashboard && remove_ct dashboard
  exists mediastack-agent && remove_ct mediastack-agent
  install_dashboard_job
fi

# ------------------------------- Fertig --------------------------------------
cat <<EOF

${c_b}════════════ Media-Stack bereit ════════════${c_0}
$([[ $DASHBOARD_ENABLED == true ]] && echo "  Dashboard   http://$SERVER_IP:$P_DASHBOARD   ← alle Links + API-Keys")
$(proxy_active && echo "  HTTPS       $(proxy_url dashboard)  (Proxy ${PROXY_LAN_IP:-})")
$([[ $AIOSTREAMS_ENABLED == true ]] && echo "  AIOStreams  ${AIO_URL:-}/stremio/configure  (Install-Link im Dashboard)")
$([[ $NZBHYDRA_ENABLED == true ]] && echo "  NZBHydra2   http://$SERVER_IP:$P_NZBHYDRA")
$([[ $NEWZNAB_PROXY_ENABLED == true ]] && echo "  NZB-Proxy   http://$SERVER_IP:$P_NEWZNAB_PROXY")
$([[ $SEARCH_WRAPPER == true ]] && echo "  Suche       http://$SERVER_IP:$P_WHISPARR_SEARCH  (Such-Wrapper)")
$([[ $PLEX_ENABLED == true ]] && echo "  Plex        http://$SERVER_IP:$P_PLEX/web")
$([[ $LIDARR_ENABLED == true ]] && echo "  Lidarr      http://$SERVER_IP:$P_LIDARR")
$(smb_active && echo "  SMB         $(smb_list | jq -r '[.[] | "\(.name) (\(.type))"] | join(", ")') unter $SMB_HOST_DIR")
  Seerr       $SE        ← hier Filme/Serien anfragen
  $(printf '%-11s' "$MS_LABEL") http://$SERVER_IP:$P_JELLYFIN
  Radarr      $RA
  Sonarr      $SO
  Prowlarr    $PR
  InfiniDysk  $ND

  Login überall: ${c_b}$ADMIN_USER${c_0} / (dein Passwort)
  API-Keys & Zugangsdaten: $SECRETS  (chmod 600)

${c_b}Noch offen:${c_0}
  • Indexer in Prowlarr hinzufügen (falls nicht über INDEXERS gesetzt) –
    sie werden automatisch an Radarr & Sonarr verteilt.
EOF

if (( APPLY )); then
  docker image prune -f >/dev/null 2>&1 || true
fi
