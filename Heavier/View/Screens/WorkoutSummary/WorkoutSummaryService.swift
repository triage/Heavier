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
    /// Fetch today's lifts and generate a summary via the cloud function
    public func fetchSummary() async {
        // Check cache first
        if let cachedSummary = getCachedSummary() {
            self.summary = cachedSummary
            state = .ready
            return
        }
        
        state = .loading

        let ymdFormatter = DateFormatter()
        ymdFormatter.dateFormat = "yyyy-MM-dd"

        do {
            let summary: String? = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
                PersistenceController.shared.container.performBackgroundTask { moc in
                    do {
                        // Get start of the target date (use provided date or default to today)
                        let calendar = Calendar.current
                        let targetDate = self.date ?? Date()
                        let startOfDay = calendar.startOfDay(for: targetDate)
                        
                        // Calculate end of day for the predicate
                        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
                            continuation.resume(returning: nil)
                            return
                        }

                        // Fetch lifts from the target date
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
                        }.map { lift in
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

                        // Get unique exercise names from today's lifts
                        let exerciseNames = Set(lifts.compactMap { $0.exercise?.name })

                        // Fetch historical lifts for each exercise (last 3 weeks, excluding today)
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

                        #if canImport(FirebaseFunctions)
                        Task {
                            do {
                                let userNotes = Settings.shared.userNotes
                                var params: [String: Any] = ["lifts": liftData]
                                if !userNotes.isEmpty {
                                    params["userNotes"] = userNotes
                                }
                                if !exerciseHistory.isEmpty {
                                    params["exerciseHistory"] = exerciseHistory
                                }

                                let preferredLanguage = Locale.preferredLanguages.first ?? "en"
                                params["preferredLanguage"] = preferredLanguage

                                let response = try await Functions.functions().httpsCallable("workout_summary").call(params)
                                if let str = response.data as? String {
                                    continuation.resume(returning: str)
                                } else {
                                    continuation.resume(returning: nil)
                                }
                            } catch {
                                print("Error fetching workout summary: \(error)")
                                continuation.resume(throwing: error)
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

            if let summary = summary {
                // Cache the summary before setting state
                cacheSummary(summary)
                self.summary = summary
                state = .ready
            } else {
                let dateString = self.date != nil ? "that date" : "today"
                state = .error("No lifts found for \(dateString)")
            }
        } catch {
            state = .error(error.localizedDescription)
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

