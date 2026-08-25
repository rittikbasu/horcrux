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
CREATE TABLE session_model_usage(
  session_id TEXT NOT NULL,
  model TEXT NOT NULL,
  billing_provider TEXT NOT NULL DEFAULT '',
  billing_base_url TEXT NOT NULL DEFAULT '',
  billing_mode TEXT NOT NULL DEFAULT '',
  task TEXT NOT NULL DEFAULT '',
  input_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(session_id, model, billing_provider, billing_base_url, billing_mode, task)
);
CREATE TABLE gateway_routing(
  scope TEXT NOT NULL DEFAULT '',
  session_key TEXT NOT NULL,
  entry_json TEXT NOT NULL,
  updated_at REAL NOT NULL,
  PRIMARY KEY(scope, session_key)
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
