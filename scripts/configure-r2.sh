#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
umask 077

CONFIG_DIR="$HOME/.config/horcrux"
ENV_FILE="$CONFIG_DIR/horcrux.env"
RESTIC_PASSWORD_FILE="$CONFIG_DIR/restic-password"

prompt_required() {
  local label="$1"
  local value=""
  while [[ -z "$value" ]]; do
    read -r -p "$label: " value
  done
  printf '%s' "$value"
}

prompt_secret_required() {
  local label="$1"
  local value=""
  while [[ -z "$value" ]]; do
    read -r -s -p "$label: " value
    printf '\n' >&2
  done
  printf '%s' "$value"
}

mkdir -p "$CONFIG_DIR"
chmod 700 "$CONFIG_DIR"

R2_ENDPOINT="$(prompt_required 'R2 endpoint, e.g. https://xxxx.r2.cloudflarestorage.com')"
R2_ENDPOINT="${R2_ENDPOINT%/}"

read -r -p 'R2 bucket name [horcrux]: ' R2_BUCKET
R2_BUCKET="${R2_BUCKET:-horcrux}"

R2_ACCESS_KEY_ID="$(prompt_required 'R2 access key id')"
R2_SECRET_ACCESS_KEY="$(prompt_secret_required 'R2 secret access key')"

if [[ ! -f "$RESTIC_PASSWORD_FILE" ]]; then
  openssl rand -base64 32 > "$RESTIC_PASSWORD_FILE"
  chmod 600 "$RESTIC_PASSWORD_FILE"
fi

{
  printf 'AWS_ACCESS_KEY_ID=%q\n' "$R2_ACCESS_KEY_ID"
  printf 'AWS_SECRET_ACCESS_KEY=%q\n' "$R2_SECRET_ACCESS_KEY"
  printf 'AWS_DEFAULT_REGION=auto\n'
  printf 'RESTIC_REPOSITORY=%q\n' "s3:$R2_ENDPOINT/$R2_BUCKET/restic"
  printf 'RESTIC_PASSWORD_FILE=%q\n' "$RESTIC_PASSWORD_FILE"
  printf 'HORCRUX_KEEP_DAILY=3\n'
  printf 'HORCRUX_KEEP_WEEKLY=3\n'
  printf 'HORCRUX_KEEP_MONTHLY=2\n'
  printf 'HORCRUX_INCLUDE_SECRETS=0\n'
} > "$ENV_FILE"

chmod 600 "$ENV_FILE"

printf '\nsaved config to %s\n' "$ENV_FILE"
printf 'saved restic password to %s\n\n' "$RESTIC_PASSWORD_FILE"
printf 'IMPORTANT: copy this restic password into your password manager:\n'
cat "$RESTIC_PASSWORD_FILE"
printf '\n'
