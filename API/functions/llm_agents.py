"""Factory for pydantic-ai Agent instances configured for Anthropic Claude.

One Agent per cloud function; the underlying AnthropicModel (and SDK client)
is cached per model id so the same Anthropic connection is reused across
requests in the same Cloud Function instance.

`build_agent` reads `ANTHROPIC_API_KEY` lazily — Firebase `SecretParam.value`
only resolves inside a handler invocation, so agents must be built on first
call (use the `lazy_agent` wrapper) rather than at module import.
"""
from __future__ import annotations

from functools import lru_cache
from typing import Any, Callable

from pydantic_ai import Agent
from pydantic_ai.models.anthropic import AnthropicModel
from pydantic_ai.providers.anthropic import AnthropicProvider
from pydantic_ai.settings import ModelSettings

from shared_params import ANTHROPIC_API_KEY


@lru_cache(maxsize=None)
def _model(model_id: str) -> AnthropicModel:
    provider = AnthropicProvider(api_key=ANTHROPIC_API_KEY.value)
    return AnthropicModel(model_id, provider=provider)


def build_agent(
    *,
    model_id: str,
    output_type: Any,
    system_prompt: str,
    max_tokens: int,
) -> Agent:
    return Agent(
        _model(model_id),
        output_type=output_type,
        system_prompt=system_prompt,
        model_settings=ModelSettings(max_tokens=max_tokens),
    )


def lazy_agent(
    *,
    model_id: str,
    output_type: Any,
    system_prompt: str,
    max_tokens: int,
) -> Callable[[], Agent]:
    """Defer agent construction until first call.

    Required because module-level `build_agent(...)` would access
    `ANTHROPIC_API_KEY.value` at import time, before Firebase has bound the
    secret to the handler invocation.
    """
    cached: Agent | None = None

    def _get() -> Agent:
        nonlocal cached
        if cached is None:
            cached = build_agent(
                model_id=model_id,
                output_type=output_type,
                system_prompt=system_prompt,
                max_tokens=max_tokens,
            )
        return cached

    return _get
