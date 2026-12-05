#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PLUGIN_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
NEXTHOP_DIR="$PLUGIN_DIR/vendor/nexthop"
export PYTHONPATH="$NEXTHOP_DIR${PYTHONPATH:+:$PYTHONPATH}"
cd "$NEXTHOP_DIR"
pid="${1:-}"
start="${2:-0}"
[ -n "$pid" ] || exit 0
timeout 10s python3 -m nexthopd.cli retire --pid "$pid" --start "$start" 2>/dev/null | head -c 65536
