#!/bin/sh
set -eu

# Turns Docker/Kubernetes secret files into the environment variables the
# services already read. The secret never appears in a compose file, a
# manifest or an image layer; it is mounted at /run/secrets/<name>.
secret() {
  if [ -f "/run/secrets/$1" ]; then cat "/run/secrets/$1"; fi
}

DB_PASSWORD=""
REDIS_PASSWORD=""
JWT_SECRET=""
INTERNAL_TOKEN=""
ADMIN_PASSWORD=""
DATABASE_URL=""
REDIS_URL=""

DB_PASSWORD="$(secret db_password)"
REDIS_PASSWORD="$(secret redis_password)"
JWT_SECRET="$(secret jwt_secret)"
INTERNAL_TOKEN="$(secret internal_token)"
ADMIN_PASSWORD="$(secret admin_password)"

# Only the services that own a database get a DATABASE_URL.
if [ -n "$DB_PASSWORD" ] && [ -n "${DB_NAME:-}" ]; then
  DATABASE_URL="postgres://${POSTGRES_USER:-app}:${DB_PASSWORD}@${POSTGRES_HOST:-postgres}:5432/${DB_NAME}"
fi

if [ -n "$REDIS_PASSWORD" ]; then
  REDIS_URL="redis://:${REDIS_PASSWORD}@${REDIS_HOST:-redis}:6379"
fi

export DB_PASSWORD REDIS_PASSWORD JWT_SECRET INTERNAL_TOKEN ADMIN_PASSWORD DATABASE_URL REDIS_URL

exec "$@"
