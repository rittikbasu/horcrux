#!/usr/bin/env python3
"""Create a bounded, verified SQLite snapshot without replacing the source."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import subprocess
from urllib.parse import quote
import sqlite3
import sys
import tempfile
import time
from typing import Optional


class BackupFailure(RuntimeError):
    """A source snapshot could not be completed safely."""


def _sidecars(path: Path) -> tuple[Path, ...]:
    return tuple(path.with_name(path.name + suffix) for suffix in ("-wal", "-shm", "-journal"))


def _remove_path(path: Path) -> None:
    try:
        path.unlink()
    except FileNotFoundError:
        pass


def _close(connection: Optional[sqlite3.Connection]) -> None:
    if connection is None:
        return
    try:
        connection.close()
    except sqlite3.Error:
        pass


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument(
        "--pages",
        type=int,
        default=int(os.environ.get("HORCRUX_SQLITE_BACKUP_PAGES", "256")),
        help="pages copied per incremental backup step",
    )
    parser.add_argument(
        "--sleep",
        type=float,
        default=float(os.environ.get("HORCRUX_SQLITE_BACKUP_SLEEP", "0.05")),
        help="seconds to sleep between busy backup steps",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=float(os.environ.get("HORCRUX_SQLITE_BACKUP_TIMEOUT", "1800")),
        help="maximum seconds allowed for the source snapshot",
    )
    parser.add_argument(
        "--busy-timeout",
        type=int,
        default=int(os.environ.get("HORCRUX_SQLITE_BUSY_TIMEOUT_MS", "5000")),
        help="SQLite busy timeout in milliseconds",
    )
    return parser


def _copy_database(
    source: Path,
    destination: Path,
    *,
    pages: int,
    sleep: float,
    timeout: float,
    busy_timeout_ms: int,
) -> None:
    source_connection: Optional[sqlite3.Connection] = None
    destination_connection: Optional[sqlite3.Connection] = None
    deadline = time.monotonic() + timeout

    try:
        source_uri = f"file:{quote(str(source), safe='/')}?mode=ro"
        source_connection = sqlite3.connect(
            source_uri,
            uri=True,
            timeout=busy_timeout_ms / 1000,
        )
        source_connection.execute(f"PRAGMA busy_timeout={busy_timeout_ms}")
        source_connection.execute("PRAGMA query_only=ON")

        destination_connection = sqlite3.connect(
            str(destination),
            timeout=busy_timeout_ms / 1000,
        )

        def progress(status: int, _remaining: int, _total: int) -> None:
            base_status = status & 0xFF
            if base_status == sqlite3.SQLITE_IOERR:
                raise BackupFailure("SQLite source backup returned SQLITE_IOERR")
            if time.monotonic() > deadline:
                raise BackupFailure("SQLite source backup exceeded its timeout")
            if base_status in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED):
                return

        source_connection.backup(
            destination_connection,
            pages=pages,
            progress=progress,
            sleep=sleep,
        )

        if time.monotonic() > deadline:
            raise BackupFailure("SQLite source backup exceeded its timeout")

        # The destination may inherit WAL mode from the source. Checkpoint it
        # and switch the detached copy to rollback journaling before publishing
        # the main file, so the snapshot never depends on destination sidecars.
        source_connection.close()
        source_connection = None
        checkpoint = destination_connection.execute(
            "PRAGMA wal_checkpoint(TRUNCATE)"
        ).fetchone()
        if checkpoint is None or len(checkpoint) != 3 or checkpoint[0] != 0:
            raise BackupFailure(f"destination WAL checkpoint failed: {checkpoint}")
        journal_mode = destination_connection.execute(
            "PRAGMA journal_mode=DELETE"
        ).fetchone()
        if journal_mode is None or str(journal_mode[0]).lower() != "delete":
            raise BackupFailure(f"destination journal mode was not DELETE: {journal_mode}")
        destination_connection.commit()
        destination_connection.close()
        destination_connection = None

        for sidecar in _sidecars(destination):
            _remove_path(sidecar)
    except (BackupFailure, OSError, sqlite3.Error) as exc:
        if isinstance(exc, BackupFailure):
            raise
        raise BackupFailure(f"SQLite source backup failed: {exc}") from exc
    finally:
        _close(destination_connection)
        _close(source_connection)


def backup_database(
    source: Path,
    destination: Path,
    *,
    pages: int,
    sleep: float,
    timeout: float,
    busy_timeout_ms: int,
) -> None:
    source = source.expanduser().resolve(strict=True)
    destination = destination.expanduser().resolve()
    destination.parent.mkdir(parents=True, exist_ok=True)

    if source == destination:
        raise BackupFailure("source and destination must differ")
    if destination.exists() or any(path.exists() for path in _sidecars(destination)):
        raise BackupFailure(f"destination already exists: {destination}")
    if pages < 1:
        raise BackupFailure("pages must be at least 1")
    if sleep < 0:
        raise BackupFailure("sleep must not be negative")
    if timeout < 0:
        raise BackupFailure("timeout must not be negative")
    if busy_timeout_ms < 0:
        raise BackupFailure("busy timeout must not be negative")

    temporary_path: Optional[Path] = None
    worker: Optional[subprocess.Popen[str]] = None
    try:
        fd, temporary_name = tempfile.mkstemp(
            prefix=f".{destination.name}.partial-",
            dir=destination.parent,
        )
        os.close(fd)
        temporary_path = Path(temporary_name)
        worker_command = [
            sys.executable,
            str(Path(__file__).resolve()),
            "--worker",
            str(source),
            str(temporary_path),
            "--pages",
            str(pages),
            "--sleep",
            str(sleep),
            "--timeout",
            str(timeout),
            "--busy-timeout",
            str(busy_timeout_ms),
        ]
        worker = subprocess.Popen(
            worker_command,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            _, worker_stderr = worker.communicate(timeout=timeout)
        except subprocess.TimeoutExpired as exc:
            worker.kill()
            _, worker_stderr = worker.communicate()
            detail = (worker_stderr or "").strip()
            if detail:
                raise BackupFailure(
                    f"SQLite source backup exceeded its timeout: {detail}"
                ) from exc
            raise BackupFailure("SQLite source backup exceeded its timeout") from exc
        if worker.returncode != 0:
            detail = (worker_stderr or "").strip()
            raise BackupFailure(detail or "SQLite source backup worker failed")
        if not temporary_path.is_file():
            raise BackupFailure("SQLite source backup worker produced no destination")

        for sidecar in _sidecars(temporary_path):
            _remove_path(sidecar)
        with temporary_path.open("rb") as staged_file:
            os.fsync(staged_file.fileno())
        os.replace(temporary_path, destination)
        temporary_path = None
        directory_fd = os.open(destination.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
        try:
            os.fsync(directory_fd)
        finally:
            os.close(directory_fd)
    except (BackupFailure, OSError, ValueError) as exc:
        if isinstance(exc, BackupFailure):
            raise
        raise BackupFailure(f"SQLite source backup failed: {exc}") from exc
    finally:
        if worker is not None and worker.poll() is None:
            worker.kill()
            worker.wait()
        if temporary_path is not None:
            _remove_path(temporary_path)
            for sidecar in _sidecars(temporary_path):
                _remove_path(sidecar)


def _worker_main(argv: list[str]) -> int:
    args = _parser().parse_args(argv)
    try:
        _copy_database(
            args.source,
            args.destination,
            pages=args.pages,
            sleep=args.sleep,
            timeout=args.timeout,
            busy_timeout_ms=args.busy_timeout,
        )
    except (BackupFailure, OSError, ValueError) as exc:
        print(f"backup-sqlite: {exc}", file=sys.stderr)
        return 1
    return 0


def main(argv: Optional[list[str]] = None) -> int:
    arguments = list(sys.argv[1:] if argv is None else argv)
    if arguments and arguments[0] == "--worker":
        return _worker_main(arguments[1:])
    args = _parser().parse_args(arguments)
    try:
        backup_database(
            args.source,
            args.destination,
            pages=args.pages,
            sleep=args.sleep,
            timeout=args.timeout,
            busy_timeout_ms=args.busy_timeout,
        )
    except (BackupFailure, OSError, ValueError) as exc:
        print(f"backup-sqlite: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
