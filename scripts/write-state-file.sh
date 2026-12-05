#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
path="${1:-}"
content="${2:-}"
[ -n "$path" ] || exit 1
content=$(printf '%s' "$content" | head -c 262144)
mkdir -p "$(dirname "$path")"
printf '%s\n' "$content" | timeout 2s tee "$path" >/dev/null
