"""Use trusted pooled Siri mishearings in the name resolvers.

A pair is trusted once the owner merged a review PR approving it (see
`siri_pool`). For one request, a trusted pair is usable only when:

- the `siri_pool_use` Remote Config flag is on;
- the user has the pair's exercise (it is in `recent_exercises`);
- the heard name is NOT one of the user's own exercises (never hijack a real one);
- the user has no personal correction for that heard name (personal wins);
- the user hasn't rejected that pooled pair before (`pooled_suppressed`);
- no other usable pair maps the same heard name somewhere else.

Pooled pairs apply only by exact (whitespace- and case-insensitive) match on
the heard name and never go into an LLM prompt: from a model's answer the
server couldn't tell a pooled correction apart from the user simply saying
their exercise correctly.
"""
from __future__ import annotations

import threading
import time
from concurrent.futures import Future, ThreadPoolExecutor
from typing import Any, Callable

from error_logging import log_exception
from feature_flags import is_enabled
from name_corrections import NameCorrection, clean_name
from siri_pool import COLLECTION, PAIRS, Status

FUNCTION_NAME = "siri_pool_serving"

# Remote Config server flag that turns pooled corrections on.
POOL_FLAG = "siri_pool_use"
# Source reported when a pooled pair resolved the name.
POOLED_CORRECTION_SOURCE = "pooled_correction"
# Request field listing heard names the user rejected. Apps that understand
# pooled corrections always send it (empty when there are none); older apps
# don't, and never get a `pooled_correction` they couldn't confirm or reject.
SUPPRESSED_FIELD = "pooled_suppressed"


def client_supports_pooled(data: Any) -> bool:
    """Whether the request comes from an app that handles `pooled_correction`."""
    return isinstance(data, dict) and isinstance(data.get(SUPPRESSED_FIELD), list)


class Constants:
    # How long a language's trusted pairs are reused before re-reading them.
    # A merged review reaches every instance within this; the pairs change at
    # most daily, so 10 minutes costs nothing in freshness.
    CACHE_TTL_SECONDS = 600.0
    # Longest a Firestore read may hold up a Siri request. On timeout the last
    # good pairs (or none) are used and the read is retried after the TTL.
    LOAD_TIMEOUT_SECONDS = 2.0
    # Most suppressed heard names a request may carry; matches the cap on
    # personal corrections.
    MAX_SUPPRESSED = 50
    # Threads that load the flag and trusted pairs while a request's LLM call
    # runs. A load is one short Firestore query, so a few cover an instance's
    # 10 concurrent requests; loads for one language share a single read.
    PREFETCH_WORKERS = 2


_lock = threading.Lock()
_cache: dict[str, tuple[float, list[NameCorrection]]] = {}
# One lock per language, held while that language's pairs are read, so
# requests that find the cache stale at the same time share one read.
_load_locks: dict[str, threading.Lock] = {}
_prefetcher = ThreadPoolExecutor(max_workers=Constants.PREFETCH_WORKERS, thread_name_prefix="siri-pool-prefetch")


def _reset_cache() -> None:
    """Tests only."""
    with _lock:
        _cache.clear()
        _load_locks.clear()


def _load_lock(lang: str) -> threading.Lock:
    with _lock:
        return _load_locks.setdefault(lang, threading.Lock())


def _fresh(lang: str, now: float) -> list[NameCorrection] | None:
    with _lock:
        cached = _cache.get(lang)
    if cached is not None and now - cached[0] < Constants.CACHE_TTL_SECONDS:
        return cached[1]
    return None


def _load_trusted(lang: str) -> list[NameCorrection]:
    from firebase_admin import firestore
    from google.cloud.firestore_v1.base_query import FieldFilter

    query = (
        firestore.client().collection(COLLECTION).document(lang).collection(PAIRS)
        .where(filter=FieldFilter("status", "==", Status.TRUSTED))
    )
    pairs: list[NameCorrection] = []
    for doc in query.stream(timeout=Constants.LOAD_TIMEOUT_SECONDS):
        data = doc.to_dict()
        heard, exercise = clean_name(data.get("heard")), clean_name(data.get("exercise"))
        if heard and exercise:
            pairs.append(NameCorrection(heard=heard, exercise=exercise))
    return pairs


def trusted_pairs(lang: str, *, clock: Callable[[], float] = time.monotonic) -> list[NameCorrection]:
    """The language's trusted pairs, cached per instance. Never raises.

    When the cache is stale, one caller reads Firestore and any others asking
    for the same language wait for that read instead of starting their own.
    """
    fresh = _fresh(lang, clock())
    if fresh is not None:
        return fresh
    with _load_lock(lang):
        # Another caller may have loaded the pairs while this one waited.
        now = clock()
        fresh = _fresh(lang, now)
        if fresh is not None:
            return fresh
        with _lock:
            cached = _cache.get(lang)
        return _reload(lang, now, cached)


def _reload(
    lang: str, now: float, cached: tuple[float, list[NameCorrection]] | None
) -> list[NameCorrection]:
    try:
        pairs = _load_trusted(lang)
    except Exception as e:  # noqa: BLE001 — pooled pairs are a hint; the request goes on without them
        log_exception(FUNCTION_NAME, e, message=f"{FUNCTION_NAME}: loading trusted pairs failed", severity="WARNING")
        pairs = cached[1] if cached is not None else []
    with _lock:
        # Stamped even on failure, so a Firestore outage costs one slow read per TTL, not one per request.
        _cache[lang] = (now, pairs)
    return pairs


def prefetch(lang: str | None) -> None:
    """Load the pool flag and, when it is on, the language's trusted pairs into the caches.

    Called by the warm-up ping and, in the background, at the start of a Siri
    request, so the request doesn't wait on Remote Config and Firestore after
    its LLM call. Never raises.
    """
    if not lang:
        return
    try:
        if is_enabled(POOL_FLAG):
            trusted_pairs(lang)
    except Exception as e:  # noqa: BLE001 — a missed prefetch only means the request loads them itself
        log_exception(FUNCTION_NAME, e, message=f"{FUNCTION_NAME}: prefetch failed", severity="WARNING")


def prefetch_in_background(lang: str | None) -> Future | None:
    """Start `prefetch` on a worker thread; None when there is no language."""
    if not lang:
        return None
    return _prefetcher.submit(prefetch, lang)


def _key(name: str) -> str:
    cleaned = clean_name(name)
    return cleaned.casefold() if cleaned else ""


def parse_suppressed(raw: Any) -> list[str]:
    """The optional `pooled_suppressed` request field: heard names this user rejected."""
    if not isinstance(raw, list):
        return []
    names = [name for name in (clean_name(item) for item in raw) if name]
    return names[: Constants.MAX_SUPPRESSED]


def pooled_corrections_for(
    pairs: list[NameCorrection],
    *,
    recent_exercises: list[str],
    personal: list[NameCorrection],
    suppressed: list[str],
) -> list[NameCorrection]:
    """The pairs this user may use (see the module docstring for the rules)."""
    recent = {_key(name) for name in recent_exercises if isinstance(name, str)}
    blocked_heard = {_key(c.heard) for c in personal} | {_key(name) for name in suppressed}
    usable = [
        p for p in pairs
        if _key(p.exercise) in recent
        and _key(p.heard) not in recent
        and _key(p.heard) not in blocked_heard
    ]
    targets: dict[str, set[str]] = {}
    for p in usable:
        targets.setdefault(_key(p.heard), set()).add(_key(p.exercise))
    return [p for p in usable if len(targets[_key(p.heard)]) == 1]


def pooled_match(
    name: str | None,
    *,
    lang: str | None,
    recent_exercises: list[str],
    personal: list[NameCorrection],
    suppressed: list[str],
) -> NameCorrection | None:
    """The usable pooled pair whose heard name is exactly `name`, if any."""
    if not name or not lang or not is_enabled(POOL_FLAG):
        return None
    usable = pooled_corrections_for(
        trusted_pairs(lang), recent_exercises=recent_exercises, personal=personal, suppressed=suppressed
    )
    key = _key(name)
    return next((p for p in usable if _key(p.heard) == key), None)
