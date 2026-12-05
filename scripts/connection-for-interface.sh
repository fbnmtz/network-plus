#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
iface="${1:-}"
[ -n "$iface" ] || exit 0
con=$(timeout 2s nmcli -t -f NAME,DEVICE connection show --active 2>/dev/null | head -c 4096 | awk -F: -v d="$iface" '$2==d{print $1; exit}')
if [ -z "${con:-}" ]; then
  con=$(timeout 2s nmcli -t -f NAME,DEVICE connection show 2>/dev/null | head -c 8192 | awk -F: -v d="$iface" '$2==d{print $1; exit}')
fi
printf '%s\n' "${con:-}" | head -c 256
