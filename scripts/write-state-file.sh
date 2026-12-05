#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
path="${1:-}"
content="${2-}"
[ -n "$path" ] || exit 1
# The panel sends state over stdin so JSON never appears in argv. Keep the
# positional form for compatibility with direct invocations.
if [ "$#" -lt 2 ]; then
  content=$(timeout 2s cat 2>/dev/null || true)
fi
content="${content:0:262144}"
dir=$(dirname "$path")
umask 077
mkdir -p "$dir"
# Tighten the plugin's own directory; shared parents (e.g. ~/.local/state/
# omarchy) stay as they are so other Omarchy components keep working.
if [ "$(basename "$dir")" = "network-plus" ]; then
  chmod 700 "$dir" 2>/dev/null || true
fi
printf '%s\n' "$content" | timeout 2s tee "$path" >/dev/null
chmod 600 "$path" 2>/dev/null || true
