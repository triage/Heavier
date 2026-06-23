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


def test_token_coverage_handles_spanish_with_function_words():
    # "de" is kept (no length filter) and appears in both sides → gate passes.
    # No per-language stopword list needed.
    assert has_token_coverage("press de banca", "press de banca") is True
    assert has_token_coverage("press de banca", "barbell press de banca") is True


def test_token_coverage_handles_german_umlauts():
    # Unicode-aware tokenization keeps non-ASCII letters intact.
    assert has_token_coverage("Übung", "Übungen") is True


def test_token_coverage_handles_japanese():
    # No whitespace boundaries; whole word is one token.
    assert has_token_coverage("ベンチプレス", "ベンチプレス") is True
    assert has_token_coverage("ベンチプレス", "デッドリフト") is False


def test_token_coverage_handles_short_cjk_names():
    # 懸垂 (pull-up), 深蹲 (Chinese squat), and single-kana names like ス
    # are all preserved because there is no minimum length filter.
    assert has_token_coverage("懸垂", "懸垂") is True
    assert has_token_coverage("懸垂", "深蹲") is False
    assert has_token_coverage("ス", "ス") is True


def test_token_coverage_distinguishes_push_up_from_push_press():
    # "up" is a meaningful short token; dropping it would let "push up"
    # incorrectly snap to "push press".
    assert has_token_coverage("push up", "push press") is False
    assert has_token_coverage("push up", "push-up") is True


def test_tokenize_strips_apostrophes():
    # "let's" becomes one token "lets" (not ["let", "s"]) so contractions
    # don't leave a stray single-letter token the gate can't cover.
    from vocabulary import _tokenize
    assert _tokenize("let's") == ["lets"]
    assert _tokenize("don’t") == ["dont"]
