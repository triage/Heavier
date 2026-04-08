//
//  WorkoutSummaryService.swift
//  Heavier
//
//  Created by Claude on 2026-01-30.
//

import Foundation
import CoreData
import Combine
#if canImport(FirebaseFunctions)
import FirebaseFunctions
import FirebaseCore
#endif

public enum WorkoutSummaryServiceState {
    case idle
    case loading
    case ready
    case error(String)
}

@MainActor
public class WorkoutSummaryService: ObservableObject {

    @Published public var summary: String?
    @Published public var state: WorkoutSummaryServiceState = .idle

    private let date: Date?

    // Shared cache for all instances - keyed by date string (yyyy-MM-dd)
    private static var summaryCache: [String: String] = [:]

    private static let cacheDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone.current
        return formatter
    }()

    private enum Constants {
        /// Firebase Functions region used to build the streaming endpoint URL
        static let functionsRegion = "us-central1"
        /// Name of the streaming HTTP function deployed alongside the callable
        static let streamFunctionName = "workout_summary_stream"
    }

    public init(date: Date? = nil) {
        self.date = date
    }

    /// Get cache key for a given date
    private func cacheKey(for date: Date) -> String {
        return Self.cacheDateFormatter.string(from: date)
    }

    /// Check if we have a cached summary for the target date
    private func getCachedSummary() -> String? {
        let targetDate = date ?? Date()
        let key = cacheKey(for: targetDate)
        return Self.summaryCache[key]
    }

    /// Cache a summary for the target date
    private func cacheSummary(_ summary: String) {
        let targetDate = date ?? Date()
        let key = cacheKey(for: targetDate)
        Self.summaryCache[key] = summary
    }

#if canImport(FirebaseFunctions)
    /// Fetch today's lifts and stream a summary from the cloud function.
    /// Transitions to .ready as soon as the first token arrives so the UI
    /// can render progressively rather than waiting for the full response.
    public func fetchSummary() async {
        if let cachedSummary = getCachedSummary() {
            self.summary = cachedSummary
            state = .ready
            return
        }

        state = .loading
        summary = nil

        do {
            guard let params = try await buildParams() else {
                let dateString = self.date != nil ? "that date" : "today"
                state = .error("No lifts found for \(dateString)")
                return
            }

            try await streamSummary(params: params)

            if let completed = self.summary, !completed.isEmpty {
                cacheSummary(completed)
            }
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    /// Fetches lifts and exercise history from Core Data and builds the
    /// parameter dictionary for the cloud function. Returns nil if no lifts
    /// are found for the target date.
    private func buildParams() async throws -> [String: Any]? {
        return try await withCheckedThrowingContinuation { continuation in
            PersistenceController.shared.container.performBackgroundTask { moc in
                do {
                    let calendar = Calendar.current
                    let targetDate = self.date ?? Date()
                    let startOfDay = calendar.startOfDay(for: targetDate)

                    guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
                        continuation.resume(returning: nil)
                        return
                    }

                    let request: NSFetchRequest<Lift> = Lift.fetchRequest()
                    request.predicate = NSPredicate(
                        format: "timestamp >= %@ AND timestamp < %@",
                        startOfDay as CVarArg,
                        endOfDay as CVarArg
                    )
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: true)]

                    let lifts: [Lift] = try moc.fetch(request)

                    guard !lifts.isEmpty else {
                        continuation.resume(returning: nil)
                        return
                    }

                    let liftData = lifts.filter {
                        $0.exercise?.name != nil
                    }.map { lift -> [String: Any] in
                        return [
                            "timestamp": ISO8601DateFormatter().string(from: lift.timestamp!),
                            "weight": lift.weightLocalized.weight,
                            "reps": lift.reps as Any,
                            "sets": lift.sets as Any,
                            "exercise": lift.exercise!.name! as Any,
                            "units": Settings.shared.units.label
                        ]
                    }

                    guard !liftData.isEmpty else {
                        continuation.resume(returning: nil)
                        return
                    }

                    // Fetch historical lifts for each exercise (last 3 weeks, excluding today)
                    let exerciseNames = Set(lifts.compactMap { $0.exercise?.name })
                    let threeWeeksAgo = calendar.date(byAdding: .day, value: -21, to: startOfDay) ?? startOfDay
                    var exerciseHistory: [String: [[String: Any]]] = [:]

                    for exerciseName in exerciseNames {
                        let historyRequest: NSFetchRequest<Lift> = Lift.fetchRequest()
                        historyRequest.predicate = NSPredicate(
                            format: "exercise.name == %@ AND timestamp >= %@ AND timestamp < %@",
                            exerciseName,
                            threeWeeksAgo as CVarArg,
                            startOfDay as CVarArg
                        )
                        historyRequest.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]

                        if let historyLifts = try? moc.fetch(historyRequest) {
                            let historyData = historyLifts.compactMap { lift -> [String: Any]? in
                                guard let liftTimestamp = lift.timestamp else { return nil }
                                let liftDay = calendar.startOfDay(for: liftTimestamp)
                                let daysAgo = calendar.dateComponents([.day], from: liftDay, to: startOfDay).day ?? 0
                                return [
                                    "timestamp": ISO8601DateFormatter().string(from: liftTimestamp),
                                    "daysAgo": daysAgo,
                                    "weight": lift.weightLocalized.weight,
                                    "reps": lift.reps as Any,
                                    "sets": lift.sets as Any,
                                    "units": Settings.shared.units.label
                                ] as [String: Any]
                            }
                            if !historyData.isEmpty {
                                exerciseHistory[exerciseName] = historyData
                            }
                        }
                    }

                    let userNotes = Settings.shared.userNotes
                    var params: [String: Any] = ["lifts": liftData]
                    if !userNotes.isEmpty {
                        params["userNotes"] = userNotes
                    }
                    if !exerciseHistory.isEmpty {
                        params["exerciseHistory"] = exerciseHistory
                    }
                    params["preferredLanguage"] = Locale.preferredLanguages.first ?? "en"

                    continuation.resume(returning: params)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Calls the workout_summary_stream HTTP function and appends each SSE
    /// chunk to self.summary. Transitions state to .ready on the first chunk
    /// so the view renders progressively.
    private func streamSummary(params: [String: Any]) async throws {
        guard let projectID = FirebaseApp.app()?.options.projectID, !projectID.isEmpty else {
            throw WorkoutSummaryStreamError.missingFirebaseConfig
        }

        let urlString = "https://\(Constants.functionsRegion)-\(projectID).cloudfunctions.net/\(Constants.streamFunctionName)"
        guard let url = URL(string: urlString) else {
            throw WorkoutSummaryStreamError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: params)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw WorkoutSummaryStreamError.httpError((response as? HTTPURLResponse)?.statusCode ?? -1)
        }

        var receivedAnyChunk = false
        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            if payload == "[DONE]" { break }
            guard
                let data = payload.data(using: .utf8),
                let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let text = json["text"] as? String
            else { continue }

            if !receivedAnyChunk {
                self.summary = text
                self.state = .ready
                receivedAnyChunk = true
            } else {
                self.summary = (self.summary ?? "") + text
            }
        }
    }

    /// Clear all cached summaries (useful for testing or when user logs out)
    public static func clearCache() {
        summaryCache.removeAll()
    }

    /// Clear cached summary for a specific date
    public static func clearCache(for date: Date) {
        let key = cacheDateFormatter.string(from: date)
        summaryCache.removeValue(forKey: key)
    }
#endif
}

private enum WorkoutSummaryStreamError: LocalizedError {
    case missingFirebaseConfig
    case invalidURL
    case httpError(Int)

    var errorDescription: String? {
        switch self {
        case .missingFirebaseConfig:
            return "Firebase configuration not available"
        case .invalidURL:
            return "Could not build streaming endpoint URL"
        case .httpError(let code):
            return "Server returned HTTP \(code)"
        }
    }
}
