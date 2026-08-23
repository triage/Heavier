"""Tests for job validation, fingerprinting, and lifecycle rules.

These are the rules that decide whether a user gets charged, gets charged
twice, or is left watching a spinner forever. They live in plain functions
precisely so they can be tested without Firebase.
"""
import base64
import gzip
import json
from datetime import date, timedelta

import pytest

from history_analysis_jobs import (
    MAX_PAYLOAD_BYTES,
    MIN_SESSIONS,
    MIN_SPAN_WEEKS,
    STATUS_COMPLETE,
    STATUS_FAILED,
    STATUS_QUEUED,
    STATUS_RUNNING,
    SubmitError,
    check_history_is_analysable,
    decode_payload,
    history_fingerprint,
    is_terminal,
    new_job_document,
    should_run,
    validate_job_id,
)

VALID_UUID = "3f2504e0-4f89-41d3-9a0c-0305e82c3301"


def _history(days: int = 40, span_weeks: int = 20) -> dict:
    """A history that clears the analysable thresholds."""
    start = date(2025, 1, 6)
    step = max((span_weeks * 7) // max(days - 1, 1), 1)
    lifts = [
        {
            "id": f"l-{i}", "exerciseId": "e-1",
            "day": (start + timedelta(days=i * step)).isoformat(),
            "ts": f"{(start + timedelta(days=i * step)).isoformat()}T18:00:00Z",
            "sets": 3, "reps": 8, "weight": 100.0,
        }
        for i in range(days)
    ]
    return {"units": "lb",
            "exercises": [{"id": "e-1", "name": "Back Squat", "movementType": "legs"}],
            "lifts": lifts}


def _encode(payload: dict) -> str:
    return base64.b64encode(gzip.compress(json.dumps(payload).encode())).decode()


# --------------------------------------------------------------------------
# Job id — a client-supplied value that becomes a document path segment
# --------------------------------------------------------------------------

def test_accepts_a_uuid():
    assert validate_job_id(VALID_UUID) == VALID_UUID


def test_normalizes_case_so_one_job_is_one_document():
    """Otherwise the same id in two casings would be two jobs, billed twice."""
    assert validate_job_id(VALID_UUID.upper()) == VALID_UUID


@pytest.mark.parametrize("bad", [
    None, "", 42, "not-a-uuid",
    "../../../etc/passwd",
    "users/other/analyses/steal",          # path traversal into another user
    VALID_UUID + "/child",
    VALID_UUID[:-1],                        # nearly right is still wrong
])
def test_rejects_anything_that_is_not_a_uuid(bad):
    with pytest.raises(SubmitError):
        validate_job_id(bad)


# --------------------------------------------------------------------------
# Payload decoding
# --------------------------------------------------------------------------

def test_round_trips_a_gzipped_history():
    payload = _history()
    blob, decoded = decode_payload(_encode(payload))
    assert decoded["lifts"] == payload["lifts"]
    assert blob[:2] == b"\x1f\x8b", "the raw gzip bytes are what gets stored"


@pytest.mark.parametrize("bad", [None, "", 42, "not base64!!", base64.b64encode(b"not gzip").decode()])
def test_rejects_malformed_payloads(bad):
    with pytest.raises(SubmitError):
        decode_payload(bad)


def test_rejects_a_payload_that_would_not_fit_in_a_document():
    """Firestore caps a document at 1 MiB; fail with a message, not a write error."""
    oversized = base64.b64encode(b"\x1f\x8b" + b"\x00" * MAX_PAYLOAD_BYTES).decode()
    with pytest.raises(SubmitError, match="limit"):
        decode_payload(oversized)


def test_rejects_gzipped_json_that_is_not_an_object():
    encoded = base64.b64encode(gzip.compress(json.dumps([1, 2, 3]).encode())).decode()
    with pytest.raises(SubmitError):
        decode_payload(encoded)


# --------------------------------------------------------------------------
# Fingerprint — the "nothing changed, don't charge again" rule
# --------------------------------------------------------------------------

def test_identical_history_fingerprints_identically():
    assert history_fingerprint(_history()) == history_fingerprint(_history())


def test_a_new_lift_changes_the_fingerprint():
    """Otherwise today's session would be silently analysed as yesterday's."""
    before = _history()
    after = json.loads(json.dumps(before))
    after["lifts"].append({"id": "new", "exerciseId": "e-1", "day": "2026-01-01",
                           "ts": "2026-01-01T18:00:00Z", "sets": 3, "reps": 5, "weight": 120.0})
    assert history_fingerprint(before) != history_fingerprint(after)


def test_changing_units_changes_the_fingerprint():
    """Same lifts in kg are a different report, so they must not reuse one."""
    metric = _history()
    metric["units"] = "kg"
    assert history_fingerprint(metric) != history_fingerprint(_history())


# --------------------------------------------------------------------------
# The thin-history gate — refusing to spend on a report worth nothing
# --------------------------------------------------------------------------

def test_accepts_a_history_with_enough_substance():
    check_history_is_analysable(_history())


def test_rejects_too_few_sessions():
    with pytest.raises(SubmitError, match="training days"):
        check_history_is_analysable(_history(days=MIN_SESSIONS - 1, span_weeks=30))


def test_rejects_a_span_too_short_to_show_a_trend():
    """Twenty sessions crammed into a fortnight cannot show a plateau."""
    with pytest.raises(SubmitError, match="weeks"):
        check_history_is_analysable(_history(days=MIN_SESSIONS + 5, span_weeks=MIN_SPAN_WEEKS - 4))


def test_rejects_an_empty_history():
    with pytest.raises(SubmitError):
        check_history_is_analysable({"lifts": []})


def test_thin_history_is_refused_before_any_model_is_involved():
    """The gate is on the submit path, so a refusal costs nothing at all."""
    with pytest.raises(SubmitError) as caught:
        check_history_is_analysable(_history(days=3, span_weeks=1))
    assert caught.value.code == "failed-precondition"


# --------------------------------------------------------------------------
# Lifecycle
# --------------------------------------------------------------------------

def test_new_job_starts_queued_and_carries_an_expiry():
    doc = new_job_document(uid="u1", job_id=VALID_UUID, fingerprint="abc", model="claude-opus-5")
    assert doc["status"] == STATUS_QUEUED
    assert doc["report"] is None and doc["error"] is None
    assert doc["expiresAt"] > doc["createdAt"], "reports must self-delete"
    assert doc["attempt"] == 0
    assert doc["lastReportDate"] is None, "a first report has nothing to compare against"


def test_new_job_carries_the_last_report_date_when_given():
    doc = new_job_document(
        uid="u1", job_id=VALID_UUID, fingerprint="abc", model="claude-opus-5",
        last_report_date="2026-08-08",
    )
    assert doc["lastReportDate"] == "2026-08-08"


def test_only_a_queued_job_may_run():
    """The guard against an at-least-once redelivery paying for a second run."""
    assert should_run(STATUS_QUEUED)
    assert not should_run(STATUS_RUNNING)
    assert not should_run(STATUS_COMPLETE)
    assert not should_run(STATUS_FAILED)


def test_both_outcomes_are_terminal():
    """A job that reaches neither leaves the client spinning forever."""
    assert is_terminal(STATUS_COMPLETE)
    assert is_terminal(STATUS_FAILED)
    assert not is_terminal(STATUS_QUEUED)
    assert not is_terminal(STATUS_RUNNING)
