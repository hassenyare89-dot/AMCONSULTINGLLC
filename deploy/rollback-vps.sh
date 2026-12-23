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
# GHCR authentication:
#   If the target image is not in the local Docker cache, authenticate first:
#     echo "YOUR_CLASSIC_PAT" | docker login ghcr.io -u YOUR_GITHUB_USERNAME --password-stdin
#   The image is usually cached from the last deploy and does not need a fresh pull.
set -euo pipefail

DEPLOY_DIR="/opt/amconsultingllc"
PREV_IMAGE_FILE="$DEPLOY_DIR/.previous_image"
COMPOSE_FILE="$DEPLOY_DIR/docker-compose.hostinger.yml"
ENV_FILE="$DEPLOY_DIR/.env"

if [ -n "${1:-}" ]; then
  TARGET_IMAGE="$1"
else
  [ -f "$PREV_IMAGE_FILE" ] || { echo "No .previous_image file found and no image argument given." >&2; exit 1; }
  TARGET_IMAGE="$(cat "$PREV_IMAGE_FILE")"
fi

echo "[rollback] Rolling back to: $TARGET_IMAGE"
echo "[rollback] Are you sure? Type 'rollback' to continue."
read -r answer
[ "$answer" = "rollback" ] || { echo "Aborted."; exit 0; }

# Update APP_IMAGE in .env.
if grep -q "^APP_IMAGE=" "$ENV_FILE"; then
  sed -i "s|^APP_IMAGE=.*|APP_IMAGE=$TARGET_IMAGE|" "$ENV_FILE"
else
  echo "APP_IMAGE=$TARGET_IMAGE" >> "$ENV_FILE"
fi

echo "[rollback] Pulling image $TARGET_IMAGE ..."
docker pull "$TARGET_IMAGE"

echo "[rollback] Restarting app with rolled-back image..."
docker compose \
  -f "$COMPOSE_FILE" \
  --env-file "$ENV_FILE" \
  -p amconsultingllc \
  up -d app

echo "[rollback] Waiting for health check (up to 150s)..."
CONTAINER="amconsultingllc-app-1"
for i in $(seq 1 30); do
  STATUS=$(docker inspect "$CONTAINER" --format '{{.State.Health.Status}}' 2>/dev/null || echo "starting")
  echo "[rollback]   attempt $i/30 — status: $STATUS"
  if [ "$STATUS" = "healthy" ]; then
    echo "[rollback] Rollback successful. App is healthy on $TARGET_IMAGE"
    exit 0
  fi
  [ "$STATUS" = "unhealthy" ] && {
    echo "[rollback] Container unhealthy after rollback. Check logs:" >&2
    docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" -p amconsultingllc logs --tail=50 app >&2
    exit 1
  }
  sleep 5
done

echo "[rollback] TIMEOUT: container did not reach healthy within 150 seconds." >&2
exit 1
