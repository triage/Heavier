from __future__ import annotations

import re
import threading
import time
from typing import Callable

# firebase_admin.firestore and rapidfuzz are imported inside the functions that
# need them, not at module scope. `main.py` imports every function module into
# every deployed function, so a module-level import here is resident memory in
# functions that never touch the vocabulary — and these functions were already
# exceeding their limit (see `shared_params.FUNCTION_MEMORY`).
#
# Measured saving today is only ~3 MiB, because grpc — the bulk of the
# firestore client — still arrives via `firebase_functions.firestore_fn` in
# history_analysis_worker, which needs it at module scope for its trigger
# decorator. Splitting that worker into its own codebase would let this
# deferral pay out in full.
#
# `from __future__ import annotations` above keeps the firestore annotation
# below from being evaluated at import time.

MINIMUM_FUZZY_SCORE = 70


class Constants:
    # How long one instance reuses the vocabulary document before reading it
    # again. Every Siri name resolution that reaches the vocabulary used to
    # read the whole document; names are added rarely, and a name added on
    # another instance only needs to reach this one before the next workout.
    CACHE_TTL_SECONDS = 300.0


# Guards `_cached`: (when it was read, its `exercises`), or None before the first read.
_cache_lock = threading.Lock()
_cached: tuple[float, list[str] | None] | None = None


def _reset_cache() -> None:
    """Drop the cached vocabulary. Also used after this instance adds a name."""
    global _cached
    with _cache_lock:
        _cached = None


def vocabulary_document() -> firestore.DocumentReference:
    from firebase_admin import firestore

    db = firestore.client()
    return db.collection("vocabulary").document("vocabulary")

def vocabulary_get_exercises(*, clock: Callable[[], float] = time.monotonic) -> list[str] | None:
    """The vocabulary's exercise names, cached per instance for `Constants.CACHE_TTL_SECONDS`.

    A failed read raises, as before, and is not cached.
    """
    global _cached
    now = clock()
    with _cache_lock:
        cached = _cached
    if cached is not None and now - cached[0] < Constants.CACHE_TTL_SECONDS:
        return list(cached[1]) if cached[1] is not None else None
    exercises = vocabulary_document().get().to_dict().get("exercises")
    with _cache_lock:
        _cached = (now, exercises)
    return list(exercises) if exercises is not None else None

def vocabulary_add_exercise(exercise: str) -> None:
    from firebase_admin import firestore

    vocabulary_document().update({"exercises": firestore.ArrayUnion([exercise])})
    # This instance sees the new name on its next lookup; others within the TTL.
    _reset_cache()

# Apostrophes (ASCII and curly) are stripped before tokenization so that
# "let's" becomes one token "lets" instead of splitting into ["let", "s"].
# Without this, contractions left a stray single-letter token that the gate
# couldn't cover. No length filter is applied — Japanese single-kana words
# and other short CJK tokens are legitimate exercise names.
_APOSTROPHES = "'’"

def _tokenize(text: str) -> list[str]:
    """Lowercase, strip apostrophes, then split on any non-letter (Unicode-aware).

    Uses `[^\\W\\d_]+` so Spanish accents, German umlauts, and Japanese kana
    or kanji (including single characters) are all preserved.
    """
    cleaned = text.lower().translate({ord(c): None for c in _APOSTROPHES})
    return re.findall(r"[^\W\d_]+", cleaned, flags=re.UNICODE)

def _tolerance(a: str, b: str) -> int:
    """Allowed Levenshtein distance between two tokens, scaled by min length.

    A length-aware threshold keeps short anatomical words (calf/leg, front/back)
    strictly disjoint while permitting voice typos and inflection (extension /
    extensions, Übung / Übungen via the substring path below).
    """
    return max(1, min(len(a), len(b)) // 4)

def has_token_coverage(query: str, candidate: str) -> bool:
    """Every query token (after dropping <3-char function words) must be covered
    by some candidate token: equal, substring (when the longer is >=4 chars),
    or Levenshtein distance within the length-scaled tolerance.

    Asymmetric on purpose: the query may have FEWER tokens than the candidate
    ("bench press" matches "barbell bench press") but every query token must
    appear in the candidate ("calf extensions" does NOT match "leg extension").
    """
    from rapidfuzz.distance import Levenshtein

    query_tokens = _tokenize(query)
    candidate_tokens = _tokenize(candidate)
    if not query_tokens:
        return True
    if not candidate_tokens:
        return False
    for qt in query_tokens:
        covered = False
        for ct in candidate_tokens:
            if qt == ct:
                covered = True
                break
            if len(qt) >= 4 and qt in ct:
                covered = True
                break
            if len(ct) >= 4 and ct in qt:
                covered = True
                break
            if Levenshtein.distance(qt, ct) <= _tolerance(qt, ct):
                covered = True
                break
        if not covered:
            return False
    return True

def exercise_resolve_name(query: str) -> str | None:
    name, _ = exercise_resolve_name_with_source(query)
    return name

def exercise_resolve_name_with_source(query: str) -> tuple[str | None, str]:
    """Resolve a query against the vocabulary.

    Returns (name, source) where source is one of:
      - "exact_vocab" — case-insensitive or word-order-invariant exact match
      - "fuzzy_vocab" — rapidfuzz match that passed the token-coverage gate
      - "unresolved"  — no acceptable match
    """
    if not query:
        return None, "unresolved"

    names: list[str] = vocabulary_get_exercises() or []

    query_lower = query.lower()
    for name in names:
        if name.lower() == query_lower:
            return name, "exact_vocab"

    query_words = sorted(query_lower.split())
    for name in names:
        if sorted(name.lower().split()) == query_words:
            return name, "exact_vocab"

    fuzzy = fuzzy_match(query, names)
    if fuzzy:
        return fuzzy, "fuzzy_vocab"

    return None, "unresolved"

def fuzzy_match(query: str, names: [str]) -> str | None:
    from rapidfuzz import process, fuzz

    # Normalize both query and names to lowercase for matching
    query_lower = query.lower()
    names_lower = [name.lower() for name in names]

    # Create a mapping from lowercase to original names
    lowercase_to_original = {name.lower(): name for name in names}

    found = process.extractOne(query_lower, names_lower, scorer=fuzz.token_sort_ratio)

    if not found:
        return None

    match_lower, score = found[0], found[1]
    match_original = lowercase_to_original.get(match_lower, match_lower)

    if score < MINIMUM_FUZZY_SCORE:
        return None

    if not has_token_coverage(query_lower, match_lower):
        return None

    return match_original
