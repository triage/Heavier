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

public enum WorkoutTrendsServiceState: Equatable {
    case idle
    case ready
    case loading
    case dismissed
    /// The pipeline threw before producing any trends text. Distinct from
    /// `.idle` (not enough history to ask at all) so the UI can offer a retry
    /// rather than leaving the user on a spinner that never resolves.
    case failed
}

@MainActor
public class WorkoutTrendsService: ObservableObject {

    // Publicly observable trends payload returned by the cloud function
    @Published public var trends: String?
    @Published public var movementTypeRecommendation: [String]?
    @Published public var state: WorkoutTrendsServiceState = .idle
    /// Description of the failure behind `.failed`, for display alongside a retry.
    @Published public var errorMessage: String?

    /// In-flight work, so concurrent callers join the running request instead of
    /// starting a second one. `loadTrendsIfNeeded` kicks off the trends stream and
    /// the recommendation pipeline in parallel, and `onAppear` can fire more than
    /// once per launch.
    private var inFlightTrendsFetch: Task<Void, Error>?
    private var inFlightRecommendation: Task<[String], Error>?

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
        /// Name of the callable that recommends which movement types to train next
        static let movementTypeFunctionName = "movement_type_recommendation"
        /// Language tag sent when the device reports no preferred language
        static let fallbackLanguage = "en"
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
        errorMessage = nil
        state = .idle
    }

    /// Whether today's trends still need fetching — false while a fetch is running
    /// and false once today's trends are cached, so a foreground pass can safely
    /// re-run the pipeline after a date rollover without refetching on every
    /// app switch.
    public var needsFetchForToday: Bool {
        guard inFlightTrendsFetch == nil, state != .loading else { return false }
        return loadCached() == nil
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
    /// Fetches recent lifts, asks for a movement-type recommendation, then streams
    /// trends from workout_trends_stream. Transitions to .ready on the first token
    /// so the UI renders progressively.
    ///
    /// Always leaves a terminal state: `.ready` with text, `.idle` when there isn't
    /// enough history to ask, or `.failed` with an `errorMessage`. It never stays on
    /// `.loading`, which used to strand the sheet on a spinner with no way out.
    /// Concurrent callers join the in-flight fetch instead of starting a second one.
    public func fetchTrends() async throws {
        if let existing = inFlightTrendsFetch {
            return try await existing.value
        }
        let fetch = Task { @MainActor in
            try await self.performFetchTrends()
        }
        inFlightTrendsFetch = fetch
        defer { inFlightTrendsFetch = nil }
        try await fetch.value
    }

    private func performFetchTrends() async throws {
        state = .loading
        errorMessage = nil

        do {
            let result = try await loadLiftPayload()

            guard result.liftData.count >= Constants.minDistinctLiftDaysForCloudCall else {
                state = .idle
                self.trends = nil
                return
            }

            // The recommendation is an optional input to the stream (see
            // workout_trends_stream's docstring), so its failure must not take the
            // trends call down with it — a flaky callable used to mean no trends at all.
            let recommendation = (try? await requestMovementTypeRecommendation(trainingSplit: result.trainingSplitData)) ?? []

            var params: [String: Any] = [
                "lifts": result.liftData,
                "preferredLanguage": Locale.preferredLanguages.first ?? Constants.fallbackLanguage
            ]
            if !recommendation.isEmpty {
                params["movementTypeRecommendation"] = recommendation
            }
            let userNotes = Settings.shared.userNotes
            if !userNotes.isEmpty {
                params["userNotes"] = userNotes
            }

            try await streamTrends(params: params)

            guard let completed = self.trends, !completed.isEmpty else {
                throw WorkoutTrendsStreamError.emptyResponse
            }
            saveCached(completed)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                // Whoever cancelled decides what happens next; don't ask the user to retry.
                state = (self.trends?.isEmpty == false) ? .ready : .idle
            } else {
                state = .failed
                errorMessage = error.localizedDescription
            }
            throw error
        }
    }

    /// Fetches the movement-type recommendation independently of the trends stream
    /// so callers (e.g. loadTrendsIfNeeded) can warm the plan cache in parallel with
    /// the longer-running trends streaming call. Returns an empty array when there
    /// isn't enough lift history or the cloud function returns nothing.
    public func fetchMovementTypeRecommendation() async throws -> [String] {
        try await requestMovementTypeRecommendation(trainingSplit: nil)
    }

    /// Shared implementation behind both the standalone recommendation call and the
    /// one `fetchTrends` needs. Concurrent callers join the in-flight request, so a
    /// launch that starts both pipelines pays for one callable invocation, not two.
    /// - Parameter trainingSplit: an already-loaded split payload, or nil to load one.
    private func requestMovementTypeRecommendation(trainingSplit: [[String: Any]]?) async throws -> [String] {
        if let existing = inFlightRecommendation {
            return try await existing.value
        }
        let request = Task { @MainActor in
            try await self.performFetchMovementTypeRecommendation(trainingSplit: trainingSplit)
        }
        inFlightRecommendation = request
        defer { inFlightRecommendation = nil }
        return try await request.value
    }

    private func performFetchMovementTypeRecommendation(trainingSplit: [[String: Any]]?) async throws -> [String] {
        let splitData: [[String: Any]]
        if let trainingSplit {
            splitData = trainingSplit
        } else {
            let result = try await loadLiftPayload()
            guard result.liftData.count >= Constants.minDistinctLiftDaysForCloudCall else {
                return []
            }
            splitData = result.trainingSplitData
        }

        var movementTypeParams: [String: Any] = [
            "trainingSplit": splitData,
            "preferredLanguage": Locale.preferredLanguages.first ?? Constants.fallbackLanguage
        ]
        let userNotes = Settings.shared.userNotes
        if !userNotes.isEmpty {
            movementTypeParams["userNotes"] = userNotes
        }

        let response = try await Functions.functions()
            .httpsCallable(Constants.movementTypeFunctionName)
            .call(movementTypeParams)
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
                            "movementTypes": day.movementTypes.map { $0.rawValue },
                            "setsByMovementType": Dictionary(
                                uniqueKeysWithValues: day.setsByMovementType.map { ($0.key.rawValue, $0.value) }
                            )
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

        guard receivedAnyChunk else {
            throw WorkoutTrendsStreamError.emptyResponse
        }
    }
#endif
}

private enum WorkoutTrendsStreamError: LocalizedError {
    case missingFirebaseConfig
    case invalidURL
    case httpError(Int)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .missingFirebaseConfig:
            return "Firebase configuration not available"
        case .invalidURL:
            return "Could not build streaming endpoint URL"
        case .httpError(let code):
            return "Server returned HTTP \(code)"
        case .emptyResponse:
            return "The server didn't return any trends"
        }
    }
}
