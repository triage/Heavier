"""
Integration tests for exercise_name_correction_check.

Every case runs against both backends: TypeSafe Jev (the primary path, needs
TYPESAFE_API_KEY) and the Claude fallback (needs ANTHROPIC_API_KEY). Each
backend skips when its key is unset. On the Jev run the Claude fallback is
disabled, so a Jev failure fails the test instead of being rescued; on the
Claude run Jev is forced to fail so the fallback is what answers.

Run with: ANTHROPIC_API_KEY=sk-... TYPESAFE_API_KEY=... pytest -m integration
Skip with: pytest -m "not integration"
"""
import os
import warnings
from unittest.mock import patch

import pytest

import exercise_name_correction_check_core as core
from exercise_name_correction_check_core import Attempt, judge_attempts

ANTHROPIC_API_KEY = os.environ.get("ANTHROPIC_API_KEY")
TYPESAFE_API_KEY = os.environ.get("TYPESAFE_API_KEY")

pytestmark = pytest.mark.integration


def _disabled(*_args, **_kwargs):
    raise AssertionError("backend disabled for this run")


@pytest.fixture(autouse=True, params=["jev", "claude"])
def backend(request):
    """Run each test once per backend, skipping a backend whose key is unset."""
    if request.param == "jev":
        if not TYPESAFE_API_KEY:
            pytest.skip("TYPESAFE_API_KEY environment variable not set")
        with patch.object(core, "_judge_with_claude", _disabled):
            yield request.param
    else:
        if not ANTHROPIC_API_KEY:
            pytest.skip("ANTHROPIC_API_KEY environment variable not set")
        with patch.object(core, "_judge_with_jev", side_effect=RuntimeError("jev off")), \
                patch.object(core, "log_exception"):
            yield request.param


def _judge(recorded: str, heard: str) -> bool:
    [judgement] = judge_attempts(recorded, [Attempt(heard_name=heard, seconds_before=45)])
    return judgement.is_mishearing


@pytest.fixture(autouse=True)
def _report_jev_probability(backend, request):
    """Report Jev's raw probability for every case as a pytest warning (shown in the
    summary even when tests pass), so MISHEARING_THRESHOLD can be tuned with margin."""
    yield
    if backend != "jev" or not hasattr(request.node, "callspec"):
        return
    params = request.node.callspec.params
    p = core.jev_mishearing_probability(
        params["recorded"], Attempt(heard_name=params["heard"], seconds_before=45)
    )
    warnings.warn(f"JEV_P {request.node.originalname} {params['heard']!r}→{params['recorded']!r} p={p:.3f}")


def _explain(backend: str, recorded: str, heard: str) -> str:
    """Failure detail: Jev's raw probability against the threshold, so a miss can be told
    apart as a threshold to tune or a firm wrong answer."""
    if backend != "jev":
        return f"claude judged {heard!r} for {recorded!r}"
    p = core.jev_mishearing_probability(recorded, Attempt(heard_name=heard, seconds_before=45))
    return f"jev p={p:.3f} (threshold {core.Constants.MISHEARING_THRESHOLD}) for {heard!r} → {recorded!r}"


@pytest.mark.parametrize(
    "recorded, heard",
    [
        ("leg curl", "drag curl"),
        ("lat pulldown", "let pull down"),
        ("rear delt fly", "we dealt fly"),
        ("tricep extension", "try set extension"),
        # German
        ("Kreuzheben", "Kreuz heben"),
        ("Beinbeuger", "Bein Bäuger"),
        # Spanish
        ("press de banca", "pres de manca"),
        # Japanese
        ("レッグカール", "レッグカーブ"),
        # Russian
        ("становая тяга", "становая тяжка"),
    ],
)
def test_mishearings_are_learned(backend, recorded, heard):
    assert _judge(recorded, heard) is True, _explain(backend, recorded, heard)


@pytest.mark.parametrize(
    "recorded, heard",
    [
        ("leg curl", "bicep curl"),
        ("leg extension", "calf extension"),
        ("front squat", "back squat"),
        ("bench press", "deadlift"),
        # German
        ("Kreuzheben", "Bankdrücken"),
        # Spanish
        ("press de banca", "sentadilla"),
        # Japanese
        ("ベンチプレス", "スクワット"),
    ],
)
def test_different_exercises_are_not_learned(backend, recorded, heard):
    assert _judge(recorded, heard) is False, _explain(backend, recorded, heard)
