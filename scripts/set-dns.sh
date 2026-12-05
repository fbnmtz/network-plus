#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

provider="${1:-}"
[ -n "$provider" ] || exit 1
exec timeout 120s /usr/bin/omarchy-dns "$provider" >/dev/null 2>&1
