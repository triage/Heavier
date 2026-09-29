//
//  GoalEvaluationServiceTests.swift
//  HeavierTests
//

import Testing
@testable import Heavier
import CoreData

private struct StubLift: AnyLift {
    let sets: Int16
    let reps: Int16
    let weight: Float
    let timestamp: Date?
}

@MainActor
struct GoalEvaluationServiceTests {

    private let goal = RecommendedLiftResponse(weight: 185, reps: 8, sets: 3, change: "maintain", reason: "Repeat.")

    private func makeService() -> GoalEvaluationService {
        GoalEvaluationService(
            unitsLabel: "lb",
            localizeWeight: { $0 * 2 },
            preferredLanguage: { "de-DE" }
        )
    }

    private func createContext() -> NSManagedObjectContext {
        TestCoreDataStack().persistentContainer.newBackgroundContext()
    }

    // MARK: - Payload

    @Test func payloadIncludesGoalTodayLiftsAndPendingLift() throws {
        let payload = makeService().payload(
            goal: goal,
            todayLifts: [StubLift(sets: 2, reps: 8, weight: 92.5, timestamp: Date())],
            pendingLift: .init(weight: 185, reps: 8, sets: 1)
        )

        let recommendedGoal = try #require(payload["recommendedGoal"] as? [String: Any])
        #expect(recommendedGoal["weight"] as? Double == 185)
        #expect(recommendedGoal["reps"] as? Int == 8)
        #expect(recommendedGoal["sets"] as? Int == 3)
        #expect(recommendedGoal["units"] as? String == "lb")
        #expect(recommendedGoal["change"] as? String == "maintain")
        #expect(recommendedGoal["reason"] as? String == "Repeat.")

        let today = try #require(payload["todayLifts"] as? [[String: Any]])
        #expect(today.count == 1)
        // Stored weights are converted to display units
        #expect(today[0]["weight"] as? Double == 185)
        #expect(today[0]["sets"] as? Int == 2)
        #expect(today[0]["reps"] as? Int == 8)

        let pending = try #require(payload["pendingLift"] as? [String: Any])
        #expect(pending["weight"] as? Double == 185)
        #expect(pending["sets"] as? Int == 1)

        #expect(payload["preferredLanguage"] as? String == "de-DE")
        // Evaluation mode never sends the recommendation-mode history
        #expect(payload["lifts"] == nil)
    }

    @Test func payloadRoundsConversionNoise() throws {
        let service = GoalEvaluationService(unitsLabel: "lb", localizeWeight: { $0 * 2.20462 }, preferredLanguage: { "en" })
        let payload = service.payload(
            goal: goal,
            todayLifts: [StubLift(sets: 1, reps: 8, weight: 83.9146, timestamp: nil)],
            pendingLift: .init(weight: 184.999_98, reps: 8, sets: 1)
        )
        let today = try #require(payload["todayLifts"] as? [[String: Any]])
        #expect(today[0]["weight"] as? Double == 185)
        let pending = try #require(payload["pendingLift"] as? [String: Any])
        #expect(pending["weight"] as? Double == 185)
    }

    // MARK: - Decoding

    @Test func decodesEachStatus() {
        let exceeded = GoalEvaluationService.decode(["goalStatus": "exceeded", "goalStatusReason": "Heavier than planned."])
        #expect(exceeded == GoalEvaluation(goalStatus: .exceeded, goalStatusReason: "Heavier than planned."))
        #expect(exceeded?.metGoal == true)

        #expect(GoalEvaluationService.decode(["goalStatus": "met"])?.metGoal == true)
        #expect(GoalEvaluationService.decode(["goalStatus": "not_met"])?.metGoal == false)
    }

    @Test func decodeReturnsNilWithoutEvaluationFields() {
        // A backend that predates evaluation mode just returns a recommendation
        #expect(GoalEvaluationService.decode(["weight": 185, "reps": 8, "sets": 3]) == nil)
        #expect(GoalEvaluationService.decode(["goalStatus": "crushed_it"]) == nil)
        #expect(GoalEvaluationService.decode("met") == nil)
    }

    // MARK: - Goal verdict in the Siri response

    @Test func serverVerdictOverridesOnDeviceCheck() {
        let context = createContext()
        let exercise = Exercise(context: context)
        // On-device check says not met: only 1 of 3 sets done
        let lift = Lift(context: context)
        lift.exercise = exercise
        lift.sets = 1
        lift.reps = 8
        lift.weight = 185
        lift.timestamp = Date()

        #expect(RecordLiftIntent.isGoalMet(liftsToday: [lift], recommendedLiftResponse: goal, goalEvaluation: nil) == false)
        #expect(RecordLiftIntent.isGoalMet(
            liftsToday: [lift],
            recommendedLiftResponse: goal,
            goalEvaluation: GoalEvaluation(goalStatus: .met, goalStatusReason: nil)
        ) == true)
    }

    @Test func serverNotMetOverridesOnDeviceMet() {
        let context = createContext()
        let exercise = Exercise(context: context)
        let lift = Lift(context: context)
        lift.exercise = exercise
        lift.sets = 3
        lift.reps = 8
        lift.weight = 185
        lift.timestamp = Date()

        #expect(RecordLiftIntent.isGoalMet(liftsToday: [lift], recommendedLiftResponse: goal, goalEvaluation: nil) == true)
        #expect(RecordLiftIntent.isGoalMet(
            liftsToday: [lift],
            recommendedLiftResponse: goal,
            goalEvaluation: GoalEvaluation(goalStatus: .notMet, goalStatusReason: nil)
        ) == false)
    }

    @Test func noGoalIsNeverMet() {
        #expect(RecordLiftIntent.isGoalMet(
            liftsToday: [],
            recommendedLiftResponse: nil,
            goalEvaluation: GoalEvaluation(goalStatus: .exceeded, goalStatusReason: nil)
        ) == false)
    }
}
