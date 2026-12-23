# Backup and Restore

---

## Automated backups

The `amconsultingllc-scheduler-1` container runs a loop that:

| Time (UTC) | Action |
|---|---|
| ~03:15 | `pg_dump -Fc` → `/backups/amcms-<timestamp>.dump` |
| ~03:15 | `tar -czf` uploaded files → `/backups/storage-<date>.tar.gz` |
| ~06:00 | `POST /api/cron/maintenance` (publishing, reminders, cleanup) |

Backups older than `BACKUP_KEEP_DAYS` (default 14) are automatically deleted.

Check scheduler logs:
```bash
docker compose -f /opt/amconsultingllc/docker-compose.hostinger.yml \
  --env-file /opt/amconsultingllc/.env \
  -p amconsultingllc \
  logs -f scheduler
```

---

## On-demand backup

Run before any major change (update, schema migration, rollback):

```bash
cd /opt/amconsultingllc
DC_ARGS="-f docker-compose.hostinger.yml --env-file .env"
./deploy/backup.sh

# Or manually:
TS=$(date -u +%Y%m%dT%H%M%SZ)
docker compose -f docker-compose.hostinger.yml --env-file .env \
  -p amconsultingllc exec -T db \
  pg_dump -U postgres -d amcms -Fc > "backups/amcms-$TS.dump"
```

---

## Off-site backups (required)

**A backup on the same disk does not survive a lost server.**
Copy backups off the VPS at minimum daily.

### Option A: rclone to object storage (recommended)

Install rclone on the VPS, configure an S3-compatible destination (Backblaze B2,
Cloudflare R2, AWS S3, etc.):

```bash
apt-get install -y rclone

# Configure once:
rclone config
# → name: b2  (or r2, s3, etc.)
# → type: s3
# → Follow the prompts for your provider

# Test:
rclone ls b2:your-bucket-name/amcms-backups/

# Add to crontab (root):
crontab -e
# Add:
# 30 4 * * * rclone sync /var/lib/docker/volumes/amconsultingllc_backups/_data \
#   b2:your-bucket/amcms-backups/ --log-file=/var/log/rclone-amcms.log 2>&1
```

### Option B: scp / rsync to another machine

```bash
# From your local machine:
rsync -avz --delete \
  -e "ssh -i ~/.ssh/hostinger_vps" \
  "root@2.25.102.244:/var/lib/docker/volumes/amconsultingllc_backups/_data/" \
  ~/amcms-backups/
```

> **Privacy note:** Backups may contain personal data (contact submissions, driver
> documents). Store off-site copies encrypted. Restrict access.

---

## Accessing backup files

The `backups` volume is at `/var/lib/docker/volumes/amconsultingllc_backups/_data/`
on the VPS host.

```bash
ls -lh /var/lib/docker/volumes/amconsultingllc_backups/_data/
```

---

## Restore procedure

**This is destructive — it replaces the live database.**
Take a fresh backup first.

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244
cd /opt/amconsultingllc

# List available backups:
ls -lh /var/lib/docker/volumes/amconsultingllc_backups/_data/

# Restore database + uploaded files:
DC_ARGS="-f docker-compose.hostinger.yml --env-file .env" \
  ./deploy/restore.sh \
  /var/lib/docker/volumes/amconsultingllc_backups/_data/amcms-20261201T031500Z.dump \
  /var/lib/docker/volumes/amconsultingllc_backups/_data/storage-20261201.tar.gz
```

The restore script:
1. Asks you to type `restore` to confirm
2. Stops the app and scheduler
3. Drops and recreates the `amcms` database
4. Restores the dump with `pg_restore`
5. If a storage archive is provided, replaces `/data/storage`
6. Restarts the app and scheduler

---

## Restore drill (quarterly)

Test restores quarterly using a temporary server or by restoring to a named test database:

```bash
# Non-destructive test: restore to a temporary database
docker exec amconsultingllc-db-1 psql -U postgres \
  -c "CREATE DATABASE amcms_restore_test OWNER amcms"

docker exec -i amconsultingllc-db-1 pg_restore \
  -U postgres -d amcms_restore_test --no-owner --role=amcms \
  < /path/to/backup.dump

# Verify row counts
docker exec amconsultingllc-db-1 psql -U amcms -d amcms_restore_test \
  -c "SELECT schemaname, tablename, n_live_tup FROM pg_stat_user_tables ORDER BY n_live_tup DESC LIMIT 20"

# Clean up
docker exec amconsultingllc-db-1 psql -U postgres \
  -c "DROP DATABASE amcms_restore_test"
```

---

## Backup retention policy

| Storage tier | Retention |
|---|---|
| On-VPS backups | 14 days (configurable via `BACKUP_KEEP_DAYS`) |
| Off-site backups | Minimum 90 days recommended |
| Pre-deployment snapshots | Keep for at least 30 days after each major release |

---

## Migration notes

Database migrations are **additive only** (new columns/tables, never drop).
The previous app version ignores new columns, so a code rollback does not
require a database rollback in most cases. Only restore a database backup if
a migration introduced a data error or the database is otherwise corrupted.
