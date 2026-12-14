"""Release step: from a training checkpoint to the files the serving engine loads.

Training leaves, per run, a folder on the volume with ``checkpoint_<N>.pth``
(generator, discriminator and optimiser state, about 1 GB), ``config.json``,
``mms_config.json``, ``mms_vocab.txt``, ``speakers.pth`` and ``tuv_run.json``.
The serving engines load a model repo with only:

    model.pth          generator weights, no ``disc.*`` keys: {"model": ..., "step": N}
    config.json
    mms_vocab.txt      the EXTENDED vocabulary (base symbols plus the new ones)
    mms_config.json
    speakers.pth       multi-speaker runs only
    <language>_run.json   the run's settings, plus the published step

This script builds that folder, and can upload it to a PRIVATE model repo.
Making a voice public is a separate decision (licence and speaker consent);
nothing here does it.

    python ml/common/release.py --run-dir <run folder> --step 10000 \\
        --language turkana --training-run T1_all --default-speaker T05 \\
        --out release/turkana-mms-vits-collected-v1
    python ml/common/release.py ... --upload speedykom-group/<repo>   # private

After a release: set the engine's model variable (for Turkana
``TURKANA_MODELS='{"tuv-col": {"repo": "speedykom-group/<repo>", "speaker":
"T05"}}'``) and add or update the language entry in ``languages/languages.yaml``.
"""

import argparse
import json
import shutil
import sys
from pathlib import Path

COPY_ALWAYS = ["config.json", "mms_config.json", "mms_vocab.txt"]
COPY_IF_PRESENT = ["speakers.pth"]


def strip_discriminator(state: dict) -> dict:
    """The generator-only state dict: everything except the ``disc.*`` weights."""
    return {k: v for k, v in state.items() if not k.startswith("disc.")}


def _torch_load(path):
    import torch

    return torch.load(path, map_location="cpu", weights_only=False)


def _torch_save(obj, path):
    import torch

    torch.save(obj, path)


def build_release(
    run_dir,
    step,
    out_dir,
    language,
    training_run,
    default_speaker=None,
    load=_torch_load,
    save=_torch_save,
):
    """Write the release folder and return its path.

    ``load`` and ``save`` default to torch; tests pass stand-ins.
    """
    run_dir, out_dir = Path(run_dir), Path(out_dir)
    ckpt = run_dir / f"checkpoint_{step}.pth"
    if not ckpt.exists():
        raise FileNotFoundError(
            f"{ckpt} not found; checkpoints present: "
            f"{sorted(p.name for p in run_dir.glob('checkpoint_*.pth'))}"
        )
    run_json = run_dir / "tuv_run.json"
    if not run_json.exists():
        run_json = run_dir / f"{language}_run.json"
    missing = [n for n in COPY_ALWAYS if not (run_dir / n).exists()]
    if missing or not run_json.exists():
        raise FileNotFoundError(f"run folder lacks {missing or [run_json.name]}")
    out_dir.mkdir(parents=True, exist_ok=True)

    state = load(ckpt)
    model = strip_discriminator(state["model"])
    if not model:
        raise ValueError(f"{ckpt.name} has no generator weights")
    save({"model": model, "step": state.get("step", step)}, out_dir / "model.pth")

    for name in COPY_ALWAYS + COPY_IF_PRESENT:
        if (run_dir / name).exists():
            shutil.copy(run_dir / name, out_dir / name)

    meta = json.loads(run_json.read_text(encoding="utf-8"))
    speakers = meta.get("speakers") or []
    if default_speaker is None and speakers:
        default_speaker = speakers[0]
    if default_speaker is not None and speakers and default_speaker not in speakers:
        raise ValueError(f"default speaker {default_speaker!r} not in {speakers}")
    meta.update(
        default_speaker=default_speaker,
        published_checkpoint_step=int(step),
        training_run=training_run,
    )
    (out_dir / f"{language}_run.json").write_text(
        json.dumps(meta, indent=1, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    return out_dir


def upload_private(folder, repo_id):
    """Upload the release folder to a model repo, creating it PRIVATE if new."""
    from huggingface_hub import HfApi

    api = HfApi()  # token from HF_TOKEN or `huggingface-cli login`
    api.create_repo(repo_id, repo_type="model", private=True, exist_ok=True)
    api.upload_folder(folder_path=str(folder), repo_id=repo_id, repo_type="model")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument(
        "--run-dir", required=True, help="run folder with checkpoint_<N>.pth"
    )
    ap.add_argument(
        "--step", required=True, type=int, help="checkpoint step to publish"
    )
    ap.add_argument("--language", required=True, help="engine name, e.g. turkana")
    ap.add_argument("--training-run", required=True, help="run name, e.g. T1_all")
    ap.add_argument("--default-speaker", help="default voice (multi-speaker runs)")
    ap.add_argument("--out", required=True, help="folder to write")
    ap.add_argument(
        "--upload", metavar="REPO_ID", help="then upload to this private repo"
    )
    a = ap.parse_args(argv)
    out = build_release(
        a.run_dir, a.step, a.out, a.language, a.training_run, a.default_speaker
    )
    print("wrote", out, sorted(p.name for p in out.iterdir()))
    if a.upload:
        upload_private(out, a.upload)
        print("uploaded (private) to", a.upload)


if __name__ == "__main__":
    sys.exit(main())
