"""ml/common/release.py: checkpoint -> the files the serving engines load."""

import importlib.util
import json
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location(
    "release", ROOT / "ml" / "common" / "release.py"
)
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


def _run_folder(tmp_path, speakers=("T01", "T05")):
    run = tmp_path / "run"
    run.mkdir(parents=True)
    (run / "checkpoint_10000.pth").write_text("ckpt")
    for name in ("config.json", "mms_config.json", "mms_vocab.txt", "speakers.pth"):
        (run / name).write_text(name)
    (run / "tuv_run.json").write_text(
        json.dumps({"base": "kdj", "lr": 1e-4, "speakers": list(speakers)})
    )
    return run


def _fake_io():
    saved = {}

    def load(path):
        return {
            "step": 10000,
            "model": {"enc.w": 1, "dec.w": 2, "disc.w": 3, "disc.b": 4},
        }

    def save(obj, path):
        saved["obj"], saved["path"] = obj, Path(path)
        Path(path).write_text("model")

    return load, save, saved


def test_strip_discriminator_keeps_only_generator_weights():
    state = {"enc.w": 1, "disc.a": 2, "disc.b": 3, "dec.w": 4}
    assert release.strip_discriminator(state) == {"enc.w": 1, "dec.w": 4}


def test_release_folder_has_the_files_the_engine_loads(tmp_path):
    load, save, saved = _fake_io()
    out = release.build_release(
        _run_folder(tmp_path),
        10000,
        tmp_path / "out",
        "turkana",
        "T1_all",
        "T05",
        load=load,
        save=save,
    )
    assert {p.name for p in out.iterdir()} == {
        "model.pth",
        "config.json",
        "mms_config.json",
        "mms_vocab.txt",
        "speakers.pth",
        "turkana_run.json",
    }
    assert saved["obj"]["model"] == {"enc.w": 1, "dec.w": 2}
    assert saved["obj"]["step"] == 10000
    meta = json.loads((out / "turkana_run.json").read_text())
    assert meta["default_speaker"] == "T05"
    assert meta["published_checkpoint_step"] == 10000
    assert meta["training_run"] == "T1_all"
    assert meta["lr"] == 1e-4


def test_default_speaker_falls_back_to_the_first_and_is_validated(tmp_path):
    load, save, _ = _fake_io()
    out = release.build_release(
        _run_folder(tmp_path),
        10000,
        tmp_path / "a",
        "turkana",
        "T1_all",
        load=load,
        save=save,
    )
    assert (
        json.loads((out / "turkana_run.json").read_text())["default_speaker"] == "T01"
    )
    with pytest.raises(ValueError, match="not in"):
        release.build_release(
            _run_folder(tmp_path / "x"),
            10000,
            tmp_path / "b",
            "turkana",
            "T1_all",
            "T99",
            load=load,
            save=save,
        )


def test_missing_checkpoint_is_reported_with_the_ones_present(tmp_path):
    load, save, _ = _fake_io()
    with pytest.raises(FileNotFoundError, match="checkpoint_10000.pth"):
        release.build_release(
            _run_folder(tmp_path),
            5000,
            tmp_path / "o",
            "turkana",
            "T1_all",
            load=load,
            save=save,
        )
