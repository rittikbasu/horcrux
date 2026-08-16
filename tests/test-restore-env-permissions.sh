#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

HOME_DIR="$TMP_DIR/home"
ENV_FILE="$TMP_DIR/unsafe.env"
PWNED="$TMP_DIR/sourced"
mkdir -p "$HOME_DIR"
cat > "$ENV_FILE" <<EOF
RESTIC_REPOSITORY=$TMP_DIR/repository
RESTIC_PASSWORD=test-password
touch '$PWNED'
EOF
chmod 666 "$ENV_FILE"

if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" \
  "$PROJECT_DIR/scripts/restore-test.sh" "$TMP_DIR/restore" >/dev/null 2>&1; then
  echo "restore test accepted a group/world-writable environment file" >&2
  exit 1
fi
[[ ! -e "$PWNED" ]] || {
  echo "restore test sourced an unsafe environment file" >&2
  exit 1
}
