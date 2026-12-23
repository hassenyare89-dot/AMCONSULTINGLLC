#!/usr/bin/env bash
# Roll back the AMCMS app to the previously deployed image.
#
# Usage:
#   ./deploy/rollback-vps.sh [image]
#
# If <image> is omitted, uses .previous_image (saved by deploy-vps.sh).
# To roll back to a specific commit SHA:
#   ./deploy/rollback-vps.sh ghcr.io/hassenyare89-dot/amconsultingllc:app-abc1234
#
# GHCR authentication (only needed if the target image is not in Docker cache):
#   The image is usually cached from the last deploy. If you need to pull it fresh,
#   pipe your classic PAT (read:packages) via stdin:
#     printf '%s\n' "YOUR_CLASSIC_PAT" | \
#       sudo /usr/local/bin/amcms-deploy-run ghcr-login YOUR_GITHUB_USERNAME
#   Then run this script normally.
#
# Docker commands are executed via the root-owned sudo wrapper
# /usr/local/bin/amcms-deploy-run. This script runs as amcms-deploy,
# which has NO docker group membership.
set -euo pipefail

WRAPPER="sudo /usr/local/bin/amcms-deploy-run"
DEPLOY_DIR="/opt/amconsultingllc"
PREV_IMAGE_FILE="$DEPLOY_DIR/.previous_image"

if [ -n "${1:-}" ]; then
  TARGET_IMAGE="$1"
else
  [ -f "$PREV_IMAGE_FILE" ] || {
    echo "No .previous_image file found and no image argument given." >&2
    exit 1
  }
  TARGET_IMAGE="$(cat "$PREV_IMAGE_FILE")"
fi

# Validate image format: must be from the exact hassenyare89-dot/amconsultingllc package.
if ! [[ "$TARGET_IMAGE" =~ ^ghcr\.io/hassenyare89-dot/amconsultingllc:app-[a-f0-9]{7,40}$ ]]; then
  echo "[rollback] FATAL: image '$TARGET_IMAGE' does not match expected format" >&2
  echo "[rollback] Expected: ghcr.io/hassenyare89-dot/amconsultingllc:app-<7-40 hex chars>" >&2
  exit 1
fi

echo "[rollback] Rolling back to: $TARGET_IMAGE"
echo "[rollback] Are you sure? Type 'rollback' to continue."
read -r answer
[ "$answer" = "rollback" ] || { echo "Aborted."; exit 0; }

# Update APP_IMAGE via wrapper (runs as root) — sed -i needs write access to the
# parent directory for a temp file; amcms-deploy cannot write to root-owned /opt/amconsultingllc.
echo "[rollback] Updating APP_IMAGE via wrapper..."
$WRAPPER set-app-image "$TARGET_IMAGE"

echo "[rollback] Pulling image $TARGET_IMAGE via wrapper..."
$WRAPPER pull "$TARGET_IMAGE"

echo "[rollback] Restarting app service with rolled-back image..."
$WRAPPER compose-up-app

echo "[rollback] Waiting for health check (up to 150s)..."
for i in $(seq 1 30); do
  STATUS=$($WRAPPER inspect-health 2>/dev/null || echo "starting")
  echo "[rollback]   attempt $i/30 — status: $STATUS"
  if [ "$STATUS" = "healthy" ]; then
    echo "[rollback] Rollback successful. App is healthy on $TARGET_IMAGE"
    exit 0
  fi
  if [ "$STATUS" = "unhealthy" ]; then
    echo "[rollback] Container unhealthy after rollback. Fetching logs:" >&2
    $WRAPPER compose-logs >&2 || true
    exit 1
  fi
  sleep 5
done

echo "[rollback] TIMEOUT: container did not reach healthy within 150 seconds." >&2
exit 1
