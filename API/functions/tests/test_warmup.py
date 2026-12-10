"""Warm-up pings for the functions Siri waits on.

The app sends `{"warmup": true}` to `lift_resolve_params` and `exercise_goal`
when the user opens Today or an exercise, so the instance is up before the
first Siri record of a workout. A ping must return at once: no validation
error (it carries none of the real fields) and no LLM call.
"""
import inspect
from unittest.mock import MagicMock

import pytest

from conftest import use_real_firebase_modules

# Bind the real firebase modules rather than mocking them: test modules that
# replace `sys.modules` entries leak into every module collected after them.
use_real_firebase_modules()

import exercise_goal
import lift_resolve_params
from warmup import is_warmup_request, warmup_response


def _call(callable_, data):
    """Call the function body behind the real `on_call` decorator."""
    req = MagicMock()
    req.data = data
    return inspect.unwrap(callable_)(req)


def test_only_a_json_true_is_a_warmup():
    assert is_warmup_request({"warmup": True})
    assert not is_warmup_request({"warmup": "true"})
    assert not is_warmup_request({"warmup": 1})
    assert not is_warmup_request({"query": "bench press 100 for 8"})
    assert not is_warmup_request(None)
    assert not is_warmup_request("warmup")


@pytest.mark.parametrize("callable_", [
    lift_resolve_params.lift_resolve_params,
    exercise_goal.exercise_goal,
])
def test_warmup_returns_without_parsing_or_calling_the_model(callable_, monkeypatch):
    monkeypatch.setattr(lift_resolve_params, "prefetch", lambda lang: None)
    monkeypatch.setattr(lift_resolve_params, "vocabulary_get_exercises", lambda: [])
    model_calls = []
    monkeypatch.setattr(lift_resolve_params, "resolve_lift_params", lambda **k: model_calls.append(k))
    monkeypatch.setattr(exercise_goal, "_AGENT", MagicMock(side_effect=AssertionError("model called")))

    assert _call(callable_, {"warmup": True}) == warmup_response()
    assert model_calls == []


def test_a_real_parse_request_is_not_a_warmup(monkeypatch):
    # A query that mentions "warmup" in any language is still parsed.
    parsed = MagicMock(exercise=None, weight=None, weightUnits=None, sets=None, reps=None,
                       isBodyweight=False, inputUnclear=True)
    calls = []
    monkeypatch.setattr(lift_resolve_params, "resolve_lift_params",
                        lambda **k: calls.append(k) or parsed)

    response = _call(lift_resolve_params.lift_resolve_params, {"query": "Aufwärmen", "warmup": "yes"})

    assert len(calls) == 1
    assert "warm" not in response


def test_warmup_fills_the_siri_caches_for_the_apps_language(monkeypatch):
    prefetched, vocabulary_reads = [], []
    monkeypatch.setattr(lift_resolve_params, "prefetch", prefetched.append)
    monkeypatch.setattr(lift_resolve_params, "vocabulary_get_exercises",
                        lambda: vocabulary_reads.append(True) or [])

    response = _call(lift_resolve_params.lift_resolve_params, {"warmup": True, "preferredLanguage": "de-DE"})

    assert response == warmup_response()
    assert prefetched == ["de"]
    assert vocabulary_reads == [True]


def test_warmup_from_an_older_app_still_warms_the_vocabulary(monkeypatch):
    prefetched, vocabulary_reads = [], []
    monkeypatch.setattr(lift_resolve_params, "prefetch", prefetched.append)
    monkeypatch.setattr(lift_resolve_params, "vocabulary_get_exercises",
                        lambda: vocabulary_reads.append(True) or [])

    assert _call(lift_resolve_params.lift_resolve_params, {"warmup": True}) == warmup_response()
    assert prefetched == [None]
    assert vocabulary_reads == [True]


def test_warmup_succeeds_when_firestore_is_down(monkeypatch):
    def down():
        raise RuntimeError("firestore down")

    monkeypatch.setattr(lift_resolve_params, "prefetch", lambda lang: None)
    monkeypatch.setattr(lift_resolve_params, "vocabulary_get_exercises", down)
    monkeypatch.setattr(lift_resolve_params, "log_exception", MagicMock())

    assert _call(lift_resolve_params.lift_resolve_params, {"warmup": True, "preferredLanguage": "ru"}) \
        == warmup_response()
