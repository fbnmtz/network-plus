#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

timeout 3s omarchy-network-status --verbose 2>/dev/null | head -c 65536 || true
dev=$(timeout 2s ip -j route get 1.1.1.1 2>/dev/null | head -c 8192 | jq -r '.[0].dev // empty' 2>/dev/null || true)
if [ -n "${dev:-}" ] && [ -r "/sys/class/net/$dev/address" ]; then
  printf 'mac\t%s\n' "$(cat "/sys/class/net/$dev/address" 2>/dev/null | head -c 64 || true)"
fi
