"""Unit tests for exercise_goal's optional goal-evaluation mode.

The LLM calls are replaced with mocks; we verify parameter parsing, the prompt
contents, and that `exercise_goal` only takes the evaluation path when the
optional `recommendedGoal` is sent (older clients keep the original behavior).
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
    GoalEvaluationOutput,
    InvalidGoalEvaluationInput,
    build_evaluation_prompt,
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
# Prompt
# ---------------------------------------------------------------------------

def test_prompt_includes_goal_lifts_and_pending_and_forbids_volume_judging():
    prompt = build_evaluation_prompt(
        parse_recommended_goal(GOAL),
        [{"weight": 185.0, "reps": 8, "sets": 2}],
        {"weight": 185.0, "reps": 8, "sets": 1},
    )
    assert '"weight": 185' in prompt
    assert '"sets": 2' in prompt
    assert "Pending lift about to be saved:\n{" in prompt
    assert "Do NOT judge by total volume" in prompt
    assert "Respond in" not in prompt and "must be in" not in prompt


def test_prompt_without_pending_lift_and_with_language():
    prompt = build_evaluation_prompt(parse_recommended_goal(GOAL), [], None, "German")
    assert "none (judge the lifts already logged today on their own)" in prompt
    assert "'goalStatusReason' field must be in German" in prompt


# ---------------------------------------------------------------------------
# Handler routing
# ---------------------------------------------------------------------------

@patch.object(eg_module, "evaluate_goal")
def test_recommended_goal_routes_to_evaluation_and_echoes_goal(mock_evaluate):
    mock_evaluate.return_value = _run_result(
        GoalEvaluationOutput(goalStatus="met", goalStatusReason="Third set of 8 at 185 — goal done.")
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
    goal, today, pending, language = mock_evaluate.call_args.args
    assert goal == {"weight": 185.0, "reps": 8, "sets": 3, "units": "lbs"}
    assert today == [{"weight": 185.0, "reps": 8, "sets": 2}]
    assert pending == {"weight": 185.0, "reps": 8, "sets": 1}
    assert language == "German"


@patch.object(eg_module, "evaluate_goal")
def test_evaluation_mode_does_not_require_lifts(mock_evaluate):
    mock_evaluate.return_value = _run_result(GoalEvaluationOutput(goalStatus="not_met"))
    result = exercise_goal(_req({"recommendedGoal": GOAL}))
    assert result["goalStatus"] == "not_met"


@patch.object(eg_module, "evaluate_goal")
def test_malformed_recommended_goal_is_invalid_argument(mock_evaluate):
    with pytest.raises(_MockHttpsError, match="recommendedGoal"):
        exercise_goal(_req({"recommendedGoal": {"weight": 185}}))
    mock_evaluate.assert_not_called()


@patch.object(eg_module, "evaluate_goal", side_effect=RuntimeError("boom"))
def test_evaluation_llm_failure_is_internal_error(_mock_evaluate):
    with pytest.raises(_MockHttpsError, match="boom"):
        exercise_goal(_req({"recommendedGoal": GOAL}))


@patch.object(eg_module, "evaluate_goal")
@patch.object(eg_module, "_AGENT")
def test_without_recommended_goal_keeps_recommendation_behavior(mock_agent_factory, mock_evaluate):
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
    mock_evaluate.assert_not_called()


def test_without_recommended_goal_still_requires_lifts():
    with pytest.raises(_MockHttpsError, match="lifts"):
        exercise_goal(_req({"goal": "hypertrophy"}))
