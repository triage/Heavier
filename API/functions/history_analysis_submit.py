"""Accept a history upload and queue an analysis.

Deliberately fast: it validates, writes two documents, and returns. The
analysis itself runs in `history_analysis_worker.py`, triggered by the job
document's creation, because the client cannot stay alive for it.

Client contract in `docs/history-analysis-api.md`.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone

# `firebase_admin.firestore` is imported inside the functions that use it:
# `main.py` loads this module into every deployed function, so a module-level
# import is resident memory in functions that never touch Firestore. See
# `shared_params.FUNCTION_MEMORY`.
from firebase_functions import https_fn, logger, options

from history_analysis_jobs import (
    ANALYSES_COLLECTION,
    MAX_JOBS_PER_DAY,
    MAX_JOBS_PER_WEEK,
    PAYLOAD_DOC,
    PAYLOAD_SUBCOLLECTION,
    STATUS_COMPLETE,
    USERS_COLLECTION,
    SubmitError,
    check_history_is_analysable,
    decode_payload,
    history_fingerprint,
    new_job_document,
    validate_job_id,
)
from model_config import CLAUDE_OPUS_MODEL

_ERROR_CODES = {
    "invalid-argument": https_fn.FunctionsErrorCode.INVALID_ARGUMENT,
    "failed-precondition": https_fn.FunctionsErrorCode.FAILED_PRECONDITION,
    "out-of-range": https_fn.FunctionsErrorCode.OUT_OF_RANGE,
    "resource-exhausted": https_fn.FunctionsErrorCode.RESOURCE_EXHAUSTED,
}


@https_fn.on_call(
    memory=options.MemoryOption.MB_512,
    timeout_sec=60,
    # NOTE: App Check is not enforced yet because no client implements it —
    # turning it on now would reject every request. It is the last thing to
    # switch on before this endpoint is public: an authenticated but
    # unattested caller can still burn an agent run per day per anonymous uid,
    # and anonymous uids are free to mint. See the security section of
    # docs/history-analysis-api.md.
    enforce_app_check=False,
)
def history_analysis_submit(req: https_fn.CallableRequest) -> dict:
    """Queue an analysis of the caller's full training history.

    Request: {jobId, history, language?, notes?}
      jobId    client-minted UUID, also the document id
      history  base64(gzip(json)) in the shape `history_db.build_db` consumes

    Response: {jobId, status, cached}
      `cached` means an identical history was already analysed and the existing
      report was returned instead of spending on a new run.
    """
    if req.auth is None or not req.auth.uid:
        raise https_fn.HttpsError(
            code=https_fn.FunctionsErrorCode.UNAUTHENTICATED,
            message="sign in (anonymous is fine) before requesting an analysis",
        )
    uid = req.auth.uid
    data = req.data or {}

    try:
        job_id = validate_job_id(data.get("jobId"))
        blob, payload = decode_payload(data.get("history"))
        check_history_is_analysable(payload)
    except SubmitError as exc:
        raise https_fn.HttpsError(
            code=_ERROR_CODES.get(exc.code, https_fn.FunctionsErrorCode.INVALID_ARGUMENT),
            message=str(exc),
        )

    from firebase_admin import firestore

    db = firestore.client()
    analyses = db.collection(USERS_COLLECTION).document(uid).collection(ANALYSES_COLLECTION)
    job_ref = analyses.document(job_id)

    # Transport idempotency. The client persists the job id before it submits,
    # so a response lost to a backgrounded app costs nothing: it retries with
    # the same id and lands here. Returning the existing job — rather than
    # re-queueing — is what makes that retry free.
    existing = job_ref.get()
    if existing.exists:
        logger.info(f"history_analysis_submit: {job_id} already exists, returning it")
        return {"jobId": job_id, "status": existing.to_dict().get("status"), "cached": False}

    fingerprint = history_fingerprint(payload)
    language = str(data.get("language") or "")[:16]

    # Business idempotency, a different question: the data itself hasn't
    # changed, so there is nothing new to say and no reason to pay again.
    # Keyed on language too — an unchanged history requested in a different
    # language is a different report, not a repeat of the same request.
    previous = _completed_job_with_fingerprint(analyses, fingerprint, language)
    if previous is not None:
        logger.info(f"history_analysis_submit: unchanged history, reusing {previous.id}")
        return {"jobId": previous.id, "status": STATUS_COMPLETE, "cached": True}

    _enforce_rate_limit(analyses, uid)

    # The client's record of when it last saw a finished report for this user.
    # Free-text as far as this endpoint is concerned — the prompt only ever
    # quotes it back, never parses it — so it's length-capped like `notes`
    # rather than validated as a date.
    last_report_date = str(data.get("lastReportDate") or "")[:32]
    document = new_job_document(
        uid=uid, job_id=job_id, fingerprint=fingerprint,
        model=CLAUDE_OPUS_MODEL, language=language, last_report_date=last_report_date,
    )
    notes = data.get("notes")
    if notes:
        # Sanitized the same way the other functions in this codebase do.
        cleaned = str(notes)[:200]
        for ch in "<>{}":
            cleaned = cleaned.replace(ch, "")
        document["notes"] = cleaned.strip()

    # Payload first: the job document's creation is the trigger, so the worker
    # can start the instant it lands and must not find the history missing.
    job_ref.collection(PAYLOAD_SUBCOLLECTION).document(PAYLOAD_DOC).set({
        "gzip": blob,
        "bytes": len(blob),
        "expiresAt": document["expiresAt"],
    })

    try:
        # create() rather than set(): fails if the document appeared between the
        # existence check above and here, so two concurrent submits of the same
        # id cannot both queue work.
        job_ref.create(document)
    except Exception as exc:  # noqa: BLE001 — google.api_core AlreadyExists
        if "already exists" not in str(exc).lower():
            raise
        logger.info(f"history_analysis_submit: {job_id} raced, returning existing")
        return {"jobId": job_id, "status": job_ref.get().to_dict().get("status"), "cached": False}

    logger.info(f"history_analysis_submit: queued {job_id} for {uid} ({len(blob):,} bytes)")
    return {"jobId": job_id, "status": document["status"], "cached": False}


def _completed_job_with_fingerprint(analyses, fingerprint: str, language: str):
    """The most recent successful analysis of byte-identical history in the
    same language, if any. Language is part of the cache key, not just the
    fingerprint — otherwise a request in a new language could silently be
    answered with an old report written in a different one.
    """
    from firebase_admin import firestore

    hits = (
        analyses
        .where(filter=firestore.FieldFilter("historyFingerprint", "==", fingerprint))
        .where(filter=firestore.FieldFilter("status", "==", STATUS_COMPLETE))
        .where(filter=firestore.FieldFilter("language", "==", language))
        .limit(1)
        .get()
    )
    return hits[0] if hits else None


def _enforce_rate_limit(analyses, uid: str) -> None:
    """Cap runs per user. This endpoint costs real money per call."""
    from firebase_admin import firestore

    now = datetime.now(timezone.utc)
    for window, limit, label in (
        (timedelta(days=1), MAX_JOBS_PER_DAY, "today"),
        (timedelta(days=7), MAX_JOBS_PER_WEEK, "this week"),
    ):
        recent = (
            analyses
            .where(filter=firestore.FieldFilter("createdAt", ">=", now - window))
            .limit(limit + 1)
            .get()
        )
        if len(recent) >= limit:
            logger.warn(f"history_analysis_submit: rate limit hit by {uid} ({label})")
            raise https_fn.HttpsError(
                code=https_fn.FunctionsErrorCode.RESOURCE_EXHAUSTED,
                message=f"you've already run an analysis {label}; try again later",
            )
