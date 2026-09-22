"""Unit tests for the Jev path of the movement type functions.

Covers flag routing, the Claude fallback on Jev failure, and how Jev's typed
answers are turned into the existing wire responses. No network: the Jev and
Claude calls are both patched.
"""
from types import SimpleNamespace
from unittest.mock import patch

import exercise_resolve_movement_type as ermt
import movement_type_recommendation_core as mtr


def _choice_response(choice: str, confidence: float) -> SimpleNamespace:
    return SimpleNamespace(
        choices={"movement_type": SimpleNamespace(choice=choice, confidence=confidence)},
        nouls={},
    )


def _noul_response(**probabilities: float) -> SimpleNamespace:
    return SimpleNamespace(
        choices={},
        nouls={name: SimpleNamespace(noul=p) for name, p in probabilities.items()},
    )


# --- exercise_resolve_movement_type ------------------------------------------


def test_movement_type_uses_claude_when_flag_off():
    with patch.object(ermt, "use_jev", return_value=False), \
            patch.object(ermt.jev_client, "ask") as ask, \
            patch.object(ermt, "_resolve_with_claude", return_value={"movement_type": "legs"}):
        assert ermt.resolve_movement_type("deadlift") == {"movement_type": "legs"}
    ask.assert_not_called()


def test_movement_type_uses_jev_when_flag_on():
    with patch.object(ermt, "use_jev", return_value=True), \
            patch.object(ermt.jev_client, "ask", return_value=_choice_response("push", 0.9)), \
            patch.object(ermt, "_resolve_with_claude") as claude:
        assert ermt.resolve_movement_type("bench press") == {"movement_type": "push"}
    claude.assert_not_called()


def test_movement_type_low_confidence_reports_unknown():
    low = ermt.Constants.MIN_CONFIDENCE / 2
    with patch.object(ermt, "use_jev", return_value=True), \
            patch.object(ermt.jev_client, "ask", return_value=_choice_response("pull", low)):
        assert ermt.resolve_movement_type("thing") == {"movement_type": ermt.UNKNOWN_MOVEMENT_TYPE}


def test_movement_type_falls_back_to_claude_when_jev_fails():
    with patch.object(ermt, "use_jev", return_value=True), \
            patch.object(ermt.jev_client, "ask", side_effect=TimeoutError("jev down")), \
            patch.object(ermt, "log_exception") as log, \
            patch.object(ermt, "_resolve_with_claude", return_value={"movement_type": "core"}):
        assert ermt.resolve_movement_type("ab crunch") == {"movement_type": "core"}
    log.assert_called_once()
    assert log.call_args.kwargs["severity"] == "WARNING"


def test_movement_type_criteria_cover_the_wire_values():
    assert set(ermt._MOVEMENT_TYPE_CRITERIA) == {"push", "pull", "legs", "core", "unknown"}


# --- movement_type_recommendation --------------------------------------------


def test_recommendation_uses_claude_when_flag_off():
    with patch.object(mtr, "use_jev", return_value=False), \
            patch.object(mtr.jev_client, "ask") as ask, \
            patch.object(mtr, "_recommend_with_claude", return_value=["legs"]):
        assert mtr.get_movement_type_recommendation([]) == ["legs"]
    ask.assert_not_called()


def test_recommendation_returns_types_over_threshold_most_likely_first():
    response = _noul_response(push=0.6, pull=0.1, legs=0.95, core=0.3)
    with patch.object(mtr, "use_jev", return_value=True), \
            patch.object(mtr.jev_client, "ask", return_value=response):
        assert mtr.get_movement_type_recommendation([]) == ["legs", "push"]


def test_recommendation_never_empty_when_nothing_clears_threshold():
    response = _noul_response(push=0.2, pull=0.4, legs=0.1, core=0.05)
    with patch.object(mtr, "use_jev", return_value=True), \
            patch.object(mtr.jev_client, "ask", return_value=response):
        assert mtr.get_movement_type_recommendation([]) == ["pull"]


def test_recommendation_asks_one_noul_per_type_in_a_single_request():
    response = _noul_response(push=0.9, pull=0.1, legs=0.1, core=0.1)
    with patch.object(mtr, "use_jev", return_value=True), \
            patch.object(mtr.jev_client, "ask", return_value=response) as ask:
        mtr.get_movement_type_recommendation(
            [{"date": "2026-09-20", "movementTypes": ["legs"]}],
            user_notes="<sore> shoulders",
        )
    ask.assert_called_once()
    kwargs = ask.call_args.kwargs
    assert set(kwargs["questions"]) == set(mtr.MOVEMENT_TYPES)
    assert kwargs["state"]["user_notes"] == "sore shoulders"
    assert kwargs["state"]["training_history"][0]["movementTypes"] == ["legs"]


def test_recommendation_falls_back_to_claude_when_jev_fails():
    with patch.object(mtr, "use_jev", return_value=True), \
            patch.object(mtr.jev_client, "ask", side_effect=RuntimeError("jev down")), \
            patch.object(mtr, "log_exception") as log, \
            patch.object(mtr, "_recommend_with_claude", return_value=["pull"]):
        assert mtr.get_movement_type_recommendation([]) == ["pull"]
    log.assert_called_once()
