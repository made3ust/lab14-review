#!/bin/sh
# backup service: pg_dump -Fc of database "app" every 2 minutes into /backups, keep the last 5.
export PGPASSWORD=$(tr -d '\r\n' < /run/secrets/postgres_password)
while true; do
  f=/backups/app-$(date -u +%Y%m%dT%H%M%SZ).dump
  if pg_dump -h "$(cat /config/db_host)" -U postgres -Fc app -f "$f.tmp"; then
    mv "$f.tmp" "$f"; echo "$(date -u +%T) backup ok $(basename "$f") $(stat -c %s "$f") bytes"
  else
    rm -f "$f.tmp"; echo "$(date -u +%T) backup FAILED"
  fi
  ls -1t /backups/app-*.dump | tail -n +6 | while read old; do rm -f "$old"; echo "  pruned $(basename "$old")"; done
  sleep 120
done
