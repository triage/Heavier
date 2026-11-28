# Day Summary Card (PR 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a compact summary card above the exercise list in `LiftsOnDateView`. It shows a movement-type donut, counts, volume, the change against the last similar day, and new bests, all from data the app already stores.

**Architecture:** A `DaySummaryService` that can be tested on its own turns the day's `[Lift]`, plus history queries on an injected context, into a plain `DaySummary` value. A `DaySummaryCard` SwiftUI view renders that value with Swift Charts and sits as the first row of the existing `List`. Nothing calls the network.

**Tech Stack:** Swift, SwiftUI, Swift Charts (`SectorMark`), Core Data, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-11-27-day-summary-header-design.md` (the "PR 1" section). PR 2, muscles, is out of scope here.

## Global Constraints

- iOS deployment target is 18.0. Swift Charts is already linked (used in `Heavier/View/Screens/Exercise/ExerciseChartsView.swift`).
- No Core Data queries in View files. All data access goes through `DaySummaryService`.
- No magic numbers. Use a caseless `Constants` enum with doc comments inside the owning type.
- Weights are stored in kg. Display them with `Lift.localize(weight:)`, `Lift.weightsFormatter`, and `Settings.shared.units.label`. Never hard-code a unit.
- Every user-facing string goes through `String(localized:)` with entries in `Heavier/Extensions/Combine/Localizable.xcstrings`. Counts use plural variations. Percentages use `FormatStyle` (`.percent`), not interpolation of raw values.
- Every new `.swift` file is added to `Heavier.xcodeproj/project.pbxproj`. Sources go in the `Heavier` target and tests in `HeavierTests` (the `OverloadTests/` directory).
- Tests use Swift Testing with an in-memory store built from `sharedCoreDataTestModel` (see `OverloadTests/TodayWorkoutStatusServiceTests.swift:16`).
- Test command: `PATH="/usr/bin:/bin:/usr/sbin:/sbin" xcodebuild test -project Heavier.xcodeproj -scheme Heavier -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:HeavierTests/DaySummaryServiceTests 2>&1 | tail -60`. Keeping SwiftLint off `PATH` stops pre-existing lint failures from blocking the build. `AnalysisStatsServiceTests` and `TodayWorkoutStatusServiceTests` already fail at HEAD.
- Work happens on branch `day-summary-card`, cut from `main`. Nothing is pushed or opened as a PR without the user's go-ahead.

## Review Focus

1. **Lift whose `exercise` is nil** (an orphan left by a sync race): it's skipped by every count and never crashes. The test goes in Task 1.
2. **Every exercise without a movement type** (the backfill hasn't run yet, or failed): the donut is one gray "Other" slice, `primaryMovementType` is nil, and no comparison line appears. The test goes in Task 1, with the nil-primary case in Task 2.
3. **Lifts earlier on the same day don't count as "earlier"** for bests or the similar-day search. Only lifts before the start of the selected day count, so the second set of the day can't be a "best" against the first. The test goes in Task 3, and the same-day exclusion in Task 2.
4. **Previous similar day was all bodyweight** (zero volume): `volumeChangeVsLastSimilar` is nil and nothing divides by zero. The test goes in Task 2.
5. **A day whose lifts reach close to midnight:** grouping into days uses the injected `calendar`'s `startOfDay`, so a 23:50 lift belongs to that day. The test goes in Task 2 (a history lift at 23:50 the day before is found as that day).

---

### Task 1: `DaySummaryService`, with counts, volume, and movement types

**Files:**
- Create: `Heavier/View/Screens/LiftsOnDate/DaySummaryService.swift`
- Create: `OverloadTests/DaySummaryServiceTests.swift`
- Modify: `Heavier.xcodeproj/project.pbxproj` (add both files to their targets)

**Interfaces:**
- Produces:
  ```swift
  struct MovementTypeSlice: Equatable { let movementType: MovementType; let sets: Int }  // .unknown means "Other"
  struct DaySummary: Equatable {
      let exerciseCount: Int
      let setCount: Int
      let repCount: Int
      let volumeKg: Float
      let movementTypeSlices: [MovementTypeSlice]   // sets descending; ties in MovementType.allCases order; .unknown always last
      let primaryMovementType: MovementType?         // most sets, ignoring .unknown; nil if only .unknown
      let volumeChangeVsLastSimilar: Double?         // Task 2; 0.08 means +8%
      let newBestCount: Int                          // Task 3
  }
  final class DaySummaryService {
      init(context: NSManagedObjectContext, calendar: Calendar = .current)
      func summary(for lifts: [Lift], on day: Date) -> DaySummary?   // nil when no lift has an exercise
  }
  ```
  A slice for a movement type is the array the spec calls `movementTypeSets`. It's ordered so the chart and legend are stable.

- [ ] **Step 1: Create branch `day-summary-card` from `main`.**
- [ ] **Step 2: Write the failing tests** in `DaySummaryServiceTests`. Use helpers `createContext()`, `exercise(_ name:, movementType: MovementType?)`, and `lift(_ exercise:, sets:, reps:, weight:, at: Date)`. Tests:
  - `countsExercisesSetsRepsAndVolume`: squat (legs) 3×5 @100 and 2×5 @100, plus plank (core) 3×1 @0. Expect `exerciseCount == 2`, `setCount == 8`, `repCount == 28`, `volumeKg == 2500`.
  - `slicesBySetsWithPrimaryType`: same data. Expect `movementTypeSlices == [.init(movementType: .legs, sets: 5), .init(movementType: .core, sets: 3)]` and `primaryMovementType == .legs`.
  - `primaryTieBreaksByAllCasesOrder`: push 3 sets and pull 3 sets. Expect `primaryMovementType == .push` (the order is core, legs, push, pull).
  - `missingMovementTypeGroupsAsOther`: one exercise with nil `movementType` (4 sets) and one `.unknown` (1 set). Expect `movementTypeSlices == [.init(movementType: .unknown, sets: 5)]` and `primaryMovementType == nil`.
  - `otherSliceSortsLast`: legs 2 sets and nil-type 6 sets. Expect `.legs` first and `.unknown` last.
  - `skipsLiftsWithoutExercise`: one orphan lift plus one squat lift. Counts reflect only the squat. If the only lift is the orphan, `summary(...)` returns nil.
- [ ] **Step 3: Run the tests.** Expect a compile failure, because `DaySummaryService` is undefined.
- [ ] **Step 4: Implement** `summary(for:on:)` with these fields. For now, `volumeChangeVsLastSimilar` returns nil and `newBestCount` returns 0. Reuse `[Lift].reps` and `[Lift].volume` from `Lift+Volume.swift`.
- [ ] **Step 5: Run the tests.** Expect all Task 1 tests to pass.
- [ ] **Step 6: Commit** with "Add DaySummaryService counts and movement-type slices".

### Task 2: Volume change against the last similar day

**Files:**
- Modify: `Heavier/View/Screens/LiftsOnDate/DaySummaryService.swift`
- Test: `OverloadTests/DaySummaryServiceTests.swift`

**Interfaces:**
- Consumes: `DaySummaryService`, `DaySummary`, and the Task 1 primary-type rule (apply the same rule to each history day).
- Produces: `DaySummary.volumeChangeVsLastSimilar` filled in. `Constants.similarDayLookbackDays = 90`, documented as "how far back to look for a previous day of the same type; keeps the history fetch small".

- [ ] **Step 1: Write the failing tests:**
  - `comparesToMostRecentSameTypeDay`: today is legs at 1080 kg. Three days ago was push at 5000 kg. Seven days ago was legs at 1000 kg. Ten days ago was legs at 500 kg. Expect `volumeChangeVsLastSimilar` ≈ `0.08` (tolerance 0.0001).
  - `nilWhenNoEarlierSameTypeDay`: only push days in history. Expect nil.
  - `ignoresDaysBeyondLookback`: the only legs day in history is 91 days ago. Expect nil.
  - `ignoresSameDayLifts`: an earlier legs lift on the same day isn't treated as a previous day. Expect nil when it's the only other legs lift.
  - `nilWhenPreviousDayHasZeroVolume`: the previous legs day is all bodyweight. Expect nil.
  - `nilWhenTodayHasNoPrimaryType`: all of today's lifts are untyped. Expect nil.
  - `groupsLateNightLiftIntoItsDay`: the previous legs day is a single lift at 23:50 the day before. It's found, and the change is computed against it.
- [ ] **Step 2: Run the tests.** Expect the new tests to fail (the value is nil, or wrong).
- [ ] **Step 3: Implement.** Fetch lifts with `timestamp` in `[startOfDay(day) − 90 days, startOfDay(day))`, newest first, prefetching `exercise` (build it with `Lift.CoreData.Predicate.timestampRange` and `Lift.fetchRequest()`, as in `Lift+FetchRequest.swift`). Group them by `calendar.startOfDay`, walk the days newest first, and take the first day whose primary type matches. Return `(today − previous) / previous`, or nil if `previous == 0`.
- [ ] **Step 4: Run the tests.** Expect all `DaySummaryServiceTests` to pass.
- [ ] **Step 5: Commit** with "Compare day volume to the last day of the same type".

### Task 3: New bests

**Files:**
- Modify: `Heavier/View/Screens/LiftsOnDate/DaySummaryService.swift`
- Test: `OverloadTests/DaySummaryServiceTests.swift`

**Interfaces:**
- Consumes: `DaySummaryService`.
- Produces: `DaySummary.newBestCount` filled in.

- [ ] **Step 1: Write the failing tests:**
  - `countsExerciseThatBeatsPreviousMax`: the squat max before today is 100 and today's heaviest is 105. Bench max before today is 80 and today's heaviest is 80. Expect `newBestCount == 1`.
  - `firstTimeExerciseIsNotABest`: a deadlift with no earlier lifts. Expect 0.
  - `sameDayEarlierSetIsNotHistory`: today the squat has sets at 100 and then 110, with no earlier days. Expect 0.
  - `bodyweightIsIgnored`: a pull-up at weight 0 today with earlier pull-ups at 0. Expect 0.
- [ ] **Step 2: Run the tests.** Expect the new tests to fail.
- [ ] **Step 3: Implement.** For each distinct exercise in today's weighted lifts, fetch that exercise's lifts with `timestamp < startOfDay(day)`, sorted by `weight` descending, `fetchLimit = 1`. Count it when today's max is greater than that weight. There's no lookback limit here, because a best means best ever.
- [ ] **Step 4: Run the tests.** Expect all `DaySummaryServiceTests` to pass.
- [ ] **Step 5: Commit** with "Count new weight bests in the day summary".

### Task 4: `DaySummaryCard`, wired into `LiftsOnDateView`

**Files:**
- Create: `Heavier/View/Screens/LiftsOnDate/DaySummaryCard.swift`
- Modify: `Heavier/View/Screens/LiftsOnDate/LiftsOnDateView.swift` (body, around lines 83–92)
- Modify: `Heavier/Extensions/Combine/Localizable.xcstrings`
- Modify: `Heavier.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: `DaySummaryService(context:)`, `summary(for:on:) -> DaySummary?`, `MovementType.color`, and `MovementType.localizedDescription` (`MovementTypeSelector.swift:11`, which is nil for `.unknown`).
- Produces: `struct DaySummaryCard: View { let summary: DaySummary }`.

- [ ] **Step 1: Wire it in.** `LiftsOnDateView` gets `@Environment(\.managedObjectContext)` and a computed `summary` built from `DaySummaryService(context:).summary(for: lifts.lifts, on: daySelected.date)`. When it isn't nil, `DaySummaryCard(summary:)` is the first row of the `List`, before the `ForEach`, with the list separator hidden. Recomputing in `body` is intended: `LiftsObservable` is `@Observable` and reassigns `lifts` on every change, so the card follows edits made while you're on the screen. (QA found this is not so for in-place edits: neither the rows nor the card refresh until the day is reopened, as on `main`.)
- [ ] **Step 2: Build the card** to match mockup B.
  - Left is a `Chart` of `SectorMark(angle: .value("Sets", slice.sets), innerRadius: .ratio(Constants.donutInnerRatio), angularInset: Constants.donutSliceGap)`. It's colored with `slice.movementType.color`, or `Color.secondary.opacity(...)` from a constant for `.unknown`. The chart has a fixed `Constants.donutSize` frame.
  - The donut's center shows the localized name of `primaryMovementType`. When there's more than one non-Other slice, a second line reads "+ N more".
  - On the right, there are up to four lines, each hidden when empty:
    - "N exercises · N sets"
    - "N reps · <volume> <unit>", where volume is hidden if `volumeKg == 0`
    - change vs last `<type>` day: green with `arrow.up` when positive, secondary with `arrow.down` when negative, and hidden when nil
    - "N new bests" with SF Symbol `trophy`, hidden when 0
  - Use existing `Theme.Spacing` and `Theme.Font.Size` values and `.sfCompactDisplay` styling, as the rows do.
- [ ] **Step 3: Add the strings** to `Localizable.xcstrings` with plural variations: `"%lld exercises"`, `"%lld sets"`, `"%lld reps"`, `"%lld new bests"`, `"+ %lld more"`, `"%1$@ vs last %2$@ day"` (the percent from `change.formatted(.percent.precision(.fractionLength(0)).sign(strategy: .always()))`, then the type name), `"Other"`, and the accessibility label `"%1$@, %2$lld sets"` for each slice. Make the chart one accessibility element whose label joins the slice labels with `ListFormatter`.
- [ ] **Step 4: Add `#Preview` blocks.** One for a legs-plus-core day with a positive change and 2 bests. One for an all-bodyweight core day with no comparison.
- [ ] **Step 5: Build and look at it.** Run the app in the iPhone 17 simulator with SwiftLint off `PATH`, open a past day from the calendar that has lifts, and take a screenshot. Expect the card above the first exercise, a donut colored like the calendar day labels, and the exercise list still visible on the first screen. Also open a day with no lifts and expect no card.
- [ ] **Step 6: Run the full unit suite** with the Global Constraints command, minus the `-only-testing` class suffix. Expect no new failures beyond the two that already fail.
- [ ] **Step 7: Commit** with "Show a day summary card above the exercises".
