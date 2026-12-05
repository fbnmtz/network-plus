#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
export LC_ALL=C

# Callers pass "ping" only when the panel is actually showing ping/loss. The
# cheap route/interface counters are always collected; external ICMP is opt-in
# per poll instead of running unconditionally from `omarchy-network-status`.
probe=1.1.1.1
want_ping="${1:-}"

route_json=$(timeout 2s ip -j route get "$probe" 2>/dev/null | head -c 8192 || true)
[ -n "${route_json:-}" ] || exit 0

iface=$(printf '%s' "$route_json" | jq -r '.[0].dev // ""' 2>/dev/null | head -n1 || true)
[ -n "${iface:-}" ] || exit 0
ip=$(printf '%s' "$route_json" | jq -r '.[0].prefsrc // ""' 2>/dev/null | head -n1 || true)
gateway=$(printf '%s' "$route_json" | jq -r '.[0].gateway // ""' 2>/dev/null | head -n1 || true)
prefix=$(timeout 2s ip -j addr show dev "$iface" 2>/dev/null | head -c 8192 | jq -r '.[0].addr_info[]? | select(.family == "inet") | .prefixlen // ""' 2>/dev/null | head -n1 || true)

printf 'iface\t%s\n' "$iface"
[ -n "${ip:-}" ] && printf 'ip\t%s\n' "$ip"
[ -n "${prefix:-}" ] && printf 'prefix\t%s\n' "$prefix"
[ -n "${gateway:-}" ] && printf 'gateway\t%s\n' "$gateway"

mac=$(cat "/sys/class/net/$iface/address" 2>/dev/null | head -c 64 || true)
[ -n "${mac:-}" ] && printf 'mac\t%s\n' "$mac"

if [ -r "/sys/class/net/$iface/statistics/rx_bytes" ]; then
  printf 'rx_bytes\t%s\n' "$(cat "/sys/class/net/$iface/statistics/rx_bytes" 2>/dev/null | head -c 64 || true)"
fi
if [ -r "/sys/class/net/$iface/statistics/tx_bytes" ]; then
  printf 'tx_bytes\t%s\n' "$(cat "/sys/class/net/$iface/statistics/tx_bytes" 2>/dev/null | head -c 64 || true)"
fi

if [ -d "/sys/class/net/$iface/wireless" ]; then
  printf 'type\twifi\n'
  if command -v iw >/dev/null 2>&1; then
    link=$(timeout 2s iw dev "$iface" link 2>/dev/null | head -c 4096 || true)
    if [ -n "${link:-}" ]; then
      printf 'ssid\t%s\n' "$(awk '/SSID:/ { sub(/.*SSID: /, ""); print; exit }' <<<"$link")"
      printf 'signal_dbm\t%s\n' "$(awk '/signal:/ { print $2; exit }' <<<"$link")"
      printf 'freq\t%s\n' "$(awk '/freq:/ { print $2; exit }' <<<"$link")"
      printf 'bitrate\t%s %s\n' "$(awk '/tx bitrate:/ { print $3; exit }' <<<"$link")" "$(awk '/tx bitrate:/ { print $4; exit }' <<<"$link")"
    fi
  fi
else
  printf 'type\tethernet\n'
  if [ -r "/sys/class/net/$iface/speed" ]; then
    printf 'speed\t%s\n' "$(cat "/sys/class/net/$iface/speed" 2>/dev/null | head -c 64 || true)"
  fi
  if [ -r "/sys/class/net/$iface/duplex" ]; then
    printf 'duplex\t%s\n' "$(cat "/sys/class/net/$iface/duplex" 2>/dev/null | head -c 64 || true)"
  fi
fi

if [ "$want_ping" = "ping" ] && command -v ping >/dev/null 2>&1; then
  ping_ms() {
    local host=$1
    timeout 2s ping -n -c 1 -W 1 "$host" 2>/dev/null \
      | awk -F'time[=<]' '/time[=<]/ { split($2, parts, " "); print parts[1]; exit }'
  }
  if [ -n "${gateway:-}" ]; then
    printf 'router_ping_ms\t%s\n' "$(ping_ms "$gateway" || true)"
  fi
  printf 'internet_ping_ms\t%s\n' "$(ping_ms "$probe" || true)"
fi
