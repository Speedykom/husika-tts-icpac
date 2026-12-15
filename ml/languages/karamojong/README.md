# Karamojong (kdj): data, training and release

Fine-tunes Meta's MMS Karamojong voice (`facebook/mms-tts-kdj`) on collected
recordings. The serving engine is `tts_service/engines/karamojong_vits_engine.py`
(language codes `kdj-*`).

| File | What it is |
|---|---|
| `config.yaml` | Every setting the notebooks use: dataset and revision, splits, judges, runs, evaluation |
| `base_vocabs.json` | The symbols of the `kdj` base voice. Training checks it against the downloaded base |
| `../../notebooks/karamojong/01_data.ipynb` | Download, re-split, ASR and audio checks, clean lists, training lists, benchmark data |
| `../../notebooks/karamojong/02_finetune.ipynb` | Fine-tuning runs K1–K3 and the benchmark runs BA and BC |
| `../../notebooks/karamojong/03_evaluation.ipynb` | Scoring, checkpoint selection, data-source benchmark |
| `tts_service/text/karamojong.py` | The text rules, shared by training and serving. `tests/test_karamojong_text.py` checks they agree |

## Data

### Source

| Dataset | Repo (Hugging Face) | Revision | Used for |
|---|---|---|---|
| Collected | `speedykom-group/karamojong-speech-dataset-20261109` (private) | `62d3193a655409e74ddd1fe61cc14d1ff1a56f6d` | All runs |
| Open | `speedykom-group/karamojong-speech-dataset` | `5772eafe9c4173b2cbe0c77cbff1fb2cd07bd176` | Benchmark runs BA and BC |

Both revisions are pinned in `config.yaml`. Reading them needs a Hugging Face
account with read access to the `speedykom-group` organisation; ask one of its
admins.

**Terms.** TODO: licence and usage terms of each dataset and of the voices
trained on them.

### Format

The collected dataset is one folder per split:

```
data/<split>/metadata.jsonl     # split = train | validation | test
data/<split>/<file_name>        # audio, any rate and channel count; 01_data converts it to 16 kHz mono 16-bit FLAC
```

Each line of `metadata.jsonl`:

| Field | Meaning |
|---|---|
| `file_name` | Audio file name inside the split folder |
| `text` | Transcript as the translator wrote it: mixed case, punctuation, sometimes digits |
| `speaker` | Speaker id (`K01`–`K06`) |
| `sentence_id` | Sentence number. The same sentence read by several speakers shares it |
| `recorded` | Recording date (optional) |
| `check_by_ear` | `true` when the audio length does not fit the text. These clips are excluded |

New recordings must arrive in this shape for `01_data` to read them.

The open dataset is parquet (`data/<split>-*.parquet`). Each row has
`audio.bytes` and `transcription`. The transcripts were made by the MMS Ateso
recogniser, and there are no speaker labels (all clips become speaker `GRN`).

### What 01_data derives

Everything below is built by `01_data` from the pinned revisions, so nothing
derived is committed:

- `raw/<split>/metadata.jsonl` and `raw/excluded.jsonl` hold the 75/20/5 re-split (by sentence, stratified by speaker, seed 42) and the reason each clip was excluded. Clips are excluded for digits, `check_by_ear`, length under 1.5 s or over 30 s, or a duplicate text. `raw/splits_summary.json` records the split, including any text overlap between splits.
- `check/` holds the ASR (judges `kdj`, `teo` and `luo`) and audio checks. Speaker K02 is left out: its audio is paired with the text of a later sentence.
- `prep/<variant>/` holds 16-bit WAVs at -23 LUFS and the training lists (`id|tokens|speaker`). Variants: `single_K05`, `all_clean`, `open_all` and `combined`.

## Configuration

- **Settings:** `config.yaml` only. The notebooks hold no other settings.
- **Secrets:** `HF_TOKEN` (the same name for every language), from the environment, a Kaggle or Colab secret, or `huggingface-cli login`. It is never written to a notebook.
- **Paths:**
  - `KJ_HOME` is the working folder. The default is `./karamojong_work` (ignored by git), or `/kaggle/working/karamojong` and `/content/karamojong` on Kaggle and Colab.
  - `HUSIKA_REPO` points to the repo checkout, when the notebook is not run from inside one.

## Running

Run the notebooks in order, in the same working folder: `01_data`, then
`02_finetune`, then `03_evaluation`. Run the install cell once, restart the
kernel if torch or numpy were replaced, then run the setup cell.

- **Local machine or Modal Notebook:** run from a clone of this repo.
- **Colab:** clone the repo first (`git clone https://<token>@github.com/Speedykom/husika-tts-icpac`), then set `HUSIKA_REPO`.
- **Kaggle:** add the repo as a dataset (a zip of the checkout); the setup cell finds it under `/kaggle/input`. Turn on the GPU and Internet. To continue in a later session, attach the earlier session's output as input.

In `02_finetune`, a run whose folder already has checkpoints stops with an
error. Set `RESUME = True` to continue it from its newest checkpoint, or give
it a new name.

### Resources

| Step | Hardware | Time (L4 24 GB) |
|---|---|---|
| 01 download, re-split, training lists, benchmark data | CPU | A few minutes each |
| 01 ASR and audio checks | GPU | 30–45 min |
| 02 each run (about 8,000 steps, batch 16, fp32) | GPU, peak 12 GB | 1 h 40 – 1 h 50 |
| 03 scoring | GPU | TODO |

- **GPU:** NVIDIA with at least 16 GB (a T4 works, at about half the speed of an L4).
- **Python:** 3.10 to 3.12.
- **Software:** `ffmpeg` and `libsndfile1`, plus the pinned packages in the install cell.
- **Scoring downloads:** `03_evaluation` downloads MMS-1B-all, UTMOS22 and Resemblyzer.
- **Disk:**
  - A checkpoint is about 1 GB, and up to 12 are kept per run.
  - On Kaggle's 20 GB output limit, `slim()` in `02_finetune` turns older checkpoints into generator-only files of about 145 MB.
- **Cost:** TODO.

### Versions

Training pins `coqui-tts==0.28.0`, and the service pins `0.27.5`. The engine
loads checkpoints from both versions (it handles the `FairseqVocab` API
difference).

## Selection and release

`03_evaluation` scores every saved checkpoint of a run on validation. It then
picks one by a rule fixed before scoring: the lowest `cer_kdj`, then within its
bootstrap interval the lowest MCD, then the highest speaker similarity. It
scores test once, for the selected checkpoint. The ASR judges are not trained
on Karamojong, so a native speaker should also listen before a voice is
promoted.

The engine loads these files from a model repo: `model.pth`, `config.json`,
`mms_vocab.txt`, `mms_config.json` and `karamojong_run.json`. Until the shared
`ml/common/release.py` exists, release by hand:

1. Take the run folder's `config.json`, `mms_vocab.txt`, `mms_config.json` and `karamojong_run.json`.
2. Save the selected checkpoint without the discriminator as `model.pth`, in the format `slim()` writes: `{"model": <state dict without disc.*>, "step": N}`.
3. Upload the five files to a private model repo in `speedykom-group`.
4. Add the voice to `KARAMOJONG_MODELS` in the service's `.env`, for example `{"kdj-k05": "speedykom-group/<repo>"}`, and add a `kdj-*` entry with `preferred_engine: karamojong_vits` to `languages/languages.yaml`.

The text rules must not change between training and release. If a rule in
`tts_service/text/karamojong.py` changes, retrain, and regenerate
`tests/fixtures/karamojong_tokens.jsonl`.
