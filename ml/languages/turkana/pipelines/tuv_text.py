"""Loader for the Turkana text rules on the training side.

The rules themselves live in ``tts_service/text/turkana.py``, the one home that
training and serving share. On Modal that file is added to the image as
``/root/turkana_rules.py`` (see ``tuv_pipeline.py``); on a machine with a clone
of the repo it is imported from the repo. ``base_vocabs.json`` is read from
``/root`` on Modal, or from ``ml/languages/turkana/`` in the repo.
"""

import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
try:
    import turkana_rules as _r  # on Modal
except ImportError:  # in a clone of the repo
    sys.path.insert(0, os.path.abspath(os.path.join(HERE, "..", "..", "..", "..")))
    from tts_service.text import turkana as _r

DIGRAPHS, INIT_FROM, has_digit, to_tokens = (
    _r.DIGRAPHS,
    _r.INIT_FROM,
    _r.has_digit,
    _r.to_tokens,
)

_VOCAB = (
    "/root/base_vocabs.json"
    if os.path.exists("/root/base_vocabs.json")
    else os.path.join(HERE, "..", "base_vocabs.json")
)
with open(_VOCAB, encoding="utf-8") as _f:
    BASE_VOCAB = {k: set(v) for k, v in json.load(_f).items()}


def extra_symbols(base: str, corpus_tokens: str) -> list[str]:
    """Symbols the corpus needs that the ``base`` voice cannot write."""
    return _r.extra_symbols(BASE_VOCAB[base], corpus_tokens, base)
