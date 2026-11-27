#!/usr/bin/env bash
# Poll the shop every 0.2 s; print one line per request; Ctrl-C (or N requests) prints the summary.
URL=${1:-http://localhost:8080/}; N=${2:-0}
ok=0; bad=0; i=0; first_bad=""; last_bad=""
summary() { echo "SUMMARY ok=$ok failed=$bad first_fail=${first_bad:--} last_fail=${last_bad:--}"; exit 0; }
trap summary INT TERM
while [ "$N" -eq 0 ] || [ "$i" -lt "$N" ]; do
  i=$((i+1)); t=$(date +%T.%N | cut -c1-12)
  out=$(curl -s -m 2 -w ' HTTP%{http_code}' "$URL")
  code=${out##* HTTP}
  if [ "$code" = "200" ] && [[ "$out" == *"db=ok"* ]]; then ok=$((ok+1)); else
    bad=$((bad+1)); [ -z "$first_bad" ] && first_bad=$t; last_bad=$t; fi
  echo "$t $code ${out% HTTP*}" | tr -d '\n'; echo
  sleep 0.2
done
summary
