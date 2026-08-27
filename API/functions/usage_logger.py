"""Structured Cloud Logging emitter for LLM call telemetry.

One JSON line per call. Cloud Logging surfaces JSON payloads under
`jsonPayload.*`, so dashboards can query like:
    jsonPayload.event="llm_call" | sum(jsonPayload.cost_usd) by jsonPayload.function
"""
from __future__ import annotations

import json
import time
from contextlib import contextmanager
from dataclasses import dataclass
from typing import Any, Iterator

from firebase_functions import logger

# Anthropic list pricing per 1M tokens, USD.
# https://www.anthropic.com/pricing — confirm before merging the infra commit.
PRICING: dict[str, dict[str, float]] = {
    "claude-sonnet-4-5-20250929": {"input": 3.00, "output": 15.00},
    "claude-haiku-4-5-20251001": {"input": 1.00, "output": 5.00},
    "claude-sonnet-5": {"input": 2.00, "output": 10.00},
    "claude-opus-5": {"input": 5.00, "output": 25.00},
    "claude-fable-5": {"input": 10.00, "output": 50.00},
}

# Anthropic prompt-caching multipliers, applied against the model's input rate.
# Cache writes cost more than a plain input token (you're paying to populate
# the cache); cache reads cost far less. The write premium depends on the
# cache_control TTL requested at the call site.
CACHE_WRITE_MULTIPLIER: dict[str, float] = {"5m": 1.25, "1h": 2.0}
CACHE_READ_MULTIPLIER = 0.1


@dataclass
class _Tracker:
    function: str
    model: str
    started_at: float
    usage: Any = None

    def record(self, usage: Any) -> None:
        self.usage = usage


def _coerce_tokens(usage: Any) -> tuple[int, int, int, int, int]:
    """Extract (input, output, total, cache_write, cache_read) tokens from a
    pydantic_ai Usage object.

    Field names have varied across pydantic_ai versions
    (input_tokens / request_tokens, output_tokens / response_tokens).
    cache_write_tokens / cache_read_tokens are first-class fields on
    RequestUsage/RunUsage as of pydantic-ai 2.x (normalized from Anthropic's
    cache_creation_input_tokens / cache_read_input_tokens) and default to 0
    when caching isn't in play, so a plain getattr fallback is sufficient.
    """
    if usage is None:
        return 0, 0, 0, 0, 0
    input_tokens = (
        getattr(usage, "input_tokens", None)
        or getattr(usage, "request_tokens", None)
        or 0
    )
    output_tokens = (
        getattr(usage, "output_tokens", None)
        or getattr(usage, "response_tokens", None)
        or 0
    )
    total_tokens = getattr(usage, "total_tokens", None) or (input_tokens + output_tokens)
    cache_write_tokens = getattr(usage, "cache_write_tokens", None) or 0
    cache_read_tokens = getattr(usage, "cache_read_tokens", None) or 0
    return (
        int(input_tokens),
        int(output_tokens),
        int(total_tokens),
        int(cache_write_tokens),
        int(cache_read_tokens),
    )


def _compute_cost(
    model: str,
    input_tokens: int,
    output_tokens: int,
    cache_write_tokens: int = 0,
    cache_read_tokens: int = 0,
    cache_ttl: str = "5m",
) -> float:
    rates = PRICING.get(model)
    if rates is None:
        return 0.0
    # Anthropic reports input_tokens, cache_creation_input_tokens, and
    # cache_read_input_tokens as three disjoint buckets on the same
    # response — sum all three at their respective rates rather than
    # treating input_tokens as already including the cached portion.
    write_multiplier = CACHE_WRITE_MULTIPLIER.get(cache_ttl, 1.25)
    return round(
        (input_tokens / 1_000_000.0) * rates["input"]
        + (output_tokens / 1_000_000.0) * rates["output"]
        + (cache_write_tokens / 1_000_000.0) * rates["input"] * write_multiplier
        + (cache_read_tokens / 1_000_000.0) * rates["input"] * CACHE_READ_MULTIPLIER,
        6,
    )


@contextmanager
def track(function: str, model: str, cache_ttl: str = "5m") -> Iterator[_Tracker]:
    started = time.monotonic()
    tracker = _Tracker(function=function, model=model, started_at=started)
    try:
        yield tracker
    finally:
        duration_ms = int((time.monotonic() - started) * 1000)
        input_tokens, output_tokens, total_tokens, cache_write_tokens, cache_read_tokens = (
            _coerce_tokens(tracker.usage)
        )
        requests = getattr(tracker.usage, "requests", 0) or 0
        cost_usd = _compute_cost(
            model,
            input_tokens,
            output_tokens,
            cache_write_tokens,
            cache_read_tokens,
            cache_ttl,
        )
        payload = {
            "event": "llm_call",
            "function": function,
            "model": model,
            "input_tokens": input_tokens,
            "output_tokens": output_tokens,
            "total_tokens": total_tokens,
            "cache_write_tokens": cache_write_tokens,
            "cache_read_tokens": cache_read_tokens,
            "requests": int(requests),
            "duration_ms": duration_ms,
            "cost_usd": cost_usd,
        }
        logger.info(json.dumps(payload))
