#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
url="${1:-}"
[ -n "$url" ] || exit 1
printf '%s' "$url" | head -c 512 | grep -Eq '^https?://' || exit 1
exec timeout 10s omarchy-network-captive-portal "$url"
