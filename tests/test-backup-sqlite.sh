#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
WRITER_PID=""
LOCK_PID=""
cleanup() {
  if [[ -n "$WRITER_PID" ]]; then
    touch "$TMP_DIR/stop-writer" 2>/dev/null || true
    kill "$WRITER_PID" 2>/dev/null || true
    wait "$WRITER_PID" 2>/dev/null || true
  fi
  if [[ -n "$LOCK_PID" ]]; then
    touch "$TMP_DIR/stop-lock" 2>/dev/null || true
    kill "$LOCK_PID" 2>/dev/null || true
    wait "$LOCK_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

SOURCE_DB="$TMP_DIR/source.db"
DEST_DB="$TMP_DIR/destination.db"
READY="$TMP_DIR/writer-ready"

python3 - "$SOURCE_DB" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
con.execute("PRAGMA journal_mode=WAL")
con.execute("CREATE TABLE messages(id INTEGER PRIMARY KEY, content TEXT NOT NULL)")
con.executemany(
    "INSERT INTO messages(content) VALUES (?)",
    ((f"seed-{i}-" + "x" * 1024,) for i in range(1000)),
)
con.commit()
con.close()
PY

python3 - "$SOURCE_DB" "$READY" "$TMP_DIR/stop-writer" <<'PY' &
import pathlib
import sqlite3
import sys
import time

source, ready, stop = map(pathlib.Path, sys.argv[1:])
con = sqlite3.connect(source, timeout=1.0)
con.execute("PRAGMA busy_timeout=1000")
ready.touch()
i = 0
while not stop.exists():
    try:
        con.execute("INSERT INTO messages(content) VALUES (?)", (f"live-{i}-" + "y" * 512,))
        con.commit()
        i += 1
    except sqlite3.OperationalError:
        time.sleep(0.002)
con.close()
PY
WRITER_PID=$!
for _ in $(seq 1 100); do
  [[ -f "$READY" ]] && break
  sleep 0.01
done
[[ -f "$READY" ]]

python3 "$PROJECT_DIR/scripts/backup-sqlite.py" \
  --pages 8 --sleep 0.001 --timeout 30 \
  "$SOURCE_DB" "$DEST_DB"

[[ ! -e "$DEST_DB-wal" ]]
[[ ! -e "$DEST_DB-shm" ]]
[[ ! -e "$DEST_DB-journal" ]]

source_count="$(sqlite3 "$SOURCE_DB" 'SELECT count(*) FROM messages;')"
dest_count="$(sqlite3 "$DEST_DB" 'SELECT count(*) FROM messages;')"
(( source_count > 1000 ))
(( dest_count >= 1000 ))
(( dest_count <= source_count ))
[[ "$(sqlite3 "$DEST_DB" 'PRAGMA integrity_check;')" == "ok" ]]

touch "$TMP_DIR/stop-writer"
wait "$WRITER_PID"
WRITER_PID=""
source_count_after="$(sqlite3 "$SOURCE_DB" 'SELECT count(*) FROM messages;')"
(( source_count_after >= source_count ))
[[ "$(sqlite3 "$SOURCE_DB" 'PRAGMA integrity_check;')" == "ok" ]]

LOCK_DB="$TMP_DIR/locked.db"
LOCK_READY="$TMP_DIR/lock-ready"
LOCK_STOP="$TMP_DIR/stop-lock"
sqlite3 "$LOCK_DB" "CREATE TABLE messages(id INTEGER PRIMARY KEY, content TEXT); INSERT INTO messages(content) VALUES ('locked');"
python3 - "$LOCK_DB" "$LOCK_READY" "$LOCK_STOP" <<'PY' &
import pathlib
import sqlite3
import sys
import time

source, ready, stop = map(pathlib.Path, sys.argv[1:])
con = sqlite3.connect(source, timeout=1.0)
con.execute("BEGIN EXCLUSIVE")
ready.touch()
while not stop.exists():
    time.sleep(0.01)
con.rollback()
con.close()
PY
LOCK_PID=$!
for _ in $(seq 1 100); do
  [[ -f "$LOCK_READY" ]] && break
  sleep 0.01
done
[[ -f "$LOCK_READY" ]]

LOCK_TIMEOUT_DEST="$TMP_DIR/lock-timeout.db"
python3 - "$PROJECT_DIR" "$LOCK_DB" "$LOCK_TIMEOUT_DEST" <<'PY'
import subprocess
import sys
import time

project_dir, source, destination = sys.argv[1:]
started = time.monotonic()
result = subprocess.run(
    [
        sys.executable,
        f"{project_dir}/scripts/backup-sqlite.py",
        "--timeout",
        "0.15",
        "--busy-timeout",
        "5000",
        "--pages",
        "1",
        source,
        destination,
    ],
    stdout=subprocess.DEVNULL,
    stderr=subprocess.PIPE,
)
elapsed = time.monotonic() - started
if result.returncode == 0:
    raise SystemExit("backup helper ignored a lock timeout")
if elapsed >= 1.0:
    raise SystemExit(f"backup helper exceeded its wall-clock timeout: {elapsed:.3f}s")
PY
touch "$LOCK_STOP"
wait "$LOCK_PID"
LOCK_PID=""
[[ ! -e "$LOCK_TIMEOUT_DEST" ]]

TIMEOUT_DEST="$TMP_DIR/timed-out.db"
if python3 "$PROJECT_DIR/scripts/backup-sqlite.py" \
  --timeout 0 --pages 1 "$SOURCE_DB" "$TIMEOUT_DEST" >/dev/null 2>&1; then
  echo "backup helper ignored its timeout" >&2
  exit 1
fi
[[ ! -e "$TIMEOUT_DEST" ]]
if find "$TMP_DIR" -maxdepth 1 -name '.timed-out.db.partial-*' -print -quit | grep -q .; then
  echo "backup helper left a partial destination" >&2
  exit 1
fi
