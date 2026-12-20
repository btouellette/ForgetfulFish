#!/usr/bin/env bash

set -euo pipefail

SERVER_API_BASE_URL="${SERVER_API_BASE_URL:-http://forgetful-fish-server:4000}"

# Recreating the containers makes the ACME companion re-link the certificates, so nginx-proxy
# briefly serves a self-signed one. The companion reacts a few seconds late, so require
# several good responses in a row rather than trusting the first.
wait_for_https() {
  local timeout=120 required=5 streak=0 host
  local deadline=$((SECONDS + timeout))

  while ((SECONDS < deadline)); do
    streak=$((streak + 1))
    for host in forgetfulfish.com www.forgetfulfish.com; do
      curl -sf -o /dev/null --max-time 5 "https://$host/" || streak=0
    done
    if ((streak >= required)); then
      return 0
    fi
    sleep 2
  done

  echo "FAIL: HTTPS was not stable within ${timeout}s. Last responses:" >&2
  for host in forgetfulfish.com www.forgetfulfish.com; do
    curl -sSf -o /dev/null --max-time 5 -w "$host: HTTP %{http_code}\n" "https://$host/" >&2 || true
  done
  return 1
}

echo "[1/7] Ensuring card image library is up to date..."
pnpm cards:download

echo "[2/7] Building production web image..."
docker build --build-arg SERVER_API_BASE_URL="$SERVER_API_BASE_URL" -f Dockerfile.web -t forgetful-fish-web:latest .

echo "[3/7] Building production server image..."
docker build -f Dockerfile.server -t forgetful-fish-server:latest .

echo "[4/7] Starting/updating production services..."
docker compose -f docker-compose.production.yml up -d

echo "[5/7] Applying production database migrations..."
docker exec forgetful-fish-web sh -lc 'cd /app && pnpm --filter @forgetful-fish/database run db:migrate:deploy'

echo "[6/7] Waiting for valid HTTPS..."
wait_for_https

echo "[7/7] Running auth smoke checks..."
pnpm smoke:auth

echo "Deploy complete."
