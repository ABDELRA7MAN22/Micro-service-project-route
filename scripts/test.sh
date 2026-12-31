#!/usr/bin/env bash
# Runs the API/integration suite (and the browser suite if Playwright is installed)
# against an already-running stack (docker compose up, or ./scripts/run-local.sh).
#
#   ./scripts/test.sh                      # defaults match docker-compose
#   GATEWAY_URL=... REDIS_URL=... DATABASE_BASE_URL=... ./scripts/test.sh
set -euo pipefail
cd "$(dirname "$0")/../tests"

# If the Compose stack is up, run the suite inside the network: only the gateway
# is published, so the data ports are not reachable from the host.
if command -v docker >/dev/null 2>&1 && docker compose ps --status running --services 2>/dev/null | grep -qx gateway; then
  exec docker compose --profile test run --rm tests
fi
[ -d node_modules ] || npm install --no-audit --no-fund

export GATEWAY_URL=${GATEWAY_URL:-http://localhost:8080}
export REDIS_URL=${REDIS_URL:-redis://localhost:6379}
export DATABASE_BASE_URL=${DATABASE_BASE_URL:-postgres://app:app_password@localhost:5432}

echo "▶ API + integration tests against $GATEWAY_URL"
node --test --test-concurrency=1 e2e.test.js

if node -e "require.resolve('playwright')" 2>/dev/null; then
  echo "▶ Browser (frontend) tests"
  node --test --test-concurrency=1 ui.test.js
else
  echo "ℹ skipping browser tests (run: cd tests && npm i -D playwright && npx playwright install chromium)"
fi
