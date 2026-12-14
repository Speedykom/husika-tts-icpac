# Turkana (tuv) TTS pipeline on Modal

This folder holds the Modal pipeline behind the two Turkana voices served by `husika-tts-icpac` as `tuv-open` and `tuv-col`. The voices come from the 10 Nov 2026 benchmark run. Turkana has no MMS voice of its own, so every model here is a fine-tune of `facebook/mms-tts-kdj`, the closest base we have.

## Files

| File | What it does |
|---|---|
| `pipelines/tuv_pipeline.py` | Modal app `husika-tuv-pipeline`. Pulls the data, prepares the training lists, downloads the MMS base, runs the wiring checks, and trains. |
| `pipelines/tuv_text.py` | Turns Turkana text into the model's symbols: `ng`→`ŋ`, `ch`→`c`, `th`→`θ`, `sh`→`ʃ`. Drops punctuation. Sentences with digits and clips marked for a listening check are left out of training. |
| `pipelines/tuv_eval.py` | Modal app `husika-tuv-eval`. Synthesizes the test sentences with a trained checkpoint, or with the unchanged base voice for comparison. |
| `pipelines/base_vocabs.json` | The base model's symbol set, read by `tuv_text.py`. |
| `pipelines/judge_tuv.py` | Scores synthesized or real clips with the Omnilingual CTC-1B judge on CPU (character error rate with a 95% interval). Runs locally, not on Modal. |

## Notebooks

The same pipeline is also available as three Jupyter notebooks in `notebooks/`. They use new Modal names (volume `husika-tuv-nb`, apps `husika-tuv-data-nb`, `husika-tuv-pipeline-nb`, `husika-tuv-eval-nb`), so the original volume and apps are not touched. Set `VOLUME_NAME = "husika-tuv"` in a notebook to reuse the data of the original runs.

Run them in this order:

1. `notebooks/10_turkana_data.ipynb`: pull the collected and open datasets, prepare the `all`, `clean`, `open` and `comb` variants.
2. `notebooks/11_turkana_finetune.ipynb`: download the MMS kdj base, wiring checks, smoke test, detached fit runs (`T1_all`, `B_open`, `B_comb`).
3. `notebooks/12_turkana_evaluation.ipynb`: synthesize the test sentences with the unchanged base or a checkpoint.

The `modal run` commands below still work for the scripts.

## Before you start

1. Install the Modal client and log in: `pip install modal`, then `modal setup`. Use the Speedykom Modal workspace, or your own.
2. Create the Modal secret `hf-husika` in that workspace, holding `HF_TOKEN`: a Hugging Face token that can read the private Turkana datasets. The code reads the secret by name; never put a token in a notebook or script.
3. Work from a clone of this repo and run the notebooks from `notebooks/`, so that `../languages/turkana/pipelines/` exists. That is how `tuv_text.py` and `base_vocabs.json` reach the Modal image.
4. Every step bills GPU or CPU time to the Modal workspace you are logged in to.

How the notebooks work: each function marked `@app.function(...)` runs on Modal, not on your machine. The decorator sets the image (software), the GPU, the volume mounted at `/vol`, the secret and the time limit. A run cell calls it with `fn.remote(...)` inside `with modal.enable_output(), app.run():`. Training is started with `app.run(detach=True)` and `fit.spawn(...)`, so it keeps running after you close the notebook. Do not call these functions without `.remote()`: they would run locally, with no GPU and no volume.

The notebooks start from an empty volume, `husika-tuv-nb`. To reuse the data and checkpoints of the original runs, set `VOLUME_NAME = "husika-tuv"` in the setup cell (needs access to the workspace that holds it).

## Secrets and storage

- Modal secret `hf-husika`: a Hugging Face token with read access to the private dataset and model repos. Nothing is pushed to the Hub from Modal.
- Modal volume `husika-tuv`: raw data, prepared lists, bases, runs and synthesis output. Checkpoints stay on the volume; fetch them with `modal volume get`.
- Every script creates its own volume and app names. Do not reuse names from other pipelines.

## Data

| Variant | Source | Speakers | Training clips | Hours |
|---|---|---|---|---|
| open (`tuv-open`) | `speedykom-group/turkana-speech-dataset-v2`, config `clean` | 1 (pseudo speaker GRN) | 3,118 | 4.01 |
| collected (`tuv-col`) | `speedykom-group/turkana-speech-dataset-20261109` | 14 (T01–T14) | 1,311 | 3.47 |

Both datasets are private. Sentences are split by sentence, not by speaker, with seed 1234.

## How to run

Run from `languages/turkana/pipelines/` with the Modal CLI logged in.

```bash
modal run tuv_pipeline.py::data        # pull the collected dataset into /vol/raw (CPU)
modal run tuv_pipeline.py::bases       # download MMS kdj into /vol/xdg (CPU)
modal run tuv_pipeline.py::prep_all    # write /vol/prep/all and /vol/prep/clean (CPU)
modal run tuv_pipeline.py::open_data   # pull the open dataset into /vol/open_raw (CPU)
modal run tuv_pipeline.py::prep_bench  # write the open-data and combined variants (CPU)
modal run tuv_pipeline.py::dry         # CPU wiring check, no training
modal run tuv_pipeline.py::smoke       # 2 epochs on the GPU, to check memory and step time
modal run --detach tuv_pipeline.py::fit --run T1_all --base kdj --variant all --lr 1e-4 --epochs 130 --multi
```

Synthesis for evaluation:

```bash
modal run tuv_eval.py::run_synth --tag T1_s10000 --run-dir <runs folder> --ckpt checkpoint_10000.pth --variant clean --splits test
modal run tuv_eval.py::run_synth --tag base_kdj --base kdj --variant clean --splits test
```

The fit runs for the benchmark were `B_open` (open data), `B_comb` (combined) and `T1_all` (collected). All use the same recipe; only the data changes.

## Scoring (how the 10 Nov benchmark was scored)

There is no benchmark notebook: the benchmark was scored on a laptop CPU with `pipelines/judge_tuv.py`, the Omnilingual CTC-1B judge. For each tag:

```bash
modal volume get husika-tuv out/<tag> ./bench/ --force          # synthesized clips + manifest.json from notebook 12 or tuv_eval.py
python judge_tuv.py ./bench/<tag>/manifest.json ./bench/<tag> ./bench/judge/<tag>.json          # a fine-tuned voice or the base
python judge_tuv.py ./bench/<tag>/manifest.json ./bench/<tag> ./bench/judge/<tag>.json --real   # real recordings (from copy_real)
```

It needs `ffmpeg` and the Omnilingual ASR package (`omnilingual_asr`) installed locally, runs on CPU, and prints `DONE cer ... (95% ...)`. The JSON holds per-clip CER and a bootstrap 95% interval. CER is computed after lower-casing, removing punctuation, `ŋ`->`ng`, `ch`->`c`, dropping `h`, and collapsing spaces (the same convention as the Toposa runs). Use the `husika-tuv-nb` volume name instead if you ran the notebooks with their default.

## Results (10 Nov 2026 benchmark, 10,000 steps)

Scored with the Omnilingual CTC-1B judge (character error rate, lower is better). The judge is not Turkana-specific, and no native speaker has listened yet.

| Voice | Test set (collected, 70) | Test set (open, 150) |
|---|---:|---:|
| `tuv-open` | 37.1% | 34.1% |
| `tuv-col` | 40.0% | 44.0% |
| real recordings (reference) | 20.5% | 18.4% |
| unchanged kdj base (reference) | 9.0% | 10.2% |

On this judge both fine-tunes score worse than the unchanged base voice, and both are research prototypes. The voices are CC-BY-NC, and public release consent has not been checked, so keep them on the private deployment.

## Not in this folder, and known gaps

- The script that built the 9 Nov collected dataset is not in this folder yet. The dataset itself is on Hugging Face.
- Earlier Turkana experiments (Bible alignment, EveryVoice, full-loss runs) are not included.
- No Turkana speaker has checked the outputs.
