#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

timeout 3s nmcli -t -f DEVICE,TYPE,STATE device status 2>/dev/null | head -c 8192 | while IFS=: read -r dev type state; do
  [ -z "${dev:-}" ] && continue
  oper=$(cat "/sys/class/net/$dev/operstate" 2>/dev/null | head -c 32 || echo down)
  up=0
  case "$oper" in
    up) up=1 ;;
    unknown)
      if printf '%s' "$dev" | grep -qiE 'tailscale|^ts[0-9]'; then
        if command -v tailscale >/dev/null 2>&1 && timeout 1s tailscale status --peers=false 2>/dev/null | head -c 4096 | head -n1 | grep -qE '^[0-9]'; then
          up=1
        elif timeout 1s ip -4 addr show dev "$dev" 2>/dev/null | head -c 2048 | grep -q 'inet '; then
          up=1
        fi
      elif printf '%s' "$state" | grep -qi 'connected'; then
        up=1
      elif timeout 1s ip -4 addr show dev "$dev" 2>/dev/null | head -c 2048 | grep -q 'inet '; then
        up=1
      fi
      ;;
  esac
  printf '%s:%s:%s:%s\n' "$dev" "$type" "$state" "$up"
done
