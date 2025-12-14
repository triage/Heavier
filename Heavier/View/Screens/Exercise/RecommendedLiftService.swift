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
    let weight: Double?
    let reps: Int?
    let sets: Int?
    let change: String?
}

@MainActor
@Observable
class RecommendedLiftService {
    var sets: Int?
    var reps: Int?
    var weight: Int?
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
        if let w = response.weight {
            self.weight = Int(w)
        }
        self.reps = response.reps
        self.sets = response.sets
        self.change = response.change
    }
    
    func fetchRecommendation() {
        // Check cache first (one response per exercise per day)
        if let cached = loadCachedResponse() {
            applyResponse(cached)
            return
        }
        
        let moc = PersistenceController.shared.container.newBackgroundContext()
        moc.perform {
            let request = Lift.CoreData.fetchRequest(exercise: self.exercise, ascending: false)
            request.fetchLimit = 5
            do {
                let recentLifts = try moc.fetch(request)
                
                guard !recentLifts.isEmpty else { return }
                
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(recentLifts)
                let json = try JSONSerialization.jsonObject(with: data, options: [])
                guard let liftsArray = json as? [[String: Any]] else { return }
                
                // Perform the async network call
                Task {
                    #if canImport(FirebaseFunctions)
                    do {
                        let response = try await Functions.functions().httpsCallable("exercise_goal").call(["lifts": liftsArray])
                        guard let dict = response.data as? [String: Any] else { return }
                        let jsonData = try JSONSerialization.data(withJSONObject: dict, options: [])
                        let decoded = try JSONDecoder().decode(RecommendedLiftResponse.self, from: jsonData)
                        
                        // cache the decoded response for today
                        self.saveCachedResponse(decoded)
                        
                        await MainActor.run {
                            self.applyResponse(decoded)
                        }
                    } catch {
                        print("async network exception: \(error)")
                    }
                    #endif
                }
            } catch(let e) {
                print("exception:\(e)")
            }
        }
    }
}
