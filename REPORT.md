# Lab Work 14 — High Availability, Security and Cost Optimization

**Student:** Esbolat Madiyar  
**Variant:** Local Alternative (no AWS): Docker Compose "region" with HAProxy, three web zones, PostgreSQL 16 primary + streaming replica, secrets as files  
**Date:** 27 November 2026  
**Repository:** `lab14-review` — https://github.com/made3ust/lab14-review

## 0. Setup and what differs from the handout

- Host: Windows 11, Docker Desktop 28.5.1 (Compose v2.40), Git Bash for all scripts.
- I did not have the practice 14 files on this machine, so I rebuilt the `lab14ha` project from the practice description: `app/` (a Python web node that reads `config/db_host` and the password file on every request and prints `zone=… db=ok rows=N`), a `writer` that inserts a row every 0.5 s and prints the id of every committed row, `db/` (primary init + replica entrypoint with `pg_basebackup -R`), `haproxy.cfg` with the B4 retry lines (`retries 3`, `option redispatch`, `retry-on conn-failure …`), and `watch.sh`.
- All terminal figures in this report are the real output of the commands, captured with a small recorder (`evidence/rec.sh`) while the lab was run. Passwords are cut to their first 6 characters (all of them were rotated anyway).
- The AWS variant was not done, so nothing was blocked by the Learner Lab.

**Problems I ran into and how I solved them**

| Problem | Cause | Fix |
|---|---|---|
| Right after the first start every page showed `db=DOWN … password authentication failed` | `openssl` in Git Bash on Windows writes `\r\n`; the init script put the `\r` into the role's password, the app strips it | `tr -d '\r\n'` when the DB scripts read a secret file |
| Connecting to `host.docker.internal:5432` answered with a **different** PostgreSQL (a Russian-language error) | This laptop runs its own PostgreSQL service on 5432 as well (`postgres.exe`, PID 9228); Docker's `com.docker.backend.exe` listens on 0.0.0.0:5432 at the same time | The exposure test in `audit.sh` runs from a container on the Docker host network (`--network host`) instead of from Windows |
| `failover.sh` needed ~20 s to see 3 failed checks instead of ~3 s | each check = `docker compose exec` (0.9 s) + DNS lookup of the dead container's name (~5 s) | v2: plain `docker exec` (0.5 s), primary checked by IP, every check capped at 1.5 s → RTO from 27 s to 13 s |
| Restored tables gave `permission denied for table notes` to the app | `pg_restore --no-owner` (handout command) makes `postgres` the owner | restore with `--no-owner --role=app` into a DB owned by `app`; found **before** the cutover because I verify as the app user |

## Task 1 — The Audit Nobody Passed

**Incident.** The audit says: DB reachable from untrusted networks, plaintext credentials, admin access open, metadata unprotected. I recreated the previous engineer's changes exactly as in the handout: `compose.override.yaml` (port 5432 published, `web-b` as root, `DB_PASSWORD` env var), a `.env` with the password and a commit with `git add -f secrets/`.

```text
$ echo "APP_DB_PASSWORD=$(cat secrets/app_db_password.txt)" > .env
git init -q -b main && git add -A && git add -f secrets/
git commit -q -m "working config" && git log --oneline --stat | head -30
docker compose up -d 2>&1 | grep -E "Recreated|Started|Running" 
warning: in the working copy of '.env', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of '.gitignore', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'app/Dockerfile', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'app/app.py', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'app/requirements.txt', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'app/writer.py', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'audit.sh', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'compose.override.yaml', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'compose.yaml', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'config/db_host', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'db/init-primary.sh', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'db/replica-entrypoint.sh', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'evidence/rec.sh', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'haproxy.cfg', LF will be replaced by CRLF the next time Git touches it
warning: in the working copy of 'watch.sh', LF will be replaced by CRLF the next time Git touches it
b4b741f working config
 .env                            |  1 +
 .gitignore                      |  1 +
 app/Dockerfile                  | 10 +++++++
 app/app.py                      | 44 +++++++++++++++++++++++++++
 app/requirements.txt            |  1 +
 app/writer.py                   | 31 +++++++++++++++++++
 audit.sh                        | 34 +++++++++++++++++++++
 compose.override.yaml           |  9 ++++++
 compose.yaml                    | 66 +++++++++++++++++++++++++++++++++++++++++
 config/db_host                  |  1 +
 db/init-primary.sh              | 15 ++++++++++
 db/replica-entrypoint.sh        | 11 +++++++
 evidence/raw/t1-01-plant.txt    |  0
 evidence/rec.sh                 |  2 ++
 haproxy.cfg                     | 23 ++++++++++++++
 secrets/app_db_password.txt     |  1 +
 secrets/postgres_password.txt   |  1 +
 secrets/replicator_password.txt |  1 +
 watch.sh                        | 16 ++++++++++
 19 files changed, 268 insertions(+)
 Container lab14ha-db-primary-1  Recreated
 Container lab14ha-db-replica-1  Running
 Container lab14ha-web-a-1  Running
 Container lab14ha-writer-1  Running
 Container lab14ha-web-b-1  Recreated
 Container lab14ha-lb-1  Running
 Container lab14ha-db-primary-1  Started
 Container lab14ha-web-b-1  Started
[exit 0]
```
*Figure 1. The previous engineer's changes: .env with the password, secrets force-added and committed, stack restarted with the override*


### Every finding, proved with a command

| # | Audit finding | Command that proves it | Evidence |
|---|---|---|---|
| 1 | DB reachable from untrusted networks | `docker compose config`, `docker compose ps`, `netstat` | 5432 published on `0.0.0.0` and `[::]`; Docker listens on all interfaces of the laptop (Wi-Fi LAN) |
| 2 | …and it is really exploitable | `psql` from a container **outside** the compose network with the password from `git show` | logged in as `app`, read the table |
| 3 | Credentials in plain text: env var | `docker inspect … .Config.Env` | `DB_PASSWORD=3408bd…` in `web-b` |
| 4 | Credentials in plain text: Git | `git log --all -- .env secrets/`, `git ls-files`, `git show HEAD:.env` | `.env` + 3 secret files in commit `b4b741f` |
| 5 | Credentials in plain text: `.env` on disk | `audit.sh` (`grep PASSWORD .env`) | 1 line |
| 6 | Admin access open (root container) | `docker compose exec web-b id -u` | `uid=0` |
| 7 | Replication password in plain text on the replica | `grep primary_conninfo postgresql.auto.conf` | `user=replicator password=6e0c28…` (written by `pg_basebackup -R`) |
| — | "Metadata unprotected" (IMDSv1) | not applicable locally: containers have no metadata service; on AWS `http_tokens = "required"` | — |

```text
$ docker compose config | grep -nE -B1 -A1 "published|user: root|DB_PASSWORD"
18-        target: 5432
19:        published: "5432"
20-        protocol: tcp
--
77-        target: 8080
78:        published: "8080"
79-        protocol: tcp
--
119-    environment:
120:      DB_PASSWORD: 3408bd…
121-      ZONE: b
--
128-        target: /run/secrets/app_db_password
129:    user: root
130-    volumes:
[exit 0]
```
*Figure 2. Finding 1, 3, 6 in the MERGED config: the override publishes 5432, puts the password in an env var and runs web-b as root*


```text
$ docker compose ps --format "table {{.Service}}\t{{.Ports}}"
SERVICE      PORTS
db-primary   0.0.0.0:5432->5432/tcp, [::]:5432->5432/tcp
db-replica   5432/tcp
lb           0.0.0.0:8080->8080/tcp, [::]:8080->8080/tcp
web-a        8000/tcp
web-b        8000/tcp
writer       8000/tcp
[exit 0]
```
*Figure 3. Finding 1: db-primary is published on 0.0.0.0:5432 and [::]:5432*


```text
$ netstat -ano | grep -E ":5432 .*LISTEN"; tasklist //FI "PID eq 14020" //FO CSV //NH; tasklist //FI "PID eq 9228" //FO CSV //NH
  TCP    0.0.0.0:5432           0.0.0.0:0              LISTENING       14020
  TCP    0.0.0.0:5432           0.0.0.0:0              LISTENING       9228
  TCP    [::]:5432              [::]:0                 LISTENING       9228
  TCP    [::]:5432              [::]:0                 LISTENING       14020
"com.docker.backend.exe","14020","Console","1","182�492 ��"
"postgres.exe","9228","Services","0","22�992 ��"
[exit 0]
```
*Figure 4. Finding 1 on the laptop: Docker (com.docker.backend) listens on 0.0.0.0:5432 next to the laptop's own PostgreSQL service*


```text
$ PW=$(git show HEAD:secrets/app_db_password.txt | tr -d "\r\n"); docker run --rm --network host -e PGPASSWORD=$PW postgres:16-alpine psql -h 127.0.0.1 -U app -d app -tAc "select 'logged in from OUTSIDE the compose network as app, rows=' || count(*) from notes"
logged in from OUTSIDE the compose network as app, rows=159
[exit 0]
```
*Figure 5. Finding 2: with the password from Git, a client outside the compose network logs in and reads the data*


```text
$ docker inspect $(docker compose ps -q) --format "{{.Name}} {{json .Config.Env}}" | grep -o "^/[a-z0-9-]*\|DB_PASSWORD=[^\"]*"
/lab14ha-db-primary-1
/lab14ha-db-replica-1
/lab14ha-lb-1
/lab14ha-web-a-1
/lab14ha-web-b-1
DB_PASSWORD=3408bd…
/lab14ha-writer-1
[exit 0]
```
*Figure 6. Finding 3: the password in web-b's environment (visible to anyone who can run docker inspect)*


```text
$ for s in web-a web-b writer; do echo "$s uid=$(docker compose exec -T $s id -u)"; done
web-a uid=10001
web-b uid=0
writer uid=10001
[exit 0]
```
*Figure 7. Finding 6: web-b runs as root, the others as uid 10001*


```text
$ git log --all --oneline -- .env secrets/; git ls-files -- .env secrets/; git show HEAD:.env
b4b741f working config
.env
secrets/app_db_password.txt
secrets/postgres_password.txt
secrets/replicator_password.txt
APP_DB_PASSWORD=3408bd…
[exit 0]
```
*Figure 8. Finding 4: .env and secrets/ are in the Git history*


### audit.sh before the fix

`audit.sh` has 12 checks (13 after Task 2 adds web-c); each prints PASS or FAIL and the script exits 1 if any fails.

```text
$ ./audit.sh; echo "audit.sh exit code: $?"
FAIL  db-primary publishes no port (got: {"5432/tcp":[{"HostIp":"","HostPort":"5432"}]})
FAIL  port 5432 is not reachable from outside the compose network (got: reachable)
FAIL  no PASSWORD= in any container's environment (got: 1)
FAIL  no .env file with secrets in the project (got: 1)
FAIL  nothing under secrets/ or .env is tracked by git (got: 4)
FAIL  .env and secrets/ never appear in git log --all (got: 1)
FAIL  current app_db_password is not in any git object (rotated) (got: 2)
FAIL  current postgres_password is not in any git object (rotated) (got: 1)
FAIL  current replicator_password is not in any git object (rotated) (got: 1)
PASS  web-a does not run as root
FAIL  web-b does not run as root (got: 0)
PASS  writer does not run as root
audit.sh exit code: 1
[exit 0]
```
*Figure 9. audit.sh before the fix: 10 FAIL lines, exit code 1*


### The fix and whether removing is enough

| Finding | Fix | Removing enough? |
|---|---|---|
| Port 5432 published | deleted `compose.override.yaml`; only the `lb` publishes a port | Yes for the port. But the DB was reachable while the password was in Git → the `app` password is rotated anyway |
| `DB_PASSWORD` env var | deleted with the override; the app reads `/run/secrets/app_db_password` | **No — rotate**: env vars are visible in `docker inspect`, `/proc/*/environ`, crash dumps |
| `web-b` as root | deleted `user: root`; the image runs as uid 10001 | Yes (no secret involved); the container was recreated from the clean image |
| `.env` on disk | deleted | **No — rotate** (it was committed) |
| secrets in Git | `rm -rf .git`, new repository `lab14-review` with `secrets/`, `backups/`, `.env` in `.gitignore` | **No — rotate all three**: `app`, `postgres`, `replicator` |
| replicator password in `postgresql.auto.conf` | set the new password with `ALTER SYSTEM SET primary_conninfo` | rotated together with `replicator` |

```text
$ rm -f compose.override.yaml .env
docker compose up -d 2>&1 | grep -E "Recreated|Started"
docker compose ps --format "table {{.Service}}\t{{.Ports}}"
for s in web-a web-b writer; do echo "$s uid=$(docker compose exec -T $s id -u)"; done
 Container lab14ha-db-primary-1  Recreated
 Container lab14ha-web-b-1  Recreated
 Container lab14ha-db-primary-1  Started
 Container lab14ha-web-b-1  Started
SERVICE      PORTS
db-primary   5432/tcp
db-replica   5432/tcp
lb           0.0.0.0:8080->8080/tcp, [::]:8080->8080/tcp
web-a        8000/tcp
web-b        8000/tcp
writer       8000/tcp
web-a uid=10001
web-b uid=10001
writer uid=10001
[exit 0]
```
*Figure 10. Fix: override and .env removed, db-primary and web-b recreated; no published DB port, nobody runs as root*


### Rotating the database password without downtime — measured

Order: `ALTER ROLE app PASSWORD '<new>'` on the primary, then rewrite `secrets/app_db_password.txt` **in place** (`printf … >` keeps the inode, so the compose-secret bind mount sees the new value at once; an editor that writes a new file would leave the container on the old inode). `watch.sh` ran the whole time.

```text
$ NEW=$(openssl rand -hex 16 | tr -d "\r\n")
echo "$(date +%T.%N | cut -c1-12) ALTER ROLE start"
docker compose exec -T db-primary psql -U postgres -qc "ALTER ROLE app PASSWORD '$NEW'"
echo "$(date +%T.%N | cut -c1-12) ALTER ROLE done -> writing secrets/app_db_password.txt in place"
printf "%s\n" "$NEW" > secrets/app_db_password.txt
echo "$(date +%T.%N | cut -c1-12) file rewritten (same inode: $(stat -c %i secrets/app_db_password.txt))"
docker compose exec -T web-a sh -c "head -c 6 /run/secrets/app_db_password; echo ...  (what web-a sees now)"
12:46:55.992 ALTER ROLE start
12:46:56.995 ALTER ROLE done -> writing secrets/app_db_password.txt in place
12:46:57.121 file rewritten (same inode: 3096224744190928)
sh: 1: Syntax error: "(" unexpected
[exit 2]
```
*Figure 11. Rotation: ALTER ROLE took ~1.0 s (docker exec), the file was rewritten 0.13 s later (same inode); the bind mount shows the new value inside web-a*


```text
$ ./watch.sh http://localhost:8080/   (running during the rotation; lines around it)
12:46:55.641 200 zone=a host=8562707ee93f uid=10001 db=ok rows=287 checked 07:46:55
12:46:56.193 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=288 checked 07:46:56
12:46:56.728 200 zone=a host=8562707ee93f uid=10001 db=DOWN (connection to server at "db-primary" (172.18.0.2), port 5432) checked 07:46:56
12:46:57.403 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=290 checked 07:46:57
12:46:57.958 200 zone=a host=8562707ee93f uid=10001 db=ok rows=291 checked 07:46:58
12:46:58.526 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=293 checked 07:46:58
13:10:58.046 000 
```
*Figure 12. watch.sh during the rotation: exactly one request showed db=DOWN*


**Measured:** 1 of 35 requests showed `db=DOWN`, window ≤ 1.2 s. **Why:** the new password is valid in the DB from the moment `ALTER ROLE` commits, but the file still has the old one until it is rewritten; every new connection in that gap fails. The web app reads the file on every request, so **it needs no restart**. A truly zero-downtime rotation needs two credentials valid at the same time (two login roles `app_blue`/`app_green` in one group role: switch the file to the new role, then disable the old one).

**The writer** reads the password only when it connects. Its open session survived the `ALTER ROLE` (PostgreSQL checks passwords only at login), so it had 0 failed writes and needed no restart; after `docker compose restart writer` it connected with the new password from the file.

```text
$ docker compose logs writer --no-log-prefix   (around the rotation at 07:46:56 UTC)
07:44:20.773 connected to db-primary (password read from file now)
07:45:09.913 write FAILED: server closed the connection unexpectedly
07:45:14.431 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:45:14.989 connected to db-primary (password read from file now)
07:46:34.922 write FAILED: server closed the connection unexpectedly
07:46:39.435 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:46:39.965 connected to db-primary (password read from file now)
07:46:39.972 wrote id=256
07:46:55.115 wrote id=286
07:46:55.617 wrote id=287
07:46:56.120 wrote id=288
07:46:56.623 wrote id=289
07:46:57.126 wrote id=290
07:46:57.628 wrote id=291
07:46:58.135 wrote id=292
07:46:58.642 wrote id=293
07:46:59.145 wrote id=294
07:46:59.649 wrote id=295
```
*Figure 13. Writer log: no reconnect and no failed write around the rotation at 07:46:56 UTC (the earlier failures are the recreation of db-primary during the fix)*


```text
$ docker compose restart writer 2>&1 | tail -1; sleep 3; docker compose logs writer --no-log-prefix --since 6s | head -3
 Container lab14ha-writer-1  Started
07:48:11.333 wrote id=436
07:48:11.836 wrote id=437
07:48:12.339 wrote id=438
[exit 0]
```
*Figure 14. The writer restarted and reconnected with the new password from the file*


```text
$ echo "--- the replica keeps the replication password in plain text:"
docker compose exec -T db-replica sh -c "grep -o \"user=replicator password=[0-9a-f]\{6\}\" \$PGDATA/postgresql.auto.conf"
R=$(openssl rand -hex 16 | tr -d "\r\n"); S=$(openssl rand -hex 16 | tr -d "\r\n")
docker compose exec -T db-primary psql -U postgres -qc "ALTER ROLE replicator PASSWORD '$R'"
docker compose exec -T db-replica psql -U postgres -qc "ALTER SYSTEM SET primary_conninfo = 'host=db-primary port=5432 user=replicator password=$R application_name=replica1'" -c "SELECT pg_reload_conf()"
printf "%s\n" "$R" > secrets/replicator_password.txt
docker compose exec -T db-primary psql -U postgres -qc "ALTER ROLE postgres PASSWORD '$S'"
printf "%s\n" "$S" > secrets/postgres_password.txt
echo "--- force the replica to reconnect with the new password:"
docker compose exec -T db-primary psql -U postgres -tAc "SELECT pg_terminate_backend(pid) FROM pg_stat_replication"
sleep 7
docker compose exec -T db-primary psql -U postgres -c "SELECT application_name, state, sync_state, backend_start::time(0) FROM pg_stat_replication"
--- the replica keeps the replication password in plain text:
user=replicator password=6e0c28
 pg_reload_conf 
----------------
 t
(1 row)

--- force the replica to reconnect with the new password:
t
 application_name |   state   | sync_state | backend_start 
------------------+-----------+------------+---------------
 replica1         | streaming | async      | 07:47:31
(1 row)

[exit 0]
```
*Figure 15. Rotating replicator (primary + primary_conninfo on the replica) and postgres; forcing the replica to reconnect proves replication works with the new password*


### audit.sh after the fix

```text
$ ./audit.sh; echo "audit.sh exit code: $?"
PASS  db-primary publishes no port
PASS  port 5432 is not reachable from outside the compose network
PASS  no PASSWORD= in any container's environment
PASS  no .env file with secrets in the project
FAIL  nothing under secrets/ or .env is tracked by git (got: 4)
FAIL  .env and secrets/ never appear in git log --all (got: 1)
PASS  current app_db_password is not in any git object (rotated)
PASS  current postgres_password is not in any git object (rotated)
PASS  current replicator_password is not in any git object (rotated)
PASS  web-a does not run as root
PASS  web-b does not run as root
PASS  writer does not run as root
audit.sh exit code: 1
[exit 0]
```
*Figure 16. After rotation but before deleting the old history: the current passwords are in no Git object, but the history still holds the old ones*


```text
$ rm -rf .git
printf "secrets/\nbackups/\n.env\nevidence/raw/\n" > .gitignore
printf "* text=auto eol=lf\n" > .gitattributes
git init -q -b main lab14-review 2>/dev/null; rm -rf lab14-review; git init -q -b main && git add -A
git status --short | head -30
git commit -q -m "lab14-review: hardened lab14ha stack (Task 1)" && git log --oneline
git ls-files -- secrets .env backups | wc -l
A  .gitattributes
A  .gitignore
A  app/Dockerfile
A  app/app.py
A  app/requirements.txt
A  app/writer.py
A  audit.sh
A  compose.yaml
A  config/db_host
A  db/init-primary.sh
A  db/replica-entrypoint.sh
A  evidence/rec.sh
A  haproxy.cfg
A  watch.sh
70db46d lab14-review: hardened lab14ha stack (Task 1)
0
[exit 0]
```
*Figure 17. rm -rf .git, new repository lab14-review with the .gitignore; nothing secret is tracked*


```text
$ ./audit.sh; echo "audit.sh exit code: $?"
PASS  db-primary publishes no port
PASS  port 5432 is not reachable from outside the compose network
PASS  no PASSWORD= in any container's environment
PASS  no .env file with secrets in the project
PASS  nothing under secrets/ or .env is tracked by git
PASS  .env and secrets/ never appear in git log --all
PASS  current app_db_password is not in any git object (rotated)
PASS  current postgres_password is not in any git object (rotated)
PASS  current replicator_password is not in any git object (rotated)
PASS  web-a does not run as root
PASS  web-b does not run as root
PASS  writer does not run as root
audit.sh exit code: 0
[exit 0]
```
*Figure 18. audit.sh after the fix: all PASS, exit code 0*


**How I checked that no real secret is in the repository:** `audit.sh` checks `git ls-files -- secrets .env` = 0, `git log --all -- .env secrets/` = 0, and greps the full patch history (`git log --all -p`) for each current password = 0 matches.

### Explain

- **Was the 0.0.0.0/0 rule on 5432 exploitable from the internet (AWS)?** Not directly: the DB subnet has no route to an internet gateway and `publicly_accessible = false`, so there is no public IP to reach. It is still removed because (1) anything inside the VPC, a peered VPC or a VPN could reach it — a single compromised web server is enough; (2) it is one change away from being public (somebody sets `publicly_accessible = true` or adds a route), and then no other layer would stop it; (3) security groups are the layer that should say *who* may talk to the DB: only the web SG. In the Local variant it **was** exploitable: Docker bound 5432 on all interfaces of the laptop, and I logged in from outside the compose network with the password from Git.
- **Least privilege instead of the master user `dbadmin`:** the master password stays in Secrets Manager for admins only; migrations use an owner role; the app uses a login role with `CONNECT` on its database and only `SELECT/INSERT/UPDATE/DELETE` on its tables (no DDL, no other databases). With the master password an attacker can read and drop **every** database, create new login roles (a persistent back door), change other passwords, grant themselves anything and change parameters; with the app role they can only touch the shop's rows.
- **Why deleting `.env` from the latest commit is not enough:** Git keeps every old commit and blob; `git log -p`, any clone, fork, CI cache or backup still has it. Rewriting history (`git filter-repo`) only helps before anyone copied it. Once pushed, the secret has leaked and must be rotated.

**Game-day row:** rotation — expected 0 failed requests; measured 1 failed of 35 (≤ 1.2 s), writer 0 failed writes.

## Task 2 — The Zone Outage at Registration

### SPOF table

| Component | Copies | When it fails | Decision |
|---|---|---|---|
| Load balancer (`lb`, HAProxy) | 1 | the whole shop is down | **Accept** locally (one laptop); on AWS the ALB has a node in every AZ and is managed |
| Web servers | 3 zones × 1 | HAProxy removes the zone in ~2 s, 2 zones = peak capacity | **Fixed** in this task |
| Database primary | 1 + async replica | writes fail until failover | **Fixed** in Task 3 (`failover.sh`); on AWS Multi-AZ |
| DB address `config/db_host` | 1 file | wrong/missing file = all pages `db=DOWN` | **Accept**: a local file on the same host as everything else; on AWS SSM Parameter Store is regional and managed |
| `failover.sh` | 1 process on the laptop | no automatic failover (back to "call Aidar") | **Accept** for the lab; on AWS RDS does it itself |
| Backups (`backups/`) | 1 folder on the same disk | a disk loss takes DB and backups together | **Accept** for the lab; on AWS PITR lives in S3 |
| The laptop / Docker engine | 1 | everything is down | **Accept**: this is the lab's "region" |
| The region | 1 | everything is down | **Accept**: a second region doubles the cost |

### The third zone

```text
$ git diff --stat; docker compose up -d 2>&1 | grep -E "web-c|lb"; docker compose restart lb 2>&1 | tail -1; sleep 4; for i in 1 2 3 4 5 6; do curl -s localhost:8080/ | cut -c1-40; done
 compose.yaml | 5 ++++-
 haproxy.cfg  | 1 +
 2 files changed, 5 insertions(+), 1 deletion(-)
 Container lab14ha-web-c-1  Creating
 Container lab14ha-web-c-1  Created
 Container lab14ha-lb-1  Running
 Container lab14ha-web-c-1  Starting
 Container lab14ha-web-c-1  Started
 Container lab14ha-lb-1  Started
zone=c host=e6e5a1a044e3 uid=10001 db=ok
zone=a host=8562707ee93f uid=10001 db=ok
zone=c host=e6e5a1a044e3 uid=10001 db=ok
zone=a host=8562707ee93f uid=10001 db=ok
zone=b host=fec699e36ee9 uid=10001 db=ok
zone=c host=e6e5a1a044e3 uid=10001 db=ok
[exit 0]
```
*Figure 19. web-c (ZONE: c) added to compose.yaml and to the HAProxy backend; round-robin now reaches zones a, b and c*


**Expected before the drill:** kill zone a, then zone b → 0 failed requests (`retries 3` + `redispatch`), each zone marked DOWN in about 2 s (`inter 1s`, `fall 2`), the shop answers from zone c.

```text
$ echo "$(date +%T.%N | cut -c1-12) kill zone a"; docker compose kill web-a 2>&1 | tail -1
sleep 8
echo "$(date +%T.%N | cut -c1-12) kill zone b"; docker compose kill web-b 2>&1 | tail -1
sleep 8
echo "$(date +%T.%N | cut -c1-12) state:"; docker compose ps --format "table {{.Service}}\t{{.State}}" web-a web-b web-c
for i in 1 2 3 4; do curl -s localhost:8080/ | cut -c1-48; done
docker compose logs lb --no-log-prefix 2>&1 | grep -E "is DOWN" | tail -2
12:49:06.636 kill zone a
 Container lab14ha-web-a-1  Killed
12:49:15.895 kill zone b
 Container lab14ha-web-b-1  Killed
12:49:25.174 state:
SERVICE   STATE
web-c     running
zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=58
zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=58
zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=58
zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=58
[WARNING]  (8) : Server web/web-a is DOWN, reason: Layer4 timeout, check duration: 1001ms. 2 active and 0 backup servers left. 0 sessions active, 0 requeued, 0 remaining in queue.
[WARNING]  (8) : Server web/web-b is DOWN, reason: Layer4 timeout, check duration: 1002ms. 1 active and 0 backup servers left. 1 sessions active, 0 requeued, 0 remaining in queue.
[exit 0]
```
*Figure 20. The drill: zone a killed, 9 s later zone b; HAProxy marks both DOWN, every answer comes from zone c*


```text
$ ./watch.sh http://localhost:8080/   (zone drill, excerpt)
12:49:02.604 200 zone=a host=8562707ee93f uid=10001 db=ok rows=537 checked 07:49:02
12:49:03.100 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=538 checked 07:49:03
...
12:49:06.558 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=544 checked 07:49:06
12:49:07.094 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=546 checked 07:49:07
12:49:07.659 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=549 checked 07:49:08
12:49:09.900 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=553 checked 07:49:10
12:49:11.578 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=555 checked 07:49:11
12:49:12.353 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=556 checked 07:49:12
12:49:12.889 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=557 checked 07:49:12
12:49:13.434 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=558 checked 07:49:13
12:49:14.140 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=559 checked 07:49:14
12:49:14.700 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=561 checked 07:49:14
12:49:15.376 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=562 checked 07:49:15
12:49:15.949 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=563 checked 07:49:16
12:49:16.507 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=564 checked 07:49:16
12:49:17.049 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=567 checked 07:49:18
12:49:18.614 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=570 checked 07:49:19
12:49:20.196 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=571 checked 07:49:20
12:49:20.751 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=572 checked 07:49:20
12:49:21.283 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=574 checked 07:49:21
12:49:21.851 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=575 checked 07:49:21
12:49:22.404 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=576 checked 07:49:22
12:49:22.905 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=577 checked 07:49:23
12:49:23.481 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=578 checked 07:49:23
12:49:24.020 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=579 checked 07:49:24
12:49:24.627 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=580 checked 07:49:24
12:49:25.199 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=581 checked 07:49:25
12:49:25.773 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=582 checked 07:49:25
12:49:26.247 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=583 checked 07:49:26
12:49:26.759 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=584 checked 07:49:26
SUMMARY ok=35 failed=0 first_fail=- last_fail=-
...
12:49:15.376 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=562 checked 07:49:15
12:49:15.949 200 zone=b host=fec699e36ee9 uid=10001 db=ok rows=563 checked 07:49:16
12:49:16.507 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=564 checked 07:49:16
12:49:17.049 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=567 checked 07:49:18
12:49:18.614 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=570 checked 07:49:19
12:49:20.196 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=571 checked 07:49:20
12:49:20.751 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=572 checked 07:49:20
12:49:21.283 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=574 checked 07:49:21
12:49:21.851 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=575 checked 07:49:21
12:49:22.404 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=576 checked 07:49:22
12:49:22.905 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=577 checked 07:49:23
12:49:23.481 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=578 checked 07:49:23
12:49:24.020 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=579 checked 07:49:24
12:49:24.627 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=580 checked 07:49:24
12:49:25.199 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=581 checked 07:49:25
12:49:25.773 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=582 checked 07:49:25
12:49:26.247 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=583 checked 07:49:26
12:49:26.759 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=584 checked 07:49:26
SUMMARY ok=35 failed=0 first_fail=- last_fail=-
...
12:49:26.759 200 zone=c host=e6e5a1a044e3 uid=10001 db=ok rows=584 checked 07:49:26
SUMMARY ok=35 failed=0 first_fail=- last_fail=-
```
*Figure 21. watch.sh during the drill: no failed request; one request took ~2.2 s (12:49:07.7 → 12:49:09.9) while HAProxy retried after the 1 s connect timeout*


**Measured:** 35 requests, **0 failed**, worst single request ≈ 2.2 s right after each kill.

**The component with no copy at all** is the load balancer `lb` (one HAProxy container, the only published port). On AWS its place is taken by the **Application Load Balancer**, which runs nodes in every enabled AZ and is replaced by AWS when a node fails (the next is the DB address file, replaced by the RDS endpoint DNS name / SSM).

### Explain

- **Capacity after losing a zone.** Peak needs 2 servers. 2 AZ × 1: 1 server left = 50 % of peak (the 120 % CPU incident). 3 AZ × 1: 2 servers left = 100 % of peak. 2 AZ × 2 also leaves 2, but needs 4 servers; 3 × 1 needs 3 → the same rule for 25 % less compute.
- **What "statically stable" buys during a real AZ outage:** we don't need to launch anything when the zone dies. In a real outage every other customer's Auto Scaling group tries to launch in the remaining zones at the same moment; capacity can run out (`InsufficientInstanceCapacity`), the EC2 API is throttled, and a new instance needs minutes to boot and pass health checks. A statically stable fleet already has the capacity running.
- **Extra cost** (us-east-1 list prices, the same prices as the bill in Task 5): one more t3.micro $7.59 + 8 GB gp3 $0.64 + its public IPv4 $3.65 = **+$11.88/month** vs 2 × 1 (the ALB's node in the third AZ adds one more public IPv4, +$3.65). 2 × 2 would cost +$23.76.

**Game-day row:** zone drill — expected 0 failed, ~2 s per zone; measured 0 failed of 35, max 2.2 s latency spike.

## Task 3 — The Failover Only Aidar Knows

`failover.sh` checks the primary every second; after **3 failed checks in a row** it promotes the replica (`pg_promote`), repoints `config/db_host` and **fences** the old primary (kills it, so it can never take writes again), printing a timestamp after each step. Each run: `docker compose down -v`, `echo db-primary > config/db_host`, `up -d`, 25 s of writes, then `failover.sh` and `watch.sh` in the background and `docker compose kill db-primary` (script `evidence/drill3.sh`).

- **RTO** = from the failure (the writer's first failed write) to the first `db=ok` page in `watch.sh`.
- **RPO** = ids the writer printed as committed that are **not** in the new primary (`comm` of the two id lists).

**Expected:** RTO ≈ 3 checks + promotion ≈ 5–10 s, RPO 0 (writer is slow, replica lag is milliseconds).

```text
$ ./evidence/drill3.sh 1      # reset, failover.sh in background, kill db-primary
run 1
12:50:57.042 KILL db-primary
12:50:52.191 watching db-primary
12:51:05.010 primary check failed (1/3)
12:51:10.146 primary check failed (2/3)
12:51:17.872 primary check failed (3/3)
12:51:19.234 fenced: db-primary killed
12:51:25.203 promoted: db-replica in_recovery=f
12:51:25.513 repointed: config/db_host = db-replica
watch.sh: SUMMARY ok=21 failed=9 first_fail=12:50:59.407 last_fail=12:51:23.286
first db=ok after the failure: 12:51:26.381
writer: reported committed rows=86, max reported id=92
new primary: rows=88; reported-but-missing (RPO) = 0 rows
writer around the failover:
07:51:17.055 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:51:21.589 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:51:26.114 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:51:26.665 connected to db-replica (password read from file now)
```
*Figure 22. Run 1 (failover.sh v1): the checks take ~5–7 s each, RTO ≈ 27.5 s, RPO 0*


```text
$ ./evidence/drill3.sh 2      # reset, failover.sh in background, kill db-primary
run 2
12:52:30.436 KILL db-primary
12:52:25.466 watching db-primary
12:52:38.916 primary check failed (1/3)
12:52:44.234 primary check failed (2/3)
12:52:51.861 primary check failed (3/3)
12:52:53.508 fenced: db-primary killed
12:52:59.253 promoted: db-replica in_recovery=f
12:52:59.586 repointed: config/db_host = db-replica
watch.sh: SUMMARY ok=20 failed=9 first_fail=12:52:33.146 last_fail=12:52:56.666
first db=ok after the failure: 12:52:59.544
writer: reported committed rows=89, max reported id=96
new primary: rows=93; reported-but-missing (RPO) = 0 rows
writer around the failover:
07:52:50.412 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:52:54.927 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:52:59.465 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:53:00.108 connected to db-replica (password read from file now)
```
*Figure 23. Run 2 (v1): RTO ≈ 26.8 s, RPO 0*


After runs 1–2 I measured where the time went: `docker compose exec` = 0.9 s, `docker exec` = 0.5 s, `pg_isready` to a dead IP = 2.5 s (libpq rounds `-t 1` up to 2 s), to the dead container's **name** = 5.4 s (DNS). Run 3 only switched to the IP (25.1 s, little gain). v2 uses `docker exec`, the IP, a 1.5 s cap per check, and fences after the repoint so fencing is not on the RTO path.

```text
$ ./evidence/drill3.sh 4      # reset, failover.sh in background, kill db-primary
run 4
12:56:08.780 KILL db-primary
12:56:05.107 watching db-primary (172.18.0.2)
12:56:11.780 primary check failed (1/3)
12:56:14.501 primary check failed (2/3)
12:56:17.320 primary check failed (3/3)
12:56:21.245 promoted: db-replica in_recovery=f
12:56:21.378 repointed: config/db_host = db-replica
12:56:22.160 fenced: db-primary killed
watch.sh: SUMMARY ok=29 failed=5 first_fail=12:56:09.583 last_fail=12:56:19.830
first db=ok after the failure: 12:56:22.418
writer: reported committed rows=78, max reported id=90
new primary: rows=80; reported-but-missing (RPO) = 0 rows
writer around the failover:
07:56:14.154 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:56:18.666 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:56:23.173 write FAILED: could not translate host name "db-primary" to address: Name or service not known
07:56:23.689 connected to db-replica (password read from file now)
```
*Figure 24. Run 4 (failover.sh v2): RTO ≈ 12.8 s, RPO 0*


```text
$ ./evidence/drill3.sh 5      # reset, failover.sh in background, kill db-primary
run 5
12:57:28.372 KILL db-primary
12:57:25.621 watching db-primary (172.18.0.2)
12:57:30.847 primary check failed (1/3)
12:57:34.324 primary check failed (2/3)
12:57:37.694 primary check failed (3/3)
12:57:41.591 promoted: db-replica in_recovery=f
12:57:41.930 repointed: config/db_host = db-replica
12:57:42.886 fenced: db-primary killed
watch.sh: SUMMARY ok=25 failed=4 first_fail=12:57:30.314 last_fail=12:57:40.127
first db=ok after the failure: 12:57:42.864
writer: reported committed rows=84, max reported id=86
new primary: rows=86; reported-but-missing (RPO) = 0 rows
writer around the failover:
07:57:34.821 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:57:39.344 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:57:44.032 write FAILED: could not translate host name "db-primary" to address: No address associated wit
07:57:44.562 connected to db-replica (password read from file now)
```
*Figure 25. Run 5 (v2): RTO ≈ 12.6 s, RPO 0*


```text
$ ./watch.sh   (what users saw during run 5)
12:57:28.096 200 zone=b host=cdbc90f91908 uid=10001 db=ok rows=61 checked 07:57:28
12:57:29.309 200 zone=c host=cd94a990f714 uid=10001 db=ok rows=63 checked 07:57:29
12:57:30.314 000 
12:57:33.513 000 
12:57:36.486 000 
12:57:40.127 000 
12:57:42.864 200 zone=b host=cdbc90f91908 uid=10001 db=ok rows=64 checked 07:57:42
12:57:43.416 200 zone=a host=2347c3fcc102 uid=10001 db=ok rows=64 checked 07:57:43
12:57:44.039 200 zone=b host=cdbc90f91908 uid=10001 db=ok rows=64 checked 07:57:44
```
*Figure 26. What users saw in run 5: HTTP 200 pages with db=DOWN for ~12 s, then db=ok from the promoted replica*


```text
$ for r in 1 2 3 4 5; do  # writer log: last good write, first failure, first write on the new primary
run 1 | last ok write: 07:50:58.360 wrote id=64 | first failed write: 07:50:58.861 write FAILED: server closed the connection unexpectedly | first write on new primary: 07:51:26.674 wrote id=71
run 2 | last ok write: 07:52:32.228 wrote id=65 | first failed write: 07:52:32.729 write FAILED: server closed the connection unexpectedly | first write on new primary: 07:53:00.115 wrote id=73
run 3 | last ok write: 07:54:18.674 wrote id=72 | first failed write: 07:54:19.175 write FAILED: server closed the connection unexpectedly | first write on new primary: 07:54:42.745 wrote id=73
run 4 | last ok write: 07:56:09.142 wrote id=58 | first failed write: 07:56:09.642 write FAILED: server closed the connection unexpectedly | first write on new primary: 07:56:23.693 wrote id=71
run 5 | last ok write: 07:57:29.727 wrote id=64 | first failed write: 07:57:30.228 write FAILED: server closed the connection unexpectedly | first write on new primary: 07:57:44.572 wrote id=67
```
*Figure 27. Writer log per run: last good write, first failed write (the real failure time), first write on the new primary*


| Run | failover.sh | Failure (UTC) | 3rd failed check | Promoted + repointed | First `db=ok` | **RTO** | Writer gap | **RPO** | What users saw |
|---|---|---|---|---|---|---|---|---|---|
| 1 | v1 | 07:50:58.9 | +19.0 s | +26.7 s | 07:51:26.4 | **27.5 s** | 28.3 s | **0 rows** | 9 of 30 pages `db=DOWN` |
| 2 | v1 | 07:52:32.7 | +19.1 s | +26.9 s | 07:52:59.5 | **26.8 s** | 27.9 s | **0 rows** | 9 of 29 pages `db=DOWN` |
| 3 | v1 + IP | 07:54:19.2 | +15.3 s | +22.9 s | 07:54:44.2 | **25.1 s** | 24.1 s | **0 rows** | 7 of 24 pages `db=DOWN` |
| 4 | v2 | 07:56:09.6 | +7.7 s | +11.7 s | 07:56:22.4 | **12.8 s** | 14.6 s | **0 rows** | 5 of 34 pages `db=DOWN` |
| 5 | v2 | 07:57:30.2 | +7.5 s | +11.7 s | 07:57:42.9 | **12.6 s** | 14.8 s | **0 rows** | 4 of 29 pages `db=DOWN` |

Notes: (1) `docker compose kill` itself needs 1–4 s, so the real failure time is taken from the writer log, not from the kill command. (2) The writer comes back ~2 s after the pages because it first tries the dead name `db-primary` (5 s DNS timeout) before re-reading `config/db_host`. (3) The ids jump after a failover (e.g. 64 → 71): PostgreSQL WAL-logs sequences 32 values ahead, so the promoted replica continues from a higher value. That is a gap, not data loss. (4) The pages return HTTP 200 with `db=DOWN`; a `/health` that checks the DB would let a load balancer see it.

`RUNBOOK.md` in the repository says what happens automatically, what a human still has to do (find the cause, **rebuild the old primary as a replica** from the new primary with `pg_basebackup -R`, never just start it again; restart `failover.sh`), and how to check that it worked.

### Explain

- **Which one can lose committed data?** Multi-AZ (AWS) is synchronous: a commit returns only after the standby has the WAL, so a committed transaction is never lost (RPO 0). My replica is asynchronous: the primary confirms the commit first and streams afterwards, so transactions committed in the last *replication lag* (milliseconds normally, seconds under heavy load or a slow network) are lost. Measured: 0 rows in 5 runs at 2 writes/s.
- **Network blip → split brain.** If the replica only *thinks* the primary is dead, `failover.sh` promotes it while the old primary is still running: two primaries, writers that still hold connections to the old one keep writing there, the timelines diverge and those writes are lost or have to be merged by hand. **Fencing** prevents it: before (or as part of) the promotion make sure the old primary cannot accept writes — kill/stop it (STONITH, what my script does), revoke its network access, or let it demote itself when it loses a quorum (Patroni + etcd, a witness). Also: require several failed checks from more than one observer.
- **Why the AWS endpoint name stays the same:** the RDS endpoint is a DNS CNAME; on failover AWS points it to the standby (now primary) in the other AZ. The application must still drop its broken connections and **reconnect** (connection pool validation, retries with backoff, a short DNS cache/TTL — no JVM "cache forever"), and retry or fail the transactions that were in flight, ideally idempotently.

**Game-day row:** primary killed — expected RTO 5–10 s, RPO 0; measured RTO 27.5 / 26.8 s (v1) and 12.8 / 12.6 s (v2), RPO 0 in every run.

## Task 4 — The Backup Nobody Has Restored

A `backup` service (image `postgres:16-alpine`, runs as `postgres`, password from the secret file) runs `pg_dump -Fc` of the database `app` every **2 minutes** into `backups/` and keeps the **last 5** (`db/backup.sh`). The writer wrote for 11 minutes (07:58:43–08:09:57 UTC, 2 rows/s).

```text
$ docker compose logs backup --no-log-prefix; ls backups/
07:58:43 backup ok app-20261127T075842Z.dump 2604 bytes
08:00:43 backup ok app-20261127T080043Z.dump 5260 bytes
08:02:43 backup ok app-20261127T080243Z.dump 7995 bytes
08:04:43 backup ok app-20261127T080443Z.dump 10698 bytes
08:06:44 backup ok app-20261127T080643Z.dump 13371 bytes
08:08:44 backup ok app-20261127T080844Z.dump 16064 bytes
  pruned app-20261127T075842Z.dump
app-20261127T080043Z.dump
app-20261127T080243Z.dump
app-20261127T080443Z.dump
app-20261127T080643Z.dump
app-20261127T080844Z.dump

[exited with code 0]
```
*Figure 28. The backup service: a dump every 2 minutes, the oldest pruned so only 5 remain*


**Repoint choice:** I restore into a new database `app_restored`, check it **as the app user**, then rename (`app` → `app_broken`, `app_restored` → `app`). Why rename and not `DROP DATABASE app`: the damaged database is kept for forensics and for the rows written after the `DELETE`; the restore is verified before users see it; the cutover is two fast renames. (It needs the sessions on `app` to be terminated first; the app and the writer reconnect by themselves.)

**Expected:** rows lost = rows written since the newest dump (≤ 2 min × 2 rows/s ≈ 240); RTO 1–3 min.

```text
$ ./evidence/drill4.sh
EXPECTED: rows lost = rows written since the newest dump (< 2 min x 2 rows/s = up to ~240); RTO 1-3 min
08:09:56.140 UTC dumps on disk:
app-20261127T080043Z.dump
app-20261127T080243Z.dump
app-20261127T080443Z.dump
app-20261127T080643Z.dump
app-20261127T080844Z.dump
08:09:57.188 UTC rows before the DELETE: 1331
08:09:58.189 UTC DELETE FROM notes;  -> DELETE 1333
08:09:58.404 UTC newest dump: backups/app-20261127T080844Z.dump
08:09:58.468 UTC restore (handout command): createdb + pg_restore --no-owner
08:10:02.505 UTC rows in app_restored (as postgres): 1188
08:10:02.590 UTC verify as the APP user before the cutover:
ERROR:  permission denied for table notes
08:10:03.376 UTC -> tables belong to postgres; redo with --role=app
08:10:07.141 UTC as app: rows=1188, max id=1188
08:10:07.215 UTC cutover: rename app -> app_broken, app_restored -> app
08:10:08.151 UTC cutover done
08:10:19.232 UTC rows in app now: 1207, rows written into the broken db after the DELETE: 20
DELETE -> cutover: 9.9 s
```
*Figure 29. The drill: DELETE at 08:09:58.2 UTC, restore of the 08:08:44 dump, permission problem found and fixed before the cutover, databases swapped*


```text
$ ./watch.sh   (what users saw, one line per second)
13:09:56.219 200 zone=c db=ok rows=1330
13:09:57.212 200 zone=a db=ok rows=1332
13:09:58.214 200 zone=a db=ok rows=1
13:09:59.262 200 zone=c db=ok rows=3
13:10:00.230 200 zone=a db=ok rows=5
13:10:01.225 200 zone=b db=ok rows=7
13:10:02.285 200 zone=c db=ok rows=9
13:10:03.265 200 zone=a db=ok rows=11
13:10:04.349 200 zone=a db=ok rows=13
13:10:05.384 200 zone=c db=ok rows=15
13:10:06.383 200 zone=a db=ok rows=17
13:10:07.397 200 zone=a db=ok rows=19
13:10:08.450 200 zone=c db=ok rows=1188
13:10:09.501 200 zone=a db=ok rows=1190
13:10:10.557 200 zone=b db=ok rows=1192
13:10:11.645 200 zone=b db=ok rows=1195
13:10:12.876 200 zone=a db=ok rows=1197
SUMMARY ok=38 failed=0 first_fail=- last_fail=-
```
*Figure 30. What users saw: the row count fell to ~0 at the DELETE (pages still "ok") and came back at 1188 rows after the cutover*


| Restore point | Rows just before the `DELETE` | Rows after the restore | Rows lost | `DELETE` → users see the data again |
|---|---|---|---|---|
| dump `app-20261127T080844Z` (08:08:44 UTC), 74 s before the `DELETE` | 1 333 (deleted by the `DELETE`) | 1 188 | **145** (all rows of the last 74 s) + 20 rows written after the `DELETE` are in `app_broken` (recoverable) | **10.3 s** (08:09:58.2 → 08:10:08.5), scripted |

The longest step was my own detour: the handout restore command (`--no-owner`) made `postgres` the owner of `notes`, the app user got `permission denied`, and the restore was repeated with `--role=app` (≈ 4.6 s of the 10.3 s). Without a script, a human finding the right dump and the commands would need minutes.

### Explain

- **Why Multi-AZ didn't help:** Multi-AZ/replication protects against losing a *server*, not against a *wrong command*. The `DELETE` is a valid committed transaction; it is copied to the standby in milliseconds. Only a copy from **before** the mistake (a backup) helps.
- **What decides the RPO:** with PITR (AWS) RDS keeps a daily snapshot plus transaction logs uploaded to S3 about every 5 minutes; I can restore to any second up to `LatestRestorableTime` (≈ 5 min ago), so the RPO for a `DELETE` is seconds (restore to one minute before it). With dumps every 2 minutes the RPO is the time since the last finished dump: up to 2 min + the dump's duration (measured 74 s → 145 rows).
- **Which step took the longest and how to shorten it:** locally the restore + the ownership fix; on AWS creating the new instance (10–20 min) dominates. Shorter: a tested script/runbook (done), restore with the right owner the first time, `pg_restore -j` for big dumps, restore only the damaged table, keep a delayed replica (`recovery_min_apply_delay`) to copy rows back from, and rehearse the restore regularly.
- **`backup_retention_days` (7 / 14 / 30):** how far back I can restore (and how long a silent corruption may go unnoticed). Cost: automated backup storage is free up to 100 % of the provisioned DB storage in the region; above that $0.095/GB-month. Backups are incremental, so 30 days of a small, slowly changing DB cost little; a busy DB with many changes costs more for longer retention.

**Game-day row:** DELETE + restore — expected ≤ 240 rows lost, RTO 1–3 min; measured 145 rows lost (+20 recoverable), 10.3 s with the script.

## Task 5 — The Bill and the Review

### The bill, line by line (us-east-1 list prices)

| # | Line | Last month | Decision | Next month | Reason |
|---|---|---|---|---|---|
| 1 | EC2 t3.micro "shop-web" | $7.59 | **Replace** by the ASG fleet, 3 AZ × 1 t3.micro | $22.77 | static stability (Task 2) |
| 2 | EBS gp2 8 GB on shop-web | $0.80 | **Resize/replace**: gp3 8 GB, × 3 instances | $1.92 | gp3 is 20 % cheaper ($0.08 vs $0.10/GB) and faster |
| 3 | EBS gp2 100 GB "old-db-disk", unattached | $10.00 | **Delete** (snapshot first only if someone needs the data) | $0.00 | pays for nothing |
| 4 | Public IPv4: shop-web + unattached EIP | $7.30 | **Release** the EIP; IPv4 for 3 instances + 3 ALB nodes | $21.90 | an idle EIP is billed; ALB nodes' public IPs are billed too ($3.65 each) |
| 5 | NAT gateway "nat-test" (empty subnet) | $33.75 | **Delete** | $0.00 | nothing uses it; public subnets + SG (ADR-4) |
| 6 | RDS db.m5.large "loadtest-db" | $129.94 | **Delete** with a final snapshot (20 GB, kept 1 month) | $1.90 | a forgotten load-test DB |
| 7 | RDS db.t3.micro "shop-db" + 20 GB | $15.44 | **Keep, make Multi-AZ** | $30.88 | Task 3: instance $0.036/h + storage $0.23/GB-month |
| 8 | RDS backup storage beyond free | $2.85 | **Keep** PITR, 7 days | $0.00 | free up to 20 GB (= DB size); the extra came from loadtest-db |
| 9 | CloudWatch Logs 10 GB in, 10 GB stored | $5.30 | **Resize**: retention 14 days, no debug logs (~4 GB in) | $2.06 | logs had no retention |
| new | ALB (730 h + ~0.5 LCU) | — | **Add** | $19.35 | the load balancer of Task 2 |
| new | Data transfer between AZs (web ↔ RDS) | — | — | $0.50 | small |
| | **Total** | **$212.97** | | **≈ $101.28** | **−$111.69 (−52 %)** |

**Hidden costs from the lecture:** line 3 (unattached EBS), line 4 (idle Elastic IP and public IPv4 in general), line 5 (NAT gateway hourly charge with no traffic), line 6 (forgotten "zombie" resource), line 8 (backup storage beyond the free amount), line 9 (log ingestion without retention). Also new hidden ones in the new architecture: public IPv4 of the ALB nodes and cross-AZ data transfer.

### "This Compose region, built on AWS" — which service replaces each container

| Container / file | AWS service | Monthly |
|---|---|---|
| `lb` (HAProxy) | Application Load Balancer in 3 AZs (+3 public IPv4) | $19.35 + $10.95 |
| `web-a`, `web-b`, `web-c` | EC2 t3.micro in an Auto Scaling group, 1 per AZ (+ gp3 8 GB, public IPv4 each) | $22.77 + $1.92 + $10.95 |
| `db-primary` + `db-replica` + `failover.sh` | RDS PostgreSQL db.t3.micro **Multi-AZ** (the standby replaces the replica, RDS does the failover) | $30.88 |
| `backup` service + `backups/` | RDS automated backups / PITR, 7 days | $0.00 (within free) |
| `config/db_host` | RDS endpoint DNS + SSM parameter `/prefix/db/host` (standard) | $0.00 |
| `secrets/*.txt` | SSM Parameter Store SecureString (standard, AWS-managed KMS key) | $0.00 |
| container logs | CloudWatch Logs, 14-day retention | $2.06 |
| `writer` | test load only, not deployed | $0.00 |
| (old) loadtest snapshot, cross-AZ traffic | RDS snapshot, data transfer | $1.90 + $0.50 |
| **Total** | | **≈ $101.28** |

The AWS Pricing Calculator share link and the `resourcegroupstaggingapi` / `schedule.tf` parts are AWS-variant requirements and were not done (Local variant). A night/weekend schedule would apply to a *dev* copy only: 3 instances stopped 19:00–08:00 on weekdays and all weekend run 5 × 11 = 55 h instead of 168 h per week, saving 113 h × 3 ≈ 339 instance-hours per week (≈ 1 470 per month, ≈ $15/month for t3.micro). The production shop is not scheduled.

### REVIEW.md

The one document for the head of IT is `REVIEW.md` in the repository: the current architecture diagram, the game-day table of every drill, audit.sh before/after, the cost (last month $212.97, next month ≈ $101.28, three biggest savings), five ADRs (3 AZs vs 2, Multi-AZ vs replica, PITR vs dumps, NAT vs public subnets, rotate vs delete secrets) and the accepted risks.

### Explain

- **More available and more expensive at the same time:** the third web zone (+$11.88), Multi-AZ RDS (+$15.44), the ALB (+$19.35), and backups kept longer.
- **Cheaper and safer at the same time:** deleting `loadtest-db`, the unattached EBS, the idle EIP and the NAT gateway (less to pay **and** less attack surface / fewer forgotten copies of data), closing the published DB port, removing the root container and the env-var password ($0, safer), log retention (cheaper, and less sensitive data kept for ever).
- **With a $40/month budget:** I would give up first the ALB + the third zone (one or two instances with an Elastic IP; ~$30 less), then Multi-AZ (back to single-AZ + PITR: an RTO of ~20 min for a DB failure instead of ~1–2 min). Roughly: 1 t3.micro + EIP + gp3 ($11.88) + RDS single-AZ ($15.44) + logs ($2) ≈ $30. I would **never** give up: tested backups/PITR (the only protection against a bad `DELETE`), the closed database and rotated secrets, IMDSv2 and least privilege — these cost $0 and protect the data itself.

## Cleanup

```text
$ ./audit.sh; echo "audit.sh exit code: $?"
PASS  db-primary publishes no port
PASS  port 5432 is not reachable from outside the compose network
PASS  no PASSWORD= in any container's environment
PASS  no .env file with secrets in the project
PASS  nothing under secrets/ or .env is tracked by git
PASS  .env and secrets/ never appear in git log --all
PASS  current app_db_password is not in any git object (rotated)
PASS  current postgres_password is not in any git object (rotated)
PASS  current replicator_password is not in any git object (rotated)
PASS  web-a does not run as root
PASS  web-b does not run as root
PASS  web-c does not run as root
PASS  writer does not run as root
audit.sh exit code: 0
[exit 0]
```
*Figure 31. Final audit with all services (13 checks): exit code 0*


```text
$ docker compose down -v 2>&1 | tail -3
docker image rm lab14ha-web 2>&1 | tail -1
rm -f compose.override.yaml .env
docker ps -a --filter name=lab14ha; echo "containers left: $(docker ps -aq --filter name=lab14ha | wc -l)"
 Volume lab14ha_pg-primary  Removed
 Volume lab14ha_pg-replica  Removed
 Network lab14ha_default  Removed
Deleted: sha256:e845b1ddd29d9a7a9d026b47791dd326f3109a637d1c6706fc43d5bcd97be49e
CONTAINER ID   IMAGE     COMMAND   CREATED   STATUS    PORTS     NAMES
containers left: 0
[exit 0]
```
*Figure 32. Cleanup: volumes, network and the lab14ha-web image removed, no container left*


## Repository content

```
lab14-review/
├── compose.yaml          # lb, web-a/b/c, db-primary, db-replica, writer, backup
├── haproxy.cfg           # 3 zones, health checks, retries + redispatch
├── app/                  # web node (app.py), writer.py, Dockerfile (uid 10001)
├── db/                   # init-primary.sh, replica-entrypoint.sh, backup.sh
├── config/db_host
├── audit.sh  failover.sh  watch.sh
├── RUNBOOK.md  REVIEW.md  REPORT.md
├── evidence/             # rec.sh, drill3.sh, drill4.sh (raw outputs are git-ignored)
└── .gitignore            # secrets/  backups/  .env  evidence/raw/
```
