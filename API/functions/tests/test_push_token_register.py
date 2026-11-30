"""Tests for the push-token registration endpoint's rules.

The token arrives from an untrusted client and is written into a document the
worker later reads and sends to Apple, so the validation is the whole security
surface of this endpoint. It lives in plain functions to be testable without
Firebase, matching `history_analysis_jobs`.
"""
import pytest

from conftest import use_real_firebase_modules

use_real_firebase_modules()

# Bound at import, while the real module is in place: a later test module
# reinstalls the MagicMock, so a deferred import inside a test would get that.
from firebase_functions import https_fn

from history_analysis_jobs import SubmitError
from push_token_register import (
    MAX_TOKEN_LENGTH,
    PUSH_TOKEN_FIELD,
    store_token,
    validate_push_token,
)


VALID_UUID = "3f2504e0-4f89-41d3-9a0c-0305e82c3301"
VALID_TOKEN = "cxGr7VtQS0GHnCH8kLtNMz:APA91bH-Xk_9tokenBODY.value123"


def test_accepts_a_realistic_fcm_token():
    assert validate_push_token(VALID_TOKEN) == VALID_TOKEN


def test_rejects_a_token_that_is_not_a_string():
    with pytest.raises(SubmitError):
        validate_push_token(12345)


def test_rejects_an_empty_token():
    with pytest.raises(SubmitError):
        validate_push_token("")


def test_rejects_a_token_over_the_length_limit():
    with pytest.raises(SubmitError):
        validate_push_token("a" * (MAX_TOKEN_LENGTH + 1))


def test_rejects_a_token_carrying_characters_fcm_never_emits():
    # A token is echoed into logs and an APNs payload; anything outside the
    # base64url-ish alphabet FCM uses is not a token we should store.
    with pytest.raises(SubmitError):
        validate_push_token("abc def/../etc")


class _FakeSnapshot:
    def __init__(self, exists: bool):
        self.exists = exists


class _FakeJobRef:
    """The two operations `store_token` performs, and nothing else."""

    def __init__(self, exists: bool = True):
        self._snapshot = _FakeSnapshot(exists)
        self.updates: list[dict] = []

    def get(self):
        return self._snapshot

    def update(self, fields: dict) -> None:
        self.updates.append(fields)


def test_stores_the_token_on_an_existing_job():
    job_ref = _FakeJobRef(exists=True)

    assert store_token(job_ref, VALID_TOKEN) is True
    assert job_ref.updates[0][PUSH_TOKEN_FIELD] == VALID_TOKEN


def test_records_the_platform_so_the_worker_knows_how_to_send():
    job_ref = _FakeJobRef(exists=True)

    store_token(job_ref, VALID_TOKEN)

    assert job_ref.updates[0]["pushPlatform"] == "ios"


def test_refuses_to_write_when_the_job_does_not_exist():
    # This endpoint registers a token for a job. It must never be a way to
    # create documents at an arbitrary path.
    job_ref = _FakeJobRef(exists=False)

    assert store_token(job_ref, VALID_TOKEN) is False
    assert job_ref.updates == []


# --------------------------------------------------------------------------
# The callable. Its own logic is thin, but the auth check and the not-found
# path are the parts an attacker would probe, so they are pinned here.
# --------------------------------------------------------------------------

class _FakeAuth:
    def __init__(self, uid: str):
        self.uid = uid


class _FakeRequest:
    def __init__(self, data: dict, uid: str | None = "user-1"):
        self.data = data
        self.auth = _FakeAuth(uid) if uid else None


def _register(request, job_ref):
    """Run the callable with its Firestore lookup replaced."""
    import push_token_register as module

    original = module.job_document
    module.job_document = lambda uid, job_id, collection: (lookups.append(collection), job_ref)[1]
    try:
        return module.register_token(request)
    finally:
        module.job_document = original


# Collections the callable looked jobs up in, most recent last.
lookups: list[str] = []


def test_callable_rejects_an_unauthenticated_caller():
    with pytest.raises(https_fn.HttpsError) as raised:
        _register(_FakeRequest({"jobId": VALID_UUID, "token": VALID_TOKEN}, uid=None), _FakeJobRef())

    assert raised.value.code == https_fn.FunctionsErrorCode.UNAUTHENTICATED


def test_callable_registers_the_token_and_reports_success():
    job_ref = _FakeJobRef(exists=True)

    result = _register(_FakeRequest({"jobId": VALID_UUID, "token": VALID_TOKEN}), job_ref)

    assert result == {"ok": True}
    assert job_ref.updates[0][PUSH_TOKEN_FIELD] == VALID_TOKEN


def test_callable_reports_a_bad_job_id_as_invalid_argument():
    with pytest.raises(https_fn.HttpsError) as raised:
        _register(_FakeRequest({"jobId": "not-a-uuid", "token": VALID_TOKEN}), _FakeJobRef())

    assert raised.value.code == https_fn.FunctionsErrorCode.INVALID_ARGUMENT


def test_callable_reports_an_unknown_job_as_not_found():
    with pytest.raises(https_fn.HttpsError) as raised:
        _register(_FakeRequest({"jobId": VALID_UUID, "token": VALID_TOKEN}), _FakeJobRef(exists=False))

    assert raised.value.code == https_fn.FunctionsErrorCode.NOT_FOUND


# --------------------------------------------------------------------------
# Kind — which collection the job lives in. A fixed code, never a path.
# --------------------------------------------------------------------------

def test_kind_defaults_to_an_analysis_for_older_clients():
    _register(_FakeRequest({"jobId": VALID_UUID, "token": VALID_TOKEN}), _FakeJobRef(exists=True))

    assert lookups[-1] == "analyses"


def test_year_review_kind_registers_against_the_year_review_job():
    job_ref = _FakeJobRef(exists=True)

    result = _register(
        _FakeRequest({"jobId": VALID_UUID, "token": VALID_TOKEN, "kind": "yearReview"}), job_ref
    )

    assert result == {"ok": True}
    assert lookups[-1] == "yearReviews"
    assert job_ref.updates[0][PUSH_TOKEN_FIELD] == VALID_TOKEN


@pytest.mark.parametrize("kind", ["payload", "../analyses", "", 7])
def test_unknown_kind_is_invalid_argument(kind):
    with pytest.raises(https_fn.HttpsError) as raised:
        _register(
            _FakeRequest({"jobId": VALID_UUID, "token": VALID_TOKEN, "kind": kind}),
            _FakeJobRef(exists=True),
        )

    assert raised.value.code == https_fn.FunctionsErrorCode.INVALID_ARGUMENT
