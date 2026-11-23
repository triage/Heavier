"""
Integration tests for lift_resolve_params.
These tests hit the real Anthropic API and require ANTHROPIC_API_KEY env var.

Run with: ANTHROPIC_API_KEY=sk-... pytest -m integration
Skip with: pytest -m "not integration"
"""

import os
import pytest

import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from lift_resolve_params_core import resolve_lift_params


ANTHROPIC_API_KEY = os.environ.get("ANTHROPIC_API_KEY")

pytestmark = pytest.mark.integration


def requires_api_key(func):
    """Decorator to skip tests when API key is not available."""
    return pytest.mark.skipif(
        not ANTHROPIC_API_KEY,
        reason="ANTHROPIC_API_KEY environment variable not set"
    )(func)


def resolve(query: str, recent_exercises: list[str] | None = None) -> dict:
    """Helper that runs the pydantic-ai agent and returns a dict for legacy assertions."""
    return resolve_lift_params(
        query=query,
        recent_exercises=recent_exercises,
    ).model_dump()


def assert_numeric_types(result: dict) -> None:
    """Assert that weight, sets, and reps are numeric types (not strings) when present."""
    if result.get("weight") is not None:
        assert isinstance(result["weight"], (int, float)), \
            f"weight should be numeric, got {type(result['weight'])}: {result['weight']}"
    if result.get("sets") is not None:
        assert isinstance(result["sets"], int), \
            f"sets should be int, got {type(result['sets'])}: {result['sets']}"
    if result.get("reps") is not None:
        assert isinstance(result["reps"], int), \
            f"reps should be int, got {type(result['reps'])}: {result['reps']}"


# --- Field splitting (the exercise name must never carry quantities) ---


@requires_api_key
def test_reps_and_weight_without_a_set_count():
    """The reported failure: the whole utterance came back as the exercise name.

    "<exercise> <N> reps at <W> pounds" states reps and weight but no set count.
    Deliberately not added to the prompt as an example — the point of this test
    is whether the model splits an unexemplified shape correctly, so showing it
    the answer would make the test vacuous.
    """
    result = resolve("Close grip cable Row 12 reps at 143 pounds")

    assert_numeric_types(result)
    assert result["reps"] == 12, f"Expected reps=12, got {result['reps']}"
    assert result["weight"] == 143, f"Expected weight=143, got {result['weight']}"
    assert result["exercise"].lower() == "close grip cable row", \
        f"Expected the exercise name alone, got {result['exercise']!r}"
    # No set count is stated, and the prompt forbids inferring numbers.
    assert result["sets"] is None, f"Expected sets=None, got {result['sets']}"


@requires_api_key
def test_exercise_name_never_contains_quantities():
    """The general property behind the bug, across orderings and languages."""
    queries = [
        "Close grip cable Row 12 reps at 143 pounds",
        "3 sets of 10 bench press at 225 lbs",
        "Kreuzheben, 3 Sätze von 5 bei 150 Kilo",
        "Press de banca, 2 series de 8 a 100 kilos",
        "ベンチプレス、2セット、10回、80キロ",
    ]
    for query in queries:
        name = resolve(query)["exercise"]

        assert name is not None, f"No exercise extracted from {query!r}"
        assert not any(character.isdigit() for character in name), \
            f"Exercise name {name!r} still carries a number, from {query!r}"
        assert len(name) < len(query), \
            f"Exercise name {name!r} is the whole utterance, from {query!r}"


# --- Written number tests (the original bug) ---


@requires_api_key
def test_written_numbers_all_fields():
    """Word-form numbers like 'one' and 'nine' should be converted to integers."""
    result = resolve("Close grip cable row one set of nine reps at 158 pounds")

    assert_numeric_types(result)
    assert result["sets"] == 1, f"Expected sets=1, got {result['sets']}"
    assert result["reps"] == 9, f"Expected reps=9, got {result['reps']}"
    assert result["weight"] == 158, f"Expected weight=158, got {result['weight']}"
    assert result["exercise"] is not None


@requires_api_key
def test_written_numbers_large():
    """Larger written numbers like 'twelve' and 'twenty' should parse correctly."""
    result = resolve("Bench press twenty reps at 135 pounds")

    assert_numeric_types(result)
    assert result["reps"] == 20, f"Expected reps=20, got {result['reps']}"
    assert result["weight"] == 135, f"Expected weight=135, got {result['weight']}"


@requires_api_key
def test_mixed_written_and_digit_numbers():
    """Mix of written and digit numbers should all resolve to integers."""
    result = resolve("Deadlift two sets of 5 at 315 pounds")

    assert_numeric_types(result)
    assert result["sets"] == 2, f"Expected sets=2, got {result['sets']}"
    assert result["reps"] == 5, f"Expected reps=5, got {result['reps']}"
    assert result["weight"] == 315, f"Expected weight=315, got {result['weight']}"


# --- Standard digit input tests ---


@requires_api_key
def test_standard_digit_input():
    """Standard numeric input should parse correctly."""
    result = resolve("I did deadlift, 1 set of 10 at 225 pounds")

    assert_numeric_types(result)
    assert result["weight"] == 225
    assert result["sets"] == 1
    assert result["reps"] == 10
    assert result["exercise"] is not None


@requires_api_key
def test_no_exercise_name():
    """Input without an exercise name should return exercise as null."""
    result = resolve("2 sets of 10 at 300 pounds")

    assert_numeric_types(result)
    assert result["weight"] == 300
    assert result["sets"] == 2
    assert result["reps"] == 10
    assert result["exercise"] is None


@requires_api_key
def test_partial_info_reps_only():
    """Input with only reps and exercise should leave other fields null."""
    result = resolve("5 reps of barbell bench press")

    assert_numeric_types(result)
    assert result["reps"] == 5
    assert result["weight"] is None
    assert result["exercise"] is not None


# --- Garbled voice input tests ---


@requires_api_key
def test_garbled_wraps_means_reps_no_number():
    """'wraps' without a number should result in null reps, not a guess."""
    result = resolve("Bench press at wraps")

    assert_numeric_types(result)
    assert result["reps"] is None, "Should not guess reps when no number is stated"
    assert result["exercise"] is not None


@requires_api_key
def test_voice_garbled_exercise_name():
    """Garbled exercise names should still resolve to something reasonable."""
    result = resolve("Let's pull down, 2 sets of 10 at 300 pounds")

    assert_numeric_types(result)
    assert result["weight"] == 300
    assert result["sets"] == 2
    assert result["reps"] == 10
    assert result["exercise"] is not None


# --- Recent exercises context tests ---


@requires_api_key
def test_recent_exercises_context_helps_matching():
    """Providing recent exercises should help the LLM match garbled names."""
    result = resolve(
        "we dealt fly 3 sets of 12 at 20 pounds",
        recent_exercises=["rear delt fly", "bench press", "squat"],
    )

    assert_numeric_types(result)
    assert result["sets"] == 3
    assert result["reps"] == 12
    assert result["weight"] == 20
    # The exercise should match to "rear delt fly" from recent exercises
    assert result["exercise"] is not None
    assert "delt" in result["exercise"].lower() or "fly" in result["exercise"].lower(), \
        f"Expected exercise to match 'rear delt fly', got '{result['exercise']}'"


# --- Bodyweight exercise tests ---


@requires_api_key
def test_bodyweight_pullups():
    """Pull-ups should be identified as a bodyweight exercise with no weight."""
    result = resolve("10 pull-ups")

    assert_numeric_types(result)
    assert result["reps"] == 10
    assert result["isBodyweight"] is True, \
        f"Expected isBodyweight=True for pull-ups, got {result.get('isBodyweight')}"
    assert result["weight"] is None, \
        f"Expected weight=None for bodyweight exercise, got {result['weight']}"
    assert result["exercise"] is not None


@requires_api_key
def test_bodyweight_pushups():
    """Push-ups should be identified as a bodyweight exercise."""
    result = resolve("3 sets of 15 push-ups")

    assert_numeric_types(result)
    assert result["sets"] == 3
    assert result["reps"] == 15
    assert result["isBodyweight"] is True, \
        f"Expected isBodyweight=True for push-ups, got {result.get('isBodyweight')}"
    assert result["weight"] is None


@requires_api_key
def test_bodyweight_dips():
    """Dips without weight should be identified as bodyweight."""
    result = resolve("Dips 4 sets of 12")

    assert_numeric_types(result)
    assert result["sets"] == 4
    assert result["reps"] == 12
    assert result["isBodyweight"] is True, \
        f"Expected isBodyweight=True for dips, got {result.get('isBodyweight')}"


@requires_api_key
def test_weighted_exercise_not_bodyweight():
    """Exercises with weight should not be marked as bodyweight."""
    result = resolve("Bench press 3 sets of 8 at 185 pounds")

    assert_numeric_types(result)
    assert result["isBodyweight"] is False, \
        f"Expected isBodyweight=False for bench press, got {result.get('isBodyweight')}"
    assert result["weight"] == 185


@requires_api_key
def test_weighted_dips_not_bodyweight():
    """Dips with added weight should not be marked as bodyweight."""
    result = resolve("Weighted dips 3 sets of 8 at 45 pounds")

    assert_numeric_types(result)
    assert result["isBodyweight"] is False, \
        f"Expected isBodyweight=False for weighted dips, got {result.get('isBodyweight')}"
    assert result["weight"] == 45


# --- Garbled input detection tests ---


@requires_api_key
def test_badly_garbled_input_detected():
    """Badly garbled Siri input should be flagged as inputUnclear."""
    result = resolve("Play some squat of my Mexican 180 pounds")

    assert result["inputUnclear"] is True, \
        f"Expected inputUnclear=True for badly garbled input, got {result.get('inputUnclear')}"


@requires_api_key
def test_badly_garbled_nonsense_input_detected():
    """Badly garbled Siri input should be flagged as inputUnclear."""
    result = resolve("sadfjkl asjklsd fjkl 123 dkdkd")

    assert result["inputUnclear"] is True, \
        f"Expected inputUnclear=True for badly garbled input, got {result.get('inputUnclear')}"



@requires_api_key
def test_clear_input_not_flagged():
    """Clear, well-formed input should not be flagged as unclear."""
    result = resolve("Bench press 3 sets of 10 at 185 pounds")

    assert_numeric_types(result)
    assert result["inputUnclear"] is False, \
        f"Expected inputUnclear=False for clear input, got {result.get('inputUnclear')}"


@requires_api_key
def test_minor_garble_not_flagged():
    """Minor Siri misrecognitions that are still understandable should not be flagged."""
    result = resolve("Let's pull down 2 sets of 10 at 150 pounds")

    assert_numeric_types(result)
    assert result["inputUnclear"] is False, \
        f"Expected inputUnclear=False for minor garble, got {result.get('inputUnclear')}"


# --- Spoken weight units ---


@requires_api_key
def test_spoken_kilograms_return_kg_units():
    """An explicitly spoken unit comes back as weightUnits, and the weight is not converted."""
    result = resolve("Bench press 3 sets of 8 at 20 kilograms")

    assert result["weight"] == 20, f"Expected weight=20 (unconverted), got {result['weight']}"
    assert result["weightUnits"] == "kg", f"Expected weightUnits='kg', got {result['weightUnits']!r}"


@requires_api_key
def test_spoken_pounds_return_lb_units():
    result = resolve("Deadlift 1 set of 5 at 225 pounds")

    assert result["weight"] == 225
    assert result["weightUnits"] == "lb", f"Expected weightUnits='lb', got {result['weightUnits']!r}"


@requires_api_key
def test_unspoken_units_return_null():
    """No unit spoken means no unit returned — the client falls back to the user's setting."""
    result = resolve("Lat pull down 3 sets of 10 at 120")

    assert result["weight"] == 120
    assert result["weightUnits"] is None, f"Expected weightUnits=None, got {result['weightUnits']!r}"


@requires_api_key
@pytest.mark.parametrize("query, weight, units", [
    ("Press de banca, 3 series de 8 a 60 kilos", 60, "kg"),
    ("Kreuzheben, 3 Sätze von 5 bei 225 Pfund", 225, "lb"),
    ("Développé couché, 3 séries de 8 à 100 livres", 100, "lb"),
    ("スクワット、3セット、5回、100キロ", 100, "kg"),
    ("Жим лёжа, 3 подхода по 8, 70 кг", 70, "kg"),
])
def test_spoken_units_in_other_languages(query, weight, units):
    """Units spoken in any language map to the language-neutral lb/kg codes."""
    result = resolve(query)

    assert result["weight"] == weight, f"Expected weight={weight} (unconverted), got {result['weight']}"
    assert result["weightUnits"] == units, f"Expected weightUnits={units!r}, got {result['weightUnits']!r}"


@requires_api_key
def test_unspoken_units_in_another_language_return_null():
    """Speaking a metric-country language is not a spoken unit."""
    result = resolve("Kreuzheben, 3 Sätze von 5 bei 140")

    assert result["weightUnits"] is None, f"Expected weightUnits=None, got {result['weightUnits']!r}"


# --- name_corrections: the user's learned Siri mishearings ---

from name_corrections import NameCorrection  # noqa: E402


@requires_api_key
@pytest.mark.parametrize(
    "query, heard, expected",
    [
        ("drag curls 3 sets of 10 at 40", "drag curl", "Leg Curl"),
        ("Bein Bäuger, 3 Sätze von 10 bei 40", "Bein Bäuger", "Beinbeuger"),
        ("pres de manca, 2 series de 8 a 100", "pres de manca", "Press de banca"),
        ("レッグカーブ、2セット、10回、40キロ", "レッグカーブ", "レッグカール"),
    ],
)
def test_name_correction_is_applied(query, heard, expected):
    result = resolve_lift_params(
        query=query,
        recent_exercises=[],
        name_corrections=[NameCorrection(heard=heard, exercise=expected)],
    )
    assert result.exercise is not None
    assert result.exercise.casefold() in {expected.casefold(), heard.casefold()}, result.exercise


@requires_api_key
def test_name_correction_is_not_applied_to_a_different_exercise():
    result = resolve_lift_params(
        query="bicep curl 3 sets of 10 at 20",
        recent_exercises=[],
        name_corrections=[NameCorrection(heard="drag curl", exercise="Leg Curl")],
    )
    assert result.exercise is not None
    assert "leg" not in result.exercise.casefold()


# --- exercise_view (the exercise the user has open in the app) ---


def resolve_viewing(query: str, exercise_view: str) -> dict:
    return resolve_lift_params(query=query, exercise_view=exercise_view).model_dump()


@requires_api_key
@pytest.mark.parametrize("query, exercise_view", [
    ("3 sets of 10 at 100", "Incline Dumbbell Press"),
    ("3 series de 10 a 100", "Press de banca"),
    ("3 Sätze à 10 mit 100", "Bankdrücken"),
    ("100キロで10回3セット", "ベンチプレス"),
])
def test_input_without_exercise_uses_exercise_view(query, exercise_view):
    result = resolve_viewing(query, exercise_view)

    assert result["exercise"] == exercise_view, \
        f"Expected the exercise on screen {exercise_view!r}, got {result['exercise']!r}"
    assert result["reps"] == 10
    assert result["sets"] == 3
    assert result["weight"] == 100


@requires_api_key
@pytest.mark.parametrize("query, exercise_view", [
    ("Rear delt flies 3 sets of 12 at 15", "Reverse Pec Deck"),
    ("Sentadilla 3 series de 5 a 100 kilos", "Press de banca"),
    ("Kreuzheben 3 Sätze von 5 bei 150 Kilo", "Bankdrücken"),
])
def test_named_different_exercise_is_not_forced_onto_exercise_view(query, exercise_view):
    result = resolve_viewing(query, exercise_view)

    assert result["exercise"] is not None
    assert result["exercise"].casefold() != exercise_view.casefold(), \
        f"{query!r} names another exercise but was mapped to {exercise_view!r}"


@requires_api_key
@pytest.mark.parametrize("query, exercise_view", [
    ("We are delt fly 3 sets of 12 at 15", "Rear Delt Fly"),
    ("Press de vanca 3 series de 8 a 60", "Press de banca"),
])
def test_mishearing_of_exercise_view_maps_to_it(query, exercise_view):
    result = resolve_viewing(query, exercise_view)

    assert result["exercise"] == exercise_view, \
        f"Expected {exercise_view!r}, got {result['exercise']!r}"
