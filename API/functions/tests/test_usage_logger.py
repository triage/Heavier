"""Cost math + structured log emission for usage_logger."""
import json
import os
import sys
from unittest.mock import MagicMock

import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

sys.modules['firebase_functions'] = MagicMock()
sys.modules['firebase_functions.params'] = MagicMock()

import usage_logger
from usage_logger import _compute_cost, track


def test_cost_haiku_round_numbers():
    assert _compute_cost("claude-haiku-4-5-20251001", 1_000_000, 1_000_000) == 6.0


def test_cost_sonnet_round_numbers():
    assert _compute_cost("claude-sonnet-4-5-20250929", 1_000_000, 1_000_000) == 18.0


def test_cost_unknown_model_is_zero():
    assert _compute_cost("not-a-real-model", 100, 100) == 0.0


def test_cost_proportional():
    cost = _compute_cost("claude-haiku-4-5-20251001", 500, 200)
    # 500 in × $1/Mtok = 0.0005, 200 out × $5/Mtok = 0.001
    assert cost == pytest.approx(0.0015, abs=1e-6)


class _FakeUsage:
    def __init__(self, input_tokens=0, output_tokens=0, total_tokens=None, requests=1):
        self.input_tokens = input_tokens
        self.output_tokens = output_tokens
        if total_tokens is not None:
            self.total_tokens = total_tokens
        self.requests = requests


def _capture_logs(monkeypatch):
    captured: list[str] = []
    monkeypatch.setattr(usage_logger.logger, "info", lambda msg: captured.append(msg))
    return captured


def test_track_emits_structured_log(monkeypatch):
    captured = _capture_logs(monkeypatch)

    with track("lift_resolve_params", "claude-haiku-4-5-20251001") as t:
        t.record(_FakeUsage(input_tokens=400, output_tokens=50, requests=1))

    assert len(captured) == 1
    payload = json.loads(captured[0])
    assert payload["event"] == "llm_call"
    assert payload["function"] == "lift_resolve_params"
    assert payload["model"] == "claude-haiku-4-5-20251001"
    assert payload["input_tokens"] == 400
    assert payload["output_tokens"] == 50
    assert payload["total_tokens"] == 450
    assert payload["requests"] == 1
    assert "duration_ms" in payload
    assert payload["cost_usd"] == pytest.approx(0.00065, abs=1e-6)


def test_track_handles_missing_usage(monkeypatch):
    captured = _capture_logs(monkeypatch)

    with track("workout_summary", "claude-sonnet-4-5-20250929"):
        pass

    payload = json.loads(captured[0])
    assert payload["input_tokens"] == 0
    assert payload["output_tokens"] == 0
    assert payload["cost_usd"] == 0.0


def test_track_handles_alt_field_names(monkeypatch):
    """pydantic_ai older versions used request_tokens / response_tokens."""
    captured = _capture_logs(monkeypatch)

    alt = type("AltUsage", (), {
        "request_tokens": 100,
        "response_tokens": 25,
        "requests": 1,
    })()

    with track("exercise_goal", "claude-sonnet-4-5-20250929") as t:
        t.record(alt)

    payload = json.loads(captured[0])
    assert payload["input_tokens"] == 100
    assert payload["output_tokens"] == 25
    assert payload["total_tokens"] == 125
