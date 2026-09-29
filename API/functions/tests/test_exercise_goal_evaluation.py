"""Unit tests for exercise_goal's optional goal-evaluation mode.

The LLM calls are replaced with mocks; we verify parameter parsing, the goal
status rules, the reason prompt, and that `exercise_goal` only takes the
evaluation path when the optional `recommendedGoal` is sent (older clients
keep the original behavior).
"""
import os
import sys
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from conftest import stub_firebase_params

# Mock firebase_functions before importing the module under test.
mock_https_fn = MagicMock()


def _mock_on_call_decorator(*args, **kwargs):
    def decorator(func):
        return func
    return decorator


mock_https_fn.on_call = _mock_on_call_decorator
mock_https_fn.CallableRequest = MagicMock


class _MockHttpsError(Exception):
    def __init__(self, code=None, message=None):
        super().__init__(message)


mock_https_fn.HttpsError = _MockHttpsError
mock_https_fn.FunctionsErrorCode = MagicMock()
sys.modules['firebase_functions'] = MagicMock(https_fn=mock_https_fn, logger=MagicMock())
sys.modules['firebase_admin'] = MagicMock()
stub_firebase_params()

import exercise_goal as eg_module
from exercise_goal import ExerciseGoalOutput, exercise_goal
from exercise_goal_evaluation import (
    GoalReasonOutput,
    InvalidGoalEvaluationInput,
    build_reason_prompt,
    compute_goal_status,
    parse_pending_lift,
    parse_recommended_goal,
    parse_today_lifts,
)

GOAL = {"weight": 185, "reps": 8, "sets": 3, "units": "lbs"}


def _req(data: dict) -> MagicMock:
    req = MagicMock()
    req.data = data
    return req


def _run_result(output) -> SimpleNamespace:
    return SimpleNamespace(output=output, usage=MagicMock())


# ---------------------------------------------------------------------------
# Parsing
# ---------------------------------------------------------------------------

def test_parse_recommended_goal_normalizes_types():
    assert parse_recommended_goal({"weight": 185, "reps": 8.0, "sets": 3, "units": " lbs "}) == {
        "weight": 185.0, "reps": 8, "sets": 3, "units": "lbs",
    }


@pytest.mark.parametrize("raw", [
    None,
    "185x8x3",
    {"weight": 185, "reps": 8},
    {"weight": "heavy", "reps": 8, "sets": 3},
    {"weight": 185, "reps": -1, "sets": 3},
    {"weight": True, "reps": 8, "sets": 3},
])
def test_parse_recommended_goal_rejects_malformed(raw):
    with pytest.raises(InvalidGoalEvaluationInput):
        parse_recommended_goal(raw)


def test_parse_pending_lift_is_optional():
    assert parse_pending_lift(None) is None
    assert parse_pending_lift({"weight": 0, "reps": 12, "sets": 1}) == {"weight": 0.0, "reps": 12, "sets": 1}


def test_parse_today_lifts_accepts_list_json_string_and_missing():
    assert parse_today_lifts(None) == []
    assert parse_today_lifts('[{"weight": 185, "reps": 8, "sets": 2}]') == [{"weight": 185.0, "reps": 8, "sets": 2}]
    with pytest.raises(InvalidGoalEvaluationInput):
        parse_today_lifts("not json")
    with pytest.raises(InvalidGoalEvaluationInput):
        parse_today_lifts({"weight": 185})


# ---------------------------------------------------------------------------
# Goal status rules
# ---------------------------------------------------------------------------

def _lift(weight, reps, sets):
    return {"weight": float(weight), "reps": reps, "sets": sets}


GOAL_PARSED = {"weight": 185.0, "reps": 8, "sets": 3}


@pytest.mark.parametrize("today, pending, expected", [
    # Final matching set completes the goal
    ([_lift(185, 8, 2)], _lift(185, 8, 1), "met"),
    # One set short (failed on Haiku in CI: it said "met")
    ([_lift(185, 8, 1)], _lift(185, 8, 1), "not_met"),
    # Warm-ups below goal weight don't count (failed on Haiku in CI)
    ([_lift(95, 10, 1), _lift(135, 8, 1), _lift(185, 8, 1)], _lift(185, 8, 1), "not_met"),
    # Warm-ups plus a full set of working sets still meets it
    ([_lift(95, 10, 1), _lift(185, 8, 2)], _lift(185, 8, 1), "met"),
    # More volume at a light weight is not the goal
    ([_lift(135, 15, 3)], _lift(135, 15, 1), "not_met"),
    # Short on reps doesn't count toward the goal
    ([_lift(185, 8, 2)], _lift(185, 7, 1), "not_met"),
    # Heavier than the goal
    ([_lift(195, 8, 2)], _lift(195, 8, 1), "exceeded"),
    # An extra set
    ([_lift(185, 8, 3)], _lift(185, 8, 1), "exceeded"),
    # More reps on a counting set
    ([_lift(185, 8, 2)], _lift(185, 10, 1), "exceeded"),
    # Unit-conversion noise is neither a miss nor "heavier"
    ([_lift(184.2, 8, 2)], _lift(185.9, 8, 1), "met"),
    # No pending lift: judge today's lifts alone
    ([_lift(185, 8, 3)], None, "met"),
    ([], None, "not_met"),
])
def test_compute_goal_status(today, pending, expected):
    assert compute_goal_status(GOAL_PARSED, today, pending) == expected


def test_bodyweight_goal_ignores_weight():
    goal = {"weight": 0.0, "reps": 10, "sets": 3}
    assert compute_goal_status(goal, [_lift(0, 10, 2)], _lift(0, 10, 1)) == "met"
    assert compute_goal_status(goal, [_lift(0, 10, 2)], _lift(0, 9, 1)) == "not_met"
    assert compute_goal_status(goal, [_lift(0, 10, 2)], _lift(0, 12, 1)) == "exceeded"


# ---------------------------------------------------------------------------
# Reason prompt
# ---------------------------------------------------------------------------

def test_reason_prompt_includes_verdict_goal_and_lifts():
    prompt = build_reason_prompt(
        parse_recommended_goal(GOAL),
        [{"weight": 185.0, "reps": 8, "sets": 2}],
        {"weight": 185.0, "reps": 8, "sets": 1},
        "met",
    )
    assert "The user has met today's goal." in prompt
    assert "do not re-judge it" in prompt
    assert '"weight": 185' in prompt
    assert '"sets": 2' in prompt
    assert "Lift just recorded:\n{" in prompt
    assert "must be in" not in prompt


def test_reason_prompt_for_each_status_and_language():
    goal = parse_recommended_goal(GOAL)
    assert "has not met today's goal yet" in build_reason_prompt(goal, [], None, "not_met")
    assert "gone beyond today's goal" in build_reason_prompt(goal, [], None, "exceeded")
    prompt = build_reason_prompt(goal, [], None, "met", "German")
    assert "Lift just recorded:\nnone" in prompt
    assert "'goalStatusReason' field must be in German" in prompt


# ---------------------------------------------------------------------------
# Handler routing
# ---------------------------------------------------------------------------

@patch.object(eg_module, "generate_reason")
def test_recommended_goal_routes_to_evaluation_and_echoes_goal(mock_reason):
    mock_reason.return_value = _run_result(
        GoalReasonOutput(goalStatusReason=" Third set of 8 at 185 — goal done. ")
    )
    result = exercise_goal(_req({
        "recommendedGoal": {**GOAL, "change": "maintain", "reason": "Repeat."},
        "todayLifts": [{"weight": 185, "reps": 8, "sets": 2}],
        "pendingLift": {"weight": 185, "reps": 8, "sets": 1},
        "preferredLanguage": "de-DE",
    }))

    assert result == {
        "weight": 185.0, "reps": 8, "sets": 3, "change": "maintain", "reason": "Repeat.",
        "goalStatus": "met", "goalStatusReason": "Third set of 8 at 185 — goal done.",
    }
    goal, today, pending, status, language = mock_reason.call_args.args
    assert goal == {"weight": 185.0, "reps": 8, "sets": 3, "units": "lbs"}
    assert today == [{"weight": 185.0, "reps": 8, "sets": 2}]
    assert pending == {"weight": 185.0, "reps": 8, "sets": 1}
    assert status == "met"
    assert language == "German"


@patch.object(eg_module, "generate_reason")
def test_status_comes_from_code_not_the_model(mock_reason):
    # 2 of 3 sets: the model is only asked to phrase "not_met".
    mock_reason.return_value = _run_result(GoalReasonOutput(goalStatusReason="One more set to go."))
    result = exercise_goal(_req({
        "recommendedGoal": GOAL,
        "todayLifts": [{"weight": 185, "reps": 8, "sets": 1}],
        "pendingLift": {"weight": 185, "reps": 8, "sets": 1},
    }))
    assert result["goalStatus"] == "not_met"
    assert mock_reason.call_args.args[3] == "not_met"


@patch.object(eg_module, "generate_reason")
def test_evaluation_mode_does_not_require_lifts(mock_reason):
    mock_reason.return_value = _run_result(GoalReasonOutput(goalStatusReason="Not yet."))
    result = exercise_goal(_req({"recommendedGoal": GOAL}))
    assert result["goalStatus"] == "not_met"


@patch.object(eg_module, "generate_reason")
def test_malformed_recommended_goal_is_invalid_argument(mock_reason):
    with pytest.raises(_MockHttpsError, match="recommendedGoal"):
        exercise_goal(_req({"recommendedGoal": {"weight": 185}}))
    mock_reason.assert_not_called()


@patch.object(eg_module, "generate_reason", side_effect=RuntimeError("boom"))
def test_reason_llm_failure_still_returns_status(_mock_reason):
    result = exercise_goal(_req({
        "recommendedGoal": GOAL,
        "todayLifts": [{"weight": 185, "reps": 8, "sets": 3}],
    }))
    assert result["goalStatus"] == "met"
    assert result["goalStatusReason"] is None


@patch.object(eg_module, "generate_reason")
@patch.object(eg_module, "_AGENT")
def test_without_recommended_goal_keeps_recommendation_behavior(mock_agent_factory, mock_reason):
    agent = MagicMock()
    agent.run_sync.return_value = _run_result(
        ExerciseGoalOutput(weight=190, reps=8, sets=3, change="increase", reason="Hit 3x8 last time.")
    )
    mock_agent_factory.return_value = agent

    result = exercise_goal(_req({
        "lifts": [{"date": "2026-09-27", "lifts": [{"weight": 185, "reps": 8, "sets": 3}]}],
        "goal": "hypertrophy",
    }))

    assert result == {"weight": 190, "reps": 8, "sets": 3, "change": "increase", "reason": "Hit 3x8 last time."}
    assert "goalStatus" not in result
    mock_reason.assert_not_called()


def test_without_recommended_goal_still_requires_lifts():
    with pytest.raises(_MockHttpsError, match="lifts"):
        exercise_goal(_req({"goal": "hypertrophy"}))
