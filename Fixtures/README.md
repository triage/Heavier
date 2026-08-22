# Fixtures

## `exercise_goal_scenarios.json`

A shared corpus of lift histories used to compare the two recommenders behind
`RecommendedLiftService`:

- the `exercise_goal` cloud function (Claude, via `API/functions`), and
- Apple's on-device foundation model (`OnDeviceRecommendedLiftGenerator`).

Both read this file, both are graded by the same bounds, and both write reports
in the same shape so the answers can be diffed directly.

### Shape

```jsonc
{
  "version": 1,
  "scenarios": [
    {
      "id": "hypertrophy-completed-clean",   // stable; report rows join on this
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
structure `RecommendedLiftService.payload(from:)` produces. Weights are in the
scenario's display units, already localized.

Bounds should be generous. They are there to catch an answer that is *wrong*
(a warmup weight, eight sets, a deload mid-progression), not to pin a specific
number. Both models are allowed to disagree inside the bounds — that
disagreement is what the comparison report is for.

`API/functions/tests/test_exercise_goal_scenarios.py` enforces the structural
rules above and runs without an API key, so a malformed scenario fails in
seconds rather than halfway through a paid run.

### Running the comparison

Cloud half, from `API/functions`:

```sh
ANTHROPIC_API_KEY=sk-... EXERCISE_GOAL_REPORT=/tmp/cloud.json \
    pytest -m integration tests/test_exercise_goal_integration.py
```

On-device half, from the repo root, on a device or simulator with Apple
Intelligence enabled:

```sh
RUN_ONDEVICE_INTEGRATION=1 EXERCISE_GOAL_REPORT=/tmp/on-device.json \
    xcodebuild test -scheme Heavier \
    -only-testing:HeavierTests/OnDeviceRecommendedLiftIntegrationTests
```

Then diff them:

```sh
python scripts/compare_recommended_lift.py /tmp/cloud.json /tmp/on-device.json
```

Add `--max-weight-drift 10` to make the script exit non-zero when the two
models land more than 10 units apart on any scenario.

### Adding a scenario

1. Add the entry here, keeping sessions newest-first and entries heaviest-first.
2. Run `pytest tests/test_exercise_goal_scenarios.py` from `API/functions` —
   it will tell you if `total_sets`, ordering, or the bounds are off.
3. Bump `version` if you change or remove an existing scenario. The comparison
   script refuses to diff reports from different corpus versions, which stops
   you from reading a stale on-device run against a fresh cloud one.

Keep `scenario_corpus.check_expectations` (Python) and
`ScenarioExpectation.violations(for:)` (Swift) in step. They produce identical
violation strings on purpose; if they drift, the two reports stop being
comparable.
