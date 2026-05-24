//
//  PlanService.swift
//  Heavier
//

import Foundation
import CoreData
#if canImport(FirebaseFunctions)
import FirebaseFunctions
#endif

@MainActor
@Observable
public class PlanService {

    /// The most recently fetched plan. Views observing this service render whatever is here;
    /// callers don't need to wire up their own state.
    public var plan: [ExercisePlan] = []
    private(set) var isLoading = false
    private(set) var errorMessage: String? = nil

    private static let recentLiftsFetchLimit = 20
    /// Maximum exercises sent to the cloud function per movement type.
    /// Prioritises exercises with recent lift history; excess placeholders are dropped.
    private static let maxExercisesPerMovementType = 15

    // MARK: - Fetch

    @discardableResult
    func fetchPlan(for movementTypes: [MovementType]) async -> [ExercisePlan] {
        if let cached = loadCached(movementTypes: movementTypes) {
            self.plan = cached
            return cached
        }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        // Capture main-actor values before crossing into background
        let isImperial = Settings.shared.units == .imperial
        let conversionFactor = Constants.Measurement.Conversion.MetricImperialConversion.factor
        let fetchLimit = PlanService.recentLiftsFetchLimit
        let movementTypeRaws = movementTypes.map { $0.rawValue }

        let moc = PersistenceController.shared.container.newBackgroundContext()

        do {
            let exercisesPayload: [[String: Any]] = try await moc.perform {
                let request = NSFetchRequest<Exercise>(entityName: Exercise.entity().name!)
                request.predicate = NSPredicate(format: "movementType IN %@", movementTypeRaws)
                request.sortDescriptors = [NSSortDescriptor(keyPath: \Exercise.name, ascending: true)]
                let exercises = try moc.fetch(request)

                var payload: [[String: Any]] = []
                for exercise in exercises {
                    let liftRequest = Lift.CoreData.fetchRequest(exercise: exercise, ascending: false)
                    liftRequest.fetchLimit = fetchLimit
                    let lifts = (try? moc.fetch(liftRequest)) ?? []
                    let sessions = Self.groupLiftsByDate(
                        lifts: lifts,
                        isImperial: isImperial,
                        conversionFactor: conversionFactor
                    )
                    payload.append([
                        "name": exercise.name ?? "",
                        "movementType": exercise.movementType ?? (movementTypeRaws.first ?? ""),
                        "recentLifts": sessions
                    ])
                }
                // Sort exercises with recent lift history first, then cap per movement type
                // so placeholder content doesn't crowd out exercises the user actually does.
                let sorted = payload.sorted {
                    (($0["recentLifts"] as? [[String: Any]])?.count ?? 0) >
                    (($1["recentLifts"] as? [[String: Any]])?.count ?? 0)
                }
                var countPerType: [String: Int] = [:]
                var capped: [[String: Any]] = []
                for item in sorted {
                    let mt = item["movementType"] as? String ?? ""
                    let count = countPerType[mt, default: 0]
                    guard count < PlanService.maxExercisesPerMovementType else { continue }
                    capped.append(item)
                    countPerType[mt] = count + 1
                }
                return capped
            }

            guard !exercisesPayload.isEmpty else { return [] }

            #if canImport(FirebaseFunctions)
            let goal = Settings.shared.goal.jsonDescription
            let preferredLanguage = Locale.preferredLanguages.first ?? "en"
            let response = try await Functions.functions().httpsCallable("workout_plan").call([
                "movementTypes": movementTypeRaws,
                "exercises": exercisesPayload,
                "goal": goal,
                "preferredLanguage": preferredLanguage
            ])

            guard let array = response.data as? [[String: Any]] else {
                errorMessage = "Unexpected response format"
                return []
            }

            let plan = hydrate(array, movementTypes: movementTypes)
            saveCached(array, movementTypes: movementTypes)
            self.plan = plan
            return plan
            #else
            return fetchExercisesFromViewContext(movementTypes: movementTypes)
                .map { ExercisePlan(exercise: $0) }
            #endif
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }

    // MARK: - Hydration

    private func hydrate(_ array: [[String: Any]], movementTypes: [MovementType]) -> [ExercisePlan] {
        let exercises = fetchExercisesFromViewContext(movementTypes: movementTypes)
        var nameToExercise: [String: Exercise] = [:]
        for ex in exercises {
            if let name = ex.name { nameToExercise[name] = ex }
        }
        return array.compactMap { item in
            guard
                let name = item["exerciseName"] as? String,
                let exercise = nameToExercise[name],
                let rlDict = item["recommendedLift"] as? [String: Any],
                let jsonData = try? JSONSerialization.data(withJSONObject: rlDict),
                let rl = try? JSONDecoder().decode(RecommendedLiftResponse.self, from: jsonData)
            else { return nil }
            return ExercisePlan(exercise: exercise, recommendedLift: rl)
        }
    }

    private func fetchExercisesFromViewContext(movementTypes: [MovementType]) -> [Exercise] {
        let viewContext = PersistenceController.shared.container.viewContext
        let request = NSFetchRequest<Exercise>(entityName: Exercise.entity().name!)
        let movementTypeRaws = movementTypes.map { $0.rawValue }
        request.predicate = NSPredicate(format: "movementType IN %@", movementTypeRaws)
        return (try? viewContext.fetch(request)) ?? []
    }

    // MARK: - Lift session grouping

    nonisolated static func groupLiftsByDate(
        lifts: [Lift],
        isImperial: Bool,
        conversionFactor: Float
    ) -> [[String: Any]] {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"

        var byDate: [String: [(weight: Float, reps: Int16, sets: Int16)]] = [:]
        for lift in lifts {
            guard let ts = lift.timestamp else { continue }
            byDate[formatter.string(from: ts), default: []].append((lift.weight, lift.reps, lift.sets))
        }

        var sessions: [[String: Any]] = []
        for (dateKey, dayLifts) in byDate {
            var combined: [String: (weight: Float, reps: Int16, totalSets: Int16)] = [:]
            for (w, r, s) in dayLifts {
                let k = "\(w)_\(r)"
                if let existing = combined[k] {
                    combined[k] = (existing.weight, existing.reps, existing.totalSets + s)
                } else {
                    combined[k] = (w, r, s)
                }
            }
            let liftsArray: [[String: Any]] = combined.values.map { entry in
                let localizedWeight = isImperial ? entry.weight * conversionFactor : entry.weight
                return [
                    "weight": Double(localizedWeight),
                    "reps": Int(entry.reps),
                    "sets": Int(entry.totalSets)
                ]
            }
            sessions.append(["date": dateKey, "lifts": liftsArray])
        }
        return sessions.sorted { ($0["date"] as? String ?? "") > ($1["date"] as? String ?? "") }
    }

    // MARK: - Cache (per movement types, goal, and calendar day)

    private enum CacheKeys {
        static let prefix = "planService:"
        static let lastSaveDate = "planService:lastSaveDate"
    }

    private func todayString() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private func cacheKey(movementTypes: [MovementType]) -> String {
        let goal = Settings.shared.goal.jsonDescription
        let movementTypeRawsJoined = movementTypes.map { $0.rawValue }.joined(separator: ",")
        return "\(CacheKeys.prefix)\(movementTypeRawsJoined):\(goal):\(todayString())"
    }

    /// Removes all planService cache entries written on a previous day.
    private func clearStaleCache() {
        let today = todayString()
        guard UserDefaults.standard.string(forKey: CacheKeys.lastSaveDate) != today else { return }
        let staleKeys = UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(CacheKeys.prefix) && $0 != CacheKeys.lastSaveDate }
        staleKeys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        UserDefaults.standard.set(today, forKey: CacheKeys.lastSaveDate)
    }

    private func loadCached(movementTypes: [MovementType]) -> [ExercisePlan]? {
        clearStaleCache()
        let key = cacheKey(movementTypes: movementTypes)
        guard
            let data = UserDefaults.standard.data(forKey: key),
            let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return nil }
        let plan = hydrate(array, movementTypes: movementTypes)
        return plan.isEmpty ? nil : plan
    }

    private func saveCached(_ array: [[String: Any]], movementTypes: [MovementType]) {
        let key = cacheKey(movementTypes: movementTypes)
        if let data = try? JSONSerialization.data(withJSONObject: array) {
            UserDefaults.standard.set(data, forKey: key)
            UserDefaults.standard.set(todayString(), forKey: CacheKeys.lastSaveDate)
        }
    }
}
