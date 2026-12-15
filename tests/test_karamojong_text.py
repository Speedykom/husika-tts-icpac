"""Karamojong text rules: training and serving must produce the same tokens.

``fixtures/karamojong_tokens.jsonl`` was generated with the rules the released
Karamojong checkpoints were trained with (the copy embedded in the original
notebooks). If a rule changes, retrain and regenerate the fixture together.
"""

import json
from pathlib import Path

import pytest

from tts_service.engines.karamojong_vits_engine import normalise_text
from tts_service.text import karamojong as kt

ROOT = Path(__file__).resolve().parent.parent
CASES = [
    json.loads(line)
    for line in (ROOT / "tests/fixtures/karamojong_tokens.jsonl")
    .read_text(encoding="utf-8")
    .splitlines()
    if line.strip()
]
KDJ_VOCAB = set(
    json.loads(
        (ROOT / "ml/languages/karamojong/base_vocabs.json").read_text(encoding="utf-8")
    )["kdj"]
)


@pytest.mark.parametrize("case", CASES, ids=lambda c: repr(c["text"])[:40])
def test_training_tokens_match_fixture(case):
    assert kt.text_to_tokens(case["text"]) == case["tokens"]
    assert kt.exclude_reason(case["text"]) == case["exclude"]


@pytest.mark.parametrize("case", CASES, ids=lambda c: repr(c["text"])[:40])
def test_engine_tokens_match_training(case):
    assert normalise_text(case["text"]) == kt.text_to_tokens(case["text"])


def test_usable_tokens_stay_inside_the_base_vocabulary():
    usable = [c["text"] for c in CASES if not c["exclude"]]
    assert kt.report(usable, KDJ_VOCAB)["outside_vocab"] == {}
