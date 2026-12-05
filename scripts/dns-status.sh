#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

timeout 2s omarchy-dns 2>/dev/null || true
timeout 2s omarchy-region 2>/dev/null || true
