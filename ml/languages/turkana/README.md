# Turkana (tuv): data, training and release

Turkana has no MMS voice of its own, so every model here is a fine-tune of the
closely related Karamojong voice `facebook/mms-tts-kdj` (CC BY-NC 4.0). Two
voices from the 10 Nov 2026 benchmark are served by this repo as `tuv-open`
(one voice) and `tuv-col` (14 voices). Both are research prototypes: no native
Turkana speaker has listened to them.

| File | What it is |
|---|---|
| `config.yaml` | Every setting the notebooks use: dataset and revision, check thresholds, excluded speakers, runs, evaluation, release |
| `base_vocabs.json` | The symbols of the `kdj` base voice. Training checks the downloaded base against it |
| `pipelines/tuv_pipeline.py` | Modal app: download, training lists, MMS base, wiring checks, training |
| `pipelines/tuv_eval.py` | Modal app: synthesis with a checkpoint or the unchanged base |
| `pipelines/judge_tuv.py` | Scoring with Omnilingual CTC-1B on CPU (local, not Modal) |
| `pipelines/tuv_text.py` | Loads the text rules for the pipelines |
| `../../notebooks/turkana/01_data.ipynb` | Download, checks (`check_by_ear`, noisy speakers), training lists, benchmark data |
| `../../notebooks/turkana/02_finetune.ipynb` | Wiring checks and the training runs `T1_all`, `T2_clean`, `B_open`, `B_comb` |
| `../../notebooks/turkana/03_evaluation.ipynb` | Synthesis, scoring, the listening check |
| `../../common/release.py` | Checkpoint to the files the serving engine loads |
| `tts_service/text/turkana.py` | The text rules, shared by training and serving. `tests/test_turkana_text.py` checks they agree |

## Data

### Source

| Dataset | Repo (Hugging Face) | Revision | Used for |
|---|---|---|---|
| Collected | `speedykom-group/turkana-speech-dataset-20261109` (private) | `fc0e1f43b1509f9eed0b4837c14edabc7cd31166` | `T1_all`, `T2_clean`, `B_comb` |
| Open | `speedykom-group/turkana-speech-dataset-v2`, config `clean` | `c385ddb62ac59cebb0d29ecc992e2ba386782986` | `B_open`, `B_comb` |

**Access:** the collected dataset is private. Ask Speedykom for read access to
the `speedykom-group` organisation, or bring your own recordings in the format
below. Nothing in this repo contains audio or data.

### Format (collected dataset)

1,520 sentences read aloud in Turkana (Kenya), 4.03 hours, 14 speakers
(`T01` to `T14`; codes, not names). Each sentence is recorded by one speaker.

```
data/<split>/<name>.flac      mono, 16 kHz (converted from the phones' .m4a)
data/<split>/metadata.jsonl   one JSON object per clip
```

Splits `train` / `validation` / `test` are 1,320 / 100 / 100 clips, split by
sentence at random with seed 1234. No sentence is in two splits. Speakers are
not held out: the same voice appears in all three.

| `metadata.jsonl` field | Meaning |
|---|---|
| `file_name` | Audio file name inside the split folder, `turkana_<sentence>_<speaker>.flac` |
| `text` | The sentence as the translators wrote it (whitespace tidied, spelling unchanged) |
| `sentence_id` | Sentence number, 1 to 1,520 |
| `speaker` | Speaker code, `T01` to `T14` |
| `duration` | Clip length in seconds |
| `language`, `country` | `turkana`, `Kenya` |
| `recorded` | Recording date |
| `check_by_ear` | `true` when the audio length does not fit the text (3 clips). These are excluded from training |

To bring new recordings in the same shape: one mono 16 kHz FLAC per sentence,
named as above, plus one line per clip in `metadata.jsonl` with these fields.

### Open dataset

`turkana-speech-dataset-v2` (config `clean`) holds Global Recordings Network
audio cut at silences, as parquet files: 3,118 training clips (4.01 h), all with
one pseudo speaker `GRN`. Its transcripts were produced by a Teso speech
recogniser, so they can contain errors.

### What `01_data` derives

Nothing derived is committed. `01_data` builds, from the pinned revisions:

- the `check_by_ear` list: clips whose characters per second fall below 4 or
  above 25. It reproduces the 3 published flags (sentences 374, 980, 998);
- the noisy speakers: per speaker, the median spread between loud and quiet
  frames (95th minus 10th percentile of 20 ms frame energy). `T01`, `T07`,
  `T09` and `T11` sit at about 30 dB, every other speaker at 35 dB or more.
  They are left out of the `clean` variant. The notebook stops if its result
  differs from `exclude_speakers` in `config.yaml`;
- `prep/<variant>/` with 16-bit WAVs (silence trimmed to 45 dB, 0.15 s padding,
  -23 LUFS) and the lists `<split>.txt` (`id|tokens|speaker`). Variants `all`
  (14 speakers), `clean` (10), `open` (1) and `comb` (15).

## Text rules

`tts_service/text/turkana.py` is the one home. `ng` becomes `ŋ`, `ch` becomes
`c`, `th` becomes `θ`, `sh` becomes `ʃ`; punctuation becomes a space. The
letters the base cannot write (`f h q v z`) and `θ ʃ` are new symbols whose
embeddings start from a similar base letter. Sentences with digits are not used.
The rules are provisional until a native speaker confirms them. Training and
serving must agree, so change a rule only together with a retrained model, and
regenerate `tests/fixtures/turkana_tokens.jsonl`.

## Configuration

- **Settings:** `config.yaml` only.
- **Secrets:** the Modal secret `hf-husika` with key `HF_TOKEN` (read access to the
  private datasets). It is never written to a notebook. Nothing is pushed to the Hub
  from Modal.
- **Names:** the notebooks use new Modal names (volume `husika-tuv-nb`, apps
  `husika-tuv-data-nb`, `husika-tuv-pipeline-nb`, `husika-tuv-eval-nb`), so they
  never touch the volume of the original runs. Set `VOLUME_NAME = "husika-tuv"`
  in the first code cell to reuse that volume.

## Running

1. `pip install modal pyyaml`, then `modal setup`, and create the secret `hf-husika`.
2. From a clone of this repo, open the notebooks in `ml/notebooks/turkana/` and run
   `01_data`, then `02_finetune`, then `03_evaluation`, with the same `VOLUME_NAME`.
3. The scripts also run on their own, from `ml/languages/turkana/pipelines/`
   (`modal run tuv_pipeline.py::fit ...`, see the top of each file).

In `02_finetune`, a run whose folder already has checkpoints stops with an error.
Set `RESUME = True` (or pass `--resume`) to continue it from its newest
checkpoint, or give it a new name. There are no automatic retries: relaunch an
interrupted run with `--resume`.

### Resources

| Step | Hardware | Time |
|---|---|---|
| 01 download, checks, training lists, benchmark data | CPU (Modal, 2 to 4 cores) | minutes each (the Hub allows 1,000 requests per 5 minutes, so the download waits and resumes) |
| 02 wiring check `dry` | CPU, 16 GB RAM | minutes |
| 02 `smoke` (2 epochs) | GPU, 24 GB (L4 or A10) | minutes; it prints peak GPU memory |
| 02 one run of about 10,000 steps (batch 16, full precision) | GPU, 24 GB (L4 or A10) | `T1_all`: 10,660 steps in about 1 h 40 min (0.46 s per step), measured from its training log |
| 03 synthesis | GPU, 24 GB | TODO |
| 03 scoring (`judge_tuv.py`) | CPU, local | TODO |

- **Accounts:** Hugging Face (read access to `speedykom-group`) and a Modal workspace. Every step bills GPU or CPU time to the Modal workspace you are logged in to.
- **Volume:** a checkpoint is about 1 GB because it includes the optimiser and discriminator state, and up to 12 are kept per run. The total volume size needed for data plus the four runs is TODO.
- **Scoring machine:** `ffmpeg` and `omnilingual_asr` installed locally (CPU is enough).
- **Cost:** TODO. It depends on Modal's GPU price at the time of the run.

### Versions

Training pins `coqui-tts==0.28.0`, and the service pins `0.27.5`. The serving
engine loads checkpoints from both versions (it handles the `FairseqVocab` API
difference).

## Selection and release

The runs save a checkpoint every 1,000 steps, and all were scored at step
10,000 (best-model tracking is off). Scoring the saved checkpoints on validation
and picking the best is the next improvement. Before a voice is promoted, run the
listening check described at the end of `03_evaluation`.

To release a checkpoint:

```bash
python ml/common/release.py --run-dir <run folder from /vol/runs> --step 10000 \
    --language turkana --training-run T1_all --default-speaker T05 \
    --out release/turkana-mms-vits-collected-v1
```

This writes `model.pth` (generator only: the `disc.*` weights are removed),
`config.json`, `mms_config.json`, `mms_vocab.txt`, `speakers.pth` and
`turkana_run.json`. Add `--upload speedykom-group/<repo>` to upload to a
**private** model repo. Then set `TURKANA_MODELS` in the service's `.env`, for
example `{"tuv-col": {"repo": "speedykom-group/<repo>", "speaker": "T05"}}`, and
add or update the `tuv-*` entry in `languages/languages.yaml`.

## Results (10 Nov 2026 benchmark, 10,000 steps)

CER of the Omnilingual CTC-1B judge, lower is better. The judge is not trained on
Turkana (it rates the unchanged base voice better than the real recordings), so
the numbers are a rough guide.

| System | Collected test (70) | Open test (150) |
|---|---:|---:|
| Real recordings | 20.5% | 18.4% |
| Unchanged `kdj` base voice | 9.0% | 10.2% |
| `B_open` (`tuv-open`) | 37.1% | 34.1% |
| `T1_all` (`tuv-col`) | 39.9% | 44.0% |
| `B_comb` | 56.3% | 38.4% |
| `T2_clean` (step 7,800) | 37.0% | not scored |

`T2_clean` (four noisy speakers left out) is about 4 points better than `T1_all` on
the collected test set, but the 95% ranges touch. Both fine-tunes score worse than
the unchanged base on this judge. The runs and benchmark are in the private repos
`speedykom-group/turkana-repo-2026-11-10` and
`speedykom-group/turkana-vits-collected-training-2026-11-09`.

## Licence, consent and limits

- **Code in this repo:** Apache 2.0.
- **Voices:** fine-tuned from Meta's MMS `kdj` voice, CC BY-NC 4.0 (non-commercial). This cannot be relicensed.
- **Open audio (GRN):** CC BY-NC-SA 4.0 in the project's licence summary. The Hub card of `turkana-speech-dataset-v2` says CC BY-NC 4.0; the stricter one applies until the source is checked. `tuv-open` is trained on it.
- **Collected recordings:** no licence set. Speaker consent for public release is **not recorded**, so the recordings and the voices trained on them stay private and go to ICPAC directly. This holds for `tuv-col`, `B_comb` and `T2_clean`, and for `tuv-open` until the open data's terms are confirmed.
- **Quality:** no native speaker has listened. The text rules are provisional. A bare `c` and `ch` share one symbol, and an `n` followed by `g` across a morpheme boundary becomes `ŋ`.
- **Not in this repo:** the earlier experiments (Teso base, Bible alignment, EveryVoice, full-loss runs) and the audio and data.
