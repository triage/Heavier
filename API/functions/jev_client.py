"""pydantic-ai Agents backed by TypeSafe Jev, for typed classification decisions.

The counterpart to `llm_agents.py` for System One questions. Jev runs as a
pydantic-ai model (`pydantic_ai.models.typesafe`), so each call is an ordinary
`Agent.run_sync` and gets the same Logfire instrumentation as the Claude
agents via `Agent.instrument_all()` in `main.py`.

An agent's `output_type` *is* its questions: each field becomes one Jev
question, and the field's description is what Jev is asked. A `Literal` /
`Enum` field is a pick-one (Choice), a `float` bounded to 0..1 is a yes/no
answered with its probability (Noul). The prompt is only the material being
judged. Per-field confidence comes back in `provider_details["confidence"]`,
and each pick-one's full distribution in `provider_details["probabilities"]`.

`TYPESAFE_API_KEY` is read lazily for the same reason `llm_agents._api_key`
is: Firebase `SecretParam.value` only resolves inside a handler invocation,
and the test suite swaps `shared_params` between module imports.

Callers are expected to fall back to their Claude path on any exception from
`run`, so the client is tuned to fail fast rather than retry hard.
"""
from __future__ import annotations

import asyncio
from typing import Any, Callable

from pydantic_ai import Agent
from pydantic_ai.agent import AgentRunResult
from pydantic_ai.models.typesafe import TypeSafeModel, TypeSafeModelSettings
from pydantic_ai.providers.typesafe import TypeSafeProvider
from typesafe_sdk import AsyncTypeSafeClient, RetryPolicy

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


def _client() -> AsyncTypeSafeClient:
    """A new TypeSafe client, for one call only.

    Never cache it: its connection pool is bound to the event loop that first
    used it, and every `run` runs on a loop of its own, so a shared client
    fails every call after the first with "bound to a different event loop".
    """
    return AsyncTypeSafeClient(
        api_key=_api_key(),
        timeout=Constants.TIMEOUT_SECONDS,
        retry=RetryPolicy(max_retries=Constants.MAX_RETRIES),
    )


def _model(client: AsyncTypeSafeClient) -> TypeSafeModel:
    return TypeSafeModel(
        JEV_MODEL,
        provider=TypeSafeProvider(typesafe_client=client),
        settings=TypeSafeModelSettings(timeout=Constants.TIMEOUT_SECONDS),
    )


def lazy_jev_agent(
    *, name: str, output_type: Any, instructions: str | None = None
) -> Callable[[], Agent]:
    """Defer Jev agent construction until first call. See `llm_agents.lazy_agent`.

    `name` labels the agent's Logfire span (use the function name).
    `instructions` go to Jev as shared framing alongside every field's question.
    """
    cached: Agent | None = None

    def _get() -> Agent:
        nonlocal cached
        if cached is None:
            cached = Agent(None, name=name, output_type=output_type, instructions=instructions)
        return cached

    return _get


def run(function_name: str, agent: Agent, prompt: str) -> AgentRunResult:
    """Run a Jev `agent` on `prompt` (the text being judged), logging usage.

    Each call gets its own client, opened and closed on this call's event loop
    (see `_client`).
    """
    async def _run() -> AgentRunResult:
        async with _client() as client:
            return await agent.run(prompt, model=_model(client))

    with track(function_name, JEV_MODEL) as t:
        result = asyncio.run(_run())
        t.record(result.usage)
    return result


def confidence(result: AgentRunResult, field: str) -> float:
    """Jev's confidence in `field`'s answer, 0 (undecided) to 1."""
    return result.response.provider_details["confidence"][field]


def probabilities(result: AgentRunResult, field: str) -> dict[str, float]:
    """Jev's probability for each option of pick-one `field`, keyed by option value."""
    return dict(result.response.provider_details["probabilities"][field])
