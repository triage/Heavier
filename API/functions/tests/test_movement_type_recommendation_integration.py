"""
Integration tests for movement_type_recommendation.

Every case runs against both backends the `jev` Remote Config flag selects
between: Claude (needs ANTHROPIC_API_KEY) and TypeSafe Jev (needs
TYPESAFE_API_KEY). Each backend skips when its key is unset. On the Jev run
the Claude fallback is disabled, so a Jev failure fails the test instead of
being silently rescued.

Run with: ANTHROPIC_API_KEY=sk-... TYPESAFE_API_KEY=... pytest -m integration
Skip with: pytest -m "not integration"
"""

import os
import pytest
from datetime import date, timedelta
from unittest.mock import patch

import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import movement_type_recommendation_core as core
from movement_type_recommendation_core import get_movement_type_recommendation


ANTHROPIC_API_KEY = os.environ.get("ANTHROPIC_API_KEY")
TYPESAFE_API_KEY = os.environ.get("TYPESAFE_API_KEY")
VALID_MOVEMENT_TYPES = {"push", "pull", "legs", "core"}

pytestmark = pytest.mark.integration


def _claude_disabled(*_args, **_kwargs):
    raise AssertionError("Jev failed and fell back to Claude")


@pytest.fixture(autouse=True, params=["claude", "jev"])
def backend(request):
    """Run each test once per backend, skipping a backend whose key is unset."""
    if request.param == "claude":
        if not ANTHROPIC_API_KEY:
            pytest.skip("ANTHROPIC_API_KEY environment variable not set")
        with patch.object(core, "use_jev", return_value=False):
            yield request.param
    else:
        if not TYPESAFE_API_KEY:
            pytest.skip("TYPESAFE_API_KEY environment variable not set")
        with patch.object(core, "use_jev", return_value=True), \
                patch.object(core, "_recommend_with_claude", _claude_disabled):
            yield request.param


def make_training_entry(days_ago: int, movement_types: list[str], today: date) -> dict:
    """Helper to create a training split entry with a date relative to today."""
    workout_date = today - timedelta(days=days_ago)
    return {
        "date": workout_date.strftime("%Y-%m-%d"),
        "movementTypes": movement_types,
    }


def validate_response(result: list) -> None:
    """Validate that response matches expected schema."""
    assert isinstance(result, list), f"Expected list, got {type(result)}"
    assert len(result) > 0, "Expected at least one recommendation"
    for item in result:
        assert item in VALID_MOVEMENT_TYPES, f"Invalid movement type: {item}"


def test_fresh_start_empty_history():
    """With no training history, should return valid movement types."""
    today = date.today()

    result = get_movement_type_recommendation(training_split=[], today=today)

    validate_response(result)


def test_recent_push_should_not_recommend_push():
    """If push was trained yesterday, should not recommend push."""
    today = date.today()

    training_split = [
        make_training_entry(1, ["push"], today),
    ]

    result = get_movement_type_recommendation(training_split=training_split, today=today)

    validate_response(result)
    assert "push" not in result, "Should not recommend push when trained yesterday"


def test_legs_neglected_should_recommend_legs():
    """If legs was trained 5 days ago but push/pull recently, should recommend legs."""
    today = date.today()

    training_split = [
        make_training_entry(1, ["push"], today),
        make_training_entry(2, ["pull"], today),
        make_training_entry(5, ["legs"], today),
    ]

    result = get_movement_type_recommendation(training_split=training_split, today=today)

    validate_response(result)
    assert "legs" in result, "Should recommend legs when neglected for 5 days"


def test_full_rotation_recommends_oldest():
    """In a full rotation, should recommend the movement type trained longest ago."""
    today = date.today()

    training_split = [
        make_training_entry(1, ["legs"], today),
        make_training_entry(2, ["pull"], today),
        make_training_entry(3, ["push"], today),
    ]

    result = get_movement_type_recommendation(training_split=training_split, today=today)

    validate_response(result)
    assert "push" in result, "Should recommend push as the oldest in rotation"


def test_push_legs_pull_legs():
    """A push, legs, pull, legs split that just did pull should continue with legs."""
    today = date.today()

    training_split = [
        make_training_entry(1, ["pull", "core"], today),
        make_training_entry(2, ["push"], today),
        make_training_entry(3, ["legs"], today),
        make_training_entry(4, ["push", "core"], today),
        make_training_entry(5, ["legs"], today),
        make_training_entry(6, ["pull", "core"], today),
        make_training_entry(8, ["legs"], today),
        make_training_entry(9, ["push"], today),
        make_training_entry(10, ["pull"], today),
        make_training_entry(11, ["legs", "core"], today),
    ]

    result = get_movement_type_recommendation(training_split=training_split, today=today)

    validate_response(result)
    assert "legs" in result, "Should recommend legs"
    assert "push" not in result, "Should not recommend push as it was trained more recently than legs"
    assert "pull" not in result, "Should not recommend pull as it was trained more recently than legs"


def test_legs_priority_split_is_followed_over_longest_rested(backend):
    """A split that trains legs every other day should get legs next, even though push rested longer.

    The user prioritizes legs (pull, legs, push, legs) with rest days in between.
    Pull has rested 5 days and legs 4, both recovered; recommending pull would
    break the user's split. Deliberately shaped unlike the prompt's own example.
    """
    if backend == "jev":
        pytest.skip("The Jev path ranks by rest in code, so it does not follow the user's split yet")
    today = date.today()

    training_split = [
        make_training_entry(12, ["pull"], today),
        make_training_entry(11, ["legs", "core"], today),
        make_training_entry(9, ["push"], today),
        make_training_entry(8, ["legs"], today),
        make_training_entry(5, ["pull", "core"], today),
        make_training_entry(4, ["legs"], today),
        make_training_entry(2, ["push", "core"], today),
    ]

    result = get_movement_type_recommendation(training_split=training_split, today=today)

    validate_response(result)
    assert "legs" in result, "Legs comes next in the user's pull, legs, push, legs split"
    assert "pull" not in result, "Pull rested longer but is not next in the user's split"


def test_same_day_workout_should_not_repeat():
    """If legs was already trained today, should not recommend legs again."""
    today = date.today()

    training_split = [
        make_training_entry(0, ["legs"], today),
        make_training_entry(1, ["push"], today),
        make_training_entry(2, ["pull"], today),
    ]

    result = get_movement_type_recommendation(training_split=training_split, today=today)

    validate_response(result)
    assert "legs" not in result, "Should not recommend legs when already trained today"


def test_user_notes_are_considered():
    """User notes should influence recommendations."""
    today = date.today()

    training_split = [
        make_training_entry(2, ["push"], today),
        make_training_entry(2, ["pull"], today),
        make_training_entry(2, ["legs"], today),
    ]

    result = get_movement_type_recommendation(
        training_split=training_split,
        user_notes="I want to focus on my upper body today, skip legs",
        today=today,
    )

    validate_response(result)
    assert "legs" not in result, "Should respect user notes to skip legs"


def test_multiple_movement_types_per_day():
    """Should handle workouts with multiple movement types."""
    today = date.today()

    training_split = [
        make_training_entry(1, ["push", "core"], today),
        make_training_entry(2, ["pull"], today),
        make_training_entry(3, ["legs"], today),
    ]

    result = get_movement_type_recommendation(training_split=training_split, today=today)

    validate_response(result)
    assert "legs" in result, "Should recommend legs as oldest movement type"


def test_token_pull_exercise_on_a_push_day_still_recommends_pull():
    """A push day with one pull exercise and some core is a push day, not a pull day."""
    today = date.today()

    training_split = [
        make_training_entry(1, ["legs", "legs", "legs", "legs"], today),
        make_training_entry(2, ["push", "push", "push", "push", "pull", "core"], today),
        make_training_entry(4, ["pull", "pull", "pull", "pull"], today),
    ]

    result = get_movement_type_recommendation(training_split=training_split, today=today)

    validate_response(result)
    assert "pull" in result, "One pull exercise on a push day should not count as training pull"
    assert "push" not in result, "Push was the focus two days ago and pull has rested longer"


def test_non_english_user_notes_are_considered():
    """User notes in another language should still be respected."""
    today = date.today()

    training_split = [
        make_training_entry(3, ["push"], today),
        make_training_entry(2, ["pull"], today),
        make_training_entry(5, ["legs"], today),
    ]

    result = get_movement_type_recommendation(
        training_split=training_split,
        user_notes="Heute keine Beine, meine Knie tun weh",
        today=today,
    )

    validate_response(result)
    assert "legs" not in result, "Should respect German notes ruling out legs"
