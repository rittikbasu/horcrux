#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

CACHE_DIR="$TMP_DIR/cache"
MESSAGES="$TMP_DIR/messages"
NOTIFIER="$TMP_DIR/notifier"
mkdir -p "$CACHE_DIR"
cat > "$NOTIFIER" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$1" >> "$MESSAGES_FILE"
SH
chmod 0755 "$NOTIFIER"

run_health() {
  HORCRUX_CACHE_DIR="$CACHE_DIR" \
  HORCRUX_NOTIFY_COMMAND="$NOTIFIER" \
  HORCRUX_NOW_EPOCH="$1" \
  HORCRUX_MAX_AGE_SECONDS=1000 \
  HORCRUX_BACKUP_SERVICE_RESULT=success \
  HORCRUX_RESTORE_SERVICE_RESULT=success \
  MESSAGES_FILE="$MESSAGES" \
    "$PROJECT_DIR/scripts/health-check.sh"
}

printf 'epoch=199500\ntime=fresh-backup\nmode=optimized\n' > "$CACHE_DIR/last-success"
run_health 200000
[[ -f "$MESSAGES" ]] || { echo "missing restore marker produced no alert" >&2; exit 1; }
[[ "$(wc -l < "$MESSAGES")" == "1" ]]
grep -F 'no verified successful restore-test marker' "$MESSAGES" >/dev/null
[[ -f "$CACHE_DIR/active-alert-restore" ]]

run_health 200000
[[ "$(wc -l < "$MESSAGES")" == "1" ]]

printf 'epoch=200001\ntime=first-restore\nstatus=success\n' > "$CACHE_DIR/last-restore-success"
run_health 200001
[[ "$(wc -l < "$MESSAGES")" == "2" ]]
grep -F 'restore test is healthy again' "$MESSAGES" >/dev/null
[[ ! -f "$CACHE_DIR/active-alert-restore" ]]
