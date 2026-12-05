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
from unittest.mock import patch

import pytest

import exercise_name_correction_check_core as core
from exercise_name_correction_check_core import Attempt, RecordedVia, judge_attempts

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
        with patch.object(core, "jev_mishearing_probability", side_effect=RuntimeError("jev off")), \
                patch.object(core, "log_exception"):
            yield request.param


def _judge(recorded: str, heard: str, recorded_via: RecordedVia = RecordedVia.SIRI) -> bool:
    [judgement] = judge_attempts(recorded, [Attempt(heard_name=heard, seconds_before=45)], recorded_via)
    return judgement.is_mishearing


def _explain(
    backend: str, recorded: str, heard: str, recorded_via: RecordedVia = RecordedVia.SIRI
) -> str:
    """Failure detail: Jev's raw probability against the threshold, so a miss can be told
    apart as a threshold to tune or a firm wrong answer. Scored with the same
    `recorded_via` as the judgement, since Jev's answer depends on it."""
    if backend != "jev":
        return f"claude judged {heard!r} for {recorded!r} (recorded_via={recorded_via.value})"
    p = core.jev_mishearing_probability(recorded, Attempt(heard_name=heard, seconds_before=45), recorded_via)
    return (
        f"jev p={p:.3f} (threshold {core.Constants.MISHEARING_THRESHOLD}, recorded_via={recorded_via.value}) "
        f"for {heard!r} → {recorded!r}"
    )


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


# Siri failed, then the user recorded the lift by hand in the app (`app`), or
# only opened the exercise in the app (`app_viewed`, after Siri lookups too).

_GAVE_UP_ON_SIRI = pytest.mark.parametrize("via", [RecordedVia.APP, RecordedVia.APP_VIEWED])


@pytest.mark.parametrize(
    "recorded, heard",
    [
        ("leg curl", "drag curl"),
        ("lat pulldown", "let pull down"),
        # German
        ("Beinbeuger", "Bein Bäuger"),
        # Spanish
        ("press de banca", "pres de manca"),
        # Japanese
        ("レッグカール", "レッグカーブ"),
    ],
)
@_GAVE_UP_ON_SIRI
def test_mishearings_are_learned_after_giving_up_on_siri(backend, recorded, heard, via):
    assert _judge(recorded, heard, via) is True, _explain(backend, recorded, heard, via)


@pytest.mark.parametrize(
    "recorded, heard",
    [
        # Gave up on Siri and logged something else.
        ("bench press", "deadlift"),
        ("leg curl", "bicep curl"),
        # German
        ("Kreuzheben", "Bankdrücken"),
        # Russian
        ("становая тяга", "жим лёжа"),
    ],
)
@_GAVE_UP_ON_SIRI
def test_switching_exercise_after_siri_fails_is_not_learned(backend, recorded, heard, via):
    assert _judge(recorded, heard, via) is False, _explain(backend, recorded, heard, via)
