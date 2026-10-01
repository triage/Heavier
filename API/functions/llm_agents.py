"""Factory for pydantic-ai Agent instances configured for Anthropic Claude.

One Agent per cloud function; the underlying AnthropicModel (and SDK client)
is cached per model id so the same Anthropic connection is reused across
requests in the same Cloud Function instance.

`build_agent` reads `ANTHROPIC_API_KEY` lazily — Firebase `SecretParam.value`
only resolves inside a handler invocation, so agents must be built on first
call (use the `lazy_agent` wrapper) rather than at module import.

`stream_sse` bridges pydantic-ai's async streaming into the sync WSGI
generator that Firebase `https_fn.on_request` handlers return, preserving
the SSE wire format `data: {"text": "..."}\\n\\n` ... `data: [DONE]\\n\\n`.
"""
from __future__ import annotations

import asyncio
import json
import queue
import threading
from functools import lru_cache
from typing import Any, Callable, Iterator, Sequence

from pydantic_ai import Agent
from pydantic_ai.models.anthropic import AnthropicModel, AnthropicModelSettings
from pydantic_ai.providers.anthropic import AnthropicProvider
from pydantic_ai.settings import ModelSettings

from error_logging import log_exception
from model_config import CLAUDE_SONNET_THINKING
from usage_logger import track


def _api_key() -> str:
    """Resolve the Anthropic API key, at call time.

    Deliberately not `from shared_params import ANTHROPIC_API_KEY` at module
    scope. That is a name binding, not a live reference: it captures whichever
    `SecretParam` object existed when this module was first imported, and
    nothing that later replaces `sys.modules['shared_params']` can reach it.
    Production never notices, but the test suite swaps `shared_params` and
    `firebase_functions.params` around between module imports, so an
    import-time binding is how one test module's stub leaks into every test
    that runs after it. Going through `sys.modules` on each call keeps the
    lookup honest.
    """
    import shared_params

    return shared_params.ANTHROPIC_API_KEY.value


@lru_cache(maxsize=None)
def _model_for_key(model_id: str, api_key: str) -> AnthropicModel:
    return AnthropicModel(model_id, provider=AnthropicProvider(api_key=api_key))


def _model(model_id: str) -> AnthropicModel:
    """The cached AnthropicModel for `model_id`.

    Keyed on the API key as well as the model id so that a rotated secret — or,
    in tests, a repaired one — produces a fresh client instead of being served
    a client built around the stale value for the life of the process.
    """
    return _model_for_key(model_id, _api_key())


def sonnet_model_settings(max_tokens: int) -> AnthropicModelSettings:
    """Model settings for the `CLAUDE_SONNET_MODEL` agents: thinking off.

    See `CLAUDE_SONNET_THINKING` for why. Pass as `model_settings=` to
    `lazy_agent`/`build_agent`.
    """
    return AnthropicModelSettings(
        max_tokens=max_tokens,
        anthropic_thinking=CLAUDE_SONNET_THINKING,  # type: ignore[typeddict-item]
    )


def build_agent(
    *,
    model_id: str,
    output_type: Any,
    max_tokens: int,
    system_prompt: str | None = None,
    deps_type: Any = None,
    tools: Sequence[Any] | None = None,
    model_settings: ModelSettings | None = None,
    retries: int | None = None,
) -> Agent:
    """Construct an Agent.

    `deps_type` and `tools` exist for tool-using agents (see
    `history_analysis_core.py`): the agent is built once and cached, so any
    per-request state — a database connection, for instance — has to arrive
    through `RunContext.deps` at call time rather than being captured in a
    closure at construction time.

    `model_settings` overrides the default when a caller needs
    provider-specific settings (thinking, effort, task budgets). Callers that
    pass it are responsible for including `max_tokens` themselves.
    """
    kwargs: dict[str, Any] = {
        "output_type": output_type,
        "model_settings": model_settings or ModelSettings(max_tokens=max_tokens),
    }
    if system_prompt is not None:
        kwargs["system_prompt"] = system_prompt
    if deps_type is not None:
        kwargs["deps_type"] = deps_type
    if tools:
        kwargs["tools"] = list(tools)
    if retries is not None:
        kwargs["retries"] = retries
    return Agent(_model(model_id), **kwargs)


def lazy_agent(
    *,
    model_id: str,
    output_type: Any,
    max_tokens: int,
    system_prompt: str | None = None,
    deps_type: Any = None,
    tools: Sequence[Any] | None = None,
    model_settings: ModelSettings | None = None,
    retries: int | None = None,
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
                deps_type=deps_type,
                tools=tools,
                model_settings=model_settings,
                retries=retries,
            )
        return cached

    return _get


_STREAM_QUEUE_MAXSIZE = 64
_STREAM_SENTINEL = object()


def stream_sse(
    agent: Agent,
    user_prompt: str | list,
    *,
    function_name: str,
    model_id: str,
    cache_ttl: str = "5m",
) -> Iterator[str]:
    """Drive `agent.run_stream(user_prompt)` and yield SSE-formatted strings.

    `user_prompt` may be a plain string or a list of content parts (e.g.
    `[static_text, CachePoint(ttl=...), dynamic_text]`) when the caller wants
    to mark an Anthropic prompt-caching boundary.

    Preserves the exact wire format the iOS client expects:
        data: {"text": "<chunk>"}\\n\\n
        ...
        data: [DONE]\\n\\n

    Errors during streaming emit:
        data: {"error": "Streaming failed"}\\n\\n

    A daemon thread runs the async producer; the calling sync generator pops
    deltas off a bounded queue. Usage is logged once after the stream
    completes, same as the non-streaming functions.
    """
    q: queue.Queue = queue.Queue(maxsize=_STREAM_QUEUE_MAXSIZE)

    async def producer() -> None:
        try:
            with track(function_name, model_id, cache_ttl=cache_ttl) as t:
                async with agent.run_stream(user_prompt) as result:
                    async for delta in result.stream_text(delta=True):
                        q.put(delta)
                    t.record(result.usage)
        except Exception as exc:  # noqa: BLE001
            q.put(exc)
        finally:
            q.put(_STREAM_SENTINEL)

    def run_producer() -> None:
        try:
            asyncio.run(producer())
        except Exception as exc:  # noqa: BLE001 — final safety net; producer above already enqueues failures
            log_exception(
                function_name, exc, message=f"{function_name}: stream_sse producer crashed"
            )
            q.put(exc)
            q.put(_STREAM_SENTINEL)

    threading.Thread(target=run_producer, daemon=True).start()

    while True:
        item = q.get()
        if item is _STREAM_SENTINEL:
            break
        if isinstance(item, Exception):
            log_exception(function_name, item, message=f"{function_name}: streaming failed")
            yield f"data: {json.dumps({'error': 'Streaming failed'})}\n\n"
            return
        yield f"data: {json.dumps({'text': item})}\n\n"

    yield "data: [DONE]\n\n"
