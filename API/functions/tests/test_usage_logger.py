"""Cost math + structured log emission for usage_logger."""
import os
import sys
from unittest.mock import MagicMock

import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from conftest import stub_firebase_params

sys.modules['firebase_functions'] = MagicMock()
# Not a MagicMock: the `SecretParam`s built against this entry are shared with
# every test that runs after this module. See `conftest.StubSecretParam`.
stub_firebase_params()

import usage_logger
from usage_logger import _compute_cost, track


def test_cost_haiku_round_numbers():
    assert _compute_cost("claude-haiku-4-5-20251001", 1_000_000, 1_000_000) == 6.0


def test_cost_sonnet_round_numbers():
    assert _compute_cost("claude-sonnet-5-5", 1_000_000, 1_000_000) == 12.0


def test_cost_unknown_model_is_zero():
    assert _compute_cost("not-a-real-model", 100, 100) == 0.0


def test_cost_proportional():
    cost = _compute_cost("claude-haiku-4-5-20251001", 500, 200)
    # 500 in × $1/Mtok = 0.0005, 200 out × $5/Mtok = 0.001
    assert cost == pytest.approx(0.0015, abs=1e-6)


def test_cost_includes_cache_write_at_5m_multiplier():
    # 1M cache-write tokens on sonnet @ $2/Mtok input rate * 1.25 = 2.5
    cost = _compute_cost(
        "claude-sonnet-5-5", 0, 0, cache_write_tokens=1_000_000, cache_ttl="5m"
    )
    assert cost == pytest.approx(2.5, abs=1e-6)


def test_cost_includes_cache_write_at_1h_multiplier():
    # 1M cache-write tokens on sonnet @ $2/Mtok input rate * 2.0 = 4.0
    cost = _compute_cost(
        "claude-sonnet-5-5", 0, 0, cache_write_tokens=1_000_000, cache_ttl="1h"
    )
    assert cost == pytest.approx(4.0, abs=1e-6)


def test_cost_includes_cache_read_at_discounted_rate():
    # 1M cache-read tokens on sonnet @ $2/Mtok input rate * 0.1 = 0.2
    cost = _compute_cost(
        "claude-sonnet-5-5", 0, 0, cache_read_tokens=1_000_000
    )
    assert cost == pytest.approx(0.2, abs=1e-6)


def test_cost_sums_all_four_disjoint_token_buckets():
    cost = _compute_cost(
        "claude-sonnet-5-5",
        input_tokens=1_000_000,
        output_tokens=1_000_000,
        cache_write_tokens=1_000_000,
        cache_read_tokens=1_000_000,
        cache_ttl="5m",
    )
    # 2.0 (input) + 10.0 (output) + 2.5 (cache write) + 0.2 (cache read)
    assert cost == pytest.approx(14.7, abs=1e-6)


class _FakeUsage:
    def __init__(
        self,
        input_tokens=0,
        output_tokens=0,
        total_tokens=None,
        requests=1,
        cache_write_tokens=0,
        cache_read_tokens=0,
    ):
        self.input_tokens = input_tokens
        self.output_tokens = output_tokens
        if total_tokens is not None:
            self.total_tokens = total_tokens
        self.requests = requests
        self.cache_write_tokens = cache_write_tokens
        self.cache_read_tokens = cache_read_tokens


def _capture_logs(monkeypatch):
    """Collect the structured fields of each emitted entry.

    `track` passes them as keyword arguments (not as a JSON blob in the
    message) so Cloud Logging lifts them to `jsonPayload.*`, so the kwargs are
    what the assertions below care about.
    """
    captured: list[dict] = []

    class _Logger:
        def info(self, msg, **fields):
            captured.append(fields)

    # Replace the whole `logger` rather than its `info`: which `logger` the
    # module captured depends on which test module imported `usage_logger`
    # first, and some of those (stubbed `firebase_functions` mocks) reject
    # setting `info`.
    monkeypatch.setattr(usage_logger, "logger", _Logger())
    return captured


def test_track_emits_structured_log(monkeypatch):
    captured = _capture_logs(monkeypatch)

    with track("lift_resolve_params", "claude-haiku-4-5-20251001") as t:
        t.record(_FakeUsage(input_tokens=400, output_tokens=50, requests=1))

    assert len(captured) == 1
    payload = captured[0]
    assert payload["event"] == "llm_call"
    assert payload["function"] == "lift_resolve_params"
    assert payload["model"] == "claude-haiku-4-5-20251001"
    assert payload["input_tokens"] == 400
    assert payload["output_tokens"] == 50
    assert payload["total_tokens"] == 450
    assert payload["cache_write_tokens"] == 0
    assert payload["cache_read_tokens"] == 0
    assert payload["requests"] == 1
    assert "duration_ms" in payload
    assert payload["cost_usd"] == pytest.approx(0.00065, abs=1e-6)
    assert payload["ok"] is True
    assert payload["error_type"] is None


def test_track_emits_cache_tokens_and_uses_ttl_multiplier(monkeypatch):
    captured = _capture_logs(monkeypatch)

    with track("workout_summary", "claude-sonnet-5-5", cache_ttl="1h") as t:
        t.record(
            _FakeUsage(
                input_tokens=100,
                output_tokens=50,
                cache_write_tokens=2000,
                cache_read_tokens=8000,
            )
        )

    payload = captured[0]
    assert payload["cache_write_tokens"] == 2000
    assert payload["cache_read_tokens"] == 8000
    expected = _compute_cost(
        "claude-sonnet-5-5", 100, 50, 2000, 8000, cache_ttl="1h"
    )
    assert payload["cost_usd"] == pytest.approx(expected, abs=1e-9)


def test_track_handles_missing_usage(monkeypatch):
    captured = _capture_logs(monkeypatch)

    with track("workout_summary", "claude-sonnet-5-5"):
        pass

    payload = captured[0]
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

    with track("exercise_goal", "claude-sonnet-5-5") as t:
        t.record(alt)

    payload = captured[0]
    assert payload["input_tokens"] == 100
    assert payload["output_tokens"] == 25
    assert payload["total_tokens"] == 125


def test_track_marks_a_failed_call_and_names_the_error(monkeypatch):
    """A raising call must be distinguishable from a zero-token success.

    Without `ok`, both emit the same all-zeros payload and no error rate can be
    derived from this log stream.
    """
    captured = _capture_logs(monkeypatch)

    with pytest.raises(TimeoutError):
        with track("workout_summary", "claude-sonnet-5-5"):
            raise TimeoutError("upstream took too long")

    assert len(captured) == 1
    payload = captured[0]
    assert payload["ok"] is False
    assert payload["error_type"] == "TimeoutError"
    assert payload["function"] == "workout_summary"


def test_track_records_a_failure_after_usage_was_reported(monkeypatch):
    """A stream that dies mid-flight still bills for the tokens it consumed."""
    captured = _capture_logs(monkeypatch)

    with pytest.raises(RuntimeError):
        with track("workout_trends_stream", "claude-sonnet-5-5") as t:
            t.record(_FakeUsage(input_tokens=1000, output_tokens=200))
            raise RuntimeError("connection reset")

    payload = captured[0]
    assert payload["ok"] is False
    assert payload["error_type"] == "RuntimeError"
    assert payload["input_tokens"] == 1000
    assert payload["cost_usd"] > 0


def test_track_records_cancellation_as_a_failure(monkeypatch):
    """Abandoned streams raise BaseException subclasses, not Exception."""
    captured = _capture_logs(monkeypatch)

    with pytest.raises(KeyboardInterrupt):
        with track("workout_summary_stream", "claude-sonnet-5-5"):
            raise KeyboardInterrupt()

    assert captured[0]["ok"] is False
    assert captured[0]["error_type"] == "KeyboardInterrupt"


def test_track_reraises_the_original_exception(monkeypatch):
    """Recording an outcome must not swallow or replace the failure."""
    _capture_logs(monkeypatch)
    sentinel = ValueError("the original")

    with pytest.raises(ValueError) as caught:
        with track("exercise_goal", "claude-sonnet-5-5"):
            raise sentinel

    assert caught.value is sentinel
