"""Accept a year's lifts and queue a Year in Review.

Fast by design, like `history_analysis_submit`: validate, write the payload and
the job document, return. The review itself is built by `year_review_worker`,
triggered by the job document's creation.

Client contract in `docs/year-in-review-api.md`.
"""
from __future__ import annotations

import gzip
import json
from datetime import datetime, timedelta, timezone

# `firebase_admin.firestore` is imported inside the functions that use it; see
# the note in `history_analysis_submit.py` and `shared_params.FUNCTION_MEMORY`.
from firebase_functions import https_fn, logger, options

from model_config import CLAUDE_SONNET_MODEL
from year_review_jobs import (
    MAX_JOBS_PER_DAY,
    MAX_JOBS_PER_WEEK,
    PAYLOAD_DOC,
    PAYLOAD_SUBCOLLECTION,
    STATUS_COMPLETE,
    USERS_COLLECTION,
    YEAR_REVIEWS_COLLECTION,
    SubmitError,
    check_year_is_reviewable,
    decode_payload,
    lifts_in_year,
    new_job_document,
    review_fingerprint,
    validate_job_id,
    validate_through,
    validate_year,
)

_ERROR_CODES = {
    "invalid-argument": https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
    "failed-precondition": https_fn.FunctionsErrorCode.FAILED_PRECONDITION,
    "out-of-range": https_fn.FunctionsErrorCode.OUT_OF_RANGE,
    "resource-exhausted": https_fn.FunctionsErrorCode.RESOURCE_EXHAUSTED,
}


@https_fn.on_call(
    memory=options.MemoryOption.MB_512,
    timeout_sec=60,
    # Not enforced yet for the same reason as `history_analysis_submit`: no
    # client implements App Check.
    enforce_app_check=False,
)
def year_review_submit(req: https_fn.CallableRequest) -> dict:
    """Queue a Year in Review of the caller's lifts for one calendar year.

    Request: {jobId, year, through, history, language?}
      jobId    client-minted UUID, also the document id
      year     the calendar year, e.g. 2026
      through  'YYYY-MM-DD', the last day covered (today, or 31 December)
      history  base64(gzip(json)), the shape `history_db.build_db` consumes,
               weights in kilograms

    Response: {jobId, status, cached}
    """
    if req.auth is None or not req.auth.uid:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.UNAUTHENTICATED,
            message="sign in (anonymous is fine) before requesting a year in review",
        )
    uid = req.auth.uid
    data = req.data or {}

    try:
        job_id = validate_job_id(data.get("jobId"))
        year = validate_year(data.get("year"))
        through = validate_through(data.get("through"), year)
        _, payload = decode_payload(data.get("history"))
        payload = lifts_in_year(payload, year, through)
        check_year_is_reviewable(payload)
    except SubmitError as exc:
        raise https_fn.HttpsError(
            code=_ERROR_CODES.get(exc.code, https_fn.FunctionsErrorCode.INVALID_ARGUMENT),
            message=str(exc),
        )

    from firebase_admin import firestore

    db = firestore.client()
    reviews = db.collection(USERS_COLLECTION).document(uid).collection(YEAR_REVIEWS_COLLECTION)
    job_ref = reviews.document(job_id)

    # Transport idempotency: a retry of a submit whose response was lost lands
    # on the job it already created.
    existing = job_ref.get()
    if existing.exists:
        logger.info(f"year_review_submit: {job_id} already exists, returning it")
        return {"jobId": job_id, "status": existing.to_dict().get("status"), "cached": False}

    fingerprint = review_fingerprint(payload, year, through)
    language = str(data.get("language") or "")[:16]

    # Business idempotency: an unchanged year in the same language has nothing
    # new to say, so hand back the review already built for it.
    previous = _completed_job_with_fingerprint(reviews, fingerprint, language)
    if previous is not None:
        logger.info(f"year_review_submit: unchanged year, reusing {previous.id}")
        return {"jobId": previous.id, "status": STATUS_COMPLETE, "cached": True}

    _enforce_rate_limit(reviews, uid)

    document = new_job_document(
        uid=uid, job_id=job_id, fingerprint=fingerprint, model=CLAUDE_SONNET_MODEL,
        year=year, through=through, language=language,
    )

    # Re-compress the narrowed payload rather than storing what was sent, so
    # nothing outside the reviewed year is retained even briefly.
    blob = gzip.compress(json.dumps(payload).encode())
    job_ref.collection(PAYLOAD_SUBCOLLECTION).document(PAYLOAD_DOC).set({
        "gzip": blob,
        "bytes": len(blob),
        "expiresAt": document["expiresAt"],
    })

    try:
        # create(), not set(): two concurrent submits of one id can't both queue.
        job_ref.create(document)
    except Exception as exc:  # noqa: BLE001 — google.api_core AlreadyExists
        if "already exists" not in str(exc).lower():
            raise
        logger.info(f"year_review_submit: {job_id} raced, returning existing")
        return {"jobId": job_id, "status": job_ref.get().to_dict().get("status"), "cached": False}

    logger.info(f"year_review_submit: queued {job_id} for {uid} ({year}, {len(blob):,} bytes)")
    return {"jobId": job_id, "status": document["status"], "cached": False}


def _completed_job_with_fingerprint(reviews, fingerprint: str, language: str):
    """The most recent finished review of identical data in the same language."""
    from firebase_admin import firestore

    hits = (
        reviews
        .where(filter=firestore.FieldFilter("historyFingerprint", "==", fingerprint))
        .where(filter=firestore.FieldFilter("status", "==", STATUS_COMPLETE))
        .where(filter=firestore.FieldFilter("language", "==", language))
        .limit(1)
        .get()
    )
    return hits[0] if hits else None


def _enforce_rate_limit(reviews, uid: str) -> None:
    """Cap runs per user, as a guard against a runaway client."""
    from firebase_admin import firestore

    now = datetime.now(timezone.utc)
    for window, limit, label in (
        (timedelta(days=1), MAX_JOBS_PER_DAY, "today"),
        (timedelta(days=7), MAX_JOBS_PER_WEEK, "this week"),
    ):
        recent = (
            reviews
            .where(filter=firestore.FieldFilter("createdAt", ">=", now - window))
            .limit(limit + 1)
            .get()
        )
        if len(recent) >= limit:
            logger.warn(f"year_review_submit: rate limit hit by {uid} ({label})")
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.RESOURCE_EXHAUSTED,
                message=f"you've already built several reviews {label}; try again later",
            )
