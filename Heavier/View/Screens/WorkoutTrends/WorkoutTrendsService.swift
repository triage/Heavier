//
//  WorkoutTrendsService.swift
//  Heavier
//
//  Created by GitHub Copilot on 01/03/26.
//

import Foundation
import CoreData
#if canImport(FirebaseFunctions)
import FirebaseFunctions
#endif

@MainActor
@Observable
public class WorkoutTrendsService {
    // Publicly observable trends payload returned by the cloud function
    public var trends: [[String: Any]]?

    // Cache key uses the current day so we only call once per day
    private func cacheKey() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: Date())
        return "workoutTrends:\(day)"
    }

    public init() {}

    private func loadCached() -> [[String: Any]]? {
        let key = cacheKey()
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []) else {
            UserDefaults.standard.removeObject(forKey: key)
            return nil
        }
        if let array = obj as? [[String: Any]] {
            return array
        }
        if let dict = obj as? [String: Any] {
            return [dict]
        }
        return nil
    }

    private func saveCached(_ payload: [[String: Any]]) {
        let key = cacheKey()
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: []) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // Fetch lifts for the past two weeks, group by date and combine identical weight/reps by summing sets.
    @discardableResult
    public func fetchTrends() async throws -> [[String: Any]]? {
        if let cached = loadCached() {
            self.trends = cached
            return cached
        }

        let moc = PersistenceController.shared.container.newBackgroundContext()

        let twoWeeksAgo = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()

        // Fetch lifts in background context
        let lifts: [Lift] = try await moc.perform {
            let request: NSFetchRequest<Lift> = Lift.fetchRequest()
            request.predicate = NSPredicate(format: "timestamp >= %@", twoWeeksAgo as CVarArg)
            request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
            let results = try moc.fetch(request)
            return results
        }

        guard !lifts.isEmpty else { return nil }

        // Group by date (yyyy-MM-dd) and combine lifts by weight+reps
        let dateFormatter = DateFormatter()
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        dateFormatter.dateFormat = "yyyy-MM-dd"

        var liftsByDate: [String: [Lift]] = [:]
        for lift in lifts {
            guard let ts = lift.timestamp else { continue }
            let dateKey = dateFormatter.string(from: ts)
            liftsByDate[dateKey, default: []].append(lift)
        }

        var payload: [[String: Any]] = []
        for date in liftsByDate.keys.sorted(by: >) {
            guard let liftsForDate = liftsByDate[date] else { continue }

            var combined: [String: (weight: Float, reps: Int16, sets: Int16)] = [:]
            for l in liftsForDate {
                let key = "\(l.weight)_\(l.reps)"
                if let existing = combined[key] {
                    combined[key] = (weight: existing.weight, reps: existing.reps, sets: existing.sets + l.sets)
                } else {
                    combined[key] = (weight: l.weight, reps: l.reps, sets: l.sets)
                }
            }

            let liftsArray: [[String: Any]] = combined.map { (_, v) in
                ["weight": Double(Lift.localize(weight: v.weight)), "reps": Int(v.reps), "sets": Int(v.sets)]
            }

            payload.append(["date": date, "lifts": liftsArray, "total_sets": liftsArray.reduce(0) { $0 + ($1["sets"] as? Int ?? 0) }])
        }

        #if canImport(FirebaseFunctions)
        do {
            let response = try await Functions.functions().httpsCallable("workout_trends").call(["lifts": payload])
            if let dict = response.data as? [String: Any] {
                // cloud returned a dictionary - try to wrap into array for storage/consumption
                let wrapped: [[String: Any]] = [dict]
                self.trends = wrapped
                saveCached(wrapped)
                return wrapped
            } else if let arr = response.data as? [[String: Any]] {
                self.trends = arr
                saveCached(arr)
                return arr
            } else {
                // Unexpected shape: store and return the local payload
                self.trends = payload
                saveCached(payload)
                return payload
            }
        } catch {
            // On error, fall back to the locally computed payload
            self.trends = payload
            saveCached(payload)
            return payload
        }
        #else
        self.trends = payload
        saveCached(payload)
        return payload
        #endif
    }
}
