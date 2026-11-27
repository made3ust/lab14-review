#!/usr/bin/env bash
# Automatic failover: 3 failed checks of the primary in a row = promote the replica.
# v2 (after runs 1-3): plain `docker exec` instead of `docker compose exec` (0.5 s vs 0.9 s per call),
# the primary checked by IP (a dead container's DNS name takes ~5 s to fail), and a hard 1.5 s cap per check.
cd "$(dirname "$0")"
ts() { echo "$(date +%T.%N | cut -c1-12) $*"; }
REPLICA=$(docker compose ps -q db-replica)
PRIMARY_IP=$(docker exec "$REPLICA" getent hosts db-primary | awk '{print $1}')
fails=0
ts "watching db-primary ($PRIMARY_IP)"
while true; do
  if timeout 1.5 docker exec "$REPLICA" pg_isready -h "$PRIMARY_IP" -t 2 -q; then
    fails=0
  else
    fails=$((fails + 1))
    ts "primary check failed ($fails/3)"
  fi
  if [ "$fails" -ge 3 ]; then
    # 1. promote the replica and wait until it accepts writes
    docker exec "$REPLICA" psql -U postgres -tAqc "SELECT pg_promote(true, 30)" >/dev/null
    ts "promoted: db-replica in_recovery=$(docker exec "$REPLICA" psql -U postgres -tAc 'SELECT pg_is_in_recovery()')"
    # 2. repoint the app and the writer (they read the file on every request / reconnect)
    echo db-replica > config/db_host
    ts "repointed: config/db_host = $(cat config/db_host)"
    # 3. fencing (STONITH): the old primary must never accept writes again, even if this
    #    was only a network blip -> no split brain. (Done after the repoint so it is not on the RTO path.)
    docker compose kill db-primary >/dev/null 2>&1
    ts "fenced: db-primary killed"
    break
  fi
  sleep 1
done
