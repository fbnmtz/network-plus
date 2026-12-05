#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

# State written before this plugin tightened its permissions may still be
# world-readable. Fix the plugin's own directory and files once at startup;
# shared parents such as ~/.local/state/omarchy are left untouched.
# Do not follow symlinks: a symlinked state path must never cause chmod on an
# unrelated target.
state="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy"
dir="$state/network-plus"

# Refuse to operate through symlinked ancestors.
if [ -L "$state" ]; then
  exit 0
fi

if [ -d "$dir" ] && [ ! -L "$dir" ]; then
  chmod 700 "$dir" 2>/dev/null || true
  for file in "$dir"/*; do
    [ -e "$file" ] || continue
    [ -L "$file" ] && continue
    [ -f "$file" ] || continue
    chmod 600 "$file" 2>/dev/null || true
  done

  nexthop_dir="$dir/nexthop"
  if [ -d "$nexthop_dir" ] && [ ! -L "$nexthop_dir" ]; then
    chmod 700 "$nexthop_dir" 2>/dev/null || true
    for file in "$nexthop_dir"/*; do
      [ -e "$file" ] || continue
      [ -L "$file" ] && continue
      [ -f "$file" ] || continue
      chmod 600 "$file" 2>/dev/null || true
    done
  fi
fi

history="$state/network-plus-speedtest.json"
if [ -e "$history" ] && [ ! -L "$history" ] && [ -f "$history" ]; then
  chmod 600 "$history" 2>/dev/null || true
fi
