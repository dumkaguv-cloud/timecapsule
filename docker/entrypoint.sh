#!/bin/sh
# Runs every time the container starts, then hands over to CMD (apache2-foreground
# or, for the one-off migration task, "php bin/init-db.php").
#
# Environment:
#   DB_WAIT_SECONDS  how long to wait for PostgreSQL before starting (default 60, 0 = do not wait).
#                    In ECS it is 0: readiness is decided by the ALB health check on /health,
#                    a container must not refuse to start just because the DB is slow.
#   RUN_MIGRATIONS   "true" = run bin/init-db.php before CMD (default true: docker compose,
#                    CI smoke test). In ECS it is "false": the pipeline runs the schema
#                    once per release as a separate one-off task before the service update.
set -eu
cd /var/www/html

wait_seconds="${DB_WAIT_SECONDS:-60}"
if [ "$wait_seconds" -gt 0 ]; then
    echo "entrypoint: waiting up to ${wait_seconds}s for the database at ${DB_HOST:-localhost}..."
    deadline=$(( $(date +%s) + wait_seconds ))
    until php -r 'require "src/bootstrap.php"; db();' >/dev/null 2>&1; do
        if [ "$(date +%s)" -ge "$deadline" ]; then
            echo "entrypoint: database is not reachable, giving up." >&2
            exit 1
        fi
        sleep 2
    done
fi

if [ "${RUN_MIGRATIONS:-true}" = "true" ]; then
    php bin/init-db.php
fi

echo "entrypoint: starting $* (version ${APP_VERSION:-unknown})"
exec "$@"
