# Hostinger VPS Deployment Guide

AM Consulting LLC website + AMCMS on the shared Hostinger VPS (`srv1897056`, `2.25.102.244`).

> **This VPS already runs BuildersTech.** Every step here is designed to run alongside
> that production application without touching it.

---

## Architecture on this VPS

```
Internet ─── 80/443 ──▶ builderstech-caddy-1 (shared reverse proxy)
                              │                    │
                              ▼                    ▼
                     BuildersTech app:3000   amconsultingllc-app-1:3000
                              │                    │
                       builderstech_internal   amcms_proxy (shared)
                              │                    │
                       builderstech-postgres-1  amconsultingllc-db-1
                                               amconsultingllc-scheduler-1
```

**Docker Compose project name:** `amconsultingllc`
**Compose file on VPS:** `/opt/amconsultingllc/docker-compose.hostinger.yml`
**Environment file:** `/opt/amconsultingllc/.env` (600, owned by amcms-deploy)

---

## Prerequisites

Before starting:

- [ ] GitHub Actions setup complete (see `GITHUB_ACTIONS_SETUP.md`)
- [ ] All required GitHub Secrets added (see `PRODUCTION_ENVIRONMENT.md`)
- [ ] `amconsultingllc.net` DNS A record currently pointing elsewhere — **do not change DNS yet**
- [ ] SSH access to VPS as root: `ssh -i ~/.ssh/hostinger_vps root@2.25.102.244`

---

## Step 1 — One-time server setup

Run the setup script from your local machine. It is entirely non-destructive to BuildersTech:

```bash
# From your local AMCONSULTINGLLC project directory:
scp -i ~/.ssh/hostinger_vps \
  deploy/setup-hostinger.sh \
  root@2.25.102.244:/tmp/setup-hostinger.sh

ssh -i ~/.ssh/hostinger_vps root@2.25.102.244 'bash /tmp/setup-hostinger.sh'
```

What the script does:
1. Creates the `amcms-deploy` Linux user — **no Docker group membership**
2. Installs the root-owned deploy wrapper to `/usr/local/bin/amcms-deploy-run`
3. Grants `amcms-deploy` NOPASSWD sudo for that wrapper only (sudoers drop-in)
4. Clones the repository to `/opt/amconsultingllc`
5. Creates the `amcms_proxy` Docker network
6. Connects `builderstech-caddy-1` to `amcms_proxy`
7. Shows the Caddyfile diff, then appends AMCMS site blocks to `/opt/builderstech/Caddyfile`
8. Validates and hot-reloads Caddy (zero downtime, BuildersTech unaffected)

> **Caddy hot-reload** (`caddy reload`) applies configuration changes without
> interrupting existing connections. BuildersTech continues serving normally.

---

## Step 2 — Add the GitHub Actions deploy key

After running the setup script, add the GitHub Actions public key to the deploy user:

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244
nano /home/amcms-deploy/.ssh/authorized_keys
# Paste the ED25519 public key you generated in GITHUB_ACTIONS_SETUP.md
```

Restrict the key to your project directory for defence in depth:
```
restrict,command="/opt/amconsultingllc/deploy/deploy-vps.sh" ssh-ed25519 AAAA...
```
Or use it unrestricted if you need manual SSH access via this key for debugging.

---

## Step 3 — Create the production .env

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244

cd /opt/amconsultingllc
cp .env.example .env
chmod 600 .env
chown amcms-deploy:amcms-deploy .env

# Generate secrets (run once per secret):
openssl rand -base64 48 | tr -d '\n/+=' ; echo
```

Fill in ALL required values. See `docs/PRODUCTION_ENVIRONMENT.md` for the full list.
Add `APP_IMAGE=placeholder` (GitHub Actions will update it on first deploy).

---

## Step 4 — Trigger the first deployment

The first deployment requires manual approval via the GitHub `production-hostinger` environment.

1. Push this branch (`feature/hostinger-deployment`) to main (or open a PR and merge it).
2. The `CI` workflow runs first and must pass.
3. The `Deploy — Hostinger VPS` workflow starts and **pauses for approval**.
4. Go to **GitHub → Actions → Deploy — Hostinger VPS → Review deployments**.
5. Approve after reviewing the build.

GitHub Actions will:
- Build the Docker image with Bun/Nitro → push to GHCR
- SSH to the VPS as `amcms-deploy` and run `deploy/deploy-vps.sh`
- Pull the image, start containers, wait for health check

---

## Step 5 — Create the first administrator

After the app is running and healthy:

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244

docker compose \
  -f /opt/amconsultingllc/docker-compose.hostinger.yml \
  --env-file /opt/amconsultingllc/.env \
  -p amconsultingllc \
  exec app node scripts/create-admin.mjs owner@amconsultingllc.net "Owner Name"
```

It prints a **one-time link** (valid 24 h). Open it, set a password, enroll TOTP MFA.
Invite additional staff from **AMCMS → Users**.

---

## Step 6 — Verify before DNS cutover

While DNS still points to the old server, verify the new deployment:

```bash
# Health check
curl -sf http://2.25.102.244/api/health \
  -H "Host: amconsultingllc.net" | python3 -m json.tool

# Or via the VPS hostname
curl -sf https://srv1897056.hstgr.cloud/api/health
```

Smoke tests to run manually:
- [ ] Home page loads
- [ ] Contact form submits (check AMCMS → CRM → Website submissions)
- [ ] Driver registration form submits
- [ ] Staff sign-in works (`/admin`)
- [ ] MFA enrollment completes
- [ ] Admin panel navigation loads all sections

---

## Step 7 — DNS cutover

Only when Step 6 passes. Update your DNS provider:

| Type | Name | Value | TTL |
|------|------|-------|-----|
| A | `amconsultingllc.net` | `2.25.102.244` | 300 |
| A | `www.amconsultingllc.net` | `2.25.102.244` | 300 |

Wait for TTL to expire (lower it to 300s at least 1h before cutover).

After DNS propagates:
- Caddy automatically issues the Let's Encrypt certificate.
- Check: `docker exec builderstech-caddy-1 caddy validate 2>&1`

For email (if using Resend):
| Type | Name | Value |
|------|------|-------|
| TXT | `@` or `amconsultingllc.net` | SPF record from Resend |
| TXT | `resend._domainkey` | DKIM record from Resend |
| TXT | `_dmarc` | `v=DMARC1; p=quarantine; rua=mailto:info@amconsultingllc.net` |

---

## Operations cheat-sheet

```bash
COMPOSE="docker compose -f /opt/amconsultingllc/docker-compose.hostinger.yml \
  --env-file /opt/amconsultingllc/.env -p amconsultingllc"

# Status / health
$COMPOSE ps
curl -s https://amconsultingllc.net/api/health | python3 -m json.tool

# Logs
$COMPOSE logs -f app           # app logs
$COMPOSE logs -f scheduler     # nightly backup + maintenance logs
docker compose -f /opt/builderstech/docker-compose.prod.yml logs -f caddy  # Caddy logs

# Restart app
$COMPOSE restart app

# Database shell
$COMPOSE exec db psql -U amcms -d amcms

# Migration status
$COMPOSE exec app node scripts/migrate.mjs --status

# Manual backup (before any major change)
DC_ARGS="-f /opt/amconsultingllc/docker-compose.hostinger.yml \
  --env-file /opt/amconsultingllc/.env" \
  /opt/amconsultingllc/deploy/backup.sh

# Rollback
/opt/amconsultingllc/deploy/rollback-vps.sh
```

---

## Media serving

The app serves `/media/*` through the Node.js server for the initial deployment.
To optimise with Caddy static file serving (better byte-range support for the
hero video on Safari), add the media directory mount to the BuildersTech Caddy:

1. Edit `/opt/builderstech/docker-compose.prod.yml` → add to `caddy.volumes`:
   ```yaml
   - /opt/amconsultingllc/public/media:/srv/amcms-media:ro
   ```
2. Add to the AMCMS Caddyfile block (in `/opt/builderstech/Caddyfile`):
   ```caddy
   handle_path /media/* {
     root * /srv/amcms-media
     header Cache-Control "public, max-age=604800"
     file_server
   }
   ```
3. Restart only Caddy: `docker compose -f /opt/builderstech/docker-compose.prod.yml up -d caddy`

---

## Security notes

- The database (`amconsultingllc-db-1`) has no published ports. It is unreachable from the internet.
- The app (`amconsultingllc-app-1`) is not exposed; only Caddy can reach it.
- MFA is enforced for all AMCMS staff (`AMCMS_REQUIRE_MFA=true`).
- Secrets live only in `/opt/amconsultingllc/.env` (chmod 600).
- See `docs/06-SECURITY.md` and `docs/PRODUCTION_ENVIRONMENT.md`.

---

## Pending OS security updates

As of the deployment date, the VPS has 61 pending OS security updates.
Apply them during a maintenance window (after initial deployment is stable):

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244

apt-get update && apt-get -y upgrade
# Check if reboot is required:
[ -f /var/run/reboot-required ] && echo "REBOOT REQUIRED" && cat /var/run/reboot-required.pkgs
```

Reboot requires approval (BuildersTech and AMCMS both restart automatically via
`restart: unless-stopped`). Confirm with the site owner before rebooting.
