"""Turkana TTS pipeline on Modal (24 GB L4/A10): data pull, preparation, fine-tuning
from the MMS kdj voice (Turkana has no MMS voice of its own).

Adapted from the Pokot pipeline in Speedykom/husika-tts-sandbox
(languages/pokot/pipelines/pipeline.py). Differences:
  * new volume `husika-tuv` and new app `husika-tuv-pipeline`; nothing else is touched
  * data comes from the private Hub dataset
    speedykom-group/turkana-speech-dataset-20261109 (secret `hf-husika`, read access
    only)
  * text goes through tuv_text.to_tokens (ng->ŋ, ch->c, th->θ, sh->ʃ; punctuation
    removed; new letters added; sentences with digits and the clips
    marked check_by_ear are left out of training)
  * checkpoints stay on the volume; fetch them with `modal volume get`, nothing is
    pushed to the Hub from Modal

  modal run tuv_pipeline.py::data       # pull the dataset into /vol/raw (CPU)
  modal run tuv_pipeline.py::bases      # download MMS kdj into /vol/xdg (CPU)
  modal run tuv_pipeline.py::prep_all   # write /vol/prep/<variant>/ (CPU)
  modal run tuv_pipeline.py::dry        # CPU wiring check, no training
  modal run tuv_pipeline.py::smoke      # 2 epochs on the GPU, memory and step time
  modal run --detach tuv_pipeline.py::fit --run T1_all --base kdj --variant all \\
      --lr 1e-4 --epochs 130 --multi
  modal run --detach tuv_pipeline.py::fit --run T1_all ... --resume
      # continue an interrupted run; without --resume, a run folder that already
      # has checkpoints is an error
"""

import os

import modal

HERE = os.path.dirname(os.path.abspath(__file__))
LANG_DIR = os.path.join(HERE, "..")  # ml/languages/turkana
REPO_ROOT = os.path.abspath(os.path.join(HERE, "..", "..", "..", ".."))
app = modal.App("husika-tuv-pipeline")
GPU = ["L4", "A10"]  # both 24 GB
DATA = "/vol"

image = (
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
        "pyarrow==17.0.0",
    )
    .env(
        {
            "XDG_DATA_HOME": f"{DATA}/xdg",
            "HF_HOME": f"{DATA}/hf",
            "COQUI_TOS_AGREED": "1",
            "HF_HUB_DISABLE_XET": "1",
        }
    )
    .add_local_file(
        os.path.join(REPO_ROOT, "tts_service", "text", "turkana.py"),
        "/root/turkana_rules.py",
    )  # the text rules, shared with serving
    .add_local_file(os.path.join(HERE, "tuv_text.py"), "/root/tuv_text.py")
    .add_local_file(
        os.path.join(LANG_DIR, "base_vocabs.json"), "/root/base_vocabs.json"
    )
    .add_local_file(os.path.abspath(__file__), "/root/pipeline.py")
)
vol = modal.Volume.from_name("husika-tuv", create_if_missing=True, version=2)
RAW = f"{DATA}/raw"
BASES = {"kdj": "tts_models/kdj/fairseq/vits"}
REPO = "speedykom-group/turkana-speech-dataset-20261109"
# Pinned revisions, the same as `dataset` and `open_dataset` in config.yaml.
REVISION = "fc0e1f43b1509f9eed0b4837c14edabc7cd31166"
SECRET = modal.Secret.from_name("hf-husika")


def base_dir(base):
    return f"{DATA}/xdg/tts/tts_models--{base}--fairseq--vits"


# ------------------------------------------------------------------ MMS bases
@app.function(image=image, volumes={DATA: vol}, timeout=30 * 60, cpu=4, memory=16384)
def get_bases() -> dict:
    import glob

    from TTS.api import TTS

    out = {}
    for b, name in BASES.items():
        TTS(name)  # downloads into $XDG_DATA_HOME/tts/...
        d = base_dir(b)
        out[b] = {
            os.path.basename(f): round(os.path.getsize(f) / 2**20, 1)
            for f in glob.glob(f"{d}/*")
        }
    vol.commit()
    return out


@app.local_entrypoint()
def bases():
    print(get_bases.remote())


# ------------------------------------------------------------------ data from the Hub
@app.function(
    image=image,
    volumes={DATA: vol},
    secrets=[SECRET],
    timeout=60 * 60,
    cpu=2,
    memory=8192,
)
def get_data() -> dict:
    import time

    from huggingface_hub import snapshot_download

    want = {"train": 1320, "validation": 100, "test": 100}

    def have():
        return {
            sp: len([f for f in os.listdir(f"{RAW}/data/{sp}") if f.endswith(".flac")])
            if os.path.isdir(f"{RAW}/data/{sp}")
            else 0
            for sp in want
        }

    for attempt in range(
        10
    ):  # the Hub allows 1000 requests per 5 minutes: few workers, wait and resume
        try:
            snapshot_download(
                repo_id=REPO,
                revision=REVISION,
                repo_type="dataset",
                local_dir=RAW,
                token=os.environ["HF_TOKEN"],
                max_workers=2,
            )
        except Exception as e:
            print("attempt", attempt, "error:", str(e)[:120])
        vol.commit()
        got = have()
        print("attempt", attempt, "have", got)
        if got == want and all(
            os.path.exists(f"{RAW}/data/{sp}/metadata.jsonl") for sp in want
        ):
            break
        time.sleep(330)
    assert have() == want, ("incomplete download", have())
    return {
        sp: len(os.listdir(f"{RAW}/data/{sp}"))
        for sp in ("train", "validation", "test")
    }


@app.local_entrypoint()
def data():
    print(get_data.remote())


# ------------------------------------------------------------------ preparation
@app.function(image=image, volumes={DATA: vol}, timeout=45 * 60, cpu=4, memory=8192)
def prep(variant: str, speakers: list):
    """Trim silences gently, normalise loudness to -23 LUFS, write 16-bit WAVs and the
    lists for one variant."""
    import json
    import sys

    sys.path.insert(0, "/root")
    import librosa
    import numpy as np
    import pyloudnorm as pyln
    import soundfile as sf
    import tuv_text as pt

    vol.reload()
    out = f"{DATA}/prep/{variant}"
    os.makedirs(f"{out}/wavs", exist_ok=True)
    meta = {}
    for sp in ("train", "validation", "test"):
        for line in open(f"{RAW}/data/{sp}/metadata.jsonl", encoding="utf-8"):
            r = json.loads(line)
            meta[f"{sp}/{r['file_name']}"] = r
    stats, dropped = {}, {"digits": 0, "check_by_ear": 0, "other_speaker": 0}
    for sp in ("train", "validation", "test"):
        lines, rows = [], []
        for f in sorted(k for k in meta if k.startswith(sp + "/")):
            r = meta[f]
            if speakers and r["speaker"] not in speakers:
                dropped["other_speaker"] += 1
                continue
            if pt.has_digit(r["text"]):
                dropped["digits"] += 1
                continue
            if r.get("check_by_ear"):
                dropped["check_by_ear"] += 1
                continue
            x, sr = sf.read(
                f"{RAW}/data/{f.split('/')[0]}/{f.split('/')[1]}", dtype="float32"
            )
            xt, _ = librosa.effects.trim(
                x, top_db=45
            )  # gentle: keeps whispered word endings
            xt = np.concatenate(
                [
                    np.zeros(int(0.15 * sr), np.float32),
                    xt,
                    np.zeros(int(0.15 * sr), np.float32),
                ]
            )
            xt = pyln.normalize.loudness(
                xt, pyln.Meter(sr).integrated_loudness(xt), -23.0
            )
            pk = np.abs(xt).max()
            if pk > 0.95:
                xt = xt * (0.95 / pk)
            wid = f"{sp}_{r['file_name'][:-5]}"
            sf.write(f"{out}/wavs/{wid}.wav", xt, sr, subtype="PCM_16")
            tokens = pt.to_tokens(r["text"])
            lines.append(f"{wid}|{tokens}|{r['speaker']}")
            rows.append(
                {
                    "id": wid,
                    "text": r["text"],
                    "tokens": tokens,
                    "speaker": r["speaker"],
                    "sentence_no": r["sentence_id"],
                    "seconds": r["duration"],
                    "wav": f"wavs/{wid}.wav",
                }
            )
        open(f"{out}/{sp}.txt", "w", encoding="utf-8").write("\n".join(lines) + "\n")
        with open(f"{out}/{sp}_meta.jsonl", "w", encoding="utf-8") as fh:
            for x in rows:
                fh.write(json.dumps(x, ensure_ascii=False) + "\n")
        stats[sp] = {
            "clips": len(rows),
            "hours": round(sum(x["seconds"] for x in rows) / 3600, 3),
        }
    vol.commit()
    return {"variant": variant, "dropped": dropped, **stats}


# Speakers left out of the `clean` variant: their median dynamic range (p95 - p10 of
# frame energy) is about 30 dB against 35 to 49 dB for the others.
# Derived by ml/notebooks/turkana/01_data.ipynb (step 3); this list must equal
# `exclude_speakers` in ml/languages/turkana/config.yaml, and the notebook asserts it.
NOISY = ["T01", "T07", "T09", "T11"]


@app.local_entrypoint()
def prep_all():
    """variants: all (14 speakers) and clean (10 speakers)."""
    keep = [f"T{i:02d}" for i in range(1, 15) if f"T{i:02d}" not in NOISY]
    for r in prep.starmap([("all", []), ("clean", keep)]):
        print(r)


# ---- benchmark: open data (a) and combined (c)
# (b) is the collected-data run T1_all (variant `all`). Same recipe for all three; only
# the data changes.
#   modal run tuv_pipeline.py::open_data      # pull
# speedykom-group/turkana-speech-dataset-v2 (config clean) into /vol/open_raw
#   modal run tuv_pipeline.py::prep_bench     # write /vol/prep/open (a) and
# /vol/prep/comb (c)
OPEN_REPO = "speedykom-group/turkana-speech-dataset-v2"
OPEN_REVISION = "c385ddb62ac59cebb0d29ecc992e2ba386782986"
OPEN = f"{DATA}/open_raw"


@app.function(
    image=image,
    volumes={DATA: vol},
    secrets=[SECRET],
    timeout=60 * 60,
    cpu=2,
    memory=8192,
)
def get_open() -> dict:
    import time

    from huggingface_hub import snapshot_download

    want = {
        "train": 1,
        "validation": 1,
        "test": 1,
    }  # one parquet file per split in config `clean`

    def have():
        return {
            sp: len(
                [
                    f
                    for f in os.listdir(f"{OPEN}/clean")
                    if f.startswith(sp + "-") and f.endswith(".parquet")
                ]
            )
            if os.path.isdir(f"{OPEN}/clean")
            else 0
            for sp in want
        }

    for attempt in range(8):
        try:
            snapshot_download(
                repo_id=OPEN_REPO,
                revision=OPEN_REVISION,
                repo_type="dataset",
                local_dir=OPEN,
                allow_patterns=["clean/*"],
                token=os.environ["HF_TOKEN"],
                max_workers=2,
            )
        except Exception as e:
            print("attempt", attempt, "error:", str(e)[:120])
        vol.commit()
        if have() == want:
            break
        time.sleep(120)
    assert have() == want, ("incomplete download", have())
    return {
        f: round(os.path.getsize(f"{OPEN}/clean/{f}") / 2**20, 1)
        for f in sorted(os.listdir(f"{OPEN}/clean"))
    }


@app.local_entrypoint()
def open_data():
    print(get_open.remote())


@app.function(image=image, volumes={DATA: vol}, timeout=90 * 60, cpu=4, memory=16384)
def prep_bench(val_n: int = 100, test_n: int = 150, seed: int = 1234):
    """(a) open: v2 `clean`, one pseudo speaker GRN, validation sample of val_n, test
    sample of test_n.
    (c) comb: collected (prep/all) + open, test = collected test + open test sample.
    Wavs are copied so each variant is self-contained."""
    import glob
    import io
    import json
    import random
    import shutil
    import sys

    sys.path.insert(0, "/root")
    import librosa
    import numpy as np
    import pyarrow.parquet as pq
    import pyloudnorm as pyln
    import soundfile as sf
    import tuv_text as pt

    vol.reload()
    for v in ("open", "comb"):
        os.makedirs(f"{DATA}/prep/{v}/wavs", exist_ok=True)
    rnd = random.Random(seed)
    dropped = {"digits": 0, "no_text": 0}
    op = {}  # open rows per split, after filtering and sampling
    for sp in ("train", "validation", "test"):
        rows = []
        for f in sorted(glob.glob(f"{OPEN}/clean/{sp}-*.parquet")):
            rows += pq.read_table(f).to_pylist()
        rows.sort(key=lambda r: r["uid"])
        keep = []
        for r in rows:
            if not r["text"] or not r["text"].strip():
                dropped["no_text"] += 1
                continue
            if pt.has_digit(r["text"]):
                dropped["digits"] += 1
                continue
            keep.append(r)
        if sp == "validation":
            keep = rnd.sample(keep, min(val_n, len(keep)))
        if sp == "test":
            keep = rnd.sample(keep, min(test_n, len(keep)))
        op[sp] = sorted(keep, key=lambda r: r["uid"])
    stats = {}
    open_lines, open_meta = {}, {}
    for sp in ("train", "validation", "test"):
        lines, meta = [], []
        for r in op[sp]:
            x, sr = sf.read(io.BytesIO(r["audio"]["bytes"]), dtype="float32")
            if x.ndim > 1:
                x = x.mean(axis=1)
            assert sr == 16000, sr
            xt, _ = librosa.effects.trim(
                x, top_db=45
            )  # the same gentle processing as the collected clips
            xt = np.concatenate(
                [
                    np.zeros(int(0.15 * sr), np.float32),
                    xt,
                    np.zeros(int(0.15 * sr), np.float32),
                ]
            )
            xt = pyln.normalize.loudness(
                xt, pyln.Meter(sr).integrated_loudness(xt), -23.0
            )
            pk = np.abs(xt).max()
            if pk > 0.95:
                xt = xt * (0.95 / pk)
            wid = f"open_{sp}_{r['uid']}"
            sf.write(f"{DATA}/prep/open/wavs/{wid}.wav", xt, sr, subtype="PCM_16")
            tokens = pt.to_tokens(r["text"])
            lines.append(f"{wid}|{tokens}|GRN")
            meta.append(
                {
                    "id": wid,
                    "text": r["text"],
                    "tokens": tokens,
                    "speaker": "GRN",
                    "sentence_no": r["uid"],
                    "seconds": round(float(r["dur"]), 3),
                    "wav": f"wavs/{wid}.wav",
                }
            )
        open_lines[sp], open_meta[sp] = lines, meta
        open(f"{DATA}/prep/open/{sp}.txt", "w", encoding="utf-8").write(
            "\n".join(lines) + "\n"
        )
        with open(f"{DATA}/prep/open/{sp}_meta.jsonl", "w", encoding="utf-8") as fh:
            for m in meta:
                fh.write(json.dumps(m, ensure_ascii=False) + "\n")
        stats[f"open_{sp}"] = {
            "clips": len(meta),
            "hours": round(sum(m["seconds"] for m in meta) / 3600, 3),
        }
    # combined
    for sp in ("train", "validation", "test"):
        col_lines = [
            line.rstrip("\n")
            for line in open(f"{DATA}/prep/all/{sp}.txt", encoding="utf-8")
            if line.strip()
        ]
        col_meta = [
            json.loads(line)
            for line in open(f"{DATA}/prep/all/{sp}_meta.jsonl", encoding="utf-8")
        ]
        for m in col_meta:
            shutil.copy2(f"{DATA}/prep/all/{m['wav']}", f"{DATA}/prep/comb/{m['wav']}")
        for m in open_meta[sp]:
            shutil.copy2(f"{DATA}/prep/open/{m['wav']}", f"{DATA}/prep/comb/{m['wav']}")
        lines = col_lines + open_lines[sp]
        meta = col_meta + open_meta[sp]
        open(f"{DATA}/prep/comb/{sp}.txt", "w", encoding="utf-8").write(
            "\n".join(lines) + "\n"
        )
        with open(f"{DATA}/prep/comb/{sp}_meta.jsonl", "w", encoding="utf-8") as fh:
            for m in meta:
                fh.write(json.dumps(m, ensure_ascii=False) + "\n")
        stats[f"comb_{sp}"] = {
            "clips": len(meta),
            "hours": round(sum(m["seconds"] for m in meta) / 3600, 3),
        }
    vol.commit()
    return {"dropped_open": dropped, **stats}


@app.local_entrypoint()
def prep_bench_all():
    print(prep_bench.remote())


# ---------------------------------------------- model construction and training
def _register():
    from TTS.tts.datasets import register_formatter

    def tuv_fmt(root_path, meta_file, **kwargs):
        items = []
        for line in open(os.path.join(root_path, meta_file), encoding="utf-8"):
            if not line.strip():
                continue
            wid, text, spk = line.rstrip("\n").split("|")
            items.append(
                {
                    "text": text,
                    "audio_file": os.path.join(root_path, "wavs", wid + ".wav"),
                    "speaker_name": spk,
                    "root_path": root_path,
                }
            )
        return items

    register_formatter("tuv_fmt", tuv_fmt)


def build(
    run,
    base,
    variant,
    lr,
    epochs,
    bs,
    multi,
    dry=False,
    smoke=False,
    save_step=1000,
    resume=False,
):
    import glob
    import json
    import shutil
    import sys
    from pathlib import Path

    import torch
    from torch import nn

    sys.path.insert(0, "/root")
    import tuv_text as pt
    from trainer import Trainer, TrainerArgs
    from TTS.config.shared_configs import BaseAudioConfig
    from TTS.tts.configs.shared_configs import BaseDatasetConfig, CharactersConfig
    from TTS.tts.configs.vits_config import VitsArgs, VitsConfig
    from TTS.tts.datasets import load_tts_samples
    from TTS.tts.layers.vits.discriminator import VitsDiscriminator
    from TTS.tts.models.vits import FairseqVocab, Vits
    from TTS.tts.utils.speakers import SpeakerManager
    from TTS.tts.utils.text.cleaners import basic_cleaners
    from TTS.tts.utils.text.tokenizer import TTSTokenizer
    from TTS.utils.audio import AudioProcessor

    _register()
    vol.reload()
    prep_dir, out_dir = f"{DATA}/prep/{variant}", f"{DATA}/runs"
    bdir = base_dir(base)
    ckpt = sorted(glob.glob(f"{bdir}/G_*.pth"))[-1]
    mms = json.load(open(f"{bdir}/config.json"))
    base_lines = [
        line.replace("\n", "") for line in open(f"{bdir}/vocab.txt", encoding="utf-8")
    ]
    d = mms["data"]
    print(
        "base:",
        base,
        "| ckpt:",
        os.path.basename(ckpt),
        "| sr",
        d["sampling_rate"],
        "| vocab lines:",
        len(base_lines),
    )

    token_dirs = [prep_dir] + (
        [f"{DATA}/prep/all"] if variant in ("open", "comb") else []
    )  # benchmark runs share the vocabulary of the collected run (T1_all)
    all_tokens = "".join(
        line.split("|")[1]
        for pd_ in token_dirs
        for sp in ("train", "validation", "test")
        for line in open(f"{pd_}/{sp}.txt", encoding="utf-8")
        if line.strip()
    )
    extra = pt.extra_symbols(base, all_tokens)
    ext_lines = base_lines + extra
    print("new symbols:", extra, "| extended vocab size:", len(ext_lines))
    audio = BaseAudioConfig(
        sample_rate=d["sampling_rate"],
        fft_size=d["filter_length"],
        hop_length=d["hop_length"],
        win_length=d["win_length"],
        num_mels=d["n_mel_channels"],
        mel_fmin=d["mel_fmin"],
        mel_fmax=d["mel_fmax"],
        do_trim_silence=False,
        resample=False,
    )
    ds = BaseDatasetConfig(
        formatter="tuv_fmt",
        dataset_name="tuv",
        path=prep_dir,
        meta_file_train="train.txt",
        meta_file_val="validation.txt",
        language="tuv",
    )
    margs = VitsArgs(use_speaker_embedding=multi, init_discriminator=True)
    first_spk = [
        line.split("|")[2].strip()
        for line in open(f"{prep_dir}/train.txt", encoding="utf-8")
        if line.strip()
    ][0]
    vtxt = [
        line.split("|")[1]
        for line in open(f"{prep_dir}/validation.txt", encoding="utf-8")
    ][:2]
    chars = "".join(c for c in ext_lines if len(c) == 1 and c != " ")
    add_blank = bool(d.get("add_blank", True))
    config = VitsConfig(
        run_name=run,
        output_path=out_dir,
        audio=audio,
        model_args=margs,
        batch_size=bs,
        eval_batch_size=4,
        num_loader_workers=4,
        num_eval_loader_workers=2,
        epochs=epochs,
        lr_gen=lr,
        lr_disc=lr,
        mixed_precision=False,
        run_eval=True,
        test_delay_epochs=-1,
        print_step=25,
        plot_step=100,
        log_model_step=save_step,
        save_step=save_step,
        save_n_checkpoints=12,
        save_best_after=10**9,
        text_cleaner="basic_cleaners",
        use_phonemes=False,
        compute_input_seq_cache=False,
        characters=CharactersConfig(
            characters=chars,
            punctuations=" ",
            pad="<PAD>",
            eos=None,
            bos=None,
            blank="<BLNK>",
            characters_class="TTS.tts.utils.text.characters.Graphemes",
            is_unique=True,
            is_sorted=True,
        ),
        add_blank=add_blank,
        datasets=[ds],
        test_sentences=[[t] if not multi else [t, first_spk, None, None] for t in vtxt],
        min_text_len=1,
        max_text_len=800,
        min_audio_len=1,
        max_audio_len=30 * d["sampling_rate"],
        start_by_longest=True,
    )
    train, evals = load_tts_samples(config, eval_split=True)
    print(
        "train/eval samples:",
        len(train),
        len(evals),
        "| steps/epoch ~",
        -(-len(train) // bs),
    )

    ap = AudioProcessor(config.audio)
    tokenizer, config = TTSTokenizer.init_from_config(config)
    sm = SpeakerManager()
    if multi:
        sm.set_ids_from_data(train + evals, parse_key="speaker_name")
        config.model_args.num_speakers = sm.num_speakers
    model = Vits(config, ap, tokenizer, sm if multi else None)
    model.load_fairseq_checkpoint(config, Path(ckpt), strict=not multi)

    # ---- extend the letter embedding: copy the base rows, initialise each new symbol
    # from a similar base letter
    old = model.text_encoder.emb.weight.data.clone()
    assert old.shape[0] == len(base_lines), (old.shape, len(base_lines))
    new = nn.Embedding(len(ext_lines), old.shape[1])
    with torch.no_grad():
        new.weight[: old.shape[0]] = old
        std = float(old.std())
        for k, sym in enumerate(extra):
            src = base_lines.index(pt.INIT_FROM[base][sym])
            new.weight[old.shape[0] + k] = old[src] + 0.05 * std * torch.randn(
                old.shape[1]
            )
    model.text_encoder.emb = new
    config.model_args.num_chars = len(ext_lines)
    os.makedirs(f"{out_dir}/_vocab", exist_ok=True)
    vpath = Path(f"{out_dir}/_vocab/{run}_vocab.txt")
    vpath.write_text("\n".join(ext_lines) + "\n", encoding="utf-8")
    ext_vocab = FairseqVocab.init_from_vocab_file(vpath)
    model.tokenizer = TTSTokenizer(
        use_phonemes=False,
        text_cleaner=basic_cleaners,
        characters=ext_vocab,
        phonemizer=None,
        add_blank=add_blank,
        use_eos_bos=False,
    )
    model.disc = VitsDiscriminator(
        periods=config.model_args.periods_multi_period_discriminator,
        use_spectral_norm=config.model_args.use_spectral_norm_disriminator,
    )
    n = sum(p.numel() for p in model.parameters() if p.requires_grad)
    print(
        "trainable params:",
        n,
        "| embedding:",
        tuple(model.text_encoder.emb.weight.shape),
    )

    # ---- checks that must hold before spending GPU time
    sample = train[0]["text"]
    ids = model.tokenizer.text_to_ids(sample)
    back = (
        "".join(ext_vocab._id_to_char[i] for i in ids[1::2])
        if add_blank
        else "".join(ext_vocab._id_to_char[i] for i in ids)
    )
    assert back == sample, ("tokenizer round trip failed", sample[:60], back[:60])
    for sym in extra:
        i = new.weight.shape[0] - len(extra) + extra.index(sym)
        src = base_lines.index(pt.INIT_FROM[base][sym])
        cos = float(torch.cosine_similarity(new.weight[i], old[src], dim=0))
        assert cos > 0.95, (sym, cos)
    print(
        "tokenizer round trip OK on a training sentence | new rows start close to "
        "their source letters (cosine > 0.95)"
    )

    # Resuming is opt-in. Coqui names run folders "<run>-<Month>-<DD>-<YYYY>_<time>",
    # which does not sort by date, so the newest is picked by modification time.
    prev = [
        d_
        for d_ in glob.glob(f"{out_dir}/{run}-*")
        if glob.glob(f"{d_}/checkpoint_*.pth")
    ]
    newest = (
        max(
            prev,
            key=lambda d_: max(
                os.path.getmtime(f_) for f_ in glob.glob(f"{d_}/checkpoint_*.pth")
            ),
        )
        if prev
        else None
    )
    if newest and not smoke and not dry and not resume:
        raise RuntimeError(
            f"{newest} already has checkpoints. Pass resume=True (--resume) to "
            "continue it, or use a new run name."
        )
    targs = (
        TrainerArgs(continue_path=newest)
        if newest and resume and not smoke and not dry
        else TrainerArgs()
    )
    if newest and resume and not smoke and not dry:
        print("RESUMING from", newest)
    trainer = Trainer(
        targs, config, out_dir, model=model, train_samples=train, eval_samples=evals
    )
    shutil.copy(
        vpath, f"{trainer.output_path}/mms_vocab.txt"
    )  # the EXTENDED vocabulary, needed to rebuild the tokenizer
    shutil.copy(f"{bdir}/config.json", f"{trainer.output_path}/mms_config.json")
    json.dump(
        {
            "base": base,
            "variant": variant,
            "lr": lr,
            "epochs": epochs,
            "bs": bs,
            "new_symbols": extra,
            "init_from": {s: pt.INIT_FROM[base][s] for s in extra},
            "base_vocab_size": len(base_lines),
            "extended_vocab_size": len(ext_lines),
            "multi_speaker": multi,
            "seed": config.training_seed,
            "speakers": sm.speaker_names
            if multi
            else sorted(
                {
                    line.split("|")[2].strip()
                    for line in open(f"{prep_dir}/train.txt", encoding="utf-8")
                    if line.strip()
                }
            ),
        },
        open(f"{trainer.output_path}/tuv_run.json", "w"),
        indent=1,
        ensure_ascii=False,
    )
    if dry:
        return trainer.output_path
    trainer.fit()
    trainer.save_checkpoint()  # final step (Toposa lost its last 500 steps)
    return trainer.output_path


@app.function(image=image, volumes={DATA: vol}, timeout=20 * 60, cpu=4, memory=16384)
def dry(base: str = "kdj", variant: str = "all", multi: bool = True):
    """CPU wiring check: config, data, base weights, vocabulary extension, tokenizer
    round trip, Trainer construction. No training."""
    return build(
        f"dry_{base}_{variant}",
        base,
        variant,
        lr=1e-4,
        epochs=1,
        bs=16,
        multi=multi,
        dry=True,
        smoke=True,
    )


@app.function(
    image=image, gpu=GPU, cpu=4, memory=16384, volumes={DATA: vol}, timeout=30 * 60
)
def smoke(base: str = "kdj", variant: str = "all", multi: bool = True):
    import torch

    out = build(
        f"smoke_{base}_{variant}",
        base,
        variant,
        lr=1e-4,
        epochs=2,
        bs=16,
        multi=multi,
        smoke=True,
        save_step=40,
    )
    print("peak GPU mem GB:", round(torch.cuda.max_memory_allocated() / 1e9, 2))
    vol.commit()
    return out


@app.function(
    image=image, gpu=GPU, cpu=4, memory=16384, volumes={DATA: vol}, timeout=12 * 60 * 60
)  # no automatic retries: an interrupted run is relaunched with --resume
def fit(
    run: str,
    base: str,
    variant: str,
    lr: float = 1e-4,
    epochs: int = 130,
    bs: int = 16,
    multi: bool = False,
    resume: bool = False,
):
    import threading

    stop = threading.Event()

    def committer():
        while not stop.wait(300):
            try:
                vol.commit()
            except Exception as e:
                print("commit failed", e)

    threading.Thread(target=committer, daemon=True).start()
    try:
        out = build(run, base, variant, lr, epochs, bs, multi, resume=resume)
    finally:
        stop.set()
        vol.commit()
    return out
