#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

servers="${1:-}"
[ -n "$servers" ] || exit 1
printf '%s\n' "$servers" | timeout 120s /usr/bin/omarchy-dns Custom >/dev/null 2>&1
