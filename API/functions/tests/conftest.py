"""Make the function modules importable from the tests, deterministically.

The modules under test (`history_db`, `devtools`, `vocabulary`, …) live in the
parent directory, not on the installed path. That worked by accident until now:
`python -m pytest` puts the working directory on `sys.path`, and a couple of
test modules insert the parent themselves at import time, so whichever of them
pytest happened to collect first fixed the path for everyone after it.

Both crutches are invisible until they aren't. CI runs the bare `pytest`
console script, which does *not* add the working directory, and
`test_coredata_export.py` sorts ahead of every module that does its own insert
— so it was the first to be collected and failed with
`ModuleNotFoundError: No module named 'devtools'` while passing locally.

pytest imports conftest before collecting any test module, so doing it here
makes the import path independent of both the invocation style and the
collection order.

The same reasoning is why the `firebase_functions` stubbing helpers live here
rather than being open-coded per test module. `sys.modules` is process-global
and test modules mutate it at *import* time, so whatever the first-collected
module installs is what everything after it imports against. One shared,
faithful stub makes that harmless; a `MagicMock` per module does not.
"""
import os
import sys
from pathlib import Path
from types import ModuleType
from typing import Iterator
from unittest.mock import MagicMock

import pytest

FUNCTIONS_DIR = Path(__file__).resolve().parent.parent

if str(FUNCTIONS_DIR) not in sys.path:
    sys.path.insert(0, str(FUNCTIONS_DIR))

# The Siri correction review/apply scripts live outside API/functions so that
# merging a review batch never triggers a functions deploy; their tests run here.
SIRI_CORRECTIONS_DIR = FUNCTIONS_DIR.parent / "siri_corrections"

if str(SIRI_CORRECTIONS_DIR) not in sys.path:
    sys.path.insert(0, str(SIRI_CORRECTIONS_DIR))


_PARAMS_MODULE = "firebase_functions.params"

# Marks the stub below so `use_real_firebase_modules` can tell it apart from
# the genuine `firebase_functions.params` and drop it when asked.
_STUB_MARKER = "_heavier_test_stub"


class StubSecretParam:
    """Stand-in for `firebase_functions.params.SecretParam`.

    Faithful in the one way that matters here: `.value` reads the process
    environment, which is exactly what the real `SecretParam` does. Unlike the
    real one it keeps no global registry, so re-declaring a name is not an
    error — test modules get imported and re-imported in ways deployment never
    does.

    A bare `MagicMock()` used to stand in for the whole module instead, and
    that is what broke the suite: `shared_params` would build
    `ANTHROPIC_API_KEY` as an auto-generated `MagicMock` whose `.value` was
    another `MagicMock` rather than a string. `llm_agents` then handed that to
    `AnthropicProvider`, the Anthropic SDK put it in the `X-Api-Key` header,
    and every integration test in the process died in httpx with
    "sequence item 0: expected str instance, MagicMock found". Each one passed
    alone, because alone nothing had installed the mock.
    """

    def __init__(self, name: str, **_kwargs: object) -> None:
        self.name = name

    @property
    def value(self) -> str:
        """Current value of this parameter, or `""` when unset."""
        return os.environ.get(self.name, "")

    def __repr__(self) -> str:
        return f"StubSecretParam({self.name!r})"


def stub_firebase_params() -> None:
    """Register a working `firebase_functions.params` in `sys.modules`.

    Test modules that replace `firebase_functions` with a `MagicMock` have to
    register `params` separately, because a `MagicMock` is not a package and
    `shared_params` does `from firebase_functions.params import SecretParam`.

    Call this instead of assigning a `MagicMock` there. It is idempotent, so
    the order in which test modules happen to be collected stops mattering.

    A no-op unless `firebase_functions` itself has been replaced by a
    MagicMock. When the real package is in play its own `SecretParam` already
    reads the environment correctly, and `firebase_functions.options` reaches
    into `params` for names a stub has no business inventing (`Expression`,
    and whatever the next release adds) — so the real module wins.
    """
    if not isinstance(sys.modules.get("firebase_functions"), MagicMock):
        return

    existing = sys.modules.get(_PARAMS_MODULE)
    if isinstance(existing, ModuleType) and not isinstance(existing, MagicMock):
        return  # the real module, or a stub from an earlier call

    module = ModuleType(_PARAMS_MODULE)
    setattr(module, _STUB_MARKER, True)
    module.SecretParam = StubSecretParam
    sys.modules[_PARAMS_MODULE] = module


def use_real_firebase_modules() -> None:
    """Undo the `sys.modules` mocking other test modules install at import time.

    Several older test modules replace `firebase_functions` (and sometimes
    `firebase_admin`) with a `MagicMock` when they are imported, and pytest
    collects alphabetically — so a module that needs the *real* thing gets
    whatever the run happened to leave behind. A test asserting on
    `https_fn.HttpsError` then passes alone and fails in a full run.

    Dropping the mocks lets the next import bind the real module. Modules
    already imported against a mock keep the mock they captured, which is what
    those tests want.
    """
    for name in list(sys.modules):
        if name.split(".")[0] not in ("firebase_functions", "firebase_admin"):
            continue
        module = sys.modules[name]
        if isinstance(module, MagicMock) or getattr(module, _STUB_MARKER, False):
            del sys.modules[name]


# Any syntactically valid string will do — it is never sent anywhere, because
# nothing that uses it makes a request.
_PLACEHOLDER_API_KEY = "sk-ant-placeholder-for-unit-tests"


@pytest.fixture(scope="session", autouse=True)
def anthropic_api_key_present() -> Iterator[None]:
    """Guarantee `ANTHROPIC_API_KEY` is set to *something* for the session.

    Several unit tests build a real Agent to check wiring — tool registration,
    deps plumbing — and then drive it with an offline model, so they make no
    API call but still construct an `AnthropicProvider`, which rejects an empty
    key outright ("Set the `ANTHROPIC_API_KEY` environment variable..."). The
    CI unit job deliberately has no secret, so without this they would only
    pass by accident: they used to survive on a `MagicMock` standing in for the
    key, which is the accident this whole stub arrangement exists to remove.

    An existing key is left untouched, so this can never make an integration
    test run against a placeholder: those skip themselves when the variable was
    unset at import time, which is exactly when this fixture fills it in.
    """
    if os.environ.get("ANTHROPIC_API_KEY"):
        yield
        return

    with pytest.MonkeyPatch.context() as mp:
        mp.setenv("ANTHROPIC_API_KEY", _PLACEHOLDER_API_KEY)
        yield
