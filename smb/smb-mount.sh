#!/bin/sh
# mediastack-smb: hängt die externen SMB-Freigaben per rclone ein (nur lesend) und hält sie am Leben.
#   /config/mounts       je Zeile: <name><TAB><rclone-remote>   (vom Script erzeugt)
#   /config/rclone.conf  Zugangsdaten (Passwort mit "rclone obscure", Rechte 600)
#   /config/status.json  {"<name>":"ok"|"<Fehler>"} – liest der Watchdog fürs Dashboard
# Jede Freigabe landet unter $ROOT/<name>. Die Apps binden $ROOT (den Elternordner) mit rslave ein,
# so kommt ein neu eingehängter Mount ohne Neustart bei ihnen an.
ROOT=${SMB_ROOT:-/mnt/smb}
CONF=${SMB_CONF:-/config}
MOUNTS=${MOUNTS_FILE:-/proc/mounts}
INTERVAL=${SMB_INTERVAL:-30}
TAB=$(printf '\t')

is_mounted() { awk -v d="$1" '$2 == d { f = 1 } END { exit !f }' "$MOUNTS"; }
readable() { timeout 10 ls "$1" >/dev/null 2>&1; }
unmount() { fusermount3 -uz "$1" 2>/dev/null || fusermount -uz "$1" 2>/dev/null || umount -l "$1" 2>/dev/null; }

stop() {
  for d in "$ROOT"/*; do [ -d "$d" ] && unmount "$d"; done
  exit 0
}
trap stop TERM INT

mkdir -p "$ROOT" "$CONF/log"
while :; do
  st="{"; sep=""
  while IFS="$TAB" read -r name remote; do
    [ -n "$name" ] && [ -n "$remote" ] || continue
    d="$ROOT/$name"
    mkdir -p "$d"
    if ! is_mounted "$d" || ! readable "$d"; then
      is_mounted "$d" && unmount "$d"
      rclone mount "$remote" "$d" --config "$CONF/rclone.conf" --read-only --allow-other \
        --uid "${PUID:-1000}" --gid "${PGID:-1000}" --umask 022 \
        --dir-cache-time 10m --vfs-cache-mode off --buffer-size 32M \
        --daemon --daemon-wait 30s \
        --log-file "$CONF/log/$name.log" --log-level NOTICE
    fi
    if is_mounted "$d" && readable "$d"; then s=ok
    else
      s=$(tail -n 1 "$CONF/log/$name.log" 2>/dev/null | tr -d '"\\' | tr -c '[:print:]' ' ' | cut -c1-160)
      [ -n "$s" ] || s="nicht erreichbar"
    fi
    st="$st$sep\"$name\":\"$s\""; sep=","
  done < "$CONF/mounts"
  echo "$st}" > "$CONF/status.json.tmp" && mv -f "$CONF/status.json.tmp" "$CONF/status.json"
  # nicht mehr eingetragene Freigaben aushängen
  for d in "$ROOT"/*; do
    [ -d "$d" ] || continue
    n=${d##*/}
    grep -q "^$n$TAB" "$CONF/mounts" 2>/dev/null && continue
    is_mounted "$d" && unmount "$d"
    rmdir "$d" 2>/dev/null
  done
  [ -n "${SMB_ONCE:-}" ] && exit 0
  sleep "$INTERVAL" &
  wait $!
done
