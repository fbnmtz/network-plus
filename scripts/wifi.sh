#!/usr/bin/env bash
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
[ "$#" -gt 0 ] || exit 1
tmpout=$(mktemp "${TMPDIR:-/tmp}/netplus-wifiout.XXXXXX")
tmperr=$(mktemp "${TMPDIR:-/tmp}/netplus-wifierr.XXXXXX")
cleanup() { rm -f "$tmpout" "$tmperr"; }
trap cleanup EXIT
if timeout 90s /usr/bin/omarchy-network-wifi "$@" >"$tmpout" 2>"$tmperr"; then
  rc=0
else
  rc=$?
fi
head -c 65536 "$tmpout"
head -c 65536 "$tmperr" >&2
exit "$rc"
