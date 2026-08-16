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
  HORCRUX_SERVICE_RESULT=success \
  HORCRUX_BACKUP_SERVICE_RESULT=success \
  HORCRUX_RESTORE_SERVICE_RESULT=success \
  MESSAGES_FILE="$MESSAGES" \
    "$PROJECT_DIR/scripts/health-check.sh" "${@:2}"
}

printf 'epoch=199500\ntime=old-backup\nmode=optimized\n' > "$CACHE_DIR/last-success"
printf 'epoch=199500\ntime=old-restore\nstatus=success\n' > "$CACHE_DIR/last-restore-success"

run_health 200000 service-failed horcrux-restore-test.service
run_health 200000 service-failed horcrux-backup.service
[[ "$(wc -l < "$MESSAGES")" == "2" ]]
grep -F 'horcrux-restore-test.service failed' "$MESSAGES" >/dev/null
grep -F 'horcrux-backup.service failed' "$MESSAGES" >/dev/null

printf 'epoch=200001\ntime=new-backup\nmode=optimized\n' > "$CACHE_DIR/last-success"
run_health 200001
[[ "$(wc -l < "$MESSAGES")" == "3" ]]
grep -F 'backup is healthy again' "$MESSAGES" >/dev/null
[[ -f "$CACHE_DIR/active-alert-restore" ]]

printf 'epoch=200002\ntime=new-restore\nstatus=success\n' > "$CACHE_DIR/last-restore-success"
run_health 200002
[[ "$(wc -l < "$MESSAGES")" == "4" ]]
grep -F 'restore test is healthy again' "$MESSAGES" >/dev/null
[[ ! -f "$CACHE_DIR/active-alert-backup" ]]
[[ ! -f "$CACHE_DIR/active-alert-restore" ]]
