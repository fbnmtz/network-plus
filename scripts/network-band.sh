#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
timeout 3s omarchy-network-band 2>/dev/null | head -c 4096 || true
