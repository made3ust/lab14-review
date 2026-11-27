#!/bin/sh
# db-replica: on an empty volume, clone the primary and start as a hot standby.
set -e
if [ ! -s "$PGDATA/PG_VERSION" ]; then
  until pg_isready -h db-primary -q; do echo "waiting for db-primary"; sleep 1; done
  sleep 2
  PGPASSWORD=$(tr -d '\r\n' < /run/secrets/replicator_password) \
    pg_basebackup -h db-primary -U replicator -D "$PGDATA" -R -X stream -C -S replica1
  chmod 700 "$PGDATA"
fi
exec postgres -c hot_standby=on
