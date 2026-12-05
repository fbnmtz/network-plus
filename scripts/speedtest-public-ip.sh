#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

mode="${1:-full}"

fetch() {
  timeout 5s curl -4 -fsS --max-time 4 --max-filesize "$2" "$1" 2>/dev/null | head -c "$2" || true
}

if [ "$mode" = "ip" ]; then
  ip=$(fetch "https://api.ipify.org" 256)
  if [ -z "${ip:-}" ]; then
    ip=$(fetch "https://ifconfig.me" 256)
  fi
  printf '%s' "${ip:-}" | tr -d '\r' | head -n1 | awk '{print $1}'
  exit 0
fi

fetch "https://ipinfo.io/json" 65536 \
  || fetch "https://ifconfig.me" 256 \
  || true
