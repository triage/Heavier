"""Unit tests for exercise_name_correction_check (core logic).

No network: Jev runs through the real pydantic-ai TypeSafe model with only the
SDK's `system_one` request faked, as in test_jev_routing.py; the Claude
fallback is patched out.
"""
import json
from unittest.mock import AsyncMock, patch

import pytest
from typesafe_sdk import AsyncTypeSafeClient, Noul, SystemOneResponse

import exercise_name_correction_check_core as core
import jev_client
from exercise_name_correction_check_core import Attempt, RecordedVia, RequestError, judge_attempts, parse_request


@pytest.fixture(autouse=True)
def _jev_api_key():
    with patch.object(jev_client, "_api_key", return_value="test-typesafe-key"):
        yield


def _noul(probability: float) -> SystemOneResponse:
    return SystemOneResponse.model_validate({
        "model": "jev-test",
        "usage": {"input_tokens": 10, "output_tokens": 1},
        "answers": {"is_mishearing": {"type": "noul", "noul": probability}},
    })


def _jev(**kwargs):
    """Fake the Jev request itself; everything above it (pydantic-ai) is real."""
    return patch.object(AsyncTypeSafeClient, "system_one", new_callable=AsyncMock, **kwargs)


YES = core.Constants.MISHEARING_THRESHOLD + 0.2
NO = core.Constants.MISHEARING_THRESHOLD - 0.4


# --- parse_request -----------------------------------------------------------


def test_parse_request_reads_attempts():
    name, attempts, recorded_via = parse_request({
        "exercise_name": " Leg  Curl ",
        "attempts": [{"heard_name": "drag curl", "lift_count": 0, "seconds_before": 40}],
    })
    assert name == "Leg Curl"
    assert attempts == [Attempt(heard_name="drag curl", lift_count=0, seconds_before=40)]
    # Apps from before `recorded_via` only ever sent Siri recordings.
    assert recorded_via is RecordedVia.SIRI


@pytest.mark.parametrize("code, expected", [
    ("siri", RecordedVia.SIRI),
    ("app", RecordedVia.APP),
    ("app_viewed", RecordedVia.APP_VIEWED),
])
def test_parse_request_reads_recorded_via(code, expected):
    *_, recorded_via = parse_request({
        "exercise_name": "Beinbeuger",
        "recorded_via": code,
        "attempts": [{"heard_name": "Bein Bäuger"}],
    })
    assert recorded_via is expected


def test_parse_request_unwraps_ios_int64_wrappers():
    # The iOS Firebase SDK sends a Swift Int as an Int64Value wrapper.
    def wrapped(n):
        return {"@type": "type.googleapis.com/google.protobuf.Int64Value", "value": str(n)}

    _, attempts, _ = parse_request({
        "exercise_name": "Seated Leg Curl",
        "attempts": [{"heard_name": "drag curl", "lift_count": wrapped(0), "seconds_before": 40.5}],
    })
    assert attempts == [Attempt(heard_name="drag curl", lift_count=0, seconds_before=40.5)]


def test_parse_request_keeps_numeric_looking_names_as_strings():
    exercise_name, attempts, _ = parse_request({
        "exercise_name": "21s",
        "attempts": [{"heard_name": "21", "lift_count": 0}],
    })
    assert exercise_name == "21s"
    assert attempts[0].heard_name == "21"


def test_parse_request_caps_attempts():
    raw = [{"heard_name": f"attempt {i}"} for i in range(core.Constants.MAX_ATTEMPTS + 3)]
    _, attempts, _ = parse_request({"exercise_name": "Leg Curl", "attempts": raw})
    assert len(attempts) == core.Constants.MAX_ATTEMPTS


@pytest.mark.parametrize("data", [
    None,
    {"attempts": []},
    {"exercise_name": "", "attempts": []},
    {"exercise_name": "Leg Curl"},
    {"exercise_name": "Leg Curl", "attempts": ["drag curl"]},
    {"exercise_name": "Leg Curl", "attempts": [{"heard_name": ""}]},
    {"exercise_name": "Leg Curl", "attempts": [{"heard_name": "x", "lift_count": -1}]},
    {"exercise_name": "Leg Curl", "attempts": [{"heard_name": "x", "lift_count": True}]},
    {"exercise_name": "Leg Curl", "attempts": [{"heard_name": "x", "seconds_before": "soon"}]},
    {"exercise_name": "x" * (core.Constants.MAX_NAME_LENGTH + 1), "attempts": []},
    {"exercise_name": "Leg Curl", "attempts": [], "recorded_via": "voice"},
    {"exercise_name": "Leg Curl", "attempts": [], "recorded_via": 1},
])
def test_parse_request_rejects_malformed(data):
    with pytest.raises(RequestError):
        parse_request(data)


# --- judge_attempts ----------------------------------------------------------


def test_jev_yes_and_no_per_attempt():
    attempts = [Attempt(heard_name="drag curl"), Attempt(heard_name="bicep curl")]
    with _jev(side_effect=[_noul(YES), _noul(NO)]) as ask:
        result = judge_attempts("Leg Curl", attempts)
    assert [(j.heard_name, j.is_mishearing) for j in result] == [
        ("drag curl", True),
        ("bicep curl", False),
    ]
    assert ask.await_count == 2


def test_jev_is_asked_one_noul_with_the_attempt_as_state():
    with _jev(return_value=_noul(YES)) as ask:
        judge_attempts("Beinbeuger", [Attempt(heard_name="Bein Bäuger", seconds_before=30)])
    state, questions = ask.await_args.args
    assert json.loads(state) == {
        "recorded_exercise": "Beinbeuger",
        "recorded_via": "siri",
        "heard_name": "Bein Bäuger",
        "seconds_before": 30,
        "times_user_recorded_heard_name": 0,
    }
    assert set(questions) == {"is_mishearing"}
    assert isinstance(questions["is_mishearing"], Noul)


def test_jev_is_told_when_the_lift_was_recorded_by_hand():
    with _jev(return_value=_noul(YES)) as ask:
        judge_attempts("レッグカール", [Attempt(heard_name="レッグカーブ", seconds_before=90)], RecordedVia.APP)
    state, _ = ask.await_args.args
    assert json.loads(state)["recorded_via"] == "app"


def test_lifts_rule_applies_to_hand_recorded_lifts_too():
    with _jev() as ask:
        result = judge_attempts("Leg Curl", [Attempt(heard_name="Leg Press", lift_count=4)], RecordedVia.APP)
    assert result[0].is_mishearing is False
    ask.assert_not_called()


def test_attempt_with_lifts_is_never_a_correction():
    # The user really lifts the exercise Siri matched; remapping it would hijack it.
    with _jev() as ask:
        result = judge_attempts("Leg Curl", [Attempt(heard_name="Leg Press", lift_count=12)])
    assert result[0].is_mishearing is False
    ask.assert_not_called()


def test_attempt_with_the_recorded_name_is_never_a_correction():
    # Same name, different failure (wrong weight, declined): nothing to learn.
    with _jev() as ask:
        result = judge_attempts("Leg Curl", [Attempt(heard_name="leg curl")])
    assert result[0].is_mishearing is False
    ask.assert_not_called()


def test_no_attempts():
    with _jev() as ask:
        assert judge_attempts("Leg Curl", []) == []
    ask.assert_not_called()


def test_results_keep_request_order_around_ruled_out_attempts():
    attempts = [
        Attempt(heard_name="Leg Press", lift_count=3),
        Attempt(heard_name="drag curl"),
        Attempt(heard_name="leg curl"),
    ]
    with _jev(return_value=_noul(YES)):
        result = judge_attempts("Leg Curl", attempts)
    assert [j.is_mishearing for j in result] == [False, True, False]


def test_falls_back_to_claude_when_jev_fails():
    attempts = [Attempt(heard_name="drag curl"), Attempt(heard_name="bicep curl")]
    with _jev(side_effect=TimeoutError("jev down")), \
            patch.object(core, "log_exception") as log, \
            patch.object(core, "_judge_with_claude", return_value=[True, False]) as claude:
        result = judge_attempts("Leg Curl", attempts)
    assert [j.is_mishearing for j in result] == [True, False]
    claude.assert_called_once_with("Leg Curl", attempts, RecordedVia.SIRI)
    assert log.call_args.kwargs["severity"] == "WARNING"


def test_claude_answer_of_wrong_length_learns_nothing():
    class _Result:
        class output:
            is_mishearing = [True]
        usage = None

    class _Agent:
        def run_sync(self, _prompt):
            return _Result()

    with patch.object(core, "_CLAUDE_AGENT", return_value=_Agent()), \
            patch.object(core, "track"):
        assert core._judge_with_claude(
            "Leg Curl", [Attempt(heard_name="a"), Attempt(heard_name="b")]
        ) == [False, False]


def test_jev_score_reaches_judgement():
    with _jev(return_value=_noul(YES)):
        result = judge_attempts("Leg Curl", [Attempt(heard_name="drag curl")])
    assert result[0].score == pytest.approx(YES)


def test_ruled_out_attempt_has_no_score():
    with _jev():
        result = judge_attempts("Leg Curl", [Attempt(heard_name="Leg Press", lift_count=2)])
    assert result[0].score is None


@pytest.mark.parametrize("recorded_via, phrase", [
    (RecordedVia.SIRI, "retried with Siri"),
    (RecordedVia.APP, "by hand in the app"),
    (RecordedVia.APP_VIEWED, "opened the exercise in the app without recording"),
])
def test_claude_prompt_says_how_the_lift_was_recorded(recorded_via, phrase):
    prompt = core._claude_prompt("press de banca", [Attempt(heard_name="pres de manca")], recorded_via)
    assert phrase in prompt


def test_every_recorded_via_has_a_claude_prompt():
    assert set(core._CLAUDE_HOW_RECORDED) == set(RecordedVia)


def test_jev_is_told_when_the_exercise_was_only_viewed():
    with _jev(return_value=_noul(YES)) as ask:
        judge_attempts("Beinbeuger", [Attempt(heard_name="Bein Bäuger", seconds_before=120)], RecordedVia.APP_VIEWED)
    state, _ = ask.await_args.args
    assert json.loads(state)["recorded_via"] == "app_viewed"
