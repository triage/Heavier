"""Unit tests for exercise_resolve_muscles.

The real agent runs against pydantic-ai's offline models, so output parsing and
the server-side code filter are exercised without a network call.
"""
from unittest.mock import patch

import pytest
from flask import Flask, request
from pydantic_ai.messages import ModelResponse, ToolCallPart
from pydantic_ai.models.function import FunctionModel
from pydantic_ai.models.test import TestModel

from conftest import use_real_firebase_modules

# Earlier-collected test modules may have replaced `firebase_functions` with a
# MagicMock; the handler module's decorator needs the real one.
use_real_firebase_modules()

import exercise_resolve_muscles as erm

# The approved list from the design spec; the app's enum depends on these.
SPEC_MUSCLES = (
    "chest, front_delts, side_delts, rear_delts, triceps, biceps, forearms, lats, upper_back, "
    "traps, lower_back, abs, obliques, quads, hamstrings, glutes, adductors, abductors, calves"
).split(", ")


def _resolve(model_muscles, query="Kniebeuge"):
    with erm._AGENT().override(model=TestModel(custom_output_args={"muscles": model_muscles})):
        return erm.resolve_muscles(query)


def test_codes_match_the_spec():
    assert list(erm.MUSCLES) == SPEC_MUSCLES


def test_valid_codes_pass_through_in_order():
    assert _resolve(["quads", "glutes"]) == {"muscles": ["quads", "glutes"]}


def test_codes_outside_the_list_are_dropped():
    assert _resolve(["Quads", "cuádriceps", "inner_thighs", "quads", "", "glutes "]) == {
        "muscles": ["quads"]
    }


def test_duplicates_are_removed_before_the_limit():
    assert _resolve(["chest", "chest", "triceps", "front_delts", "side_delts", "abs"]) == {
        "muscles": ["chest", "triceps", "front_delts", "side_delts"]
    }


@pytest.mark.parametrize("model_muscles", [[], ["unknown"]])
def test_nothing_valid_gives_an_empty_list(model_muscles):
    assert _resolve(model_muscles) == {"muscles": []}


def test_wrong_shaped_output_raises():
    with pytest.raises(Exception):
        _resolve("quads")


@pytest.mark.parametrize("name", ["Жим штанги стоя", "ヒップスラスト", "Remo con barra"])
def test_name_reaches_the_model_unchanged_with_every_code_offered(name):
    prompts = []

    def model(messages, info):
        prompts.append(messages[-1].parts[-1].content)
        return ModelResponse(parts=[ToolCallPart(info.output_tools[0].name, {"muscles": ["lats"]})])

    with erm._AGENT().override(model=FunctionModel(model)):
        erm.resolve_muscles(name)

    assert name in prompts[0]
    assert all(code in prompts[0] for code in SPEC_MUSCLES)


def _call(data):
    """Send `data` to the callable as the app's SDK does; returns (status, body)."""
    with Flask(__name__).test_request_context(method="POST", json={"data": data}):
        response = erm.exercise_resolve_muscles(request)
    return response.status_code, response.get_json()


@pytest.mark.parametrize(
    "data",
    [{}, {"query": ""}, {"query": "   "}, {"query": 5}, {"query": ["squat"]},
     {"query": "x" * (erm.Constants.MAX_QUERY_LENGTH + 1)}],
)
def test_callable_rejects_a_bad_query(data):
    with patch.object(erm, "resolve_muscles") as resolve:
        status, body = _call(data)
    assert status == 400
    assert body["error"]["status"] == "INVALID_ARGUMENT"
    resolve.assert_not_called()


def test_callable_passes_the_trimmed_query_and_language_on():
    with patch.object(erm, "resolve_muscles", return_value={"muscles": ["chest"]}) as resolve:
        status, body = _call({"query": " Bankdrücken ", "preferredLanguage": " de-DE "})
    assert (status, body) == (200, {"result": {"muscles": ["chest"]}})
    resolve.assert_called_once_with("Bankdrücken", "de-DE")
