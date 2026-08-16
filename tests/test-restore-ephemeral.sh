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
RESTORE_PARENT="$TMP_DIR/ephemeral"
CACHE_DIR="$TMP_DIR/cache"
mkdir -p \
  "$HOME_DIR/.hermes/skills" \
  "$HOME_DIR/.hermes/memories" \
  "$HOME_DIR/.hermes/cron" \
  "$HOME_DIR/.hermes/scripts" \
  "$STAGE_DIR" \
  "$RESTORE_PARENT"
printf 'model: test\n' > "$HOME_DIR/.hermes/config.yaml"

sqlite3 "$STAGE_DIR/state.db" <<'SQL'
CREATE TABLE sessions(id TEXT PRIMARY KEY, source TEXT, started_at REAL);
CREATE TABLE messages(
  id INTEGER PRIMARY KEY,
  session_id TEXT,
  role TEXT,
  content TEXT,
  timestamp REAL
);
CREATE VIRTUAL TABLE messages_fts USING fts5(content);
INSERT INTO sessions VALUES('s', 'test', 1);
INSERT INTO messages(session_id, role, content, timestamp)
VALUES('s', 'user', 'full fallback is restorable', 1);
INSERT INTO messages_fts(rowid, content) VALUES(1, 'full fallback is restorable');
SQL

cat > "$ENV_FILE" <<EOF
RESTIC_REPOSITORY=$REPOSITORY
RESTIC_PASSWORD=test-password
EOF
chmod 600 "$ENV_FILE"
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password restic init --quiet
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password \
  restic backup --quiet --tag horcrux "$HOME_DIR" "$PROJECT_DIR" "$TMP_DIR/stage"

(
 cd "$TMP_DIR"
 HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_RESTORE_PARENT="$RESTORE_PARENT" HORCRUX_CACHE_DIR="$CACHE_DIR" \
   "$PROJECT_DIR/scripts/restore-test.sh" --ephemeral >/dev/null)
grep -Fx 'status=success' "$CACHE_DIR/last-restore-success" >/dev/null
[[ -z "$(find "$RESTORE_PARENT" -mindepth 1 -print -quit)" ]]
