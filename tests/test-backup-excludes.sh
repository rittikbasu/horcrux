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
CACHE_DIR="$TMP_DIR/cache"
mkdir -p \
  "$HOME_DIR/.hermes/backups" \
  "$HOME_DIR/.hermes/recovery-20260824-1932" \
  "$HOME_DIR/.hermes/quarantine-state-db-20260824-1942" \
  "$HOME_DIR/.hermes/quarantine/diagram-design"

sqlite3 "$HOME_DIR/.hermes/state.db" <<'SQL'
CREATE TABLE sessions (id TEXT PRIMARY KEY);
CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id TEXT, content TEXT);
INSERT INTO sessions(id) VALUES ('session-1');
INSERT INTO messages(session_id, content) VALUES ('session-1', 'backup integration payload');
SQL
printf 'local rollback archive' > "$HOME_DIR/.hermes/backups/pre-update.zip"
printf 'stale recovery copy' > "$HOME_DIR/.hermes/recovery-20260824-1932/state.db"
printf 'stale quarantine copy' > \
  "$HOME_DIR/.hermes/quarantine-state-db-20260824-1942/state.db.corrupt-original"
printf 'preserve quarantine contents' > \
  "$HOME_DIR/.hermes/quarantine/diagram-design/SKILL.md"

cat > "$ENV_FILE" <<EOF
RESTIC_REPOSITORY=$REPOSITORY
RESTIC_PASSWORD=test-password
HORCRUX_INCLUDE_SECRETS=0
EOF
chmod 600 "$ENV_FILE"

RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password restic init --quiet
HOME="$HOME_DIR" HORCRUX_ENV="$ENV_FILE" HORCRUX_CACHE_DIR="$CACHE_DIR" \
  "$PROJECT_DIR/scripts/backup.sh" --no-prune >/dev/null
RESTIC_REPOSITORY="$REPOSITORY" RESTIC_PASSWORD=test-password \
  restic restore latest --target "$RESTORE_DIR" --quiet

if find "$RESTORE_DIR" -path '*/.hermes/backups/pre-update.zip' -type f | grep -q .; then
  echo 'horcrux uploaded a local Hermes rollback archive' >&2
  exit 1
fi
if [[ -e "$RESTORE_DIR$HOME_DIR/.hermes/recovery-20260824-1932" ||
  -e "$RESTORE_DIR$HOME_DIR/.hermes/quarantine-state-db-20260824-1942" ]]; then
  echo 'horcrux uploaded stale Hermes recovery artifacts' >&2
  exit 1
fi
if [[ ! -f "$RESTORE_DIR$HOME_DIR/.hermes/quarantine/diagram-design/SKILL.md" ]]; then
  echo 'horcrux excluded the entire Hermes quarantine tree' >&2
  exit 1
fi
