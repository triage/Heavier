# Push notification when a history analysis completes — design

**Date:** 2026-08-23
**Status:** approved, ready for implementation planning

## Problem

The whole-history analysis runs for one to three minutes on the server. The
client submits a job and observes a Firestore document; the app can be
backgrounded or killed while the worker finishes. Today, a user who leaves the
app during a run has no way to learn the report is ready — they have to guess
when to come back and look.

A push notification when the job reaches `complete` closes that loop. It is the
only channel that reaches a suspended app, and it is the natural payoff for a
job the user explicitly started.

## Decisions

| Decision | Choice | Why |
|---|---|---|
| Transport | FCM via `FirebaseMessaging` | `firebase_admin` is already the backend's SDK, so sending is `messaging.send()`. Firebase holds the APNs auth key, so no ES256 JWT signing, no `.p8` secret in the functions, no sandbox/production environment branching. |
| Permission prompt | System prompt fires immediately on tapping "Generate detailed analysis" | Best-timed ask available: the user has just started something that takes minutes. Runs parallel to the submit so neither blocks the other. |
| Relationship to `isOptedIn` | Independent | The push is transactional — the user asked for this specific job. It is gated by system authorization alone. |
| Token scope | Stored on the job document | Inherits the job's 30-day `expiresAt` retention and dies with it. No standing device-token registry to secure. |
| Tap action | Deep-links to the Analysis tab showing that report | Mirrors the existing `workout_summary` deep-link pattern. |
| Failed jobs | No push | Failures already surface in-app through `AnalysisEmptyView(errorMessage:)`. Out of scope by explicit decision. |

### Consequence to be aware of

`NotificationManager.isOptedIn` currently means "the user wants the workout
summary notification," and `requestPermission()` sets it to `true` on grant.
After this change, granting permission from the analysis screen must **not**
enroll the user in workout summaries, and a user who has opted out of workout
summaries **will** still receive an analysis-complete push. The Settings toggle
therefore no longer means "no notifications from Heavier." A second toggle
would be the fix if that becomes undesirable; it is deliberately not in scope
here.

## Prerequisites (manual, outside the repo)

1. Create an APNs Auth Key (`.p8`) at developer.apple.com → Keys; note the Key
   ID and Team ID.
2. Enable the Push Notifications capability on the App ID at
   developer.apple.com → Identifiers.
3. Upload the `.p8` with its Key ID and Team ID to Firebase console → Project
   Settings → Cloud Messaging.

None of these can be done from the repo. Implementation can proceed without
them; delivery cannot be verified until they are done.

## iOS

### Project configuration

- `Heavier/Resources/Heavier.entitlements`: add `aps-environment`.
- `Heavier.xcodeproj/project.pbxproj`: add the Push Notifications capability to
  the `Heavier` target and the `FirebaseMessaging` SPM product (the
  `firebase-ios-sdk` package is already resolved; this is one more product, not
  a new dependency).
- No Background Modes. This is a plain alert push, not a silent one.

### New: `Heavier/Services/PushTokenService.swift`

Protocol-fronted so it is testable without Firebase:

```swift
protocol PushTokenRegistering {
    func registerIfAuthorized(jobId: String) async
}
```

The concrete implementation:

1. Returns immediately unless `UNUserNotificationCenter` reports `.authorized`.
2. Calls `UIApplication.shared.registerForRemoteNotifications()`.
3. Fetches the FCM token via `Messaging.messaging().token()`.
4. Calls the `push_token_register` callable with `{jobId, token}`.

Every failure is logged and swallowed. A token that fails to register costs the
user nothing they were promised — the in-app progress view is unaffected.

Constants (function name, retry count) live in a caseless `Constants` enum per
the project convention.

### `Heavier/Services/NotificationManager.swift`

- `requestPermission(optIn: Bool = true)`. Existing Settings and workout-summary
  callers keep today's behaviour. The analysis path passes `optIn: false`, so
  authorization is requested without enrolling the user in workout summaries.
- On a granted request, also call `registerForRemoteNotifications()`.
- Add an `ANALYSIS_COMPLETE` notification category alongside `WORKOUT_SUMMARY`.
- `NotificationManaging` and `MockNotificationManager` updated to match.

### `Heavier/AppDelegate.swift`

- Conform to `MessagingDelegate`; set `Messaging.messaging().delegate = self`.
- Implement `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`
  → `Messaging.messaging().apnsToken = deviceToken`.
- Implement `application(_:didFailToRegisterForRemoteNotificationsWithError:)`
  → log only.
- In `userNotificationCenter(_:didReceive:)`, a payload with
  `type == "analysis_complete"` sets `NotificationCoordinator.shared.pendingAnalysisJobId`
  from the payload's `jobId`.
- `NotificationCoordinator` gains `@Published var pendingAnalysisJobId: String?`.

### `Heavier/View/Screens/Analysis/HistoryAnalysisService.swift`

The submit call can return a **different** job id than the one minted locally
(`cached: true` hands back an earlier job's id). The token must be registered
against the *effective* id, which only the service knows.

- Inject `PushTokenRegistering` through the initializer, defaulting to the
  concrete service.
- Add `func enablePushNotification()`: sets a `pushRequested` flag. If a job is
  already being observed, it registers straight away; otherwise `observe(jobId:)`
  registers when it starts.

This makes the ordering deterministic without polling: the permission dialog and
the submit race freely, and whichever finishes second triggers the registration.

### `Heavier/View/Screens/Analysis/AnalysisView.swift`

`beginGenerating()` becomes:

```swift
Task { await service.generate() }
Task {
    await NotificationManager.shared.requestPermission(optIn: false)
    await NotificationManager.shared.refreshAuthorizationStatus()
    if NotificationManager.shared.authorizationStatus == .authorized {
        service.enablePushNotification()
    }
}
```

Checking the status rather than the `requestPermission` return value covers the
user who granted permission on a previous run, where no prompt appears at all.

The haptic stays where it is, in `AnalysisEmptyView`'s button action, firing
before `onGenerate()`.

### `Heavier/View/RootView.swift`

Observe `NotificationCoordinator.shared.pendingAnalysisJobId`; when it becomes
non-nil, select the Analysis tab and hand the id to the service to observe, then
clear it. Mirrors the existing `showWorkoutSummary` handling.

### Localization

The alert text is **not** composed on the server. The APNs payload carries
`title-loc-key` and `loc-key` referencing entries added to
`Heavier/Extensions/Combine/Localizable.xcstrings`, so the alert renders in the
device's language with no server-side translation table.

## Backend

### New: `API/functions/push_token_register.py`

A callable, registered in `main.py`.

Request: `{jobId, token}` — response: `{ok: true}`.

- Requires auth (`UNAUTHENTICATED` otherwise).
- Validates the job id with the existing `validate_job_id`; it becomes a
  Firestore path segment and carries the same injection surface as in submit.
- Validates the token: a non-empty string within a sane length and character
  bound.
- Writes `pushToken`, `pushPlatform: "ios"`, and `pushTokenAt` onto
  `users/{uid}/analyses/{jobId}`, and only if that document already exists —
  this endpoint registers a token for a job, it does not create jobs.
- `enforce_app_check=False`, consistent with `history_analysis_submit` and its
  standing note.

Validation lives in pure functions so it is testable without Firebase, matching
the split in `history_analysis_jobs.py`.

### New: `API/functions/history_analysis_push.py`

- `build_message(token, job_id, language)` — pure; returns the
  `messaging.Message` with:
  - `data: {"type": "analysis_complete", "jobId": job_id}`
  - an `APNSConfig` whose alert uses `title-loc-key` / `loc-key`
  - `sound: "default"`, and the `ANALYSIS_COMPLETE` category
- `send_completion_push(job_ref, job)` — reads the token off the job document,
  sends, and on `UnregisteredError` clears the stored token. Returns quietly if
  no token was registered.

### `API/functions/history_analysis_worker.py`

One call after the `STATUS_COMPLETE` update, wrapped in `try/except` and logged
on failure — the same posture as `_delete_payload` and `_ProgressWriter`. A push
failure must never touch a report that has already been paid for and stored.

The worker re-reads the job document for the token rather than trusting the
creation-event snapshot, because the token is written *after* the job document
is created.

### `API/firestore.rules`

Unchanged. The client never reads or writes the token field directly; it goes
through the callable, and the deny-all write rule already covers it.

## Testing

**Swift** (`OverloadTests/`, Swift Testing):

- `PushTokenServiceTests` — unauthorized ⇒ no token fetch and no call;
  authorized ⇒ callable invoked with the expected `{jobId, token}`; a failing
  callable is swallowed rather than thrown.
- `HistoryAnalysisServiceTests` — extend with a mock `PushTokenRegistering`:
  `enablePushNotification()` before observation registers when observation
  starts; after observation registers immediately; registration uses the
  effective (cached-substituted) job id, not the locally minted one.

**Python** (`API/functions/tests/`):

- `test_push_token_register.py` — job id and token validation, including the
  rejection cases and the missing-document case.
- `test_history_analysis_push.py` — message construction (data keys, loc-keys,
  category) and the unregistered-token pruning path.

Both are pure-function tests with no Firebase, matching the existing suites.

**Manual, on a physical device** — the simulator cannot obtain an APNs token, so
end-to-end delivery is only verifiable on hardware, and only after the APNs key
is uploaded to Firebase.

## Documentation

`docs/history-analysis-api.md` gains a section for `push_token_register`: when
to call it, the request and response shape, the errors, and the note that the
token is stored on the job and expires with it.
