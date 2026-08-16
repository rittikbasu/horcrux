#!/usr/bin/env bash
set -euo pipefail

if ! systemctl --user show-environment >/dev/null 2>&1; then
  echo "user systemd unavailable; retry integration test skipped"
  exit 0
fi

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
UNIT_DIR="${XDG_RUNTIME_DIR:?XDG_RUNTIME_DIR is required}/systemd/user"
PREFIX="horcrux-retry-test-$$"
SERVICE_UNIT="$UNIT_DIR/$PREFIX.service"
ALERT_UNIT="$UNIT_DIR/$PREFIX-alert.service"
ATTEMPTS="$TMP_DIR/attempts"
ALERTS="$TMP_DIR/alerts"
FAIL_SCRIPT="$TMP_DIR/fail.sh"
ALERT_SCRIPT="$TMP_DIR/alert.sh"

cleanup() {
  systemctl --user stop "$PREFIX.service" "$PREFIX-alert.service" >/dev/null 2>&1 || true
  systemctl --user reset-failed "$PREFIX.service" "$PREFIX-alert.service" >/dev/null 2>&1 || true
  rm -f "$SERVICE_UNIT" "$ALERT_UNIT"
  systemctl --user daemon-reload >/dev/null 2>&1 || true
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT
mkdir -p "$UNIT_DIR"

cat > "$FAIL_SCRIPT" <<EOF
#!/usr/bin/env bash
set -euo pipefail
count=0
[[ ! -f '$ATTEMPTS' ]] || count=\$(< '$ATTEMPTS')
printf '%s\n' \$((count + 1)) > '$ATTEMPTS'
exit 1
EOF
cat > "$ALERT_SCRIPT" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'alert\n' >> '$ALERTS'
EOF
chmod 0755 "$FAIL_SCRIPT" "$ALERT_SCRIPT"

restart_mode="$(grep -Fx 'RestartMode=direct' "$PROJECT_DIR/systemd/horcrux-backup.service.template")"
cat > "$SERVICE_UNIT" <<EOF
[Unit]
OnFailure=$PREFIX-alert.service
StartLimitIntervalSec=10s
StartLimitBurst=3

[Service]
Type=oneshot
ExecStart=$FAIL_SCRIPT
Restart=on-failure
$restart_mode
RestartSec=100ms
EOF
cat > "$ALERT_UNIT" <<EOF
[Service]
Type=oneshot
ExecStart=$ALERT_SCRIPT
EOF

systemctl --user daemon-reload
systemctl --user start --no-block "$PREFIX.service"
for _ in $(seq 1 100); do
  [[ -f "$ALERTS" ]] && break
  sleep 0.1
done

[[ "$(< "$ATTEMPTS")" == "3" ]]
[[ "$(wc -l < "$ALERTS")" == "1" ]]
[[ "$(systemctl --user show "$PREFIX.service" -p Result --value)" == "exit-code" ]]
