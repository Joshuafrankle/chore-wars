#!/usr/bin/env bash
# DB tests: throwaway Postgres in Docker -> bootstrap -> every migration ->
# adversarial tests -> a real lock-contention race. Needs only Docker.
#   pnpm test:db
set -euo pipefail
cd "$(dirname "$0")/.."   # supabase/

C="cw-dbtest-$$"
OUT="$(mktemp -d)"
docker run -d --rm --name "$C" -e POSTGRES_PASSWORD=pw postgres:16 >/dev/null
trap 'docker stop "$C" >/dev/null 2>&1 || true; rm -rf "$OUT"' EXIT

# -h 127.0.0.1: the init-time server only listens on the unix socket, so this
# only succeeds once the real server is up.
for _ in $(seq 1 60); do
  docker exec "$C" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1 && break
  sleep 1
done
docker exec "$C" pg_isready -h 127.0.0.1 -U postgres >/dev/null || { echo "Postgres never came up"; exit 1; }

psql() { docker exec -i "$C" psql -U postgres -v ON_ERROR_STOP=1 -q "$@"; }

psql < tests/bootstrap.sql
for f in migrations/*.sql; do echo "migrate $f"; psql < "$f"; done
# pipefail: a failed t.ok() aborts psql (ON_ERROR_STOP), which fails the run.
# The grep only trims the output down to the test results.
psql < tests/isolation.sql 2>&1 | grep -E "ok - |FAIL|ERROR"

# ── race: one session holds the row lock, 19 more pile up behind it ──────
AID=$(psql -tA -c "select a.id from public.chore_assignments a join public.chores c on c.id = a.chore_id
  where c.household_id = t.id('houseB') and c.default_kind = 'kitchen' and a.status = 'pending'")

call() { # call <user> <outfile> [sleep-before-commit]
  docker exec "$C" psql -U postgres -v VERBOSITY=terse -tA -c \
    "begin; select t.as_user('$1'); select public.complete_assignment('$AID'); select pg_sleep(${3:-0}); commit;" \
    > "$2" 2>&1 || true
}

call v1 "$OUT/holder" 3 &
sleep 1                                   # holder now owns the lock
for i in $(seq 1 19); do
  if (( i % 2 )); then call v1 "$OUT/r$i"; else call v2 "$OUT/r$i"; fi &
done
wait

completed=$(grep -l '"status": "completed"' "$OUT"/* | wc -l)
completions=$(psql -tA -c "select count(*) from public.chore_completions where assignment_id = '$AID'")
pending=$(psql -tA -c "select count(*) from public.chore_assignments a join public.chores c on c.id = a.chore_id
  where c.household_id = t.id('houseB') and c.default_kind = 'kitchen' and a.status = 'pending'")
unexpected=$(grep -L -E 'already_completed|CW409|isn.t waiting to be done|"status": "completed"' "$OUT"/* | wc -l)

echo "race: winners=$completed completions=$completions open_turns=$pending unexpected_outcomes=$unexpected"
if [[ "$completed" != 1 || "$completions" != 1 || "$pending" != 1 || "$unexpected" != 0 ]]; then
  echo "FAIL: concurrent completion was not exactly-once"; head -n 3 "$OUT"/* ; exit 1
fi
echo "ALL DB TESTS PASSED"
