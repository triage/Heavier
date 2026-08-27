"""Unit tests for the deterministic salvage layer.

No API key needed — `salvage` is pure regex work over the raw query and the
model's (here, hand-built) output.
"""
import pytest

from lift_params_salvage import (
    extract_reps,
    extract_sets,
    extract_weight,
    name_looks_unparsed,
    salvage,
    strip_quantities,
)
from lift_resolve_params_core import LiftParams


# --- The reported bug -------------------------------------------------------


def test_whole_utterance_returned_as_name_is_split_into_fields():
    """The model echoed the input back as the exercise name; recover the fields."""
    query = "Close grip cable Row 12 reps at 143 pounds"
    unparsed = LiftParams(exercise=query)

    result = salvage(unparsed, query)

    assert result.exercise == "Close grip cable Row"
    assert result.reps == 12
    assert result.weight == 143
    assert result.sets is None


def test_partially_parsed_name_is_cleaned_without_losing_words():
    query = "close grip cable row 12 reps at 143"
    result = salvage(LiftParams(exercise="close grip cable row 12 reps", reps=12), query)

    assert result.exercise == "close grip cable row"
    assert result.reps == 12
    assert result.weight is None, "143 has no unit, so it is not a weight"


# --- Field extraction -------------------------------------------------------


@pytest.mark.parametrize("query,expected", [
    ("12 reps at 143 pounds", 12),
    ("bench press for 8 rep", 8),
    ("3 sets of 10 bench press", 10),
    ("ベンチプレス、2セット、10回、80キロ", 10),
    ("Press de banca, 2 series de 8 a 100 kilos", 8),
    ("bench press at wraps", None),
])
def test_extract_reps(query, expected):
    assert extract_reps(query) == expected


@pytest.mark.parametrize("query,expected", [
    ("3 sets of 10", 3),
    ("12 reps at 143 pounds", None),
    ("Kreuzheben, 3 Sätze von 5 bei 150 Kilo", 3),
    ("ベンチプレス、2セット、10回、80キロ", 2),
])
def test_extract_sets(query, expected):
    assert extract_sets(query) == expected


@pytest.mark.parametrize("query,expected", [
    ("at 143 pounds", 143),
    ("at 225 lbs", 225),
    ("bei 150 Kilo", 150),
    ("80キロ", 80),
    ("at 62.5 kg", 62.5),
    ("12 reps", None),
])
def test_extract_weight(query, expected):
    assert extract_weight(query) == expected


# --- Name cleaning ----------------------------------------------------------


@pytest.mark.parametrize("name,expected", [
    ("Close grip cable Row 12 reps at 143 pounds", "Close grip cable Row"),
    ("3 sets of 10 bench press at 225 lbs", "bench press"),
    ("I did deadlift, 1 set of 10 at 225 pounds", "I did deadlift"),
    ("ベンチプレス、2セット、10回、80キロ", "ベンチプレス"),
])
def test_strip_quantities(name, expected):
    assert strip_quantities(name) == expected


@pytest.mark.parametrize("name", [
    "close grip cable row",
    "45 degree back extension",   # a number, but no quantity keyword
    "ベンチプレス",
])
def test_clean_names_are_left_alone(name):
    assert not name_looks_unparsed(name)
    assert salvage(LiftParams(exercise=name), name).exercise == name


def test_number_in_name_survives_when_the_name_is_cleaned():
    """Stripping a rep phrase must not take the exercise's own number with it."""
    query = "45 degree back extension for 12 reps"
    result = salvage(LiftParams(exercise=query), query)

    assert result.exercise == "45 degree back extension"
    assert result.reps == 12


# --- Conservatism -----------------------------------------------------------


def test_model_values_are_never_overwritten():
    """Written-out numbers are the model's job; the regex must not second-guess it."""
    query = "Close grip cable row one set of nine reps at 158 pounds"
    parsed = LiftParams(
        exercise="close grip cable row", weight=158, sets=1, reps=9,
    )

    result = salvage(parsed, query)

    assert result == parsed


def test_missing_numbers_are_not_invented():
    query = "Bench press at wraps"
    result = salvage(LiftParams(exercise="bench press"), query)

    assert result.reps is None
    assert result.sets is None
    assert result.weight is None
    assert result.exercise == "bench press"


def test_bodyweight_exercise_keeps_null_weight():
    query = "3 sets of 15 push-ups"
    result = salvage(
        LiftParams(exercise="push-up", sets=3, reps=15, isBodyweight=True), query
    )

    assert result.weight is None


def test_empty_name_after_stripping_keeps_the_original():
    result = salvage(LiftParams(exercise="12 reps at 143 pounds"), "12 reps at 143 pounds")

    assert result.exercise == "12 reps at 143 pounds"
    assert result.reps == 12
    assert result.weight == 143


def test_input_is_not_mutated():
    query = "cable row 12 reps"
    parsed = LiftParams(exercise=query)

    salvage(parsed, query)

    assert parsed.exercise == query
    assert parsed.reps is None
