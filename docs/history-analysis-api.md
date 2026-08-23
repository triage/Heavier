# History Analysis — client integration guide

Backend contract for the whole-history analysis feature. Everything described
here is implemented and on `claude/ondevice-llm-analysis-feasibility-edlt4r`;
the iOS side is not built yet, and this is what it needs to build against.

## The shape, and why it isn't a normal request

The analysis runs an agent loop for **one to three minutes**. iOS suspends a
backgrounded app after roughly thirty seconds, and a `URLSession` request dies
with it.

So this is a **job**, not a request. The client submits and then *observes*; it
never waits on a response.

```
iOS  mints jobId (UUID), persists it locally, THEN submits
      │
      ├── history_analysis_submit  (callable)  ──▶ writes job doc, returns immediately
      │                                            (~1s)
      │                                              │ creation triggers
      │                                              ▼
      │                                       history_analysis_worker
      │                                       runs the agent, 1–3 min,
      │                                       writes progress then the report
      │                                              │
      └── addSnapshotListener on the job doc ◀───────┘
```

The client can be backgrounded, killed, offline, or reinstalled mid-run. The
worker has no connection to the phone and finishes regardless. **The job design
is not protecting the computation — it is protecting the result.**

---

## 1. Prerequisites

| Requirement | Notes |
|---|---|
| `FirebaseFirestore` | New product on the target. Same SPM package, and leveldb is already resolved. |
| `FirebaseAuth` | Same. |
| Anonymous auth | `Auth.auth().signInAnonymously()`. The uid owns the job and gates the security rule. Per-install; lost on reinstall, which is acceptable. |

Both are *products* to add to the existing `firebase-ios-sdk` dependency, not
new packages.

---

## 2. Submit

Callable: **`history_analysis_submit`**

```swift
let result = try await Functions.functions()
    .httpsCallable("history_analysis_submit")
    .call([
        "jobId": jobId,        // UUID string you minted and persisted FIRST
        "history": base64Gzip, // base64(gzip(json)) — shape in §5
        "language": "en",      // optional, Locale.preferredLanguages.first
        "notes": "...",        // optional, ≤200 chars, same as WorkoutTrends
        "lastReportDate": "2026-08-08" // optional, date of this user's most recent
                                        // finished report — omit for a first report
    ])
```

Response:

```json
{ "jobId": "3f2504e0-...", "status": "queued", "cached": false }
```

`cached: true` means an identical history, in the same `language`, was already
analysed and you were handed that earlier job's id — attach your listener to
the **returned** `jobId`,
not the one you sent.

### Mint the job id before the network call

This ordering is the whole trick, not a style preference:

```swift
let jobId = UUID().uuidString.lowercased()
UserDefaults.standard.set(jobId, forKey: "historyAnalysis.inFlightJobId")  // FIRST
_ = try await submit(jobId: jobId, ...)                                    // then
```

If the app is backgrounded or the network drops after the server created the job
but before the response arrives, you **already know where to listen**. Attach the
listener and carry on. Re-submitting the same id is free — it returns the
existing job rather than queueing a second one.

With a server-generated id, that same failure orphans a running job you can never
find, and the user pays for a report they never see.

### Errors

| Code | Meaning | Suggested handling |
|---|---|---|
| `UNAUTHENTICATED` | No auth | Sign in anonymously and retry |
| `INVALID_ARGUMENT` | Bad `jobId` or unreadable `history` | Bug — log it |
| `FAILED_PRECONDITION` | Not enough history | Show the message; it names the shortfall |
| `OUT_OF_RANGE` | Compressed history over 900 KB | Very long histories only; surface the message |
| `RESOURCE_EXHAUSTED` | Rate limit (1/day, 3/week) | Show the message; disable the button |

`FAILED_PRECONDITION` is expected, not exceptional — a new user will hit it. The
gate is **20 training days and an 8-week span**, checked before any model runs,
so a refusal costs nothing. Worth reflecting in the UI as
"keep logging — this unlocks at 20 sessions" rather than an error.

---

## 3. Observe

```
users/{uid}/analyses/{jobId}
```

```swift
listener = Firestore.firestore()
    .collection("users").document(uid)
    .collection("analyses").document(jobId)
    .addSnapshotListener { snapshot, error in ... }
```

Never poll. Firestore's local persistence is on by default, and the listener
tears its stream down on background and re-establishes on foreground, delivering
whatever changed meanwhile. **That reconnect-and-catch-up is SDK behaviour, not
something to hand-roll** — backgrounding for two minutes and returning simply
shows the finished report.

### Job document

| Field | Type | Notes |
|---|---|---|
| `status` | string | `queued` → `running` → `complete` \| `failed` |
| `progress` | [string] | Tool names as they run, e.g. `["detect_plateaus", "run_query"]`. Coalesced; treat as a growing set, not a precise sequence. |
| `report` | string? | Markdown. Populated only on `complete`. |
| `error` | string? | User-facing text. Populated only on `failed`. |
| `usage` | map? | `inputTokens`, `outputTokens`, `costUsd`, `toolCalls`. Diagnostics. |
| `createdAt` / `startedAt` / `finishedAt` | timestamp? | `startedAt` is set when the worker claims the job |
| `expiresAt` | timestamp | TTL; the document self-deletes after 30 days |
| `historyFingerprint` | string | Internal dedup key |
| `attempt` | int | Worker claim count; >1 means a redelivery |
| `model`, `language`, `notes` | string | As submitted |
| `lastReportDate` | string? | As submitted; steers the model toward what changed since that date |

`complete` and `failed` are the only terminal states. **Clear the persisted
in-flight job id once one is reached**, or the next launch re-attaches to a
finished job.

### Rendering the report

Markdown, restricted by the system prompt to headings (`##`), `**bold**`, and
bullet lists — no tables, no HTML, no code blocks. `MarkdownUI` is already a
dependency and already used by `WorkoutTrendsView`.

### Progress UI

`progress` entries are tool names. Map them to something a lifter understands:

| Tool | Suggested copy |
|---|---|
| `run_query` | "Reading your history" |
| `exercise_progression` | "Checking individual lifts" |
| `movement_type_frequency` | "Looking at your split" |
| `detect_plateaus` | "Finding plateaus" |

A run makes 10–20 calls, so expect repeats.

---

## 4. Failure and retry

Three ways a run ends badly, and the client must handle all three:

1. **`status: failed`.** Show `error` and offer Retry.
2. **Stuck at `running`.** The worker can be killed without ever running its
   own error path (OOM, instance eviction). There is no server-side watchdog,
   so the client owns this: if `startedAt` is more than **~10 minutes** old and
   the status is still `running`, treat it as failed and offer Retry.
3. **The submit call itself failed.** Attach the listener anyway — the job may
   exist. If nothing appears within a few seconds, re-submit the same id.

> **Retry must mint a NEW `jobId`.** Re-submitting a failed job's id returns
> that same failed job forever, because the server treats a matching id as the
> already-created job. This is the one place where reusing the id is wrong.

---

## 5. The history payload

`base64(gzip(utf8(json)))` of:

```json
{
  "units": "lb",
  "timezone": "America/New_York",
  "exercises": [
    { "id": "ex-1", "name": "Incline Bench Press", "movementType": "push" }
  ],
  "lifts": [
    { "id": "uuid", "exerciseId": "ex-1", "day": "2025-06-15",
      "ts": "2025-06-15T18:30:00Z", "sets": 3, "reps": 8,
      "weight": 165.0, "notes": null }
  ]
}
```

Four things the export must get right. Each one silently corrupts every
conclusion in the report rather than failing visibly:

- **`weight` is in the user's *display* units.** Core Data stores kilograms
  canonically (`Lift+Weight.swift` normalizes on write). Convert with
  `weightLocalized` and set `units` to match.
- **One lift row is a *set-group*, not a set.** `3 × 10 @ 135` is one row with
  `sets: 3, reps: 10`. The backend computes volume as `sets * reps * weight`.
- **`weight: 0` means bodyweight**, and is treated as such — not as zero load.
- **`day` is the local-calendar day**, `yyyy-MM-dd`. It drives every
  sessions-per-week figure. Note the existing inconsistency in the codebase:
  `WorkoutTrendsService`'s formatter is local-time while `TrainingSplit.swift`
  pins UTC. **Use local, and don't inherit the split.**

`movementType` is `push` | `pull` | `legs` | `core` | `null`. Null is fine — the
backend buckets it as `unknown`, reports the coverage, and makes the model
caveat or omit movement-type conclusions when too much is unclassified.

Include **only exercises that have lifts**. The app seeds 795 defaults; sending
all of them bloats the payload and misrepresents a catalogue as training history.

### Building it

Export on a background context. Set `fetchBatchSize` and
`relationshipKeyPathsForPrefetching = ["exercise"]` — thousands of rows will
otherwise fault one at a time.

Gzip via `(data as NSData).compressed(using: .zlib)`. A three-year history is
~900 KB of JSON and **~90 KB gzipped**; the hard limit is 900 KB compressed.

Wrap the upload in `beginBackgroundTask` so it survives a backgrounding
mid-submit.

### Reference implementation

`API/functions/devtools/coredata_export.py` produces exactly this payload by
reading the Core Data store directly, and has been validated against a real
three-year history. When in doubt about a field, that script is the source of
truth — and running it gives you a real `history.json` to compare your Swift
output against.

---

## 6. Deploying

```bash
cd API
firebase deploy --only functions:history_analysis_submit,functions:history_analysis_worker
firebase deploy --only firestore:rules,firestore:indexes
```

Then **enable the TTL policy** on `analyses.expiresAt` in the Firestore console.
`firestore.indexes.json` declares it, but TTL must be switched on for the field;
without it, reports are retained indefinitely, which is not the intent.

Requires `ANTHROPIC_API_KEY` in Secret Manager (already configured for the
existing functions).

---

## 7. Security — read before shipping publicly

**App Check is not enforced yet.** `history_analysis_submit` sets
`enforce_app_check=False`, because enabling it before a client implements App
Check would reject every request.

This matters more here than for the existing endpoints. They are cheap and
short; this one runs a multi-minute agent loop costing roughly **$0.23 a call**.
What currently stands between it and abuse:

- an authenticated uid is required — but anonymous uids are free to mint
- 1 analysis/day and 3/week **per uid**
- `max_instances = 5` on the worker, capping concurrent spend
- `UsageLimits(cost_limit=0.75)` inside each run

That is a bounded per-uid cost, not a bounded total. **Turn on App Check before
this is publicly available** — flip `enforce_app_check=True` in
`history_analysis_submit.py` once the iOS client attests.

Two related gaps, pre-existing but made more conspicuous by this feature: the
published privacy policy still says *"We don't ask for or store any personal
information"*, which server-side report retention makes further from true, and
there is no `PrivacyInfo.xcprivacy` manifest in the repo.

---

## 8. Testing without the app

```bash
# One-off: pull your own history off a device
python API/functions/devtools/coredata_export.py ~/Downloads/Heavier.xcappdata -o history.json

# Free — digest and prompt, no API call
python API/functions/devtools/run_analysis.py history.json --dry-run

# The real thing, ~$0.23
ANTHROPIC_API_KEY=sk-... python API/functions/devtools/run_analysis.py history.json --save report.md
```

This runs the same engine the worker runs, so a report produced here is what the
pipeline will produce. Useful for judging prompt changes without deploying, and
for generating a realistic `report` string to build the UI against.
