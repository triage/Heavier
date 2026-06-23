import re

from firebase_admin import firestore
from rapidfuzz import process, fuzz
from rapidfuzz.distance import Levenshtein

MINIMUM_FUZZY_SCORE = 70

# Tokens that carry no discriminating signal in exercise names. Anything else
# in the query must be present (verbatim or near-homophone) in the candidate
# before a fuzzy snap is accepted — this is what stops "calf extensions" from
# being snapped to "leg extensions".
_STOPWORDS = {
    "of", "with", "the", "a", "an", "and", "to", "on", "in", "for", "from",
    "at", "by"
}

def vocabulary_document() -> firestore.DocumentReference:
    db = firestore.client()
    return db.collection("vocabulary").document("vocabulary")

def vocabulary_get_exercises() -> [str]:
    return vocabulary_document().get().to_dict().get("exercises")

def vocabulary_add_exercise(exercise: str) -> None:
    vocabulary_document().update({"exercises": firestore.ArrayUnion([exercise])})

def _tokenize(text: str) -> list[str]:
    """Lowercase, split into alpha tokens, strip simple plurals."""
    tokens = re.findall(r"[a-z]+", text.lower())
    normalized = []
    for token in tokens:
        if len(token) > 3 and token.endswith("s"):
            token = token[:-1]
        normalized.append(token)
    return normalized

def has_token_coverage(query: str, candidate: str) -> bool:
    """Every non-stopword query token must appear in the candidate (verbatim
    or within Levenshtein distance 1 of some candidate token). Prevents fuzzy
    snaps when the discriminating word differs (e.g. "calf" vs "leg").
    """
    query_tokens = [t for t in _tokenize(query) if t not in _STOPWORDS]
    candidate_tokens = set(_tokenize(candidate))
    if not query_tokens:
        return True
    for qt in query_tokens:
        if qt in candidate_tokens:
            continue
        if any(Levenshtein.distance(qt, ct) <= 1 for ct in candidate_tokens):
            continue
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
