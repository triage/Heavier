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
            #if !APPCLIP
            if let adjusted = service.adjustedProgress {
                // Today's lifts show the recommended goal won't be hit: show the goal
                // adjusted to how today is going, like the Siri reply does.
                RecommendedLiftView(
                    title: String(localized: "Adjusted goal:", comment: "Exercise - heading for today's goal after it was lowered to match the sets done so far"),
                    recommendedSets: adjusted.goal.sets,
                    recommendedReps: adjusted.goal.reps,
                    recommendedWeight: adjusted.goal.weight,
                    recommendedReason: Self.adjustedGoalCaption(adjusted)
                )
            } else {
                recommendedGoal
            }
            #else
            recommendedGoal
            #endif
        }
        .onAppear {
            Task {
                do {
                    try await service.load()
                } catch {
                    /* noop */
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.medium)
    }

    @ViewBuilder
    private var recommendedGoal: some View {
        if let reps = service.reps,
           let sets = service.sets,
           let weight = service.weight,
           service.change != nil {

            RecommendedLiftView(
                title: String(localized: "Today's goal:"),
                recommendedSets: sets,
                recommendedReps: reps,
                recommendedWeight: weight,
                recommendedReason: service.reason
            )
        }
    }

    #if !APPCLIP
    /// What's left of an adjusted goal, in the same words as the Siri reply
    /// ("Based on your sets so far, finish with 2 sets of 8 reps at 60 kilograms.").
    private static func adjustedGoalCaption(_ progress: GoalProgress) -> String {
        let units: Settings.Units? = progress.goal.weight > 0 ? Settings().units : nil
        return RecordLiftIntent.adjustedGoalMessage(progress, units: units, boosts: [])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif
}

fileprivate struct RecommendedLiftView: View {
    let title: String
    let recommendedSets: Int
    let recommendedReps: Int
    let recommendedWeight: Double
    let recommendedReason: String?
    let units = Settings().units == .imperial ? String(localized: "lb") : String(localized: "kg")

    fileprivate func isBodyWeight(_ weight: Double) -> Bool {
        return weight <= 0
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                HStack {
                    Text(title)
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.large)
                }.padding(.bottom, 2.0)
                HStack {
                    Text("\(recommendedSets)")                        .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                    Text("sets").sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                    Text("\(recommendedReps)")                        .sfCompactDisplay(.bold, size: Theme.Font.Size.large)
                    Text("reps").sfCompactDisplay(.regular, size: Theme.Font.Size.mediumPlus)
                    if !isBodyWeight(recommendedWeight) {
                        Text(NumberFormatter.Heavier.liftWeightFormatter.string(from: recommendedWeight as NSNumber) ?? "\(Int(recommendedWeight.rounded()))")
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

