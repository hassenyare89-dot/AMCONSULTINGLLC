#!/usr/bin/env bash
# VPS-side deployment script. Called by GitHub Actions over SSH.
#
# Usage:
#   ./deploy/deploy-vps.sh <image> [ghcr-username] [ghcr-token]
#
# Arguments:
#   <image>         Full image reference, e.g.:
#                   ghcr.io/hassenyare89-dot/amconsultingllc:app-abc1234
#   [ghcr-username] GitHub username for GHCR login (optional; skips login if absent)
#   [ghcr-token]    Classic PAT with read:packages scope (optional)
#
# Docker commands are executed via the root-owned sudo wrapper
# /usr/local/bin/amcms-deploy-run, which validates all inputs and
# restricts operations to the amconsultingllc project only.
# This script runs as amcms-deploy, which has NO docker group membership.
set -euo pipefail

WRAPPER="sudo /usr/local/bin/amcms-deploy-run"
DEPLOY_DIR="/opt/amconsultingllc"
IMAGE="${1:?Usage: deploy-vps.sh <image> [ghcr-user] [ghcr-token]}"
GHCR_USER="${2:-}"
GHCR_TOKEN="${3:-}"
ENV_FILE="$DEPLOY_DIR/.env"
PREV_IMAGE_FILE="$DEPLOY_DIR/.previous_image"

echo "[deploy] Target image: $IMAGE"

# Validate image format before passing to the wrapper.
# Wrapper also validates, but fail fast here with a clear message.
if ! [[ "$IMAGE" =~ ^ghcr\.io/[a-z0-9][a-z0-9._-]*/amconsultingllc:app-[a-f0-9]{7,40}$ ]]; then
  echo "[deploy] FATAL: image '$IMAGE' does not match expected format" >&2
  echo "[deploy] Expected: ghcr.io/<owner>/amconsultingllc:app-<7-40 hex chars>" >&2
  exit 1
fi

# Validate deploy directory and env file (file ops run as amcms-deploy directly).
[ -f "$DEPLOY_DIR/docker-compose.hostinger.yml" ] || {
  echo "[deploy] FATAL: docker-compose.hostinger.yml not found — run setup-hostinger.sh first" >&2
  exit 1
}
[ -f "$ENV_FILE" ] || {
  echo "[deploy] FATAL: $ENV_FILE not found — create it from .env.example first" >&2
  exit 1
}

# Save current image for rollback before updating.
if grep -q "^APP_IMAGE=" "$ENV_FILE" 2>/dev/null; then
  grep "^APP_IMAGE=" "$ENV_FILE" | cut -d= -f2- > "$PREV_IMAGE_FILE"
  echo "[deploy] Previous image saved: $(cat "$PREV_IMAGE_FILE")"
fi

# Pull latest repository state (compose file, scheduler, postgres-init scripts).
echo "[deploy] Pulling latest repository state..."
cd "$DEPLOY_DIR"
git fetch origin main
git reset --hard origin/main
echo "[deploy] Repository updated."

# Update APP_IMAGE in .env (file write as amcms-deploy who owns the file).
if grep -q "^APP_IMAGE=" "$ENV_FILE"; then
  sed -i "s|^APP_IMAGE=.*|APP_IMAGE=$IMAGE|" "$ENV_FILE"
else
  echo "APP_IMAGE=$IMAGE" >> "$ENV_FILE"
fi
echo "[deploy] APP_IMAGE set to $IMAGE"

# Authenticate to GHCR if credentials provided.
if [ -n "$GHCR_USER" ] && [ -n "$GHCR_TOKEN" ]; then
  echo "[deploy] Logging in to ghcr.io via wrapper..."
  $WRAPPER ghcr-login "$GHCR_USER" "$GHCR_TOKEN"
fi

# Pull the new image explicitly (fail fast before stopping anything).
echo "[deploy] Pulling image via wrapper..."
$WRAPPER pull "$IMAGE"

# Deploy: Compose stops the old app container and starts the new one.
echo "[deploy] Starting deployment via wrapper..."
$WRAPPER compose-up

# Health check: wait for the container's built-in healthcheck to report healthy.
echo "[deploy] Waiting for health check (up to 150s)..."
for i in $(seq 1 30); do
  STATUS=$($WRAPPER inspect-health 2>/dev/null || echo "starting")
  echo "[deploy]   attempt $i/30 — status: $STATUS"
  if [ "$STATUS" = "healthy" ]; then
    echo "[deploy] Health check PASSED."
    exit 0
  fi
  if [ "$STATUS" = "unhealthy" ]; then
    echo "[deploy] Container reported unhealthy. Fetching logs..." >&2
    $WRAPPER compose-logs >&2 || true
    echo "[deploy] Run ./deploy/rollback-vps.sh to restore the previous image." >&2
    exit 1
  fi
  sleep 5
done

echo "[deploy] TIMEOUT: container did not reach healthy within 150 seconds." >&2
$WRAPPER compose-logs >&2 || true
exit 1
