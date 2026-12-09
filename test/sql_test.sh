#!/usr/bin/env bash
# Runs test/sql_test.sql against a database (default: the staging one) in a rolled-back transaction.
set -euo pipefail
cd "$(dirname "$0")/.."
DB="${1:-reactivation_agent_staging}"
docker exec -i n8n-stack-postgres-1 psql -U n8n -d "$DB" -v ON_ERROR_STOP=1 -q \
  -v facts="$(cat test/fixture_facts.json)" < test/sql_test.sql
