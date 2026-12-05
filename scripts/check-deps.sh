#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
{
  for cmd in curl python3 tailscale wl-copy nmcli ip jq; do
    if command -v "$cmd" >/dev/null 2>&1; then
      printf '%s\t1\n' "$cmd"
    else
      printf '%s\t0\n' "$cmd"
    fi
  done
} | head -c 512
