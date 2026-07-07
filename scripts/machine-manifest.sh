#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

# Print a recovery-safe machine manifest. No secret values, no env dump.

section() { printf '\n## %s\n' "$1"; }
cmd() {
  printf '$ %s\n' "$*"
  "$@" 2>&1 || true
}

section "generated"
date -u '+%Y-%m-%dT%H:%M:%SZ'

section "host"
cmd uname -a
if [[ -f /etc/os-release ]]; then
  grep -E '^(NAME|VERSION|ID|VERSION_ID)=' /etc/os-release || true
fi

section "hermes"
cmd hermes --version
cmd hermes config path
cmd hermes config env-path

section "hermes-agent source"
if [[ -d "$HOME/.hermes/hermes-agent/.git" ]]; then
  cmd git -C "$HOME/.hermes/hermes-agent" status --short --branch
  printf '$ git -C ~/.hermes/hermes-agent remote -v\n'
  git -C "$HOME/.hermes/hermes-agent" remote -v \
    | sed -E 's#(https?://)([^/@[:space:]]+)@#\1<userinfo>@#g' || true
  cmd git -C "$HOME/.hermes/hermes-agent" rev-parse HEAD
else
  printf 'no git checkout at ~/.hermes/hermes-agent\n'
fi

section "systemd user units"
cmd systemctl --user list-unit-files --type=service --type=timer --no-pager

section "apt packages"
if command -v dpkg-query >/dev/null 2>&1; then
  dpkg-query -W -f='${binary:Package}\t${Version}\n' | sort
else
  printf 'dpkg-query unavailable\n'
fi
