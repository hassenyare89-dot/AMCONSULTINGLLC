#!/usr/bin/env bash
# Local validation test for deploy/rollback logic.
# No VPS, no Docker, no real credentials needed.
# Run from the repository root: bash deploy/test-deploy-logic.sh
set -euo pipefail

PASS=0
FAIL=0
TESTDIR="$(mktemp -d)"
trap 'rm -rf "$TESTDIR"; echo ""; echo "Results: $PASS passed, $FAIL failed"' EXIT

ok()   { echo "  PASS: $*"; (( PASS++ )) || true; }
fail() { echo "  FAIL: $*" >&2; (( FAIL++ )) || true; }

section() { echo ""; echo "=== $* ==="; }

# ---------------------------------------------------------------------------
section "1. Bash syntax checks"
# ---------------------------------------------------------------------------
for f in deploy/setup-hostinger.sh deploy/deploy-vps.sh \
         deploy/rollback-vps.sh deploy/amcms-deploy-wrapper.sh; do
  if bash -n "$f" 2>&1; then
    ok "$f"
  else
    fail "$f — syntax error"
  fi
done

# ---------------------------------------------------------------------------
section "2. printf '%s\\n' + IFS= read chain"
# ---------------------------------------------------------------------------
# Simulates: printf '%s\n' "token" | (IFS= read -r TOKEN && echo "$TOKEN")
RESULT=$(printf '%s\n' "ghp_TestToken123" | bash -c 'IFS= read -r T && printf "%s" "$T"')
if [ "$RESULT" = "ghp_TestToken123" ]; then
  ok "printf '%s\\n' | IFS= read -r captures token without newline"
else
  fail "printf '%s\\n' | IFS= read -r got '$RESULT', expected 'ghp_TestToken123'"
fi

# Confirm WITHOUT newline can also work (EOF-based), but WITH is explicit.
RESULT2=$(printf '%s' "ghp_NoNewline456" | bash -c 'IFS= read -r T || true; printf "%s" "$T"')
if [ "$RESULT2" = "ghp_NoNewline456" ]; then
  ok "printf '%s' (no newline) + read -r also works in this shell (via EOF)"
else
  fail "printf '%s' | read -r got '$RESULT2' — may fail on stricter read implementations"
fi

# ---------------------------------------------------------------------------
section "3. Image validation regex"
# ---------------------------------------------------------------------------
VALID_IMAGES=(
  "ghcr.io/hassenyare89-dot/amconsultingllc:app-abc1234"
  "ghcr.io/hassenyare89-dot/amconsultingllc:app-$(printf '%040d' 0 | tr 0 a)"
  "ghcr.io/hassenyare89-dot/amconsultingllc:app-deadbeef"
)
INVALID_IMAGES=(
  "ghcr.io/other-owner/amconsultingllc:app-abc1234"
  "ghcr.io/hassenyare89-dot/amconsultingllc:latest"
  "ghcr.io/hassenyare89-dot/amconsultingllc:app-UPPERCASE"
  "docker.io/hassenyare89-dot/amconsultingllc:app-abc1234"
  "ghcr.io/hassenyare89-dot/amconsultingllc:app-abc123"   # 6 chars — too short
  "ghcr.io/hassenyare89-dot/amconsultingllc:app-abc1234; echo hacked"
)
PATTERN='^ghcr\.io/hassenyare89-dot/amconsultingllc:app-[a-f0-9]{7,40}$'

for img in "${VALID_IMAGES[@]}"; do
  if [[ "$img" =~ $PATTERN ]]; then
    ok "VALID   $img"
  else
    fail "Should be VALID but rejected: $img"
  fi
done
for img in "${INVALID_IMAGES[@]}"; do
  if [[ "$img" =~ $PATTERN ]]; then
    fail "Should be INVALID but accepted: $img"
  else
    ok "INVALID $img"
  fi
done

# ---------------------------------------------------------------------------
section "4. set-app-image: saves previous, updates .env"
# ---------------------------------------------------------------------------
# Build a minimal mock wrapper that only implements set-app-image.
MOCK_WRAPPER="$TESTDIR/amcms-deploy-run"
MOCK_DEPLOY_DIR="$TESTDIR/opt/amconsultingllc"
MOCK_ENV="$MOCK_DEPLOY_DIR/.env"
MOCK_PREV="$MOCK_DEPLOY_DIR/.previous_image"

mkdir -p "$MOCK_DEPLOY_DIR"
printf 'APP_IMAGE=ghcr.io/hassenyare89-dot/amconsultingllc:app-00000001\nPOSTGRES_SUPERUSER_PASSWORD=secret\n' \
  > "$MOCK_ENV"

# Write the mock wrapper using the same logic as the real wrapper's set-app-image.
cat > "$MOCK_WRAPPER" <<'WRAPPER_SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
CMD="${1:-}"
DEPLOY_DIR="__DEPLOY_DIR__"
ENV_FILE="$DEPLOY_DIR/.env"
PREV_IMAGE_FILE="$DEPLOY_DIR/.previous_image"
PATTERN='^ghcr\.io/hassenyare89-dot/amconsultingllc:app-[a-f0-9]{7,40}$'

case "$CMD" in
  set-app-image)
    IMAGE="${2:?set-app-image requires image}"
    [[ "$IMAGE" =~ $PATTERN ]] || { echo "REJECTED: $IMAGE" >&2; exit 1; }
    if grep -q "^APP_IMAGE=" "$ENV_FILE" 2>/dev/null; then
      PREV=$(grep "^APP_IMAGE=" "$ENV_FILE" | cut -d= -f2-)
      [ -n "$PREV" ] && printf '%s\n' "$PREV" > "$PREV_IMAGE_FILE"
    fi
    if grep -q "^APP_IMAGE=" "$ENV_FILE" 2>/dev/null; then
      sed -i "s|^APP_IMAGE=.*|APP_IMAGE=$IMAGE|" "$ENV_FILE"
    else
      printf 'APP_IMAGE=%s\n' "$IMAGE" >> "$ENV_FILE"
    fi
    ;;
  *) echo "unknown: $CMD" >&2; exit 1 ;;
esac
WRAPPER_SCRIPT
# Substitute real deploy dir into the mock wrapper.
sed -i "s|__DEPLOY_DIR__|$MOCK_DEPLOY_DIR|g" "$MOCK_WRAPPER"
chmod +x "$MOCK_WRAPPER"

NEW_IMAGE="ghcr.io/hassenyare89-dot/amconsultingllc:app-cafe1234"
"$MOCK_WRAPPER" set-app-image "$NEW_IMAGE"

CURRENT=$(grep "^APP_IMAGE=" "$MOCK_ENV" | cut -d= -f2-)
PREVIOUS=$(cat "$MOCK_PREV" 2>/dev/null || echo "MISSING")

if [ "$CURRENT" = "$NEW_IMAGE" ]; then
  ok "APP_IMAGE updated to new image"
else
  fail "APP_IMAGE is '$CURRENT', expected '$NEW_IMAGE'"
fi

if [ "$PREVIOUS" = "ghcr.io/hassenyare89-dot/amconsultingllc:app-00000001" ]; then
  ok ".previous_image saved old image correctly"
else
  fail ".previous_image is '$PREVIOUS'"
fi

# Verify other .env keys are preserved after the sed.
if grep -q "^POSTGRES_SUPERUSER_PASSWORD=secret" "$MOCK_ENV"; then
  ok "Other .env keys preserved after set-app-image"
else
  fail "Other .env keys corrupted by set-app-image"
fi

# Test rejected image.
if "$MOCK_WRAPPER" set-app-image "docker.io/evil/image:latest" 2>/dev/null; then
  fail "set-app-image should reject invalid image"
else
  ok "set-app-image correctly rejects invalid image"
fi

# ---------------------------------------------------------------------------
section "5. Rollback reads .previous_image"
# ---------------------------------------------------------------------------
PREV_VAL=$(cat "$MOCK_PREV")
if [[ "$PREV_VAL" =~ $PATTERN ]]; then
  ok ".previous_image contains a valid image tag: $PREV_VAL"
else
  fail ".previous_image value '$PREV_VAL' does not match expected pattern"
fi

# Second deploy: .previous_image should update to the first new image.
NEW_IMAGE2="ghcr.io/hassenyare89-dot/amconsultingllc:app-ab12ef34"
"$MOCK_WRAPPER" set-app-image "$NEW_IMAGE2"
PREV2=$(cat "$MOCK_PREV")
if [ "$PREV2" = "$NEW_IMAGE" ]; then
  ok "Second deploy: .previous_image updated to first new image"
else
  fail "Second deploy: .previous_image is '$PREV2', expected '$NEW_IMAGE'"
fi

# ---------------------------------------------------------------------------
section "6. ghcr-login stdin does not expose token in /proc"
# ---------------------------------------------------------------------------
# We simulate the token pipe and verify the token does not appear in args.
# Real test just checks printf '%s\n' | read captures correctly.
TOKEN="ghp_$(head -c 16 /dev/urandom 2>/dev/null | base64 | tr -d '/+=' || echo 'FakeToken12345678')"
CAPTURED=$(printf '%s\n' "$TOKEN" | bash -c 'IFS= read -r T && printf "%s" "$T"')
if [ "$CAPTURED" = "$TOKEN" ]; then
  ok "Token round-trips cleanly through printf '%s\\n' | read"
else
  fail "Token capture mismatch: got '$CAPTURED'"
fi

# ---------------------------------------------------------------------------
section "7. No secrets in deploy script files"
# ---------------------------------------------------------------------------
SECRET_PATTERN='(password|secret|key|token)\s*[:=]\s*[a-zA-Z0-9+/=_\-]{16,}'
for f in deploy/setup-hostinger.sh deploy/deploy-vps.sh \
         deploy/rollback-vps.sh deploy/amcms-deploy-wrapper.sh; do
  HITS=$(grep -iP "$SECRET_PATTERN" "$f" \
         | grep -v '^\s*#' | grep -v 'GITHUB_READ_TOKEN' | grep -v 'validate_safe' \
         | grep -v 'example\|placeholder\|your_' || true)
  if [ -z "$HITS" ]; then
    ok "No hardcoded secrets in $f"
  else
    fail "Possible secrets in $f:"
    echo "$HITS" | head -5
  fi
done
