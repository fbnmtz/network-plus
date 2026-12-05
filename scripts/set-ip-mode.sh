#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

mode="${1:-}"
iface="${2:-}"
ip="${3:-}"
prefix="${4:-}"
gateway="${5:-}"
dns="${6:-}"

[ -n "$mode" ] && [ -n "$iface" ] || exit 1

con=$(timeout 2s nmcli -t -f NAME,DEVICE connection show --active 2>/dev/null | head -c 4096 | awk -F: -v d="$iface" '$2==d{print $1; exit}')
if [ -z "${con:-}" ]; then
  con=$(timeout 2s nmcli -t -f NAME,DEVICE connection show 2>/dev/null | head -c 8192 | awk -F: -v d="$iface" '$2==d{print $1; exit}')
fi
[ -n "$con" ] || exit 1

run_nm() {
  if [ "$(id -u)" -eq 0 ]; then
    timeout 20s "$@"
  else
    timeout 20s "$@" 2>/dev/null || timeout 120s pkexec "$@"
  fi
}

# Snapshot current IPv4 settings so we can restore on apply failure.
old_method=$(timeout 2s nmcli -g ipv4.method connection show "$con" 2>/dev/null | head -c 64 | tr -d '\n' || true)
old_addresses=$(timeout 2s nmcli -g ipv4.addresses connection show "$con" 2>/dev/null | head -c 256 | tr '\n' ',' | sed 's/,,*/,/g; s/^,//; s/,$//' || true)
old_gateway=$(timeout 2s nmcli -g ipv4.gateway connection show "$con" 2>/dev/null | head -c 64 | tr -d '\n' || true)
old_dns=$(timeout 2s nmcli -g ipv4.dns connection show "$con" 2>/dev/null | head -c 512 | tr '\n' ',' | sed 's/,,*/,/g; s/^,//; s/,$//' || true)
old_ignore_auto_dns=$(timeout 2s nmcli -g ipv4.ignore-auto-dns connection show "$con" 2>/dev/null | head -c 16 | tr -d '\n' || true)

restore() {
  run_nm nmcli connection modify "$con" \
    ipv4.method "${old_method:-auto}" \
    ipv4.addresses "${old_addresses:-}" \
    ipv4.gateway "${old_gateway:-}" \
    ipv4.dns "${old_dns:-}" \
    ipv4.ignore-auto-dns "${old_ignore_auto_dns:-no}" >/dev/null 2>&1 || true
  run_nm nmcli connection up "$con" >/dev/null 2>&1 || run_nm nmcli device reapply "$iface" >/dev/null 2>&1 || true
}

case "$mode" in
  dhcp)
    run_nm nmcli connection modify "$con" ipv4.method auto ipv4.addresses "" ipv4.gateway "" ipv4.dns "" ipv4.ignore-auto-dns no
    ;;
  manual)
    [ -n "$ip" ] && [ -n "$prefix" ] || exit 1
    printf '%s' "$ip" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || exit 1
    printf '%s' "$prefix" | grep -Eq '^[0-9]{1,2}$' || exit 1
    [ "$prefix" -ge 0 ] && [ "$prefix" -le 32 ] || exit 1
    if [ -n "$gateway" ]; then printf '%s' "$gateway" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || exit 1; fi
    if [ -n "$dns" ]; then printf '%s' "$dns" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}([[:space:],]+([0-9]{1,3}\.){3}[0-9]{1,3})*$' || exit 1; fi
    if [ -n "$dns" ]; then
      run_nm nmcli connection modify "$con" ipv4.method manual ipv4.addresses "$ip/$prefix" ipv4.gateway "$gateway" ipv4.dns "$dns" ipv4.ignore-auto-dns yes
    else
      run_nm nmcli connection modify "$con" ipv4.method manual ipv4.addresses "$ip/$prefix" ipv4.gateway "$gateway" ipv4.ignore-auto-dns no
    fi
    ;;
  *)
    exit 1
    ;;
esac

if run_nm nmcli connection up "$con" >/dev/null 2>&1; then
  exit 0
fi
if run_nm nmcli device reapply "$iface" >/dev/null 2>&1; then
  exit 0
fi

restore
echo "profile-apply-failed" >&2
exit 1
