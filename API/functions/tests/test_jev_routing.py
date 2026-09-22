"""Unit tests for the Jev path of the movement type functions.

Covers flag routing, the Claude fallback on Jev failure, and how Jev's typed
answers are turned into the existing wire responses. No network: the Jev and
Claude calls are both patched.
"""
from datetime import date, timedelta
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


TODAY = date(2026, 9, 22)


def _entry(days_ago: int, movement_types: list[str]) -> dict:
    return {
        "date": (TODAY - timedelta(days=days_ago)).strftime("%Y-%m-%d"),
        "movementTypes": movement_types,
    }


def _recommend(history: list[dict], **probabilities: float) -> list[str]:
    with patch.object(mtr, "use_jev", return_value=True), \
            patch.object(mtr.jev_client, "ask", return_value=_noul_response(**probabilities)):
        return mtr.get_movement_type_recommendation(history, today=TODAY)


ROTATION = [_entry(1, ["pull", "core"]), _entry(2, ["push"]), _entry(3, ["legs"])]


def test_recommendation_picks_longest_rested_suitable_type():
    # Jev rates push most suitable, but legs has rested longest — code decides.
    assert _recommend(ROTATION, push=0.95, pull=0.1, legs=0.6, core=0.1) == ["legs"]


def test_recommendation_skips_unsuitable_longest_rested_type():
    # e.g. user notes rule legs out: the next-longest-rested suitable type wins.
    assert _recommend(ROTATION, push=0.9, pull=0.1, legs=0.1, core=0.1) == ["push"]


def test_recommendation_adds_core_when_suitable():
    history = [_entry(1, ["pull"]), _entry(2, ["push"]), _entry(3, ["legs", "core"])]
    assert _recommend(history, push=0.2, pull=0.1, legs=0.9, core=0.8) == ["legs", "core"]


def test_recommendation_never_repeats_a_type_trained_today():
    history = [_entry(0, ["legs"]), _entry(2, ["push"])]
    # Even a confident "yes" for legs is overruled by the trained-today rule.
    result = _recommend(history, push=0.9, pull=0.9, legs=0.99, core=0.1)
    assert "legs" not in result
    assert result == ["pull"]  # never trained, so ranked above push


def test_recommendation_never_empty_when_nothing_is_suitable():
    # All equally unsuitable: ties go to the longest-rested.
    assert _recommend(ROTATION, push=0.1, pull=0.1, legs=0.1, core=0.1) == ["legs"]


def test_fallback_does_not_override_what_the_notes_ruled_out():
    # Legs rested longest but Jev all but ruled it out (e.g. "no legs, knee
    # injury"); push/pull are only borderline. The fallback picks by score.
    assert _recommend(ROTATION, push=0.4, pull=0.2, legs=0.01, core=0.1) == ["push"]


def test_fallback_does_not_recommend_core_alone_when_a_primary_remains():
    history = [_entry(1, ["pull"]), _entry(2, ["push"]), _entry(3, ["legs"])]
    # Core was never trained and scores highest, but core alone isn't a workout.
    assert _recommend(history, push=0.3, pull=0.1, legs=0.2, core=0.45) == ["push"]


def test_negative_days_ago_counts_as_trained_today():
    # A user ahead of UTC logs legs dated the server's "tomorrow".
    history = [_entry(-1, ["legs"]), _entry(2, ["push"]), _entry(3, ["pull"])]
    result = _recommend(history, push=0.9, pull=0.9, legs=0.99, core=0.1)
    assert "legs" not in result
    assert result == ["pull"]


def test_days_since_last_trained_uses_most_recent_session():
    transformed = [
        {"dayIndex": 0, "daysAgo": 8, "movementTypes": ["legs"]},
        {"dayIndex": 1, "daysAgo": 3, "movementTypes": ["legs", "core"]},
    ]
    assert mtr._days_since_last_trained(transformed) == {
        "push": None, "pull": None, "legs": 3, "core": 3,
    }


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
    assert set(kwargs["state"]["days_since_last_trained"]) == set(mtr.MOVEMENT_TYPES)


def test_recommendation_falls_back_to_claude_when_jev_fails():
    with patch.object(mtr, "use_jev", return_value=True), \
            patch.object(mtr.jev_client, "ask", side_effect=RuntimeError("jev down")), \
            patch.object(mtr, "log_exception") as log, \
            patch.object(mtr, "_recommend_with_claude", return_value=["pull"]):
        assert mtr.get_movement_type_recommendation([]) == ["pull"]
    log.assert_called_once()
