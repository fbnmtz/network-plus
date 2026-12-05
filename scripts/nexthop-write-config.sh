#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
# Writes daemon config JSON atomically. Reads JSON from stdin.
payload=$(timeout 2s cat 2>/dev/null | head -c 65536 || true)
[ -n "$payload" ] || exit 0

state_base="${XDG_STATE_HOME:-$HOME/.local/state}"
dir="$state_base/omarchy/network-plus/nexthop"
umask 077
if [ -L "$dir" ]; then
  exit 1
fi
mkdir -p "$dir"
if [ -L "$dir" ]; then
  exit 1
fi
chmod 700 "$dir" 2>/dev/null || true

tmp=$(mktemp "$dir/config.XXXXXX.json")
printf '%s' "$payload" > "$tmp"
chmod 600 "$tmp" 2>/dev/null || true
mv -f "$tmp" "$dir/config.json"
