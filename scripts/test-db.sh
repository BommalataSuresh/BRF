#!/usr/bin/env bash
# Runs the migrations, seed data and database tests against a throwaway local Postgres database.
# Usage: DATABASE_URL=postgres://postgres@localhost:5432/postgres scripts/test-db.sh
set -euo pipefail
cd "$(dirname "$0")/.."
BASE_URL="${DATABASE_URL:-postgres://postgres@localhost:5432/postgres}"
DB="resident_hub_test_$$"
psql "$BASE_URL" -q -c "create database $DB"
[ -n "${KEEP_DB:-}" ] || trap 'psql "$BASE_URL" -q -c "drop database if exists $DB" >/dev/null' EXIT; echo "db: $DB"
URL="${BASE_URL%/*}/$DB"
psql "$URL" -q -v ON_ERROR_STOP=1 -f supabase/tests/supabase_stub.sql
for f in supabase/migrations/*.sql; do psql "$URL" -q -v ON_ERROR_STOP=1 -f "$f"; done
psql "$URL" -q -v ON_ERROR_STOP=1 -f supabase/seed.sql
psql "$URL" -q -v ON_ERROR_STOP=1 -f supabase/demo.sql
psql "$URL" -v ON_ERROR_STOP=1 -v connection="$URL" \
  -f supabase/tests/rules_test.sql \
  -f supabase/tests/concurrency_test.sql \
  -f supabase/tests/notification_retries_test.sql | awk '/TESTS PASSED/'
