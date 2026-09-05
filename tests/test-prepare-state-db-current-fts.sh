#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

SOURCE_DB="$TMP_DIR/current-fts.db"
STAGED_DB="$TMP_DIR/staged.db"

sqlite3 "$SOURCE_DB" <<'SQL'
CREATE TABLE sessions (id TEXT PRIMARY KEY);
CREATE TABLE messages (
  id INTEGER PRIMARY KEY,
  session_id TEXT,
  role TEXT NOT NULL,
  content TEXT,
  tool_name TEXT,
  tool_calls TEXT
);
CREATE TABLE state_meta (key TEXT PRIMARY KEY, value TEXT);
CREATE VIEW messages_fts_trigram_src AS
    SELECT id, role, content, tool_name, tool_calls
    FROM messages
    WHERE role <> 'tool';
CREATE VIRTUAL TABLE messages_fts USING fts5(
    content,
    tool_name,
    tool_calls,
    content='messages',
    content_rowid='id'
);
CREATE VIRTUAL TABLE messages_fts_trigram USING fts5(
    content,
    tool_name,
    tool_calls,
    content='messages_fts_trigram_src',
    content_rowid='id',
    tokenize='trigram'
);
CREATE TRIGGER messages_fts_insert AFTER INSERT ON messages
WHEN (new.id > COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                         WHERE key = 'fts_rebuild_high_water'), -1)
   OR new.id <= COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                          WHERE key = 'fts_rebuild_progress'), -1))
BEGIN
    INSERT INTO messages_fts(rowid, content, tool_name, tool_calls)
    VALUES (
        new.id,
        CASE WHEN new.role = 'tool'
              AND new.id > COALESCE((SELECT CAST(value AS INTEGER)
                                         FROM state_meta
                                         WHERE key = 'fts_tool_full_content_high_water'), -1)
         THEN substr(COALESCE(new.content, ''), 1, 8192)
         ELSE new.content END,
        new.tool_name,
        new.tool_calls
    );
END;
CREATE TRIGGER messages_fts_delete AFTER DELETE ON messages
WHEN (old.id > COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                         WHERE key = 'fts_rebuild_high_water'), -1)
   OR old.id <= COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                          WHERE key = 'fts_rebuild_progress'), -1))
BEGIN
    INSERT INTO messages_fts(messages_fts, rowid, content, tool_name, tool_calls)
    VALUES (
        'delete',
        old.id,
        CASE WHEN old.role = 'tool'
              AND old.id > COALESCE((SELECT CAST(value AS INTEGER)
                                         FROM state_meta
                                         WHERE key = 'fts_tool_full_content_high_water'), -1)
         THEN substr(COALESCE(old.content, ''), 1, 8192)
         ELSE old.content END,
        old.tool_name,
        old.tool_calls
    );
END;
CREATE TRIGGER messages_fts_update
AFTER UPDATE OF content, tool_name, tool_calls, role ON messages
WHEN (old.content IS NOT new.content
    OR old.tool_name IS NOT new.tool_name
    OR old.tool_calls IS NOT new.tool_calls
    OR old.role IS NOT new.role)
   AND (old.id > COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                           WHERE key = 'fts_rebuild_high_water'), -1)
     OR old.id <= COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                            WHERE key = 'fts_rebuild_progress'), -1))
BEGIN
    INSERT INTO messages_fts(messages_fts, rowid, content, tool_name, tool_calls)
    VALUES (
        'delete',
        old.id,
        CASE WHEN old.role = 'tool'
              AND old.id > COALESCE((SELECT CAST(value AS INTEGER)
                                         FROM state_meta
                                         WHERE key = 'fts_tool_full_content_high_water'), -1)
         THEN substr(COALESCE(old.content, ''), 1, 8192)
         ELSE old.content END,
        old.tool_name,
        old.tool_calls
    );
    INSERT INTO messages_fts(rowid, content, tool_name, tool_calls)
    VALUES (
        new.id,
        CASE WHEN new.role = 'tool'
              AND new.id > COALESCE((SELECT CAST(value AS INTEGER)
                                         FROM state_meta
                                         WHERE key = 'fts_tool_full_content_high_water'), -1)
         THEN substr(COALESCE(new.content, ''), 1, 8192)
         ELSE new.content END,
        new.tool_name,
        new.tool_calls
    );
END;
CREATE TRIGGER messages_fts_trigram_insert AFTER INSERT ON messages
WHEN new.role <> 'tool'
   AND (new.id > COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                           WHERE key = 'fts_rebuild_high_water'), -1)
     OR new.id <= COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                            WHERE key = 'fts_rebuild_progress'), -1))
BEGIN
    INSERT INTO messages_fts_trigram(rowid, content, tool_name, tool_calls)
    VALUES (new.id, new.content, new.tool_name, new.tool_calls);
END;
CREATE TRIGGER messages_fts_trigram_delete AFTER DELETE ON messages
WHEN old.role <> 'tool'
   AND (old.id > COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                           WHERE key = 'fts_rebuild_high_water'), -1)
     OR old.id <= COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                            WHERE key = 'fts_rebuild_progress'), -1))
BEGIN
    INSERT INTO messages_fts_trigram(messages_fts_trigram, rowid, content, tool_name, tool_calls)
    VALUES ('delete', old.id, old.content, old.tool_name, old.tool_calls);
END;
CREATE TRIGGER messages_fts_trigram_update
AFTER UPDATE OF content, tool_name, tool_calls, role ON messages
WHEN (old.content IS NOT new.content
    OR old.tool_name IS NOT new.tool_name
    OR old.tool_calls IS NOT new.tool_calls
    OR old.role IS NOT new.role)
   AND (old.id > COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                           WHERE key = 'fts_rebuild_high_water'), -1)
     OR old.id <= COALESCE((SELECT CAST(value AS INTEGER) FROM state_meta
                            WHERE key = 'fts_rebuild_progress'), -1))
BEGIN
    INSERT INTO messages_fts_trigram(messages_fts_trigram, rowid, content, tool_name, tool_calls)
    SELECT 'delete', old.id, old.content, old.tool_name, old.tool_calls
    WHERE old.role <> 'tool';
    INSERT INTO messages_fts_trigram(rowid, content, tool_name, tool_calls)
    SELECT new.id, new.content, new.tool_name, new.tool_calls
    WHERE new.role <> 'tool';
END;
INSERT INTO sessions(id) VALUES ('session-1');
INSERT INTO messages(session_id, role, content) VALUES ('session-1', 'user', 'current FTS schema payload');
WITH RECURSIVE sequence(i) AS (
  SELECT 1
  UNION ALL
  SELECT i + 1 FROM sequence WHERE i < 3000
)
INSERT INTO messages(session_id, role, content)
SELECT 'session-1', 'user', 'repeated current FTS payload ' || i
FROM sequence;
SQL

bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$SOURCE_DB" "$STAGED_DB"
[[ "$(sqlite3 "$STAGED_DB" "SELECT count(*) FROM messages;")" == "3001" ]]
[[ "$(sqlite3 "$STAGED_DB" "SELECT count(*) FROM sqlite_master WHERE name LIKE 'messages_fts%';")" == "0" ]]
[[ "$(sqlite3 "$STAGED_DB" "PRAGMA integrity_check;")" == "ok" ]]
source_bytes="$(stat -c '%s' "$SOURCE_DB")"
staged_bytes="$(stat -c '%s' "$STAGED_DB")"
(( staged_bytes < source_bytes ))

LITERAL_COLLISION_SOURCE="$TMP_DIR/literal-collision-source.db"
LITERAL_COLLISION_STAGED="$TMP_DIR/literal-collision-staged.db"
cp "$SOURCE_DB" "$LITERAL_COLLISION_SOURCE"
sqlite3 "$LITERAL_COLLISION_SOURCE" <<'SQL'
DROP TABLE messages_fts_trigram;
CREATE VIRTUAL TABLE messages_fts_trigram USING fts5(
  content,
  tool_name,
  tool_calls,
  content='messages_fts_trigram_ src',
  content_rowid='id',
  tokenize='trigram'
);
SQL
if bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$LITERAL_COLLISION_SOURCE" "$LITERAL_COLLISION_STAGED" 2>/dev/null; then
  echo "prepare-state-db accepted an FTS schema with a changed string literal" >&2
  exit 1
fi
[[ "$(sqlite3 "$LITERAL_COLLISION_STAGED" "SELECT count(*) FROM sqlite_master WHERE name LIKE 'messages_fts%';")" != "0" ]]

TOKEN_COLLISION_SOURCE="$TMP_DIR/token-collision-source.db"
TOKEN_COLLISION_STAGED="$TMP_DIR/token-collision-staged.db"
cp "$SOURCE_DB" "$TOKEN_COLLISION_SOURCE"
sqlite3 "$TOKEN_COLLISION_SOURCE" <<'SQL'
CREATE TABLE message(
  id INTEGER PRIMARY KEY,
  role TEXT,
  content TEXT,
  tool_name TEXT,
  tool_calls TEXT
);
DROP VIEW messages_fts_trigram_src;
CREATE VIEW messages_fts_trigram_src AS
    SELECT id, role, content, tool_name, tool_calls
    FROM message s
    WHERE role <> 'tool';
SQL
if bash "$PROJECT_DIR/scripts/prepare-state-db.sh" "$TOKEN_COLLISION_SOURCE" "$TOKEN_COLLISION_STAGED" 2>/dev/null; then
  echo "prepare-state-db accepted an FTS view with a changed SQL token stream" >&2
  exit 1
fi
[[ "$(sqlite3 "$TOKEN_COLLISION_STAGED" "SELECT count(*) FROM sqlite_master WHERE type='view' AND name='messages_fts_trigram_src';")" == "1" ]]
[[ "$(sqlite3 "$TOKEN_COLLISION_STAGED" "SELECT count(*) FROM sqlite_master WHERE name LIKE 'messages_fts%';")" != "0" ]]