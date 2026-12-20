# Production Deployment Runbook

This runbook covers Forgetful Fish production deploy on the existing `nginx-proxy` + ACME companion host.

## Prerequisites

- DNS `forgetfulfish.com` and `www.forgetfulfish.com` point to this host.
- Docker network `nginx-proxy` exists.
- Root `.env` contains at minimum:
  - `AUTH_SECRET`
  - `AUTH_URL=https://forgetfulfish.com`
  - `GOOGLE_CLIENT_ID`
  - `GOOGLE_CLIENT_SECRET`
  - `GOOGLE_CALLBACK=https://forgetfulfish.com/auth/verify`
  - `SERVER_API_BASE_URL` (optional; web rewrite target for non-auth `/api/*` requests)
  - `NEXT_PUBLIC_SERVER_BASE_URL` (optional; browser direct server base URL when not using rewrite)
  - `POSTGRES_PASSWORD`
  - `AUTH_EMAIL_FROM`
  - `AUTH_EMAIL_SERVER`
- Do not set global `VIRTUAL_HOST`, `LETSENCRYPT_HOST`, `VIRTUAL_PORT`, or `VIRTUAL_PATH` in `.env`.
  - Keep nginx routing values scoped to service `environment` blocks in `docker-compose.production.yml`.
  - Current production routing split:
    - `forgetful-fish-web`: `VIRTUAL_PATH=/`
    - `forgetful-fish-server`: `VIRTUAL_PATH=/ws/`

## OAuth Configuration (Google)

- Authorized JavaScript origins:
  - `https://forgetfulfish.com`
- Authorized redirect URIs:
  - `https://forgetfulfish.com/api/auth/callback/google`

## Deploy

1. Sync card image library (downloads missing Scryfall images):
   - `pnpm cards:download`
   - Note: the sync script skips downloads when `CI=true` or `GITHUB_ACTIONS=true`.
2. Build image:
   - `docker build --build-arg SERVER_API_BASE_URL=http://forgetful-fish-server:4000 -f Dockerfile.web -t forgetful-fish-web:latest .`
   - `docker build -f Dockerfile.server -t forgetful-fish-server:latest .`
3. Start/update services:
   - `docker compose -f docker-compose.production.yml up -d`
4. Apply schema migrations:
   - `docker exec forgetful-fish-web sh -lc 'cd /app && pnpm --filter @forgetful-fish/database run db:migrate:deploy'`

## Validate

- Expect several seconds (8s observed) of self-signed certificate errors after containers are recreated, while the ACME companion re-links certs. `scripts/deploy-prod.sh` waits for this before its smoke test.
- Run smoke test:
  - `./scripts/auth-smoke.sh https://forgetfulfish.com`
- Email magic-link abuse guard:
  - Requests are limited to 5 per 10 minutes per IP+email tuple.
- Manual OAuth check:
  - Visit `https://www.forgetfulfish.com/` and verify redirect to apex.
  - Sign in with Google and confirm redirect back to `/auth/verify`.

## Operations

- Container status:
  - `docker ps --filter name=forgetful-fish-web --filter name=forgetful-fish-server --filter name=forgetful-fish-postgres`
- Web logs:
  - `docker logs -f forgetful-fish-web`
- Server logs:
  - `docker logs -f forgetful-fish-server`
- DB logs:
  - `docker logs -f forgetful-fish-postgres`

## Dynamic DNS (Gandi)

- Purpose:
  - Keep `A` records for `@`, `staging`, and `www` aligned with current WAN IPv4 on dynamic-IP hosts.
- Updater script:
  - `scripts/gandi-ddns-update.py` (installed on host as `/usr/local/bin/gandi-ddns-update`).
  - Uses Gandi PAT Bearer auth and updates records via LiveDNS API.
- Host config file (`root:root`, `0600`):
  - `/etc/gandi-ddns.env`
  - Required keys: `GANDI_PAT`, `GANDI_DOMAIN`, `GANDI_RECORDS`, `GANDI_TTL`, `IPV4_PROVIDER`.
- Systemd units on host:
  - Service: `/etc/systemd/system/gandi-ddns.service`
  - Timer: `/etc/systemd/system/gandi-ddns.timer`
  - Cadence: `OnUnitActiveSec=5min` with `Persistent=true`.
- Verify:
  - `sudo systemctl status gandi-ddns.timer --no-pager`
  - `sudo journalctl -u gandi-ddns.service -n 100 --no-pager`
  - `dig @ns-115-a.gandi.net +noall +answer forgetfulfish.com A`
  - `dig @ns-115-a.gandi.net +noall +answer staging.forgetfulfish.com A`
  - `dig @ns-115-a.gandi.net +noall +answer www.forgetfulfish.com A`

## Reverse Proxy Hardening

- WebSocket `/ws/*` routing is handled by container env (`VIRTUAL_PATH=/ws/` on `forgetful-fish-server`) rather than custom vhost location files.
- Keep `/api/auth/*` handled by `forgetful-fish-web`; do not add proxy overrides that bypass NextAuth routes.

- Current production policy blocks common scanner paths:
  - `/.env*`
  - `/.git*`
  - `/xmlrpc.php`
  - `/wp-admin/*`, `/wp-content/*`, `/wp-includes/*`
  - `/wp-login.php`, `/wp-config.php`, `/wp-cron.php`, `/wp-trackback.php`
- Validate and apply:
  - `docker exec nginx-proxy nginx -t`
  - `docker exec nginx-proxy nginx -s reload`

## Rollback

1. Roll back web image tag and redeploy:
   - `docker tag <previous-image-id> forgetful-fish-web:latest`
   - `docker compose -f docker-compose.production.yml up -d forgetful-fish-web`
2. If migration introduced issues, restore database backup before restarting web.

## Backup Expectations

- Take daily Postgres volume snapshot (`forgetful-fish-postgres-data`).
- Run periodic restore drill to a disposable container and verify auth tables.
