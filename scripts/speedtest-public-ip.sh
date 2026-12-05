#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

timeout 5s curl -4 -fsS --max-time 4 https://ipinfo.io/json 2>/dev/null \
  || timeout 5s curl -4 -fsS --max-time 4 https://ifconfig.me 2>/dev/null \
  || true
