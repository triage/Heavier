"""Job document shape and submission rules for the Year in Review.

The Year in Review reuses the whole-history analysis's job design — the client
submits, a Firestore-triggered worker does the work, and the client observes the
job document — for the same reason: the model call outlives what a phone will
hold a request open for once the app is backgrounded. See
`docs/year-in-review-api.md` for the client contract.

Validation, payload decoding, and the queued -> running guard are shared with
`history_analysis_jobs`; only the rules that differ live here. Like that module,
everything here is a plain function so the rules are testable without Firebase.
"""
from __future__ import annotations

import hashlib
from datetime import date, datetime, timedelta, timezone
from typing import Any

from utils import unwrap_protobuf_wrappers
from history_analysis_jobs import (  # noqa: F401 — re-exported for the callable/worker
    MAX_PAYLOAD_BYTES,
    PAYLOAD_DOC,
    PAYLOAD_SUBCOLLECTION,
    STATUS_COMPLETE,
    STATUS_FAILED,
    STATUS_QUEUED,
    STATUS_RUNNING,
    USERS_COLLECTION,
    SubmitError,
    decode_payload,
    history_fingerprint,
    should_run,
    validate_job_id,
)

YEAR_REVIEWS_COLLECTION = "yearReviews"

# A review is a one-off keepsake rather than an ongoing record, so it keeps for
# the same window as an analysis. Enforced by a Firestore TTL policy on
# `expiresAt` (see `firestore.indexes.json`).
RETENTION_DAYS = 30

# Training days in the reviewed year before there is a year worth reviewing.
# Kept in step with `YearInReviewEligibility.Constants.minimumTrainingDays` on
# iOS, which hides the entry point below it.
MIN_TRAINING_DAYS = 10

# The oldest year accepted. Heavier did not exist before this, so an earlier
# year is a malformed request rather than a real history.
EARLIEST_YEAR = 2015

# A review costs one short model call, an order of magnitude cheaper than an
# analysis, and an unchanged history is served from cache — so these exist to
# stop a runaway client rather than to ration a feature.
MAX_JOBS_PER_DAY = 5
MAX_JOBS_PER_WEEK = 15


def validate_year(year: Any, *, today: date | None = None) -> int:
    """The calendar year under review. Integer, and not in the future.

    The client never asks for next year's review, but it may ask for last
    year's in January, so the current year and every earlier one back to
    `EARLIEST_YEAR` are accepted.
    """
    today = today or datetime.now(timezone.utc).date()
    # The iOS Firebase SDK sends a Swift `Int` as a protobuf wrapper,
    # `{"@type": "type.googleapis.com/google.protobuf.Int64Value", "value": "2026"}`,
    # and the Python SDK passes it through as-is. Unwrap only that shape: a
    # bare string is still not a year.
    if isinstance(year, dict) and "@type" in year and "value" in year:
        year = unwrap_protobuf_wrappers(year)
    # bool is an int subclass; `True` is not a year.
    if isinstance(year, bool) or not isinstance(year, int):
        raise SubmitError("year must be an integer")
    # One day of slack: a client just past midnight on 1 January, east of UTC,
    # legitimately asks for a year UTC hasn't reached yet.
    latest = (today + timedelta(days=1)).year
    if not EARLIEST_YEAR <= year <= latest:
        raise SubmitError(f"year must be between {EARLIEST_YEAR} and {latest}")
    return year


def validate_through(through: Any, year: int) -> str:
    """The last day the review covers, 'YYYY-MM-DD', within `year`.

    The client sends the earlier of today and 31 December, so a review opened
    in December covers the year so far. The server uses it to measure the
    weeks a per-week average is taken over — the lifts alone cannot say
    whether a quiet final month is a break or simply hasn't happened yet.
    """
    if not isinstance(through, str):
        raise SubmitError("through must be a 'YYYY-MM-DD' string")
    try:
        parsed = date.fromisoformat(through)
    except ValueError:
        raise SubmitError("through must be a 'YYYY-MM-DD' string")
    if parsed.year != year:
        raise SubmitError("through must fall within the reviewed year")
    return parsed.isoformat()


def lifts_in_year(payload: dict, year: int, through: str) -> dict:
    """The payload narrowed to lifts on days in [1 Jan `year`, `through`].

    The client already sends only that range; narrowing again here means a
    client that sends more cannot change what the review says about the year.
    """
    start = f"{year:04d}-01-01"
    lifts = [
        lift for lift in (payload.get("lifts") or [])
        if isinstance(lift, dict)
        and isinstance(lift.get("day"), str)
        and start <= lift["day"] <= through
    ]
    return {**payload, "lifts": lifts}


def check_year_is_reviewable(payload: dict) -> None:
    """Refuse a year with too little training to say anything about.

    `payload` must already be narrowed with `lifts_in_year`.
    """
    days = {str(lift.get("day")) for lift in payload.get("lifts") or [] if lift.get("day")}
    if len(days) < MIN_TRAINING_DAYS:
        raise SubmitError(
            f"needs at least {MIN_TRAINING_DAYS} training days in the year; this one has "
            f"{len(days)}",
            code="failed-precondition",
        )


# Bump when a change to how reviews are built should replace reviews already
# built from unchanged data: it is part of the cache key, so the next request
# runs fresh instead of being handed the old review.
# 2: exercises are classified by number, not by echoed id (all-`other` bug),
#    and the persona is written separately from computed facts.
REVIEW_LOGIC_VERSION = 2


def review_fingerprint(payload: dict, year: int, through: str) -> str:
    """Identify a review request by its content, so an unchanged year is not
    paid for twice. `through` is part of the key because it changes the
    per-week average even when no lift has been added.
    """
    basis = f"{history_fingerprint(payload)}:{year}:{through}:v{REVIEW_LOGIC_VERSION}"
    return hashlib.sha256(basis.encode()).hexdigest()[:32]


def new_job_document(
    *,
    uid: str,
    job_id: str,
    fingerprint: str,
    model: str,
    year: int,
    through: str,
    language: str = "",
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
        "year": year,
        "through": through,
        "review": None,
        "error": None,
        "usage": None,
        "attempt": 0,
        "createdAt": now,
        "startedAt": None,
        "finishedAt": None,
        "expiresAt": now + timedelta(days=RETENTION_DAYS),
    }
