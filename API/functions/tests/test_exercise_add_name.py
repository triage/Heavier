"""Unit tests for the exercise_add_name callable.

A callable must return JSON-serializable data. Returning `https_fn.Response`
made every production call fail with HTTP 500 ("Object of type Response is
not JSON serializable"), which these tests guard against.
"""
import json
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
        self.code = code


mock_https_fn.HttpsError = _MockHttpsError
mock_https_fn.FunctionsErrorCode = MagicMock()
sys.modules['firebase_functions'] = MagicMock(https_fn=mock_https_fn)
sys.modules['firebase_admin'] = MagicMock()
stub_firebase_params()

import pytest

import exercise_add_name as ean


def _req(data):
    req = MagicMock()
    req.data = data
    return req


@pytest.mark.parametrize("name", ["Bench Press", "Press De Banca", "Kniebeuge", "ベンチプレス", "Жим лёжа"])
def test_returns_json_serializable_result(name):
    with patch.object(ean, "vocabulary_add_exercise") as add:
        result = ean.exercise_add_name(_req({"query": name}))

    add.assert_called_once_with(name)
    # The callable layer JSON-encodes the return value; this must not raise.
    assert json.loads(json.dumps(result)) == {"ok": True}


@pytest.mark.parametrize("data", [{}, {"query": None}, {"query": ""}, {"query": "   "}, {"query": 5}, None])
def test_missing_query_raises_invalid_argument(data):
    with patch.object(ean, "vocabulary_add_exercise") as add:
        with pytest.raises(_MockHttpsError) as exc:
            ean.exercise_add_name(_req(data))

    add.assert_not_called()
    assert exc.value.code == mock_https_fn.FunctionsErrorCode.INVALID_ARGUMENT


def test_vocabulary_failure_raises_internal_and_logs():
    with patch.object(ean, "vocabulary_add_exercise", side_effect=RuntimeError("firestore down")), \
         patch.object(ean, "log_exception") as log:
        with pytest.raises(_MockHttpsError) as exc:
            ean.exercise_add_name(_req({"query": "Deadlift"}))

    assert exc.value.code == mock_https_fn.FunctionsErrorCode.INTERNAL
    log.assert_called_once()
    assert log.call_args.args[0] == "exercise_add_name"
