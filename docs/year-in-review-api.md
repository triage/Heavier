# Year in Review — client integration guide

Backend contract for the Spotify-Wrapped-style "Year in Review". It reuses the
history analysis's job design (`docs/history-analysis-api.md`): the client
submits, a Firestore-triggered worker builds the review, and the client watches
the job document. Read that guide first; this one only covers what differs.

## What the server does, and what the model does

| Figure | Source |
|---|---|
| Training days, average days/week, exercise count, total sets/reps/volume | `year_review_stats.py` — exact SQL |
| Favorite exercises (most days, then most sets) | `year_review_stats.py` |
| Most improved (estimated-1RM gain, first two sessions vs last two) | `year_review_stats.py` |
| Busiest month, longest streak of consecutive training weeks | `year_review_stats.py` |
| **Muscle group** of each exercise (names may be in any language) | a Sonnet call, weighted by sets in code |
| **Persona** title + description, in the user's language | a second Sonnet call, given only computed facts |

The model never produces a number. The two calls are separate: the persona is
written after the breakdown is computed, from the favorites, the top muscle
groups, most improved and consistency only, so it can't build a theme on
exercises the lifter barely did. Each call can fail on its own:

- `muscleGroups` is `null` when classification fails, or when it leaves less
  than half the year's sets classified (rather than showing mostly "other");
- `persona` is `null` when the persona call fails.

The client skips whichever slide has no data.

## Eligibility

At least **10 distinct training days** in the reviewed calendar year
(`MIN_TRAINING_DAYS`). Below that the submit is refused with
`failed-precondition`. The client checks the same threshold before showing the
entry point.

## Submit

Callable: **`year_review_submit`**

```swift
try await Functions.functions()
    .httpsCallable("year_review_submit")
    .call([
        "jobId": jobId,          // UUID you minted and persisted FIRST
        "year": 2026,            // Int
        "through": "2026-11-25", // last day covered: min(today, 31 Dec), local day
        "history": base64Gzip,   // same shape as the analysis, WEIGHTS IN KILOGRAMS
        "language": "de-DE"      // Locale.preferredLanguages.first
    ])
```

- Send only lifts dated 1 January – `through`. The server narrows again anyway.
- Weights are **kilograms**, the unit Core Data stores. The review's
  `totalVolume` and e1RM figures come back in kilograms (`units: "kg"`); convert
  to the user's unit setting for display.
- Response: `{jobId, status, cached}`. `cached: true` means an identical year
  (same lifts, `through`, and `language`) was already reviewed — listen to the
  **returned** id.
- Rate limit: 5 per day, 15 per week (`resource-exhausted`).

## Observe

`users/{uid}/yearReviews/{jobId}` — same `status` lifecycle as analyses
(`queued` → `running` → `complete` | `failed`). There is no `progress` array:
a run takes 10–30 seconds. Documents and payloads expire after 30 days (TTL on
`expiresAt`).

## Push when it's ready

Same mechanism as the analysis (`docs/history-analysis-api.md`), so a user can
close the app while the review builds:

1. Once notification permission is granted, register the FCM token against the
   job with **`push_token_register`**, passing `kind: "yearReview"`:
   `{jobId, token, kind: "yearReview"}`. Without `kind` the token is looked up
   among analyses, which is what older clients send.
2. When the review completes, `year_review_worker` sends the push to that token.
   A failed review sends nothing; the app shows the failure when it is opened.

The payload:

| Field | Value |
|---|---|
| `aps.alert.title-loc-key` | `yearReview.push.title` |
| `aps.alert.loc-key` | `yearReview.push.body` |
| `aps.category` | `YEAR_REVIEW_COMPLETE` |
| `data.type` | `year_review_complete` |
| `data.jobId` | the job id |
| `data.year` | the reviewed year, as a string |

The two loc keys must exist in the app's string catalog. A token registered after
the job has already finished gets no push. That's harmless: the app is open, and
it is watching the job.

## The `review` object

```jsonc
{
  "schemaVersion": 1,          // client refuses versions it doesn't know
  "year": 2026,
  "through": "2026-11-25",
  "units": "kg",
  "trainingDays": 142,
  "firstDay": "2026-01-03",
  "lastDay": "2026-11-24",
  "averageDaysPerWeek": 3.1,   // from first training day to `through`
  "exerciseCount": 37,
  "totalSets": 2410,
  "totalReps": 19876,
  "totalVolume": 512340.5,     // kg; bodyweight sets contribute none
  "favoriteExercises": [       // up to 3
    { "exerciseId": "ex-<uuid>", "name": "Back Squat", "days": 61, "sets": 310 }
  ],
  "mostImproved": [            // up to 3; may be empty
    { "exerciseId": "ex-<uuid>", "name": "Deadlift",
      "startEstimatedOneRepMax": 140.0, "endEstimatedOneRepMax": 175.0,
      "fractionGained": 0.25 }
  ],
  "busiestMonth": { "month": 3, "days": 18 },   // 1-12
  "longestWeekStreak": 14,
  "muscleGroups": [            // null if classification failed or covered < half the sets
    { "muscleGroup": "legs", "sets": 820, "fraction": 0.34 }
  ],
  "persona": {                 // null if the persona call failed
    "title": "Der Kniebeugen-Kaiser",
    "description": "…"
  }
}
```

`muscleGroup` is one of `chest`, `back`, `shoulders`, `arms`, `legs`, `core`,
`full_body`, `other` — fixed codes the client localizes.

`exerciseId` is the payload's own id (`ex-<Core Data UUID>`), so the client can
show the exercise's current name rather than the one at review time.
