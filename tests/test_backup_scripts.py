"""Run the backup/restore end-to-end harness (tests/backup/run.sh) under pytest,
so `make test` covers scripts/backup.sh and scripts/restore.sh, including the
off-server copy and health pings with stubbed rclone and curl (HT-67, HT-80, HT-81)."""

import shutil
import subprocess
from pathlib import Path

import pytest

_HARNESS = Path(__file__).resolve().parent / "backup" / "run.sh"


@pytest.mark.skipif(
    not (shutil.which("bash") and shutil.which("rsync") and shutil.which("python3")),
    reason="needs bash, rsync and python3",
)
def test_backup_restore_harness():
    result = subprocess.run(
        ["bash", str(_HARNESS)], capture_output=True, text=True, timeout=300
    )
    assert result.returncode == 0, result.stdout + result.stderr
