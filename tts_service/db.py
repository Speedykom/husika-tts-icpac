"""Shared SQLite database for Husika TTS.

All persistent application state (users, ratings, logs) lives in a single SQLite
file so that backups, migrations, and inspection are trivial.

The module-level singleton `_db` is imported by the store modules. Override
the path via the `DB_PATH` environment variable before the process starts.
"""

import logging
import os
import sqlite3
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Iterator, Optional

logger = logging.getLogger(__name__)

# Default location: <project_root>/data/husika.db
_DEFAULT_DB = Path(__file__).resolve().parent.parent / "data" / "husika.db"

_USERS_TABLE = """\
CREATE TABLE IF NOT EXISTS users (
    username         TEXT PRIMARY KEY,
    hashed_password  TEXT NOT NULL,
    is_admin         INTEGER NOT NULL DEFAULT 0,
    created_at       TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))
);
"""

# Ratings are append-only history: every submission is a new row, so a reviewer
# can rate the same phrase multiple times without overwriting earlier reviews.
# The index speeds up the "latest review for this reviewer/language/phrase"
# lookup the UI uses to show the reviewer's previous rating as a read-only
# history line.
_RATINGS_TABLE = """\
CREATE TABLE IF NOT EXISTS ratings (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    reviewer    TEXT    NOT NULL COLLATE NOCASE,
    language    TEXT    NOT NULL COLLATE NOCASE,
    phrase      TEXT    NOT NULL,
    rating      INTEGER NOT NULL CHECK (rating BETWEEN 1 AND 5),
    comment     TEXT,
    timestamp   TEXT    NOT NULL,
    audio_file  TEXT
);

CREATE INDEX IF NOT EXISTS idx_ratings_lookup
    ON ratings (reviewer, language, phrase);
"""

_LOGS_TABLE = """\
CREATE TABLE IF NOT EXISTS logs (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    timestamp  TEXT NOT NULL,
    level      TEXT NOT NULL,
    logger     TEXT NOT NULL,
    event      TEXT,
    message    TEXT NOT NULL,
    fields     TEXT
);

CREATE INDEX IF NOT EXISTS idx_logs_timestamp ON logs (timestamp);
CREATE INDEX IF NOT EXISTS idx_logs_event ON logs (event);
"""

_SCHEMA = _USERS_TABLE + _RATINGS_TABLE + _LOGS_TABLE


def _resolve_db_path() -> Path:
    db_path = os.environ.get("DB_PATH")
    if db_path:
        return Path(db_path)
    return _DEFAULT_DB


class Database:
    """Thin wrapper around a SQLite file with a per-call connection factory."""

    def __init__(self, db_path: Optional[Path] = None) -> None:
        self._path = Path(db_path) if db_path else _resolve_db_path()
        self._path.parent.mkdir(parents=True, exist_ok=True)
        self._init_schema()

    def _init_schema(self) -> None:
        with self.connect() as conn:
            self._migrate_ratings(conn)
            conn.executescript(_SCHEMA)

    def _migrate_ratings(self, conn: sqlite3.Connection) -> None:
        """Rebuild a legacy ratings table (composite PK, no `id`) into the
        append-only history schema, preserving existing rows."""

        def _needs_migration() -> bool:
            cols = [r["name"] for r in conn.execute("PRAGMA table_info(ratings)")]
            return bool(cols) and "id" not in cols  # legacy table present

        if not _needs_migration():
            return  # fresh database or already migrated
        # Run the rebuild as one write transaction: executescript() otherwise
        # autocommits each statement, so a failure halfway would strand the
        # data in ratings_legacy with no retry on the next start. BEGIN
        # IMMEDIATE also serialises concurrent workers; re-check once we hold
        # the lock in case another process already migrated.
        conn.commit()
        conn.execute("BEGIN IMMEDIATE")
        try:
            if not _needs_migration():
                conn.execute("COMMIT")
                return
            logger.info("Migrating ratings table to append-only history schema")
            statements = [
                "ALTER TABLE ratings RENAME TO ratings_legacy",
                *(s for s in _RATINGS_TABLE.split(";") if s.strip()),
                # Oldest first, so id order (used for newest-first queries)
                # matches the original review timestamps.
                "INSERT INTO ratings "
                "(reviewer, language, phrase, rating, comment, timestamp, "
                "audio_file) "
                "SELECT reviewer, language, phrase, rating, comment, timestamp, "
                "audio_file FROM ratings_legacy ORDER BY timestamp",
                "DROP TABLE ratings_legacy",
            ]
            for statement in statements:
                conn.execute(statement)
            conn.execute("COMMIT")
        except Exception:
            conn.execute("ROLLBACK")
            raise

    def prune_logs(self, retention_days: int) -> int:
        """Delete `logs` rows older than ``retention_days`` and return the
        number removed.

        Keeps the shared database bounded so log volume doesn't grow forever.
        Timestamps are stored as ISO-8601 UTC strings, which sort
        lexicographically, so a string comparison on the indexed `timestamp`
        column is correct. A non-positive ``retention_days`` is a no-op.
        """
        if retention_days <= 0:
            return 0
        cutoff = (
            datetime.now(tz=timezone.utc) - timedelta(days=retention_days)
        ).isoformat()
        with self.connect() as conn:
            cursor = conn.execute("DELETE FROM logs WHERE timestamp < ?", (cutoff,))
            return cursor.rowcount

    @contextmanager
    def connect(self) -> Iterator[sqlite3.Connection]:
        conn = sqlite3.connect(self._path, detect_types=sqlite3.PARSE_DECLTYPES)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL;")
        conn.execute("PRAGMA foreign_keys=ON;")
        try:
            yield conn
            conn.commit()
        except Exception:
            conn.rollback()
            raise
        finally:
            conn.close()


# Module-level singleton
_db = Database(_resolve_db_path())
