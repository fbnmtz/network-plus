#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

provider="${1:-}"
[ -n "$provider" ] || exit 1
exec /usr/bin/omarchy-dns "$provider"
