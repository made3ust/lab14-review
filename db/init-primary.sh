#!/bin/sh
# Runs once, on the first start of db-primary (empty volume).
set -e
# tr: secret files written on Windows end with CRLF; the password must not contain \r
APP_PW=$(tr -d '\r\n' < /run/secrets/app_db_password)
REPL_PW=$(tr -d '\r\n' < /run/secrets/replicator_password)
psql -v ON_ERROR_STOP=1 -U postgres <<SQL
CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD '$REPL_PW';
CREATE ROLE app LOGIN PASSWORD '$APP_PW';
CREATE DATABASE app OWNER app;
SQL
psql -v ON_ERROR_STOP=1 -U app -d app <<SQL
CREATE TABLE notes (id bigserial PRIMARY KEY, body text, created_at timestamptz DEFAULT now());
SQL
echo "host replication replicator all scram-sha-256" >> "$PGDATA/pg_hba.conf"
