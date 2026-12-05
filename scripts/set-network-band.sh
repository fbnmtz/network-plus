#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
band="${1:-}"
[ -n "$band" ] || exit 1
exec timeout 30s omarchy-network-wifi band "$band" >/dev/null 2>&1
