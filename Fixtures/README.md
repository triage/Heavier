# Fixtures

## `exercise_goal_scenarios.json`

A corpus of lift histories used to compare the two recommenders behind
`RecommendedLiftService`:

- `.cloud` — the `exercise_goal` cloud function (Claude, in `API/functions`)
- `.onDevice` — Apple's on-device foundation model

Both are reached through the same entry point, so one Swift test asks each of
them the same questions and prints the answers side by side:

```swift
let cloud    = try await RecommendedLiftService.request(.cloud,    exerciseName: …, lifts: …)
let onDevice = try await RecommendedLiftService.request(.onDevice, exerciseName: …, lifts: …)
```

The file is a build resource of the `HeavierTests` target and is decoded by
`OverloadTests/ScenarioCorpus.swift`.

### Shape

```jsonc
{
  "version": 1,
  "scenarios": [
    {
      "id": "hypertrophy-completed-clean",
      "exercise": "Bench Press",
      "goal": "hypertrophy",                 // hypertrophy | strength | endurance
      "units": "lb",                         // lb | kg
      "intent": "why this scenario exists",  // printed on failure
      "lifts": [                             // newest session first
        {
          "date": "2025-12-10",
          "total_sets": 3,                   // must equal the sum of entry sets
          "lifts": [                         // heaviest entry first
            { "weight": 135, "reps": 10, "sets": 3 }
          ]
        }
      ],
      "expect": {                            // every key optional
        "reps":   { "min": 6,   "max": 15 },
        "sets":   { "min": 3,   "max": 5  },
        "weight": { "min": 135, "max": 155 },
        "change_in": ["maintain", "weight_increase"]
      }
    }
  ]
}
```

`lifts` is exactly the payload the app sends to `exercise_goal` — the same
structure `RecommendedLiftService.payload(from:)` produces — so the corpus can
go to the cloud verbatim and be decoded into `RecommendedLiftHistoryDay` values
for the on-device prompt. `scenarioHistoryRoundTripsThroughTheCloudPayload`
pins that both ways.

Weights are in the scenario's display units, already localized.

Bounds should be generous. They are there to catch an answer that is *wrong*
(a warmup weight, eight sets, a deload mid-progression), not to pin a specific
number. Both recommenders are allowed to disagree inside the bounds — that
disagreement is what the comparison table reports rather than fails on.

### Running the comparison

The comparison makes real network and model calls, so it is opt-in:

```sh
RUN_RECOMMENDATION_COMPARISON=1 xcodebuild test -scheme Heavier \
    -only-testing:HeavierTests/RecommendedLiftSourceTests
```

It prints a table per scenario plus agreement rates on weight, reps, sets, and
the change label. Each source's answers are asserted against the scenario
bounds; divergence between the two is reported, not failed.

On a machine without Apple Intelligence the run falls back to cloud-only and
says so, rather than failing. Every other test in
`RecommendedLiftSourceTests` — corpus structure, payload round-trip, the
expectation checks, request routing through a stub generator — runs on any
machine, offline, with no opt-in.

### Adding a scenario

1. Add the entry here, keeping sessions newest-first and entries heaviest-first.
2. Run `RecommendedLiftSourceTests` without the opt-in. The structural tests
   will tell you if `total_sets`, ordering, or the bounds are off.
3. Bump `version` when you change or remove an existing scenario, so a stale
   comparison is recognisable.

### Known asymmetry

The cloud function is never told the user's units — `exercise_goal` receives
only `lifts`, `goal`, and `preferredLanguage`. The on-device prompt does state
them, and the on-device guardrails round to the matching plate increment. The
`metric-squat` scenario exists to keep that difference visible in the
comparison table.
