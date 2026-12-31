#!/bin/sh
set -eu

# Runs the integration suite inside the compose network. The suite talks to
# Postgres, Redis and product-service directly, so it needs to be on both
# networks: "app" for the gateway and the services, "data" for Postgres and
# Redis. Only the gateway is published to the host, and that stays true.
secret() {
  if [ -f "/run/secrets/$1" ]; then cat "/run/secrets/$1"; fi
}

REDIS_URL="redis://:$(secret redis_password)@redis:6379"
DATABASE_BASE_URL="postgres://${POSTGRES_USER:-app}:$(secret db_password)@postgres:5432"
ADMIN_PASSWORD="$(secret admin_password)"

export REDIS_URL DATABASE_BASE_URL ADMIN_PASSWORD

npm install --no-audit --no-fund
exec node --test --test-concurrency=1 e2e.test.js
