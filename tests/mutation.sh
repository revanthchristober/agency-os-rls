#!/usr/bin/env bash
# A passing security test suite proves nothing until you have watched it fail.
# This deliberately breaks the schema three ways and asserts that tests/run.sh
# catches each one. If any mutation survives, the suite is theatre and this
# script exits non-zero.
set -uo pipefail

cd "$(dirname "$0")/.."
DB="${TEST_DB:-agency_os_rls_mutation}"
export TEST_DB="$DB"
PSQL=(psql -v ON_ERROR_STOP=1 --no-psqlrc -q -d "$DB")

fail=0

mutate () {
  local label="$1" sql="$2"
  ./tests/run.sh >/dev/null 2>&1 || { echo "SETUP FAILED before mutation: $label"; fail=1; return; }
  "${PSQL[@]}" -c "$sql" >/dev/null 2>&1
  if psql -v ON_ERROR_STOP=1 --no-psqlrc -q -d "$DB" -f tests/rls_spec.sql >/dev/null 2>&1 \
     && psql -v ON_ERROR_STOP=1 --no-psqlrc -q -d "$DB" -f tests/coverage.sql >/dev/null 2>&1; then
    echo "SURVIVED  $label   <-- the suite did not catch this"
    fail=1
  else
    echo "caught    $label"
  fi
}

echo "==> mutation testing the isolation suite"

mutate "policy widened to any authenticated user" \
  "drop policy deals_select on public.deals;
   create policy deals_select on public.deals for select to public using (true);"

mutate "convenience grant exposes the margin column" \
  "grant select on public.deals to authenticated;"

mutate "someone turns off FORCE row level security" \
  "alter table public.deals no force row level security;
   alter table public.creators no force row level security;
   drop policy creators_select on public.creators;"

echo
if [ "$fail" -eq 0 ]; then
  echo "all mutations caught"
else
  echo "at least one mutation survived"
fi
exit "$fail"
