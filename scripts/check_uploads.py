#!/usr/bin/env python3
"""Check that every ratings.audio_file in a database resolves to a file.

Usage: check_uploads.py <db_file> [data_dir]

audio_file is stored relative to the app's data dir (``uploads/<name>``), so
each value is resolved against data_dir: by default the directory holding the
DB, which is ./data on the server. Prints every rating whose file is missing.

Exit codes: 0 all files present, 1 some missing, 2 the DB could not be read.
Uses only the standard library: it runs on the host, outside the app image.
"""

import sqlite3
import sys
from pathlib import Path


def missing_audio_files(db_file: Path, data_dir: Path) -> tuple[int, list[tuple]]:
    """Return (number of ratings with an audio_file, rows whose file is missing).

    Each missing row is (reviewer, language, phrase, audio_file).
    """
    # Never modify the DB or leave files next to it. The app uses WAL mode: with
    # no -wal file nothing is pending and nobody has the DB open, so read it as
    # immutable (a plain mode=ro open would still create -wal/-shm sidecars).
    # Otherwise the app is running and mode=ro reads through its WAL.
    has_wal = Path(f"{db_file}-wal").exists()
    flags = "mode=ro" if has_wal else "immutable=1"
    con = sqlite3.connect(f"{db_file.resolve().as_uri()}?{flags}", uri=True)
    try:
        has_ratings = con.execute(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'ratings'"
        ).fetchone()
        if not has_ratings:
            return 0, []
        rows = con.execute(
            "SELECT reviewer, language, phrase, audio_file FROM ratings "
            "WHERE audio_file IS NOT NULL AND audio_file != '' "
            "ORDER BY timestamp"
        ).fetchall()
    finally:
        con.close()
    missing = [row for row in rows if not (data_dir / row[3]).is_file()]
    return len(rows), missing


def main(argv: list[str]) -> int:
    if len(argv) not in (2, 3):
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    db_file = Path(argv[1])
    data_dir = Path(argv[2]) if len(argv) == 3 else db_file.parent
    if not db_file.is_file():
        print(f"ERROR: database not found: {db_file}", file=sys.stderr)
        return 2
    try:
        total, missing = missing_audio_files(db_file, data_dir)
    except sqlite3.Error as exc:
        print(f"ERROR: could not read {db_file}: {exc}", file=sys.stderr)
        return 2

    if not missing:
        print(f"OK: all {total} rating audio files found under {data_dir}")
        return 0
    print(
        f"MISSING: {len(missing)} of {total} rating audio files "
        f"not found under {data_dir}:"
    )
    for reviewer, language, phrase, audio_file in missing:
        print(
            f"  {audio_file}  "
            f"(reviewer={reviewer}, language={language}, phrase={phrase!r})"
        )
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
