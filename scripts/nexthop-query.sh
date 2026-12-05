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
resolution="${2:-}"
if [[ ! "$window" =~ ^[0-9]{1,4}[smhd]$ ]]; then
  window="24h"
fi
if [ -n "$resolution" ] && [[ ! "$resolution" =~ ^(auto|minute|hour|day)$ ]]; then
  resolution=""
fi
if [ -n "$resolution" ]; then
  timeout 15s python3 -m nexthopd.cli query --window "$window" --resolution "$resolution" 2>/dev/null | head -c 1048576
else
  timeout 15s python3 -m nexthopd.cli query --window "$window" 2>/dev/null | head -c 1048576
fi
