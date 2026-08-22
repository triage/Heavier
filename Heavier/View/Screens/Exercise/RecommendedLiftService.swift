//
//  RecommendedLiftService.swift
//  Heavier
//
//  Created by Eric Schulte on 12/13/25.
//

import Foundation
import CoreData
#if canImport(FirebaseFunctions)
import FirebaseFunctions
#endif

public struct RecommendedLiftResponse: Codable, Sendable {
    let weight: Double
    let reps: Int
    let sets: Int
    let change: String?
    let reason: String?
}

public protocol AnyLift {
    var sets: Int16 { get }
    var reps: Int16 { get }
    var weight: Float { get }
    var timestamp: Date? { get }
}

extension Lift: AnyLift {}



@MainActor
@Observable
public class RecommendedLiftService {
    enum State {
        case idle
        case loading
        case ready
        case error
    }

    /// Which recommender to ask. Also records which one produced the value
    /// currently on screen.
    ///
    /// The order of `allCases` is the fallback order `fetchRecommendation()`
    /// walks: on-device first because it is free, private, and works offline;
    /// the cloud function when that is unavailable or unusable.
    enum Source: String, CaseIterable, Sendable {
        case onDevice = "on-device"
        case cloud
    }

    /// A cloud recommendation that never made it back as a recommendation.
    enum CloudError: Error, Equatable {
        /// Built against an SDK without FirebaseFunctions.
        case unavailable
        /// The callable answered with something that is not a recommendation.
        case malformedResponse
    }

    private enum Constants {
        /// Number of recent lifts pulled from Core Data. Grouped by day this is
        /// comfortably more history than either recommender needs.
        static let liftHistoryFetchLimit = 20
    }

    var state: State = .idle
    var sets: Int?
    var reps: Int?
    var weight: Double?
    var change: String?
    var reason: String?
    private(set) var source: Source?

    // MARK: - History

    /// Collapse a flat list of lifts into one entry per weight/rep combination
    /// per day, newest day first.
    ///
    /// `nonisolated` so it can run inside a Core Data `perform` block, where the
    /// managed objects are safe to touch, and hand back value types.
    nonisolated static func history(from lifts: [AnyLift]) -> [RecommendedLiftHistoryDay] {
        let dateFormatter = DateFormatter()
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        dateFormatter.dateFormat = "yyyy-MM-dd"

        // Step 1: Group lifts by date
        var liftsByDate: [String: [AnyLift]] = [:]
        for lift in lifts {
            guard let timestamp = lift.timestamp else { continue }
            let dateKey = dateFormatter.string(from: timestamp)
            liftsByDate[dateKey, default: []].append(lift)
        }

        // Step 2: For each date, combine lifts with same weight and reps
        var result: [RecommendedLiftHistoryDay] = []
        for (dateKey, liftsForDate) in liftsByDate {
            var liftsByWeightAndReps: [String: (weight: Float, reps: Int16, totalSets: Int16)] = [:]

            for lift in liftsForDate {
                let key = "\(lift.weight)_\(lift.reps)"
                if let existing = liftsByWeightAndReps[key] {
                    liftsByWeightAndReps[key] = (
                        weight: existing.weight,
                        reps: existing.reps,
                        totalSets: existing.totalSets + lift.sets
                    )
                } else {
                    liftsByWeightAndReps[key] = (
                        weight: lift.weight,
                        reps: lift.reps,
                        totalSets: lift.sets
                    )
                }
            }

            // Heaviest first, so the top set of a session is always `entries.first`.
            let entries = liftsByWeightAndReps.values
                .map {
                    RecommendedLiftHistoryEntry(
                        weight: Double(Lift.localize(weight: $0.weight)),
                        reps: Int($0.reps),
                        sets: Int($0.totalSets)
                    )
                }
                .sorted { lhs, rhs in
                    if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
                    return lhs.reps > rhs.reps
                }

            result.append(RecommendedLiftHistoryDay(date: dateKey, entries: entries))
        }

        return result.sorted { $0.date > $1.date }
    }

    /// The wire shape the `exercise_goal` cloud function expects.
    nonisolated static func payload(from history: [RecommendedLiftHistoryDay]) -> [[String: Any]] {
        history.map { day in
            [
                "date": day.date,
                "lifts": day.entries.map { entry in
                    [
                        "weight": entry.weight,
                        "reps": entry.reps,
                        "sets": entry.sets
                    ] as [String: Any]
                },
                "total_sets": day.totalSets
            ]
        }
    }

    func groupLiftsByDateCombinedByWeightAndReps(lifts: [AnyLift]) -> [[String: Any]] {
        Self.payload(from: Self.history(from: lifts))
    }

    private let exercise: Exercise
    private let recommendedLift: RecommendedLiftResponse?
    private let onDeviceGenerator: RecommendedLiftGenerating

    init(
        exercise: Exercise,
        recommendedLift: RecommendedLiftResponse?,
        onDeviceGenerator: RecommendedLiftGenerating = OnDeviceRecommendedLiftGenerator()
    ) {
        self.exercise = exercise
        self.recommendedLift = recommendedLift
        self.onDeviceGenerator = onDeviceGenerator
    }
    
    // Cache helpers: one response per exercise per day
    private func cacheKey() -> String {
        let idPart = exercise.id?.uuidString ?? (exercise.name ?? "unknown")
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: Date())
        return "recommendedLift:\(idPart):\(day)"
    }
    
    private func loadCachedResponse() -> RecommendedLiftResponse? {
        if let recommendedLift = recommendedLift {
            return recommendedLift
        }
        let key = cacheKey()
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        do {
            let decoded = try JSONDecoder().decode(RecommendedLiftResponse.self, from: data)
            return decoded
        } catch {
            UserDefaults.standard.removeObject(forKey: key)
            return nil
        }
    }
    
    private func saveCachedResponse(_ response: RecommendedLiftResponse) {
        let key = cacheKey()
        do {
            let data = try JSONEncoder().encode(response)
            UserDefaults.standard.set(data, forKey: key)
        } catch {
            // noop - don't block UI on cache failures
        }
    }
    
    private func applyResponse(_ response: RecommendedLiftResponse) {
        self.weight = response.weight
        self.reps = response.reps
        self.sets = response.sets
        self.change = response.change
        self.reason = response.reason
    }
    
    @discardableResult
    func fetchRecommendation() async throws -> RecommendedLiftResponse? {
        // Check cache first (one response per exercise per day)
        if let cached = loadCachedResponse() {
            applyResponse(cached)
            state = .ready
            return cached
        }

        state = .loading

        let moc = PersistenceController.shared.container.newBackgroundContext()
        
        // Capture the exercise reference on the main actor before going to background
        let exerciseObjectID = exercise.objectID
        let exerciseName = exercise.name
        let fetchLimit = Constants.liftHistoryFetchLimit

        // Fetch recent lifts and collapse them into value types inside the
        // background context, so nothing managed escapes onto the main actor.
        let history: [RecommendedLiftHistoryDay] = try await moc.perform {
            // Get the exercise in the background context
            guard let bgExercise = try? moc.existingObject(with: exerciseObjectID) as? Exercise else {
                return []
            }
            
            let request = Lift.CoreData.fetchRequest(exercise: bgExercise, ascending: false)
            request.fetchLimit = fetchLimit
            let recentLifts = try moc.fetch(request)

            guard !recentLifts.isEmpty else { return [] }
            return Self.history(from: recentLifts)
        }

        guard !history.isEmpty else {
            state = .idle
            return nil
        }

        for source in Source.allCases {
            do {
                let response = try await Self.request(
                    source,
                    exerciseName: exerciseName,
                    lifts: history,
                    onDeviceGenerator: onDeviceGenerator
                )
                finish(with: response, source: source)
                return response
            } catch {
                // Every source is allowed to decline — on-device because the
                // device cannot serve it, cloud because the network is down.
                // Only running out of sources is a failure.
                print("\(source.rawValue) recommendation unavailable: \(error)")
            }
        }

        state = .error
        return nil
    }

    private func finish(with response: RecommendedLiftResponse, source: Source) {
        saveCachedResponse(response)
        applyResponse(response)
        self.source = source
        state = .ready
    }

    // MARK: - Asking a specific recommender

    /// Ask one named recommender for a daily goal.
    ///
    /// `fetchRecommendation()` walks `Source.allCases` through this; tests call
    /// it directly with each source to put the two answers side by side.
    /// Nothing here touches the main actor or Core Data — everything the
    /// recommenders need arrives as value types — so a caller can supply a
    /// synthetic history without standing up a managed object context.
    ///
    /// - Parameters:
    ///   - source: which recommender to ask.
    ///   - exerciseName: used by the on-device prompt. The cloud function is
    ///     never told which exercise this is, so it ignores this.
    ///   - lifts: recent training days, newest first.
    ///   - onDeviceGenerator: seam for tests; ignored when `source` is `.cloud`.
    /// - Throws: `OnDeviceRecommendationError` or `CloudError` when the chosen
    ///   recommender cannot answer.
    nonisolated static func request(
        _ source: Source,
        exerciseName: String?,
        lifts: [RecommendedLiftHistoryDay],
        goal: Settings.Goal = Settings.shared.goal,
        units: Settings.Units = Settings.shared.units,
        preferredLanguage: String = Locale.preferredLanguages.first ?? "en",
        onDeviceGenerator: RecommendedLiftGenerating = OnDeviceRecommendedLiftGenerator()
    ) async throws -> RecommendedLiftResponse {
        switch source {
        case .onDevice:
            return try await onDeviceGenerator.recommendation(
                for: RecommendedLiftInput(
                    exerciseName: exerciseName,
                    history: lifts,
                    goal: goal,
                    units: units,
                    preferredLanguage: preferredLanguage
                )
            )
        case .cloud:
            return try await cloudRecommendation(
                lifts: lifts,
                goal: goal,
                preferredLanguage: preferredLanguage
            )
        }
    }

    private nonisolated static func cloudRecommendation(
        lifts: [RecommendedLiftHistoryDay],
        goal: Settings.Goal,
        preferredLanguage: String
    ) async throws -> RecommendedLiftResponse {
        #if canImport(FirebaseFunctions)
        let response = try await Functions.functions().httpsCallable("exercise_goal").call([
            "lifts": payload(from: lifts),
            "goal": goal.jsonDescription,
            "preferredLanguage": preferredLanguage
        ])
        guard let dict = response.data as? [String: Any] else {
            throw CloudError.malformedResponse
        }
        let jsonData = try JSONSerialization.data(withJSONObject: dict, options: [])
        return try JSONDecoder().decode(RecommendedLiftResponse.self, from: jsonData)
        #else
        throw CloudError.unavailable
        #endif
    }
}
