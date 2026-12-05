#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

timeout 2s getent ahostsv4 speed.omarchy.org 2>/dev/null | head -c 1024 | awk '{print $1; exit}'
