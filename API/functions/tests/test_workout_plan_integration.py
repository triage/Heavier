"""
Integration tests for workout_plan_core.
These tests hit the real Anthropic API and require ANTHROPIC_API_KEY env var.

Run with:  ANTHROPIC_API_KEY=sk-... pytest -m integration
Skip with: pytest -m "not integration"
"""

import os
import sys
import pytest
from datetime import date, timedelta
from anthropic import Anthropic

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from workout_plan_core import get_workout_plan
from model_config import CLAUDE_SONNET_MODEL, MAX_TOKENS_LONG_RESPONSE


ANTHROPIC_API_KEY = os.environ.get("ANTHROPIC_API_KEY")

pytestmark = pytest.mark.integration


def requires_api_key(func):
    return pytest.mark.skipif(
        not ANTHROPIC_API_KEY,
        reason="ANTHROPIC_API_KEY environment variable not set",
    )(func)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def make_exercise(name: str, movement_type: str, recent_lifts: list | None = None) -> dict:
    return {
        "name": name,
        "movementType": movement_type,
        "recentLifts": recent_lifts or [],
    }


def make_session(days_ago: int, weight: float, reps: int, sets: int) -> dict:
    workout_date = (date.today() - timedelta(days=days_ago)).strftime("%Y-%m-%d")
    return {
        "date": workout_date,
        "lifts": [{"weight": weight, "reps": reps, "sets": sets}],
    }


def validate_plan(plan: list) -> None:
    assert isinstance(plan, list), f"Expected list, got {type(plan)}"
    assert len(plan) > 0, "Plan must have at least one exercise"
    for item in plan:
        assert isinstance(item, dict), f"Item must be a dict: {item}"
        assert item.get("exerciseName"), f"Missing exerciseName: {item}"
        assert item.get("movementType"), f"Missing movementType: {item}"
        rl = item.get("recommendedLift")
        assert isinstance(rl, dict), f"recommendedLift must be a dict: {item}"
        assert rl.get("reps", 0) > 0, f"reps must be > 0: {rl}"
        assert rl.get("sets", 0) > 0, f"sets must be > 0: {rl}"
        assert rl.get("weight", -1) >= 0, f"weight must be >= 0: {rl}"


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

@requires_api_key
def test_single_movement_type_returns_exercises():
    """A push-day request should return only push exercises."""
    client = Anthropic(api_key=ANTHROPIC_API_KEY)

    exercises = [
        make_exercise("Bench Press", "push", [
            make_session(4, 185, 5, 3),
            make_session(8, 180, 5, 3),
        ]),
        make_exercise("Overhead Press", "push", [
            make_session(4, 115, 8, 3),
        ]),
        make_exercise("Tricep Pushdown", "push", [
            make_session(4, 50, 12, 3),
        ]),
        make_exercise("Lateral Raise", "push", [
            make_session(4, 20, 15, 3),
        ]),
    ]

    result = get_workout_plan(
        movement_types=["push"],
        exercises=exercises,
        goal="hypertrophy",
        client=client,
        model=CLAUDE_SONNET_MODEL,
        max_tokens=MAX_TOKENS_LONG_RESPONSE,
    )

    validate_plan(result)
    for item in result:
        assert item["movementType"] == "push", f"Unexpected movement type: {item}"


@requires_api_key
def test_multiple_movement_types_both_represented():
    """Push+legs request should include exercises from both movement types."""
    client = Anthropic(api_key=ANTHROPIC_API_KEY)

    exercises = [
        make_exercise("Bench Press", "push", [make_session(5, 185, 5, 3)]),
        make_exercise("Overhead Press", "push", [make_session(5, 115, 8, 3)]),
        make_exercise("Squat", "legs", [make_session(5, 225, 5, 3)]),
        make_exercise("Leg Press", "legs", [make_session(5, 300, 10, 3)]),
        make_exercise("Leg Curl", "legs", [make_session(5, 100, 12, 3)]),
    ]

    result = get_workout_plan(
        movement_types=["push", "legs"],
        exercises=exercises,
        goal="strength",
        client=client,
        model=CLAUDE_SONNET_MODEL,
        max_tokens=MAX_TOKENS_LONG_RESPONSE,
    )

    validate_plan(result)
    movement_types_returned = {item["movementType"] for item in result}
    assert "push" in movement_types_returned, "Should include push exercises"
    assert "legs" in movement_types_returned, "Should include legs exercises"


@requires_api_key
def test_progressive_overload_increases_weight_after_successful_session():
    """After completing all sets, the recommended weight should stay the same or increase."""
    client = Anthropic(api_key=ANTHROPIC_API_KEY)

    exercises = [
        make_exercise("Bench Press", "push", [
            make_session(3, 185, 5, 3),  # completed 3×5 @ 185 lb
        ]),
    ]

    result = get_workout_plan(
        movement_types=["push"],
        exercises=exercises,
        goal="strength",
        client=client,
        model=CLAUDE_SONNET_MODEL,
        max_tokens=MAX_TOKENS_LONG_RESPONSE,
    )

    validate_plan(result)
    bench = next((i for i in result if i["exerciseName"] == "Bench Press"), None)
    assert bench is not None, "Bench Press should appear in the plan"
    assert bench["recommendedLift"]["weight"] >= 185, (
        "Weight should be maintained or increased after a fully completed session"
    )


@requires_api_key
def test_new_exercise_marked_correctly():
    """An exercise with no lift history should be marked as new_exercise."""
    client = Anthropic(api_key=ANTHROPIC_API_KEY)

    exercises = [
        make_exercise("Romanian Deadlift", "legs"),  # no history
    ]

    result = get_workout_plan(
        movement_types=["legs"],
        exercises=exercises,
        goal="hypertrophy",
        client=client,
        model=CLAUDE_SONNET_MODEL,
        max_tokens=MAX_TOKENS_LONG_RESPONSE,
    )

    validate_plan(result)
    rdl = next((i for i in result if i["exerciseName"] == "Romanian Deadlift"), None)
    if rdl:
        assert rdl["recommendedLift"].get("change") == "new_exercise", (
            "Exercise with no history should be marked new_exercise"
        )


@requires_api_key
def test_every_item_has_reason():
    """Every recommended lift must include a reason string."""
    client = Anthropic(api_key=ANTHROPIC_API_KEY)

    exercises = [
        make_exercise("Squat", "legs", [make_session(4, 225, 5, 3)]),
        make_exercise("Leg Press", "legs", [make_session(4, 300, 10, 3)]),
    ]

    result = get_workout_plan(
        movement_types=["legs"],
        exercises=exercises,
        goal="strength",
        client=client,
        model=CLAUDE_SONNET_MODEL,
        max_tokens=MAX_TOKENS_LONG_RESPONSE,
    )

    validate_plan(result)
    for item in result:
        rl = item["recommendedLift"]
        assert rl.get("reason"), f"Missing reason in recommendedLift: {rl}"


@requires_api_key
def test_set_count_respects_goal_limits():
    """Sets recommended should not exceed the goal-specific maximum."""
    client = Anthropic(api_key=ANTHROPIC_API_KEY)

    exercises = [
        make_exercise("Bench Press", "push", [make_session(3, 185, 5, 3)]),
        make_exercise("Overhead Press", "push", [make_session(3, 115, 8, 3)]),
    ]

    result = get_workout_plan(
        movement_types=["push"],
        exercises=exercises,
        goal="hypertrophy",  # max 5 sets
        client=client,
        model=CLAUDE_SONNET_MODEL,
        max_tokens=MAX_TOKENS_LONG_RESPONSE,
    )

    validate_plan(result)
    for item in result:
        sets = item["recommendedLift"]["sets"]
        assert sets <= 5, f"Hypertrophy goal should not exceed 5 sets, got {sets}"


@requires_api_key
def test_bodyweight_exercise_has_zero_weight():
    """Bodyweight exercises should have weight = 0."""
    client = Anthropic(api_key=ANTHROPIC_API_KEY)

    exercises = [
        make_exercise("Pull-ups", "pull", [
            make_session(3, 0, 8, 3),
            make_session(7, 0, 7, 3),
        ]),
    ]

    result = get_workout_plan(
        movement_types=["pull"],
        exercises=exercises,
        goal="hypertrophy",
        client=client,
        model=CLAUDE_SONNET_MODEL,
        max_tokens=MAX_TOKENS_LONG_RESPONSE,
    )

    validate_plan(result)
    pullups = next((i for i in result if i["exerciseName"] == "Pull-ups"), None)
    if pullups:
        assert pullups["recommendedLift"]["weight"] == 0, (
            "Bodyweight exercise should have weight = 0"
        )
