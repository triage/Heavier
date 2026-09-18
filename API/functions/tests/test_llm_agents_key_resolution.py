"""Regression guard for the API-key plumbing in `llm_agents`.

The whole integration suite once failed in a full run while passing one test at
a time. Chain: a test module stubbed `firebase_functions.params` with a bare
`MagicMock`, `shared_params` built `ANTHROPIC_API_KEY` against it and got a
`SecretParam` whose `.value` was an auto-generated `MagicMock`, `llm_agents`
bound that object at import time, and `_model`'s `lru_cache` froze an
`AnthropicProvider` around the non-string key for the rest of the process. The
symptom surfaced three layers away, in httpx assembling the `X-Api-Key` header:
"sequence item 0: expected str instance, MagicMock found".

Nothing here spends money or needs a live key — these assert the shape of what
`llm_agents` resolves, not that it works against Anthropic. They are written so
they fail in a full-suite run (where the stubs are installed) if the isolation
regresses, and pass in isolation too.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from conftest import StubSecretParam, stub_firebase_params

stub_firebase_params()

import llm_agents
import shared_params


def test_api_key_resolves_to_a_string():
    """The value handed to the Anthropic SDK must be a real string.

    This is the assertion that fails if any test module puts a `MagicMock`
    where `SecretParam` belongs, whatever the collection order.
    """
    assert isinstance(llm_agents._api_key(), str)


def test_api_key_is_not_captured_at_import_time():
    """`llm_agents` must not hold its own binding to `ANTHROPIC_API_KEY`.

    An import-time `from shared_params import ANTHROPIC_API_KEY` is invisible
    in isolation and unfixable from the outside: replacing
    `sys.modules['shared_params']` afterwards cannot reach the captured name.
    """
    assert not hasattr(llm_agents, "ANTHROPIC_API_KEY")


def test_api_key_follows_the_current_shared_params(monkeypatch):
    """Late binding, proved: swap the module, and the next call follows it."""
    replacement = type(sys)("shared_params")
    replacement.ANTHROPIC_API_KEY = StubSecretParam("HEAVIER_TEST_FAKE_KEY")
    monkeypatch.setitem(sys.modules, "shared_params", replacement)
    monkeypatch.setenv("HEAVIER_TEST_FAKE_KEY", "sk-from-the-replacement")

    assert llm_agents._api_key() == "sk-from-the-replacement"


def test_model_cache_is_keyed_on_the_api_key():
    """A repaired (or rotated) key must not be served a stale client.

    `_model` is cached for connection reuse, so without the key in the cache
    key the first build in a process wins forever.
    """
    llm_agents._model_for_key.cache_clear()
    first = llm_agents._model_for_key("claude-haiku-4-5-20251001", "sk-one")
    again = llm_agents._model_for_key("claude-haiku-4-5-20251001", "sk-one")
    after_rotation = llm_agents._model_for_key("claude-haiku-4-5-20251001", "sk-two")

    assert first is again
    assert after_rotation is not first


def test_secret_param_stub_reads_the_environment(monkeypatch):
    """The stub's contract: `.value` mirrors `os.environ`, defaulting to ''."""
    param = StubSecretParam("HEAVIER_TEST_SECRET")

    assert param.value == ""
    monkeypatch.setenv("HEAVIER_TEST_SECRET", "sk-live")
    assert param.value == "sk-live"


def test_shared_params_exposes_real_secret_params():
    """Sanity check on the stub wiring the rest of the suite depends on."""
    assert isinstance(shared_params.ANTHROPIC_API_KEY.value, str)
    assert isinstance(shared_params.LOGFIRE_TOKEN.value, str)
