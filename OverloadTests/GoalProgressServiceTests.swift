//
//  GoalProgressServiceTests.swift
//  HeavierTests
//

import Testing
@testable import Heavier
import Foundation

private struct StubLift: AnyLift {
    let sets: Int16
    let reps: Int16
    let weight: Float
    let timestamp: Date? = Date()
}

private struct RemoteFailure: Error {}

struct GoalProgressServiceTests {

    /// 3 sets of 8 at 185
    private let goal = RecommendedLiftResponse(weight: 185, reps: 8, sets: 3, change: "maintain", reason: "Repeat")

    private func service(_ remoteCall: GoalProgressService.RemoteCall?) -> GoalProgressService {
        GoalProgressService(remoteCall: remoteCall, localizeWeight: { $0 })
    }

    @Test func usesAdjustedGoalFromServer() async {
        let service = service { _ in
            [
                "status": "not_met",
                "setsRemaining": 1,
                "countingSets": 2,
                "goal": ["weight": 185.0, "reps": 6, "sets": 3],
                "adjusted": true,
                "adjustmentReason": "reps_short",
            ] as [String: Any]
        }
        let progress = await service.progress(goal: goal, lifts: [StubLift(sets: 1, reps: 8, weight: 185), StubLift(sets: 1, reps: 6, weight: 185)])
        #expect(progress.isAdjusted)
        #expect(progress.status == .notMet)
        #expect(progress.setsRemaining == 1)
        #expect(progress.goal.reps == 6)
        #expect(progress.goal.weight == 185)
        // The recommendation's explanation is kept with the adjusted numbers
        #expect(progress.goal.reason == "Repeat")
    }

    @Test func unadjustedServerResponseKeepsRecommendedGoal() async {
        let service = service { _ in
            [
                "status": "met",
                "setsRemaining": 0,
                "countingSets": 3,
                "goal": ["weight": 185.0, "reps": 8, "sets": 3],
                "adjusted": false,
                "adjustmentReason": NSNull(),
            ] as [String: Any]
        }
        let progress = await service.progress(goal: goal, lifts: [StubLift(sets: 3, reps: 8, weight: 185)])
        #expect(!progress.isAdjusted)
        #expect(progress.status == .met)
        #expect(progress.goal == goal)
    }

    @Test func prefetchedProgressSkipsTheRoundTrip() async {
        var called = false
        let service = service { _ in
            called = true
            throw RemoteFailure()
        }
        let prefetched: [String: Any] = [
            "status": "not_met",
            "setsRemaining": 1,
            "countingSets": 2,
            "goal": ["weight": 155.0, "reps": 8, "sets": 3],
            "adjusted": true,
            "adjustmentReason": "lighter_weight",
        ]
        let progress = await service.progress(goal: goal, lifts: [StubLift(sets: 2, reps: 8, weight: 155)], prefetched: prefetched)
        #expect(!called)
        #expect(progress.isAdjusted)
        #expect(progress.goal.weight == 155)
    }

    @Test func malformedPrefetchedProgressCallsTheFunction() async {
        var called = false
        let service = service { _ in
            called = true
            throw RemoteFailure()
        }
        let progress = await service.progress(goal: goal, lifts: [StubLift(sets: 2, reps: 8, weight: 185)], prefetched: ["status": 3])
        #expect(called)
        #expect(progress.setsRemaining == 1)
    }

    @Test func fallsBackToLocalWhenServerFails() async {
        let service = service { _ in throw RemoteFailure() }
        let progress = await service.progress(goal: goal, lifts: [StubLift(sets: 2, reps: 8, weight: 185)])
        #expect(!progress.isAdjusted)
        #expect(progress.setsRemaining == 1)
    }

    @Test func fallsBackToLocalOnUnknownStatus() async {
        let service = service { _ in
            ["status": "something_new", "setsRemaining": 0, "countingSets": 0,
             "goal": ["weight": 185.0, "reps": 8, "sets": 3], "adjusted": false] as [String: Any]
        }
        let progress = await service.progress(goal: goal, lifts: [])
        #expect(progress.status == .notMet)
        #expect(progress.setsRemaining == 3)
    }

    @Test func fallsBackToLocalWithoutRemote() async {
        let progress = await service(nil).progress(goal: goal, lifts: [StubLift(sets: 3, reps: 8, weight: 185)])
        #expect(progress.status == .met)
    }

    @Test func payloadSendsLiftsInDisplayUnitsOldestFirst() {
        let kgToLb: (Float) -> Float = { $0 * 2 }
        let service = GoalProgressService(remoteCall: nil, localizeWeight: kgToLb)
        let payload = service.payload(goal: goal, lifts: [StubLift(sets: 1, reps: 10, weight: 40), StubLift(sets: 2, reps: 8, weight: 90)])
        let lifts = payload["lifts"] as? [[String: Any]]
        #expect(lifts?.count == 2)
        #expect(lifts?.first?["weight"] as? Double == 80)
        #expect(lifts?.last?["sets"] as? Int == 2)
        let goalPayload = payload["goal"] as? [String: Any]
        #expect(goalPayload?["reps"] as? Int == 8)
    }
}
