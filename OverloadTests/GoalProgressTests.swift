//
//  GoalProgressTests.swift
//  HeavierTests
//

import Testing
@testable import Heavier
import Foundation

private struct StubLift: AnyLift {
    let sets: Int16
    let reps: Int16
    let weight: Float
    let timestamp: Date?

    init(_ weight: Float, reps: Int16, sets: Int16) {
        self.weight = weight
        self.reps = reps
        self.sets = sets
        self.timestamp = Date()
    }
}

struct GoalProgressTests {

    /// 3 sets of 8 at 185
    private let goal = RecommendedLiftResponse(weight: 185, reps: 8, sets: 3, change: nil, reason: nil)

    /// Stored weights are treated as already in display units
    private func progress(_ lifts: [StubLift], goal: RecommendedLiftResponse? = nil) -> GoalProgress {
        GoalProgress(goal: goal ?? self.goal, lifts: lifts, localizeWeight: { $0 })
    }

    @Test func finalMatchingSetMeetsGoal() {
        let result = progress([StubLift(185, reps: 8, sets: 2), StubLift(185, reps: 8, sets: 1)])
        #expect(result.status == .met)
        #expect(result.setsRemaining == 0)
    }

    @Test func oneSetShortIsNotMet() {
        let result = progress([StubLift(185, reps: 8, sets: 1), StubLift(185, reps: 8, sets: 1)])
        #expect(result.status == .notMet)
        #expect(result.countingSets == 2)
        #expect(result.setsRemaining == 1)
    }

    @Test func warmupsDoNotCountTowardSets() {
        let result = progress([
            StubLift(95, reps: 10, sets: 1),
            StubLift(135, reps: 8, sets: 1),
            StubLift(185, reps: 8, sets: 2),
        ])
        #expect(result.status == .notMet)
        #expect(result.setsRemaining == 1)
    }

    @Test func warmupsPlusFullWorkingSetsMeetGoal() {
        let result = progress([StubLift(95, reps: 10, sets: 1), StubLift(185, reps: 8, sets: 3)])
        #expect(result.status == .met)
    }

    @Test func moreVolumeAtLighterWeightIsNotMet() {
        // 4x15 at 135 is far more volume than 3x8 at 185, but no set is at the goal weight
        let result = progress([StubLift(135, reps: 15, sets: 4)])
        #expect(result.status == .notMet)
        #expect(result.setsRemaining == 3)
    }

    @Test func setsShortOnRepsDoNotCount() {
        let result = progress([StubLift(185, reps: 8, sets: 2), StubLift(185, reps: 7, sets: 1)])
        #expect(result.status == .notMet)
    }

    @Test func heavierWeightExceedsGoal() {
        #expect(progress([StubLift(195, reps: 8, sets: 3)]).status == .exceeded)
    }

    @Test func extraSetExceedsGoal() {
        #expect(progress([StubLift(185, reps: 8, sets: 4)]).status == .exceeded)
    }

    @Test func moreRepsExceedsGoal() {
        #expect(progress([StubLift(185, reps: 8, sets: 2), StubLift(185, reps: 10, sets: 1)]).status == .exceeded)
    }

    @Test func unitConversionNoiseIsNeitherMissNorHeavier() {
        #expect(progress([StubLift(184.2, reps: 8, sets: 2), StubLift(185.9, reps: 8, sets: 1)]).status == .met)
    }

    @Test func noLiftsIsNotMet() {
        let result = progress([])
        #expect(result.status == .notMet)
        #expect(result.setsRemaining == 3)
        #expect(result.metGoal == false)
    }

    @Test func storedWeightsAreConvertedBeforeComparing() {
        // Stored in kg, goal in lb: 84 kg is ~185 lb
        let kgToLb: (Float) -> Float = { $0 * 2.20462 }
        let result = GoalProgress(goal: goal, lifts: [StubLift(84, reps: 8, sets: 3)], localizeWeight: kgToLb)
        #expect(result.status == .met)
        // Without conversion, 84 would never reach a goal of 185
        #expect(progress([StubLift(84, reps: 8, sets: 3)]).status == .notMet)
    }

    @Test func bodyweightGoalIgnoresWeight() {
        let bodyweight = RecommendedLiftResponse(weight: 0, reps: 10, sets: 3, change: nil, reason: nil)
        #expect(progress([StubLift(0, reps: 10, sets: 3)], goal: bodyweight).status == .met)
        #expect(progress([StubLift(0, reps: 10, sets: 2), StubLift(0, reps: 9, sets: 1)], goal: bodyweight).status == .notMet)
        #expect(progress([StubLift(0, reps: 12, sets: 3)], goal: bodyweight).status == .exceeded)
    }
}
