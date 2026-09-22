"""Server-side feature flags read from Firebase Remote Config.

Flags live in the Remote Config **Server** template (not the Client template
the iOS app reads), fetched through `firebase_admin.remote_config`. The
template is cached per Cloud Function instance for `Constants.CACHE_TTL_SECONDS`
so a flip in the console reaches every instance within that window without a
Remote Config fetch on every request.

Fetches run on a background thread and never while a lock is held. The
request that finds the cache stale (or empty) starts one refresh and waits for
it for at most `Constants.REFRESH_WAIT_SECONDS`; requests arriving while that
refresh is in flight are served the previous value immediately. firebase-admin's
Remote Config client waits up to 120s and retries 5xx, so an unbounded fetch on
the request path would stall every concurrent request on the instance — the
flag-off Claude path included — whenever Remote Config is slow.

The triggering request waits rather than being served the stale value because
these functions see little traffic: requests usually arrive more than a TTL
apart, so serving stale would make every request use the template fetched by
the one before it (a console flip would take two requests to land). Cloud Run
also throttles CPU once a response is sent, so a refresh left to run after the
request may not finish before the next one arrives.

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
    # How long the request that triggers a refresh waits for it before falling
    # back to the cached value (or "off" on a fresh instance). A healthy fetch
    # takes well under this; a slow one must not hold up the request it
    # arrived with.
    REFRESH_WAIT_SECONDS = 2.0


_DEFAULT_CONFIG = {JEV_FLAG: "false"}

# Guards the fields below. Never held across a Remote Config fetch.
_lock = threading.Lock()
_cached_config: Any = None
_cached_at: float | None = None
_refresh_thread: threading.Thread | None = None


def _load_config() -> Any:
    """Fetch the server template and evaluate it into a `ServerConfig`."""
    template = remote_config.init_server_template(default_config=_DEFAULT_CONFIG)
    asyncio.run(template.load())
    return template.evaluate()


def _refresh(clock: Callable[[], float]) -> None:
    """Fetch the template and publish it. Runs on the refresh thread."""
    global _cached_config, _cached_at, _refresh_thread
    try:
        config = _load_config()
    except Exception as exc:  # noqa: BLE001 — any failure means "flags off"
        log_exception(
            FUNCTION_NAME,
            exc,
            message=f"{FUNCTION_NAME}: Remote Config load failed; flags default off",
            severity="WARNING",
        )
        config = None
    with _lock:
        _cached_config = config
        # Cache failures too, so an outage costs one fetch per TTL rather than
        # one per request.
        _cached_at = clock()
        _refresh_thread = None


def _config(clock: Callable[[], float]) -> Any:
    global _refresh_thread
    with _lock:
        now = clock()
        if _cached_at is not None and now - _cached_at < Constants.CACHE_TTL_SECONDS:
            return _cached_config
        if _refresh_thread is not None and _cached_at is not None:
            # Another request is already refreshing: serve the stale value.
            return _cached_config
        if _refresh_thread is None:
            _refresh_thread = threading.Thread(
                target=_refresh, args=(clock,), name="remote-config-refresh", daemon=True
            )
            _refresh_thread.start()
        refresh = _refresh_thread

    refresh.join(timeout=Constants.REFRESH_WAIT_SECONDS)
    with _lock:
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


def _wait_for_refresh() -> None:
    """Block until any in-flight refresh finishes. Tests only."""
    with _lock:
        thread = _refresh_thread
    if thread is not None:
        thread.join()


def _reset_cache() -> None:
    """Drop the cached template. Tests only."""
    global _cached_config, _cached_at, _refresh_thread
    _wait_for_refresh()
    with _lock:
        _cached_config = None
        _cached_at = None
        _refresh_thread = None
