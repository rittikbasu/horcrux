#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
umask 077

usage() {
  cat <<'USAGE'
horcrux restore test

Usage:
  scripts/restore-test.sh [TARGET_DIR]

Restores the latest horcrux snapshot into TARGET_DIR, verifies critical files,
and runs sqlite integrity checks on staged database copies.
USAGE
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${HORCRUX_ENV:-$HOME/.config/horcrux/horcrux.env}"
TARGET="${1:-$PROJECT_DIR/restore-test/$(date -u +%Y%m%dT%H%M%SZ)}"

log() { printf '[horcrux] %s\n' "$*"; }
fatal() { printf '[horcrux] error: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

[[ -f "$ENV_FILE" ]] || fatal "missing env file: $ENV_FILE"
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
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-auto}"

mkdir -p "$TARGET"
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
fts_objects="$(sqlite3 "${STATE_DBS[0]}" "SELECT count(*) FROM sqlite_master WHERE name LIKE 'messages_fts%';")"
[[ "$fts_objects" == "0" ]] || fatal "staged state.db still contains rebuildable FTS indexes"

log "restore test passed: $TARGET"
