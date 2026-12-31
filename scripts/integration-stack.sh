#!/usr/bin/env bash
#
# Starts what lib/data/integration.test.ts talks to: Postgres 16 built from
# supabase/migrations/, and PostgREST in front of it. Prints the PINKAS_IT_*
# variables the suite reads, as KEY=value lines on stdout; progress goes to
# stderr. Needs Docker and openssl; the suite itself also needs psql on PATH.
#
#   ./scripts/integration-stack.sh >> "$GITHUB_ENV"                      # CI
#   ./scripts/integration-stack.sh > /tmp/it.env                         # local
#   (set -a; . /tmp/it.env; pnpm run test:integration)
#   docker rm -fv pinkas-it-pg pinkas-it-rest; docker network rm pinkas-it
#
# PINKAS_IT_NAME overrides the `pinkas-it` prefix, to run two side by side.
#
# Every credential is generated here, per run, for containers bound to
# 127.0.0.1. Nothing reads a repository secret or a live Supabase project, so
# this works on a fork's PR too.
set -euo pipefail

cd "$(dirname "$0")/.."

NAME="${PINKAS_IT_NAME:-pinkas-it}"
PG="$NAME-pg"
REST="$NAME-rest"

pg_password="$(openssl rand -hex 24)"
rest_password="$(openssl rand -hex 24)"
jwt_secret="$(openssl rand -hex 32)"

die() {
  echo "error: $1" >&2
  docker logs --tail 40 "$2" >&2 || true
  exit 1
}

psql_in() { docker exec -i "$PG" psql -U postgres -d pinkas_it -q -v ON_ERROR_STOP=1 "$@" >&2; }

docker network create "$NAME" >/dev/null

# Pulled alongside the Postgres start and the migrations, not after them.
docker pull -q postgrest/postgrest:v12.2.3 >/dev/null &
pull=$!

docker run -d --name "$PG" --network "$NAME" -p 127.0.0.1::5432 \
  -e POSTGRES_PASSWORD="$pg_password" -e POSTGRES_DB=pinkas_it \
  postgres:16 >/dev/null

# Over TCP: the image's init-time server listens on the socket only, so a
# socket check passes just before that server is shut down.
for _ in $(seq 120); do
  docker exec "$PG" pg_isready -q -h 127.0.0.1 && break
  sleep 0.5
done
docker exec "$PG" pg_isready -q -h 127.0.0.1 || die "Postgres did not start" "$PG"

# Names, numbering and gaps are validated by test-schema.sh; the zero-padded
# prefix is what makes glob order the migration order.
for file in docs/schema.bootstrap.sql supabase/migrations/*.sql; do
  echo "applying $file" >&2
  psql_in < "$file"
done

# PostgREST logs in as Supabase's does: a role with no privileges of its own
# that may only become `anon` or `authenticated`. As superuser, a request that
# failed to switch role would bypass RLS and the suite would not be testing it.
psql_in <<SQL
create role authenticator login noinherit password '$rest_password';
grant anon, authenticated to authenticator;
SQL

wait "$pull"
docker run -d --name "$REST" --network "$NAME" -p 127.0.0.1::3000 -p 127.0.0.1::3001 \
  -e PGRST_DB_URI="postgresql://authenticator:$rest_password@$PG:5432/pinkas_it" \
  -e PGRST_DB_SCHEMAS=public \
  -e PGRST_DB_ANON_ROLE=anon \
  -e PGRST_JWT_SECRET="$jwt_secret" \
  -e PGRST_ADMIN_SERVER_PORT=3001 \
  postgrest/postgrest:v12.2.3 >/dev/null

# /ready is 200 only once the schema cache is loaded.
admin="$(docker port "$REST" 3001/tcp)"
for _ in $(seq 120); do
  curl -fsS -o /dev/null "http://$admin/ready" 2>/dev/null && break
  sleep 0.5
done
curl -fsS -o /dev/null "http://$admin/ready" || die "PostgREST did not become ready" "$REST"

echo "PINKAS_IT_POSTGREST_URL=http://$(docker port "$REST" 3000/tcp)"
echo "PINKAS_IT_JWT_SECRET=$jwt_secret"
echo "PINKAS_IT_DATABASE_URL=postgresql://postgres:$pg_password@$(docker port "$PG" 5432/tcp)/pinkas_it"
