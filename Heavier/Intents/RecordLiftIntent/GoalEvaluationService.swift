//
//  GoalEvaluationService.swift
//  Heavier
//

import Foundation
#if canImport(FirebaseFunctions)
import FirebaseFunctions
#endif

/// Server-side verdict on whether today's lifts, plus a lift about to be saved,
/// meet today's recommended goal.
struct GoalEvaluation: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case exceeded
        case met
        case notMet = "not_met"
    }

    let goalStatus: Status
    let goalStatusReason: String?

    /// True when the goal was met or exceeded.
    var metGoal: Bool {
        goalStatus != .notMet
    }
}

/// Asks the `exercise_goal` cloud function (in its evaluation mode) whether
/// saving a pending lift will meet or exceed today's recommended goal.
///
/// The judgment is made on the server against the goal's sets, reps and weight
/// rather than daily volume. Callers should fall back to the on-device check
/// (`RecordLiftIntent.metGoal`) when this returns nil (offline, older backend,
/// or any error).
///
/// Main-actor isolated because it reads `Lift` objects from the view context.
@MainActor
final class GoalEvaluationService {

    private enum Constants {
        /// Cloud function that recommends goals, and evaluates them when sent `recommendedGoal`
        static let functionName = "exercise_goal"
        /// Weights are rounded to this many decimal places so unit conversion noise
        /// (e.g. 184.99998 lb) doesn't reach the model
        static let weightDecimalPlaces = 2.0
        /// Give up on the server after this long and fall back to the on-device check.
        /// Siri is waiting on this call; a Haiku response normally takes 1-2 seconds,
        /// and Firebase's default of 70 seconds would outlast Siri's patience.
        static let timeoutSeconds: TimeInterval = 5
    }

    /// The lift being judged (the one just recorded), kept separate from today's
    /// earlier lifts. Weight is in the user's display units.
    struct PendingLift {
        let weight: Double
        let reps: Int
        let sets: Int
    }

    private let unitsLabel: String
    private let localizeWeight: (Float) -> Float
    private let preferredLanguage: () -> String

    init(
        unitsLabel: String = Settings.shared.units.label,
        localizeWeight: @escaping (Float) -> Float = { Lift.localize(weight: $0) },
        preferredLanguage: @escaping () -> String = { Locale.preferredLanguages.first ?? "en" }
    ) {
        self.unitsLabel = unitsLabel
        self.localizeWeight = localizeWeight
        self.preferredLanguage = preferredLanguage
    }

    /// Builds the evaluation-mode request for `exercise_goal`.
    /// - Parameters:
    ///   - goal: Today's recommended goal (weight already in display units).
    ///   - todayLifts: Today's earlier lifts for the exercise, excluding `pendingLift`.
    ///   - pendingLift: The lift being judged.
    func payload(goal: RecommendedLiftResponse, todayLifts: [AnyLift], pendingLift: PendingLift) -> [String: Any] {
        var recommendedGoal: [String: Any] = [
            "weight": rounded(goal.weight),
            "reps": goal.reps,
            "sets": goal.sets,
            "units": unitsLabel
        ]
        if let change = goal.change {
            recommendedGoal["change"] = change
        }
        if let reason = goal.reason {
            recommendedGoal["reason"] = reason
        }

        let today: [[String: Any]] = todayLifts.map { lift in
            [
                "weight": rounded(Double(localizeWeight(lift.weight))),
                "reps": Int(lift.reps),
                "sets": Int(lift.sets)
            ]
        }

        return [
            "recommendedGoal": recommendedGoal,
            "todayLifts": today,
            "pendingLift": [
                "weight": rounded(pendingLift.weight),
                "reps": pendingLift.reps,
                "sets": pendingLift.sets
            ],
            "preferredLanguage": preferredLanguage()
        ]
    }

    /// Decodes the evaluation fields from an `exercise_goal` response. Returns nil
    /// when they are absent (e.g. a backend that predates evaluation mode).
    nonisolated static func decode(_ data: Any) -> GoalEvaluation? {
        guard let dict = data as? [String: Any],
              JSONSerialization.isValidJSONObject(dict),
              let json = try? JSONSerialization.data(withJSONObject: dict) else {
            return nil
        }
        return try? JSONDecoder().decode(GoalEvaluation.self, from: json)
    }

    /// Asks the server whether today's lifts plus `pendingLift` meet or exceed `goal`.
    /// Returns nil on any failure or timeout so the caller can fall back to the
    /// on-device check.
    func evaluate(goal: RecommendedLiftResponse, todayLifts: [AnyLift], pendingLift: PendingLift) async -> GoalEvaluation? {
        #if canImport(FirebaseFunctions)
        do {
            let callable = Functions.functions().httpsCallable(Constants.functionName)
            callable.timeoutInterval = Constants.timeoutSeconds
            let response = try await callable.call(payload(goal: goal, todayLifts: todayLifts, pendingLift: pendingLift))
            return Self.decode(response.data)
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    private func rounded(_ weight: Double) -> Double {
        let scale = pow(10, Constants.weightDecimalPlaces)
        return (weight * scale).rounded() / scale
    }
}
