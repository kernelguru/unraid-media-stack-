#!/bin/bash
# =============================================================================
#  proxmox-infinidysk-tune.sh – FUSE-Readahead für InfiniDysk 2.x im LXC setzen
#
#  Läuft auf dem PROXMOX-HOST (nicht im LXC). Im unprivilegierten LXC ist /sys
#  schreibgeschützt, deshalb kann InfiniDysk die Kernel-Werte für seinen
#  FUSE-Mount nicht selbst setzen. Der Host teilt sich den Kernel mit dem LXC
#  und kann es: dieses Script sucht den Mount im LXC und setzt
#    read_ahead_kb      = 5000  (Preset "Balanced", Kernel-Standard: 128)
#    max_background     = 64
#    congestion_threshold = 48
#  Nur für genau diesen einen Mount, nichts anderes wird verändert.
#
#  Einrichten:   bash proxmox-infinidysk-tune.sh install 102 [/mnt/nzbdav]
#  Status:       bash proxmox-infinidysk-tune.sh status
#  Entfernen:    bash proxmox-infinidysk-tune.sh uninstall
#  Werte ändern: /etc/default/infinidysk-tune
# =============================================================================
set -euo pipefail
BIN=/usr/local/sbin/infinidysk-tune
CONF=/etc/default/infinidysk-tune
UNIT=infinidysk-tune

# Werte (überschreibbar in $CONF)
CTID=""; MNT=/mnt/nzbdav; READ_AHEAD_KB=5000; MAX_BACKGROUND=64; CONGESTION=48
[[ -r $CONF ]] && . "$CONF"

say() { echo "infinidysk-tune: $*"; }

# Gerätenummer (0:NN) des InfiniDysk-Mounts im LXC, leer wenn nicht gemountet
find_dev() {
  local pid
  pid=$(lxc-info -n "$CTID" -p -H 2>/dev/null || true)
  [[ -n $pid && -r /proc/$pid/mountinfo ]] || return 0
  # mountinfo: ID PARENT MAJ:MIN ROOT MOUNTPOINT ... - FSTYPE QUELLE ...
  awk -v m="$MNT" '{ for (i = 7; i <= NF; i++) if ($i == "-") { fs = $(i+1); break } }
                   $5 == m && fs ~ /^fuse/ && fs != "fuse.rclone" { dev = $3 } END { print dev }' "/proc/$pid/mountinfo"
}

set_val() {  # datei wert
  local f=$1 v=$2 cur
  [[ -w $f ]] || return 0
  cur=$(cat "$f" 2>/dev/null || true)
  [[ $cur == "$v" ]] && return 0
  echo "$v" > "$f" && say "${f#/sys/} $cur -> $v"
}

run() {
  [[ -n $CTID ]] || { say "keine LXC-ID in $CONF"; exit 1; }
  local dev minor
  dev=$(find_dev); [[ -n $dev ]] || exit 0        # LXC aus oder InfiniDysk nicht gemountet
  minor=${dev#*:}
  set_val "/sys/class/bdi/$dev/read_ahead_kb" "$READ_AHEAD_KB"
  # fusectl: einmalig einhängen, falls der Host es nicht getan hat
  mountpoint -q /sys/fs/fuse/connections || mount -t fusectl none /sys/fs/fuse/connections 2>/dev/null || true
  local c=/sys/fs/fuse/connections/$minor
  if [[ -d $c ]]; then
    # max_background zuerst erhöhen, congestion_threshold darf nicht größer sein
    set_val "$c/max_background" "$MAX_BACKGROUND"
    set_val "$c/congestion_threshold" "$CONGESTION"
  fi
}

case "${1:-run}" in
  install)
    [[ $EUID -eq 0 ]] || { echo "Bitte als root auf dem Proxmox-Host ausführen."; exit 1; }
    command -v lxc-info >/dev/null || { echo "lxc-info fehlt – ist das ein Proxmox-Host?"; exit 1; }
    [[ ${2:-} =~ ^[0-9]+$ ]] || { echo "Aufruf: $0 install <LXC-ID> [Mount-Pfad im LXC]"; exit 1; }
    install -m 755 "$0" "$BIN"
    cat > "$CONF" <<EOF
# infinidysk-tune: LXC und Werte (Preset "Balanced" von InfiniDysk 2.x)
CTID=$2
MNT=${3:-/mnt/nzbdav}
READ_AHEAD_KB=$READ_AHEAD_KB
MAX_BACKGROUND=$MAX_BACKGROUND
CONGESTION=$CONGESTION
EOF
    cat > /etc/systemd/system/$UNIT.service <<EOF
[Unit]
Description=FUSE-Readahead für InfiniDysk im LXC setzen
[Service]
Type=oneshot
ExecStart=$BIN run
EOF
    cat > /etc/systemd/system/$UNIT.timer <<EOF
[Unit]
Description=FUSE-Readahead für InfiniDysk jede Minute prüfen
[Timer]
OnBootSec=1min
OnUnitActiveSec=1min
AccuracySec=10s
[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
    systemctl enable --now $UNIT.timer >/dev/null
    CTID=$2; MNT=${3:-/mnt/nzbdav}; run
    echo "Eingerichtet für LXC $CTID ($MNT). Prüft jede Minute, Log: journalctl -u $UNIT"
    "$BIN" status ;;
  status)
    [[ -n $CTID ]] || { echo "Nicht eingerichtet."; exit 0; }
    dev=$(find_dev)
    if [[ -z $dev ]]; then echo "LXC $CTID: kein InfiniDysk-Mount unter $MNT"; exit 0; fi
    echo "LXC $CTID, $MNT, Gerät $dev"
    echo "  read_ahead_kb        $(cat /sys/class/bdi/$dev/read_ahead_kb 2>/dev/null || echo ?)"
    c=/sys/fs/fuse/connections/${dev#*:}
    echo "  max_background       $(cat $c/max_background 2>/dev/null || echo ?)"
    echo "  congestion_threshold $(cat $c/congestion_threshold 2>/dev/null || echo ?)" ;;
  uninstall)
    systemctl disable --now $UNIT.timer >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/$UNIT.service /etc/systemd/system/$UNIT.timer "$BIN" "$CONF"
    systemctl daemon-reload
    echo "Entfernt. Die Werte gelten bis zum nächsten Neustart von InfiniDysk weiter." ;;
  run) run ;;
  *) echo "Aufruf: $0 install <LXC-ID> [Pfad] | status | uninstall"; exit 1 ;;
esac
