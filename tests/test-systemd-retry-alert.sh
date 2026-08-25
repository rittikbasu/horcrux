#!/usr/bin/env bash
set -euo pipefail

if ! command -v systemd-analyze >/dev/null 2>&1; then
  echo "systemd-analyze unavailable; retry unit test skipped"
  exit 0
fi

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
SERVICE_UNIT="$TMP_DIR/horcrux-retry-test.service"
ALERT_UNIT="$TMP_DIR/horcrux-retry-test-alert.service"
FAIL_SCRIPT="$TMP_DIR/fail.sh"
ALERT_SCRIPT="$TMP_DIR/alert.sh"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

printf '#!/usr/bin/env bash\nexit 1\n' > "$FAIL_SCRIPT"
printf '#!/usr/bin/env bash\nexit 0\n' > "$ALERT_SCRIPT"
chmod 0755 "$FAIL_SCRIPT" "$ALERT_SCRIPT"

cat > "$SERVICE_UNIT" <<EOF
[Unit]
Description=hermetic horcrux retry contract
OnFailure=horcrux-retry-test-alert.service
StartLimitIntervalSec=10s
StartLimitBurst=3

[Service]
Type=oneshot
ExecStart=$FAIL_SCRIPT
Restart=on-failure
RestartMode=direct
RestartSec=100ms
EOF
cat > "$ALERT_UNIT" <<EOF
[Unit]
Description=hermetic horcrux alert contract

[Service]
Type=oneshot
ExecStart=$ALERT_SCRIPT
EOF

# Verify only parses temporary unit files. It does not contact the user
# manager, install units or start a service.
systemd-analyze verify "$SERVICE_UNIT" "$ALERT_UNIT" >/dev/null

grep -Fx 'Restart=on-failure' "$PROJECT_DIR/systemd/horcrux-backup.service.template" >/dev/null
grep -Fx 'RestartMode=direct' "$PROJECT_DIR/systemd/horcrux-backup.service.template" >/dev/null
grep -Fx 'RestartSec=15m' "$PROJECT_DIR/systemd/horcrux-backup.service.template" >/dev/null
grep -Fx 'OnFailure=horcrux-alert@%n.service' "$PROJECT_DIR/systemd/horcrux-backup.service.template" >/dev/null
grep -Fx 'StartLimitBurst=3' "$PROJECT_DIR/systemd/horcrux-backup.service.template" >/dev/null
