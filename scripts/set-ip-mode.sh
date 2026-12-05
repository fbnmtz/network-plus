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

# Prefer NetworkManager's active connection name for this device: it is
# printed unescaped and may contain characters such as `:`. Fall back to the
# profile UUID (which never needs terse escaping) for inactive devices.
con=$(timeout 2s nmcli -g GENERAL.CONNECTION device show "$iface" 2>/dev/null | head -c 256 | head -n1)
if [ -z "${con:-}" ]; then
  con=$(timeout 2s nmcli -t -f UUID,DEVICE connection show --active 2>/dev/null | head -c 4096 | awk -F: -v d="$iface" '$2==d{print $1; exit}')
fi
if [ -z "${con:-}" ]; then
  con=$(timeout 2s nmcli -t -f UUID,DEVICE connection show 2>/dev/null | head -c 8192 | awk -F: -v d="$iface" '$2==d{print $1; exit}')
fi
[ -n "$con" ] || exit 1

is_ipv4() {
  local addr=$1 a b c d octet
  [[ $addr =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS=. read -r a b c d <<<"$addr"
  for octet in "$a" "$b" "$c" "$d"; do
    [ "$octet" -ge 0 ] && [ "$octet" -le 255 ] || return 1
  done
}

ipv4_to_int() {
  local a b c d
  IFS=. read -r a b c d <<<"$1"
  printf '%s' "$(( (10#$a << 24) | (10#$b << 16) | (10#$c << 8) | 10#$d ))"
}

same_subnet() {
  local addr=$1 gateway=$2 prefix=$3 mask addr_int gateway_int
  addr_int=$(ipv4_to_int "$addr") || return 1
  gateway_int=$(ipv4_to_int "$gateway") || return 1
  mask=$(( (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF ))
  [ $(( addr_int & mask )) -eq $(( gateway_int & mask )) ]
}

validate_dns_list() {
  local items item
  IFS=', ' read -r -a items <<<"$1"
  for item in "${items[@]}"; do
    [ -n "$item" ] || continue
    is_ipv4 "$item" || return 1
  done
}

run_nm() {
  if [ "$(id -u)" -eq 0 ]; then
    timeout 20s "$@"
  else
    timeout 20s "$@" 2>/dev/null || timeout 120s pkexec "$@"
  fi
}

fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

# Read a single profile field. Fail the whole operation if the read times out
# or the command fails, so we never roll back using an incomplete snapshot.
read_field() {
  local out status len
  out=$(timeout 2s nmcli -g "$1" connection show "$con" 2>/dev/null)
  status=$?
  [ "$status" -eq 0 ] || return 1
  len=${#out}
  [ "$len" -le 4096 ] || return 1
  printf '%s' "$out"
}

normalize_list() {
  printf '%s' "$1" | tr '\n' ',' | sed 's/,,*/,/g; s/^,//; s/,$//'
}

old_method_raw=$(read_field ipv4.method) || fail profile-snapshot-failed
old_addresses_raw=$(read_field ipv4.addresses) || fail profile-snapshot-failed
old_gateway_raw=$(read_field ipv4.gateway) || fail profile-snapshot-failed
old_dns_raw=$(read_field ipv4.dns) || fail profile-snapshot-failed
old_ignore_auto_dns_raw=$(read_field ipv4.ignore-auto-dns) || fail profile-snapshot-failed

old_method=$(printf '%s' "$old_method_raw" | tr -d '\n')
old_addresses=$(normalize_list "$old_addresses_raw")
old_gateway=$(printf '%s' "$old_gateway_raw" | tr -d '\n')
old_dns=$(normalize_list "$old_dns_raw")
old_ignore_auto_dns=$(printf '%s' "$old_ignore_auto_dns_raw" | tr -d '\n')

[ -n "$old_method" ] || fail profile-snapshot-failed
[ -n "$old_ignore_auto_dns" ] || fail profile-snapshot-failed
case "$old_method" in
  manual) [ -n "$old_addresses" ] || fail profile-snapshot-failed ;;
  auto) ;;
  *) ;;
esac

restore() {
  if ! run_nm nmcli connection modify "$con" \
    ipv4.method "$old_method" \
    ipv4.addresses "$old_addresses" \
    ipv4.gateway "$old_gateway" \
    ipv4.dns "$old_dns" \
    ipv4.ignore-auto-dns "$old_ignore_auto_dns" >/dev/null 2>&1; then
    return 1
  fi
  if run_nm nmcli connection up "$con" >/dev/null 2>&1; then
    return 0
  fi
  if run_nm nmcli device reapply "$iface" >/dev/null 2>&1; then
    return 0
  fi
  return 2
}

case "$mode" in
  dhcp)
    run_nm nmcli connection modify "$con" ipv4.method auto ipv4.addresses "" ipv4.gateway "" ipv4.dns "" ipv4.ignore-auto-dns no
    ;;
  manual)
    [ -n "$ip" ] && [ -n "$prefix" ] || exit 1
    is_ipv4 "$ip" || exit 1
    printf '%s' "$prefix" | grep -Eq '^[0-9]{1,2}$' || exit 1
    [ "$prefix" -ge 1 ] && [ "$prefix" -le 32 ] || exit 1
    if [ -n "$gateway" ]; then
      is_ipv4 "$gateway" || exit 1
      same_subnet "$ip" "$gateway" "$prefix" || exit 1
    fi
    if [ -n "$dns" ]; then validate_dns_list "$dns" || exit 1; fi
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

if restore; then
  rc=0
else
  rc=$?
fi
case "$rc" in
  0)
    printf '%s\n' "profile-apply-failed-restored" >&2
    ;;
  2)
    printf '%s\n' "profile-apply-failed-restored-not-activated" >&2
    ;;
  *)
    printf '%s\n' "profile-apply-failed-restore-failed" >&2
    ;;
esac
exit 1
