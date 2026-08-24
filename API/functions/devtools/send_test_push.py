"""Send the analysis-complete push to one device, locally.

Developer tool, not deployed. It exists to separate the two things that can
stop a notification: the *message* (token, APNs key, payload) and the
*deployed function's permission to send it*. This path uses your own
credentials, so a success here with a failure in the worker points squarely at
the worker's service account rather than at anything to do with Apple.

It builds the message with `history_analysis_push.build_message`, so what lands
on the phone is exactly what the worker sends — same loc-keys, same category,
same `type`/`jobId` the tap handler routes on.

Credentials: a service account key from
Firebase console -> Project Settings -> Service accounts -> Generate new private key.

    GOOGLE_APPLICATION_CREDENTIALS=/path/to/key.json \
        python API/functions/devtools/send_test_push.py <device-fcm-token>

Pass `--job-id` to make the tap open a specific report; the default is a
placeholder, which is fine for checking that the alert itself arrives.
"""
from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

PLACEHOLDER_JOB_ID = "00000000-0000-0000-0000-000000000000"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("token", help="the device's FCM registration token")
    parser.add_argument(
        "--job-id",
        default=PLACEHOLDER_JOB_ID,
        help="job id carried in the payload; the app opens this report on tap",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="print the payload and send nothing",
    )
    args = parser.parse_args()

    import firebase_admin
    from firebase_admin import messaging

    from history_analysis_push import build_message

    message = build_message(token=args.token, job_id=args.job_id)

    aps = message.apns.payload.aps
    print("data:     ", message.data)
    print("alert:    ", f"title-loc-key={aps.alert.title_loc_key} loc-key={aps.alert.loc_key}")
    print("category: ", aps.category)
    print("token:    ", f"{args.token[:12]}…{args.token[-6:]}")

    if args.dry_run:
        print("\ndry run — nothing sent")
        return 0

    if not os.environ.get("GOOGLE_APPLICATION_CREDENTIALS"):
        print(
            "\nGOOGLE_APPLICATION_CREDENTIALS is not set. Point it at a service "
            "account key JSON from Firebase console -> Project Settings -> "
            "Service accounts.",
            file=sys.stderr,
        )
        return 2

    firebase_admin.initialize_app()
    try:
        name = messaging.send(message)
    except messaging.UnregisteredError:
        print(
            "\nFCM rejected the token as unregistered: the app was deleted, "
            "reinstalled, or the token rotated. Get a fresh one from the device.",
            file=sys.stderr,
        )
        return 1
    except Exception as exc:  # noqa: BLE001 — a dev tool should print, not traceback
        print(f"\nsend failed: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 1

    print(f"\nsent: {name}")
    print("Nothing on the phone? The message reached FCM, so the remaining")
    print("suspects are the APNs key in Firebase and the device's own settings.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
