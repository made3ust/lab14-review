# RUNBOOK — Narxoz Shop (lab14ha, Local variant)

Owner: Esbolat Madiyar. Nobody needs to "call Aidar": everything below is a script or a command.

## 1. The database primary dies

### What happens automatically
`failover.sh` must be running next to the stack (`./failover.sh > failover.log &`).

| Step | What `failover.sh` does | Measured time (runs 4–5) |
|------|-------------------------|--------------------------|
| Detect | `pg_isready` against the primary's IP every second, max 1.5 s per check | 3 failed checks ≈ 8 s |
| Promote | `SELECT pg_promote(true, 30)` on `db-replica`, then checks `pg_is_in_recovery() = f` | ≈ 4 s |
| Repoint | `echo db-replica > config/db_host` (web nodes read it on every request, the writer on reconnect) | < 0.5 s |
| Fence | `docker compose kill db-primary` so the old primary can never take writes again (no split brain) | ≈ 1 s, after the repoint |

Measured RTO: about 13 s. Measured RPO: 0 rows in 5 of 5 drills (asynchronous replication, so it can be more than 0 under heavy load).

### What a human must still do (the next working day, not at 18:40)
1. Check that the failover happened: `cat config/db_host` says `db-replica`, and
   `docker compose exec -T db-replica psql -U postgres -tAc "select pg_is_in_recovery()"` says `f`.
2. **Find out why the old primary died** before you reuse it (disk, OOM, bad config?).
3. **Rebuild the old primary as the new replica.** Never just start it again: it has its own
   timeline and would be a second primary.
   ```bash
   docker compose rm -sf db-primary && docker volume rm lab14ha_pg-primary
   # then clone it from db-replica with pg_basebackup -R (same as db/replica-entrypoint.sh,
   # with -h db-replica), and start it as a standby.
   ```
   Until then the system has **no** database copy: one more failure means a restore from backup.
4. Start `failover.sh` again, watching the new primary (swap the names in the script or rebuild
   the stack in its original roles in a maintenance window: `docker compose down -v`,
   `echo db-primary > config/db_host`, `docker compose up -d`, then restore the newest dump; see section 3).

### How to check that it worked
```bash
./watch.sh http://localhost:8080/        # every line: 200 ... db=ok rows=N, rows growing
docker compose logs writer --tail 3      # "wrote id=..." lines again
./audit.sh                               # all PASS, exit 0
```

## 2. A zone (web container) dies
Nothing to do at once: HAProxy marks the zone DOWN after 2 failed health checks (~2 s) and
retries requests on another zone (`retries 3`, `option redispatch`). Three zones carry the peak
with any one of them lost. Afterwards: `docker compose up -d web-a` (or b / c) and check with
`docker compose logs lb | grep UP`.

## 3. Somebody deleted data (DELETE without WHERE)
Multi-AZ / the replica will NOT help: the delete is replicated in milliseconds.
1. Write down the UTC time of the delete. Stop the damage if the script is still running.
2. Take the newest dump that is older than the delete: `ls -1t backups/`.
3. Restore it into a new database, check the row count, then swap names
   (keeps the damaged database for forensics):
   ```bash
   docker compose exec -T db-primary createdb -U postgres -O app app_restored
   docker compose exec -T db-primary pg_restore -U postgres -d app_restored --no-owner --role=app < backups/<file>.dump
   docker compose exec -T db-primary psql -U postgres -tAc "select count(*) from notes" app_restored
   docker compose exec -T db-primary psql -U postgres -c "select pg_terminate_backend(pid) from pg_stat_activity where datname='app'" \
       -c "alter database app rename to app_broken" -c "alter database app_restored rename to app"
   ```
   `--role=app` matters: with `--no-owner` alone the tables belong to `postgres` and the app gets
   `permission denied` (found in the Task 4 drill).
4. Rows written between the dump and the delete are lost (RPO ≤ 2 min). Rows written after the
   delete are in `app_broken.notes`; copy them over if the business needs them.

## 4. A password leaked
Rotate it without downtime: change it in the database and rewrite the file **in place**
(`printf '%s\n' "$NEW" > secrets/<name>.txt`, never an editor that replaces the file: the bind
mount would keep the old inode). The web nodes read the file on every request; the writer and
the backup service read it on their next connection. For `replicator`, also run
`ALTER SYSTEM SET primary_conninfo = '... password=<new>'` + `SELECT pg_reload_conf()` on the replica.
Then `./audit.sh` must end with exit 0.
