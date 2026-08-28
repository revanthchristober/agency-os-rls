#!/usr/bin/env bash
# Applies the migrations to a throwaway database and runs the isolation suite.
# Works against any Postgres 16; no Supabase project required.
#
#   ./tests/run.sh                       # uses PGHOST/PGPORT/PGUSER from env
#   PGPORT=5433 ./tests/run.sh
set -euo pipefail

cd "$(dirname "$0")/.."

DB="${TEST_DB:-agency_os_rls_test}"
PSQL=(psql -v ON_ERROR_STOP=1 --no-psqlrc -q)

echo "==> recreating database $DB"
"${PSQL[@]}" -d postgres -c "drop database if exists $DB" >/dev/null
"${PSQL[@]}" -d postgres -c "create database $DB" >/dev/null

echo "==> applying local Supabase shim"
"${PSQL[@]}" -d "$DB" -f supabase/local/00_shim.sql >/dev/null

echo "==> applying migrations"
for f in supabase/migrations/*.sql; do
  echo "    $f"
  "${PSQL[@]}" -d "$DB" -f "$f" >/dev/null
done

echo "==> seeding"
"${PSQL[@]}" -d "$DB" -f supabase/seed.sql >/dev/null

echo "==> running isolation suite"
"${PSQL[@]}" -d "$DB" -f tests/rls_spec.sql 2>&1 | sed 's/^NOTICE:  //'

echo
echo "==> checking every public table has RLS enabled and at least one policy"
"${PSQL[@]}" -d "$DB" -f tests/coverage.sql 2>&1 | sed 's/^NOTICE:  //'
