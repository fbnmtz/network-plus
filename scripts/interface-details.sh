#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

iface="${1:-}"
[ -n "$iface" ] || exit 0

ipaddr=$(timeout 2s ip -j addr show dev "$iface" 2>/dev/null | head -c 8192 | jq -r '.[0].addr_info[]? | select(.family=="inet") | "\(.local)\t\(.prefixlen)"' 2>/dev/null | head -n1)
iponly=$(printf '%s' "$ipaddr" | cut -f1)
prefix=$(printf '%s' "$ipaddr" | cut -f2)
gw=$(timeout 2s ip -j route show dev "$iface" default 2>/dev/null | head -c 4096 | jq -r '.[0].gateway // empty' 2>/dev/null | head -n1)
mac=$(cat "/sys/class/net/$iface/address" 2>/dev/null | head -c 64 || true)
type=$(timeout 2s nmcli -t -f DEVICE,TYPE device status 2>/dev/null | head -c 4096 | awk -F: -v d="$iface" '$1==d{print $2; exit}')
state=$(timeout 2s nmcli -t -f DEVICE,STATE device status 2>/dev/null | head -c 4096 | awk -F: -v d="$iface" '$1==d{print $2; exit}')
rx=$(cat "/sys/class/net/$iface/statistics/rx_bytes" 2>/dev/null | head -c 64 || true)
tx=$(cat "/sys/class/net/$iface/statistics/tx_bytes" 2>/dev/null | head -c 64 || true)

printf 'iface\t%s\n' "$iface"
[ -n "$iponly" ] && printf 'ip\t%s\n' "$iponly"
[ -n "$prefix" ] && printf 'prefix\t%s\n' "$prefix"
[ -n "$gw" ] && printf 'gateway\t%s\n' "$gw"
[ -n "$mac" ] && printf 'mac\t%s\n' "$mac"
[ -n "$type" ] && printf 'type\t%s\n' "$type"
[ -n "$state" ] && printf 'state\t%s\n' "$state"
[ -n "$rx" ] && printf 'rx_bytes\t%s\n' "$rx"
[ -n "$tx" ] && printf 'tx_bytes\t%s\n' "$tx"
