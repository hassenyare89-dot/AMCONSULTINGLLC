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
#   [ghcr-token]    GitHub PAT with read:packages scope (optional)
set -euo pipefail

DEPLOY_DIR="/opt/amconsultingllc"
IMAGE="${1:?Usage: deploy-vps.sh <image> [ghcr-user] [ghcr-token]}"
GHCR_USER="${2:-}"
GHCR_TOKEN="${3:-}"
COMPOSE_FILE="$DEPLOY_DIR/docker-compose.hostinger.yml"
ENV_FILE="$DEPLOY_DIR/.env"
PREV_IMAGE_FILE="$DEPLOY_DIR/.previous_image"

echo "[deploy] Target image: $IMAGE"

# Validate deploy directory and env file.
[ -f "$COMPOSE_FILE" ] || { echo "[deploy] FATAL: $COMPOSE_FILE not found" >&2; exit 1; }
[ -f "$ENV_FILE" ] || { echo "[deploy] FATAL: $ENV_FILE not found — run setup-hostinger.sh first" >&2; exit 1; }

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

# Update APP_IMAGE in .env.
if grep -q "^APP_IMAGE=" "$ENV_FILE"; then
  sed -i "s|^APP_IMAGE=.*|APP_IMAGE=$IMAGE|" "$ENV_FILE"
else
  echo "APP_IMAGE=$IMAGE" >> "$ENV_FILE"
fi
echo "[deploy] APP_IMAGE set to $IMAGE"

# Authenticate to GHCR if credentials provided.
if [ -n "$GHCR_USER" ] && [ -n "$GHCR_TOKEN" ]; then
  echo "[deploy] Logging in to ghcr.io..."
  echo "$GHCR_TOKEN" | docker login ghcr.io -u "$GHCR_USER" --password-stdin
fi

# Pull the new image explicitly (fail fast if unreachable before stopping anything).
echo "[deploy] Pulling image..."
docker pull "$IMAGE"

# Deploy: Compose will stop the old app container and start the new one.
# --remove-orphans cleans up containers for removed services.
echo "[deploy] Starting deployment..."
docker compose \
  -f "$COMPOSE_FILE" \
  --env-file "$ENV_FILE" \
  -p amconsultingllc \
  up -d --remove-orphans

# Health check: wait for the container's built-in healthcheck to report healthy.
echo "[deploy] Waiting for health check (up to 150s)..."
CONTAINER="amconsultingllc-app-1"
for i in $(seq 1 30); do
  STATUS=$(docker inspect "$CONTAINER" --format '{{.State.Health.Status}}' 2>/dev/null || echo "starting")
  echo "[deploy]   attempt $i/30 — status: $STATUS"
  if [ "$STATUS" = "healthy" ]; then
    echo "[deploy] Health check PASSED."
    exit 0
  fi
  if [ "$STATUS" = "unhealthy" ]; then
    echo "[deploy] Container reported unhealthy. Check logs:" >&2
    docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" -p amconsultingllc logs --tail=50 app >&2
    echo "[deploy] Run ./deploy/rollback-vps.sh to restore the previous image." >&2
    exit 1
  fi
  sleep 5
done

echo "[deploy] TIMEOUT: container did not reach healthy within 150 seconds." >&2
docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" -p amconsultingllc logs --tail=50 app >&2
exit 1
