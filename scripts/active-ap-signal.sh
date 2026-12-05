#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
iface="${1:-}"
[ -n "$iface" ] || exit 0
timeout 2s nmcli -t -f IN-USE,SIGNAL device wifi list ifname "$iface" --rescan no 2>/dev/null | head -c 4096 || true
