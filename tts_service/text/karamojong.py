"""Karamojong text -> token string for the MMS Karamojong (kdj) base voice.

The one home of these rules: the training notebooks (``ml/notebooks/karamojong/``)
and the serving engine (``tts_service.engines.karamojong_vits_engine``) both
import this module. A released checkpoint only reads text correctly if serving
produces the same tokens as training did, so change a rule only together with a
retrained model, and update ``tests/fixtures/karamojong_tokens.jsonl``.

Dataset: speedykom-group/karamojong-speech-dataset-20261109 (translator
sentences, mixed case, punctuation, a few digits).

Rules (all PROVISIONAL until a native speaker confirms them):

    ng' -> ŋ, ng -> ŋ   The same words are written both ways (nguna 899 /
                        ŋuna 138, ngulu 797 / ŋulu 100, ...); all 142 texts
                        with ŋ are sentence_id 304-450, one translator batch.
                        ŋ is in the kdj vocabulary.
    th  -> t            ~50 of ~75 are English names (Ethiopia 34,
                        south/southern 11, Lesotho, Athi, anthrax); ~25 are
                        Karamojong-looking words, once each (alothit,
                        awothit, ...). The kdj base has no h and no θ, so the
                        unmodified base already reads "th" as "t". Too few
                        examples to train a new θ symbol.
    ch  -> c            kdj "c" is /tʃ/ (same rule as Toposa and Pokot).
    typos               nngolo -> ngolo, nngitunga -> ngitunga (the correct
                        forms occur hundreds of times). "akidindinnga" is NOT
                        changed (n + ŋ may be real); report() lists it.

Letters the kdj base cannot write, after the rules above (few occurrences,
names and loanwords), go to the nearest base letter so that no new symbols or
parameters are needed (PROVISIONAL):

    f -> p   v -> w   z -> s   q -> k   x -> ks   ñ -> ny
    h -> (dropped, as the base model does)

Texts containing digits are excluded (exclude_reason), since no verified number
reading exists. Punctuation becomes a space; the apostrophe and hyphen are kept
inside words (both are in the kdj vocabulary).
"""

import collections
import re
import unicodedata
from collections.abc import Iterable

TYPOS = {"nngolo": "ngolo", "nngitunga": "ngitunga"}
# Order matters: ng' before ng.
DIGRAPHS = [("ng'", "ŋ"), ("ngʼ", "ŋ"), ("ng", "ŋ"), ("th", "t"), ("ch", "c")]
OOV_MAP = {"f": "p", "v": "w", "z": "s", "q": "k", "x": "ks", "ñ": "ny", "h": ""}
REVIEW_WORDS = {"akidindinnga"}


def normalise(text: str) -> str:
    """Raw text -> lower-case letters, apostrophe, hyphen and single spaces.

    Runs before the sound rules (``to_tokens``).
    """
    s = unicodedata.normalize("NFC", text).lower()
    s = s.replace("’", "'").replace("‘", "'").replace("–", "-").replace("\xa0", " ")
    s = re.sub(r"[^a-zñŋ' \-]", " ", s)  # punctuation, brackets, %, … -> space
    # keep ' and - only inside words
    s = re.sub(r"(?<![a-zñŋ])['\-]|['\-](?![a-zñŋ])", " ", s)
    return " ".join(TYPOS.get(w, w) for w in s.split())


def to_tokens(clean: str) -> str:
    """Normalised text -> string of kdj base symbols."""
    t = clean
    for src, dst in DIGRAPHS:
        t = t.replace(src, dst)
    return "".join(OOV_MAP.get(c, c) for c in t)


def text_to_tokens(text: str) -> str:
    """Raw text -> the token string the model was trained on."""
    return to_tokens(normalise(text))


def exclude_reason(text: str) -> str | None:
    """None if the text can be used for training, else a short reason."""
    if re.search(r"\d", text):
        return "digits"
    if not normalise(text):
        return "empty"
    return None


def report(texts: Iterable[str], vocab: set[str]) -> dict:
    """What the rules did on raw texts.

    ``outside_vocab`` must be empty before training. ``vocab`` is the base
    model's symbol set (``ml/languages/karamojong/base_vocabs.json``).
    """
    texts = list(texts)
    rule_hits: collections.Counter = collections.Counter()
    outside: collections.Counter = collections.Counter()
    excluded: collections.Counter = collections.Counter()
    review: collections.Counter = collections.Counter()
    for raw in texts:
        r = exclude_reason(raw)
        if r:
            excluded[r] += 1
            continue
        n = normalise(raw)
        for w in n.split():
            if w in REVIEW_WORDS:
                review[w] += 1
        for a, b in TYPOS.items():
            rule_hits[f"typo {a}->{b}"] += len(re.findall(rf"\b{a}\b", raw.lower()))
        tmp = n
        for src, dst in DIGRAPHS:
            rule_hits[f"{src}->{dst}"] += tmp.count(src)
            tmp = tmp.replace(src, dst)
        for c in tmp:
            if c in OOV_MAP:
                rule_hits[f"{c}->{OOV_MAP[c] or '(dropped)'}"] += 1
        outside.update(c for c in to_tokens(n) if c not in vocab)
    return {
        "texts": len(texts),
        "excluded": dict(excluded),
        "rule_hits": dict(rule_hits.most_common()),
        "outside_vocab": dict(outside),
        "review_words": dict(review),
    }
