"""Tests for scripts/check_uploads.py (HT-80): every ratings.audio_file in a
restored DB must resolve to a file under the data dir."""

import importlib.util
import sqlite3
from pathlib import Path

import pytest

_SCRIPT = Path(__file__).resolve().parent.parent / "scripts" / "check_uploads.py"
_spec = importlib.util.spec_from_file_location("check_uploads", _SCRIPT)
check_uploads = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(check_uploads)


def _make_db(path: Path, audio_files: list[str | None]) -> None:
    con = sqlite3.connect(path)
    con.execute("PRAGMA journal_mode=WAL")
    con.execute(
        "CREATE TABLE ratings (reviewer TEXT, language TEXT, phrase TEXT, "
        "rating INTEGER, comment TEXT, timestamp TEXT, audio_file TEXT)"
    )
    con.executemany(
        "INSERT INTO ratings VALUES ('ann', 'toq', ?, 5, '', ?, ?)",
        [(f"p{i}", f"t{i}", f) for i, f in enumerate(audio_files)],
    )
    con.commit()
    con.close()


@pytest.fixture
def data_dir(tmp_path: Path) -> Path:
    (tmp_path / "uploads").mkdir()
    (tmp_path / "uploads" / "audio_1.wav").write_bytes(b"RIFF")
    return tmp_path


def test_all_present(data_dir, capsys):
    db = data_dir / "husika.db"
    _make_db(db, ["uploads/audio_1.wav", None, ""])
    assert check_uploads.main(["check_uploads.py", str(db)]) == 0
    assert "OK: all 1 rating audio files" in capsys.readouterr().out


def test_reports_missing(data_dir, capsys):
    db = data_dir / "husika.db"
    _make_db(db, ["uploads/audio_1.wav", "uploads/gone.wav"])
    assert check_uploads.main(["check_uploads.py", str(db), str(data_dir)]) == 1
    out = capsys.readouterr().out
    assert "MISSING: 1 of 2" in out
    assert "uploads/gone.wav" in out
    assert "phrase='p1'" in out


def test_leaves_no_sidecars(data_dir):
    db = data_dir / "husika.db"
    _make_db(db, ["uploads/audio_1.wav"])
    check_uploads.main(["check_uploads.py", str(db)])
    assert not (data_dir / "husika.db-wal").exists()
    assert not (data_dir / "husika.db-shm").exists()


def test_db_without_ratings_table(tmp_path):
    db = tmp_path / "empty.db"
    sqlite3.connect(db).close()
    assert check_uploads.main(["check_uploads.py", str(db)]) == 0


def test_missing_db(tmp_path):
    assert check_uploads.main(["check_uploads.py", str(tmp_path / "nope.db")]) == 2


def test_leftover_wal_without_shm_creates_nothing(data_dir):
    # A -wal left by an unclean shutdown, with nothing holding the DB open.
    db = data_dir / "husika.db"
    _make_db(db, ["uploads/audio_1.wav"])
    con = sqlite3.connect(db)
    con.execute("PRAGMA wal_autocheckpoint=0")
    con.execute(
        "INSERT INTO ratings VALUES ('ann', 'toq', 'pw', 5, '', 'tw', 'uploads/wal.wav')"
    )
    con.commit()
    wal = (data_dir / "husika.db-wal").read_bytes()
    con.close()  # checkpoints and removes the -wal; put the copy back
    (data_dir / "husika.db-wal").write_bytes(wal)
    (data_dir / "husika.db-shm").unlink(missing_ok=True)

    total, missing = check_uploads.missing_audio_files(db, data_dir)
    assert not (data_dir / "husika.db-shm").exists()
    assert (total, len(missing)) == (2, 1)


@pytest.mark.parametrize("audio_file", ["/etc/hosts", "uploads/../husika.db"])
def test_paths_outside_uploads_count_as_missing(data_dir, audio_file):
    db = data_dir / "husika.db"
    _make_db(db, [audio_file])
    total, missing = check_uploads.missing_audio_files(db, data_dir)
    assert (total, len(missing)) == (1, 1)
