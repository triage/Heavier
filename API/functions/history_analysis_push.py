"""Tell the user their analysis is ready.

The run takes one to three minutes, which is long enough that the app is
usually backgrounded or closed by the time the report lands. A push is the only
channel that reaches a suspended app, and it is the payoff for a job the user
explicitly started.

Everything here is best-effort. The report is written and paid for before this
is called, so no failure in this module may be allowed to reach the worker.
"""
from __future__ import annotations

from typing import Any, Callable, NamedTuple

from firebase_admin import messaging

from error_logging import log_exception
from push_token_register import PUSH_TOKEN_FIELD

# Grouping label for this module's error logs. Push runs inside the analysis
# worker, but its failures are their own class and worth counting separately.
FUNCTION_NAME = "history_analysis_push"

# Keys in the app's string catalog (`Localizable.xcstrings`), not text. The
# device already knows the user's language; the server does not need to.
TITLE_LOC_KEY = "analysis.push.title"
BODY_LOC_KEY = "analysis.push.body"

# Matches the UNNotificationCategory the app registers.
CATEGORY = "ANALYSIS_COMPLETE"

# What the client switches on in `didReceive` to route the tap.
NOTIFICATION_TYPE = "analysis_complete"


class PushKind(NamedTuple):
    """Everything that differs between the jobs that notify on completion."""
    title_loc_key: str
    body_loc_key: str
    category: str
    notification_type: str


ANALYSIS_PUSH = PushKind(TITLE_LOC_KEY, BODY_LOC_KEY, CATEGORY, NOTIFICATION_TYPE)

# The Year in Review's push, sent by `year_review_worker`. The keys and the
# category name entries the iOS app registers, exactly as above.
YEAR_REVIEW_PUSH = PushKind(
    title_loc_key="yearReview.push.title",
    body_loc_key="yearReview.push.body",
    category="YEAR_REVIEW_COMPLETE",
    notification_type="year_review_complete",
)


def build_message(
    *,
    token: str,
    job_id: str,
    kind: PushKind = ANALYSIS_PUSH,
    extra_data: dict[str, str] | None = None,
) -> messaging.Message:
    """The payload the client's deep link depends on.

    `data` carries the routing; the alert carries only keys, so the text is
    resolved on the device against the same catalog the rest of the UI uses.
    `extra_data` adds routing fields a kind needs (FCM data values are strings).
    """
    return messaging.Message(
        token=token,
        data={**(extra_data or {}), "type": kind.notification_type, "jobId": job_id},
        apns=messaging.APNSConfig(
            payload=messaging.APNSPayload(
                aps=messaging.Aps(
                    alert=messaging.ApsAlert(
                        title_loc_key=kind.title_loc_key,
                        loc_key=kind.body_loc_key,
                    ),
                    sound="default",
                    category=kind.category,
                )
            )
        ),
    )


def send_completion_push(
    job_ref,
    job: dict[str, Any],
    send: Callable[[messaging.Message], Any] = messaging.send,
    kind: PushKind = ANALYSIS_PUSH,
    extra_data: dict[str, str] | None = None,
) -> None:
    """Notify the owner that this job's report is ready. Never raises.

    `send` is injectable so the payload and the failure handling can be tested
    without a network, and without credentials.
    """
    token = job.get(PUSH_TOKEN_FIELD)
    if not token:
        # The ordinary case for a user who declined the permission prompt.
        return

    job_id = job.get("jobId") or getattr(job_ref, "id", "")
    try:
        send(build_message(token=token, job_id=job_id, kind=kind, extra_data=extra_data))
    except messaging.UnregisteredError:
        # The app was deleted or the token rotated. Keeping it means retrying a
        # token that can never work again.
        _clear_token(job_ref)
    except Exception as exc:  # noqa: BLE001 — a push must never fail a finished job
        log_exception(
            FUNCTION_NAME,
            exc,
            message=f"{FUNCTION_NAME}: push not delivered",
            severity="WARNING",
            job_id=job_id,
        )


def _clear_token(job_ref) -> None:
    try:
        job_ref.update({PUSH_TOKEN_FIELD: None})
    except Exception as exc:  # noqa: BLE001 — cleanup is best-effort too
        log_exception(
            FUNCTION_NAME,
            exc,
            message=f"{FUNCTION_NAME}: could not clear stale token",
            severity="WARNING",
        )


def notify_complete(
    job_ref,
    send: Callable[[messaging.Message], Any] = messaging.send,
    kind: PushKind = ANALYSIS_PUSH,
    extra_data: dict[str, str] | None = None,
) -> None:
    """The worker's entry point, called once the report is stored. Never raises.

    Re-reads the document rather than using the snapshot the worker is holding:
    that snapshot is from the job's *creation*, and the token is registered
    afterwards, once the permission dialog has been answered.
    """
    try:
        snapshot = job_ref.get()
        if not snapshot.exists:
            return
        send_completion_push(job_ref, snapshot.to_dict() or {}, send=send, kind=kind, extra_data=extra_data)
    except Exception as exc:  # noqa: BLE001 — the report is already stored and paid for
        log_exception(
            FUNCTION_NAME,
            exc,
            message=f"{FUNCTION_NAME}: could not notify",
            severity="WARNING",
        )
