#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
iface="${1:-}"
[ -n "$iface" ] || exit 0
# GENERAL.CONNECTION is the active profile name and is printed unescaped, so
# names containing `:` or `\` survive the round trip. Fall back to the UUID of
# a profile bound to this device when the device is not active.
con=$(timeout 2s nmcli -g GENERAL.CONNECTION device show "$iface" 2>/dev/null | head -c 256 | head -n1)
if [ -z "${con:-}" ]; then
  con=$(timeout 2s nmcli -t -f UUID,DEVICE connection show --active 2>/dev/null | head -c 4096 | awk -F: -v d="$iface" '$2==d{print $1; exit}')
fi
if [ -z "${con:-}" ]; then
  con=$(timeout 2s nmcli -t -f UUID,DEVICE connection show 2>/dev/null | head -c 8192 | awk -F: -v d="$iface" '$2==d{print $1; exit}')
fi
printf '%s\n' "${con:-}" | head -c 256
