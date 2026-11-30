"""Build the Year in Review and write it back to the job document.

Triggered by the job document's creation, so the review is finished and waiting
even if the phone was backgrounded mid-run. Same two invariants as
`history_analysis_worker`:

1. **A run is paid for once.** Triggers are at-least-once; the transactional
   queued -> running move is the guard.
2. **A job always reaches a terminal state.** Every failure path writes `failed`.
"""
from __future__ import annotations

from datetime import datetime, timezone
from typing import Any

from firebase_functions import firestore_fn, logger, options

from error_logging import log_exception
from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN
from year_review_jobs import (
    PAYLOAD_DOC,
    PAYLOAD_SUBCOLLECTION,
    STATUS_COMPLETE,
    STATUS_FAILED,
    STATUS_RUNNING,
    should_run,
)

FUNCTION_NAME = "year_review_worker"

# One model call, typically 10-30 seconds. Generous headroom without leaving a
# hung call to run to the event-function ceiling.
TIMEOUT_SEC = 180

# Global ceiling on concurrent model calls. December is when everyone opens
# this at once, so it is higher than the analysis's, and each run is cheap.
MAX_INSTANCES = 20

# The iOS client sends kilograms (Core Data's unit) and converts for display;
# the review states it so a reader of the document never has to guess.
PAYLOAD_UNITS = "kg"

_USER_FACING_ERROR = "Your year in review could not be built. Please try again."


@firestore_fn.on_document_created(
    document="users/{uid}/yearReviews/{jobId}",
    timeout_sec=TIMEOUT_SEC,
    memory=options.MemoryOption.MB_512,
    max_instances=MAX_INSTANCES,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def year_review_worker(event: firestore_fn.Event[firestore_fn.DocumentSnapshot | None]) -> None:
    job_ref = event.data.reference if event.data else None
    if job_ref is None:
        return
    job_id = job_ref.id

    if not _claim(job_ref):
        logger.info(f"{FUNCTION_NAME}: {job_id} already claimed, skipping")
        return

    try:
        review, usage = _build(job_ref, event.data.to_dict() or {})
    except Exception as exc:  # noqa: BLE001 — every failure must still terminate the job
        log_exception(FUNCTION_NAME, exc, message=f"{FUNCTION_NAME}: job failed", job_id=job_id)
        job_ref.update({
            "status": STATUS_FAILED,
            # Generic on purpose: this is shown in the app.
            "error": _USER_FACING_ERROR,
            "finishedAt": datetime.now(timezone.utc),
        })
        _delete_payload(job_ref)
        return

    job_ref.update({
        "status": STATUS_COMPLETE,
        "review": review,
        "usage": usage,
        "error": None,
        "finishedAt": datetime.now(timezone.utc),
    })
    _delete_payload(job_ref)
    _notify(job_ref, year=review["year"])
    logger.info(f"{FUNCTION_NAME}: {job_id} complete")


def _notify(job_ref, *, year: int) -> None:
    """Tell the user their review is ready, if they registered a token.

    Best-effort, like the analysis's: `notify_complete` never raises. The year
    rides along so a tap can open that year's review even after January has
    moved the app on to offering a different one.
    """
    from history_analysis_push import YEAR_REVIEW_PUSH, notify_complete

    notify_complete(job_ref, kind=YEAR_REVIEW_PUSH, extra_data={"year": str(year)})


def _claim(job_ref) -> bool:
    """Move queued -> running atomically. False means someone else has it."""
    from firebase_admin import firestore

    transaction = firestore.client().transaction()

    @firestore.transactional
    def claim(tx) -> bool:
        snapshot = job_ref.get(transaction=tx)
        if not snapshot.exists or not should_run(snapshot.to_dict().get("status")):
            return False
        tx.update(job_ref, {
            "status": STATUS_RUNNING,
            "startedAt": datetime.now(timezone.utc),
            "attempt": (snapshot.to_dict().get("attempt") or 0) + 1,
        })
        return True

    return claim(transaction)


def _build(job_ref, job: dict) -> tuple[dict[str, Any], dict[str, Any] | None]:
    # Imported here so a cold instance that never runs a job skips the agent stack.
    from history_db import build_db
    from year_review_core import build_review

    conn = build_db(_load_payload(job_ref))
    review, usage = build_review(
        conn,
        year=int(job["year"]),
        through=str(job["through"]),
        units=PAYLOAD_UNITS,
        language=job.get("language") or "",
    )
    return review, _summarize_usage(usage, job.get("model"))


def _load_payload(job_ref) -> dict:
    import gzip
    import json

    snapshot = job_ref.collection(PAYLOAD_SUBCOLLECTION).document(PAYLOAD_DOC).get()
    if not snapshot.exists:
        raise ValueError("payload is missing")
    return json.loads(gzip.decompress(bytes(snapshot.to_dict().get("gzip"))))


def _delete_payload(job_ref) -> None:
    """The lifts are not kept a moment longer than the run needs them."""
    try:
        job_ref.collection(PAYLOAD_SUBCOLLECTION).document(PAYLOAD_DOC).delete()
    except Exception as exc:  # noqa: BLE001 — cleanup must never fail the job
        log_exception(FUNCTION_NAME, exc, message=f"{FUNCTION_NAME}: could not delete payload",
                      severity="WARNING")


def _summarize_usage(usage: Any, model: str | None) -> dict[str, Any] | None:
    if usage is None:
        return None
    inp = getattr(usage, "input_tokens", 0) or 0
    out = getattr(usage, "output_tokens", 0) or 0
    summary: dict[str, Any] = {"inputTokens": inp, "outputTokens": out}
    try:
        from usage_logger import _compute_cost

        summary["costUsd"] = round(_compute_cost(model or "", inp, out), 4)
    except Exception:  # noqa: BLE001 — a missing pricing row must not fail the job
        pass
    return summary
