#!/usr/bin/env bash
# Runs the project's integration suite against the running compose stack.
#
# The suite talks to Postgres, Redis and product-service directly, which is why
# it runs as a compose service on both networks instead of from the host: only
# the gateway is published, and that rule stays intact.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

if [ ! -d secrets ]; then
  echo "secrets/ is missing: run ./scripts/generate-secrets.sh first" >&2
  exit 1
fi

docker compose --profile test run --rm tests
