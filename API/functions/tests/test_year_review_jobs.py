"""Submission rules for the Year in Review."""
from datetime import date, datetime, timezone

import pytest

from year_review_jobs import (
    EARLIEST_YEAR,
    MIN_TRAINING_DAYS,
    RETENTION_DAYS,
    STATUS_QUEUED,
    SubmitError,
    check_year_is_reviewable,
    lifts_in_year,
    new_job_document,
    review_fingerprint,
    validate_through,
    validate_year,
)

TODAY = date(2026, 11, 25)


def _payload(days: list[str]) -> dict:
    return {
        "units": "kg",
        "exercises": [{"id": "e-1", "name": "Squat", "movementType": "legs"}],
        "lifts": [{"id": f"l-{i}", "exerciseId": "e-1", "day": d, "sets": 3, "reps": 5, "weight": 100}
                  for i, d in enumerate(days)],
    }


@pytest.mark.parametrize("year", [2026, 2025, EARLIEST_YEAR])
def test_validate_year_accepts_this_year_and_earlier(year):
    assert validate_year(year, today=TODAY) == year


@pytest.mark.parametrize("year", [2027, EARLIEST_YEAR - 1, "2026", 2026.0, True, None])
def test_validate_year_rejects_future_and_non_integers(year):
    with pytest.raises(SubmitError):
        validate_year(year, today=TODAY)


def test_validate_year_accepts_the_ios_int64_wrapper():
    # Exactly what the iOS Firebase SDK sends for a Swift Int.
    wrapped = {"@type": "type.googleapis.com/google.protobuf.Int64Value", "value": "2026"}
    assert validate_year(wrapped, today=TODAY) == 2026


@pytest.mark.parametrize("wrapped", [
    {"@type": "type.googleapis.com/google.protobuf.Int64Value", "value": "2030"},
    {"@type": "type.googleapis.com/google.protobuf.Int64Value", "value": "twenty"},
])
def test_validate_year_still_checks_a_wrapped_year(wrapped):
    with pytest.raises(SubmitError):
        validate_year(wrapped, today=TODAY)


def test_validate_year_allows_new_year_east_of_utc():
    # 31 December in UTC is already 1 January in Tokyo.
    assert validate_year(2027, today=date(2026, 12, 31)) == 2027


def test_validate_through():
    assert validate_through("2026-11-25", 2026) == "2026-11-25"
    for bad in ("2025-12-31", "2026-13-01", "yesterday", 20261125, None):
        with pytest.raises(SubmitError):
            validate_through(bad, 2026)


def test_lifts_in_year_drops_other_years_and_days_after_through():
    payload = _payload(["2025-12-31", "2026-01-01", "2026-11-25", "2026-11-26"])
    narrowed = lifts_in_year(payload, 2026, "2026-11-25")

    assert [l["day"] for l in narrowed["lifts"]] == ["2026-01-01", "2026-11-25"]
    assert narrowed["exercises"] == payload["exercises"]


def test_reviewable_needs_minimum_distinct_days():
    enough = [f"2026-03-{d:02d}" for d in range(1, MIN_TRAINING_DAYS + 1)]
    check_year_is_reviewable(_payload(enough))

    # Two lifts on one day are one training day.
    short = enough[:-1] + [enough[0]]
    with pytest.raises(SubmitError) as excinfo:
        check_year_is_reviewable(_payload(short))
    assert excinfo.value.code == "failed-precondition"


def test_fingerprint_changes_with_year_and_through():
    payload = _payload(["2026-03-01"])
    base = review_fingerprint(payload, 2026, "2026-11-25")

    assert base == review_fingerprint(payload, 2026, "2026-11-25")
    assert base != review_fingerprint(payload, 2026, "2026-11-26")
    assert base != review_fingerprint(_payload(["2026-03-01", "2026-03-02"]), 2026, "2026-11-25")


def test_new_job_document():
    now = datetime(2026, 11, 25, tzinfo=timezone.utc)
    doc = new_job_document(uid="u", job_id="j", fingerprint="f", model="m",
                           year=2026, through="2026-11-25", language="de", now=now)

    assert doc["status"] == STATUS_QUEUED
    assert doc["year"] == 2026 and doc["through"] == "2026-11-25"
    assert doc["review"] is None
    assert (doc["expiresAt"] - now).days == RETENTION_DAYS
