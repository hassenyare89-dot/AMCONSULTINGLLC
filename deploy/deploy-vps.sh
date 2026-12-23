#!/usr/bin/env bash
# VPS-side deployment script. Called by GitHub Actions over SSH.
#
# Usage (GitHub Actions calls this automatically):
#   deploy-vps.sh <image> [ghcr-username]
#
# GHCR token is read from stdin, not from positional arguments.
# GitHub Actions pipes it like:
#   printf '%s\n' "$GHCR_TOKEN" | ssh ... amcms-deploy@VPS \
#     "/opt/amconsultingllc/deploy/deploy-vps.sh '<image>' '<ghcr-user>'"
#
# Docker commands are executed via the root-owned sudo wrapper
# /usr/local/bin/amcms-deploy-run, which validates all inputs and
# restricts operations to the amconsultingllc project only.
# This script runs as amcms-deploy, which has NO docker group membership.
set -euo pipefail

WRAPPER="sudo /usr/local/bin/amcms-deploy-run"
DEPLOY_DIR="/opt/amconsultingllc"
IMAGE="${1:?Usage: deploy-vps.sh <image> [ghcr-user]}"
GHCR_USER="${2:-}"
ENV_FILE="$DEPLOY_DIR/.env"

echo "[deploy] Target image: $IMAGE"

# Validate image format: must be from the exact hassenyare89-dot/amconsultingllc package.
if ! [[ "$IMAGE" =~ ^ghcr\.io/hassenyare89-dot/amconsultingllc:app-[a-f0-9]{7,40}$ ]]; then
  echo "[deploy] FATAL: image '$IMAGE' does not match expected format" >&2
  echo "[deploy] Expected: ghcr.io/hassenyare89-dot/amconsultingllc:app-<7-40 hex chars>" >&2
  exit 1
fi

# Read GHCR token from stdin (never from positional args to avoid ps(1) exposure).
GHCR_TOKEN=""
if [ -n "$GHCR_USER" ]; then
  IFS= read -r -t 10 GHCR_TOKEN || GHCR_TOKEN=""
fi

# Validate env file exists (readable by amcms-deploy directly).
[ -f "$ENV_FILE" ] || {
  echo "[deploy] FATAL: $ENV_FILE not found — create it from .env.example first" >&2
  exit 1
}

# Sync repository (runs as root via wrapper; re-applies root ownership post-sync).
echo "[deploy] Syncing repository via wrapper..."
$WRAPPER repo-sync

# Save old APP_IMAGE as .previous_image and update .env with the new image.
# Uses the wrapper (runs as root) because sed -i needs write access to the
# parent directory for the temp file, and /opt/amconsultingllc is root-owned.
echo "[deploy] Updating APP_IMAGE via wrapper..."
$WRAPPER set-app-image "$IMAGE"

# Authenticate to GHCR if credentials provided; token arrives via stdin.
# printf '%s\n' ensures the read(1) inside the wrapper gets a newline-terminated
# token and does not stall waiting for more input.
if [ -n "$GHCR_USER" ] && [ -n "$GHCR_TOKEN" ]; then
  echo "[deploy] Logging in to ghcr.io via wrapper (token from stdin)..."
  printf '%s\n' "$GHCR_TOKEN" | $WRAPPER ghcr-login "$GHCR_USER"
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
