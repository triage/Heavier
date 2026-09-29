"""
Integration tests for exercise_goal_evaluation's model-written reason.
These tests hit the real Anthropic API and require ANTHROPIC_API_KEY env var.

The goal status itself is computed in code and covered by the unit tests in
test_exercise_goal_evaluation.py; here we check the sentence Siri reads aloud.

Run with:  ANTHROPIC_API_KEY=sk-... pytest -m integration
Skip with: pytest -m "not integration"
"""

import os
import sys
import pytest
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from exercise_goal_evaluation import compute_goal_status, generate_reason


ANTHROPIC_API_KEY = os.environ.get("ANTHROPIC_API_KEY")

pytestmark = [
    pytest.mark.integration,
    pytest.mark.skipif(not ANTHROPIC_API_KEY, reason="ANTHROPIC_API_KEY environment variable not set"),
]

GOAL = {"weight": 185.0, "reps": 8, "sets": 3, "units": "lbs"}
PENDING = {"weight": 185.0, "reps": 8, "sets": 1}


def _reason(today, pending=PENDING, language_name=None):
    status = compute_goal_status(GOAL, today, pending)
    return generate_reason(GOAL, today, pending, status, language_name).output.goalStatusReason


def _assert_spoken_sentence(reason: str):
    assert reason.strip()
    assert "*" not in reason and "#" not in reason
    # One short sentence for Siri, not a paragraph.
    assert len(reason) < 200


def test_met_reason_is_a_short_sentence():
    _assert_spoken_sentence(_reason([{"weight": 185.0, "reps": 8, "sets": 2}]))


def test_not_met_reason_is_a_short_sentence():
    _assert_spoken_sentence(_reason([{"weight": 185.0, "reps": 8, "sets": 1}]))


def test_exceeded_reason_is_a_short_sentence():
    _assert_spoken_sentence(_reason([{"weight": 185.0, "reps": 8, "sets": 3}]))


def test_reason_mentions_the_goal_weight():
    assert "185" in _reason([{"weight": 185.0, "reps": 8, "sets": 2}])


def test_reason_respects_preferred_language():
    reason = _reason([{"weight": 185.0, "reps": 8, "sets": 2}], language_name="German")
    _assert_spoken_sentence(reason)
    lowered = reason.lower()
    assert any(word in lowered for word in ("satz", "sätze", "ziel", "wiederholung", "geschafft", "heute"))
