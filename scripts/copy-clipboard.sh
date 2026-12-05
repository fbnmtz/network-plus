#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

value="${1-}"
[ "$#" -ge 1 ] || value=$(timeout 2s cat 2>/dev/null || true)
[ -n "$value" ] || exit 0
printf '%s' "${value:0:65536}" | timeout 2s wl-copy
