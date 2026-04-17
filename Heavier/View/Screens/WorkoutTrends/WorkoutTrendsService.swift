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

        state = .loading
        // Perform all Core Data work on a background context and return a markdown String
        let trends: String? = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
            PersistenceController.shared.container.performBackgroundTask { moc in
                do {
                    // Fetch lifts as managed objects on the background context so we can also read the related exercise name
                    let request: NSFetchRequest<Lift> = Lift.fetchRequest()
                   request.predicate = NSPredicate(format: "timestamp >= %@", twoWeeksAgo as CVarArg)
                    request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]

                    let lifts: [Lift] = try moc.fetch(request)

                    let liftData = lifts.filter {
                        $0.exercise?.name != nil
                    }.map { lift in
                        return [
                            "timestamp": ymdFormatter.string(from: lift.timestamp!),
                            "weight": lift.weightLocalized.weight,
                            "reps": lift.reps as Any,
                            "sets": lift.sets as Any,
                            "exercise": lift.exercise!.name! as Any,
                            "units": Settings.shared.units.label
                        ]
                    }
                    
                    if liftData.count < Constants.minDistinctLiftDaysForCloudCall {
                        continuation.resume(returning: nil)
                        return
                    }
                    
                    // Get training split breakdown by date
                    let trainingSplitData = lifts.trainingMovementTypesByDate().map { day in
                        [
                            "date": day.date,
                            "movementTypes": day.movementTypes.map { $0.rawValue }
                        ]
                    }
                    
                    
                    // Call cloud functions asynchronously — use Task so we can resume the continuation when it completes
                    #if canImport(FirebaseFunctions)
                    Task {
                        do {
                            let preferredLanguage = Locale.preferredLanguages.first ?? "en"
                            let userNotes = Settings.shared.userNotes
                            var movementTypeParams: [String: Any] = [
                                "trainingSplit": trainingSplitData,
                                "preferredLanguage": preferredLanguage
                            ]
                            if !userNotes.isEmpty {
                                movementTypeParams["userNotes"] = userNotes
                            }
                            let movementTypeRecommendationResponse = try await Functions.functions().httpsCallable("movement_type_recommendation").call(movementTypeParams)
                            guard let movementTypeRecommendation = movementTypeRecommendationResponse.data as? [String] else {
                                continuation.resume(returning: nil)
                                return
                            }
                            if movementTypeRecommendation.isEmpty {
                                continuation.resume(returning: nil)
                                return
                            }
                            var params: [String: Any] = [
                                "lifts": liftData,
                                "movementTypeRecommendation": movementTypeRecommendation
                            ]
                            if !userNotes.isEmpty {
                                params["userNotes"] = userNotes
                            }
                            params["preferredLanguage"] = preferredLanguage
                            let response = try await Functions.functions().httpsCallable("workout_trends").call(params)
                            if let str = response.data as? String {
                                continuation.resume(returning: str)
                            } else {
                                continuation.resume(returning: nil)
                            }
                        } catch(let error) {
                            print("error: \(error)")
                            continuation.resume(returning: nil)
                        }
                    }
                    #else
                    continuation.resume(returning: nil)
                    #endif
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        // back on mainactor
        if let trends = trends {
            state = .ready
            saveCached(trends)
        } else {
            state = .idle
        }
        self.trends = trends
    }
    #endif
}

