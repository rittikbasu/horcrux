#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
umask 077

if [[ $# -ne 2 ]]; then
  echo "usage: prepare-state-db.sh SOURCE_DB DEST_DB" >&2
  exit 2
fi

SOURCE_DB="$1"
DEST_DB="$2"

[[ -f "$SOURCE_DB" ]] || { echo "state database not found: $SOURCE_DB" >&2; exit 1; }
[[ "$SOURCE_DB" != "$DEST_DB" ]] || { echo "source and destination must differ" >&2; exit 1; }
mkdir -p "$(dirname "$DEST_DB")"

sqlite_backup_path="${DEST_DB//\\/\\\\}"
sqlite_backup_path="${sqlite_backup_path//\"/\\\"}"
sqlite3 "$SOURCE_DB" ".backup \"$sqlite_backup_path\""

required_tables="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('messages', 'sessions');")"
[[ "$required_tables" == "2" ]] || {
  echo "staged state database is missing required messages or sessions tables" >&2
  exit 1
}
messages_before="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM messages;")"
sessions_before="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sessions;")"

fts_table_count="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('messages_fts', 'messages_fts_trigram');")"
unknown_fts_object_count="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sqlite_master WHERE name LIKE 'messages_fts%' AND name NOT IN (
  'messages_fts', 'messages_fts_data', 'messages_fts_idx', 'messages_fts_content', 'messages_fts_docsize', 'messages_fts_config',
  'messages_fts_trigram', 'messages_fts_trigram_data', 'messages_fts_trigram_idx', 'messages_fts_trigram_content', 'messages_fts_trigram_docsize', 'messages_fts_trigram_config',
  'messages_fts_insert', 'messages_fts_delete', 'messages_fts_update',
  'messages_fts_trigram_insert', 'messages_fts_trigram_delete', 'messages_fts_trigram_update'
);")"
[[ "$unknown_fts_object_count" == "0" ]] || {
  echo "refusing to modify a state database with unknown FTS schema objects" >&2
  exit 3
}
if [[ "$fts_table_count" != "0" ]]; then
  [[ "$fts_table_count" == "2" ]] || {
    echo "staged state database has an incomplete FTS table pair" >&2
    exit 3
  }
  fts_table_fingerprints="$(sqlite3 -separator '|' "$DEST_DB" "SELECT name, lower(hex(sha3(lower(replace(replace(replace(replace(sql, ' ', ''), char(9), ''), char(10), ''), char(13), '')), 256))) FROM sqlite_master WHERE type='table' AND name IN ('messages_fts', 'messages_fts_trigram') ORDER BY name;")"
  expected_fts_table_fingerprints="$(cat <<'EOF'
messages_fts|fe055ba9781b4e7bc82de1cdc243c1828d6a29b72a78aa334596b02bf97f856b
messages_fts_trigram|31ea417cf0560f84ec73c57c96ab4ed432cba5ceed0c2eec9073b6fd49a6af45
EOF
)"
  [[ "$fts_table_fingerprints" == "$expected_fts_table_fingerprints" ]] || {
    echo "refusing to delete tables that do not match the canonical Hermes FTS schema" >&2
    exit 3
  }
fi

fts_trigger_object_count="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sqlite_master WHERE name IN ('messages_fts_insert', 'messages_fts_delete', 'messages_fts_update', 'messages_fts_trigram_insert', 'messages_fts_trigram_delete', 'messages_fts_trigram_update');")"
if [[ "$fts_table_count" == "0" ]]; then
  [[ "$fts_trigger_object_count" == "0" ]] || {
    echo "refusing to delete FTS-like trigger names without verified FTS5 tables" >&2
    exit 3
  }
else
  fts_trigger_fingerprints="$(sqlite3 -separator '|' "$DEST_DB" "SELECT name, lower(hex(sha3(lower(replace(replace(replace(replace(sql, ' ', ''), char(9), ''), char(10), ''), char(13), '')), 256))) FROM sqlite_master WHERE type='trigger' AND name IN ('messages_fts_insert', 'messages_fts_delete', 'messages_fts_update', 'messages_fts_trigram_insert', 'messages_fts_trigram_delete', 'messages_fts_trigram_update') ORDER BY name;")"
  expected_legacy_fts_trigger_fingerprints="$(cat <<'EOF'
messages_fts_delete|2b7e2a43ea6b6429cbc4537d42c113a3128a87496865b6125eb90fcc14a7a0bf
messages_fts_insert|5cf694b1abc5de9916a2bbc7eb336e9dcc2e8efc506f2fc97e2e7bb747875a2c
messages_fts_trigram_delete|53c6fda1c08320f91b4b0ddae6ccc4337bd79d47ba92367f95bb83164187a58d
messages_fts_trigram_insert|b2aa44af7eb1654b200d6cdc86272b2ebed9301375754476034e35558b3a45a2
messages_fts_trigram_update|4b8dff7c90743ac1a686289ebbcab474fe60e923bb8ea2ee34a721509487758b
messages_fts_update|feb56f1df36d5ee45f1150b279fdb36d78d8a942e1fb4b74460295ae89889641
EOF
)"
  expected_narrow_fts_trigger_fingerprints="$(cat <<'EOF'
messages_fts_delete|2b7e2a43ea6b6429cbc4537d42c113a3128a87496865b6125eb90fcc14a7a0bf
messages_fts_insert|5cf694b1abc5de9916a2bbc7eb336e9dcc2e8efc506f2fc97e2e7bb747875a2c
messages_fts_trigram_delete|53c6fda1c08320f91b4b0ddae6ccc4337bd79d47ba92367f95bb83164187a58d
messages_fts_trigram_insert|b2aa44af7eb1654b200d6cdc86272b2ebed9301375754476034e35558b3a45a2
messages_fts_trigram_update|c9689cb443c84bba32130943c3b38d89ba5c37a4517683031e60ccad16f25786
messages_fts_update|88f2bd99ddf0ede79a639e4cea00675d7b8a08253e48a084550d4f8eabba962a
EOF
)"
  [[ "$fts_trigger_object_count" == "6" && ( \
    "$fts_trigger_fingerprints" == "$expected_legacy_fts_trigger_fingerprints" || \
    "$fts_trigger_fingerprints" == "$expected_narrow_fts_trigger_fingerprints" \
  ) ]] || {
    echo "refusing to delete triggers that do not match the canonical Hermes FTS schema" >&2
    exit 3
  }
fi

sqlite3 "$DEST_DB" <<'SQL'
PRAGMA foreign_keys=OFF;
BEGIN IMMEDIATE;
DROP TRIGGER IF EXISTS messages_fts_insert;
DROP TRIGGER IF EXISTS messages_fts_delete;
DROP TRIGGER IF EXISTS messages_fts_update;
DROP TRIGGER IF EXISTS messages_fts_trigram_insert;
DROP TRIGGER IF EXISTS messages_fts_trigram_delete;
DROP TRIGGER IF EXISTS messages_fts_trigram_update;
DROP TABLE IF EXISTS messages_fts;
DROP TABLE IF EXISTS messages_fts_trigram;
COMMIT;
VACUUM;
SQL

messages_after="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM messages;")"
sessions_after="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sessions;")"
[[ "$messages_after" == "$messages_before" ]] || {
  echo "message count changed while preparing state database: $messages_before -> $messages_after" >&2
  exit 1
}
[[ "$sessions_after" == "$sessions_before" ]] || {
  echo "session count changed while preparing state database: $sessions_before -> $sessions_after" >&2
  exit 1
}

fts_objects="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sqlite_master WHERE name LIKE 'messages_fts%';")"
[[ "$fts_objects" == "0" ]] || {
  echo "rebuildable FTS objects remain in staged state database" >&2
  exit 1
}

integrity="$(sqlite3 "$DEST_DB" "PRAGMA integrity_check;" 2>/dev/null || true)"
[[ "$integrity" == "ok" ]] || {
  echo "sqlite integrity check failed for staged state database: $integrity" >&2
  exit 1
}
