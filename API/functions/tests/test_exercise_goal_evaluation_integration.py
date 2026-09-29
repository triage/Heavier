"""
Integration tests for exercise_goal_evaluation.
These tests hit the real Anthropic API and require ANTHROPIC_API_KEY env var.

Run with:  ANTHROPIC_API_KEY=sk-... pytest -m integration
Skip with: pytest -m "not integration"
"""

import os
import sys
import pytest
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from exercise_goal_evaluation import evaluate_goal


ANTHROPIC_API_KEY = os.environ.get("ANTHROPIC_API_KEY")

pytestmark = [
    pytest.mark.integration,
    pytest.mark.skipif(not ANTHROPIC_API_KEY, reason="ANTHROPIC_API_KEY environment variable not set"),
]

GOAL = {"weight": 185.0, "reps": 8, "sets": 3, "units": "lbs"}


def _status(today, pending, goal=GOAL):
    return evaluate_goal(goal, today, pending).output.goalStatus


def test_final_matching_set_meets_goal():
    today = [{"weight": 185.0, "reps": 8, "sets": 2}]
    assert _status(today, {"weight": 185.0, "reps": 8, "sets": 1}) == "met"


def test_one_set_short_is_not_met():
    today = [{"weight": 185.0, "reps": 8, "sets": 1}]
    assert _status(today, {"weight": 185.0, "reps": 8, "sets": 1}) == "not_met"


def test_heavier_weight_exceeds_goal():
    today = [{"weight": 195.0, "reps": 8, "sets": 2}]
    assert _status(today, {"weight": 195.0, "reps": 8, "sets": 1}) == "exceeded"


def test_higher_volume_with_light_weight_is_not_met():
    # 4x15 at 135 = 8100 lbs of volume, well above the goal's 3x8x185 = 4440,
    # but no set is at the goal weight — volume alone must not count.
    today = [{"weight": 135.0, "reps": 15, "sets": 3}]
    assert _status(today, {"weight": 135.0, "reps": 15, "sets": 1}) == "not_met"


def test_warmups_do_not_count_toward_sets():
    today = [
        {"weight": 95.0, "reps": 10, "sets": 1},
        {"weight": 135.0, "reps": 8, "sets": 1},
        {"weight": 185.0, "reps": 8, "sets": 1},
    ]
    assert _status(today, {"weight": 185.0, "reps": 8, "sets": 1}) == "not_met"


def test_bodyweight_goal_ignores_weight():
    goal = {"weight": 0.0, "reps": 10, "sets": 3}
    today = [{"weight": 0.0, "reps": 10, "sets": 2}]
    assert _status(today, {"weight": 0.0, "reps": 10, "sets": 1}, goal=goal) == "met"
