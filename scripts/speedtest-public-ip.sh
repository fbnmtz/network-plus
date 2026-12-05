#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

mode="${1:-full}"

fetch() {
  local url=$1 limit=$2 out
  if ! out=$(timeout 5s curl -4 -fsS --max-time 4 --max-filesize "$limit" "$url" 2>/dev/null | head -c "$limit"); then
    return 1
  fi
  [ -n "$out" ] || return 1
  printf '%s' "$out"
}

if [ "$mode" = "ip" ]; then
  ip=$(fetch "https://api.ipify.org" 256) || ip=""
  if [ -z "$ip" ]; then
    ip=$(fetch "https://ifconfig.me" 256) || ip=""
  fi
  [ -n "$ip" ] || exit 1
  printf '%s' "$ip" | tr -d '\r' | head -n1 | awk '{print $1}'
  exit 0
fi

fetch "https://ipinfo.io/json" 65536 \
  || fetch "https://ifconfig.me" 256
