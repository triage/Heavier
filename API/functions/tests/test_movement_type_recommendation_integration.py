"""
Integration tests for movement_type_recommendation.
These tests hit the real Anthropic API and require ANTHROPIC_API_KEY env var.

Run with: ANTHROPIC_API_KEY=sk-... pytest -m integration
Skip with: pytest -m "not integration"
"""

import os
import pytest
from datetime import date, timedelta

import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from movement_type_recommendation_core import get_movement_type_recommendation


ANTHROPIC_API_KEY = os.environ.get("ANTHROPIC_API_KEY")
VALID_MOVEMENT_TYPES = {"push", "pull", "legs", "core"}

pytestmark = pytest.mark.integration


def requires_api_key(func):
    """Decorator to skip tests when API key is not available."""
    return pytest.mark.skipif(
        not ANTHROPIC_API_KEY,
        reason="ANTHROPIC_API_KEY environment variable not set"
    )(func)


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


@requires_api_key
def test_fresh_start_empty_history():
    """With no training history, should return valid movement types."""
    today = date.today()

    result = get_movement_type_recommendation(training_split=[], today=today)

    validate_response(result)


@requires_api_key
def test_recent_push_should_not_recommend_push():
    """If push was trained yesterday, should not recommend push."""
    today = date.today()

    training_split = [
        make_training_entry(1, ["push"], today),
    ]

    result = get_movement_type_recommendation(training_split=training_split, today=today)

    validate_response(result)
    assert "push" not in result, "Should not recommend push when trained yesterday"


@requires_api_key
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


@requires_api_key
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


@requires_api_key
def test_push_legs_pull_legs():
    """In a full rotation, should recommend the movement type trained longest ago."""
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


@requires_api_key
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


@requires_api_key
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


@requires_api_key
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
