#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

CACHE_DIR="$TMP_DIR/cache"
MESSAGES="$TMP_DIR/messages"
NOTIFIER="$TMP_DIR/notify"
mkdir -p "$CACHE_DIR"

cat > "$NOTIFIER" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ ! -f "$FAIL_FILE" ]] || exit 1
sleep "${SLEEP_SECONDS:-0}"
printf '%s\n' "$1" >> "$MESSAGES_FILE"
SH
chmod +x "$NOTIFIER"

run_health() {
  HORCRUX_CACHE_DIR="$CACHE_DIR" \
  HORCRUX_NOTIFY_COMMAND="$NOTIFIER" \
  HORCRUX_NOW_EPOCH=200000 \
  HORCRUX_MAX_AGE_SECONDS=1000 \
  HORCRUX_SERVICE_RESULT=success \
  HORCRUX_RESTORE_SERVICE_RESULT=success \
  FAIL_FILE="$TMP_DIR/fail" \
  MESSAGES_FILE="$MESSAGES" \
  SLEEP_SECONDS="${SLEEP_SECONDS:-0}" \
    "$PROJECT_DIR/scripts/health-check.sh" "$@"
}

printf 'epoch=200000\ntime=1970-01-03T07:33:20Z\nstatus=success\n' > "$CACHE_DIR/last-restore-success"

# Concurrent checks serialize, so a missing success marker alerts once.
SLEEP_SECONDS=0.2 run_health &
first_pid=$!
SLEEP_SECONDS=0.2 run_health &
second_pid=$!
wait "$first_pid" "$second_pid"
[[ "$(wc -l < "$MESSAGES")" == "1" ]]
grep -F 'no verified successful backup' "$MESSAGES" >/dev/null
# Repeated checks stay quiet.
run_health
[[ "$(wc -l < "$MESSAGES")" == "1" ]]

# A fresh compact snapshot resolves the incident once.
printf 'epoch=200000\ntime=1970-01-03T07:33:20Z\nmode=optimized\n' > "$CACHE_DIR/last-success"
run_health
[[ "$(wc -l < "$MESSAGES")" == "2" ]]
grep -F 'healthy again' "$MESSAGES" >/dev/null
run_health
[[ "$(wc -l < "$MESSAGES")" == "2" ]]

# Unknown-schema full fallback is successful but warns once.
printf 'epoch=200000\ntime=1970-01-03T07:33:20Z\nmode=full\n' > "$CACHE_DIR/last-success"
run_health
[[ "$(wc -l < "$MESSAGES")" == "3" ]]
grep -F 'full database fallback' "$MESSAGES" >/dev/null
run_health
[[ "$(wc -l < "$MESSAGES")" == "3" ]]

# Recovery from degraded mode is reported.
printf 'epoch=200000\ntime=1970-01-03T07:33:20Z\nmode=optimized\n' > "$CACHE_DIR/last-success"
run_health
[[ "$(wc -l < "$MESSAGES")" == "4" ]]

# Failed Telegram delivery does not suppress the next attempt.
rm -f "$CACHE_DIR/active-alert-backup"
printf 'epoch=199500\ntime=1970-01-03T07:25:00Z\nmode=optimized\n' > "$CACHE_DIR/last-success"
touch "$TMP_DIR/fail"
if run_health service-failed horcrux-backup.service; then
  echo "health check accepted a failed notification" >&2
  exit 1
fi
[[ ! -f "$CACHE_DIR/active-alert-backup" ]]
rm "$TMP_DIR/fail"
run_health service-failed horcrux-backup.service
[[ "$(wc -l < "$MESSAGES")" == "5" ]]
grep -F 'horcrux-backup.service failed' "$MESSAGES" >/dev/null

# A snapshot older than the incident cannot produce a false recovery.
run_health
[[ "$(wc -l < "$MESSAGES")" == "5" ]]
[[ -f "$CACHE_DIR/active-alert-backup" ]]

# Recovery requires a verified snapshot from after the incident began.
printf 'epoch=200000\ntime=1970-01-03T07:33:20Z\nmode=optimized\n' > "$CACHE_DIR/last-success"
run_health
[[ "$(wc -l < "$MESSAGES")" == "6" ]]
grep -F 'healthy again' "$MESSAGES" >/dev/null
