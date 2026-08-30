"""Run the analysis and write the result back to the job document.

Triggered by the job document's creation rather than dispatched from the submit
call, so the work outlives the client entirely: the phone can be backgrounded,
offline, or switched off, and this still finishes and stores the report.

Two invariants matter more than anything else here:

1. **A run is paid for exactly once.** Firestore triggers are at-least-once, so
   this can be delivered twice for one document. The transactional
   queued -> running move is the guard.
2. **A job always reaches a terminal state.** A job stuck at `running` is a
   client spinning forever, so every failure path writes `failed`.
"""
from __future__ import annotations

import time
from datetime import datetime, timezone
from typing import Any

# `firebase_admin.firestore` is imported inside the functions that use it:
# `main.py` loads this module into every deployed function, so a module-level
# import is resident memory in functions that never touch Firestore. See
# `shared_params.FUNCTION_MEMORY`.
from firebase_functions import firestore_fn, logger, options

from error_logging import log_exception
from history_analysis_jobs import (
    PAYLOAD_DOC,
    PAYLOAD_SUBCOLLECTION,
    STATUS_COMPLETE,
    STATUS_FAILED,
    STATUS_RUNNING,
    should_run,
)
from shared_params import ANTHROPIC_API_KEY, LOGFIRE_TOKEN

# Grouping label for this function's error logs.
FUNCTION_NAME = "history_analysis_worker"

# Runs measure 1-3 minutes; 540s is the event-function ceiling and leaves ample
# headroom without letting a pathological run sit forever.
TIMEOUT_SEC = 540

# The global spend ceiling. Each concurrent instance is an agent loop bounded by
# UsageLimits.cost_limit, so this caps total exposure at any instant.
MAX_INSTANCES = 5

# Firestore tolerates about one write per second to a single document. Tool
# calls arrive faster than that in bursts, so progress is coalesced.
PROGRESS_MIN_INTERVAL_SEC = 1.5

_USER_FACING_ERROR = "The analysis could not be completed. Please try again."


@firestore_fn.on_document_created(
    document="users/{uid}/analyses/{jobId}",
    timeout_sec=TIMEOUT_SEC,
    memory=options.MemoryOption.GB_1,
    max_instances=MAX_INSTANCES,
    secrets=[ANTHROPIC_API_KEY, LOGFIRE_TOKEN],
)
def history_analysis_worker(event: firestore_fn.Event[firestore_fn.DocumentSnapshot | None]) -> None:
    job_ref = event.data.reference if event.data else None
    if job_ref is None:
        return
    job_id = job_ref.id

    if not _claim(job_ref):
        logger.info(f"history_analysis_worker: {job_id} already claimed, skipping")
        return

    try:
        report, usage = _analyse(job_ref, event.data.to_dict() or {})
    except Exception as exc:  # noqa: BLE001 — every failure must still terminate the job
        log_exception(
            FUNCTION_NAME,
            exc,
            message=f"{FUNCTION_NAME}: job failed",
            job_id=job_id,
        )
        job_ref.update({
            "status": STATUS_FAILED,
            # Deliberately generic: this string is rendered in the app, and the
            # exception text can carry SQL, payload fragments, or provider
            # detail that a user should not be shown.
            "error": _USER_FACING_ERROR,
            "finishedAt": datetime.now(timezone.utc),
        })
        _delete_payload(job_ref)
        return

    job_ref.update({
        "status": STATUS_COMPLETE,
        "report": report,
        "usage": usage,
        "error": None,
        "finishedAt": datetime.now(timezone.utc),
    })
    _delete_payload(job_ref)
    _notify(job_ref)
    logger.info(f"history_analysis_worker: {job_id} complete ({usage.get('toolCalls')} tool calls)")


def _notify(job_ref) -> None:
    """Tell the user their report is ready.

    Imported here rather than at module scope for the same reason as the agent
    stack: a cold instance that never completes a job should not pay for it.
    Failures are contained inside `notify_complete` — a job that has produced a
    report is finished, whatever happens to the push.
    """
    from history_analysis_push import notify_complete

    notify_complete(job_ref)


def _claim(job_ref) -> bool:
    """Move queued -> running atomically. False means someone else has it.

    This is the entire defence against paying twice for one analysis. Without
    it an at-least-once redelivery runs the agent again, and the user is
    charged for a report they already have.
    """
    from firebase_admin import firestore

    db = firestore.client()
    transaction = db.transaction()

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


def _analyse(job_ref, job: dict) -> tuple[str, dict[str, Any]]:
    """Load the history, run the agent, return the report and its usage."""
    # Imported here rather than at module scope so a cold instance that never
    # runs a job does not pay to import the agent stack.
    import history_analysis_core as core
    from history_analysis_tools import overview
    from history_db import build_db

    payload = _load_payload(job_ref)
    conn = build_db(payload)

    digest = overview(conn)
    if digest.get("empty"):
        raise ValueError("history contains no lifts")

    prompt = core.build_user_prompt(
        digest, job.get("language") or "", job.get("notes") or "", job.get("lastReportDate") or "",
    )

    progress = _ProgressWriter(job_ref)

    async def on_event(ctx: Any, stream: Any) -> None:
        async for item in stream:
            if getattr(item, "event_kind", "") == "function_tool_call":
                progress.record(item.part.tool_name)

    result = core.AGENT().run_sync(
        prompt,
        deps=conn,
        usage_limits=core.USAGE_LIMITS,
        event_stream_handler=on_event,
    )

    usage = result.usage() if callable(result.usage) else result.usage
    return result.output, _summarize_usage(usage, job.get("model"), progress.count)


def _load_payload(job_ref) -> dict:
    import gzip
    import json

    snapshot = job_ref.collection(PAYLOAD_SUBCOLLECTION).document(PAYLOAD_DOC).get()
    if not snapshot.exists:
        raise ValueError("history payload is missing")
    blob = snapshot.to_dict().get("gzip")
    if isinstance(blob, bytes):
        return json.loads(gzip.decompress(blob))
    # The Firestore client may hand bytes back wrapped depending on version.
    return json.loads(gzip.decompress(bytes(blob)))


def _delete_payload(job_ref) -> None:
    """Drop the uploaded history as soon as it is no longer needed.

    The report is what the user came for; keeping a second copy of their whole
    training history beyond the run would be retention with no purpose.
    """
    try:
        job_ref.collection(PAYLOAD_SUBCOLLECTION).document(PAYLOAD_DOC).delete()
    except Exception as exc:  # noqa: BLE001 — cleanup must never fail the job
        log_exception(
            FUNCTION_NAME,
            exc,
            message=f"{FUNCTION_NAME}: could not delete payload",
            severity="WARNING",
        )


def _summarize_usage(usage: Any, model: str | None, tool_calls: int) -> dict[str, Any]:
    inp = getattr(usage, "input_tokens", 0) or 0
    out = getattr(usage, "output_tokens", 0) or 0
    summary: dict[str, Any] = {
        "inputTokens": inp,
        "outputTokens": out,
        "toolCalls": tool_calls,
    }
    try:
        from usage_logger import _compute_cost

        summary["costUsd"] = round(_compute_cost(model or "", inp, out), 4)
    except Exception:  # noqa: BLE001 — a missing pricing row must not fail the job
        pass
    return summary


class _ProgressWriter:
    """Publishes tool calls to the job document for the client's listener.

    Coalesced to stay inside Firestore's per-document write guidance, and
    best-effort throughout: progress is a nicety, and failing to publish it must
    never cost a report that has already been paid for.
    """

    def __init__(self, job_ref) -> None:
        self._job_ref = job_ref
        self._pending: list[str] = []
        self._last_write = 0.0
        self.count = 0

    def record(self, tool_name: str) -> None:
        self.count += 1
        self._pending.append(tool_name)
        if time.monotonic() - self._last_write < PROGRESS_MIN_INTERVAL_SEC:
            return
        self.flush()

    def flush(self) -> None:
        if not self._pending:
            return
        from firebase_admin import firestore

        batch, self._pending = self._pending, []
        self._last_write = time.monotonic()
        try:
            self._job_ref.update({"progress": firestore.ArrayUnion(batch)})
        except Exception as exc:  # noqa: BLE001
            log_exception(
                FUNCTION_NAME,
                exc,
                message=f"{FUNCTION_NAME}: progress write dropped",
                severity="WARNING",
            )
