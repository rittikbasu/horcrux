#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASE_DIR="$(mktemp -d)"
TMP_DIR="$BASE_DIR/path with apostrophe's and \"quotes\""
mkdir -p "$TMP_DIR"
cleanup() { rm -rf "$BASE_DIR"; }
trap cleanup EXIT

SOURCE_DB="$TMP_DIR/source.db"
STAGED_DB="$TMP_DIR/staged.db"

sqlite3 "$SOURCE_DB" <<'SQL'
CREATE TABLE messages (
  id INTEGER PRIMARY KEY,
  content TEXT,
  tool_name TEXT,
  tool_calls TEXT
);
CREATE TABLE sessions (id TEXT PRIMARY KEY);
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
INSERT INTO messages(content, tool_name, tool_calls) VALUES
  ('alpha backup payload', NULL, NULL),
  ('beta backup payload', 'terminal', '{}'),
  ('gamma backup payload', NULL, NULL);
INSERT INTO sessions(id) VALUES ('session-1');
SQL

bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$SOURCE_DB" "$STAGED_DB"

[[ "$(sqlite3 "$SOURCE_DB" "SELECT count(*) FROM messages;")" == "3" ]]
[[ "$(sqlite3 "$SOURCE_DB" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('messages_fts', 'messages_fts_trigram');")" == "2" ]]
[[ "$(sqlite3 "$STAGED_DB" "SELECT count(*) FROM messages;")" == "3" ]]
[[ "$(sqlite3 "$STAGED_DB" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('messages_fts', 'messages_fts_trigram');")" == "0" ]]
[[ "$(sqlite3 "$STAGED_DB" "SELECT count(*) FROM sqlite_master WHERE type='trigger' AND name LIKE 'messages_fts%';")" == "0" ]]
[[ "$(sqlite3 "$STAGED_DB" "PRAGMA integrity_check;")" == "ok" ]]

NARROW_UPDATE_SOURCE="$TMP_DIR/narrow-update-source.db"
NARROW_UPDATE_STAGED="$TMP_DIR/narrow-update-staged.db"
cp "$SOURCE_DB" "$NARROW_UPDATE_SOURCE"
sqlite3 "$NARROW_UPDATE_SOURCE" <<'SQL'
DROP TRIGGER messages_fts_update;
CREATE TRIGGER messages_fts_update
AFTER UPDATE OF content, tool_name, tool_calls ON messages BEGIN
  DELETE FROM messages_fts WHERE rowid = old.id;
  INSERT INTO messages_fts(rowid, content) VALUES (new.id, COALESCE(new.content, '') || ' ' || COALESCE(new.tool_name, '') || ' ' || COALESCE(new.tool_calls, ''));
END;
DROP TRIGGER messages_fts_trigram_update;
CREATE TRIGGER messages_fts_trigram_update
AFTER UPDATE OF content, tool_name, tool_calls ON messages BEGIN
  DELETE FROM messages_fts_trigram WHERE rowid = old.id;
  INSERT INTO messages_fts_trigram(rowid, content) VALUES (new.id, COALESCE(new.content, '') || ' ' || COALESCE(new.tool_name, '') || ' ' || COALESCE(new.tool_calls, ''));
END;
SQL
bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$NARROW_UPDATE_SOURCE" "$NARROW_UPDATE_STAGED"
[[ "$(sqlite3 "$NARROW_UPDATE_STAGED" "SELECT count(*) FROM messages;")" == "3" ]]
[[ "$(sqlite3 "$NARROW_UPDATE_STAGED" "SELECT count(*) FROM sqlite_master WHERE name LIKE 'messages_fts%';")" == "0" ]]

NO_FTS_SOURCE="$TMP_DIR/no-fts-source.db"
NO_FTS_STAGED="$TMP_DIR/no-fts-staged.db"
sqlite3 "$NO_FTS_SOURCE" "CREATE TABLE sessions(id TEXT PRIMARY KEY); CREATE TABLE messages(id INTEGER PRIMARY KEY, content TEXT); INSERT INTO sessions VALUES('s'); INSERT INTO messages(content) VALUES('payload');"
bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$NO_FTS_SOURCE" "$NO_FTS_STAGED"
[[ "$(sqlite3 "$NO_FTS_STAGED" "SELECT count(*) FROM messages;")" == "1" ]]

ORDINARY_VIEW_SOURCE="$TMP_DIR/ordinary-view-source.db"
sqlite3 "$ORDINARY_VIEW_SOURCE" <<'SQL'
CREATE TABLE sessions(id TEXT PRIMARY KEY);
CREATE TABLE messages(id INTEGER PRIMARY KEY, content TEXT);
CREATE TABLE audit(id INTEGER PRIMARY KEY, payload TEXT);
CREATE VIEW messages_fts_trigram_src AS SELECT id, payload FROM audit;
INSERT INTO sessions VALUES('s');
INSERT INTO messages(content) VALUES('payload');
INSERT INTO audit VALUES(1, 'audit');
SQL
if bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$ORDINARY_VIEW_SOURCE" "$TMP_DIR/ordinary-view-staged.db" 2>/dev/null; then
  echo "prepare-state-db deleted an ordinary view with an FTS-like name" >&2
  exit 1
fi
[[ "$(sqlite3 "$TMP_DIR/ordinary-view-staged.db" "SELECT count(*) FROM sqlite_master WHERE type='view' AND name='messages_fts_trigram_src';")" == "1" ]]

MISSING_SESSIONS_SOURCE="$TMP_DIR/missing-sessions-source.db"
sqlite3 "$MISSING_SESSIONS_SOURCE" "CREATE TABLE messages(id INTEGER PRIMARY KEY, content TEXT); INSERT INTO messages(content) VALUES('payload');"
if bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$MISSING_SESSIONS_SOURCE" "$TMP_DIR/missing-sessions-staged.db" 2>/dev/null; then
  echo "prepare-state-db accepted a database without sessions" >&2
  exit 1
fi

FUTURE_FTS_SOURCE="$TMP_DIR/future-fts-source.db"
FUTURE_FTS_STAGED="$TMP_DIR/future-fts-staged.db"
cp "$SOURCE_DB" "$FUTURE_FTS_SOURCE"
sqlite3 "$FUTURE_FTS_SOURCE" "CREATE TRIGGER messages_fts_future AFTER INSERT ON messages BEGIN SELECT 1; END;"
if bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$FUTURE_FTS_SOURCE" "$FUTURE_FTS_STAGED" 2>/dev/null; then
  echo "prepare-state-db accepted an unknown FTS schema object" >&2
  exit 1
fi
[[ "$(sqlite3 "$FUTURE_FTS_STAGED" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('messages_fts', 'messages_fts_trigram');")" == "2" ]]
[[ "$(sqlite3 "$FUTURE_FTS_STAGED" "SELECT count(*) FROM sqlite_master WHERE type='trigger' AND name='messages_fts_future';")" == "1" ]]

ORDINARY_FTS_SOURCE="$TMP_DIR/ordinary-fts-source.db"
sqlite3 "$ORDINARY_FTS_SOURCE" "CREATE TABLE sessions(id TEXT PRIMARY KEY); CREATE TABLE messages(id INTEGER PRIMARY KEY, content TEXT); CREATE TABLE messages_fts(content TEXT); CREATE TABLE messages_fts_trigram(content TEXT); INSERT INTO sessions VALUES('s'); INSERT INTO messages(content) VALUES('canonical'); INSERT INTO messages_fts VALUES('must not be deleted');"
if bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$ORDINARY_FTS_SOURCE" "$TMP_DIR/ordinary-fts-staged.db" 2>/dev/null; then
  echo "prepare-state-db deleted ordinary tables with FTS-like names" >&2
  exit 1
fi

ORDINARY_TRIGGER_SOURCE="$TMP_DIR/ordinary-trigger-source.db"
sqlite3 "$ORDINARY_TRIGGER_SOURCE" <<'SQL'
CREATE TABLE sessions(id TEXT PRIMARY KEY);
CREATE TABLE messages(id INTEGER PRIMARY KEY, content TEXT);
CREATE TABLE audit(message_id INTEGER);
CREATE TRIGGER messages_fts_insert AFTER INSERT ON messages BEGIN
  INSERT INTO audit(message_id) VALUES(new.id);
END;
INSERT INTO sessions VALUES('s');
SQL
if bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$ORDINARY_TRIGGER_SOURCE" "$TMP_DIR/ordinary-trigger-staged.db" 2>/dev/null; then
  echo "prepare-state-db deleted an ordinary trigger with an FTS-like name" >&2
  exit 1
fi
[[ "$(sqlite3 "$ORDINARY_TRIGGER_SOURCE" "SELECT count(*) FROM sqlite_master WHERE type='trigger' AND name='messages_fts_insert';")" == "1" ]]
sqlite3 "$ORDINARY_TRIGGER_SOURCE" "INSERT INTO messages(content) VALUES('audit me');"
[[ "$(sqlite3 "$ORDINARY_TRIGGER_SOURCE" "SELECT count(*) FROM audit;")" == "1" ]]

SIDE_EFFECT_TRIGGER_SOURCE="$TMP_DIR/side-effect-trigger-source.db"
cp "$SOURCE_DB" "$SIDE_EFFECT_TRIGGER_SOURCE"
sqlite3 "$SIDE_EFFECT_TRIGGER_SOURCE" <<'SQL'
CREATE TABLE audit(message_id INTEGER);
DROP TRIGGER messages_fts_insert;
CREATE TRIGGER messages_fts_insert AFTER INSERT ON messages BEGIN
  INSERT INTO messages_fts(rowid, content) VALUES(new.id, COALESCE(new.content, '') || ' ' || COALESCE(new.tool_name, '') || ' ' || COALESCE(new.tool_calls, ''));
  INSERT INTO audit(message_id) VALUES(new.id);
END;
SQL
if bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$SIDE_EFFECT_TRIGGER_SOURCE" "$TMP_DIR/side-effect-trigger-staged.db" 2>/dev/null; then
  echo "prepare-state-db deleted an FTS trigger with non-FTS side effects" >&2
  exit 1
fi

MISLEADING_TRIGGER_SOURCE="$TMP_DIR/misleading-trigger-source.db"
cp "$SOURCE_DB" "$MISLEADING_TRIGGER_SOURCE"
sqlite3 "$MISLEADING_TRIGGER_SOURCE" <<'SQL'
CREATE TABLE audit(message_id INTEGER, note TEXT);
DROP TRIGGER messages_fts_insert;
CREATE TRIGGER messages_fts_insert AFTER INSERT ON messages BEGIN
  INSERT INTO audit(message_id, note) VALUES(new.id, 'insert into messages_fts(');
END;
SQL
if bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$MISLEADING_TRIGGER_SOURCE" "$TMP_DIR/misleading-trigger-staged.db" 2>/dev/null; then
  echo "prepare-state-db trusted FTS text inside a non-FTS trigger string literal" >&2
  exit 1
fi

NONCANONICAL_FTS_SOURCE="$TMP_DIR/noncanonical-fts-source.db"
cp "$SOURCE_DB" "$NONCANONICAL_FTS_SOURCE"
sqlite3 "$NONCANONICAL_FTS_SOURCE" <<'SQL'
DROP TABLE messages_fts;
DROP TABLE messages_fts_trigram;
CREATE VIRTUAL TABLE messages_fts USING fts5(content, metadata);
CREATE VIRTUAL TABLE messages_fts_trigram USING fts5(content, metadata, tokenize='trigram');
INSERT INTO messages_fts(rowid, content, metadata) VALUES(999, '', 'must survive');
INSERT INTO messages_fts_trigram(rowid, content, metadata) VALUES(999, '', 'must survive');
SQL
if bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$NONCANONICAL_FTS_SOURCE" "$TMP_DIR/noncanonical-fts-staged.db" 2>/dev/null; then
  echo "prepare-state-db deleted noncanonical FTS tables with extra data" >&2
  exit 1
fi
