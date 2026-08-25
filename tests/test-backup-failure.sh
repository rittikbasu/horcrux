#!/usr/bin/env bash
set -euo pipefail

unset RESTIC_PASSWORD_FILE RESTIC_PASSWORD_COMMAND AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

HOME_DIR="$TMP_DIR/home"
ENV_FILE="$TMP_DIR/horcrux.env"
BAD_ENV_FILE="$TMP_DIR/horcrux-bad-password.env"
REPOSITORY="$TMP_DIR/repository"
CACHE_DIR="$TMP_DIR/cache"
mkdir -p "$HOME_DIR/.hermes"

sqlite3 "$HOME_DIR/.hermes/state.db" "CREATE TABLE messages(id INTEGER PRIMARY KEY, content TEXT); INSERT INTO messages(content) VALUES('must survive failed backup');"

cat > "$ENV_FILE" <<EOF
RESTIC_REPOSITORY=$REPOSITORY
RESTIC_PASSWORD=test-password
HORCRUX_INCLUDE_SECRETS=0
EOF
chmod 600 "$ENV_FILE"
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password restic init --quiet

if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/backup.sh" --no-prune >/dev/null 2>&1; then
  echo "backup accepted an invalid state database" >&2
  exit 1
fi

snapshot_count="$(RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password restic snapshots --json | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')"
[[ "$snapshot_count" == "0" ]]
[[ ! -f "$CACHE_DIR/last-success" ]]
[[ "$(sqlite3 "$HOME_DIR/.hermes/state.db" "SELECT count(*) FROM messages;")" == "1" ]]
if [[ -d "$CACHE_DIR/stage" ]] && find "$CACHE_DIR/stage" -mindepth 1 -maxdepth 1 -type d -name 'run-*' -print -quit | grep -q .; then
  echo "failed backup left a staging directory behind" >&2
  exit 1
fi

rm "$HOME_DIR/.hermes/state.db"
sqlite3 "$HOME_DIR/.hermes/state.db" "CREATE TABLE sessions(id TEXT PRIMARY KEY); CREATE TABLE messages(id INTEGER PRIMARY KEY, content TEXT); INSERT INTO sessions VALUES('s'); INSERT INTO messages(content) VALUES('valid payload');"
STALE_STAGE="$CACHE_DIR/stage/run-stale"
mkdir -p "$STALE_STAGE"
touch -d '3 days ago' "$STALE_STAGE"
cat > "$BAD_ENV_FILE" <<EOF
RESTIC_REPOSITORY=$REPOSITORY
RESTIC_PASSWORD=wrong-password
HORCRUX_INCLUDE_SECRETS=0
EOF
chmod 600 "$BAD_ENV_FILE"
if HOME="$HOME_DIR" HORCRUX_ENV="$BAD_ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/backup.sh" --no-prune >/dev/null 2>&1; then
  echo "backup succeeded with invalid repository credentials" >&2
  exit 1
fi

snapshot_count="$(RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password restic snapshots --json | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')"
[[ "$snapshot_count" == "0" ]]
[[ ! -f "$CACHE_DIR/last-success" ]]
if [[ -d "$CACHE_DIR/stage" ]] && find "$CACHE_DIR/stage" -mindepth 1 -maxdepth 1 -type d -name 'run-*' -print -quit | grep -q .; then
  echo "failed repository write left a staging directory behind" >&2
  exit 1
fi

rm "$HOME_DIR/.hermes/state.db"
sqlite3 "$HOME_DIR/.hermes/kanban.db" "CREATE TABLE cards(id INTEGER PRIMARY KEY); INSERT INTO cards DEFAULT VALUES;"
if HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/backup.sh" --no-prune >/dev/null 2>&1; then
  echo "backup succeeded without required state.db" >&2
  exit 1
fi
snapshot_count="$(RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password restic snapshots --json | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')"
[[ "$snapshot_count" == "0" ]]
[[ ! -f "$CACHE_DIR/last-success" ]]
