"""TypeSafe Jev client for typed classification decisions.

The counterpart to `llm_agents.py` for System One questions (Choice / Noul /
Score): callers hand over state and questions and get typed answers with
probabilities back, with no JSON to parse.

`TYPESAFE_API_KEY` is read lazily for the same reason `llm_agents._api_key`
is: Firebase `SecretParam.value` only resolves inside a handler invocation,
and the test suite swaps `shared_params` between module imports.

Callers are expected to fall back to their Claude path on any exception from
`ask`, so the client is tuned to fail fast rather than retry hard.
"""
from __future__ import annotations

from functools import lru_cache
from typing import Any, Mapping

from typesafe_sdk import RetryPolicy, SystemOneResponse, TypeSafeClient

from model_config import JEV_MODEL
from usage_logger import track


class Constants:
    # Jev answers classification questions in well under a second; anything
    # slower than this is better served by falling back to Claude.
    TIMEOUT_SECONDS = 5.0
    # One retry absorbs a transient blip. More would stack on top of the
    # Claude fallback's latency when TypeSafe is genuinely down.
    MAX_RETRIES = 1


def _api_key() -> str:
    """Resolve the TypeSafe API key at call time. See `llm_agents._api_key`."""
    import shared_params

    return shared_params.TYPESAFE_API_KEY.value


@lru_cache(maxsize=None)
def _client_for_key(api_key: str) -> TypeSafeClient:
    return TypeSafeClient(
        api_key=api_key,
        model=JEV_MODEL,
        timeout=Constants.TIMEOUT_SECONDS,
        retry=RetryPolicy(max_retries=Constants.MAX_RETRIES),
    )


def _client() -> TypeSafeClient:
    """The cached client, keyed on the API key so a rotated secret gets a fresh one."""
    return _client_for_key(_api_key())


def ask(function_name: str, state: Any, questions: Mapping[str, Any]) -> SystemOneResponse:
    """Ask Jev `questions` about `state` in a single request, logging usage."""
    with track(function_name, JEV_MODEL) as t:
        response = _client().system_one(state=state, questions=questions)
        t.record(response.usage)
    return response
