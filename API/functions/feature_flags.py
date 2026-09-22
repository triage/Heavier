"""Server-side feature flags read from Firebase Remote Config.

Flags live in the Remote Config **Server** template (not the Client template
the iOS app reads), fetched through `firebase_admin.remote_config`. The
template is cached per Cloud Function instance for `Constants.CACHE_TTL_SECONDS`
so a flip in the console reaches every instance within that window without a
Remote Config fetch on every request.

Every failure — no Firebase app, missing IAM permission, network error — reads
as "flag off". Flags here gate experimental paths, so the safe answer when
Remote Config can't be reached is the existing behaviour.
"""
from __future__ import annotations

import asyncio
import threading
import time
from typing import Any, Callable

from firebase_admin import remote_config

from error_logging import log_exception

FUNCTION_NAME = "feature_flags"

# Remote Config parameter that routes the typed classification functions
# (movement type resolution and recommendation) to TypeSafe Jev instead of
# Claude Haiku.
JEV_FLAG = "jev"


class Constants:
    # How long a fetched template is trusted before refetching. One minute
    # keeps a console flip effectively immediate while bounding Remote Config
    # traffic to one fetch per instance per minute.
    CACHE_TTL_SECONDS = 60.0


_DEFAULT_CONFIG = {JEV_FLAG: "false"}

_lock = threading.Lock()
_cached_config: Any = None
_cached_at: float | None = None


def _load_config() -> Any:
    """Fetch the server template and evaluate it into a `ServerConfig`."""
    template = remote_config.init_server_template(default_config=_DEFAULT_CONFIG)
    asyncio.run(template.load())
    return template.evaluate()


def _config(clock: Callable[[], float]) -> Any:
    global _cached_config, _cached_at
    with _lock:
        now = clock()
        if _cached_at is not None and now - _cached_at < Constants.CACHE_TTL_SECONDS:
            return _cached_config
        try:
            _cached_config = _load_config()
        except Exception as exc:  # noqa: BLE001 — any failure means "flags off"
            log_exception(
                FUNCTION_NAME,
                exc,
                message=f"{FUNCTION_NAME}: Remote Config load failed; flags default off",
                severity="WARNING",
            )
            _cached_config = None
        # Cache failures too, so an outage costs one fetch per TTL rather than
        # one per request.
        _cached_at = now
        return _cached_config


def is_enabled(flag: str, *, clock: Callable[[], float] = time.monotonic) -> bool:
    """Whether boolean `flag` is on. False when Remote Config is unavailable."""
    config = _config(clock)
    if config is None:
        return False
    try:
        return bool(config.get_boolean(flag))
    except Exception:  # noqa: BLE001 — unparseable value reads as off
        return False


def use_jev(*, clock: Callable[[], float] = time.monotonic) -> bool:
    """Whether the `jev` flag routes classification calls to TypeSafe Jev."""
    return is_enabled(JEV_FLAG, clock=clock)


def _reset_cache() -> None:
    """Drop the cached template. Tests only."""
    global _cached_config, _cached_at
    with _lock:
        _cached_config = None
        _cached_at = None
