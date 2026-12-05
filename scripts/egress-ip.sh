#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

fetch() {
  timeout 4s curl -4 -fsS --max-time 4 --max-filesize 256 "$1" 2>/dev/null | head -c 256 || true
}

ip=$(fetch "https://api.ipify.org")
if [ -z "${ip:-}" ]; then
  ip=$(fetch "https://ifconfig.me")
fi

ip=$(printf '%s' "${ip:-}" | tr -d '\r' | head -n1 | awk '{print $1}')
if printf '%s' "$ip" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
  printf '%s\n' "$ip"
fi
