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
RESTORE_DIR="$TMP_DIR/restore"
CACHE_DIR="$TMP_DIR/cache path's and \"quotes\""
mkdir -p "$HOME_DIR/.hermes"

sqlite3 "$HOME_DIR/.hermes/state.db" <<'SQL'
CREATE TABLE sessions (id TEXT PRIMARY KEY);
CREATE TABLE messages (
  id INTEGER PRIMARY KEY,
  session_id TEXT,
  content TEXT,
  tool_name TEXT,
  tool_calls TEXT
);
CREATE TABLE session_model_usage (
  session_id TEXT NOT NULL,
  model TEXT NOT NULL,
  billing_provider TEXT NOT NULL DEFAULT '',
  billing_base_url TEXT NOT NULL DEFAULT '',
  billing_mode TEXT NOT NULL DEFAULT '',
  task TEXT NOT NULL DEFAULT '',
  input_tokens INTEGER NOT NULL DEFAULT 0,
  output_tokens INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (session_id, model, billing_provider, billing_base_url, billing_mode, task)
);
CREATE TABLE gateway_routing (
  scope TEXT NOT NULL DEFAULT '',
  session_key TEXT NOT NULL,
  entry_json TEXT NOT NULL,
  updated_at REAL NOT NULL,
  PRIMARY KEY (scope, session_key)
);
CREATE VIRTUAL TABLE messages_fts USING fts5(content);
CREATE VIRTUAL TABLE messages_fts_trigram USING fts5(content, tokenize='trigram');
CREATE TRIGGER messages_fts_insert AFTER INSERT ON messages BEGIN
  INSERT INTO messages_fts(rowid, content) VALUES (new.id, COALESCE(new.content, '') || ' ' || COALESCE(new.tool_name, '') || ' ' || COALESCE(new.tool_calls, ''));
END;
CREATE TRIGGER messages_fts_delete AFTER DELETE ON messages BEGIN
  DELETE FROM messages_fts WHERE rowid = old.id;
END;
CREATE TRIGGER messages_fts_update AFTER UPDATE ON messages BEGIN
  DELETE FROM messages_fts WHERE rowid = old.id;
  INSERT INTO messages_fts(rowid, content) VALUES (new.id, COALESCE(new.content, '') || ' ' || COALESCE(new.tool_name, '') || ' ' || COALESCE(new.tool_calls, ''));
END;
CREATE TRIGGER messages_fts_trigram_insert AFTER INSERT ON messages BEGIN
  INSERT INTO messages_fts_trigram(rowid, content) VALUES (new.id, COALESCE(new.content, '') || ' ' || COALESCE(new.tool_name, '') || ' ' || COALESCE(new.tool_calls, ''));
END;
CREATE TRIGGER messages_fts_trigram_delete AFTER DELETE ON messages BEGIN
  DELETE FROM messages_fts_trigram WHERE rowid = old.id;
END;
CREATE TRIGGER messages_fts_trigram_update AFTER UPDATE ON messages BEGIN
  DELETE FROM messages_fts_trigram WHERE rowid = old.id;
  INSERT INTO messages_fts_trigram(rowid, content) VALUES (new.id, COALESCE(new.content, '') || ' ' || COALESCE(new.tool_name, '') || ' ' || COALESCE(new.tool_calls, ''));
END;
INSERT INTO sessions(id) VALUES ('session-1');
INSERT INTO messages(session_id, content) VALUES ('session-1', 'backup integration payload');
INSERT INTO session_model_usage(session_id, model, input_tokens, output_tokens)
  VALUES ('session-1', 'test-model', 12, 34);
INSERT INTO gateway_routing(scope, session_key, entry_json, updated_at)
  VALUES ('default', 'session-1', 'routing-payload', 123.0);
SQL
sqlite3 "$HOME_DIR/.hermes/kanban.db" "CREATE TABLE cards(id INTEGER PRIMARY KEY); INSERT INTO cards DEFAULT VALUES;"

cat > "$ENV_FILE" <<EOF
RESTIC_REPOSITORY=$REPOSITORY
RESTIC_PASSWORD=test-password
HORCRUX_INCLUDE_SECRETS=0
EOF
chmod 600 "$ENV_FILE"

RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password restic init --quiet
HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/backup.sh" --no-prune >/dev/null
[[ -f "$CACHE_DIR/last-success" ]]
grep -Fx 'mode=optimized' "$CACHE_DIR/last-success" >/dev/null
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password \
  restic restore latest --target "$RESTORE_DIR" --quiet

mapfile -t staged_dbs < <(find "$RESTORE_DIR" -path '*/hermes-sqlite/state.db' -type f)
[[ ${#staged_dbs[@]} -eq 1 ]]
staged_db="${staged_dbs[0]}"

[[ "$(sqlite3 "$staged_db" "SELECT count(*) FROM sessions;")" == "1" ]]
[[ "$(sqlite3 "$staged_db" "SELECT count(*) FROM messages;")" == "1" ]]
[[ "$(sqlite3 "$staged_db" "SELECT input_tokens || ':' || output_tokens FROM session_model_usage;")" == "12:34" ]]
[[ "$(sqlite3 "$staged_db" "SELECT entry_json FROM gateway_routing WHERE session_key='session-1';")" == "routing-payload" ]]
[[ "$(sqlite3 "$staged_db" "SELECT count(*) FROM sqlite_master WHERE name LIKE 'messages_fts%';")" == "0" ]]
[[ "$(sqlite3 "$staged_db" "PRAGMA integrity_check;")" == "ok" ]]

mapfile -t staged_kanban_dbs < <(find "$RESTORE_DIR" -path '*/hermes-sqlite/kanban.db' -type f)
[[ ${#staged_kanban_dbs[@]} -eq 1 ]]
[[ "$(sqlite3 "${staged_kanban_dbs[0]}" "SELECT count(*) FROM cards;")" == "1" ]]
