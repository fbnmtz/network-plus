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
[ -n "$con" ] || exit 1

errfile=$(mktemp "${TMPDIR:-/tmp}/netplus-nmcli.XXXXXX" 2>/dev/null || printf '%s' "${TMPDIR:-/tmp}/netplus-nmcli.err")
cleanup() { rm -f "$errfile"; }
trap cleanup EXIT

run_nm() {
  if [ "$(id -u)" -eq 0 ]; then
    timeout 20s "$@"
  else
    timeout 20s "$@" 2>"$errfile" || timeout 120s pkexec "$@"
  fi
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

run_nm nmcli connection up "$con" >/dev/null 2>&1 || run_nm nmcli device reapply "$iface" >/dev/null 2>&1 || true
