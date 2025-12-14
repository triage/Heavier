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

public struct RecommendedLiftResponse: Codable {
    let weight: Double
    let reps: Int
    let sets: Int
    let change: String?
}

@MainActor
@Observable
class RecommendedLiftService {
    var sets: Int?
    var reps: Int?
    var weight: Double?
    var change: String?
    
    private let exercise: Exercise
    private let recommendedLift: RecommendedLiftResponse?
    
    init(exercise: Exercise, recommendedLift: RecommendedLiftResponse?) {
        self.exercise = exercise
        self.recommendedLift = recommendedLift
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
    }
    
    @discardableResult
    func fetchRecommendation() async throws -> RecommendedLiftResponse? {
        // Check cache first (one response per exercise per day)
        if let cached = loadCachedResponse() {
            applyResponse(cached)
            return cached
        }
        
        let moc = PersistenceController.shared.container.newBackgroundContext()
        
        // Fetch recent lifts and encode them in the background context
        let liftsArray: [[String: Any]] = try await moc.perform {
            let request = Lift.CoreData.fetchRequest(exercise: self.exercise, ascending: false)
            request.fetchLimit = 5
            let recentLifts = try moc.fetch(request)
            
            guard !recentLifts.isEmpty else { return [] }
            
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(recentLifts)
            let json = try JSONSerialization.jsonObject(with: data, options: [])
            return (json as? [[String: Any]]) ?? []
        }
        
        guard !liftsArray.isEmpty else { return nil }
        
        #if canImport(FirebaseFunctions)
        do {
            let response = try await Functions.functions().httpsCallable("exercise_goal").call(["lifts": liftsArray])
            guard let dict = response.data as? [String: Any] else { return nil }
            let jsonData = try JSONSerialization.data(withJSONObject: dict, options: [])
            let decoded = try JSONDecoder().decode(RecommendedLiftResponse.self, from: jsonData)
            
            self.saveCachedResponse(decoded)
            self.applyResponse(decoded)
            
            return decoded
        } catch {
            print("Network error: \(error)")
            return nil
        }
        #else
        return nil
        #endif
    }
}
