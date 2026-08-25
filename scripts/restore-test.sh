#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
umask 077

usage() {
  cat <<'USAGE'
horcrux restore test

Usage:
  scripts/restore-test.sh [--ephemeral] [TARGET_DIR]

Restores the latest horcrux snapshot into TARGET_DIR, verifies critical files,
and runs sqlite integrity checks on staged database copies.
USAGE
}

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${HORCRUX_ENV:-$HOME/.config/horcrux/horcrux.env}"
CACHE_DIR="${HORCRUX_CACHE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/horcrux}"
EPHEMERAL=0
TARGET=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ephemeral) EPHEMERAL=1 ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
    *)
      [[ -z "$TARGET" ]] || { echo "only one target directory may be provided" >&2; exit 2; }
      TARGET="$1"
      ;;
  esac
  shift
done

if [[ $EPHEMERAL -eq 1 ]]; then
  [[ -z "$TARGET" ]] || { echo "--ephemeral cannot be combined with a target directory" >&2; exit 2; }
  RESTORE_PARENT="${HORCRUX_RESTORE_PARENT:-${TMPDIR:-/tmp}/horcrux-restore-test}"
  mkdir -p "$RESTORE_PARENT"
  # Prune orphaned ephemeral runs older than 2 hours if any prior run crashed
  find "$RESTORE_PARENT" -mindepth 1 -maxdepth 1 -name 'run-*' -mmin +120 -exec rm -rf {} + 2>/dev/null || true
  TARGET="$(mktemp -d "$RESTORE_PARENT/run-XXXXXXXX")"
  cleanup() { rm -rf "$TARGET"; }
  trap cleanup EXIT
else
  TARGET="${TARGET:-$PROJECT_DIR/restore-test/$(date -u +%Y%m%dT%H%M%SZ)}"
fi

log() { printf '[horcrux] %s\n' "$*"; }
fatal() { printf '[horcrux] error: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
check_private_file() {
  local path="$1"
  [[ -f "$path" ]] || return 0
  local mode
  mode="$(stat -c '%a' "$path")"
  if (( (10#$mode % 100) != 0 )); then
    fatal "$path must not be group/world readable; run: chmod 600 '$path'"
  fi
}
check_exact_primary_key() {
  local database="$1"
  local table="$2"
  shift 2
  local expected_count="$#"
  local actual_count actual_name ordinal expected
  actual_count="$(sqlite3 "$database" "SELECT count(*) FROM pragma_table_info('$table') WHERE pk > 0;")"
  [[ "$actual_count" == "$expected_count" ]] || \
    fatal "restored state.db has an unusable $table primary key"
  ordinal=1
  for expected in "$@"; do
    actual_name="$(sqlite3 "$database" "SELECT name FROM pragma_table_info('$table') WHERE pk=$ordinal;")"
    [[ "$actual_name" == "$expected" ]] || \
      fatal "restored state.db has an unusable $table primary key"
    ordinal=$((ordinal + 1))
  done
}

[[ -f "$ENV_FILE" ]] || fatal "missing env file: $ENV_FILE"
check_private_file "$ENV_FILE"
set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

have restic || fatal "restic is required"
have sqlite3 || fatal "sqlite3 is required"
[[ -n "${RESTIC_REPOSITORY:-}" ]] || fatal "RESTIC_REPOSITORY is not set"
if [[ -z "${RESTIC_PASSWORD:-}" && -z "${RESTIC_PASSWORD_FILE:-}" && -z "${RESTIC_PASSWORD_COMMAND:-}" ]]; then
  fatal "set RESTIC_PASSWORD_FILE, RESTIC_PASSWORD_COMMAND, or RESTIC_PASSWORD"
fi
if [[ -n "${RESTIC_PASSWORD_FILE:-}" ]]; then
  check_private_file "$RESTIC_PASSWORD_FILE"
fi
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-auto}"

mkdir -p "$TARGET"

# Pre-flight check: ensure at least 2GB of free disk space is available before unpacking
avail_kb="$(df -k --output=avail "$TARGET" 2>/dev/null | tail -n 1 | tr -dc '0-9' || true)"
if [[ -n "$avail_kb" ]] && (( avail_kb < 2097152 )); then
  fatal "insufficient free disk space in $(dirname "$TARGET") (${avail_kb}KB available, require >= 2GB)"
fi

log "restoring latest horcrux snapshot into $TARGET"
restic restore latest --tag horcrux --target "$TARGET"

RESTORED_HOME="$TARGET$HOME"
[[ -d "$RESTORED_HOME/.hermes/skills" ]] || fatal "missing restored ~/.hermes/skills"
[[ -d "$RESTORED_HOME/.hermes/memories" ]] || fatal "missing restored ~/.hermes/memories"
[[ -d "$RESTORED_HOME/.hermes/cron" ]] || fatal "missing restored ~/.hermes/cron"
[[ -d "$RESTORED_HOME/.hermes/scripts" ]] || fatal "missing restored ~/.hermes/scripts"
[[ -f "$RESTORED_HOME/.hermes/config.yaml" ]] || fatal "missing restored ~/.hermes/config.yaml"
[[ -d "$TARGET$PROJECT_DIR" ]] || fatal "missing restored horcrux project at $TARGET$PROJECT_DIR"

mapfile -t DBS < <(find "$TARGET" -path '*/hermes-sqlite/*.db' -type f | sort)
[[ ${#DBS[@]} -gt 0 ]] || fatal "no staged sqlite backups found"
mapfile -t STATE_DBS < <(find "$TARGET" -path '*/hermes-sqlite/state.db' -type f | sort)
[[ ${#STATE_DBS[@]} -eq 1 ]] || fatal "expected exactly one staged state.db, found ${#STATE_DBS[@]}"
for db in "${DBS[@]}"; do
  integrity="$(sqlite3 "$db" 'PRAGMA integrity_check;' 2>/dev/null || true)"
  [[ "$integrity" == "ok" ]] || fatal "sqlite integrity failed for $db: $integrity"
  log "sqlite ok: $db"
done
if ! sqlite3 "${STATE_DBS[0]}" \
  'SELECT s.id, s.source, s.started_at, m.id, m.session_id, m.role, m.content, m.timestamp
   FROM sessions AS s LEFT JOIN messages AS m ON m.session_id = s.id LIMIT 0;' \
  >/dev/null 2>&1; then
  fatal "restored state.db is missing the core Hermes sessions/messages schema"
fi
for table in sessions messages; do
  id_primary_key_count="$(sqlite3 "${STATE_DBS[0]}" "SELECT count(*) FROM pragma_table_info('$table') WHERE name='id' AND pk=1;")"
  primary_key_column_count="$(sqlite3 "${STATE_DBS[0]}" "SELECT count(*) FROM pragma_table_info('$table') WHERE pk > 0;")"
  if [[ "$id_primary_key_count" != "1" || "$primary_key_column_count" != "1" ]]; then
    fatal "restored state.db does not use $table.id as its sole primary key"
  fi
done
for table in session_model_usage gateway_routing; do
  table_count="$(sqlite3 "${STATE_DBS[0]}" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='$table';")"
  [[ "$table_count" == "1" ]] || fatal "restored state.db is missing the recovery-critical $table table"
done
for column in session_id model input_tokens output_tokens; do
  column_count="$(sqlite3 "${STATE_DBS[0]}" "SELECT count(*) FROM pragma_table_info('session_model_usage') WHERE name='$column';")"
  [[ "$column_count" == "1" ]] || fatal "restored state.db has unusable session_model_usage columns"
done
check_exact_primary_key "${STATE_DBS[0]}" session_model_usage \
  session_id model billing_provider billing_base_url billing_mode task
for column in scope session_key entry_json updated_at; do
  column_count="$(sqlite3 "${STATE_DBS[0]}" "SELECT count(*) FROM pragma_table_info('gateway_routing') WHERE name='$column';")"
  [[ "$column_count" == "1" ]] || fatal "restored state.db has unusable gateway_routing columns"
done
check_exact_primary_key "${STATE_DBS[0]}" gateway_routing scope session_key
fts_objects="$(sqlite3 "${STATE_DBS[0]}" "SELECT count(*) FROM sqlite_master WHERE name LIKE 'messages_fts%';")"
if [[ "$fts_objects" == "0" ]]; then
  log "state.db uses compact backup mode"
else
  log "state.db uses full fallback mode with $fts_objects FTS objects"
fi

mkdir -p "$CACHE_DIR"
SUCCESS_TMP="$(mktemp "$CACHE_DIR/.last-restore-success.XXXXXX")"
printf 'epoch=%s\ntime=%s\nstatus=success\n' \
  "$(date +%s)" \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  > "$SUCCESS_TMP"
mv -f "$SUCCESS_TMP" "$CACHE_DIR/last-restore-success"

log "restore test passed: $TARGET"
