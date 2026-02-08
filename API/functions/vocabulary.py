from firebase_admin import firestore
from rapidfuzz import process, fuzz

MINIMUM_FUZZY_SCORE = 70

def vocabulary_document() -> firestore.DocumentReference:
    db = firestore.client()
    return db.collection("vocabulary").document("vocabulary")

def vocabulary_get_exercises() -> [str]:
    return vocabulary_document().get().to_dict().get("exercises")

def vocabulary_add_exercise(exercise: str) -> None:
    vocabulary_document().update({"exercises": firestore.ArrayUnion([exercise])})

def exercise_resolve_name(query: str) -> str | None:
    names: list[str] = vocabulary_get_exercises()

    # Find an exact match (case-insensitive)
    query_lower = query.lower()
    for name in names:
        if name.lower() == query_lower:
            return name  # Return the original casing from vocabulary

    # Try word-order-invariant match: same words, different order
    query_words = sorted(query_lower.split())
    for name in names:
        if sorted(name.lower().split()) == query_words:
            return name

    return fuzzy_match(query, names)

def fuzzy_match(query: str, names: [str]) -> str | None:
    # Normalize both query and names to lowercase for matching
    query_lower = query.lower()
    names_lower = [name.lower() for name in names]

    # Create a mapping from lowercase to original names
    lowercase_to_original = {name.lower(): name for name in names}

    found = process.extractOne(query_lower, names_lower, scorer=fuzz.token_sort_ratio)

    if not found:
        return None  # Handle the case where no match is found

    match_lower, score = found[0], found[1]
    # Get the original casing from our mapping
    match_original = lowercase_to_original.get(match_lower, match_lower)

    if score >= MINIMUM_FUZZY_SCORE:
        return match_original
    else:
        return None
