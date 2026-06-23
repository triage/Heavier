"""Tests for the discriminating-token gate in vocabulary fuzzy matching.

These ensure that lexically-close but anatomically-distinct exercises
(e.g. "calf extensions" vs "leg extensions") are not silently snapped.
"""
from vocabulary import fuzzy_match, has_token_coverage, exercise_resolve_name_with_source


def test_calf_extensions_not_snapped_to_leg_extensions():
    names = ["Leg Extension", "Leg Press", "Hamstring Curl"]
    assert fuzzy_match("calf extensions", names) is None


def test_front_squat_not_snapped_to_back_squat():
    names = ["Back Squat", "Goblet Squat"]
    assert fuzzy_match("front squat", names) is None


def test_exact_name_still_resolves():
    names = ["Dumbbell Bench Press", "Barbell Bench Press"]
    assert fuzzy_match("dumbbell bench press", names) == "Dumbbell Bench Press"


def test_typo_within_token_still_resolves():
    # "Dumbball" -> Levenshtein 1 from "Dumbbell"; tokens are covered.
    names = ["Dumbbell Bench Press"]
    assert fuzzy_match("Dumbball bench press", names) == "Dumbbell Bench Press"


def test_token_coverage_accepts_subset_query():
    # Every query token is present in the candidate ("barbell" is extra).
    assert has_token_coverage("bench press", "barbell bench press") is True


def test_token_coverage_rejects_disjoint_anatomy():
    assert has_token_coverage("calf extensions", "leg extension") is False


def test_token_coverage_handles_plurals():
    assert has_token_coverage("calf extensions", "calf extension") is True


def test_resolve_name_returns_unresolved_source_when_no_match():
    # This bypasses the live vocabulary by patching fuzzy_match's input list;
    # exercised more directly above. Here we just confirm the tuple shape.
    name, source = exercise_resolve_name_with_source("")
    assert name is None
    assert source == "unresolved"


def test_token_coverage_handles_spanish_function_words():
    # "de" is shorter than the min-token length and is dropped — no English
    # stopword list needed. "press de banca" tokenizes to ["press", "banca"].
    assert has_token_coverage("press de banca", "press de banca") is True
    assert has_token_coverage("press de banca", "barbell press de banca") is True


def test_token_coverage_handles_german_umlauts():
    # Unicode-aware tokenization keeps non-ASCII letters intact.
    assert has_token_coverage("Übung", "Übungen") is True


def test_token_coverage_handles_japanese():
    # No whitespace boundaries; whole word is one token.
    assert has_token_coverage("ベンチプレス", "ベンチプレス") is True
    assert has_token_coverage("ベンチプレス", "デッドリフト") is False
