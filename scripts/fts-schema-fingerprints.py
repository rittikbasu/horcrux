#!/usr/bin/env python3
"""Fingerprint approved FTS schema objects without changing a SQLite database."""

from __future__ import annotations

import argparse
import hashlib
import sqlite3
import sys
from pathlib import Path
from urllib.parse import quote


OBJECT_NAMES = {
    "table": ("messages_fts", "messages_fts_trigram"),
    "view": ("messages_fts_trigram_src",),
    "trigger": (
        "messages_fts_delete",
        "messages_fts_insert",
        "messages_fts_trigram_delete",
        "messages_fts_trigram_insert",
        "messages_fts_trigram_update",
        "messages_fts_update",
    ),
}


def _tokenize_sql(sql: str) -> list[str]:
    """Return a conservative SQL token stream for schema comparison."""
    tokens: list[str] = []
    index = 0
    multi_character_operators = (
        "->>",
        "::",
        "!=",
        "<=",
        ">=",
        "<>",
        "||",
        "<<",
        ">>",
        ":=",
        "->",
    )
    while index < len(sql):
        character = sql[index]
        if character.isspace():
            index += 1
            continue
        if sql.startswith("--", index):
            newline = sql.find("\n", index + 2)
            index = len(sql) if newline == -1 else newline + 1
            continue
        if sql.startswith("/*", index):
            end = sql.find("*/", index + 2)
            if end == -1:
                raise ValueError("unterminated SQL block comment")
            index = end + 2
            continue
        if character in "'\"`":
            quote = character
            start = index
            index += 1
            while index < len(sql):
                if sql[index] == quote:
                    if index + 1 < len(sql) and sql[index + 1] == quote:
                        index += 2
                        continue
                    index += 1
                    break
                index += 1
            else:
                raise ValueError("unterminated quoted SQL token")
            tokens.append(sql[start:index])
            continue
        if character == "[":
            start = index
            end = sql.find("]", index + 1)
            if end == -1:
                raise ValueError("unterminated bracket-quoted SQL token")
            index = end + 1
            tokens.append(sql[start:index])
            continue
        if character.isalpha() or character == "_" or ord(character) >= 128:
            start = index
            index += 1
            while index < len(sql):
                next_character = sql[index]
                if not (
                    next_character.isalnum()
                    or next_character in "_$"
                    or ord(next_character) >= 128
                ):
                    break
                index += 1
            tokens.append(sql[start:index].lower())
            continue
        if character.isdigit():
            start = index
            index += 1
            while index < len(sql) and (sql[index].isalnum() or sql[index] in "._"):
                index += 1
            tokens.append(sql[start:index].lower())
            continue
        operator = next(
            (candidate for candidate in multi_character_operators if sql.startswith(candidate, index)),
            None,
        )
        if operator is not None:
            tokens.append(operator)
            index += len(operator)
            continue
        tokens.append(character)
        index += 1
    return tokens


def canonical_sql(sql: str) -> str:
    """Serialize SQL tokens with separators so token boundaries cannot collide."""
    return " ".join(_tokenize_sql(sql))


def parser() -> argparse.ArgumentParser:
    result = argparse.ArgumentParser(description=__doc__)
    result.add_argument("database", type=Path)
    result.add_argument("--kind", choices=tuple(OBJECT_NAMES), required=True)
    return result


def main(argv: list[str] | None = None) -> int:
    args = parser().parse_args(argv)
    database = args.database.expanduser().resolve(strict=True)
    names = OBJECT_NAMES[args.kind]
    placeholders = ",".join("?" for _ in names)
    uri = f"file:{quote(str(database), safe='/')}?mode=ro"
    try:
        with sqlite3.connect(uri, uri=True) as connection:
            rows = connection.execute(
                "SELECT name, sql FROM sqlite_master "
                f"WHERE name IN ({placeholders}) ORDER BY name",
                names,
            ).fetchall()
    except sqlite3.Error as exc:
        print(f"fts-schema-fingerprints: {exc}", file=sys.stderr)
        return 1

    for name, sql in rows:
        if sql is None:
            print(f"fts-schema-fingerprints: object has no SQL: {name}", file=sys.stderr)
            return 1
        try:
            fingerprint = hashlib.sha3_256(canonical_sql(sql).encode()).hexdigest()
        except ValueError as exc:
            print(f"fts-schema-fingerprints: {exc}", file=sys.stderr)
            return 1
        print(f"{name}|{fingerprint}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
