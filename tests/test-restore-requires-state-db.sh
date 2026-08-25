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
CACHE_DIR="$TMP_DIR/cache"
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

if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/restore-test.sh" "$RESTORE_DIR" >/dev/null 2>&1; then
  echo "restore test accepted a snapshot without state.db" >&2
  exit 1
fi

EMPTY_RESTORE_DIR="$TMP_DIR/empty-restore"
sqlite3 "$STAGE_DIR/state.db" 'VACUUM;'
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password \
  restic backup --quiet --tag horcrux "$HOME_DIR" "$PROJECT_DIR" "$TMP_DIR/stage"
if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/restore-test.sh" "$EMPTY_RESTORE_DIR" >/dev/null 2>&1; then
  echo "restore test accepted an integrity-valid state.db without messages or sessions" >&2
  exit 1
fi

MALFORMED_RESTORE_DIR="$TMP_DIR/malformed-restore"
rm -f "$STAGE_DIR/state.db"
sqlite3 "$STAGE_DIR/state.db" 'CREATE TABLE sessions(bogus TEXT); CREATE TABLE messages(bogus TEXT);'
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password \
  restic backup --quiet --tag horcrux "$HOME_DIR" "$PROJECT_DIR" "$TMP_DIR/stage"
if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/restore-test.sh" "$MALFORMED_RESTORE_DIR" >/dev/null 2>&1; then
  echo "restore test accepted state tables without the required Hermes schema" >&2
  exit 1
fi
[[ ! -f "$CACHE_DIR/last-restore-success" ]]

MALFORMED_CRITICAL_RESTORE_DIR="$TMP_DIR/malformed-critical-restore"
rm -f "$STAGE_DIR/state.db"
sqlite3 "$STAGE_DIR/state.db" <<'SQL'
CREATE TABLE sessions(id TEXT PRIMARY KEY, source TEXT, started_at REAL);
CREATE TABLE messages(
  id INTEGER PRIMARY KEY,
  session_id TEXT,
  role TEXT,
  content TEXT,
  timestamp REAL
);
CREATE TABLE session_model_usage(bogus TEXT);
CREATE TABLE gateway_routing(bogus TEXT);
SQL
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password \
  restic backup --quiet --tag horcrux "$HOME_DIR" "$PROJECT_DIR" "$TMP_DIR/stage"
if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/restore-test.sh" "$MALFORMED_CRITICAL_RESTORE_DIR" >/dev/null 2>&1; then
  echo "restore test accepted malformed recovery-critical tables" >&2
  exit 1
fi
[[ ! -f "$CACHE_DIR/last-restore-success" ]]

EXTRA_CRITICAL_PK_RESTORE_DIR="$TMP_DIR/extra-critical-pk-restore"
rm -f "$STAGE_DIR/state.db"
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
  bucket TEXT NOT NULL,
  PRIMARY KEY(session_id, model, billing_provider, billing_base_url, billing_mode, task, bucket)
);
CREATE TABLE gateway_routing(
  scope TEXT NOT NULL,
  session_key TEXT NOT NULL,
  entry_json TEXT NOT NULL,
  updated_at REAL NOT NULL,
  PRIMARY KEY(scope, session_key)
);

SQL
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password \
  restic backup --quiet --tag horcrux "$HOME_DIR" "$PROJECT_DIR" "$TMP_DIR/stage"
if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/restore-test.sh" "$EXTRA_CRITICAL_PK_RESTORE_DIR" >/dev/null 2>&1; then
  echo "restore test accepted extra recovery-critical primary-key dimensions" >&2
  exit 1
fi
[[ ! -f "$CACHE_DIR/last-restore-success" ]]

EXTRA_GATEWAY_PK_RESTORE_DIR="$TMP_DIR/extra-gateway-pk-restore"
rm -f "$STAGE_DIR/state.db"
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
  scope TEXT NOT NULL,
  session_key TEXT NOT NULL,
  entry_json TEXT NOT NULL,
  updated_at REAL NOT NULL,
  namespace TEXT NOT NULL,
  PRIMARY KEY(scope, session_key, namespace)
);
SQL
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password \
  restic backup --quiet --tag horcrux "$HOME_DIR" "$PROJECT_DIR" "$TMP_DIR/stage"
if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/restore-test.sh" "$EXTRA_GATEWAY_PK_RESTORE_DIR" >/dev/null 2>&1; then
  echo "restore test accepted extra gateway_routing primary-key dimensions" >&2
  exit 1
fi
[[ ! -f "$CACHE_DIR/last-restore-success" ]]

DELIMITER_COLLISION_RESTORE_DIR="$TMP_DIR/delimiter-collision-restore"
rm -f "$STAGE_DIR/state.db"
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
  "session_id|model|billing_provider|billing_base_url|billing_mode|task" TEXT NOT NULL,
  PRIMARY KEY("session_id|model|billing_provider|billing_base_url|billing_mode|task")
);
CREATE TABLE gateway_routing(
  scope TEXT NOT NULL,
  session_key TEXT NOT NULL,
  entry_json TEXT NOT NULL,
  updated_at REAL NOT NULL,
  "scope|session_key" TEXT NOT NULL,
  PRIMARY KEY("scope|session_key")
);
SQL
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password \
  restic backup --quiet --tag horcrux "$HOME_DIR" "$PROJECT_DIR" "$TMP_DIR/stage"
if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/restore-test.sh" "$DELIMITER_COLLISION_RESTORE_DIR" >/dev/null 2>&1; then
  echo "restore test accepted delimiter-collision recovery primary keys" >&2
  exit 1
fi
[[ ! -f "$CACHE_DIR/last-restore-success" ]]

COMPOSITE_RESTORE_DIR="$TMP_DIR/composite-restore"
rm -f "$STAGE_DIR/state.db"
sqlite3 "$STAGE_DIR/state.db" <<'SQL'
CREATE TABLE sessions(
  id TEXT,
  source TEXT,
  started_at REAL,
  PRIMARY KEY(id, source)
);
CREATE TABLE messages(
  id INTEGER,
  session_id TEXT,
  role TEXT,
  content TEXT,
  timestamp REAL,
  PRIMARY KEY(id, session_id)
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
INSERT INTO sessions VALUES('duplicate', 'one', 1), ('duplicate', 'two', 2);
INSERT INTO messages VALUES(1, 'one', 'user', 'first', 1), (1, 'two', 'user', 'second', 2);
SQL
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password \
  restic backup --quiet --tag horcrux "$HOME_DIR" "$PROJECT_DIR" "$TMP_DIR/stage"
mkdir -p "$CACHE_DIR"
printf 'epoch=123\ntime=known-good\nstatus=success\n' > "$CACHE_DIR/last-restore-success"
if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/restore-test.sh" "$COMPOSITE_RESTORE_DIR" >/dev/null 2>&1; then
  echo "restore test accepted composite primary keys with duplicate Hermes ids" >&2
  exit 1
fi
grep -Fx 'epoch=123' "$CACHE_DIR/last-restore-success" >/dev/null
grep -Fx 'time=known-good' "$CACHE_DIR/last-restore-success" >/dev/null
