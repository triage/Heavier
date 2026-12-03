"""Unit tests for the exercise_name_correction_check callable: when it records pooled pairs.

Judging and the Firestore write are both patched out; what's under test is the
decision to record, and that recording can never change or fail the response.
"""
import os
import sys
from unittest.mock import MagicMock, patch

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from conftest import stub_firebase_params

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
sys.modules['firebase_functions'] = MagicMock(https_fn=mock_https_fn)
sys.modules['firebase_admin'] = MagicMock()
stub_firebase_params()

import pytest

import exercise_name_correction_check as ncc
from exercise_name_correction_check_core import AttemptJudgement, RecordedVia

JUDGED = [
    AttemptJudgement(heard_name="drag curl", is_mishearing=True, score=0.9),
    AttemptJudgement(heard_name="bicep curl", is_mishearing=False, score=0.1),
]


def _req(*, pool=True, language="en-US", uid="user-1"):
    req = MagicMock()
    req.data = {
        "exercise_name": "Leg Curl",
        "attempts": [{"heard_name": "drag curl"}, {"heard_name": "bicep curl"}],
        "pool": pool,
        "preferredLanguage": language,
    }
    if uid is None:
        req.auth = None
    else:
        req.auth.uid = uid
    return req


@pytest.fixture
def record():
    with patch.object(ncc, "judge_attempts", return_value=JUDGED), \
            patch.object(ncc, "_firestore_client", return_value=MagicMock()), \
            patch.object(ncc, "record_judged_pairs") as record, \
            patch.dict(os.environ, {"SIRI_POOL_HMAC_KEY": "test-secret"}):
        yield record


def test_records_only_when_pool_and_auth(record):
    ncc.exercise_name_correction_check(_req())
    record.assert_called_once()
    kwargs = record.call_args.kwargs
    assert kwargs["lang"] == "en"
    assert kwargs["exercise"] == "Leg Curl"
    assert kwargs["judgements"] == JUDGED
    assert kwargs["contributor"] and "user-1" not in kwargs["contributor"]


@pytest.mark.parametrize("pool", [False, None, "true", 1])
def test_no_record_without_pool_flag(record, pool):
    ncc.exercise_name_correction_check(_req(pool=pool))
    record.assert_not_called()


def test_no_record_without_auth(record):
    # Review Focus 1: opted in but anonymous sign-in failed.
    response = ncc.exercise_name_correction_check(_req(uid=None))
    record.assert_not_called()
    assert [c["is_mishearing"] for c in response["corrections"]] == [True, False]


def test_no_record_without_language(record):
    ncc.exercise_name_correction_check(_req(language=""))
    record.assert_not_called()


def test_recording_failure_does_not_fail_check(record):
    # Review Focus 2: Firestore unavailable.
    record.side_effect = RuntimeError("firestore down")
    with patch.object(ncc, "log_exception") as log:
        response = ncc.exercise_name_correction_check(_req())
    assert [c["is_mishearing"] for c in response["corrections"]] == [True, False]
    log.assert_called_once()


def test_response_has_no_score_field(record):
    response = ncc.exercise_name_correction_check(_req())
    assert all(set(c) == {"heard_name", "is_mishearing"} for c in response["corrections"])


def test_hung_firestore_does_not_hold_the_response(record):
    # A Firestore that hangs (not raises) must not keep the user's judgements from coming back.
    import threading
    import time

    release = threading.Event()
    record.side_effect = lambda **kwargs: release.wait(5)
    with patch.object(ncc.Constants, "RECORD_TIMEOUT_SECONDS", 0.2), patch.object(ncc, "log_exception") as log:
        started = time.monotonic()
        response = ncc.exercise_name_correction_check(_req())
        elapsed = time.monotonic() - started
    release.set()
    assert elapsed < 2
    assert [c["is_mishearing"] for c in response["corrections"]] == [True, False]
    log.assert_called_once()


def test_hand_recorded_lift_is_judged_as_recorded_via_app(record):
    req = _req()
    req.data["recorded_via"] = "app"
    with patch.object(ncc, "judge_attempts", return_value=JUDGED) as judge:
        ncc.exercise_name_correction_check(req)
    assert judge.call_args.args[2] is RecordedVia.APP
