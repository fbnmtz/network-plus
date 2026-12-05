#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

# State written before this plugin tightened its permissions may still be
# world-readable. Fix the plugin's own directory and files once at startup;
# shared parents such as ~/.local/state/omarchy are left untouched.
state="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy"
dir="$state/network-plus"

if [ -d "$dir" ]; then
  chmod 700 "$dir" 2>/dev/null || true
  for file in "$dir"/*; do
    [ -f "$file" ] && chmod 600 "$file" 2>/dev/null || true
  done
fi

history="$state/network-plus-speedtest.json"
[ -f "$history" ] && chmod 600 "$history" 2>/dev/null || true
