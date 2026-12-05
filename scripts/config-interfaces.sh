#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
timeout 3s nmcli -t -f DEVICE,TYPE,STATE device status 2>/dev/null | head -c 8192 | while IFS=: read -r dev type state; do
  [ -z "${dev:-}" ] && continue
  [ "$dev" = "lo" ] && continue
  case "$dev" in p2p-dev-*) continue ;; esac
  printf '%s:%s:%s\n' "$dev" "$type" "$state"
done
