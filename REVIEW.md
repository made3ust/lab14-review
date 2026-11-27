# REVIEW — Narxoz Shop: available, secure, affordable

For: Head of IT · Author: Esbolat Madiyar · Variant: Local (Docker Compose "region"), 27 Nov 2026

## 1. Architecture now

```
                         users
                           │  :8080
                   ┌───────▼────────┐
                   │  lb (HAProxy)  │  health check 1 s, fall 2; retries 3 + redispatch
                   └─┬──────┬─────┬─┘
            ┌────────▼┐ ┌───▼────┐ ┌▼───────┐
            │ web-a   │ │ web-b  │ │ web-c  │   3 zones x 1, uid 10001 (not root)
            │ zone a  │ │ zone b │ │ zone c │   read config/db_host + password file per request
            └────┬────┘ └───┬────┘ └───┬────┘
                 └──────────┼──────────┘
                            ▼  config/db_host
                 ┌────────────────────┐  async streaming   ┌────────────────────┐
  writer ───────►│ db-primary (PG 16) │ ─────────────────► │ db-replica (PG 16) │
  backup ──────► │ no published port  │                    │ hot standby         │
  (pg_dump 2min, └────────────────────┘                    └─────────▲──────────┘
   keep 5)                ▲  failover.sh: 3 failed checks → promote replica,
                          └─ repoint config/db_host, fence (kill) old primary
  secrets: files under secrets/ (compose secrets), never in env vars or Git
```

AWS equivalent: ALB → ASG (3 AZs × 1 t3.micro) → RDS PostgreSQL Multi-AZ, host in SSM `/prefix/db/host`,
passwords in SSM SecureString, PITR backups.

## 2. Game-day table (expected vs measured)

| Drill | Expected | Measured |
|-------|----------|----------|
| T1 password rotation (app role) | 0 failed requests, writer unaffected | 1 of 35 requests showed `db=DOWN` (window ≤ 1.2 s between `ALTER ROLE` and the file rewrite); writer: 0 failed writes, no restart |
| T2 kill zone a, then zone b | 0 failed, zone marked DOWN in ~2 s | 0 of 35 failed; one request took ~2.2 s (retry after 1 s connect timeout); zone c served alone |
| T3 run 1 (failover.sh v1) | RTO ~5–10 s, RPO 0 | RTO 27.5 s, RPO 0 rows, 9 of 30 page loads `db=DOWN` |
| T3 run 2 (v1) | same | RTO 26.8 s, RPO 0, 9 of 29 `db=DOWN` |
| T3 run 3 (v1 + check by IP) | faster detection | RTO 25.1 s, RPO 0 (no real gain: `docker compose exec` overhead) |
| T3 run 4 (v2: docker exec, IP, 1.5 s cap) | RTO ~10 s | RTO 12.8 s, RPO 0, 5 of 34 `db=DOWN` |
| T3 run 5 (v2) | same | RTO 12.6 s, RPO 0, 4 of 29 `db=DOWN` |
| T4 DELETE + restore newest dump | lose < 2 min of rows (≤ 240), RTO 1–3 min | 145 rows lost (74 s since the dump), 20 later rows kept in `app_broken`; data visible again 10.3 s after the DELETE (scripted) |

## 3. audit.sh — before and after (Task 1)

```
BEFORE (exit 1)                                                  AFTER (exit 0)
FAIL db-primary publishes no port                               PASS
FAIL port 5432 is not reachable from outside the compose net    PASS
FAIL no PASSWORD= in any container's environment                PASS
FAIL no .env file with secrets in the project                   PASS
FAIL nothing under secrets/ or .env is tracked by git           PASS
FAIL .env and secrets/ never appear in git log --all            PASS
FAIL current app_db_password is not in any git object           PASS (rotated)
FAIL current postgres_password is not in any git object         PASS (rotated)
FAIL current replicator_password is not in any git object       PASS (rotated)
PASS web-a does not run as root                                 PASS
FAIL web-b does not run as root                                 PASS
PASS writer does not run as root                                PASS (+ web-c PASS)
```

## 4. Cost

| | Monthly |
|-|---------|
| Last month (bill) | **$212.97** |
| Next month, today's architecture on AWS (3 AZ web, ALB, RDS Multi-AZ) | **≈ $101.28** |

Three biggest savings: delete `loadtest-db` (−$128.04, a final snapshot kept for a month), delete the
empty NAT gateway `nat-test` (−$33.75), delete the unattached 100 GB EBS `old-db-disk` (−$10.00).
Full line-by-line table in REPORT.md, Task 5.

## 5. Architecture decision records

**ADR-1 — 3 zones × 1 web server instead of 2 × 1 or 2 × 2.**
Decision: 3 × 1. Alternatives: 2 × 1 (cheapest, but one zone lost = 50 % of peak capacity = the registration-week
incident), 2 × 2 (also statically stable, but 4 instances). Trade-off: one more zone to run; still 1 instance
per zone so a zone loss costs 1/3 of capacity. Cost: +1 t3.micro + 8 GB gp3 + 1 public IPv4 ≈ +$11.88/month vs 2 × 1,
and $11.88 cheaper than 2 × 2.

**ADR-2 — Multi-AZ RDS (AWS) / streaming replica + failover.sh (Local) instead of "call Aidar".**
Alternatives: single instance + restore from backup (RTO tens of minutes), read replica promoted by hand
(async, human in the loop). Trade-off: Multi-AZ is synchronous (RPO 0 for committed data) and fails over by
itself in ~1–2 min, but doubles the DB price; the local async replica can lose the last transactions and needs
fencing. Cost: db.t3.micro $15.44 → $30.88/month.

**ADR-3 — PITR (AWS) / pg_dump every 2 min (Local) in addition to Multi-AZ.**
Multi-AZ copies a `DELETE` within milliseconds, so it is not a backup. Alternatives: daily snapshots only
(RPO up to 24 h), dumps every 2 min (RPO ≤ 2 min, cheap, but the dumps sit on the same host), PITR
(RPO ≈ 5 min, restore to any second, a new instance in 10–20 min). Cost: PITR is free up to the DB's storage
size; beyond that $0.095/GB-month. Retention 7 days.

**ADR-4 — public subnets + security groups instead of a NAT gateway.**
The web servers only need outbound access for updates; a NAT gateway costs $32.85/month + $0.045/GB
before any traffic. Instances keep a public IPv4 ($3.65/month each), but inbound is allowed only from the
ALB's security group, port 22 is closed (SSM Session Manager instead), IMDSv2 required. Trade-off: each
instance has a public address (a mistake in a security group is more exposed than in a private subnet).

**ADR-5 — Rotate leaked secrets, never "just delete" them.**
A secret that was in Git, a `String` parameter, a Terraform output or an env var is treated as leaked and
rotated; `audit.sh` checks that the current passwords appear in no Git object. Cost: $0 (SecureString standard
parameters); Secrets Manager with automatic rotation would be $0.40/secret/month.

## 6. Risks we accept (from the SPOF table)

| Risk | Why we accept it |
|------|------------------|
| One HAProxy container (Local) | Its AWS replacement, the ALB, is multi-AZ and managed; a second HAProxy + keepalived VIP is not worth it on one laptop. |
| The whole Compose "region" runs on one laptop / one Docker engine | This is a lab environment. In production this is the AWS region with 3 AZs. |
| Async replica can lose the last transactions | Measured 0 rows in 5 drills; on AWS Multi-AZ is synchronous. |
| After a failover there is no replica until a human rebuilds it | Documented in RUNBOOK.md; Multi-AZ on AWS rebuilds the standby itself. |
| Backups (`backups/`) on the same disk as the database | Lab only. On AWS backups live in S3 (PITR); next step would be copying dumps off-host. |
| Single region | A second region doubles the cost; the business accepts hours of downtime for a region-wide outage. |
