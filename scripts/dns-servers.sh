#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

iface="${1:-}"
[ -n "$iface" ] || exit 0

timeout 2s nmcli -t -f IP4.DNS device show "$iface" 2>/dev/null \
  | head -c 2048 \
  | awk -F: '/^IP4[.]DNS/{sub(/^[^:]+:/,""); if($0!="") print}' \
  | awk 'NF && $0 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {print; c++; if (c>=4) exit}'
