//
//  RecommendedLift.swift
//  Heavier
//
//  Created by Eric Schulte on 12/13/25.
//

import Foundation
import SwiftUI
import CoreData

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
    let service: RecommendedLiftService

    public init(exercise: Exercise, service: RecommendedLiftService) {
        self.exercise = exercise
        self.service = service
    }

    public var body: some View {
        HStack {
            if let reps = service.reps,
               let sets = service.sets,
               let weight = service.weight,
               let change = service.change {

                RecommendedLiftView(
                    recommendedSets: sets,
                    recommendedReps: reps,
                    recommendedWeight: weight,
                    recommendedChange: change,
                    recommendedReason: service.reason
                )
            }
        }
        .onAppear {
            Task {
                do {
                    try await service.fetchRecommendation()
                } catch {
                    /* noop */
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.medium)
    }
}

fileprivate struct RecommendedLiftView: View {
    let recommendedSets: Int
    let recommendedReps: Int
    let recommendedWeight: Double
    let recommendedChange: String?
    let recommendedReason: String?
    let units = Settings().units == .imperial ? String(localized: "lb") : String(localized: "kg")

    fileprivate func isBodyWeight(_ weight: Double) -> Bool {
        return weight <= 0
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                HStack {
                    Text("Today's goal:")
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.large)
                }.padding(.bottom, 2.0)
                HStack {
                    Text("\(recommendedSets)")                        .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                    Text("sets").sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                    Text("\(recommendedReps)")                        .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                    Text("reps").sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                    if !isBodyWeight(recommendedWeight) {
                        Text("\(Int(recommendedWeight))")
                            .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                        Text("\(units)")
                            .sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                    }
                    Spacer()
                }
                if let reason = recommendedReason {
                    Text(reason)
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                        .foregroundColor(.secondary)
                        .padding([.top], Theme.Spacing.small)
                }
            }
            .padding(Theme.Spacing.mediumPlus)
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

        let recommendedLiftResponse = RecommendedLiftResponse(
            weight: 135,
            reps: 10,
            sets: 3,
            change: "weight_increase",
            reason: "You completed 3 sets of 10 reps last time, so let's try increasing the weight."
        )
        let service = RecommendedLiftService(exercise: exercise, recommendedLift: recommendedLiftResponse)

        return RecommendedLift(exercise: exercise, service: service)
    }
}

