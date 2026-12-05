#!/usr/bin/env bash
set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

asn="${1:-}"
asn=$(printf '%s' "$asn" | tr -cd '0-9')
[ -n "$asn" ] || exit 0

timeout 6s curl -4 -fsS --max-time 5 --max-filesize 524288 "https://api.bgpview.io/asn/${asn}/prefixes" 2>/dev/null | head -c 524288 | python3 -c 'import json,sys
try:
 d=json.load(sys.stdin)
 p=d.get("data",{}).get("ipv4_prefixes",[])
 out=[]
 for x in p:
  pref=str(x.get("prefix","")).strip()
  if pref and len(pref) <= 32:
   out.append(pref)
  if len(out) >= 12:
   break
 print(", ".join(out))
except Exception:
 pass'
