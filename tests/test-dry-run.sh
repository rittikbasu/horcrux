#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

HOME_DIR="$TMP_DIR/home"
CACHE_DIR="$TMP_DIR/cache"
BIN_DIR="$TMP_DIR/bin"
MARKER="$TMP_DIR/unexpected-sqlite-call"
mkdir -p "$HOME_DIR/.hermes" "$BIN_DIR"
printf '#!/usr/bin/env bash\nprintf called > %q\nexit 99\n' "$MARKER" > "$BIN_DIR/sqlite3"
chmod 0755 "$BIN_DIR/sqlite3"

HOME="$HOME_DIR" \
HORCRUX_CACHE_DIR="$CACHE_DIR" \
PATH="$BIN_DIR:$PATH" \
  "$PROJECT_DIR/scripts/backup.sh" --dry-run > "$TMP_DIR/output"

[[ ! -e "$MARKER" ]]
[[ ! -e "$CACHE_DIR/stage" ]]
grep -F 'dry run complete; no sqlite staging or restic commands executed' "$TMP_DIR/output" >/dev/null
grep -Fx "$HOME_DIR/.hermes/state-snapshots" "$CACHE_DIR/runtime-excludes.txt" >/dev/null
