"""
Integration tests for exercise_resolve_movement_type.

Every case runs against both backends the `jev` Remote Config flag selects
between: Claude (needs ANTHROPIC_API_KEY) and TypeSafe Jev (needs
TYPESAFE_API_KEY). Each backend skips when its key is unset. On the Jev run
the Claude fallback is disabled, so a Jev failure fails the test instead of
being silently rescued.

Run with: ANTHROPIC_API_KEY=sk-... TYPESAFE_API_KEY=... pytest -m integration
Skip with: pytest -m "not integration"
"""
import os
from unittest.mock import patch

import pytest

from conftest import use_real_firebase_modules

# Earlier-collected test modules may have replaced `firebase_functions` with a
# MagicMock; the handler module's decorator needs the real one.
use_real_firebase_modules()

import exercise_resolve_movement_type as ermt

ANTHROPIC_API_KEY = os.environ.get("ANTHROPIC_API_KEY")
TYPESAFE_API_KEY = os.environ.get("TYPESAFE_API_KEY")

pytestmark = pytest.mark.integration


def _claude_disabled(*_args, **_kwargs):
    raise AssertionError("Jev failed and fell back to Claude")


@pytest.fixture(autouse=True, params=["claude", "jev"])
def backend(request):
    """Run each test once per backend, skipping a backend whose key is unset."""
    if request.param == "claude":
        if not ANTHROPIC_API_KEY:
            pytest.skip("ANTHROPIC_API_KEY environment variable not set")
        with patch.object(ermt, "use_jev", return_value=False):
            yield request.param
    else:
        if not TYPESAFE_API_KEY:
            pytest.skip("TYPESAFE_API_KEY environment variable not set")
        with patch.object(ermt, "use_jev", return_value=True), \
                patch.object(ermt, "_resolve_with_claude", _claude_disabled):
            yield request.param


@pytest.mark.parametrize(
    "exercise, expected",
    [
        ("deadlift", "legs"),
        ("bench press", "push"),
        ("lat pull-down", "pull"),
        ("ab crunch", "core"),
        ("overhead press", "push"),
        ("barbell row", "pull"),
        ("leg press", "legs"),
        ("plank", "core"),
    ],
)
def test_english_exercises(exercise, expected):
    assert ermt.resolve_movement_type(exercise) == {"movement_type": expected}


@pytest.mark.parametrize(
    "exercise, language, expected",
    [
        ("press de banca", "es", "push"),
        ("Kreuzheben", "de", "legs"),
        ("ベンチプレス", "ja", "push"),
    ],
)
def test_non_english_exercises_return_english_keywords(exercise, language, expected):
    assert ermt.resolve_movement_type(exercise, language) == {"movement_type": expected}
