"""Register a device's push token against an analysis job.

Split from `history_analysis_submit` because the token is not available when
the job is submitted: iOS may still be showing the permission dialog. The
client calls this as soon as it has a token, and the worker picks it up when
the run finishes.

The token is stored on the job document rather than on the user, so it expires
with the job's own retention rather than accumulating into a standing registry
of device tokens.
"""
from __future__ import annotations

import re
from typing import Any

from firebase_functions import https_fn, logger, options

from history_analysis_jobs import SubmitError, validate_job_id

# An FCM registration token is base64url-ish with a `:` separating the instance
# id from the body. Real tokens run about 160 characters; the bound is generous
# because Google has lengthened them before, and it is a sanity check rather
# than a format guarantee.
MAX_TOKEN_LENGTH = 4096

_TOKEN_RE = re.compile(r"^[A-Za-z0-9_:.%-]+$")


def validate_push_token(token: Any) -> str:
    """The token is written to a document and later handed to Apple.

    Rejecting anything outside the alphabet FCM actually emits keeps a hostile
    string out of the stored document, the logs, and the push payload.
    """
    if not isinstance(token, str) or not token:
        raise SubmitError("token must be a non-empty string")
    if len(token) > MAX_TOKEN_LENGTH:
        raise SubmitError(
            f"token is {len(token):,} characters, over the "
            f"{MAX_TOKEN_LENGTH:,} character limit"
        )
    if not _TOKEN_RE.match(token):
        raise SubmitError("token contains characters that are not valid in a push token")
    return token


# Field names on the job document. The worker reads these; nothing else does.
PUSH_TOKEN_FIELD = "pushToken"
PUSH_PLATFORM_FIELD = "pushPlatform"
PUSH_TOKEN_AT_FIELD = "pushTokenAt"

IOS_PLATFORM = "ios"


def store_token(job_ref, token: str, now: Any = None) -> bool:
    """Attach the token to an existing job. False means there was no job.

    The existence check is what keeps this endpoint from being a way to create
    documents at a caller-influenced path: the job id is validated, but a valid
    id for a job that was never submitted still must not write anything.
    """
    from datetime import datetime, timezone

    if not job_ref.get().exists:
        return False
    job_ref.update({
        PUSH_TOKEN_FIELD: token,
        PUSH_PLATFORM_FIELD: IOS_PLATFORM,
        PUSH_TOKEN_AT_FIELD: now or datetime.now(timezone.utc),
    })
    return True


def job_document(uid: str, job_id: str):
    """The job this token belongs to. Seam for tests, which have no Firestore."""
    from firebase_admin import firestore

    from history_analysis_jobs import ANALYSES_COLLECTION, USERS_COLLECTION

    return (
        firestore.client()
        .collection(USERS_COLLECTION).document(uid)
        .collection(ANALYSES_COLLECTION).document(job_id)
    )


@https_fn.on_call(
    # 256 MiB is not enough: the Firestore client alone takes an instance just
    # past it ("Memory limit of 256 MiB exceeded with 257 MiB used"). Matches
    # `history_analysis_submit`.
    memory=options.MemoryOption.MB_512,
    timeout_sec=30,
    # Consistent with `history_analysis_submit`: no client implements App Check
    # yet, so enforcing it here would reject every request. See the note there.
    enforce_app_check=False,
)
def push_token_register(req: https_fn.CallableRequest) -> dict:
    """Deployment wrapper. The logic is in `register_token`, which is callable
    in-process; the decorated symbol is not."""
    return register_token(req)


def register_token(req: https_fn.CallableRequest) -> dict:
    """Attach a device push token to one of the caller's analysis jobs.

    Request:  {jobId, token}
    Response: {ok: true}

    Separate from submit because the token often does not exist yet when the
    job is submitted — the permission dialog may still be on screen.
    """
    if req.auth is None or not req.auth.uid:
        raise https_fn.HttpsError(
            https_fn.FunctionsErrorCode.UNAUTHENTICATED,
            "sign in before registering a push token",
        )
    uid = req.auth.uid
    data = req.data or {}

    try:
        job_id = validate_job_id(data.get("jobId"))
        token = validate_push_token(data.get("token"))
    except SubmitError as err:
        raise https_fn.HttpsError(https_fn.FunctionsErrorCode.INVALID_ARGUMENT, str(err))

    if not store_token(job_document(uid, job_id), token):
        raise https_fn.HttpsError(
            https_fn.FunctionsErrorCode.NOT_FOUND,
            "no such analysis job",
        )

    logger.info(f"push_token_register: token registered for job {job_id}")
    return {"ok": True}
