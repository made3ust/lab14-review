#!/usr/bin/env bash
# Security audit of the lab14ha stack. Exit 1 = at least one check failed.
set -uo pipefail
cd "$(dirname "$0")"
fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS  $1"; else echo "FAIL  $1 (got: $2)"; fail=1; fi; }
q() { tr -d '\r'; }   # docker.exe / git on Windows may add CR

# 1. DB reachable from untrusted networks
check "db-primary publishes no port" "$(docker inspect $(docker compose ps -q db-primary) \
  --format '{{json .HostConfig.PortBindings}}' | q)" "{}"
# Tested from the Docker host network, not from Windows: this laptop also runs its own
# PostgreSQL service on 5432, which would make a Windows-side test always say "open".
check "port 5432 is not reachable from outside the compose network" \
  "$(docker run --rm --network host postgres:16-alpine pg_isready -h 127.0.0.1 -p 5432 -t 2 -q \
     && echo reachable || echo closed)" "closed"

# 2. credentials in plain text
check "no PASSWORD= in any container's environment" "$(docker inspect $(docker compose ps -q) \
  --format '{{json .Config.Env}}' | grep -c 'PASSWORD=')" 0
check "no .env file with secrets in the project" "$( [ -e .env ] && grep -c PASSWORD .env || echo 0)" 0
check "nothing under secrets/ or .env is tracked by git" \
  "$(git ls-files -- secrets .env 2>/dev/null | wc -l | q)" 0
check ".env and secrets/ never appear in git log --all" \
  "$(git log --all --oneline -- .env secrets/ 2>/dev/null | wc -l | q)" 0
for s in app_db_password postgres_password replicator_password; do
  pw=$(tr -d '\r\n' < secrets/$s.txt)
  check "current $s is not in any git object (rotated)" \
    "$(git log --all -p 2>/dev/null | grep -c "$pw")" 0
done

# 3. administrative access: no container runs as root
for svc in $(docker compose ps --services | q | grep -E '^(web-|writer)'); do
  check "$svc does not run as root" "$(docker compose exec -T "$svc" id -u | q)" "10001"
done

exit $fail
