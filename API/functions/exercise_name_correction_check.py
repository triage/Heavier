from concurrent.futures import ThreadPoolExecutor
from concurrent.futures import TimeoutError as FutureTimeout
from datetime import datetime, timezone
from typing import Any

from firebase_functions import https_fn, logger

from error_logging import log_exception
from exercise_name_correction_check_core import (
    FUNCTION_NAME,
    AttemptJudgement,
    RequestError,
    judge_attempts,
    parse_request,
)
from shared_params import (
    ANTHROPIC_API_KEY,
    LOGFIRE_TOKEN,
    SIRI_POOL_HMAC_KEY,
    TYPESAFE_API_KEY,
    FUNCTION_MEMORY,
    FUNCTION_CONCURRENCY,
)
from siri_pool import contributor_key, language_key
from siri_pool_store import record_judged_pairs


class Constants:
    # Longest the response waits for pooled pairs to be recorded. Recording is
    # a side job: a slow or hung Firestore must never cost the user their own
    # corrections. Two seconds covers a healthy write of five pairs.
    RECORD_TIMEOUT_SECONDS = 2.0
    # Recording threads per instance. One request records at a time per
    # thread; FUNCTION_CONCURRENCY (10) requests share these, and a backlog
    # only delays recording, never the response.
    RECORD_WORKERS = 4


_recorder = ThreadPoolExecutor(max_workers=Constants.RECORD_WORKERS, thread_name_prefix="siri-pool-record")

# Fields the response carries per attempt. A judgement also holds Jev's score,
# which is only for the pooled-mishearing review.
_RESPONSE_FIELDS = {"heard_name", "is_mishearing"}


@https_fn.on_call(
    memory=FUNCTION_MEMORY,
    concurrency=FUNCTION_CONCURRENCY,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN, TYPESAFE_API_KEY, SIRI_POOL_HMAC_KEY],
)
def exercise_name_correction_check(req: https_fn.CallableRequest) -> dict:
    """Judge which failed Siri attempts were mishearings of the recorded exercise.

    Parameters:
        exercise_name: The exercise the user just recorded a lift for.
        recorded_via: Optional. "siri" (the default) when a later Siri attempt
            recorded it, "app" when the user recorded it by hand in the app,
            "app_viewed" when the user opened it in the app without recording.
        attempts: Up to 5 failed attempts from the previous 5 minutes, each
            `{heard_name, lift_count, seconds_before}`.
        pool: Optional. True when the user opted in to sharing mishearings;
            the pairs judged yes are then recorded for the daily review.
        preferredLanguage: Optional. The app's language, which files the pairs.

    Returns:
        `{"corrections": [{"heard_name", "is_mishearing"}, ...]}`, one entry
        per attempt in request order. The app keeps the corrections judged true.
    """
    try:
        exercise_name, attempts, recorded_via = parse_request(req.data)
    except RequestError as e:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
            message=str(e),
        )

    try:
        judgements = judge_attempts(exercise_name, attempts, recorded_via)
    except Exception as e:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.INTERNAL,
            message=str(e),
        )

    _record_if_pooling(req, exercise_name, judgements)
    return {"corrections": [j.model_dump(include=_RESPONSE_FIELDS) for j in judgements]}


def _record_if_pooling(req: Any, exercise_name: str, judgements: list[AttemptJudgement]) -> None:
    """Record the pairs for review when the user opted in. Never fails the request."""
    data = req.data if isinstance(req.data, dict) else {}
    uid = getattr(req.auth, "uid", None) if req.auth is not None else None
    lang = language_key(data.get("preferredLanguage"))
    mishearings = sum(1 for j in judgements if j.is_mishearing)
    if data.get("pool") is not True:
        skipped = "pool not requested"
    elif not uid:
        skipped = "no signed-in user"
    elif not lang:
        skipped = "no preferredLanguage"
    else:
        skipped = None
    # One line per check, so a missing pool entry can be explained from the logs.
    logger.info(
        f"{FUNCTION_NAME}: {mishearings} of {len(judgements)} judged mishearings; "
        + (f"not pooled ({skipped})" if skipped else f"pooling under '{lang}'"),
        mishearings=mishearings,
        attempts=len(judgements),
        jev_scored=any(j.score is not None for j in judgements),
        pool_skipped=skipped,
    )
    if skipped:
        return
    try:
        future = _recorder.submit(
            lambda: record_judged_pairs(
                _firestore_client(),
                lang=lang,
                contributor=contributor_key(uid, SIRI_POOL_HMAC_KEY.value),
                exercise=exercise_name,
                judgements=judgements,
                now=datetime.now(timezone.utc),
            )
        )
        future.result(timeout=Constants.RECORD_TIMEOUT_SECONDS)
    except FutureTimeout as e:
        log_exception(FUNCTION_NAME, e, message=f"{FUNCTION_NAME}: recording pooled pairs timed out",
                      severity="WARNING")
    except Exception as e:  # noqa: BLE001 — the user's own corrections must still come back
        log_exception(FUNCTION_NAME, e, message=f"{FUNCTION_NAME}: recording pooled pairs failed")


def _firestore_client() -> Any:
    # Imported here, not at module scope: see the memory note in vocabulary.py.
    from firebase_admin import firestore

    return firestore.client()
