#!/usr/bin/env bash
# One-time server setup for the Hostinger VPS.
# Run this as root ONCE before the first deployment.
#
# What this script does (read carefully before running):
#   1. Creates the amcms-deploy Linux user (no Docker group membership).
#   2. Installs the root-owned deploy wrapper to /usr/local/bin/amcms-deploy-run.
#   3. Grants amcms-deploy NOPASSWD sudo for that wrapper only (sudoers drop-in).
#   4. Clones the repository to /opt/amconsultingllc owned by root.
#   5. Sets minimal write permissions for amcms-deploy (.env, backups/).
#   6. Creates the amcms_proxy Docker network.
#   7. Connects the existing BuildersTech Caddy to the proxy network.
#   8. Shows the Caddyfile diff, then appends the AMCMS site blocks.
#   9. Validates and hot-reloads Caddy (zero downtime).
#  10. Prints instructions for the next manual steps.
#
# File ownership model after setup:
#   root owns:        /opt/amconsultingllc/ (and all contents except below)
#                     docker-compose.hostinger.yml, deploy/*.sh (read-only for amcms-deploy)
#   amcms-deploy owns: .env (600), .previous_image (600), backups/ (750)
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

# Branch to clone and sync. Defaults to main (the branch that should be used
# in production after PR #16 is merged). Override for pre-merge testing:
#   DEPLOY_BRANCH=feature/hostinger-deployment bash setup-hostinger.sh
DEPLOY_BRANCH="${DEPLOY_BRANCH:-main}"

# HTTPS clone URL. For a PUBLIC repository no token is needed.
# For a PRIVATE repository, set GITHUB_READ_TOKEN to a classic PAT with
# repo (read) scope before running this script:
#   GITHUB_READ_TOKEN=ghp_... bash setup-hostinger.sh
# The token is embedded in the remote URL and stored in git's credential
# store; it is NOT written to any file in the repository.
REPO_OWNER="hassenyare89-dot"
REPO_NAME="AMCONSULTINGLLC"
if [ -n "${GITHUB_READ_TOKEN:-}" ]; then
  REPO_URL="https://${GITHUB_READ_TOKEN}@github.com/${REPO_OWNER}/${REPO_NAME}.git"
  REPO_URL_DISPLAY="https://<token>@github.com/${REPO_OWNER}/${REPO_NAME}.git"
else
  REPO_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}.git"
  REPO_URL_DISPLAY="$REPO_URL"
fi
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
echo "[1/10] Creating $DEPLOY_USER user..."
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
echo "  $DEPLOY_USER has no docker group membership — good."

mkdir -p "/home/$DEPLOY_USER/.ssh"
chmod 700 "/home/$DEPLOY_USER/.ssh"
touch "/home/$DEPLOY_USER/.ssh/authorized_keys"
chmod 600 "/home/$DEPLOY_USER/.ssh/authorized_keys"
chown -R "$DEPLOY_USER:$DEPLOY_USER" "/home/$DEPLOY_USER/.ssh"
echo "  ~/.ssh prepared. Add the GitHub Actions deploy public key to:"
echo "    /home/$DEPLOY_USER/.ssh/authorized_keys"

# ── 2. Project directory ────────────────────────────────────────────────────
echo ""
echo "[2/10] Setting up $DEPLOY_DIR ..."
if [ -d "$DEPLOY_DIR/.git" ]; then
  echo "  Repo already cloned — re-applying permissions (re-run is idempotent)"
  # On re-run, root already owns the dir; permissions are re-applied below.
else
  echo "  Cloning $REPO_URL_DISPLAY (branch: $DEPLOY_BRANCH) as root..."
  git clone --branch "$DEPLOY_BRANCH" --single-branch "$REPO_URL" "$DEPLOY_DIR"
  # If token was embedded in URL, replace remote URL with clean HTTPS URL so
  # the token is not stored in .git/config in plaintext.
  if [ -n "${GITHUB_READ_TOKEN:-}" ]; then
    git -C "$DEPLOY_DIR" remote set-url origin \
      "https://github.com/${REPO_OWNER}/${REPO_NAME}.git"
    # Store token in git credential store for future fetch/pull operations.
    git config --global credential.helper store
    printf 'https://%s:%s@github.com\n' \
      "$REPO_OWNER" "$GITHUB_READ_TOKEN" \
      >> /root/.git-credentials
    chmod 600 /root/.git-credentials
    echo "  Remote URL cleaned; token stored in /root/.git-credentials (chmod 600)"
  fi
  echo "  Cloned to $DEPLOY_DIR (branch: $DEPLOY_BRANCH)"
fi

# Root owns the entire repository tree.
# amcms-deploy can READ everything but can only WRITE to .env, .previous_image, backups/.
echo "  Applying ownership: root owns repo; amcms-deploy owns .env and backups/"
chown -R root:root "$DEPLOY_DIR"
# World-readable so amcms-deploy (not in root group) can traverse and read files.
chmod -R o+rX "$DEPLOY_DIR"
# Privileged files: explicitly root-owned, non-writable by others.
chmod 644 "$DEPLOY_DIR/docker-compose.hostinger.yml"
find "$DEPLOY_DIR/deploy" -name "*.sh" -exec chmod 755 {} \;

# amcms-deploy writable files:
#   .env           — deploy-vps.sh updates APP_IMAGE here
#   .previous_image — deploy-vps.sh saves the previous image for rollback
#   backups/        — scheduler writes pg_dump files here
touch "$DEPLOY_DIR/.env"
chown "$DEPLOY_USER:$DEPLOY_USER" "$DEPLOY_DIR/.env"
chmod 600 "$DEPLOY_DIR/.env"

touch "$DEPLOY_DIR/.previous_image"
chown "$DEPLOY_USER:$DEPLOY_USER" "$DEPLOY_DIR/.previous_image"
chmod 600 "$DEPLOY_DIR/.previous_image"

install -d -m 750 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$DEPLOY_DIR/backups"
echo "  Ownership applied."

# ── 3. Install root-owned deploy wrapper ────────────────────────────────────
echo ""
echo "[3/10] Installing deploy wrapper to $WRAPPER_DEST ..."
[ -f "$WRAPPER_SRC" ] || { echo "  ERROR: $WRAPPER_SRC not found in repo" >&2; exit 1; }

cp "$WRAPPER_SRC" "$WRAPPER_DEST"
chown root:root "$WRAPPER_DEST"
chmod 755 "$WRAPPER_DEST"
echo "  Installed $WRAPPER_DEST (owner root:root, mode 755)"
# Verify the installed copy is from the branch that was cloned.
INSTALLED_SHA=$(sha256sum "$WRAPPER_DEST" | cut -d' ' -f1)
SOURCE_SHA=$(sha256sum "$WRAPPER_SRC"  | cut -d' ' -f1)
if [ "$INSTALLED_SHA" != "$SOURCE_SHA" ]; then
  echo "  ERROR: sha256 mismatch — installed wrapper does not match source" >&2
  exit 1
fi
echo "  sha256 verified: wrapper matches source from branch '$DEPLOY_BRANCH'"

# ── 4. Sudoers drop-in ───────────────────────────────────────────────────────
echo ""
echo "[4/10] Configuring sudoers for $DEPLOY_USER ..."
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
echo "[5/10] Creating Docker network $PROXY_NETWORK ..."
if docker network inspect "$PROXY_NETWORK" &>/dev/null; then
  echo "  Network $PROXY_NETWORK already exists — skipping"
else
  docker network create "$PROXY_NETWORK"
  echo "  Created Docker network: $PROXY_NETWORK"
fi

# ── 6. Connect Caddy to proxy network ───────────────────────────────────────
echo ""
echo "[6/10] Connecting $CADDY_CONTAINER to $PROXY_NETWORK ..."
if docker network inspect "$PROXY_NETWORK" --format '{{range .Containers}}{{.Name}}{{println}}{{end}}' \
     | grep -q "^${CADDY_CONTAINER}$"; then
  echo "  $CADDY_CONTAINER is already on $PROXY_NETWORK — skipping"
else
  docker network connect "$PROXY_NETWORK" "$CADDY_CONTAINER"
  echo "  Connected $CADDY_CONTAINER to $PROXY_NETWORK"
fi

# ── 7. Extend Caddyfile ─────────────────────────────────────────────────────
echo ""
echo "[7/10] Extending BuildersTech Caddyfile with AMCMS site blocks..."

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
echo "[8/10] Validating Caddy configuration..."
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

# ── 9. Verify BuildersTech is unaffected ────────────────────────────────────
echo ""
echo "[9/10] Verifying BuildersTech containers are still running..."
BT_RUNNING=$(docker ps --filter "name=builderstech" --format "{{.Names}}" | wc -l)
if [ "$BT_RUNNING" -eq 0 ]; then
  echo "  WARNING: no builderstech containers are running — check manually" >&2
else
  echo "  OK: $BT_RUNNING BuildersTech container(s) still running:"
  docker ps --filter "name=builderstech" --format "  • {{.Names}} ({{.Status}})"
fi

# ── 10. Next steps ─────────────────────────────────────────────────────────
echo ""
echo "[10/10] Setup complete. Required manual steps:"
echo ""
echo "  A) Fill in the .env file on the VPS:"
echo "       chown $DEPLOY_USER:$DEPLOY_USER $DEPLOY_DIR/.env"
echo "       chmod 600 $DEPLOY_DIR/.env"
echo "       nano $DEPLOY_DIR/.env"
echo "     Fill in ALL required secrets (see docs/PRODUCTION_ENVIRONMENT.md)."
echo "     Use: openssl rand -base64 48 | tr -d '\\n/+=' ; echo"
echo "     for AUTH_SECRET, IP_HASH_SALT, CRON_SECRET, POSTGRES_SUPERUSER_PASSWORD, APP_DB_PASSWORD."
echo ""
echo "  B) Add the GitHub Actions deploy public key:"
echo "       nano /home/$DEPLOY_USER/.ssh/authorized_keys"
echo "     Paste the ed25519 public key from docs/GITHUB_ACTIONS_SETUP.md."
echo "     For defence in depth, restrict it:"
echo "       restrict,command=\"$DEPLOY_DIR/deploy/deploy-vps.sh\" ssh-ed25519 AAAA..."
echo ""
echo "  C) Set APP_IMAGE=placeholder in .env."
echo "     GitHub Actions will update it automatically on first deploy."
echo ""
echo "  D) Trigger the first deployment via GitHub Actions:"
echo "     GitHub → Actions → Deploy — Hostinger VPS → Run workflow"
echo "     Then approve at the production-hostinger environment gate."
echo ""
echo "  E) After the first deployment is verified healthy, update DNS:"
echo "     Point amconsultingllc.net A record to 2.25.102.244"
echo "     (DO NOT do this until the app is deployed and healthy)"
echo ""
echo "======================================================================"
