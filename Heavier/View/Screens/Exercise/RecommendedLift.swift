//
//  RecommendedLift.swift
//  Heavier
//
//  Created by Eric Schulte on 12/13/25.
//

import Foundation
import SwiftUI
import CoreData
#if canImport(FirebaseFunctions)
import FirebaseFunctions
#endif

extension Lift: Encodable {
    enum CodingKeys: String, CodingKey {
        case id
        case timestamp
        case exercise
        case reps
        case sets
        case weight
        case units
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(id, forKey: .id)
        try container.encodeIfPresent(timestamp, forKey: .timestamp)
        // Encode a lightweight representation of the relationship (use name to avoid encoding full NSManagedObject)
        try container.encodeIfPresent(exercise?.name, forKey: .exercise)
        try container.encode(Double(reps), forKey: .reps)
        try container.encode(Double(sets), forKey: .sets)
        try container.encode(Double(Lift.localize(weight: weight)), forKey: .weight)
        try container.encode(Settings().units.jsonDescription, forKey: .units)
    }
}

public struct RecommendedLift: View {
    let exercise: Exercise

    // Recommended goal returned from cloud function
    @State private var recommendedSets: Int? = nil
    @State private var recommendedReps: Int? = nil
    @State private var recommendedWeight: Int? = nil
    @State private var recommendedChange: String? = nil
    
    public init(exercise: Exercise) {
        self.exercise = exercise
    }

    private func fetchRecentLifts() {
        let moc = PersistenceController.shared.container.newBackgroundContext()
        moc.perform {
            let request = Lift.CoreData.fetchRequest(exercise: self.exercise, ascending: false)
            request.fetchLimit = 5
            do {
                let recentLifts = try moc.fetch(request)
                // once we have recent lifts, ask the backend for a goal

                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(recentLifts)
                print("recentLifts:\(recentLifts)")
                recentLifts.forEach {
                    print("lift:\($0)")
                }
                let json = try JSONSerialization.jsonObject(with: data, options: [])
                guard let liftsArray = json as? [[String: Any]] else { return }
                print("liftsArray:\(liftsArray))")
                
                // Perform the async network call from an async context (Task)
                Task {
                    do {
                        let response = try await Functions.functions().httpsCallable("exercise_goal").call(["lifts": liftsArray])
                        guard let dict = response.data as? [String: Any] else { return }
                        let jsonData = try JSONSerialization.data(withJSONObject: dict, options: [])
                        let decoded = try JSONDecoder().decode(RecommendedLiftResponse.self, from: jsonData)
                        await MainActor.run {
                            if let w = decoded.weight {
                                self.recommendedWeight = Int(w)
                            }
                            self.recommendedReps = decoded.reps
                            self.recommendedSets = decoded.sets
                            self.recommendedChange = decoded.change
                        }
                    } catch {
                        print("async network exception: \(error)")
                        // noop - fail silently
                    }
                }
                
            } catch(let e) {
                print("exception:\(e)")
            }
        }
    }

    private struct RecommendedLiftResponse: Codable {
        let weight: Double?
        let reps: Int?
        let sets: Int?
        let change: String?
    }
    
    public var body: some View {
        HStack {
            if let recommendedReps = recommendedReps,
               let recommendedSets = recommendedSets,
               let recommendedWeight = recommendedWeight,
               let recommendedChange = recommendedChange {
                
                RecommendedLiftView(recommendedSets: recommendedSets, recommendedReps: recommendedReps, recommendedWeight: recommendedWeight, recommendedChange: recommendedChange)
                
            }
        }
        .onAppear { fetchRecentLifts() }
        .padding(.horizontal, Theme.Spacing.mediumPlus)
    }
}

fileprivate struct RecommendedLiftView: View {
    let recommendedSets: Int
    let recommendedReps: Int
    let recommendedWeight: Int
    let recommendedChange: String?
    let units = Settings().units == .imperial ? String(localized: "lb") : String(localized: "kg")

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                HStack {
                    Text("Today's goal:")
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.large)
                }.padding(.bottom, Theme.Spacing.small)
                HStack {
                    Text("\(recommendedSets)")                        .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                    Text("sets").sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                    Text("\(recommendedReps)")                        .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                    Text("reps").sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                    Text("\(recommendedWeight)")                        .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                    Text("\(units)").sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                    Spacer()
                }
//                if let change = recommendedChange {
//                    Text(change)
//                        .sfCompactDisplay(.regular, size: Theme.Font.Size.small)
//                        .foregroundColor(.secondary)
//                        .padding([.top], Theme.Spacing.small)
//                }
            }
            .padding(Theme.Spacing.medium)
            .background(Color.secondary.opacity(0.2))
            .cornerRadius(Theme.Spacing.medium)
        }
    }
}


public struct RecommendedLiftPreview: PreviewProvider {
    public static var previews: some View {
        let moc = PersistenceController.preview.container.viewContext
        let exercise = Exercise(context: moc)
        exercise.name = "Romanian Deadlift"
        exercise.id = UUID()

        return RecommendedLiftView(recommendedSets: 3, recommendedReps: 10, recommendedWeight: 135, recommendedChange: "weight_increase")
    }
}
