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
FINGERPRINT_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fts-schema-fingerprints.py"
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

[[ -f "$SOURCE_DB" ]] || { echo "state database not found: $SOURCE_DB" >&2; exit 1; }
[[ "$SOURCE_DB" != "$DEST_DB" ]] || { echo "source and destination must differ" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "python3 is required for bounded sqlite backups" >&2; exit 1; }
mkdir -p "$(dirname "$DEST_DB")"

python3 "$PROJECT_DIR/scripts/backup-sqlite.py" "$SOURCE_DB" "$DEST_DB"

required_tables="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('messages', 'sessions');")"
[[ "$required_tables" == "2" ]] || {
  echo "staged state database is missing required messages or sessions tables" >&2
  exit 1
}
messages_before="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM messages;")"
sessions_before="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sessions;")"

fts_table_count="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name IN ('messages_fts', 'messages_fts_trigram');")"
fts_view_object_count="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sqlite_master WHERE type='view' AND name='messages_fts_trigram_src';")"
unknown_fts_object_count="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sqlite_master WHERE name LIKE 'messages_fts%' AND name NOT IN (
  'messages_fts', 'messages_fts_data', 'messages_fts_idx', 'messages_fts_content', 'messages_fts_docsize', 'messages_fts_config',
  'messages_fts_trigram', 'messages_fts_trigram_data', 'messages_fts_trigram_idx', 'messages_fts_trigram_content', 'messages_fts_trigram_docsize', 'messages_fts_trigram_config',
  'messages_fts_trigram_src',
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
  fts_table_fingerprints="$(python3 "$FINGERPRINT_SCRIPT" "$DEST_DB" --kind table)"
  expected_fts_table_fingerprints="$(cat <<'EOF'
messages_fts|58b8b8120520a7710c09ac72822f2174715b478cd20ad4e191a47ec87aad3ba5
messages_fts_trigram|411e611a5aff74fefffdf510800dbb2fd52907f719acdfb019000e4a0b4921ad
EOF
)"
  expected_current_fts_table_fingerprints="$(cat <<'EOF'
messages_fts|0e79efa0565fd4a2b87276258e47d800fcd4c6e208279da8f824e189950021ff
messages_fts_trigram|ca0bdca2cc959d952a93516fe43475ba00245469903e69e6da3b91a319875446
EOF
)"
  [[ "$fts_table_fingerprints" == "$expected_fts_table_fingerprints" || "$fts_table_fingerprints" == "$expected_current_fts_table_fingerprints" ]] || {
    echo "refusing to delete tables that do not match the canonical Hermes FTS schema" >&2
    exit 3
  }
  if [[ "$fts_table_fingerprints" == "$expected_current_fts_table_fingerprints" ]]; then
    [[ "$fts_view_object_count" == "1" ]] || {
      echo "refusing to delete current Hermes FTS tables without the verified source view" >&2
      exit 3
    }
    fts_view_fingerprint="$(python3 "$FINGERPRINT_SCRIPT" "$DEST_DB" --kind view)"
    [[ "$fts_view_fingerprint" == "messages_fts_trigram_src|b8cfa29390384f31f915b276181d007b2ffbc97895859961a79fbade7432852b" ]] || {
      echo "refusing to delete a trigram source view that does not match the canonical Hermes FTS schema" >&2
      exit 3
    }
  else
    [[ "$fts_view_object_count" == "0" ]] || {
      echo "refusing to delete legacy Hermes FTS tables with an unexpected trigram source view" >&2
      exit 3
    }
  fi
fi

fts_trigger_object_count="$(sqlite3 "$DEST_DB" "SELECT count(*) FROM sqlite_master WHERE name IN ('messages_fts_insert', 'messages_fts_delete', 'messages_fts_update', 'messages_fts_trigram_insert', 'messages_fts_trigram_delete', 'messages_fts_trigram_update');")"
if [[ "$fts_table_count" == "0" ]]; then
  [[ "$fts_view_object_count" == "0" ]] || {
    echo "refusing to delete an FTS-like source view without verified FTS5 tables" >&2
    exit 3
  }
  [[ "$fts_trigger_object_count" == "0" ]] || {
    echo "refusing to delete FTS-like trigger names without verified FTS5 tables" >&2
    exit 3
  }
else
  fts_trigger_fingerprints="$(python3 "$FINGERPRINT_SCRIPT" "$DEST_DB" --kind trigger)"
  expected_legacy_fts_trigger_fingerprints="$(cat <<'EOF'
messages_fts_delete|5f562300d9bbbf84cb8b080d7ac4ddc2c7eb0c2b71e0f3da6b056e0875a050be
messages_fts_insert|5375d7195b17c066b98dc0c9b8e3fbbdb1feb9d552db02964fdeb65b4d65a59a
messages_fts_trigram_delete|20df607c0bb9b2db151c76390db7eea0aa87e9f36805918e6ff1777b9deede8d
messages_fts_trigram_insert|7a277d4408536299d210adf99a421b624a8f6471abbd8929475d3be0dd429d6e
messages_fts_trigram_update|81471e68e8efe3167bfb5dd1f769bde6c43f2165eef268162513c19ffe7c107c
messages_fts_update|e71b8ed9aff5a2239f27ae4fdfaef0916a794351cc21d5f9b11835b6dcbd2585
EOF
)"
  expected_narrow_fts_trigger_fingerprints="$(cat <<'EOF'
messages_fts_delete|5f562300d9bbbf84cb8b080d7ac4ddc2c7eb0c2b71e0f3da6b056e0875a050be
messages_fts_insert|5375d7195b17c066b98dc0c9b8e3fbbdb1feb9d552db02964fdeb65b4d65a59a
messages_fts_trigram_delete|20df607c0bb9b2db151c76390db7eea0aa87e9f36805918e6ff1777b9deede8d
messages_fts_trigram_insert|7a277d4408536299d210adf99a421b624a8f6471abbd8929475d3be0dd429d6e
messages_fts_trigram_update|9bf3366216f5507fbb3159352a89b0edf9e2a7da15578d402402c6040a471a3d
messages_fts_update|f4f1d064f8a3ae97ca86039f19d591dd8f1853c0ce29fbcc213be37f6178a60b
EOF
)"
  expected_current_fts_trigger_fingerprints="$(cat <<'EOF'
messages_fts_delete|b021d1e0d684014ac37a1e853a0d54280dd1d2167cb31b83c03b42e58155738d
messages_fts_insert|f3f2f2e0e10763f27b3ca6a616fc960e021074ef989504da2b59ceb82deaff21
messages_fts_trigram_delete|2cd5170458d762a89fcf0f3ff0b688ff184f3b279589a37e41c1982bd3a1c990
messages_fts_trigram_insert|8bb979739ee9794f5d46d839c19a4798ff244afc8d3d02bbe892c84bf5aec6e4
messages_fts_trigram_update|7c24a470aa9a7e53ebf5f9bcb87d76ef199fc527d641d44c6d8dee878b389f5d
messages_fts_update|9205afcc27cd0721eed9a53b6ff48a52a38cb4c664e0e42ae3f53c98c2d1a9e4
EOF
)"
  expected_current_v2_fts_trigger_fingerprints="$(cat <<'EOF'
messages_fts_delete|a2cb0fd5ae4b6678c0e9849bc2b04d1e988123ad16d9afb6763dd58d55b75c99
messages_fts_insert|457a46350db268cb505bbd2b93ed19f0b89527d4cd48b67d2f5ed2ab2651beaa
messages_fts_trigram_delete|2cd5170458d762a89fcf0f3ff0b688ff184f3b279589a37e41c1982bd3a1c990
messages_fts_trigram_insert|8bb979739ee9794f5d46d839c19a4798ff244afc8d3d02bbe892c84bf5aec6e4
messages_fts_trigram_update|7c24a470aa9a7e53ebf5f9bcb87d76ef199fc527d641d44c6d8dee878b389f5d
messages_fts_update|f55778630545175e576b986952ce779c6c8b84f7093416812b2a40cb0da38b89
EOF
)"
  [[ "$fts_trigger_object_count" == "6" ]] || {
    echo "refusing to delete an incomplete Hermes FTS trigger schema" >&2
    exit 3
  }
  if [[ "$fts_table_fingerprints" == "$expected_current_fts_table_fingerprints" ]]; then
    [[ "$fts_trigger_fingerprints" == "$expected_current_fts_trigger_fingerprints" || \
      "$fts_trigger_fingerprints" == "$expected_current_v2_fts_trigger_fingerprints" ]] || {
      echo "refusing to delete a current Hermes FTS table pair with a mismatched trigger schema" >&2
      exit 3
    }
  else
    [[ "$fts_trigger_fingerprints" == "$expected_legacy_fts_trigger_fingerprints" || \
      "$fts_trigger_fingerprints" == "$expected_narrow_fts_trigger_fingerprints" ]] || {
      echo "refusing to delete a legacy Hermes FTS table pair with a mismatched trigger schema" >&2
      exit 3
    }
  fi
fi

if [[ "$fts_table_count" != "0" || "$fts_view_object_count" != "0" || "$fts_trigger_object_count" != "0" ]]; then
sqlite3 "$DEST_DB" <<'SQL'
PRAGMA foreign_keys=OFF;
BEGIN IMMEDIATE;
DROP TRIGGER IF EXISTS messages_fts_insert;
DROP TRIGGER IF EXISTS messages_fts_delete;
DROP TRIGGER IF EXISTS messages_fts_update;
DROP TRIGGER IF EXISTS messages_fts_trigram_insert;
DROP TRIGGER IF EXISTS messages_fts_trigram_delete;
DROP TRIGGER IF EXISTS messages_fts_trigram_update;
DROP VIEW IF EXISTS messages_fts_trigram_src;
DROP TABLE IF EXISTS messages_fts;
DROP TABLE IF EXISTS messages_fts_trigram;
COMMIT;
VACUUM;
SQL
fi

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
