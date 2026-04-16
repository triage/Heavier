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
    @Published public var state: WorkoutTrendsServiceState = .idle

    private enum Constants {
        // Look back this many days when selecting lifts (used to compute payload)
        static let lookbackDays = 14
        // Require at least this many distinct days with lifts before calling the cloud function
        static let minDistinctLiftDaysForCloudCall = 3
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
    // Fetch lifts for the past two weeks, group by date and combine identical weight/reps by summing sets.
    public func fetchTrends() async throws -> Void {
        if let cached = loadCached() {
            state = .dismissed
            self.trends = cached
            return
        }

        let twoWeeksAgo = Calendar.current.date(byAdding: .day, value: -Constants.lookbackDays, to: Date()) ?? Date()
        let ymdFormatter = DateFormatter()
        ymdFormatter.dateFormat = "yyyy-MM-dd"

        // Capture Settings on main actor before entering background context
        let unitsLabel = Settings.shared.units.label

        state = .loading

        // Phase 1: Core Data work on a background context — continuation resumes with plain value types only.
        // No nested Task{} here: spawning an unstructured Task from inside performBackgroundTask runs it
        // on a non-actor executor, which causes actor-isolation violations in Release builds.
        typealias CoreDataResult = (liftData: [[String: Any]], trainingSplitData: [[String: Any]])
        let result: CoreDataResult = try await withCheckedThrowingContinuation { continuation in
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
                        ]
                    }

                    continuation.resume(returning: (liftData, trainingSplitData))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        guard result.liftData.count >= Constants.minDistinctLiftDaysForCloudCall else {
            state = .idle
            self.trends = nil
            return
        }

        // Phase 2: Firebase calls — directly async on the calling actor (no nested Task needed).
        // await releases the main actor while the network work happens on Firebase's internal queues.
        let preferredLanguage = Locale.preferredLanguages.first ?? "en"
        let userNotes = Settings.shared.userNotes

        do {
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
                return
            }

            var params: [String: Any] = [
                "lifts": result.liftData,
                "movementTypeRecommendation": movementTypeRecommendation,
                "preferredLanguage": preferredLanguage
            ]
            if !userNotes.isEmpty {
                params["userNotes"] = userNotes
            }

            let response = try await Functions.functions().httpsCallable("workout_trends").call(params)
            if let str = response.data as? String {
                state = .ready
                saveCached(str)
                self.trends = str
            } else {
                state = .idle
                self.trends = nil
            }
        } catch {
            print("error: \(error)")
            state = .idle
            self.trends = nil
        }
    }
    #endif
}

