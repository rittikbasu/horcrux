#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
USER_SYSTEMD_DIR="${HORCRUX_SYSTEMD_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user}"
SERVICE_TEMPLATE="$PROJECT_DIR/systemd/horcrux-backup.service.template"
TIMER_SRC="$PROJECT_DIR/systemd/horcrux-backup.timer"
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
while IFS= read -r line || [[ -n "$line" ]]; do
  if [[ "$line" == *'{{PROJECT_DIR}}'* ]]; then
    printf '%s%s%s\n' "${line%%\{\{PROJECT_DIR\}\}*}" "$PROJECT_DIR_ESCAPED" "${line#*\{\{PROJECT_DIR\}\}}"
  else
    printf '%s\n' "$line"
  fi
done < "$SERVICE_TEMPLATE" > "$USER_SYSTEMD_DIR/horcrux-backup.service"
chmod 0644 "$USER_SYSTEMD_DIR/horcrux-backup.service"
install -m 0644 "$TIMER_SRC" "$USER_SYSTEMD_DIR/horcrux-backup.timer"
systemctl --user daemon-reload

if [[ $ENABLE -eq 1 ]]; then
  systemctl --user enable --now horcrux-backup.timer
fi

systemctl --user list-timers horcrux-backup.timer --no-pager
