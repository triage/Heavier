import unittest
from unittest.mock import patch, MagicMock
import os
import sys

# Add parent directory to path
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from conftest import stub_firebase_params

# Mock firebase_functions BEFORE any imports that use it
mock_https_fn = MagicMock()
# Create a decorator that just returns the function unchanged
def mock_on_call_decorator(*args, **kwargs):
    def decorator(func):
        return func
    return decorator

mock_https_fn.on_call = mock_on_call_decorator
mock_https_fn.CallableRequest = MagicMock
mock_https_fn.HttpsError = Exception

# Mock the firebase_functions module. `params` is registered separately because
# a MagicMock is not a package: `shared_params` (pulled in for the function's
# memory option) does `from firebase_functions.params import SecretParam`,
# which needs its own sys.modules entry. It gets the shared stub rather than a
# MagicMock, because the `SecretParam` it hands back outlives this module — see
# `conftest.StubSecretParam`.
sys.modules['firebase_functions'] = MagicMock(https_fn=mock_https_fn)
stub_firebase_params()

# Now import after mocking
from exercise_resolve_name import exercise_resolve_name

class TestExerciseResolveName(unittest.TestCase):

    @patch('exercise_resolve_name.vocabulary.exercise_resolve_name')
    def test_exercise_resolve_name_valid_query(self, mock_resolve_name):
        mock_resolve_name.return_value = "bench press"
        req = MagicMock()
        req.data = {"query": "bench press"}
        result = exercise_resolve_name(req)
        assert result == "bench press"
        mock_resolve_name.assert_called_once_with("bench press")

    @patch('exercise_resolve_name.vocabulary.exercise_resolve_name')
    def test_exercise_resolve_name_no_match(self, mock_resolve_name):
        mock_resolve_name.return_value = None
        req = MagicMock()
        req.data = {"query": "unknown"}
        result = exercise_resolve_name(req)
        assert result is None
        mock_resolve_name.assert_called_once_with("unknown")

    @patch('exercise_resolve_name.vocabulary.exercise_resolve_name')
    def test_exercise_resolve_name_missing_query(self, mock_resolve_name):
        # When query is missing, None is passed to vocabulary.exercise_resolve_name
        mock_resolve_name.return_value = None
        req = MagicMock()
        req.data = {}
        result = exercise_resolve_name(req)
        assert result is None
        mock_resolve_name.assert_called_once_with(None)

if __name__ == '__main__':
    unittest.main()

