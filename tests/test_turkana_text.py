"""Turkana text rules: training and serving must produce the same tokens.

``fixtures/turkana_tokens.jsonl`` was generated with ``tuv_text.py``, the code
the released Turkana checkpoints (``tuv-open``, ``tuv-col``) were trained with.
If a rule changes, retrain and regenerate the fixture together.

Each case has the training tokens (``tokens``, or ``null`` for a text with
digits, which training leaves out). ``serving`` is only present where serving
differs on purpose: text outside the corpus alphabet (``ʼ``, ``x``), and digits,
which serving rejects.
"""

import json
from pathlib import Path

import pytest

from tts_service.engines.turkana_vits_engine import normalise_text
from tts_service.text import turkana as tt

ROOT = Path(__file__).resolve().parent.parent
CASES = [
    json.loads(line)
    for line in (ROOT / "tests/fixtures/turkana_tokens.jsonl")
    .read_text(encoding="utf-8")
    .splitlines()
    if line.strip()
]
KDJ_VOCAB = set(
    json.loads(
        (ROOT / "ml/languages/turkana/base_vocabs.json").read_text(encoding="utf-8")
    )["kdj"]
)
TRAINABLE = [c for c in CASES if c["tokens"] is not None]


@pytest.mark.parametrize("case", CASES, ids=lambda c: repr(c["text"])[:40])
def test_training_tokens_match_fixture(case):
    assert tt.has_digit(case["text"]) == (case["exclude"] == "digits")
    if case["tokens"] is not None:
        assert tt.to_tokens(case["text"]) == case["tokens"]


@pytest.mark.parametrize("case", CASES, ids=lambda c: repr(c["text"])[:40])
def test_engine_tokens_match_training(case):
    if case["exclude"] == "digits":
        with pytest.raises(ValueError, match="digits"):
            normalise_text(case["text"])
        return
    assert normalise_text(case["text"]) == case.get("serving", case["tokens"])


def test_serving_equals_training_inside_the_corpus_alphabet():
    same = [c for c in TRAINABLE if "serving" not in c]
    assert same, "the fixture needs cases where serving and training agree"
    for case in same:
        assert tt.serving_tokens(case["text"]) == tt.to_tokens(case["text"])


def test_new_symbols_are_exactly_the_documented_ones():
    corpus = "".join(c["tokens"] for c in TRAINABLE if "serving" not in c)
    extra = tt.extra_symbols(KDJ_VOCAB, corpus)
    assert set(extra) <= set(tt.INIT_FROM["kdj"])
    assert {"θ", "ʃ", "f", "h", "q", "v", "z"} == set(extra)


def test_symbol_without_initialiser_is_rejected():
    with pytest.raises(ValueError, match="no initialiser"):
        tt.extra_symbols(KDJ_VOCAB, "abc€")
