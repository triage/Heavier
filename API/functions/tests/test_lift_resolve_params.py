"""Unit tests for lift_resolve_params (callable wrapper).

The pydantic-ai agent call is replaced by a mocked `resolve_lift_params`; we
verify the name-resolution layering and the nameSource field.
"""
import os
import sys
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
sys.modules['firebase_functions'] = MagicMock(https_fn=mock_https_fn)
sys.modules['firebase_admin'] = MagicMock()
# `params` needs its own sys.modules entry (a MagicMock is not a package), and
# it has to be the shared stub: the real `shared_params` runs against whatever
# is registered here, and the `SecretParam` objects it creates are shared with
# every other test in the process. This module used to replace `shared_params`
# wholesale with a mock instead, which only papered over an already-poisoned
# `ANTHROPIC_API_KEY` elsewhere.
stub_firebase_params()

import lift_resolve_params as lrp_module
from lift_resolve_params import lift_resolve_params
from lift_resolve_params_core import LiftParams


def _req(query: str, recent: list[str] | None = None) -> MagicMock:
    req = MagicMock()
    req.data = {"query": query, "recent_exercises": recent or []}
    return req


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_calf_extensions_returns_unresolved_with_original(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(
        exercise="calf extensions",
        weight=100, sets=None, reps=3,
        isBodyweight=False, inputUnclear=False,
    )
    mock_resolve.return_value = (None, "unresolved")

    result = lift_resolve_params(_req("3 reps of calf extensions at 100"))

    assert result["name"] == "calf extensions"
    assert result["name_original"] == "calf extensions"
    assert result["nameSource"] == "unresolved"


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_vocab_fuzzy_match_reports_fuzzy_source(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(
        exercise="dumbball bench press",
        weight=225, sets=3, reps=8,
        isBodyweight=False, inputUnclear=False,
    )
    mock_resolve.return_value = ("Dumbbell Bench Press", "fuzzy_vocab")

    result = lift_resolve_params(_req("3 sets of 8 dumbball bench press at 225"))

    assert result["name"] == "Dumbbell Bench Press"
    assert result["name_original"] == "dumbball bench press"
    assert result["nameSource"] == "fuzzy_vocab"


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_recent_exercise_short_circuits_vocab_lookup(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(
        exercise="barbell bench press",
        weight=225, sets=3, reps=8,
        isBodyweight=False, inputUnclear=False,
    )

    result = lift_resolve_params(
        _req("3 sets of 8 bench press at 225", recent=["barbell bench press"])
    )

    assert result["name"] == "barbell bench press"
    assert result["name_original"] == "barbell bench press"
    assert result["nameSource"] == "exact_recent"
    mock_resolve.assert_not_called()


# --- weightUnits ---


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_spoken_kilograms_are_returned(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(
        exercise="squat", weight=20, weightUnits="kg", sets=3, reps=5,
    )
    mock_resolve.return_value = ("squat", "vocab_exact")

    result = lift_resolve_params(_req("squat 3 sets of 5 at 20 kilograms"))

    assert result["weight"] == 20
    assert result["weightUnits"] == "kg"


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_unspoken_units_are_null(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(exercise="squat", weight=135, sets=3, reps=5)
    mock_resolve.return_value = ("squat", "vocab_exact")

    result = lift_resolve_params(_req("squat 3 sets of 5 at 135"))

    assert result["weightUnits"] is None


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_units_without_a_weight_are_dropped(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(exercise="squat", weight=None, weightUnits="lb", reps=5)
    mock_resolve.return_value = ("squat", "vocab_exact")

    result = lift_resolve_params(_req("squat 5 reps in pounds"))

    assert result["weightUnits"] is None


def test_weight_unit_codes_are_accepted():
    assert LiftParams(weightUnits="kg").weightUnits == "kg"
    assert LiftParams(weightUnits=" LB ").weightUnits == "lb"


def test_non_code_weight_units_become_none():
    # The model maps spoken unit words (in any language) to codes; the server
    # doesn't interpret unit words, so anything else is treated as unspoken.
    assert LiftParams(weightUnits="kilograms").weightUnits is None
    assert LiftParams(weightUnits="キロ").weightUnits is None
    assert LiftParams(weightUnits=None).weightUnits is None


def test_weight_units_is_optional():
    assert LiftParams(weight=20).weightUnits is None
    assert "weightUnits" not in (LiftParams.model_json_schema().get("required") or [])


# --- name_corrections ---


def _req_with_corrections(query: str, corrections, recent: list[str] | None = None) -> MagicMock:
    req = _req(query, recent)
    req.data["name_corrections"] = corrections
    return req


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_correction_applies_when_model_keeps_misheard_name(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(exercise="drag curl", weight=40, sets=3, reps=10)

    result = lift_resolve_params(_req_with_corrections(
        "drag curl 3 sets of 10 at 40",
        [{"heard": "Drag Curl", "exercise": "Leg Curl"}],
    ))

    assert result["name"] == "Leg Curl"
    assert result["name_original"] == "drag curl"
    assert result["nameSource"] == "user_correction"
    mock_resolve.assert_not_called()
    corrections = mock_parse.call_args.kwargs["name_corrections"]
    assert [(c.heard, c.exercise) for c in corrections] == [("Drag Curl", "Leg Curl")]


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_correction_target_from_model_is_not_snapped_by_vocabulary(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(exercise="Beinbeuger", weight=40, sets=3, reps=10)

    result = lift_resolve_params(_req_with_corrections(
        "Bein Bäuger 3 Sätze 10 bei 40",
        [{"heard": "Bein Bäuger", "exercise": "Beinbeuger"}],
    ))

    assert result["name"] == "Beinbeuger"
    assert result["nameSource"] == "user_correction"
    mock_resolve.assert_not_called()


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_malformed_corrections_are_ignored(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(exercise="squat", weight=100, sets=1, reps=5)
    mock_resolve.return_value = ("squat", "vocab_exact")

    result = lift_resolve_params(_req_with_corrections("squat 5 at 100", "not a list"))

    assert result["name"] == "squat"
    assert mock_parse.call_args.kwargs["name_corrections"] == []


# --- pooled corrections -------------------------------------------------------

from name_corrections import NameCorrection

TIP = NameCorrection(heard="weighted tricep tip", exercise="Weighted Tricep Dip")


def _pooled_req(corrections=None, suppressed=()):
    req = _req("3 sets of 10 weighted tricep tip", ["Weighted Tricep Dip"])
    req.data["preferredLanguage"] = "en-US"
    if corrections is not None:
        req.data["name_corrections"] = corrections
    req.data["pooled_suppressed"] = list(suppressed)
    return req


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "pooled_match", return_value=TIP)
def test_lift_resolve_params_reports_pooled_correction(mock_pooled, mock_parse):
    mock_parse.return_value = LiftParams(exercise="weighted tricep tip", sets=3, reps=10)
    result = lift_resolve_params(_pooled_req(suppressed=["bench pres"]))
    assert result["name"] == "Weighted Tricep Dip"
    assert result["name_original"] == "weighted tricep tip"
    assert result["nameSource"] == "pooled_correction"
    assert result["pooledCorrection"] == {"heard": "weighted tricep tip", "exercise": "Weighted Tricep Dip"}
    args, kwargs = mock_pooled.call_args
    assert args == ("weighted tricep tip",)
    assert kwargs["lang"] == "en"
    assert kwargs["recent_exercises"] == ["Weighted Tricep Dip"]
    assert kwargs["suppressed"] == ["bench pres"]


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "pooled_match", return_value=TIP)
def test_lift_resolve_params_personal_before_pooled(mock_pooled, mock_parse):
    mock_parse.return_value = LiftParams(exercise="weighted tricep tip", sets=3, reps=10)
    result = lift_resolve_params(_pooled_req(corrections=[{"heard": "weighted tricep tip", "exercise": "Dips"}]))
    assert result["nameSource"] == "user_correction"
    assert result["name"] == "Dips"
    assert "pooledCorrection" not in result
    mock_pooled.assert_not_called()


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "pooled_match", return_value=TIP)
def test_pooled_pairs_not_in_prompt(mock_pooled, mock_parse):
    mock_parse.return_value = LiftParams(exercise="weighted tricep tip", sets=3, reps=10)
    lift_resolve_params(_pooled_req())
    assert mock_parse.call_args.kwargs["name_corrections"] == []


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source", return_value=(None, "unresolved"))
@patch.object(lrp_module, "pooled_match", return_value=None)
def test_lift_resolve_params_no_pooled_field_without_match(mock_pooled, mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(exercise="calf raise", sets=3, reps=10)
    result = lift_resolve_params(_pooled_req())
    assert "pooledCorrection" not in result


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source", return_value=(None, "unresolved"))
@patch.object(lrp_module, "pooled_match", return_value=TIP)
def test_old_app_without_pooled_suppressed_gets_no_pooled_correction(mock_pooled, mock_resolve, mock_parse):
    # Apps without pooled-correction support don't send `pooled_suppressed` at all.
    mock_parse.return_value = LiftParams(exercise="weighted tricep tip", sets=3, reps=10)
    req = _req("3 sets of 10 weighted tricep tip", ["Weighted Tricep Dip"])
    req.data["preferredLanguage"] = "en-US"
    result = lift_resolve_params(req)
    assert result["nameSource"] != "pooled_correction"
    mock_pooled.assert_not_called()


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "pooled_match", return_value=TIP)
def test_empty_pooled_suppressed_opts_in(mock_pooled, mock_parse):
    mock_parse.return_value = LiftParams(exercise="weighted tricep tip", sets=3, reps=10)
    assert lift_resolve_params(_pooled_req(suppressed=[]))["nameSource"] == "pooled_correction"


# --- exerciseView (the exercise on screen) ---


def _req_viewing(query: str, exercise_view, recent: list[str] | None = None) -> MagicMock:
    req = _req(query, recent)
    req.data["exerciseView"] = exercise_view
    return req


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_exercise_view_is_passed_to_the_parser(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(exercise="Press de banca", weight=100, sets=3, reps=10)

    lift_resolve_params(_req_viewing("3 series de 10 a 100", "  Press   de banca "))

    assert mock_parse.call_args.kwargs["exercise_view"] == "Press de banca"


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_exercise_view_match_skips_vocabulary_snap(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(exercise="press de banca", weight=100, sets=3, reps=10)

    result = lift_resolve_params(_req_viewing("3 series de 10 a 100", "Press de Banca"))

    # Spelled as the user's own exercise, not the model's casing.
    assert result["name"] == "Press de Banca"
    assert result["name_original"] == "press de banca"
    assert result["nameSource"] == "exercise_view"
    mock_resolve.assert_not_called()


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_different_exercise_than_view_resolves_normally(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(exercise="kreuzheben", weight=150, sets=3, reps=5)
    mock_resolve.return_value = ("Kreuzheben", "exact_vocab")

    result = lift_resolve_params(_req_viewing("Kreuzheben 3 Sätze von 5 bei 150", "Bankdrücken"))

    assert result["name"] == "Kreuzheben"
    assert result["nameSource"] == "exact_vocab"


@pytest.mark.parametrize("exercise_view", [None, "", "   ", 42, ["squat"], {"name": "squat"}, "x" * 101])
@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_missing_or_malformed_exercise_view_is_ignored(mock_resolve, mock_parse, exercise_view):
    mock_parse.return_value = LiftParams(exercise="squat", weight=100, sets=3, reps=5)
    mock_resolve.return_value = ("squat", "exact_vocab")

    result = lift_resolve_params(_req_viewing("squat 3 sets of 5 at 100", exercise_view))

    assert mock_parse.call_args.kwargs["exercise_view"] is None
    assert result["nameSource"] == "exact_vocab"


@patch.object(lrp_module, "resolve_lift_params")
@patch.object(lrp_module, "exercise_resolve_name_with_source")
def test_old_client_without_exercise_view_is_unchanged(mock_resolve, mock_parse):
    mock_parse.return_value = LiftParams(exercise="squat", weight=100, sets=3, reps=5)
    mock_resolve.return_value = ("squat", "exact_vocab")

    result = lift_resolve_params(_req("squat 3 sets of 5 at 100"))

    assert mock_parse.call_args.kwargs["exercise_view"] is None
    assert result["nameSource"] == "exact_vocab"


def test_prompt_mentions_exercise_view_only_when_given():
    from lift_resolve_params_core import _build_prompt

    with_view = _build_prompt("3 Sätze à 10 mit 100", [], [], "Bankdrücken")
    without_view = _build_prompt("3 Sätze à 10 mit 100", [], [], None)

    assert '"Bankdrücken"' in with_view
    assert "Exercise on screen" in with_view
    assert "Exercise on screen" not in without_view
