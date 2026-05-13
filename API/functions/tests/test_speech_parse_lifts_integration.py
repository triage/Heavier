"""
Integration tests for speech_parse_lifts.
These tests hit the real Anthropic API and require ANTHROPIC_API_KEY env var.

Run with: ANTHROPIC_API_KEY=sk-... pytest -m integration
Skip with: pytest -m "not integration"
"""

import os
import pytest

import sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from anthropic import Anthropic
from speech_parse_lifts_core import parse_speech_lifts
from model_config import CLAUDE_HAIKU_MODEL, MAX_TOKENS_DEFAULT


ANTHROPIC_API_KEY = os.environ.get("ANTHROPIC_API_KEY")

pytestmark = pytest.mark.integration


def requires_api_key(func):
    return pytest.mark.skipif(
        not ANTHROPIC_API_KEY,
        reason="ANTHROPIC_API_KEY environment variable not set"
    )(func)


def make_client() -> Anthropic:
    return Anthropic(api_key=ANTHROPIC_API_KEY)


def parse(transcription: str, units: str = "lbs") -> dict:
    return parse_speech_lifts(
        transcription=transcription,
        client=make_client(),
        model=CLAUDE_HAIKU_MODEL,
        max_tokens=MAX_TOKENS_DEFAULT,
        units=units,
    )


def assert_numeric_types(lifts: list) -> None:
    for lift in lifts:
        assert isinstance(lift["sets"], int), f"sets must be int, got {type(lift['sets'])}"
        assert isinstance(lift["reps"], int), f"reps must be int, got {type(lift['reps'])}"
        if lift["weight"] is not None:
            assert isinstance(lift["weight"], (int, float)), \
                f"weight must be numeric, got {type(lift['weight'])}"


# --- Simple single-group inputs ---


@requires_api_key
def test_simple_sets_reps_weight():
    result = parse("3 sets of 10 at 145 pounds")

    assert result["inputUnclear"] is False
    lifts = result["lifts"]
    assert len(lifts) == 1
    assert_numeric_types(lifts)
    assert lifts[0]["sets"] == 3
    assert lifts[0]["reps"] == 10
    assert lifts[0]["weight"] == 145


@requires_api_key
def test_written_numbers():
    result = parse("five sets of five at two twenty five")

    assert result["inputUnclear"] is False
    lifts = result["lifts"]
    assert len(lifts) == 1
    assert_numeric_types(lifts)
    assert lifts[0]["sets"] == 5
    assert lifts[0]["reps"] == 5
    assert lifts[0]["weight"] == 225


@requires_api_key
def test_no_weight_bodyweight():
    result = parse("20 pull-ups")

    assert result["inputUnclear"] is False
    lifts = result["lifts"]
    assert len(lifts) == 1
    assert_numeric_types(lifts)
    assert lifts[0]["reps"] == 20
    assert lifts[0]["weight"] is None


@requires_api_key
def test_default_sets_to_one_when_not_stated():
    result = parse("10 reps at 135 pounds")

    assert result["inputUnclear"] is False
    lifts = result["lifts"]
    assert len(lifts) == 1
    assert lifts[0]["sets"] == 1
    assert lifts[0]["reps"] == 10
    assert lifts[0]["weight"] == 135


# --- Multi-weight inputs (drop sets, pyramids) ---


@requires_api_key
def test_drop_set():
    result = parse("drop set, 20 reps at 100 pounds, 20 reps at 50, 20 reps at 20")

    assert result["inputUnclear"] is False
    lifts = result["lifts"]
    assert len(lifts) == 3
    assert_numeric_types(lifts)
    assert lifts[0] == {"sets": 1, "reps": 20, "weight": 100}
    assert lifts[1] == {"sets": 1, "reps": 20, "weight": 50}
    assert lifts[2] == {"sets": 1, "reps": 20, "weight": 20}


@requires_api_key
def test_pyramid_set():
    result = parse("pyramid set — 10 at 135, 8 at 155, 6 at 175")

    assert result["inputUnclear"] is False
    lifts = result["lifts"]
    assert len(lifts) == 3
    assert_numeric_types(lifts)
    weights = [l["weight"] for l in lifts]
    assert 135 in weights
    assert 155 in weights
    assert 175 in weights


# --- Unit handling ---


@requires_api_key
def test_kg_units():
    result = parse("3 sets of 8 at 60 kilos", units="kg")

    assert result["inputUnclear"] is False
    lifts = result["lifts"]
    assert len(lifts) == 1
    assert lifts[0]["weight"] == 60


# --- Garbled / unclear input ---


@requires_api_key
def test_badly_garbled_input():
    result = parse("Play some squat of my Mexican 180 pounds")

    assert result["inputUnclear"] is True


@requires_api_key
def test_random_noise_input():
    result = parse("sadfjkl asjklsd fjkl 123 dkdkd")

    assert result["inputUnclear"] is True


@requires_api_key
def test_clear_input_not_flagged():
    result = parse("bench press 3 sets of 10 at 185 pounds")

    assert result["inputUnclear"] is False
    assert len(result["lifts"]) == 1
