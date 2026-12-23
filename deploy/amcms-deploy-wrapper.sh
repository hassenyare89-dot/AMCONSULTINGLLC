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
#   pull <image>              docker pull (image validated against strict regex)
#   ghcr-login <user> <token> docker login ghcr.io (inputs sanitised)
#   compose-up                docker compose up -d --remove-orphans (full stack)
#   compose-up-app            docker compose up -d app (rollback: app only)
#   compose-logs              docker compose logs --tail=50 app
#   inspect-health            docker inspect amconsultingllc-app-1 health status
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

# Image must be a GHCR path for this specific project, tagged app-<sha>.
# Rejects: other registries, other projects, latest/branch tags, injection chars.
validate_image() {
  local image="$1"
  if ! [[ "$image" =~ ^ghcr\.io/[a-z0-9][a-z0-9._-]*/amconsultingllc:app-[a-f0-9]{7,40}$ ]]; then
    echo "[wrapper] REJECTED: image '$image' does not match allowed pattern" >&2
    echo "[wrapper] Allowed:  ghcr.io/<owner>/amconsultingllc:app-<7-40 hex chars>" >&2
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
    GHCR_USER="${2:?[wrapper] ghcr-login requires a username}"
    GHCR_TOKEN="${3:?[wrapper] ghcr-login requires a token}"
    validate_safe "$GHCR_USER" "ghcr-user"
    # Token may contain +/= (base64) but not shell metacharacters.
    validate_safe "$GHCR_TOKEN" "ghcr-token"
    echo "[wrapper] docker login ghcr.io -u $GHCR_USER"
    echo "$GHCR_TOKEN" | docker login ghcr.io -u "$GHCR_USER" --password-stdin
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

  *)
    echo "[wrapper] Unknown command: '${CMD}'" >&2
    echo "[wrapper] Allowed: pull, ghcr-login, compose-up, compose-up-app, compose-logs, inspect-health" >&2
    exit 1
    ;;
esac
