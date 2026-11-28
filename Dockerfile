# syntax=docker/dockerfile:1
#
# TimeCapsule (plain PHP) - production image for Amazon ECS on AWS Fargate (Lab 8).
#
# Files: Dockerfile, .dockerignore, docker/ (entrypoint, php.ini, Apache config).
#
# One container: Apache httpd + mod_php. PHP-FPM alone does not speak HTTP, so with
# php-fpm we would need a second (nginx) container in the task; Apache keeps it simple.
#
# Build (always for linux/amd64, the task definition uses X86_64):
#   docker build --platform linux/amd64 --build-arg APP_VERSION=$(git rev-parse --short HEAD) -t timecapsule:dev .

ARG PHP_VERSION=8.4

# ---------- Stage 1: Composer packages (no dev dependencies, optimized autoloader) ----------
FROM composer:2 AS vendor
WORKDIR /app
COPY composer.json composer.lock ./
RUN composer install --no-dev --no-interaction --no-progress --no-scripts \
        --prefer-dist --optimize-autoloader

# ---------- Stage 2: the web server image ----------
FROM php:${PHP_VERSION}-apache AS app

# PHP extensions: pdo_pgsql (PostgreSQL) and opcache (compiled code cache).
# libpq-dev (headers) is only needed to compile pdo_pgsql: the runtime library libpq5
# is kept, the -dev package and its build-only dependencies are removed again.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends libpq-dev; \
    docker-php-ext-install -j"$(nproc)" pdo_pgsql opcache; \
    apt-mark manual libpq5; \
    apt-get purge -y --auto-remove libpq-dev; \
    rm -rf /var/lib/apt/lists/*; \
    php -m | grep -qi pdo_pgsql

# PHP: production defaults + our overrides (upload limits, opcache, no error output).
RUN mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"
COPY docker/php.ini "$PHP_INI_DIR/conf.d/zz-timecapsule.ini"

# Apache: serve only public/, real client IP from the ALB header, small prefork pool
# for a 0.5 GB task, no health-check spam in the logs. Logs already go to stdout/stderr:
# in the php:*-apache image /var/log/apache2/*.log are symlinks to /dev/stdout, /dev/stderr.
COPY docker/vhost.conf /etc/apache2/sites-available/000-default.conf
COPY docker/apache-tuning.conf /etc/apache2/conf-available/timecapsule.conf
RUN a2enmod remoteip && a2enconf timecapsule

WORKDIR /var/www/html

# Libraries first (change rarely -> cached layer), then the application code.
# Code is owned by root and read-only for www-data; only storage/ is writable.
COPY --from=vendor /app/vendor/ vendor/
COPY . .
RUN set -eux; \
    sed -i 's/\r$//' docker/entrypoint.sh; \
    chmod 0755 docker/entrypoint.sh; \
    mkdir -p storage/uploads storage/sessions; \
    chown -R www-data:www-data storage; \
    test ! -e .env

# The version is part of the image: the pipeline passes the short commit hash, which is
# also the image tag in ECR. Placed last so a new commit does not rebuild earlier layers.
ARG APP_VERSION=dev
ENV APP_VERSION=${APP_VERSION}
LABEL org.opencontainers.image.title="timecapsule" \
      org.opencontainers.image.source="https://github.com/dumkaguv-cloud/timecapsule" \
      org.opencontainers.image.revision="${APP_VERSION}"

EXPOSE 80
ENTRYPOINT ["docker/entrypoint.sh"]
CMD ["apache2-foreground"]
