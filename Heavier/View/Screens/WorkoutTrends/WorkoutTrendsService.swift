//
//  WorkoutTrendsService.swift
//  Heavier
//
//  Created by GitHub Copilot on 01/03/26.
//

import Foundation
import CoreData
import Combine
#if canImport(FirebaseFunctions)
import FirebaseFunctions
import FirebaseCore
#endif

private struct TrendLift: Codable {
    let exercise: String?
    let weight: Double
    let reps: Int
    let sets: Int
    let units: String
}

public enum WorkoutTrendsServiceState {
    case idle
    case ready
    case loading
    case dismissed
}

@MainActor
public class WorkoutTrendsService: ObservableObject {

    // Publicly observable trends payload returned by the cloud function
    @Published public var trends: String?
    @Published public var movementTypeRecommendation: [String]?
    @Published public var state: WorkoutTrendsServiceState = .idle

    private enum Constants {
        /// Look back this many days when selecting lifts (used to compute payload)
        static let lookbackDays = 14
//        static let lookbackDays = 1000
        /// Require at least this many distinct days with lifts before calling the cloud function
        static let minDistinctLiftDaysForCloudCall = 3
        /// Firebase Functions region used to build the streaming endpoint URL
        static let functionsRegion = "us-central1"
        /// Name of the streaming HTTP function deployed alongside the callable
        static let streamFunctionName = "workout_trends_stream"
    }

    // Cache key uses the current day so we only call once per day
    private func cacheKey() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: Date())
        return "workoutTrends_v3:\(day)"
    }

    public init() {
        if let cached = loadCached() {
            trends = cached
            state = .ready
        }
    }

    private func loadCached() -> String? {
        let key = cacheKey()
        return UserDefaults.standard.string(forKey: key)
    }

    private func saveCached(_ payload: String) {
        let key = cacheKey()
        UserDefaults.standard.set(payload, forKey: key)
    }

    /// Clear cached trends for today (useful when user changes settings that affect analysis)
    public func clearCache() {
        let key = cacheKey()
        UserDefaults.standard.removeObject(forKey: key)
        trends = nil
        state = .idle
    }

    /// Clear cached trends for a specific date
    public static func clearCache(for date: Date) {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        let key = "workoutTrends_v3:\(formatter.string(from: date))"
        UserDefaults.standard.removeObject(forKey: key)
    }

#if canImport(FirebaseFunctions)
    /// Fetches recent lifts, calls the movement_type_recommendation callable,
    /// then streams trends from workout_trends_stream. Transitions to .ready
    /// on the first token so the UI renders progressively.
    public func fetchTrends() async throws {
//        if let cached = loadCached() {
//            state = .dismissed
//            self.trends = cached
//            return
//        }

        state = .loading

        let result = try await loadLiftPayload()

        guard result.liftData.count >= Constants.minDistinctLiftDaysForCloudCall else {
            state = .idle
            self.trends = nil
            return
        }

        // Phase 2: Firebase calls — directly async on the calling actor (no nested Task needed).
        // await releases the main actor while the network work happens on Firebase's internal queues.
        let preferredLanguage = Locale.preferredLanguages.first ?? "en"
        let userNotes = Settings.shared.userNotes

        var movementTypeParams: [String: Any] = [
            "trainingSplit": result.trainingSplitData,
            "preferredLanguage": preferredLanguage
        ]
        if !userNotes.isEmpty {
            movementTypeParams["userNotes"] = userNotes
        }

        let movementTypeRecommendationResponse = try await Functions.functions().httpsCallable("movement_type_recommendation").call(movementTypeParams)
        guard let movementTypeRecommendation = movementTypeRecommendationResponse.data as? [String],
              !movementTypeRecommendation.isEmpty else {
            state = .idle
            self.trends = nil
            self.movementTypeRecommendation = nil
            return
        }

        // Store the recommendation
        self.movementTypeRecommendation = movementTypeRecommendation

        var params: [String: Any] = [
            "lifts": result.liftData,
            "movementTypeRecommendation": movementTypeRecommendation,
            "preferredLanguage": preferredLanguage
        ]
        if !userNotes.isEmpty {
            params["userNotes"] = userNotes
        }

        try await streamTrends(params: params)

        if let completed = self.trends, !completed.isEmpty {
            saveCached(completed)
        }
    }

    /// Fetches the movement-type recommendation independently of the trends stream
    /// so callers (e.g. loadTrendsIfNeeded) can warm the plan cache in parallel with
    /// the longer-running trends streaming call. Returns an empty array when there
    /// isn't enough lift history or the cloud function returns nothing.
    public func fetchMovementTypeRecommendation() async throws -> [String] {
        let result = try await loadLiftPayload()
        guard result.liftData.count >= Constants.minDistinctLiftDaysForCloudCall else {
            return []
        }

        let preferredLanguage = Locale.preferredLanguages.first ?? "en"
        let userNotes = Settings.shared.userNotes

        var movementTypeParams: [String: Any] = [
            "trainingSplit": result.trainingSplitData,
            "preferredLanguage": preferredLanguage
        ]
        if !userNotes.isEmpty {
            movementTypeParams["userNotes"] = userNotes
        }

        let response = try await Functions.functions().httpsCallable("movement_type_recommendation").call(movementTypeParams)
        guard let recommendation = response.data as? [String], !recommendation.isEmpty else {
            return []
        }
        self.movementTypeRecommendation = recommendation
        return recommendation
    }

    /// Loads the last `lookbackDays` of lifts from Core Data on a background context
    /// and reshapes them into the JSON payloads expected by the trends + recommendation
    /// cloud functions.
    private func loadLiftPayload() async throws -> (liftData: [[String: Any]], trainingSplitData: [[String: Any]]) {
        let twoWeeksAgo = Calendar.current.date(byAdding: .day, value: -Constants.lookbackDays, to: Date()) ?? Date()
        let ymdFormatter = DateFormatter()
        ymdFormatter.dateFormat = "yyyy-MM-dd"
        let unitsLabel = Settings.shared.units.label

        return try await withCheckedThrowingContinuation { continuation in
            PersistenceController.shared.container.performBackgroundTask { moc in
                do {
                    let request: NSFetchRequest<Lift> = Lift.fetchRequest()
                    request.predicate = NSPredicate(format: "timestamp >= %@", twoWeeksAgo as CVarArg)
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]

                    let lifts: [Lift] = try moc.fetch(request)

                    let liftData: [[String: Any]] = lifts.filter {
                        $0.exercise?.name != nil && $0.timestamp != nil
                    }.map { lift in
                        [
                            "timestamp": ymdFormatter.string(from: lift.timestamp!),
                            "weight": lift.weightLocalized.weight,
                            "reps": lift.reps as Any,
                            "sets": lift.sets as Any,
                            "exercise": lift.exercise!.name! as Any,
                            "units": unitsLabel
                        ]
                    }

                    let trainingSplitData: [[String: Any]] = lifts.trainingMovementTypesByDate().map { day in
                        [
                            "date": day.date,
                            "movementTypes": day.movementTypes.map { $0.rawValue }
                        ] as [String: Any]
                    }

                    continuation.resume(returning: (liftData, trainingSplitData))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Calls the workout_trends_stream HTTP function and appends each SSE
    /// chunk to self.trends. Transitions state to .ready on the first chunk
    /// so the view renders progressively.
    private func streamTrends(params: [String: Any]) async throws {
        guard let projectID = FirebaseApp.app()?.options.projectID, !projectID.isEmpty else {
            throw WorkoutTrendsStreamError.missingFirebaseConfig
        }

        let urlString = "https://\(Constants.functionsRegion)-\(projectID).cloudfunctions.net/\(Constants.streamFunctionName)"
        guard let url = URL(string: urlString) else {
            throw WorkoutTrendsStreamError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: params)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw WorkoutTrendsStreamError.httpError((response as? HTTPURLResponse)?.statusCode ?? -1)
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
                self.trends = text
                self.state = .ready
                receivedAnyChunk = true
            } else {
                self.trends = (self.trends ?? "") + text
            }
        }
    }
#endif
}

private enum WorkoutTrendsStreamError: LocalizedError {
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
