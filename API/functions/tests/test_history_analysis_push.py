"""Tests for the analysis-complete push: what we send, and when we don't.

Delivery itself cannot be tested without Apple, so what is pinned here is the
payload the client depends on (the deep link keys), the localization strategy
(keys, not server-composed English), and the two rules that matter operationally:
a job with no token sends nothing, and a token Apple has retired is cleared.
"""
import pytest

from conftest import use_real_firebase_modules

use_real_firebase_modules()
from firebase_admin import messaging

from history_analysis_push import (
    YEAR_REVIEW_PUSH,
    build_message,
    notify_complete,
    send_completion_push,
)
from push_token_register import PUSH_TOKEN_FIELD


JOB_ID = "3f2504e0-4f89-41d3-9a0c-0305e82c3301"
TOKEN = "cxGr7VtQS0GHnCH8kLtNMz:APA91bH-Xk_9tokenBODY"


class _FakeJobRef:
    def __init__(self):
        self.updates: list[dict] = []

    def update(self, fields: dict) -> None:
        self.updates.append(fields)


def test_message_carries_the_job_id_so_the_tap_can_open_that_report():
    message = build_message(token=TOKEN, job_id=JOB_ID)

    assert message.data["jobId"] == JOB_ID


def test_message_is_typed_so_the_client_can_route_it():
    message = build_message(token=TOKEN, job_id=JOB_ID)

    assert message.data["type"] == "analysis_complete"


def test_alert_is_localized_by_key_rather_than_composed_here():
    # The server has no business choosing the user's language; the app's
    # string catalog already knows it.
    alert = build_message(token=TOKEN, job_id=JOB_ID).apns.payload.aps.alert

    assert alert.title_loc_key
    assert alert.loc_key
    assert alert.title is None
    assert alert.body is None


def test_sends_to_the_registered_token():
    sent = []
    job_ref = _FakeJobRef()

    send_completion_push(job_ref, {PUSH_TOKEN_FIELD: TOKEN, "jobId": JOB_ID}, send=sent.append)

    assert len(sent) == 1
    assert sent[0].token == TOKEN


def test_sends_nothing_when_no_token_was_registered():
    # The common case for a user who declined the permission prompt.
    sent = []
    job_ref = _FakeJobRef()

    send_completion_push(job_ref, {"jobId": JOB_ID}, send=sent.append)

    assert sent == []


def test_clears_a_token_apple_has_retired():
    job_ref = _FakeJobRef()

    def send(_message):
        raise messaging.UnregisteredError("token is no longer valid")

    send_completion_push(job_ref, {PUSH_TOKEN_FIELD: TOKEN, "jobId": JOB_ID}, send=send)

    assert job_ref.updates == [{PUSH_TOKEN_FIELD: None}]


def test_a_send_failure_never_propagates():
    # The report is already written and paid for. Nothing about a push may
    # turn a finished job into a failed one.
    job_ref = _FakeJobRef()

    def send(_message):
        raise RuntimeError("FCM is down")

    send_completion_push(job_ref, {PUSH_TOKEN_FIELD: TOKEN, "jobId": JOB_ID}, send=send)


# --------------------------------------------------------------------------
# What the worker calls. The token is registered *after* the job document is
# created, so the creation-event snapshot the worker holds never contains it.
# --------------------------------------------------------------------------

class _FakeSnapshot:
    def __init__(self, data: dict | None):
        self.exists = data is not None
        self._data = data or {}

    def to_dict(self) -> dict:
        return self._data


class _RereadableJobRef(_FakeJobRef):
    def __init__(self, data: dict | None):
        super().__init__()
        self._snapshot = _FakeSnapshot(data)
        self.reads = 0

    def get(self):
        self.reads += 1
        return self._snapshot


def test_notify_reads_the_token_written_after_the_job_was_created():
    job_ref = _RereadableJobRef({"jobId": JOB_ID, PUSH_TOKEN_FIELD: TOKEN})
    sent = []

    notify_complete(job_ref, send=sent.append)

    assert job_ref.reads == 1
    assert sent[0].token == TOKEN


def test_notify_does_nothing_when_the_job_document_is_gone():
    job_ref = _RereadableJobRef(None)
    sent = []

    notify_complete(job_ref, send=sent.append)

    assert sent == []


def test_notify_swallows_a_failed_read():
    # Called immediately after the report was stored. A read failure here must
    # not surface as a failed analysis.
    class _ExplodingRef(_FakeJobRef):
        def get(self):
            raise RuntimeError("Firestore unavailable")

    notify_complete(_ExplodingRef(), send=lambda _m: None)


# --------------------------------------------------------------------------
# Year in Review — same mechanism, its own keys, category, type, and the year
# --------------------------------------------------------------------------

def test_year_review_push_is_typed_and_carries_the_year():
    message = build_message(token=TOKEN, job_id=JOB_ID, kind=YEAR_REVIEW_PUSH, extra_data={"year": "2026"})

    assert message.data == {"type": "year_review_complete", "jobId": JOB_ID, "year": "2026"}
    aps = message.apns.payload.aps
    assert aps.category == "YEAR_REVIEW_COMPLETE"
    assert aps.alert.title_loc_key == "yearReview.push.title"
    assert aps.alert.loc_key == "yearReview.push.body"


def test_extra_data_cannot_overwrite_the_routing_fields():
    message = build_message(token=TOKEN, job_id=JOB_ID, kind=YEAR_REVIEW_PUSH,
                            extra_data={"type": "analysis_complete", "jobId": "other"})

    assert message.data["type"] == "year_review_complete"
    assert message.data["jobId"] == JOB_ID
