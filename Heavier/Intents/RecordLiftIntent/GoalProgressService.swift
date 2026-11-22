//
//  GoalProgressService.swift
//  Heavier
//

import Foundation
import FirebaseFunctions

/// Judges today's lifts for an exercise against its goal using the `lift_goal_progress`
/// cloud function, so the rules (including when to adjust a goal the lifter clearly won't
/// hit) can change without an app release.
///
/// When today's goal is fetched fresh, `exercise_goal` returns the same progress alongside
/// it (pass it as `prefetched`), so this only calls `lift_goal_progress` when the goal came
/// from the daily cache: at most one round trip after the user confirms the lift.
///
/// Falls back to the local `GoalProgress` judgement when the function can't be reached
/// or doesn't answer within `Constants.timeoutSeconds`, so a Siri reply is never blocked
/// on the network.
struct GoalProgressService {

    private enum Constants {
        static let functionName = "lift_goal_progress"
        /// How long to wait for the cloud function before using the local judgement.
        /// Siri is waiting on this reply; the function is deterministic and normally
        /// answers well within this.
        static let timeoutSeconds: TimeInterval = 4
    }

    /// The decoded `lift_goal_progress` response
    struct Response: Decodable {
        struct Goal: Decodable {
            let weight: Double
            let reps: Int
            let sets: Int
        }
        let status: String
        let setsRemaining: Int
        let countingSets: Int
        let goal: Goal
        let adjusted: Bool
    }

    /// A lift that's about to be recorded, so it can be judged before it's saved
    struct PendingLift: AnyLift {
        let sets: Int16
        let reps: Int16
        /// Stored weight (kilograms), like `Lift.weight`
        let weight: Float
        let timestamp: Date?
    }

    /// Calls the cloud function with a request payload and returns its raw response data
    typealias RemoteCall = ([String: Any]) async throws -> Any

    private let remoteCall: RemoteCall?
    private let localizeWeight: (Float) -> Float

    /// - Parameters:
    ///   - remoteCall: Calls the cloud function; nil uses only the local judgement.
    ///   - localizeWeight: Converts a stored lift weight to the goal's display units.
    init(
        remoteCall: RemoteCall? = GoalProgressService.firebaseCall,
        localizeWeight: @escaping (Float) -> Float = { Lift.localize(weight: $0) }
    ) {
        self.remoteCall = remoteCall
        self.localizeWeight = localizeWeight
    }

    /// - Parameters:
    ///   - goal: Today's recommended goal, in the user's display units.
    ///   - lifts: Today's lifts for the exercise, oldest first, including the one just recorded.
    /// - Parameter prefetched: The `progress` that `exercise_goal` already returned for these
    ///   lifts (`RecommendedLiftService.progressData`). Used instead of calling the function.
    func progress(goal: RecommendedLiftResponse, lifts: [AnyLift], prefetched: Any? = nil) async -> GoalProgress {
        if let prefetched, let progress = Self.progress(fromResponseData: prefetched, recommendedGoal: goal) {
            return progress
        }
        if let remoteCall,
           let data = try? await remoteCall(payload(goal: goal, lifts: lifts)),
           let remote = Self.progress(fromResponseData: data, recommendedGoal: goal) {
            return remote
        }
        return GoalProgress(goal: goal, lifts: lifts, localizeWeight: localizeWeight)
    }

    func payload(goal: RecommendedLiftResponse, lifts: [AnyLift]) -> [String: Any] {
        [
            "goal": ["weight": goal.weight, "reps": goal.reps, "sets": goal.sets],
            "lifts": RecommendedLiftService.todayLiftsPayload(lifts, localizeWeight: localizeWeight),
        ]
    }

    /// Decodes a `lift_goal_progress` response; nil when it isn't one.
    static func progress(fromResponseData data: Any, recommendedGoal: RecommendedLiftResponse) -> GoalProgress? {
        guard JSONSerialization.isValidJSONObject(data),
              let json = try? JSONSerialization.data(withJSONObject: data),
              let response = try? JSONDecoder().decode(Response.self, from: json) else {
            return nil
        }
        let status: GoalProgress.Status
        switch response.status {
        case "met": status = .met
        case "exceeded": status = .exceeded
        case "not_met": status = .notMet
        default: return nil
        }
        let goal = response.adjusted
            ? RecommendedLiftResponse(
                weight: response.goal.weight,
                reps: response.goal.reps,
                sets: response.goal.sets,
                change: recommendedGoal.change,
                reason: recommendedGoal.reason
            )
            : recommendedGoal
        return GoalProgress(
            status: status,
            goal: goal,
            isAdjusted: response.adjusted,
            countingSets: response.countingSets,
            setsRemaining: response.setsRemaining
        )
    }

    static func firebaseCall(_ payload: [String: Any]) async throws -> Any {
        guard let functions = await HeavierApp.functions else {
            throw URLError(.cannotConnectToHost)
        }
        let callable = functions.httpsCallable(Constants.functionName)
        callable.timeoutInterval = Constants.timeoutSeconds
        return try await callable.call(payload).data
    }
}
