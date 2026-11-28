# Day summary header on LiftsOnDateView

## Intent

When someone opens a past day from the calendar (`LiftsOnDateView`), the screen today is only a list of exercises. They want to see, at a glance and before that list, what the workout was: which movement types it covered, how big it was, how it compares to the last similar session, and which muscles it hit or skipped. The muscle part points out weak areas, such as a leg day with nothing for the inner thighs.

## Goals

- A compact summary card at the top of `LiftsOnDateView`, above the exercise list (layout "Option B" from the mockups).
- A donut chart of movement types for the day.
- Counts: exercises, sets, reps, and volume in the user's unit.
- Volume compared with the last session of the same movement type.
- How many new bests were set that day.
- (PR 2) Chips for muscles hit, and chips for muscles that type of day usually covers but this one missed. A "Show details" row expands to a per-muscle set count.

## Non-goals

- No change to the exercise rows below the card, or to the AI workout summary sheet (the sparkles button).
- No session duration, intensity %, or "days since muscle last trained" in this work. They're good candidates for later.
- No body diagram or illustration of muscles. Chips only.

## Anti-goals

- The exercise list must stay easy to reach. The card should be about one screen-third tall when collapsed, not a dashboard you scroll past.
- Opening a day must never wait on the network. Everything on the card is computed from Core Data.
- No English word matching anywhere. Muscle tags come back from the LLM as fixed codes.

## Approaches considered

1. **LLM tags muscles on each exercise and stores them; one PR.** Fast and offline, but one large review mixing UI, migration, and backend.
2. **Same as 1, split into two PRs.** PR 1 is the card with existing data. PR 2 adds muscle tagging and the muscle chips. **Chosen**, because PR 1 is useful on its own and doesn't wait on backend work.
3. **Ask the LLM about the whole day when the screen opens.** No migration, but a network wait on every view, no offline support, a cost on every view, and results that can change between visits. Rejected.

## PR 1: summary card with existing data

### Service: `DaySummaryService`

Lives at `Heavier/View/Screens/LiftsOnDate/DaySummaryService.swift`. It takes `context`, `calendar`, and `dateProvider` per CLAUDE.md, and returns a plain `DaySummary` value:

- `exerciseCount`: distinct exercises among the day's lifts.
- `setCount`: sum of `Lift.sets`.
- `repCount`: existing `[Lift].reps` (sets × reps).
- `volumeKg`: existing `[Lift].volume`. It is stored in kg and shown through `Lift.localize(weight:)` and `Lift.weightsFormatter` with `Settings.shared.units.label`, like the rows already do. Bodyweight lifts add to sets and reps but not to volume. If the day is all bodyweight, the volume figure is hidden.
- `movementTypeSets: [MovementType: Int]`: sets per movement type. `.unknown` and exercises with no movement type yet are grouped as "Other" (gray). Sets, not exercise count, decide slice size.
- `primaryMovementType`: the type with the most sets, ignoring Other. Ties are broken by `MovementType.allCases` order.
- `volumeChangeVsLastSimilar: Double?`: fractional change against the most recent earlier day whose `primaryMovementType` matches. It's `nil` when there's no such day, when either day has zero volume, or when the day has no primary type.
- `newBestCount`: number of exercises where the day's heaviest weighted set beats the heaviest weight in any earlier lift of that exercise. Exercises with no earlier lifts don't count, since a first time isn't a best. Bodyweight lifts are ignored.

To find "the last similar day", the service fetches lifts before the selected day, newest first, and groups them by calendar day until it finds a match. It stops after a fixed lookback (a named constant, for example 90 days) so it stays cheap.

The view gets lifts from the existing `LiftsObservable`, so the card updates when lifts change. The service takes the day's `[Lift]` plus the context for history queries.

### View: `DaySummaryCard`

Lives at `Heavier/View/Screens/LiftsOnDate/DaySummaryCard.swift`. It's the first row of the existing `List` in `LiftsOnDateView`, which keeps one scroll view. The layout follows mockup B:

- Left: a Swift Charts `SectorMark` donut (iOS 18 target; Charts is already used in `ExerciseChartsView`). Slices are colored with `MovementType.color`. The center label is the localized name of `primaryMovementType`, with "+ N more" when other types appear.
- Right: lines for "N exercises · N sets", "N reps · volume unit", "±N% vs last <type> day" (green up, secondary color down), and "N new bests" with a trophy icon. A line is hidden when its value is missing or zero.
- It's hidden entirely when the day has no lifts.

All strings use `String(localized:)` with plural variations in `Localizable.xcstrings`. Movement type names need localized display strings if they don't have them. Percentages use a percent `NumberFormatter`. VoiceOver reads the donut as a summary, for example "Legs 14 sets, core 3 sets".

### Tests (`OverloadTests/DaySummaryServiceTests.swift`)

These use an in-memory store and cover: counts and volume, an all-bodyweight day, Other grouping, the primary type tie-break, a found or missing last similar day, the lookback cutoff, a new best versus a first-ever lift, and a best equal to the previous max, which doesn't count.

## PR 2: muscle tagging and chips

### Muscle codes

The codes are a fixed, language-neutral set, shared by the server (validation) and the app (a `Muscle` enum with localized names):

`chest, front_delts, side_delts, rear_delts, triceps, biceps, forearms, lats, upper_back, traps, lower_back, abs, obliques, quads, hamstrings, glutes, adductors, abductors, calves`

The app shows `adductors` as "Inner thighs" and `abductors` as "Outer hips" (localized).

### Backend: `exercise_resolve_muscles`

This is a new callable cloud function, modeled on `exercise_resolve_movement_type.py`. Input is `query` (the exercise name, any language) and `preferredLanguage`. It returns `{ "muscles": [code, ...] }` with the primary muscles only, one to four codes, and the server validates each code against the set. The prompt says input can be in any language, with examples in several languages and scripts. Integration tests include non-English names.

### Storage and backfill

- A new Core Data model version 12 adds an optional `Exercise.muscles: String` (comma-separated codes) with lightweight migration. `nil` means not tagged yet.
- `ExerciseDataBackfillActor` gets `backfillMusclesIfNecessary`, which mirrors the movement-type backfill. It's triggered from the same places: `LiftsObservable` on load, and when a lift is inserted.

### Weak areas

Each movement type has a list of muscles it usually covers:

- push: chest, front_delts, side_delts, triceps
- pull: lats, upper_back, rear_delts, biceps
- legs: quads, hamstrings, glutes, adductors, abductors, calves
- core: abs, obliques, lower_back

The missed muscles for a day are the listed muscles for every movement type trained that day, minus the muscles that day's exercises hit. `DaySummaryService` adds `muscleSets: [Muscle: Int]` (an exercise's sets count toward each of its muscles) and `missedMuscles: [Muscle]`.

### UI

A second card sits under the first, as in mockup B. Hit chips are green and missed chips are amber with an open circle. "Show details" expands to per-muscle bars with set counts. While some of the day's exercises are still untagged, the card shows the muscles known so far and leaves out the missed chips, so it never claims a gap that's only missing data.

## Left to the builder

- Whether the backend uses Jev or Claude, following `feature_flags.use_jev`, as the movement-type function does.
- The exact lookback constant, and spacing and type sizes, using the existing `Theme` values.
- Whether "Other" appears in the donut legend or only as a gray slice.
