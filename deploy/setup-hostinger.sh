#!/usr/bin/env bash
# One-time server setup for the Hostinger VPS.
# Run this as root ONCE before the first deployment.
#
# What this script does (all read carefully before running):
#   1. Creates the `deploy` Linux user, adds it to the docker group.
#   2. Creates /opt/amconsultingllc and clones the repository.
#   3. Creates the amcms_proxy Docker network.
#   4. Connects the existing BuildersTech Caddy to the proxy network.
#   5. Appends the AMCMS Caddyfile blocks to the BuildersTech Caddyfile.
#   6. Validates and hot-reloads Caddy (zero downtime).
#   7. Prints instructions for the next manual steps.
#
# MUST be run on the VPS as root:
#   ssh -i ~/.ssh/hostinger_vps root@2.25.102.244 'bash -s' < deploy/setup-hostinger.sh
#
# Or copy to VPS and run:
#   scp -i ~/.ssh/hostinger_vps deploy/setup-hostinger.sh root@2.25.102.244:/tmp/
#   ssh -i ~/.ssh/hostinger_vps root@2.25.102.244 'bash /tmp/setup-hostinger.sh'
set -euo pipefail

DEPLOY_DIR="/opt/amconsultingllc"
REPO_URL="https://github.com/hassenyare89-dot/AMCONSULTINGLLC.git"
CADDY_CONTAINER="builderstech-caddy-1"
BT_CADDYFILE="/opt/builderstech/Caddyfile"
AMCMS_CADDY_BLOCKS="$DEPLOY_DIR/deploy/Caddyfile.amcms"
PROXY_NETWORK="amcms_proxy"

echo "======================================================================"
echo " AM Consulting LLC — Hostinger one-time setup"
echo "======================================================================"
echo ""

# ── 1. Deploy user ──────────────────────────────────────────────────────────
echo "[1/7] Creating deploy user..."
if id deploy &>/dev/null; then
  echo "  deploy user already exists — skipping"
else
  adduser --disabled-password --gecos "AMCMS deploy" deploy
  echo "  Created user: deploy"
fi
usermod -aG docker deploy
echo "  deploy added to docker group"

# Create .ssh for the deploy user (GitHub Actions will add its key here).
mkdir -p /home/deploy/.ssh
chmod 700 /home/deploy/.ssh
touch /home/deploy/.ssh/authorized_keys
chmod 600 /home/deploy/.ssh/authorized_keys
chown -R deploy:deploy /home/deploy/.ssh
echo "  ~/.ssh prepared. Add the GitHub Actions deploy public key to:"
echo "    /home/deploy/.ssh/authorized_keys"

# ── 2. Project directory ────────────────────────────────────────────────────
echo ""
echo "[2/7] Setting up $DEPLOY_DIR ..."
if [ -d "$DEPLOY_DIR/.git" ]; then
  echo "  Repo already cloned — pulling latest main..."
  sudo -u deploy git -C "$DEPLOY_DIR" pull origin main
else
  echo "  Cloning repository..."
  git clone "$REPO_URL" "$DEPLOY_DIR"
  chown -R deploy:deploy "$DEPLOY_DIR"
  echo "  Cloned to $DEPLOY_DIR"
fi

# Ensure the backups directory exists and is writable by deploy.
mkdir -p "$DEPLOY_DIR/backups"
chown deploy:deploy "$DEPLOY_DIR/backups"

# ── 3. Shared proxy network ─────────────────────────────────────────────────
echo ""
echo "[3/7] Creating Docker network $PROXY_NETWORK ..."
if docker network inspect "$PROXY_NETWORK" &>/dev/null; then
  echo "  Network $PROXY_NETWORK already exists — skipping"
else
  docker network create "$PROXY_NETWORK"
  echo "  Created Docker network: $PROXY_NETWORK"
fi

# ── 4. Connect Caddy to proxy network ───────────────────────────────────────
echo ""
echo "[4/7] Connecting $CADDY_CONTAINER to $PROXY_NETWORK ..."
if docker network inspect "$PROXY_NETWORK" --format '{{range .Containers}}{{.Name}}{{println}}{{end}}' | grep -q "^${CADDY_CONTAINER}$"; then
  echo "  $CADDY_CONTAINER is already on $PROXY_NETWORK — skipping"
else
  docker network connect "$PROXY_NETWORK" "$CADDY_CONTAINER"
  echo "  Connected $CADDY_CONTAINER to $PROXY_NETWORK"
fi

# ── 5. Extend Caddyfile ─────────────────────────────────────────────────────
echo ""
echo "[5/7] Extending BuildersTech Caddyfile with AMCMS site blocks..."

AMCMS_MARKER="# ==== AM Consulting LLC — added by setup-hostinger.sh ===="

if grep -qF "$AMCMS_MARKER" "$BT_CADDYFILE" 2>/dev/null; then
  echo "  AMCMS blocks already present in $BT_CADDYFILE — skipping"
else
  # Back up the current Caddyfile before modifying.
  cp "$BT_CADDYFILE" "${BT_CADDYFILE}.bak.$(date +%Y%m%dT%H%M%SZ)"
  echo "  Backed up Caddyfile to ${BT_CADDYFILE}.bak.*"

  if [ ! -f "$AMCMS_CADDY_BLOCKS" ]; then
    echo "  ERROR: $AMCMS_CADDY_BLOCKS not found in repo" >&2
    exit 1
  fi

  {
    echo ""
    echo "$AMCMS_MARKER"
    cat "$AMCMS_CADDY_BLOCKS"
  } >> "$BT_CADDYFILE"
  echo "  Appended AMCMS blocks to $BT_CADDYFILE"
fi

# ── 6. Validate and reload Caddy ────────────────────────────────────────────
echo ""
echo "[6/7] Validating Caddy configuration..."
if ! docker exec "$CADDY_CONTAINER" caddy validate --config /etc/caddy/Caddyfile 2>&1; then
  echo ""
  echo "  ERROR: Caddy config invalid. Restoring backup..." >&2
  LATEST_BACKUP=$(ls -t "${BT_CADDYFILE}.bak."* 2>/dev/null | head -1)
  if [ -n "$LATEST_BACKUP" ]; then
    cp "$LATEST_BACKUP" "$BT_CADDYFILE"
    echo "  Restored $BT_CADDYFILE from $LATEST_BACKUP" >&2
  fi
  exit 1
fi
echo "  Caddy config is valid."

echo "  Reloading Caddy (zero-downtime hot reload)..."
docker exec "$CADDY_CONTAINER" caddy reload --config /etc/caddy/Caddyfile
echo "  Caddy reloaded successfully."

# ── 7. Next steps ────────────────────────────────────────────────────────────
echo ""
echo "[7/7] Setup complete. Required manual steps:"
echo ""
echo "  A) Create .env on the VPS:"
echo "       cp $DEPLOY_DIR/.env.example $DEPLOY_DIR/.env"
echo "       chmod 600 $DEPLOY_DIR/.env"
echo "       nano $DEPLOY_DIR/.env"
echo "     Fill in ALL required secrets (see docs/PRODUCTION_ENVIRONMENT.md)."
echo "     Use: openssl rand -base64 48 | tr -d '\\n/+=' ; echo"
echo "     for AUTH_SECRET, IP_HASH_SALT, CRON_SECRET, POSTGRES_SUPERUSER_PASSWORD, APP_DB_PASSWORD."
echo ""
echo "  B) Add the GitHub Actions deploy public key:"
echo "       nano /home/deploy/.ssh/authorized_keys"
echo "     (paste the ed25519 public key generated during GitHub Actions setup)"
echo ""
echo "  C) Set APP_IMAGE in .env to the first deployed image tag."
echo "     GitHub Actions will update this automatically on each deploy."
echo ""
echo "  D) Update DNS: point amconsultingllc.net A record to 2.25.102.244"
echo "     (DO NOT do this until the app is deployed and healthy)"
echo ""
echo "  E) After DNS propagates, Caddy will auto-issue the Let's Encrypt certificate."
echo "     Check with: docker exec builderstech-caddy-1 caddy validate 2>&1"
echo ""
echo "======================================================================"
