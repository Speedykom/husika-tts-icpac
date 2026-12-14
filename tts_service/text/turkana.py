"""Turkana text -> token string for the MMS Karamojong (kdj) base voice.

The one home of these rules: the training pipeline (``ml/languages/turkana/``)
and the serving engine (``tts_service.engines.turkana_vits_engine``) both use
this module. A released checkpoint only reads text correctly if serving
produces the same tokens as training did, so change a rule only together with a
retrained model, and update ``tests/fixtures/turkana_tokens.jsonl``.

Turkana has no MMS voice of its own; the closely related Karamojong voice
(``facebook/mms-tts-kdj``) is the base. Spelling in the corpus: a-z with the
digraphs ng, ny, ch, th and sh. Each digraph becomes ONE symbol:

    ng -> ŋ   in the kdj vocabulary
    ch -> c   kdj "c" is /tʃ/
    th -> θ   new symbol, embedding copied from "t"
    sh -> ʃ   new symbol, embedding copied from "s"
    ny stays n + y

The letters the base cannot write (f h q v z) are added as new symbols too;
each new embedding row is copied from a similar base letter (``INIT_FROM``)
plus small noise.

Lossy steps (PROVISIONAL until a native speaker confirms them): a bare "c"
shares the symbol of "ch", and an n followed by g across a morpheme boundary
becomes ŋ. Punctuation becomes a space. Sentences with digits are not used for
training, since no verified number reading exists.

Two entry points, on purpose:

``to_tokens``       the rule the released checkpoints were TRAINED with, kept
                    exactly as it was in ``tuv_text.py``. It assumes text from
                    the training corpus.
``serving_tokens``  what the engine does with arbitrary user text: the same
                    rule, preceded by a clean-up that keeps only symbols the
                    model knows. On training-corpus text both give the same
                    tokens (``tests/test_turkana_text.py`` checks this).
"""

import re
import unicodedata

# Order matters: sh, th, ch, then ng.
DIGRAPHS = [("sh", "ʃ"), ("th", "θ"), ("ch", "c"), ("ng", "ŋ")]
# New symbol -> the base letter whose embedding it starts from.
INIT_FROM = {
    "kdj": {"ʃ": "s", "θ": "t", "f": "p", "h": "k", "q": "k", "v": "w", "z": "s"}
}

_DROP = re.compile(r"[.,;:?!()/%…\"“”\[\]]")
# Serving only: apostrophe variants become "'" and "x" (never in training text) is
# spelled out.
_CHAR_MAP = str.maketrans({"’": "'", "‘": "'", "ʼ": "'", "x": "ks"})
_KEEP = re.compile(r"[^a-wyzŋʃθ\-–' ]")


def has_digit(text: str) -> bool:
    """True if the text contains a digit (such sentences are left out of training)."""
    return any(c.isdigit() for c in text)


def to_tokens(text: str) -> str:
    """Raw corpus text -> the token string the checkpoints were trained on."""
    t = text.lower().replace("’", "'").replace("‘", "'")
    t = _DROP.sub(" ", t)
    t = re.sub(r"\s+", " ", t).strip()
    for src, dst in DIGRAPHS:
        t = t.replace(src, dst)
    return t


def serving_tokens(text: str) -> str:
    """Any user text -> tokens, keeping only symbols of the model vocabulary.

    Raises ``ValueError`` for text with digits: no digit sentence was in the
    training data and there is no verified way to read numbers aloud.
    """
    if has_digit(text):
        raise ValueError("Text contains digits; the Turkana models cannot read numbers")
    t = unicodedata.normalize("NFC", text).lower().translate(_CHAR_MAP)
    t = _KEEP.sub(" ", t)
    t = re.sub(r"\s+", " ", t).strip()
    for src, dst in DIGRAPHS:
        t = t.replace(src, dst)
    return t


def extra_symbols(
    base_vocab: set[str], corpus_tokens: str, base: str = "kdj"
) -> list[str]:
    """Symbols in the corpus that the base vocabulary lacks (these get new embeddings).

    Fails if one has no initialiser in ``INIT_FROM``.
    """
    seen = sorted({c for c in corpus_tokens if c not in base_vocab})
    missing = [c for c in seen if c not in INIT_FROM[base]]
    if missing:
        raise ValueError(f"no initialiser for {missing} in base {base}")
    return seen
