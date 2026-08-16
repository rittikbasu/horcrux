#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
umask 077

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CACHE_DIR="${HORCRUX_CACHE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/horcrux}"
BACKUP_SUCCESS_FILE="$CACHE_DIR/last-success"
RESTORE_SUCCESS_FILE="$CACHE_DIR/last-restore-success"
BACKUP_ALERT_FILE="$CACHE_DIR/active-alert-backup"
RESTORE_ALERT_FILE="$CACHE_DIR/active-alert-restore"
NOTIFY_COMMAND="${HORCRUX_NOTIFY_COMMAND:-$PROJECT_DIR/scripts/notify-telegram.sh}"
MAX_AGE_SECONDS="${HORCRUX_MAX_AGE_SECONDS:-108000}"
RESTORE_MAX_AGE_SECONDS="${HORCRUX_RESTORE_MAX_AGE_SECONDS:-691200}"
NOW_EPOCH="${HORCRUX_NOW_EPOCH:-$(date +%s)}"
MODE="${1:-check}"
SUBJECT="${2:-horcrux-backup.service}"

mkdir -p "$CACHE_DIR"
exec 9>"$CACHE_DIR/health.lock"
flock 9
[[ "$NOW_EPOCH" =~ ^[0-9]+$ ]] || { echo "invalid current epoch" >&2; exit 1; }
[[ "$MAX_AGE_SECONDS" =~ ^[0-9]+$ ]] || { echo "invalid maximum backup age" >&2; exit 1; }
[[ "$RESTORE_MAX_AGE_SECONDS" =~ ^[0-9]+$ ]] || { echo "invalid maximum restore-test age" >&2; exit 1; }

notify() {
  "$NOTIFY_COMMAND" "$1"
}

record_alert() {
  local file="$1"
  local key="$2"
  local tmp
  tmp="$(mktemp "$CACHE_DIR/.active-alert.XXXXXX")"
  printf '%s\n%s\n' "$key" "$NOW_EPOCH" > "$tmp"
  mv -f "$tmp" "$file"
}

manage_incident() {
  local file="$1"
  local problem="$2"
  local message="$3"
  local evidence_epoch="$4"
  local recovery_message="$5"
  local previous=""
  local previous_epoch=""

  if [[ -f "$file" ]]; then
    {
      IFS= read -r previous || true
      IFS= read -r previous_epoch || true
    } < "$file"
  fi

  if [[ -n "$problem" ]]; then
    [[ "$previous" != "$problem" ]] || return 0
    if [[ "$previous_epoch" =~ ^[0-9]+$ && "$evidence_epoch" =~ ^[0-9]+$ && "$evidence_epoch" -lt "$previous_epoch" ]]; then
      return 0
    fi
    notify "$message"
    record_alert "$file" "$problem"
    return 0
  fi

  if [[ -n "$previous" ]]; then
    if [[ ! "$previous_epoch" =~ ^[0-9]+$ || ! "$evidence_epoch" =~ ^[0-9]+$ || "$evidence_epoch" -lt "$previous_epoch" ]]; then
      return 0
    fi
    notify "$recovery_message"
    rm -f "$file"
  fi
}

read_backup_marker() {
  backup_epoch=""
  backup_time="unknown"
  backup_mode=""
  [[ -f "$BACKUP_SUCCESS_FILE" ]] || return 0
  while IFS='=' read -r key value; do
    case "$key" in
      epoch) backup_epoch="$value" ;;
      time) backup_time="$value" ;;
      mode) backup_mode="$value" ;;
    esac
  done < "$BACKUP_SUCCESS_FILE"
}

read_restore_marker() {
  restore_epoch=""
  restore_time="unknown"
  restore_status=""
  [[ -f "$RESTORE_SUCCESS_FILE" ]] || return 0
  while IFS='=' read -r key value; do
    case "$key" in
      epoch) restore_epoch="$value" ;;
      time) restore_time="$value" ;;
      status) restore_status="$value" ;;
    esac
  done < "$RESTORE_SUCCESS_FILE"
}

backup_problem=""
backup_message=""
restore_problem=""
restore_message=""
read_backup_marker
read_restore_marker

if [[ "$MODE" == "service-failed" ]]; then
  case "$SUBJECT" in
    horcrux-backup.service)
      backup_problem="service-failed"
      backup_message="Horcrux alert: $SUBJECT failed. Automatic retries are configured, but no new backup is being assumed; the freshness watchdog will keep checking."
      ;;
    horcrux-restore-test.service)
      restore_problem="service-failed"
      restore_message="Horcrux alert: $SUBJECT failed. Automatic retries are configured, but no successful restore is being assumed; the watchdog will keep checking."
      ;;
    *)
      echo "unsupported Horcrux service: $SUBJECT" >&2
      exit 2
      ;;
  esac
elif [[ "$MODE" == "check" ]]; then
  backup_service_result="${HORCRUX_BACKUP_SERVICE_RESULT:-${HORCRUX_SERVICE_RESULT:-$(systemctl --user show horcrux-backup.service -p Result --value 2>/dev/null || true)}}"
  if [[ -n "$backup_service_result" && "$backup_service_result" != "success" ]]; then
    backup_problem="service-failed"
    backup_message="Horcrux alert: horcrux-backup.service is $backup_service_result. Automatic retries are configured, but no new backup is being assumed; the freshness watchdog will keep checking."
  elif [[ ! -f "$BACKUP_SUCCESS_FILE" ]]; then
    backup_problem="missing"
    backup_message="Horcrux alert: there is no verified successful backup marker. The backup may never have completed or its health state was lost."
  elif [[ ! "$backup_epoch" =~ ^[0-9]+$ || "$backup_epoch" -gt "$NOW_EPOCH" ]]; then
    backup_problem="invalid-marker"
    backup_message="Horcrux alert: the verified backup marker is invalid, so backup freshness cannot be trusted."
  elif (( NOW_EPOCH - backup_epoch > MAX_AGE_SECONDS )); then
    backup_problem="stale"
    backup_message="Horcrux alert: the last verified successful backup was $backup_time and is now stale."
  elif [[ "$backup_mode" == "full" ]]; then
    backup_problem="degraded"
    backup_message="Horcrux warning: backup succeeded at $backup_time using the full database fallback because the FTS optimisation schema was unknown. Your data is backed up, but storage use may be higher until compatibility is updated."
  elif [[ "$backup_mode" != "optimized" ]]; then
    backup_problem="invalid-marker"
    backup_message="Horcrux alert: the verified backup marker has an unknown mode, so backup health cannot be trusted."
  fi

  restore_service_result="${HORCRUX_RESTORE_SERVICE_RESULT:-$(systemctl --user show horcrux-restore-test.service -p Result --value 2>/dev/null || true)}"
  if [[ -n "$restore_service_result" && "$restore_service_result" != "success" ]]; then
    restore_problem="service-failed"
    restore_message="Horcrux alert: horcrux-restore-test.service is $restore_service_result. The latest backup has not been proven restorable."
  elif [[ ! -f "$RESTORE_SUCCESS_FILE" ]]; then
    restore_problem="missing"
    restore_message="Horcrux alert: there is no verified successful restore-test marker. The latest backup has not yet been proven restorable."
  else
    if [[ ! "$restore_epoch" =~ ^[0-9]+$ || "$restore_epoch" -gt "$NOW_EPOCH" || "$restore_status" != "success" ]]; then
      restore_problem="invalid-marker"
      restore_message="Horcrux alert: the restore-test marker is invalid, so restore health cannot be trusted."
    elif (( NOW_EPOCH - restore_epoch > RESTORE_MAX_AGE_SECONDS )); then
      restore_problem="stale"
      restore_message="Horcrux alert: the last successful restore test was $restore_time and is now stale."
    fi
  fi
else
  echo "usage: health-check.sh [check|service-failed [UNIT]]" >&2
  exit 2
fi

manage_incident \
  "$BACKUP_ALERT_FILE" \
  "$backup_problem" \
  "$backup_message" \
  "$backup_epoch" \
  "Horcrux recovery: backup is healthy again. Last verified successful backup: $backup_time."
manage_incident \
  "$RESTORE_ALERT_FILE" \
  "$restore_problem" \
  "$restore_message" \
  "$restore_epoch" \
  "Horcrux recovery: restore test is healthy again. Last verified successful restore: $restore_time."
