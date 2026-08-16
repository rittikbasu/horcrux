#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
umask 077

if [[ $# -ne 1 || -z "$1" ]]; then
  echo "usage: notify-telegram.sh MESSAGE" >&2
  exit 2
fi

ENV_FILE="${HORCRUX_TELEGRAM_ENV:-$HOME/.hermes/.env}"
MESSAGE="$1"

read_env_value() {
  local key="$1"
  python3 - "$ENV_FILE" "$key" <<'PY'
import ast
import sys

path, key = sys.argv[1:]
try:
    lines = open(path, encoding="utf-8").read().splitlines()
except OSError:
    raise SystemExit(1)
for raw in lines:
    line = raw.strip()
    if not line or line.startswith("#") or "=" not in line:
        continue
    candidate, value = line.split("=", 1)
    if candidate.removeprefix("export ").strip() != key:
        continue
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        try:
            value = ast.literal_eval(value)
        except (SyntaxError, ValueError):
            pass
    print(value, end="")
    raise SystemExit(0)
raise SystemExit(1)
PY
}

TOKEN="${TELEGRAM_BOT_TOKEN:-$(read_env_value TELEGRAM_BOT_TOKEN || true)}"
TARGET="${TELEGRAM_HOME_CHANNEL:-$(read_env_value TELEGRAM_HOME_CHANNEL || true)}"
THREAD_ID="${TELEGRAM_HOME_CHANNEL_THREAD_ID:-$(read_env_value TELEGRAM_HOME_CHANNEL_THREAD_ID || true)}"

[[ -n "$TOKEN" ]] || { echo "Telegram bot token is not configured" >&2; exit 1; }
[[ -n "$TARGET" ]] || { echo "Telegram home channel is not configured" >&2; exit 1; }
[[ "$TOKEN" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]] || { echo "Telegram bot token has an invalid format" >&2; exit 1; }

TARGET="${TARGET#telegram:}"
if [[ "$TARGET" == *:* ]]; then
  [[ -n "$THREAD_ID" ]] || THREAD_ID="${TARGET#*:}"
  TARGET="${TARGET%%:*}"
fi
[[ "$TARGET" =~ ^-?[0-9]+$ ]] || { echo "Telegram home channel is invalid" >&2; exit 1; }
[[ -z "$THREAD_ID" || "$THREAD_ID" =~ ^[0-9]+$ ]] || { echo "Telegram thread id is invalid" >&2; exit 1; }

curl_args=(
  --silent
  --show-error
  --fail-with-body
  --connect-timeout 10
  --max-time 45
  --config -
  --request POST
  --data-urlencode "chat_id=$TARGET"
  --data-urlencode "text=$MESSAGE"
  --data-urlencode "disable_web_page_preview=true"
)
if [[ -n "$THREAD_ID" ]]; then
  curl_args+=(--data-urlencode "message_thread_id=$THREAD_ID")
fi

response="$(printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$TOKEN" | curl "${curl_args[@]}")"
python3 -c 'import json,sys; raise SystemExit(0 if json.load(sys.stdin).get("ok") is True else 1)' <<< "$response" || {
  echo "Telegram API did not accept the alert" >&2
  exit 1
}
