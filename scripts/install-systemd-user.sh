#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
USER_SYSTEMD_DIR="${HORCRUX_SYSTEMD_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}"
ENABLE=0

usage() {
  cat <<'USAGE'
install horcrux systemd user timer

Usage:
  scripts/install-systemd-user.sh [--enable]

Copies systemd user units into ~/.config/systemd/user and reloads systemd.
With --enable, also enables and starts the timer.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --enable) ENABLE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

escape_systemd_quoted_path() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//%/%%}"
  printf '%s' "$value"
}

mkdir -p "$USER_SYSTEMD_DIR"
PROJECT_DIR_ESCAPED="$(escape_systemd_quoted_path "$PROJECT_DIR")"
install_template() {
  local source="$1"
  local destination="$2"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == *'{{PROJECT_DIR}}'* ]]; then
      printf '%s%s%s\n' "${line%%\{\{PROJECT_DIR\}\}*}" "$PROJECT_DIR_ESCAPED" "${line#*\{\{PROJECT_DIR\}\}}"
    else
      printf '%s\n' "$line"
    fi
  done < "$source" > "$destination"
  chmod 0644 "$destination"
}

install_template "$PROJECT_DIR/systemd/horcrux-backup.service.template" "$USER_SYSTEMD_DIR/horcrux-backup.service"
install_template "$PROJECT_DIR/systemd/horcrux-alert@.service.template" "$USER_SYSTEMD_DIR/horcrux-alert@.service"
install_template "$PROJECT_DIR/systemd/horcrux-health.service.template" "$USER_SYSTEMD_DIR/horcrux-health.service"
install_template "$PROJECT_DIR/systemd/horcrux-restore-test.service.template" "$USER_SYSTEMD_DIR/horcrux-restore-test.service"
install -m 0644 "$PROJECT_DIR/systemd/horcrux-backup.timer" "$USER_SYSTEMD_DIR/horcrux-backup.timer"
install -m 0644 "$PROJECT_DIR/systemd/horcrux-health.timer" "$USER_SYSTEMD_DIR/horcrux-health.timer"
install -m 0644 "$PROJECT_DIR/systemd/horcrux-restore-test.timer" "$USER_SYSTEMD_DIR/horcrux-restore-test.timer"
systemctl --user daemon-reload

if [[ $ENABLE -eq 1 ]]; then
  systemctl --user enable --now horcrux-backup.timer horcrux-health.timer horcrux-restore-test.timer
fi

systemctl --user list-timers horcrux-backup.timer horcrux-health.timer horcrux-restore-test.timer --no-pager
