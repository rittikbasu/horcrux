#!/usr/bin/env bash
set -euo pipefail

unset RESTIC_PASSWORD_FILE RESTIC_PASSWORD_COMMAND AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

HOME_DIR="$TMP_DIR/home"
ENV_FILE="$TMP_DIR/horcrux.env"
REPOSITORY="$TMP_DIR/repository"
STAGE_DIR="$TMP_DIR/stage/run-test/hermes-sqlite"
RESTORE_DIR="$TMP_DIR/restore"
mkdir -p \
  "$HOME_DIR/.hermes/skills" \
  "$HOME_DIR/.hermes/memories" \
  "$HOME_DIR/.hermes/cron" \
  "$HOME_DIR/.hermes/scripts" \
  "$STAGE_DIR"
printf 'model: test\n' > "$HOME_DIR/.hermes/config.yaml"
sqlite3 "$STAGE_DIR/kanban.db" "CREATE TABLE cards(id INTEGER PRIMARY KEY); INSERT INTO cards DEFAULT VALUES;"

cat > "$ENV_FILE" <<EOF
RESTIC_REPOSITORY=$REPOSITORY
RESTIC_PASSWORD=test-password
EOF
chmod 600 "$ENV_FILE"
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password restic init --quiet
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password \
  restic backup --quiet --tag horcrux "$HOME_DIR" "$PROJECT_DIR" "$TMP_DIR/stage"

if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" \
  "$PROJECT_DIR/scripts/restore-test.sh" "$RESTORE_DIR" >/dev/null 2>&1; then
  echo "restore test accepted a snapshot without state.db" >&2
  exit 1
fi
