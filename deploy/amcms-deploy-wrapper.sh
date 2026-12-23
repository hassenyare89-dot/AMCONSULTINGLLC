#!/usr/bin/env bash
# Root-owned deploy wrapper for the amcms-deploy user.
#
# Installed by deploy/setup-hostinger.sh to /usr/local/bin/amcms-deploy-run.
# Never run this file directly from the repository — always use the installed copy.
#
# The amcms-deploy user is granted NOPASSWD sudo for this script only via
# /etc/sudoers.d/amcms-deploy. It has NO docker group membership.
#
# Allowed sub-commands:
#   pull <image>            docker pull (image locked to hassenyare89-dot/amconsultingllc)
#   ghcr-login <user>       docker login ghcr.io — reads token from stdin, never from args
#   set-app-image <image>   update APP_IMAGE in .env and save old value to .previous_image
#   compose-up              docker compose up -d --remove-orphans (full stack)
#   compose-up-app          docker compose up -d app (rollback: app service only)
#   compose-logs            docker compose logs --tail=50 app
#   inspect-health          docker inspect amconsultingllc-app-1 health status
#   repo-sync               git fetch + reset --hard origin/main (runs as root; re-applies
#                           root ownership to Compose file and deploy scripts post-sync)
#
# Any other sub-command, or an image tag that does not match the allowed pattern,
# is rejected immediately with exit 1.
set -euo pipefail

DEPLOY_DIR="/opt/amconsultingllc"
COMPOSE_FILE="$DEPLOY_DIR/docker-compose.hostinger.yml"
ENV_FILE="$DEPLOY_DIR/.env"
PROJECT="amconsultingllc"
APP_CONTAINER="amconsultingllc-app-1"

CMD="${1:-}"

# ---------------------------------------------------------------------------
# Validators
# ---------------------------------------------------------------------------

# Image must be from the exact hassenyare89-dot/amconsultingllc package only,
# tagged app-<sha>. Rejects other registries, other owners, other projects,
# latest/branch tags, and any injection characters.
validate_image() {
  local image="$1"
  if ! [[ "$image" =~ ^ghcr\.io/hassenyare89-dot/amconsultingllc:app-[a-f0-9]{7,40}$ ]]; then
    echo "[wrapper] REJECTED: image '$image' does not match allowed pattern" >&2
    echo "[wrapper] Allowed:  ghcr.io/hassenyare89-dot/amconsultingllc:app-<7-40 hex chars>" >&2
    exit 1
  fi
}

# Reject common shell metacharacters to prevent injection via any string arg.
validate_safe() {
  local value="$1" label="$2"
  if [[ "$value" =~ [';|&$`\\<>(){}!*?'] ]]; then
    echo "[wrapper] REJECTED: unsafe characters in $label" >&2
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# Sub-commands
# ---------------------------------------------------------------------------

case "$CMD" in

  pull)
    IMAGE="${2:?[wrapper] pull requires an image argument}"
    validate_image "$IMAGE"
    echo "[wrapper] docker pull $IMAGE"
    docker pull "$IMAGE"
    ;;

  ghcr-login)
    # Token is read from stdin — never passed as a positional argument.
    # This prevents the token from appearing in ps(1) output or logs.
    GHCR_USER="${2:?[wrapper] ghcr-login requires a username}"
    validate_safe "$GHCR_USER" "ghcr-user"
    IFS= read -r GHCR_TOKEN
    if [ -z "$GHCR_TOKEN" ]; then
      echo "[wrapper] REJECTED: ghcr-login received an empty token on stdin" >&2
      exit 1
    fi
    # Token validation: reject shell metacharacters; allow base64 chars (+/=).
    validate_safe "$GHCR_TOKEN" "ghcr-token"
    echo "[wrapper] docker login ghcr.io -u $GHCR_USER"
    # Use printf '%s\n' so docker login's --password-stdin receives a newline-
    # terminated line; without the newline, some read(1) implementations stall
    # waiting for more input before treating the byte stream as a complete line.
    printf '%s\n' "$GHCR_TOKEN" | docker login ghcr.io -u "$GHCR_USER" --password-stdin
    ;;

  set-app-image)
    # Atomically saves current APP_IMAGE as .previous_image, then updates .env.
    # Must run as root (via sudo) because sed -i creates a temp file in the
    # parent directory; amcms-deploy owns .env but NOT the parent dir.
    IMAGE="${2:?[wrapper] set-app-image requires an image argument}"
    validate_image "$IMAGE"
    PREV_IMAGE_FILE="$DEPLOY_DIR/.previous_image"
    if grep -q "^APP_IMAGE=" "$ENV_FILE" 2>/dev/null; then
      PREV=$(grep "^APP_IMAGE=" "$ENV_FILE" | cut -d= -f2-)
      if [ -n "$PREV" ]; then
        printf '%s\n' "$PREV" > "$PREV_IMAGE_FILE"
        echo "[wrapper] Previous image saved: $PREV"
      fi
    fi
    if grep -q "^APP_IMAGE=" "$ENV_FILE" 2>/dev/null; then
      sed -i "s|^APP_IMAGE=.*|APP_IMAGE=$IMAGE|" "$ENV_FILE"
    else
      printf 'APP_IMAGE=%s\n' "$IMAGE" >> "$ENV_FILE"
    fi
    echo "[wrapper] APP_IMAGE updated to $IMAGE"
    ;;

  compose-up)
    echo "[wrapper] docker compose up -d --remove-orphans ($PROJECT)"
    docker compose \
      -f "$COMPOSE_FILE" \
      --env-file "$ENV_FILE" \
      -p "$PROJECT" \
      up -d --remove-orphans
    ;;

  compose-up-app)
    echo "[wrapper] docker compose up -d app ($PROJECT)"
    docker compose \
      -f "$COMPOSE_FILE" \
      --env-file "$ENV_FILE" \
      -p "$PROJECT" \
      up -d app
    ;;

  compose-logs)
    docker compose \
      -f "$COMPOSE_FILE" \
      --env-file "$ENV_FILE" \
      -p "$PROJECT" \
      logs --tail=50 app
    ;;

  inspect-health)
    docker inspect "$APP_CONTAINER" \
      --format '{{.State.Health.Status}}' 2>/dev/null || echo "starting"
    ;;

  repo-sync)
    # Syncs the repository and re-applies root ownership to privileged files.
    # Runs as root (via sudo) so amcms-deploy never needs git write access.
    # The tracked branch is whatever the repo was cloned with; we reset to it.
    TRACKED_BRANCH=$(git -C "$DEPLOY_DIR" rev-parse --abbrev-ref --symbolic-full-name '@{u}' \
                       2>/dev/null || echo "origin/main")
    echo "[wrapper] git fetch origin"
    git -C "$DEPLOY_DIR" fetch origin
    echo "[wrapper] git reset --hard $TRACKED_BRANCH"
    git -C "$DEPLOY_DIR" reset --hard "$TRACKED_BRANCH"
    # Re-apply root ownership after sync so amcms-deploy cannot modify
    # the Compose file or deploy scripts even after a fresh pull.
    chown root:root "$DEPLOY_DIR/docker-compose.hostinger.yml"
    chmod 644 "$DEPLOY_DIR/docker-compose.hostinger.yml"
    find "$DEPLOY_DIR/deploy" -name "*.sh" -exec chown root:root {} \; \
                              -exec chmod 755 {} \;
    echo "[wrapper] repository synced; root ownership re-applied"
    ;;

  *)
    echo "[wrapper] Unknown command: '${CMD}'" >&2
    echo "[wrapper] Allowed: pull, ghcr-login, set-app-image, compose-up, compose-up-app, compose-logs, inspect-health, repo-sync" >&2
    exit 1
    ;;
esac
