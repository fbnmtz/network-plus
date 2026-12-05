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
pid="${1:-}"
start="${2:-0}"
[ -n "$pid" ] || exit 0
timeout 10s python3 -m nexthopd.cli retire --pid "$pid" --start "$start" 2>/dev/null | head -c 65536
