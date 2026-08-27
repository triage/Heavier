//
//  LiftInputHeuristicsTests.swift
//  HeavierTests
//

import Testing
@testable import Heavier

struct LiftInputHeuristicsTests {

    @Test func splitsExerciseRepsAndWeight() {
        let parsed = LiftInputHeuristics.parse("Close grip cable Row 12 reps at 143 pounds")

        #expect(parsed.name == "Close grip cable Row")
        #expect(parsed.reps == 12)
        #expect(parsed.weight == 143)
        #expect(parsed.sets == nil)
    }

    @Test func parsesSetsOfRepsForm() {
        let parsed = LiftInputHeuristics.parse("3 sets of 10 bench press at 225 lbs")

        #expect(parsed.name == "bench press")
        #expect(parsed.sets == 3)
        #expect(parsed.reps == 10)
        #expect(parsed.weight == 225)
    }

    @Test func parsesExplicitRepWordAfterSets() {
        let parsed = LiftInputHeuristics.parse("deadlift 1 set of 10 reps at 225 pounds")

        #expect(parsed.name == "deadlift")
        #expect(parsed.sets == 1)
        #expect(parsed.reps == 10)
        #expect(parsed.weight == 225)
    }

    @Test func keepsNumbersThatBelongToTheExerciseName() {
        let parsed = LiftInputHeuristics.parse("45 degree back extension for 12 reps")

        #expect(parsed.name == "45 degree back extension")
        #expect(parsed.reps == 12)
    }

    @Test func dropsATrailingNumberWithNoUnit() {
        let parsed = LiftInputHeuristics.parse("close grip cable row 12 reps at 143")

        #expect(parsed.name == "close grip cable row")
        #expect(parsed.reps == 12)
        #expect(parsed.weight == nil)
    }

    @Test func parsesDecimalWeight() {
        let parsed = LiftInputHeuristics.parse("bench press 5 reps at 62.5 kg")

        #expect(parsed.name == "bench press")
        #expect(parsed.weight == 62.5)
    }

    @Test func leavesAPlainExerciseNameAlone() {
        let parsed = LiftInputHeuristics.parse("close grip cable row")

        #expect(parsed.name == "close grip cable row")
        #expect(parsed.reps == nil)
        #expect(parsed.sets == nil)
        #expect(parsed.weight == nil)
    }

    @Test func doesNotInventNumbers() {
        let parsed = LiftInputHeuristics.parse("Bench press at wraps")

        #expect(parsed.reps == nil)
        #expect(parsed.sets == nil)
        #expect(parsed.weight == nil)
    }

    @Test func returnsNilNameWhenOnlyQuantitiesWereSpoken() {
        let parsed = LiftInputHeuristics.parse("2 sets of 10 at 300 pounds")

        #expect(parsed.name == nil)
        #expect(parsed.sets == 2)
        #expect(parsed.reps == 10)
        #expect(parsed.weight == 300)
    }
}
