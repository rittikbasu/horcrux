#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
umask 077

usage() {
  cat <<'USAGE'
horcrux backup

Usage:
  scripts/backup.sh [--dry-run] [--no-prune] [--check]

Options:
  --dry-run   print the backup set without opening sqlite or creating staging files
  --no-prune  skip restic forget --prune after backup
  --check     run restic check after backup/prune
USAGE
}

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${HORCRUX_ENV:-$HOME/.config/horcrux/horcrux.env}"
EXCLUDE_FILE="${HORCRUX_EXCLUDE_FILE:-$PROJECT_DIR/config/excludes.txt}"
CACHE_DIR="${HORCRUX_CACHE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/horcrux}"
LOCK_FILE="$CACHE_DIR/backup.lock"
STAGE_PARENT="$CACHE_DIR/stage"
RUNTIME_EXCLUDE_FILE="$CACHE_DIR/runtime-excludes.txt"
DRY_RUN=0
RUN_PRUNE=1
RUN_CHECK=0
STATE_DB_MODE=optimized

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --no-prune) RUN_PRUNE=0 ;;
    --check) RUN_CHECK=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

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
add_path() {
  local path="$1"
  if [[ -e "$path" ]]; then
    BACKUP_PATHS+=("$path")
  fi
  return 0
}
write_runtime_excludes() {
  cat > "$RUNTIME_EXCLUDE_FILE" <<EOF
$HOME/.hermes/hermes-agent
$HOME/.hermes/node
$HOME/.hermes/bin
$HOME/.hermes/lsp

$HOME/.hermes/*.db
$HOME/.hermes/*.db-shm
$HOME/.hermes/*.db-wal
$HOME/.hermes/*.db-journal
$HOME/.hermes/backups
$HOME/.hermes/state-snapshots
$HOME/.hermes/recovery-*
$HOME/.hermes/quarantine-state-db-*

$HOME/.hermes/cache
$HOME/.hermes/logs
$HOME/.hermes/chrome-debug
$HOME/.hermes/audio_cache
$HOME/.hermes/image_cache
$HOME/.hermes/images
$HOME/.hermes/*.lock
$HOME/.hermes/*.pid
$HOME/.hermes/*_cache.json
$HOME/.hermes/models_dev_cache.json
$HOME/.hermes/provider_models_cache.json
$HOME/.hermes/ollama_cloud_models_cache.json
$HOME/.hermes/sticker_cache.json

$PROJECT_DIR/tmp
$PROJECT_DIR/logs
$PROJECT_DIR/stage
$PROJECT_DIR/restore-test
$PROJECT_DIR/*.env
$PROJECT_DIR/*.env.*
EOF
}

mkdir -p "$CACHE_DIR"
exec 9>"$LOCK_FILE"
flock -n 9 || fatal "another backup is already running"
write_runtime_excludes

if [[ $DRY_RUN -eq 0 ]]; then
  [[ -f "$ENV_FILE" ]] || fatal "missing env file: $ENV_FILE (copy config/horcrux.env.example first)"
  check_private_file "$ENV_FILE"
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
  [[ -n "${RESTIC_REPOSITORY:-}" ]] || fatal "RESTIC_REPOSITORY is not set"
  if [[ -z "${RESTIC_PASSWORD:-}" && -z "${RESTIC_PASSWORD_FILE:-}" && -z "${RESTIC_PASSWORD_COMMAND:-}" ]]; then
    fatal "set RESTIC_PASSWORD_FILE, RESTIC_PASSWORD_COMMAND, or RESTIC_PASSWORD"
  fi
  if [[ "${RESTIC_REPOSITORY}" == s3:* ]]; then
    [[ -n "${AWS_ACCESS_KEY_ID:-}" ]] || fatal "AWS_ACCESS_KEY_ID is not set"
    [[ -n "${AWS_SECRET_ACCESS_KEY:-}" ]] || fatal "AWS_SECRET_ACCESS_KEY is not set"
    export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-auto}"
  fi
  if [[ -n "${RESTIC_PASSWORD_FILE:-}" ]]; then
    check_private_file "$RESTIC_PASSWORD_FILE"
  fi
else
  log "dry run: skipping env/restic credential checks"
fi

have sqlite3 || fatal "sqlite3 is required"
have python3 || fatal "python3 is required"
have git || fatal "git is required"
if [[ $DRY_RUN -eq 0 ]]; then
  have restic || fatal "restic is required"
fi

if [[ $DRY_RUN -eq 1 ]]; then
  BACKUP_PATHS=()
  add_path "$HOME/.hermes"
  add_path "$HOME/.gitconfig"
  add_path "$HOME/.ssh/config"
  add_path "$HOME/.ssh/known_hosts"
  add_path "$HOME/.config/systemd/user/hermes-chromium-cdp.service"
  add_path "$HOME/.config/systemd/user/hermes-gateway.service"
  add_path "$HOME/.bashrc"
  add_path "$HOME/.profile"
  add_path "$PROJECT_DIR"
  log "dry run: sqlite staging and restic commands skipped"
  log "backup set:"
  printf '  %s\n' "${BACKUP_PATHS[@]}"
  log "dry run complete; no sqlite staging or restic commands executed"
  exit 0
fi

mkdir -p "$STAGE_PARENT"
# A SIGKILL or power loss can bypass the per-run EXIT trap. Remove only
# generated runs older than two days, well beyond the six-hour service bound.
find "$STAGE_PARENT" -mindepth 1 -maxdepth 1 -type d -name 'run-*' -mmin +2880 \
  -exec rm -rf -- {} + 2>/dev/null || true
STAGE_DIR="$STAGE_PARENT/run-$(date -u +%Y%m%dT%H%M%SZ)-$$"
cleanup() { rm -rf "$STAGE_DIR"; }
trap cleanup EXIT
mkdir -p "$STAGE_DIR/hermes-sqlite" "$STAGE_DIR/manifests" "$STAGE_DIR/hermes-agent"

backup_sqlite() {
  local src="$1"
  local dest="$2"
  [[ -f "$src" ]] || return 0
  mkdir -p "$(dirname "$dest")"
  log "staging sqlite: $src"
  python3 "$PROJECT_DIR/scripts/backup-sqlite.py" "$src" "$dest"
  local integrity
  integrity="$(sqlite3 "$dest" 'PRAGMA integrity_check;' 2>/dev/null || true)"
  [[ "$integrity" == "ok" ]] || fatal "sqlite integrity check failed for $src: $integrity"
}

backup_state_sqlite() {
  local src="$1"
  local dest="$2"
  [[ -f "$src" ]] || fatal "required state database not found: $src"
  log "staging sqlite without rebuildable FTS indexes: $src"
  local status
  if "$PROJECT_DIR/scripts/prepare-state-db.sh" "$src" "$dest"; then
    STATE_DB_MODE=optimized
    return 0
  else
    status=$?
  fi
  if [[ $status -eq 3 ]]; then
    local integrity
    integrity="$(sqlite3 "$dest" 'PRAGMA integrity_check;' 2>/dev/null || true)"
    [[ "$integrity" == "ok" ]] || fatal "full state database fallback failed integrity check: $integrity"
    STATE_DB_MODE=full
    log "warning: unknown FTS schema; preserving the full verified state database"
    return 0
  fi
  return "$status"
}

backup_state_sqlite "$HOME/.hermes/state.db" "$STAGE_DIR/hermes-sqlite/state.db"
backup_sqlite "$HOME/.hermes/kanban.db" "$STAGE_DIR/hermes-sqlite/kanban.db"
backup_sqlite "$HOME/.hermes/verification_evidence.db" "$STAGE_DIR/hermes-sqlite/verification_evidence.db"

"$PROJECT_DIR/scripts/machine-manifest.sh" > "$STAGE_DIR/manifests/machine.txt"

HERMES_AGENT="$HOME/.hermes/hermes-agent"
if [[ -d "$HERMES_AGENT/.git" ]]; then
  git -C "$HERMES_AGENT" status --short --branch > "$STAGE_DIR/hermes-agent/status.txt" || true
  git -C "$HERMES_AGENT" remote -v \
    | sed -E 's#(https?://)([^/@[:space:]]+)@#\1<userinfo>@#g' \
    > "$STAGE_DIR/hermes-agent/remotes.txt" || true
  git -C "$HERMES_AGENT" rev-parse HEAD > "$STAGE_DIR/hermes-agent/head.txt" || true
  git -C "$HERMES_AGENT" diff > "$STAGE_DIR/hermes-agent/uncommitted.diff" || true
  git -C "$HERMES_AGENT" diff --cached > "$STAGE_DIR/hermes-agent/staged.diff" || true
  git -C "$HERMES_AGENT" ls-files --others --exclude-standard > "$STAGE_DIR/hermes-agent/untracked-files.txt" || true
  git -C "$HERMES_AGENT" log --oneline --decorate --max-count=50 > "$STAGE_DIR/hermes-agent/recent-log.txt" || true
fi

BACKUP_PATHS=()
add_path "$HOME/.hermes"
add_path "$HOME/.gitconfig"
add_path "$HOME/.ssh/config"
add_path "$HOME/.ssh/known_hosts"
add_path "$HOME/.config/systemd/user/hermes-chromium-cdp.service"
add_path "$HOME/.config/systemd/user/hermes-gateway.service"
add_path "$HOME/.bashrc"
add_path "$HOME/.profile"
add_path "$PROJECT_DIR"
add_path "$STAGE_DIR"

EXTRA_EXCLUDES=(
  # editor/runtime leftovers should never be considered intentional secret backups
  "--exclude=$HOME/.hermes/*.swp"
  "--exclude=$HOME/.hermes/*.swo"
  "--exclude=$HOME/.hermes/.*.swp"
  "--exclude=$HOME/.hermes/.*.swo"
)

if [[ "${HORCRUX_INCLUDE_SECRETS:-0}" != "1" ]]; then
  EXTRA_EXCLUDES+=(
    "--exclude=$HOME/.hermes/.env"
    "--exclude=$HOME/.hermes/.env.*"
    "--exclude=$HOME/.hermes/..env*"
    "--exclude=$HOME/.hermes/auth.json"
    "--exclude=$HOME/.hermes/*secret*"
    "--exclude=$HOME/.hermes/*token*"
    "--exclude=$HOME/.hermes/*credential*"
    "--exclude=$HOME/.hermes/*.pem"
    "--exclude=$HOME/.hermes/*.key"
  )
fi

log "backup set:"
printf '  %s\n' "${BACKUP_PATHS[@]}"

restic backup \
  --tag horcrux \
  --group-by host,tags \
  --exclude-file "$EXCLUDE_FILE" \
  --exclude-file "$RUNTIME_EXCLUDE_FILE" \
  "${EXTRA_EXCLUDES[@]}" \
  "${BACKUP_PATHS[@]}"

SUCCESS_TMP="$(mktemp "$CACHE_DIR/.last-success.XXXXXX")"
printf 'epoch=%s\ntime=%s\nmode=%s\n' \
  "$(date +%s)" \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  "$STATE_DB_MODE" \
  > "$SUCCESS_TMP"
mv -f "$SUCCESS_TMP" "$CACHE_DIR/last-success"

if [[ $RUN_PRUNE -eq 1 ]]; then
  restic forget \
    --tag horcrux \
    --group-by host,tags \
    --keep-daily "${HORCRUX_KEEP_DAILY:-3}" \
    --keep-weekly "${HORCRUX_KEEP_WEEKLY:-3}" \
    --keep-monthly "${HORCRUX_KEEP_MONTHLY:-2}" \
    --prune
fi

if [[ $RUN_CHECK -eq 1 ]]; then
  restic check
fi

log "backup complete"
