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
}


@dataclass
class _Tracker:
    function: str
    model: str
    started_at: float
    usage: Any = None

    def record(self, usage: Any) -> None:
        self.usage = usage


def _coerce_tokens(usage: Any) -> tuple[int, int, int]:
    """Extract (input, output, total) tokens from a pydantic_ai Usage object.

    Field names have varied across pydantic_ai versions
    (input_tokens / request_tokens, output_tokens / response_tokens).
    """
    if usage is None:
        return 0, 0, 0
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
    return int(input_tokens), int(output_tokens), int(total_tokens)


def _compute_cost(model: str, input_tokens: int, output_tokens: int) -> float:
    rates = PRICING.get(model)
    if rates is None:
        return 0.0
    return round(
        (input_tokens / 1_000_000.0) * rates["input"]
        + (output_tokens / 1_000_000.0) * rates["output"],
        6,
    )


@contextmanager
def track(function: str, model: str) -> Iterator[_Tracker]:
    started = time.monotonic()
    tracker = _Tracker(function=function, model=model, started_at=started)
    try:
        yield tracker
    finally:
        duration_ms = int((time.monotonic() - started) * 1000)
        input_tokens, output_tokens, total_tokens = _coerce_tokens(tracker.usage)
        requests = getattr(tracker.usage, "requests", 0) or 0
        cost_usd = _compute_cost(model, input_tokens, output_tokens)
        payload = {
            "event": "llm_call",
            "function": function,
            "model": model,
            "input_tokens": input_tokens,
            "output_tokens": output_tokens,
            "total_tokens": total_tokens,
            "requests": int(requests),
            "duration_ms": duration_ms,
            "cost_usd": cost_usd,
        }
        logger.info(json.dumps(payload))
