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

public struct RecommendedLiftResponse: Codable, Sendable, Equatable {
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

    var state: State = .idle
    var sets: Int?
    var reps: Int?
    var weight: Double?
    var change: String?
    var reason: String?
    /// The raw `progress` object `exercise_goal` returns when `fetchRecommendation(todayLifts:)`
    /// sent today's lifts and the goal was fetched from the network (not the daily cache).
    /// Decode it with `GoalProgressService.progress(fromResponseData:recommendedGoal:)`.
    /// Not cached: it describes today's lifts at the moment of the request.
    var progressData: Any?
    #if !APPCLIP
    /// Today's lifts judged against the goal. When the lifter clearly won't hit the
    /// recommended goal (short on reps, or settled on a lighter weight), the
    /// `lift_goal_progress` cloud function lowers it, `isAdjusted` is true and `goal`
    /// is the adjusted goal. Nil until there's a goal and at least one lift today.
    var progress: GoalProgress?

    /// The adjusted goal to show in place of the recommended one, if today's lifts
    /// show the lifter won't hit the recommendation (same rules as the Siri reply).
    var adjustedProgress: GoalProgress? {
        guard let progress, progress.isAdjusted else { return nil }
        return progress
    }
    #endif

    /// Today's recommended goal as last fetched or loaded from the cache
    private(set) var recommendation: RecommendedLiftResponse?
    #if !APPCLIP
    /// Bumped by every `refreshProgress()` so a slow, older judgement can't overwrite a newer one
    private var progressGeneration = 0
    #endif

    /// Today's lifts as the `todayLifts` / `lifts` payload of `exercise_goal` and
    /// `lift_goal_progress`: oldest first, weights in display units.
    nonisolated static func todayLiftsPayload(_ lifts: [AnyLift], localizeWeight: (Float) -> Float = { Lift.localize(weight: $0) }) -> [[String: Any]] {
        lifts.map { lift in
            [
                "weight": Double(localizeWeight(lift.weight)),
                "reps": Int(lift.reps),
                "sets": Int(lift.sets),
            ]
        }
    }
    
    func groupLiftsByDateCombinedByWeightAndReps(lifts: [AnyLift]) -> [[String: Any]] {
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
        var result: [[String: Any]] = []
        for (dateKey, liftsForDate) in liftsByDate {
            // Group by weight and reps combination
            var combinedLifts: [[String: Any]] = []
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
            
            // Convert to array of dictionaries
            for (_, combined) in liftsByWeightAndReps {
                combinedLifts.append([
                    "weight": Double(Lift.localize(weight: combined.weight)),
                    "reps": Int(combined.reps),
                    "sets": Int(combined.totalSets)
                ])
            }
            
            result.append([
                "date": dateKey,
                "lifts": combinedLifts,
                "total_sets": combinedLifts.reduce(0) { $0 + ($1["sets"] as? Int ?? 0) }
            ])
        }
        
        return result.sorted { a, b in
            guard let dateA = a["date"] as? String, let dateB = b["date"] as? String else {
            return false
            }
            return dateA > dateB
        }
    }
    
    private let exercise: Exercise
    private let recommendedLift: RecommendedLiftResponse?
    private let todayLiftsProvider: () -> [AnyLift]
    #if !APPCLIP
    private let goalProgressService: GoalProgressService

    /// - Parameters:
    ///   - goalProgressService: Judges today's lifts against the goal (and adjusts it).
    ///   - todayLifts: Today's lifts for the exercise, oldest first. Defaults to the
    ///     exercise's lifts from its context.
    init(
        exercise: Exercise,
        recommendedLift: RecommendedLiftResponse?,
        goalProgressService: GoalProgressService = GoalProgressService(),
        todayLifts: (() -> [AnyLift])? = nil
    ) {
        self.exercise = exercise
        self.recommendedLift = recommendedLift
        self.goalProgressService = goalProgressService
        self.todayLiftsProvider = todayLifts ?? { [exercise] in exercise.liftsToday() ?? [] }
    }
    #else
    /// The App Clip has no goal progress (no `GoalProgressService` / Firebase Functions).
    init(exercise: Exercise, recommendedLift: RecommendedLiftResponse?) {
        self.exercise = exercise
        self.recommendedLift = recommendedLift
        self.todayLiftsProvider = { [exercise] in exercise.liftsToday() ?? [] }
    }
    #endif

    /// Fetches today's goal, then judges today's lifts against it (see `progress`).
    /// Today's lifts go along with the goal request, so a freshly fetched goal comes back
    /// already judged and no second round trip is needed.
    func load() async throws {
        let todayLifts = todayLiftsProvider()
        try await fetchRecommendation(todayLifts: todayLifts.isEmpty ? nil : todayLifts)
        await refreshProgress()
    }

    /// Re-judges today's lifts against the goal, e.g. after a lift is added, edited or
    /// deleted. Uses the progress `exercise_goal` returned with the goal when there is
    /// one, otherwise asks `lift_goal_progress` (falling back to the local judgement).
    func refreshProgress() async {
        #if !APPCLIP
        progressGeneration += 1
        let generation = progressGeneration
        let prefetched = progressData
        // Only valid for the lifts it was fetched with
        progressData = nil

        guard let recommendation else {
            progress = nil
            return
        }
        let todayLifts = todayLiftsProvider()
        guard !todayLifts.isEmpty else {
            progress = nil
            return
        }
        let result = await goalProgressService.progress(goal: recommendation, lifts: todayLifts, prefetched: prefetched)
        guard generation == progressGeneration else { return }
        progress = result
        #endif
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
        self.recommendation = response
        self.weight = response.weight
        self.reps = response.reps
        self.sets = response.sets
        self.change = response.change
        self.reason = response.reason
    }
    
    /// - Parameter todayLifts: Today's lifts for the exercise, oldest first, including one
    ///   being recorded. When given and the goal isn't cached, `exercise_goal` also judges
    ///   them against the new goal (see `progressData`), saving a second round trip.
    @discardableResult
    func fetchRecommendation(todayLifts: [AnyLift]? = nil) async throws -> RecommendedLiftResponse? {
        progressData = nil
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

        // Fetch recent lifts and encode them in the background context
        let liftsArray: [Lift] = try await moc.perform {
            // Get the exercise in the background context
            guard let bgExercise = try? moc.existingObject(with: exerciseObjectID) as? Exercise else {
                return []
            }
            
            let request = Lift.CoreData.fetchRequest(exercise: bgExercise, ascending: false)
            request.fetchLimit = 20
            let recentLifts = try moc.fetch(request)

            guard !recentLifts.isEmpty else { return [] }
            return recentLifts
        }

        guard !liftsArray.isEmpty else {
            state = .idle
            return nil
        }

        let groupedAndSorted = groupLiftsByDateCombinedByWeightAndReps(lifts: liftsArray)

        #if canImport(FirebaseFunctions)
        do {
            let goal = Settings.shared.goal.jsonDescription
            let preferredLanguage = Locale.preferredLanguages.first ?? "en"
            var payload: [String: Any] = [
                "lifts": groupedAndSorted,
                "goal": goal,
                "preferredLanguage": preferredLanguage
            ]
            if let todayLifts {
                payload["todayLifts"] = Self.todayLiftsPayload(todayLifts)
            }
            let response = try await Functions.functions().httpsCallable("exercise_goal").call(payload)
            guard var dict = response.data as? [String: Any] else {
                state = .error
                return nil
            }
            // Kept out of the decoded (and cached) goal
            progressData = dict.removeValue(forKey: "progress")
            let jsonData = try JSONSerialization.data(withJSONObject: dict, options: [])
            let decoded = try JSONDecoder().decode(RecommendedLiftResponse.self, from: jsonData)

            self.saveCachedResponse(decoded)
            self.applyResponse(decoded)
            state = .ready

            return decoded
        } catch {
            print("Network error: \(error)")
            state = .error
            return nil
        }
        #else
        state = .idle
        return nil
        #endif
    }
}

