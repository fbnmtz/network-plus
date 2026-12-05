#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PLUGIN_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
NEXTHOP_DIR="$PLUGIN_DIR/vendor/nexthop"
export PYTHONPATH="$NEXTHOP_DIR${PYTHONPATH:+:$PYTHONPATH}"
export NEXTHOP_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/network-plus/nexthop"
if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "${XDG_RUNTIME_DIR}" ]; then
  export NEXTHOP_RUNTIME_DIR="${XDG_RUNTIME_DIR}/omarchy-network-plus-nexthop"
fi
cd "$NEXTHOP_DIR"
window="${1:-24h}"
if [[ ! "$window" =~ ^[0-9]{1,4}[smhd]$ ]]; then
  window="24h"
fi
report=$(timeout 15s python3 -m nexthopd.cli report --window "$window" 2>/dev/null | head -c 262144 || true)
[ -n "$report" ] || exit 0
if command -v wl-copy >/dev/null 2>&1; then
  printf '%s' "$report" | timeout 5s wl-copy
elif command -v xclip >/dev/null 2>&1; then
  printf '%s' "$report" | timeout 5s xclip -selection clipboard
fi
