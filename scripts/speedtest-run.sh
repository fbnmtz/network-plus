#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
phase="${1:-download}"
case "$phase" in
  download|upload) ;;
  *) exit 1 ;;
esac
timeout 120s omarchy-network-speedtest "$phase" 2>/dev/null | head -c 65536
rc=${PIPESTATUS[0]}
[ "$rc" -eq 141 ] && rc=0
exit "$rc"
