#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

ENV_FILE="$TMP_DIR/hermes.env"
ARGS_FILE="$TMP_DIR/curl-args"
STDIN_FILE="$TMP_DIR/curl-stdin"
BIN_DIR="$TMP_DIR/bin"
mkdir -p "$BIN_DIR"
cat > "$ENV_FILE" <<'EOF'
TELEGRAM_BOT_TOKEN=123:test-token
TELEGRAM_HOME_CHANNEL=telegram:123456
TELEGRAM_HOME_CHANNEL_THREAD_ID=77
EOF
chmod 600 "$ENV_FILE"

cat > "$BIN_DIR/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > "$CURL_ARGS_FILE"
cat > "$CURL_STDIN_FILE"
if [[ "${CURL_RESPONSE_OK:-1}" == "1" ]]; then
  printf '{"ok":true,"result":{"message_id":1}}'
else
  printf '{"ok":false,"description":"test failure"}'
fi
SH
chmod +x "$BIN_DIR/curl"

PATH="$BIN_DIR:$PATH" CURL_ARGS_FILE="$ARGS_FILE" CURL_STDIN_FILE="$STDIN_FILE" HORCRUX_TELEGRAM_ENV="$ENV_FILE" \
  "$PROJECT_DIR/scripts/notify-telegram.sh" 'backup failed safely'
if grep -F 'test-token' "$ARGS_FILE" >/dev/null; then
  echo "Telegram token leaked through curl process arguments" >&2
  exit 1
fi
grep -Fx -- '--config' "$ARGS_FILE" >/dev/null
grep -F 'https://api.telegram.org/bot123:test-token/sendMessage' "$STDIN_FILE" >/dev/null
if grep -F -- '--retry' "$ARGS_FILE" >/dev/null; then
  echo "notifier retries a non-idempotent Telegram POST" >&2
  exit 1
fi
grep -F 'chat_id=123456' "$ARGS_FILE" >/dev/null
grep -F 'message_thread_id=77' "$ARGS_FILE" >/dev/null
grep -F 'text=backup failed safely' "$ARGS_FILE" >/dev/null

if PATH="$BIN_DIR:$PATH" CURL_ARGS_FILE="$ARGS_FILE" CURL_STDIN_FILE="$STDIN_FILE" CURL_RESPONSE_OK=0 HORCRUX_TELEGRAM_ENV="$ENV_FILE" \
  "$PROJECT_DIR/scripts/notify-telegram.sh" 'must fail' >/dev/null 2>&1; then
  echo "notifier accepted a Telegram API failure" >&2
  exit 1
fi
