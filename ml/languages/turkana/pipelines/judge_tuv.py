"""Score a folder of synthesized (or real) clips with Omnilingual CTC-1B on CPU.
usage: judge_tuv.py <manifest.json> <wav_dir> <out.json> [--real]
CER convention (same as the Toposa runs): lower case, punctuation removed, ŋ -> ng, ch
-> c, h removed, spaces collapsed."""

import json
import os
import random
import re
import subprocess
import sys
import time

import torch

manifest, wav_dir, out_path = sys.argv[1:4]
real = "--real" in sys.argv
rows = json.load(open(manifest, encoding="utf-8"))["rows"]


def norm(t):
    t = (
        re.sub(r"[.,;:?!()/%…\"“”\[\]]", " ", t.lower())
        .replace("ŋ", "ng")
        .replace("ch", "c")
        .replace("h", "")
    )
    return re.sub(r"\s+", " ", t).strip()


def edits(a, b):
    p = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        c = [i]
        for j, y in enumerate(b, 1):
            c.append(min(p[j] + 1, c[j - 1] + 1, p[j - 1] + (x != y)))
        p = c
    return p[-1]


paths = [
    os.path.join(wav_dir, os.path.basename(r["ref"] if real else r["wav"]))
    for r in rows
]
assert all(os.path.exists(p) for p in paths), [
    p for p in paths if not os.path.exists(p)
][:3]
os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
tmp = out_path + ".wav16"
os.makedirs(tmp, exist_ok=True)
conv = []
for r, p in zip(rows, paths):
    d = os.path.join(tmp, r["id"] + ".wav")
    subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error", "-i", p, "-ac", "1", "-ar", "16000", d],
        check=True,
    )
    conv.append(d)
from omnilingual_asr.models.inference.pipeline import (  # noqa: E402  (heavy import, after argument checks)
    ASRInferencePipeline,
)

pipe = ASRInferencePipeline(
    model_card="omniASR_CTC_1B", device="cpu", dtype=torch.float32
)
t0 = time.time()
hyps = []
for i in range(0, len(conv), 8):
    hyps += pipe.transcribe(conv[i : i + 8], batch_size=4)
    print(len(hyps), f"{time.time() - t0:.0f}s", flush=True)
res, E, N = [], 0, 0
for r, h in zip(rows, hyps):
    ref, hy = norm(r["text"]), norm(h)
    e = edits(ref, hy)
    E += e
    N += len(ref)
    res.append(
        {
            "id": r["id"],
            "speaker": r["speaker"],
            "ref": ref,
            "hyp": hy,
            "cer": e / max(1, len(ref)),
        }
    )
rnd = random.Random(0)
boots = []
for _ in range(1000):
    s = [res[rnd.randrange(len(res))] for _ in res]
    boots.append(
        sum(x["cer"] * len(x["ref"]) for x in s) / sum(len(x["ref"]) for x in s)
    )
boots.sort()
out = {
    "manifest": manifest,
    "n": len(res),
    "cer": E / N,
    "ci95": [boots[25], boots[974]],
    "rows": res,
}
json.dump(out, open(out_path, "w"), ensure_ascii=False, indent=1)
print("DONE cer %.3f  (95%% %.3f-%.3f)" % (out["cer"], *out["ci95"]), flush=True)
