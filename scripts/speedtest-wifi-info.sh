#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

iface="${1:-}"
[ -n "$iface" ] || exit 0

out=$(timeout 2s iw dev "$iface" link 2>/dev/null | head -c 4096 || true)
tx=$(printf '%s\n' "$out" | awk -F': ' '/tx bitrate/{print $2; exit}')
freq=$(printf '%s\n' "$out" | awk -F': ' '/freq/{print $2; exit}')
std=""
case "$tx" in
  *EHT-MCS*) std='Wi-Fi 7' ;;
  *HE-MCS*) std='Wi-Fi 6' ;;
  *VHT-MCS*) std='Wi-Fi 5' ;;
  *MCS*) std='Wi-Fi 4' ;;
esac
band=""
case "$freq" in
  2*) band='2.4 GHz' ;;
  5*) band='5 GHz' ;;
  6*) band='6 GHz' ;;
esac
printf '%s\n' "$std"
printf '%s\n' "$band"
printf '%s\n' "$tx"
