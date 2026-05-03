//
//  WorkoutProgressService.swift
//  Heavier
//

import Foundation
import CoreData
#if canImport(FirebaseFunctions)
import FirebaseFunctions
#endif

/// Fetches today's lifts and calls the workout_progress_check cloud function to generate
/// a brief mid-workout progress summary suitable for Siri to read aloud.
public class WorkoutProgressService {

    private let context: NSManagedObjectContext
    private let calendar: Calendar
    private let dateProvider: () -> Date

    public init(
        context: NSManagedObjectContext,
        calendar: Calendar = .current,
        dateProvider: @escaping () -> Date = { Date() }
    ) {
        self.context = context
        self.calendar = calendar
        self.dateProvider = dateProvider
    }

    /// Fetches today's lifts and returns a brief progress check-in from the cloud function.
    public func fetchProgressSummary() async throws -> String {
        let today = dateProvider()
        let startOfDay = calendar.startOfDay(for: today)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
            throw WorkoutProgressError.dataFetchFailed
        }

        let liftData = try fetchLiftData(from: startOfDay, to: endOfDay)

        guard !liftData.isEmpty else {
            throw WorkoutProgressError.noLiftsToday
        }

        return try await callProgressCheckFunction(liftData: liftData)
    }

    private func fetchLiftData(from start: Date, to end: Date) throws -> [[String: Any]] {
        let request: NSFetchRequest<Lift> = Lift.fetchRequest()
        request.predicate = NSPredicate(
            format: "timestamp >= %@ AND timestamp < %@",
            start as CVarArg,
            end as CVarArg
        )
        request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]
        request.relationshipKeyPathsForPrefetching = ["exercise"]

        let lifts = try context.fetch(request)
        return lifts.compactMap { lift -> [String: Any]? in
            guard let exercise = lift.exercise,
                  let name = exercise.name,
                  let timestamp = lift.timestamp else { return nil }

            var entry: [String: Any] = [
                "timestamp": ISO8601DateFormatter().string(from: timestamp),
                "exercise": name,
                "weight": lift.weightLocalized.weight,
                "reps": lift.reps as Any,
                "sets": lift.sets as Any,
                "units": Settings.shared.units.label
            ]
            if let movementType = exercise.movementType, !movementType.isEmpty {
                entry["movementType"] = movementType
            }
            return entry
        }
    }

#if canImport(FirebaseFunctions)
    private func callProgressCheckFunction(liftData: [[String: Any]]) async throws -> String {
        var params: [String: Any] = ["lifts": liftData]

        let userNotes = Settings.shared.userNotes
        if !userNotes.isEmpty {
            params["userNotes"] = userNotes
        }

        let preferredLanguage = Locale.preferredLanguages.first ?? "en"
        params["preferredLanguage"] = preferredLanguage

        let response = try await Functions.functions().httpsCallable("workout_progress_check").call(params)
        guard let summary = response.data as? String else {
            throw WorkoutProgressError.invalidResponse
        }
        return summary
    }
#else
    private func callProgressCheckFunction(liftData: [[String: Any]]) async throws -> String {
        throw WorkoutProgressError.unavailable
    }
#endif
}

enum WorkoutProgressError: Error, LocalizedError {
    case noLiftsToday
    case dataFetchFailed
    case invalidResponse
    case unavailable

    var errorDescription: String? {
        switch self {
        case .noLiftsToday:
            return String(localized: "You haven't recorded any lifts today yet.")
        case .dataFetchFailed:
            return String(localized: "Could not read today's workout data.")
        case .invalidResponse:
            return String(localized: "Received an unexpected response from the server.")
        case .unavailable:
            return String(localized: "This feature is not available.")
        }
    }
}
