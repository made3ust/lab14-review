#!/usr/bin/env bash
# Task 4 drill: DELETE without WHERE, then restore the newest dump and swap the databases.
R=evidence/raw/t4
ts() { echo "$(date -u +%T.%N | cut -c1-12) UTC $*"; }
P() { docker compose exec -T db-primary psql -U postgres "$@"; }
./watch.sh http://localhost:8080/ > $R-watch.txt 2>&1 & WP=$!
echo "EXPECTED: rows lost = rows written since the newest dump (< 2 min x 2 rows/s = up to ~240); RTO 1-3 min"
ts "dumps on disk:"; ls -1 backups/
ts "rows before the DELETE: $(P -d app -tAc 'select count(*) from notes')"
ts "DELETE FROM notes;  -> $(docker compose exec -T db-primary psql -U app -d app -tAc 'DELETE FROM notes')"
T0=$(date +%s.%N)
DUMP=$(ls -1t backups/app-*.dump | head -1); ts "newest dump: $DUMP"
ts "restore (handout command): createdb + pg_restore --no-owner"
P -qc "CREATE DATABASE app_restored"
P -d app_restored -q -c "select 1" >/dev/null
docker compose exec -T db-primary pg_restore -U postgres -d app_restored --no-owner < "$DUMP"
ts "rows in app_restored (as postgres): $(P -d app_restored -tAc 'select count(*) from notes')"
ts "verify as the APP user before the cutover:"
docker compose exec -T db-primary psql -U app -d app_restored -tAc 'select count(*) from notes' 2>&1 | head -1
ts "-> tables belong to postgres; redo with --role=app"
P -qc "DROP DATABASE app_restored" -c "CREATE DATABASE app_restored OWNER app"
docker compose exec -T db-primary pg_restore -U postgres -d app_restored --no-owner --role=app < "$DUMP"
ts "as app: rows=$(docker compose exec -T db-primary psql -U app -d app_restored -tAc 'select count(*) from notes'), max id=$(P -d app_restored -tAc 'select max(id) from notes')"
ts "cutover: rename app -> app_broken, app_restored -> app"
P -q -c "select pg_terminate_backend(pid) from pg_stat_activity where datname in ('app','app_restored') and pid<>pg_backend_pid()" \
   -c "ALTER DATABASE app RENAME TO app_broken" -c "ALTER DATABASE app_restored RENAME TO app" >/dev/null
ts "cutover done"
T1=$(date +%s.%N)
sleep 8; kill $WP; sleep 1
ts "rows in app now: $(P -d app -tAc 'select count(*) from notes'), rows written into the broken db after the DELETE: $(P -d app_broken -tAc 'select count(*) from notes')"
echo "DELETE -> cutover: $(echo "$T1 - $T0" | bc 2>/dev/null || python -c "print(round($T1-$T0,1))") s"
