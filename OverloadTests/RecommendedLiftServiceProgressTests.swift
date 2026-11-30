//
//  RecommendedLiftServiceProgressTests.swift
//  HeavierTests
//

import Testing
@testable import Heavier
import CoreData

private struct StubLift: AnyLift {
    let sets: Int16
    let reps: Int16
    let weight: Float
    let timestamp: Date? = Date()
}

/// Today's goal in ExerciseView is re-judged as lifts are recorded, and adjusted the same
/// way the Siri reply is once it's clear the lifter won't hit it.
@MainActor
struct RecommendedLiftServiceProgressTests {

    /// 3 sets of 8 at 185
    private let goal = RecommendedLiftResponse(weight: 185, reps: 8, sets: 3, change: "maintain", reason: "Repeat")

    private let adjustedResponse: [String: Any] = [
        "status": "not_met",
        "setsRemaining": 1,
        "countingSets": 2,
        "goal": ["weight": 185.0, "reps": 6, "sets": 3],
        "adjusted": true,
        "adjustmentReason": "reps_short",
    ]

    private func createExercise() -> Exercise {
        let description = NSPersistentStoreDescription()
        description.type = NSInMemoryStoreType
        let container = NSPersistentContainer(name: "Overload", managedObjectModel: sharedCoreDataTestModel)
        container.persistentStoreDescriptions = [description]
        container.loadPersistentStores { _, error in
            if let error = error as NSError? {
                fatalError("Unresolved error \(error), \(error.userInfo)")
            }
        }
        let exercise = Exercise(context: container.viewContext)
        exercise.name = "Bench Press"
        exercise.id = UUID()
        return exercise
    }

    private func service(
        todayLifts: @escaping () -> [AnyLift],
        remoteCall: GoalProgressService.RemoteCall?
    ) -> RecommendedLiftService {
        RecommendedLiftService(
            exercise: createExercise(),
            recommendedLift: goal,
            goalProgressService: GoalProgressService(remoteCall: remoteCall, localizeWeight: { $0 }),
            todayLifts: todayLifts
        )
    }

    @Test func showsAdjustedGoalWhenServerAdjustsIt() async throws {
        let response = adjustedResponse
        let service = service(
            todayLifts: { [StubLift(sets: 1, reps: 8, weight: 185), StubLift(sets: 1, reps: 6, weight: 185)] },
            remoteCall: { _ in response }
        )
        try await service.load()

        let adjusted = try #require(service.adjustedProgress)
        #expect(adjusted.goal.reps == 6)
        #expect(adjusted.goal.sets == 3)
        #expect(adjusted.setsRemaining == 1)
    }

    @Test func noAdjustmentWhileOnTrack() async throws {
        // Offline: judged locally, which never adjusts
        let service = service(
            todayLifts: { [StubLift(sets: 1, reps: 8, weight: 185)] },
            remoteCall: nil
        )
        try await service.load()

        #expect(service.progress?.setsRemaining == 2)
        #expect(service.adjustedProgress == nil)
    }

    @Test func noProgressBeforeTheFirstLift() async throws {
        var called = false
        let service = service(todayLifts: { [] }, remoteCall: { _ in
            called = true
            return [:]
        })
        try await service.load()

        #expect(service.progress == nil)
        #expect(service.adjustedProgress == nil)
        #expect(!called)
    }

    @Test func refreshPicksUpNewLifts() async throws {
        var lifts: [AnyLift] = [StubLift(sets: 1, reps: 8, weight: 185)]
        let response = adjustedResponse
        let service = service(
            todayLifts: { lifts },
            remoteCall: { payload in
                // Adjusted only once the short set is recorded
                let sent = payload["lifts"] as? [[String: Any]] ?? []
                return sent.count > 1 ? response : [
                    "status": "not_met",
                    "setsRemaining": 2,
                    "countingSets": 1,
                    "goal": ["weight": 185.0, "reps": 8, "sets": 3],
                    "adjusted": false,
                ] as [String: Any]
            }
        )
        try await service.load()
        #expect(service.adjustedProgress == nil)

        lifts.append(StubLift(sets: 1, reps: 6, weight: 185))
        await service.refreshProgress()
        #expect(service.adjustedProgress?.goal.reps == 6)
    }
}
