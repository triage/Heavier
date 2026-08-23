"""Job document shape and lifecycle for the whole-history analysis.

The analysis takes minutes and iOS suspends a backgrounded app in about thirty
seconds, so this is a job rather than a request: the client submits, the server
works independently, and the client observes a Firestore document. See
`docs/history-analysis-api.md` for the client contract.

Everything here is deliberately split so the parts that carry the rules —
validation, fingerprinting, size limits, terminal-state decisions — are plain
functions testable without Firebase, while the I/O is thin wrappers around
them.
"""
from __future__ import annotations

import gzip
import hashlib
import json
import re
from datetime import datetime, timedelta, timezone
from typing import Any

# --------------------------------------------------------------------------
# Document layout
#
# Namespaced under the owning uid so a client-supplied job id cannot collide
# with another user's, which also reduces the security rule to a path
# comparison. See `firestore.rules`.
# --------------------------------------------------------------------------

ANALYSES_COLLECTION = "analyses"
USERS_COLLECTION = "users"
# The gzipped history lives in a subcollection, not on the job document: the
# client holds a live listener on that document and has no use for the payload
# it just uploaded.
PAYLOAD_SUBCOLLECTION = "payload"
PAYLOAD_DOC = "data"

STATUS_QUEUED = "queued"
STATUS_RUNNING = "running"
STATUS_COMPLETE = "complete"
STATUS_FAILED = "failed"
TERMINAL_STATUSES = (STATUS_COMPLETE, STATUS_FAILED)

# Reports self-delete. Server-side retention of training history is a real
# posture change for this app, so it is time-boxed rather than indefinite;
# enable a Firestore TTL policy on `expiresAt` to enforce it.
RETENTION_DAYS = 30

# A Firestore document is capped at 1 MiB including overhead. A three-year
# history gzips to well under 100 KB, so this bound is generous — but it fails
# loudly with a message the client can show rather than a mysterious write
# rejection deep in the pipeline.
MAX_PAYLOAD_BYTES = 900_000

# Enough history for the analysis to say anything worth reading. Below this the
# report is generic filler that costs the same as a real one.
MIN_SESSIONS = 20
MIN_SPAN_WEEKS = 8

# One analysis a day, three a week. The endpoint is an expensive agent loop, so
# this is a spend guard as much as a fairness one.
MAX_JOBS_PER_DAY = 1
MAX_JOBS_PER_WEEK = 3

_UUID_RE = re.compile(
    r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
)


class SubmitError(ValueError):
    """A submission we refuse, with a message meant for the client."""

    def __init__(self, message: str, code: str = "invalid-argument") -> None:
        super().__init__(message)
        self.code = code


# --------------------------------------------------------------------------
# Validation — pure, and therefore testable without Firebase
# --------------------------------------------------------------------------

def validate_job_id(job_id: Any) -> str:
    """The client mints this id, and it becomes a Firestore path segment.

    Client-minted is the point: the client knows the id *before* it submits, so
    a lost response costs nothing — it just attaches its listener and retries.
    But an id that reaches a document path unvalidated is an injection surface,
    hence the strict UUID shape rather than a general sanitize.
    """
    if not isinstance(job_id, str) or not _UUID_RE.match(job_id):
        raise SubmitError("jobId must be a UUID string")
    return job_id.lower()


def decode_payload(encoded: Any) -> tuple[bytes, dict]:
    """Base64 gzipped JSON -> (raw gzip bytes to store, decoded payload).

    Returns both because the caller stores the compressed bytes verbatim and
    needs the decoded form to check the history is worth analysing.
    """
    import base64
    import binascii

    if not isinstance(encoded, str) or not encoded:
        raise SubmitError("history must be a base64-encoded gzipped JSON string")
    try:
        blob = base64.b64decode(encoded, validate=True)
    except (binascii.Error, ValueError):
        raise SubmitError("history is not valid base64")

    if len(blob) > MAX_PAYLOAD_BYTES:
        raise SubmitError(
            f"history is {len(blob):,} bytes compressed, over the "
            f"{MAX_PAYLOAD_BYTES:,} byte limit",
            code="out-of-range",
        )
    try:
        payload = json.loads(gzip.decompress(blob))
    except (OSError, EOFError, json.JSONDecodeError):
        raise SubmitError("history is not gzipped JSON")
    if not isinstance(payload, dict):
        raise SubmitError("history must decode to an object")
    return blob, payload


def history_fingerprint(payload: dict) -> str:
    """Identify a history by its content, so identical data isn't re-analysed.

    Distinct from the job id, which is about *transport* idempotency. This is
    the business rule: nothing has changed since the last analysis, so return
    that one rather than spending again. Row count plus the newest timestamp
    catches every append, which is the only way this data ever changes.
    """
    lifts = payload.get("lifts") or []
    newest = max((str(l.get("ts") or l.get("day") or "") for l in lifts), default="")
    basis = f"{len(lifts)}:{newest}:{payload.get('units', '')}"
    return hashlib.sha256(basis.encode()).hexdigest()[:32]


def check_history_is_analysable(payload: dict) -> None:
    """Refuse a history too thin to support a long-look-back analysis.

    Costs the same as a real run and produces generic advice, which is worse
    than an honest "keep logging" — it spends money to damage trust.
    """
    lifts = payload.get("lifts") or []
    days = {str(l.get("day")) for l in lifts if l.get("day")}
    if len(days) < MIN_SESSIONS:
        raise SubmitError(
            f"needs at least {MIN_SESSIONS} training days to analyse; this history has "
            f"{len(days)}",
            code="failed-precondition",
        )
    span = _span_weeks(days)
    if span < MIN_SPAN_WEEKS:
        raise SubmitError(
            f"needs at least {MIN_SPAN_WEEKS} weeks of history; this covers "
            f"{span:.1f}",
            code="failed-precondition",
        )


def _span_weeks(days: set[str]) -> float:
    from datetime import date

    parsed = []
    for day in days:
        try:
            parsed.append(date.fromisoformat(day))
        except ValueError:
            continue
    if len(parsed) < 2:
        return 0.0
    return (max(parsed) - min(parsed)).days / 7.0


def new_job_document(
    *,
    uid: str,
    job_id: str,
    fingerprint: str,
    model: str,
    language: str = "",
    last_report_date: str = "",
    now: datetime | None = None,
) -> dict[str, Any]:
    """The document as first written. `status` starts queued; the worker moves it."""
    now = now or datetime.now(timezone.utc)
    return {
        "uid": uid,
        "jobId": job_id,
        "status": STATUS_QUEUED,
        "historyFingerprint": fingerprint,
        "model": model,
        "language": language,
        "lastReportDate": last_report_date or None,
        "progress": [],
        "report": None,
        "error": None,
        "usage": None,
        "attempt": 0,
        "createdAt": now,
        "startedAt": None,
        "finishedAt": None,
        "expiresAt": now + timedelta(days=RETENTION_DAYS),
    }


def is_terminal(status: Any) -> bool:
    return status in TERMINAL_STATUSES


def should_run(status: Any) -> bool:
    """Only a queued job runs.

    Firestore triggers are at-least-once, so the same creation event can be
    delivered more than once. Combined with a transactional queued -> running
    move, this is what stops a redelivery from paying for the analysis twice.
    """
    return status == STATUS_QUEUED
