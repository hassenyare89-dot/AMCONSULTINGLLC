#!/usr/bin/env bash
# One-time server setup for the Hostinger VPS.
# Run this as root ONCE before the first deployment.
#
# What this script does (read carefully before running):
#   1. Creates the amcms-deploy Linux user (no Docker group membership).
#   2. Installs the root-owned deploy wrapper to /usr/local/bin/amcms-deploy-run.
#   3. Grants amcms-deploy NOPASSWD sudo for that wrapper only (sudoers drop-in).
#   4. Creates /opt/amconsultingllc and clones the repository.
#   5. Creates the amcms_proxy Docker network.
#   6. Connects the existing BuildersTech Caddy to the proxy network.
#   7. Shows the Caddyfile diff, then appends the AMCMS site blocks.
#   8. Validates and hot-reloads Caddy (zero downtime).
#   9. Prints instructions for the next manual steps.
#
# MUST be run on the VPS as root:
#   ssh -i ~/.ssh/hostinger_vps root@2.25.102.244 'bash -s' < deploy/setup-hostinger.sh
#
# Or copy to VPS and run:
#   scp -i ~/.ssh/hostinger_vps deploy/setup-hostinger.sh root@2.25.102.244:/tmp/
#   ssh -i ~/.ssh/hostinger_vps root@2.25.102.244 'bash /tmp/setup-hostinger.sh'
set -euo pipefail

DEPLOY_USER="amcms-deploy"
DEPLOY_DIR="/opt/amconsultingllc"
REPO_URL="https://github.com/hassenyare89-dot/AMCONSULTINGLLC.git"
CADDY_CONTAINER="builderstech-caddy-1"
BT_CADDYFILE="/opt/builderstech/Caddyfile"
AMCMS_CADDY_BLOCKS="$DEPLOY_DIR/deploy/Caddyfile.amcms"
PROXY_NETWORK="amcms_proxy"
WRAPPER_SRC="$DEPLOY_DIR/deploy/amcms-deploy-wrapper.sh"
WRAPPER_DEST="/usr/local/bin/amcms-deploy-run"
SUDOERS_FILE="/etc/sudoers.d/amcms-deploy"

echo "======================================================================"
echo " AM Consulting LLC — Hostinger one-time setup"
echo "======================================================================"
echo ""

# ── 1. Deploy user (no Docker group) ────────────────────────────────────────
echo "[1/9] Creating $DEPLOY_USER user..."
if id "$DEPLOY_USER" &>/dev/null; then
  echo "  $DEPLOY_USER user already exists — skipping"
else
  adduser --disabled-password --gecos "AMCMS deploy" "$DEPLOY_USER"
  echo "  Created user: $DEPLOY_USER"
fi

# Explicitly ensure the user is NOT in the docker group.
# Docker group = unrestricted root access; we use a narrowly-scoped sudo wrapper instead.
if groups "$DEPLOY_USER" | grep -qw docker; then
  gpasswd -d "$DEPLOY_USER" docker
  echo "  Removed $DEPLOY_USER from docker group (wrapper handles docker access)"
fi

mkdir -p "/home/$DEPLOY_USER/.ssh"
chmod 700 "/home/$DEPLOY_USER/.ssh"
touch "/home/$DEPLOY_USER/.ssh/authorized_keys"
chmod 600 "/home/$DEPLOY_USER/.ssh/authorized_keys"
chown -R "$DEPLOY_USER:$DEPLOY_USER" "/home/$DEPLOY_USER/.ssh"
echo "  ~/.ssh prepared. Add the GitHub Actions deploy public key to:"
echo "    /home/$DEPLOY_USER/.ssh/authorized_keys"

# ── 2. Project directory ────────────────────────────────────────────────────
echo ""
echo "[2/9] Setting up $DEPLOY_DIR ..."
if [ -d "$DEPLOY_DIR/.git" ]; then
  echo "  Repo already cloned — pulling latest main..."
  sudo -u "$DEPLOY_USER" git -C "$DEPLOY_DIR" pull origin main
else
  echo "  Cloning repository..."
  git clone "$REPO_URL" "$DEPLOY_DIR"
  chown -R "$DEPLOY_USER:$DEPLOY_USER" "$DEPLOY_DIR"
  echo "  Cloned to $DEPLOY_DIR"
fi

mkdir -p "$DEPLOY_DIR/backups"
chown "$DEPLOY_USER:$DEPLOY_USER" "$DEPLOY_DIR/backups"

# ── 3. Install root-owned deploy wrapper ────────────────────────────────────
echo ""
echo "[3/9] Installing deploy wrapper to $WRAPPER_DEST ..."
[ -f "$WRAPPER_SRC" ] || { echo "  ERROR: $WRAPPER_SRC not found in repo" >&2; exit 1; }

cp "$WRAPPER_SRC" "$WRAPPER_DEST"
chown root:root "$WRAPPER_DEST"
chmod 755 "$WRAPPER_DEST"
echo "  Installed $WRAPPER_DEST (owner root:root, mode 755)"

# ── 4. Sudoers drop-in ───────────────────────────────────────────────────────
echo ""
echo "[4/9] Configuring sudoers for $DEPLOY_USER ..."
# Validate visudo accepts the new rule before writing.
SUDOERS_CONTENT="$DEPLOY_USER ALL=(root) NOPASSWD: $WRAPPER_DEST"
echo "$SUDOERS_CONTENT" | visudo -c -f - 2>&1 || {
  echo "  ERROR: sudoers syntax check failed" >&2
  exit 1
}
echo "$SUDOERS_CONTENT" > "$SUDOERS_FILE"
chmod 440 "$SUDOERS_FILE"
echo "  Written $SUDOERS_FILE"
echo "  $DEPLOY_USER may ONLY run: sudo $WRAPPER_DEST <subcmd>"

# ── 5. Shared proxy network ─────────────────────────────────────────────────
echo ""
echo "[5/9] Creating Docker network $PROXY_NETWORK ..."
if docker network inspect "$PROXY_NETWORK" &>/dev/null; then
  echo "  Network $PROXY_NETWORK already exists — skipping"
else
  docker network create "$PROXY_NETWORK"
  echo "  Created Docker network: $PROXY_NETWORK"
fi

# ── 6. Connect Caddy to proxy network ───────────────────────────────────────
echo ""
echo "[6/9] Connecting $CADDY_CONTAINER to $PROXY_NETWORK ..."
if docker network inspect "$PROXY_NETWORK" --format '{{range .Containers}}{{.Name}}{{println}}{{end}}' \
     | grep -q "^${CADDY_CONTAINER}$"; then
  echo "  $CADDY_CONTAINER is already on $PROXY_NETWORK — skipping"
else
  docker network connect "$PROXY_NETWORK" "$CADDY_CONTAINER"
  echo "  Connected $CADDY_CONTAINER to $PROXY_NETWORK"
fi

# ── 7. Extend Caddyfile ─────────────────────────────────────────────────────
echo ""
echo "[7/9] Extending BuildersTech Caddyfile with AMCMS site blocks..."

AMCMS_MARKER="# ==== AM Consulting LLC — added by setup-hostinger.sh ===="

if grep -qF "$AMCMS_MARKER" "$BT_CADDYFILE" 2>/dev/null; then
  echo "  AMCMS blocks already present in $BT_CADDYFILE — skipping"
else
  [ -f "$AMCMS_CADDY_BLOCKS" ] || {
    echo "  ERROR: $AMCMS_CADDY_BLOCKS not found in repo" >&2; exit 1
  }

  # Build the content to be appended.
  APPEND_CONTENT="$(printf '\n%s\n' "$AMCMS_MARKER"; cat "$AMCMS_CADDY_BLOCKS")"

  # Show the operator exactly what will be appended before touching the file.
  echo "  ── Caddyfile change to be applied ──────────────────────────────"
  echo "$APPEND_CONTENT" | head -60
  echo "  ── end of change ───────────────────────────────────────────────"
  echo ""

  # Back up the current Caddyfile.
  BACKUP="${BT_CADDYFILE}.bak.$(date +%Y%m%dT%H%M%SZ)"
  cp "$BT_CADDYFILE" "$BACKUP"
  echo "  Backed up Caddyfile → $BACKUP"

  printf '%s\n' "$APPEND_CONTENT" >> "$BT_CADDYFILE"
  echo "  Appended AMCMS blocks to $BT_CADDYFILE"
fi

# ── 8. Validate and reload Caddy ────────────────────────────────────────────
echo ""
echo "[8/9] Validating Caddy configuration..."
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

# ── 9. Next steps ─────────────────────────────────────────────────────────
echo ""
echo "[9/9] Setup complete. Required manual steps:"
echo ""
echo "  A) Create .env on the VPS:"
echo "       cp $DEPLOY_DIR/.env.example $DEPLOY_DIR/.env"
echo "       chmod 600 $DEPLOY_DIR/.env"
echo "       chown $DEPLOY_USER:$DEPLOY_USER $DEPLOY_DIR/.env"
echo "       nano $DEPLOY_DIR/.env"
echo "     Fill in ALL required secrets (see docs/PRODUCTION_ENVIRONMENT.md)."
echo "     Use: openssl rand -base64 48 | tr -d '\\n/+=' ; echo"
echo "     for AUTH_SECRET, IP_HASH_SALT, CRON_SECRET, POSTGRES_SUPERUSER_PASSWORD, APP_DB_PASSWORD."
echo ""
echo "  B) Add the GitHub Actions deploy public key:"
echo "       nano /home/$DEPLOY_USER/.ssh/authorized_keys"
echo "     Paste the ed25519 public key from GITHUB_ACTIONS_SETUP.md."
echo "     Restrict it to your project directory (defence in depth):"
echo "       restrict,command=\"$DEPLOY_DIR/deploy/deploy-vps.sh\" ssh-ed25519 AAAA..."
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
