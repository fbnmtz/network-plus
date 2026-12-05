#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
state="${1:-}"
case "$state" in
  on|off) exec timeout 10s omarchy-network-wifi "$state" >/dev/null 2>&1 ;;
  *) exit 1 ;;
esac
