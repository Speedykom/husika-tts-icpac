"""Synthesis of Turkana test sentences with trained checkpoints or the unchanged kdj
base (writes only /vol/out/<tag>/ on the volume `husika-tuv`).

Adapted from the synthesis part of languages/pokot/pipelines/tts_eval.py
(Speedykom/husika-tts-sandbox). Scoring is done separately with our own judge.

  modal run tuv_eval.py::run_synth --tag T1_s10000 --run-dir <runs folder> \\
      --ckpt checkpoint_10000.pth --variant clean --splits test
  modal run tuv_eval.py::run_synth --tag base_kdj --base kdj --variant clean \\
      --splits test
"""

import json
import os

import modal

HERE = os.path.dirname(os.path.abspath(__file__))
LANG_DIR = os.path.join(HERE, "..")  # ml/languages/turkana
REPO_ROOT = os.path.abspath(os.path.join(HERE, "..", "..", "..", ".."))
app = modal.App("husika-tuv-eval")
GPU = ["L4", "A10"]
DATA = "/vol"
vol = modal.Volume.from_name("husika-tuv", create_if_missing=True, version=2)
BASES = {"kdj": "tts_models/kdj/fairseq/vits"}

tts_image = (
    modal.Image.debian_slim(python_version="3.11")
    .apt_install("ffmpeg", "libsndfile1", "git", "build-essential")
    .uv_pip_install(
        "torch==2.7.1",
        "torchaudio==2.7.1",
        "coqui-tts==0.28.0",
        "six",
        "huggingface_hub==0.36.0",
        "soundfile==0.13.1",
        "numpy<2",
        "jiwer==4.0.0",
        "pyloudnorm==0.1.1",
        "librosa==0.11.0",
        "tensorboard",
    )
    .env(
        {
            "XDG_DATA_HOME": f"{DATA}/xdg",
            "HF_HOME": f"{DATA}/hf",
            "COQUI_TOS_AGREED": "1",
        }
    )
    .add_local_file(
        os.path.join(REPO_ROOT, "tts_service", "text", "turkana.py"),
        "/root/turkana_rules.py",
    )
    .add_local_file(os.path.join(HERE, "tuv_text.py"), "/root/tuv_text.py")
    .add_local_file(
        os.path.join(LANG_DIR, "base_vocabs.json"), "/root/base_vocabs.json"
    )
)


def rows_for(variant, split):
    out = []
    for line in open(f"{DATA}/prep/{variant}/{split}_meta.jsonl", encoding="utf-8"):
        r = json.loads(line)
        r["split"] = split
        r["ref"] = f"{DATA}/prep/{variant}/{r['wav']}"
        out.append(r)
    return out


# ------------------------------------------------------------------ synthesis
@app.function(image=tts_image, gpu=GPU, volumes={DATA: vol}, timeout=60 * 60)
def synth(
    tag: str,
    variant: str,
    splits: list,
    run_dir: str = "",
    ckpt: str = "",
    base: str = "",
    noise: float = 0.667,
    noise_dp: float = 0.8,
    fallback_speaker: str = "",
) -> str:
    """Either a trained checkpoint (run_dir + ckpt) or a zero-shot base voice
    (base='kdj'|'kpz')."""
    import sys
    from pathlib import Path

    import soundfile as sf
    import torch
    from torch import nn

    sys.path.insert(0, "/root")
    import tuv_text as pt

    vol.reload()
    multi, speakers = False, []
    if run_dir:
        from TTS.tts.configs.vits_config import VitsConfig
        from TTS.tts.models.vits import FairseqVocab, Vits
        from TTS.tts.utils.text.cleaners import basic_cleaners
        from TTS.tts.utils.text.tokenizer import TTSTokenizer

        rd = f"{DATA}/runs/{run_dir}"
        config = VitsConfig()
        config.load_json(f"{rd}/config.json")
        meta = json.load(open(f"{rd}/tuv_run.json"))
        model = Vits(config)
        model.disc = None  # the discriminator is not part of the weights we load
        vocab = FairseqVocab.init_from_vocab_file(
            Path(f"{rd}/mms_vocab.txt")
        )  # the EXTENDED vocabulary of this run
        model.text_encoder.emb = nn.Embedding(
            vocab.num_chars, config.model_args.hidden_channels
        )
        mms = json.load(open(f"{rd}/mms_config.json"))
        model.tokenizer = TTSTokenizer(
            use_phonemes=False,
            text_cleaner=basic_cleaners,
            characters=vocab,
            phonemizer=None,
            add_blank=bool(mms["data"].get("add_blank", True)),
            use_eos_bos=False,
        )
        state = torch.load(f"{rd}/{ckpt}", map_location="cpu", weights_only=False)[
            "model"
        ]
        model.load_state_dict(
            {k: v for k, v in state.items() if not k.startswith("disc.")}, strict=True
        )
        multi, speakers = config.model_args.use_speaker_embedding, meta["speakers"]

        def mapper(tokens):
            return tokens

    else:
        from TTS.api import TTS

        model = TTS(BASES[base]).synthesizer.tts_model
        # zero-shot: symbols the base cannot write are replaced by the letter their
        # embedding would start from

        def mapper(tokens):
            return "".join(
                pt.INIT_FROM[base].get(c, c) if c not in pt.BASE_VOCAB[base] else c
                for c in tokens
            )

    model.disc = None
    model = model.eval().cuda()
    model.inference_noise_scale, model.inference_noise_scale_dp, model.length_scale = (
        noise,
        noise_dp,
        1.0,
    )
    out_dir = f"{DATA}/out/{tag}"
    os.makedirs(out_dir, exist_ok=True)
    manifest = []
    for sp in splits:
        for r in rows_for(variant, sp):
            ids = model.tokenizer.text_to_ids(mapper(r["tokens"]))
            x = torch.LongTensor(ids).unsqueeze(0).cuda()
            aux = {"x_lengths": torch.LongTensor([x.shape[1]]).cuda()}
            voice = ""
            if multi:
                voice = (
                    r["speaker"]
                    if r["speaker"] in speakers
                    else (
                        fallback_speaker
                        if fallback_speaker in speakers
                        else speakers[0]
                    )
                )  # a voice the run does not have speaks as the fallback
                aux["speaker_ids"] = torch.LongTensor([speakers.index(voice)]).cuda()
            torch.manual_seed(1234)
            with torch.no_grad():
                wav = (
                    model.inference(x, aux_input=aux)["model_outputs"]
                    .squeeze()
                    .float()
                    .cpu()
                    .numpy()
                )
            path = f"{out_dir}/{sp}_{r['id']}.wav"
            sf.write(path, wav, 16000)
            manifest.append(
                {
                    **r,
                    "wav": path,
                    "ref_wav": r["ref"],
                    "synth_seconds": round(len(wav) / 16000, 2),
                    "voice": voice,
                }
            )
    json.dump(
        {
            "tag": tag,
            "run_dir": run_dir,
            "ckpt": ckpt,
            "base": base,
            "variant": variant,
            "splits": splits,
            "rows": manifest,
        },
        open(f"{out_dir}/manifest.json", "w"),
        ensure_ascii=False,
        indent=1,
    )
    vol.commit()
    return out_dir


@app.function(image=tts_image, volumes={DATA: vol}, timeout=10 * 60)
def groundtruth_manifest(variant: str, splits: list) -> str:
    vol.reload()
    out_dir = f"{DATA}/out/groundtruth_{variant}"
    os.makedirs(out_dir, exist_ok=True)
    rows = []
    for sp in splits:
        for r in rows_for(variant, sp):
            rows.append(
                {
                    **r,
                    "wav": r["ref"],
                    "ref_wav": r["ref"],
                    "synth_seconds": r["seconds"],
                }
            )
    json.dump(
        {
            "tag": f"groundtruth_{variant}",
            "variant": variant,
            "splits": splits,
            "rows": rows,
        },
        open(f"{out_dir}/manifest.json", "w"),
        ensure_ascii=False,
        indent=1,
    )
    vol.commit()
    return out_dir


@app.function(image=tts_image, volumes={DATA: vol}, timeout=10 * 60)
def copy_real(variant: str, split: str, tag: str) -> str:
    """Copy the real (prepared) test clips into out/<tag>/ so they can be fetched with
    `modal volume get` and scored like synthesized audio."""
    import shutil

    vol.reload()
    out_dir = f"{DATA}/out/{tag}"
    os.makedirs(out_dir, exist_ok=True)
    rows = rows_for(variant, split)
    for r in rows:
        shutil.copy2(r["ref"], f"{out_dir}/{os.path.basename(r['ref'])}")
    json.dump(
        {
            "tag": tag,
            "variant": variant,
            "splits": [split],
            "rows": [
                {
                    **r,
                    "wav": r["ref"],
                    "ref_wav": r["ref"],
                    "synth_seconds": r["seconds"],
                }
                for r in rows
            ],
        },
        open(f"{out_dir}/manifest.json", "w"),
        ensure_ascii=False,
        indent=1,
    )
    vol.commit()
    return out_dir


@app.local_entrypoint()
def real_copy(variant: str, split: str, tag: str):
    print(copy_real.remote(variant, split, tag))


@app.local_entrypoint()
def run_synth(
    tag: str,
    variant: str = "clean",
    splits: str = "test",
    run_dir: str = "",
    ckpt: str = "",
    base: str = "",
    fallback_speaker: str = "",
):
    print(
        synth.remote(
            tag,
            variant,
            splits.split(","),
            run_dir=run_dir,
            ckpt=ckpt,
            base=base,
            fallback_speaker=fallback_speaker,
        )
    )
