# Rollback Procedures

---

## App rollback (most common case)

Roll back the app to the previous Docker image. No database changes required
for most rollbacks because migrations are additive and backward compatible.

### Automatic rollback via script

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244
/opt/amconsultingllc/deploy/rollback-vps.sh
# Type 'rollback' to confirm
```

This restores the image tag saved in `/opt/amconsultingllc/.previous_image`.

### Rollback to a specific image tag

```bash
/opt/amconsultingllc/deploy/rollback-vps.sh \
  ghcr.io/hassenyare89-dot/amconsultingllc:app-abc1234
```

Find available image tags at:
**GitHub → Packages → amconsultingllc → Package versions**

### Manual rollback

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244
cd /opt/amconsultingllc

# Edit .env to set the previous image tag:
nano .env
# Change: APP_IMAGE=ghcr.io/hassenyare89-dot/amconsultingllc:app-PREVIOUS_SHA

docker pull "ghcr.io/hassenyare89-dot/amconsultingllc:app-PREVIOUS_SHA"
docker compose -f docker-compose.hostinger.yml --env-file .env \
  -p amconsultingllc up -d app
```

---

## Database rollback

**Only needed if a migration introduced a data error.**
Database migrations are additive; the previous app version works with the new
schema (extra columns are ignored). Most app rollbacks do not require this.

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244
cd /opt/amconsultingllc

# 1. Take a fresh backup of the current state first:
DC_ARGS="-f docker-compose.hostinger.yml --env-file .env" ./deploy/backup.sh

# 2. Restore the pre-migration database dump:
DC_ARGS="-f docker-compose.hostinger.yml --env-file .env" \
  ./deploy/restore.sh \
  /var/lib/docker/volumes/amconsultingllc_backups/_data/amcms-PRE-MIGRATION.dump

# 3. Roll back the app image:
./deploy/rollback-vps.sh
```

---

## Caddy rollback

If the Caddy configuration change broke something:

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244

# List backups:
ls -lh /opt/builderstech/Caddyfile.bak.*

# Restore the most recent backup:
cp /opt/builderstech/Caddyfile.bak.TIMESTAMP /opt/builderstech/Caddyfile

# Reload Caddy (zero downtime):
docker exec builderstech-caddy-1 caddy reload --config /etc/caddy/Caddyfile
```

**To roll back without interrupting BuildersTech:**
`caddy reload` applies the new configuration without stopping the server.
If the new configuration is invalid, `caddy validate` catches it before `reload`.

---

## Full stack rollback

Worst case: roll back everything to a known-good state.

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244
cd /opt/amconsultingllc

# 1. Take a current state backup (even if broken; useful for diagnosis):
DC_ARGS="-f docker-compose.hostinger.yml --env-file .env" ./deploy/backup.sh || true

# 2. Roll back the app image:
./deploy/rollback-vps.sh

# 3. If database restore is also needed:
DC_ARGS="-f docker-compose.hostinger.yml --env-file .env" \
  ./deploy/restore.sh PRE-RELEASE-DUMP.dump

# 4. Roll back the Caddyfile if needed:
cp /opt/builderstech/Caddyfile.bak.TIMESTAMP /opt/builderstech/Caddyfile
docker exec builderstech-caddy-1 caddy reload --config /etc/caddy/Caddyfile
```

---

## Rollback via GitHub Actions

To trigger a rollback through the CI/CD pipeline (uses a known-good image tag):

1. Go to **GitHub → Actions → Deploy — Hostinger VPS**
2. Click **Run workflow**
3. Enter the image tag in the `image_tag` field:
   `ghcr.io/hassenyare89-dot/amconsultingllc:app-abc1234`
4. Click **Run workflow**
5. Approve in the `production-hostinger` environment if reviewer approval is enabled

This approach uses the same deployment pipeline with its health check verification,
providing confirmation that the rollback target is healthy before it goes live.

---

## Migration status check

After any rollback, verify which migrations are applied:

```bash
docker compose -f /opt/amconsultingllc/docker-compose.hostinger.yml \
  --env-file /opt/amconsultingllc/.env \
  -p amconsultingllc \
  exec app node scripts/migrate.mjs --status
```

---

## Decision tree

```
App behaving incorrectly after deploy?
  │
  ├─ Functionality broken (not data) → App rollback only
  │     rollback-vps.sh
  │
  ├─ Data corrupted by migration → Database + app rollback
  │     backup.sh → restore.sh → rollback-vps.sh
  │
  ├─ HTTPS broken / Caddy issue → Caddy rollback
  │     cp Caddyfile.bak.* Caddyfile → caddy reload
  │
  └─ Unknown / multiple systems → Full stack rollback
        (all three steps above in order)
```
