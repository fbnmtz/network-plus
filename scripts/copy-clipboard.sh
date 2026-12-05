#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

value="${1:-}"
[ -n "$value" ] || exit 0
printf %s "$value" | head -c 65536 | timeout 2s wl-copy
