"""Turkana text -> token string for the MMS kdj base voice (Turkana has no MMS voice; kdj is the closest base we have).

Turkana spelling in this corpus: a-z with the digraphs ng, ny, ch, th, sh. Each digraph becomes ONE symbol where the base has or can take one:

    ng -> ŋ  (in the kdj vocabulary)      ch -> c  (kdj "c" is /tʃ/)      th -> θ  (new)      sh -> ʃ  (new)      ny stays n + y

Letters the base cannot write (f h q v z) and the new symbols are added; each new embedding row is copied from a similar base letter plus small noise.
Lossy steps: a bare "c" shares the ch symbol; an n followed by g across a morpheme boundary becomes ŋ. Punctuation is removed; sentences with digits are not used for training.
"""
import json as _json, os as _os, re

BASE_VOCAB = {k: set(v) for k, v in _json.load(open(_os.path.join(_os.path.dirname(_os.path.abspath(__file__)), "base_vocabs.json"), encoding="utf-8")).items()}
DIGRAPHS = [("sh", "ʃ"), ("th", "θ"), ("ch", "c"), ("ng", "ŋ")]
INIT_FROM = {"kdj": {"ʃ": "s", "θ": "t", "f": "p", "h": "k", "q": "k", "v": "w", "z": "s"}}
_DROP = re.compile(r"[.,;:?!()/%…\"“”\[\]]")


def has_digit(text: str) -> bool:
    return any(c.isdigit() for c in text)


def to_tokens(text: str) -> str:
    t = text.lower().replace("’", "'").replace("‘", "'")
    t = _DROP.sub(" ", t)
    t = re.sub(r"\s+", " ", t).strip()
    for src, dst in DIGRAPHS:
        t = t.replace(src, dst)
    return t


def extra_symbols(base: str, corpus_tokens: str):
    seen = sorted({c for c in corpus_tokens if c not in BASE_VOCAB[base]})
    missing = [c for c in seen if c not in INIT_FROM[base]]
    assert not missing, f"no initialiser for {missing} in base {base}"
    return seen
