#!/usr/bin/env bash
# Smoke test of a built TimeCapsule image against PostgreSQL in a second container.
# Used by the CI job (GitHub Actions, ubuntu-latest) and locally for Lab 8 task 1
# (Git Bash on Windows with Docker Desktop works too).
#
#   ci/smoke-test.sh <image> [expected-version]
#
# Exit code 0 = all checks passed. Any failed check stops the pipeline before the push.
# The DB password here is a throw-away value for a container that lives ~30 s; it is
# not the RDS password and never leaves the runner.
set -euo pipefail

IMAGE="${1:?usage: smoke-test.sh <image> [expected-version]}"
EXPECTED_VERSION="${2:-}"
PG_IMAGE="${PG_IMAGE:-postgres:18-alpine}"   # same major version as timecapsule-dev-rds
NAME="tc-smoke-$$"
DB_PASS="ci-$(date +%s)-$RANDOM"
JAR="$(mktemp)"

cleanup() {
    status=$?
    if [ "$status" -ne 0 ]; then
        echo "---- app container logs (last 60 lines) ----"
        docker logs --tail 60 "$NAME-app" 2>&1 || true
    fi
    docker rm -f "$NAME-app" "$NAME-db" >/dev/null 2>&1 || true
    docker network rm "$NAME" >/dev/null 2>&1 || true
    rm -f "$JAR" /tmp/"$NAME".*
    exit "$status"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok   - $*"; }

docker network create "$NAME" >/dev/null
docker run -d --name "$NAME-db" --network "$NAME" \
    -e POSTGRES_USER=timecapsule -e POSTGRES_DB=timecapsule -e POSTGRES_PASSWORD="$DB_PASS" \
    "$PG_IMAGE" >/dev/null

for _ in $(seq 1 30); do
    docker exec "$NAME-db" pg_isready -U timecapsule -d timecapsule >/dev/null 2>&1 && break
    sleep 1
done

# Same variables as in ECS, except: no S3/DynamoDB/SNS (file sessions, local events),
# no mail delay, migrations inside the container (RUN_MIGRATIONS default = true).
docker run -d --name "$NAME-app" --network "$NAME" -p 127.0.0.1::80 \
    -e DB_HOST="$NAME-db" -e DB_PORT=5432 -e DB_NAME=timecapsule -e DB_USER=timecapsule \
    -e DB_PASSWORD="$DB_PASS" -e APP_DEBUG=false -e AUTH_ENABLED=true \
    -e MAIL_DELAY_SECONDS=0 -e DB_WAIT_SECONDS=60 -e MAIL_FROM=noreply@timecapsule.test \
    "$IMAGE" >/dev/null

PORT="$(docker port "$NAME-app" 80/tcp | head -n1 | sed 's/.*://')"
BASE="http://127.0.0.1:$PORT"
echo "app container listens on $BASE"

# 1. /health becomes 200 (entrypoint waited for the DB and created the tables).
code=000
for _ in $(seq 1 60); do
    code="$(curl -s -o /tmp/"$NAME".health -w '%{http_code}' "$BASE/health" || true)"
    [ "$code" = "200" ] && break
    sleep 1
done
[ "$code" = "200" ] || fail "/health returned $code"
grep -q '"status":"ok"' /tmp/"$NAME".health || fail "/health body: $(cat /tmp/"$NAME".health)"
pass "/health = 200 $(cat /tmp/"$NAME".health)"

# 2. Anonymous user is sent to the login page.
loc="$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$BASE/")"
case "$loc" in "302 "*"/login") pass "/ -> $loc" ;; *) fail "/ returned '$loc'" ;; esac

# 3. Pages render, footer shows the image version.
[ "$(curl -s -c "$JAR" -b "$JAR" -o /tmp/"$NAME".register -w '%{http_code}' "$BASE/register")" = "200" ] || fail "/register is not 200"
grep -q 'Served by' /tmp/"$NAME".register || fail "footer 'Served by' missing"
if [ -n "$EXPECTED_VERSION" ]; then
    grep -q "$EXPECTED_VERSION" /tmp/"$NAME".register || fail "footer does not show version $EXPECTED_VERSION"
    pass "footer shows version $EXPECTED_VERSION"
fi
[ "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/wall")" = "200" ] || fail "/wall is not 200"
[ "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/css/app.css")" = "200" ] || fail "static /css/app.css is not 200"
pass "/register, /wall, /css/app.css = 200"

# 4. Register a user through the real form (CSRF token + session cookie + DB insert).
token="$(sed -n 's/.*name="_token" value="\([^"]*\)".*/\1/p' /tmp/"$NAME".register | head -n1)"
[ -n "$token" ] || fail "no CSRF token on /register"
email="smoke-$RANDOM@example.test"
pw="smoke-$RANDOM-$RANDOM"
code="$(curl -s -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' \
    --data-urlencode "_token=$token" --data-urlencode "email=$email" \
    --data-urlencode "password=$pw" --data-urlencode "password_confirmation=$pw" \
    "$BASE/register")"
[ "$code" = "302" ] || fail "POST /register returned $code"
home="$(curl -s -c "$JAR" -b "$JAR" "$BASE/")"   # captured first: "curl | grep -q" can die of SIGPIPE under pipefail
grep -q "$email" <<<"$home" || fail "after sign-up the home page does not show the user"
pass "sign-up + session work ($email)"

# 5. Nothing private is reachable over HTTP; no .env/.git/docs inside the image.
for path in /.env /src/bootstrap.php /composer.json /database/schema.sql; do
    c="$(curl -s -o /dev/null -w '%{http_code}' "$BASE$path")"
    case "$c" in 200) fail "$path is served ($c)" ;; esac
done
pass "private files are not served"
docker exec "$NAME-app" sh -c 'test ! -e .env && test ! -e .git && test ! -e docs' || fail "image contains .env/.git/docs"
pass "image has no .env, .git, docs"

# 6. Logs go to stdout/stderr (what awslogs ships to CloudWatch).
logs="$(docker logs "$NAME-app" 2>&1)"
grep -q '"GET /register' <<<"$logs" || fail "access log is not on stdout"
pass "access log is on stdout"

echo "SMOKE TEST PASSED"
