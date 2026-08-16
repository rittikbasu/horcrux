#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

SYSTEMD_DIR="$TMP_DIR/systemd"
BIN_DIR="$TMP_DIR/bin"
SYSTEMCTL_CALLS="$TMP_DIR/systemctl-calls"
mkdir -p "$BIN_DIR"
cat > "$BIN_DIR/systemctl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$SYSTEMCTL_CALLS"
SH
chmod +x "$BIN_DIR/systemctl"

PATH="$BIN_DIR:$PATH" SYSTEMCTL_CALLS="$SYSTEMCTL_CALLS" HORCRUX_SYSTEMD_DIR="$SYSTEMD_DIR" \
  "$PROJECT_DIR/scripts/install-systemd-user.sh" --enable >/dev/null

systemd-analyze --user verify \
  "$SYSTEMD_DIR/horcrux-backup.service" \
  "$SYSTEMD_DIR/horcrux-backup.timer" \
  "$SYSTEMD_DIR/horcrux-alert@.service" \
  "$SYSTEMD_DIR/horcrux-health.service" \
  "$SYSTEMD_DIR/horcrux-health.timer" \
  "$SYSTEMD_DIR/horcrux-restore-test.service" \
  "$SYSTEMD_DIR/horcrux-restore-test.timer" \
  >/dev/null

grep -Fx 'OnFailure=horcrux-alert@%n.service' "$SYSTEMD_DIR/horcrux-backup.service" >/dev/null
grep -Fx 'Restart=on-failure' "$SYSTEMD_DIR/horcrux-backup.service" >/dev/null
grep -Fx 'RestartMode=direct' "$SYSTEMD_DIR/horcrux-backup.service" >/dev/null
grep -Fx 'RestartSec=15m' "$SYSTEMD_DIR/horcrux-backup.service" >/dev/null
grep -Fx 'RestartMode=direct' "$SYSTEMD_DIR/horcrux-restore-test.service" >/dev/null
grep -F 'health-check.sh' "$SYSTEMD_DIR/horcrux-health.service" >/dev/null
grep -F 'restore-test.sh" --ephemeral' "$SYSTEMD_DIR/horcrux-restore-test.service" >/dev/null
grep -F -- '--user enable --now horcrux-backup.timer horcrux-health.timer horcrux-restore-test.timer' "$SYSTEMCTL_CALLS" >/dev/null
