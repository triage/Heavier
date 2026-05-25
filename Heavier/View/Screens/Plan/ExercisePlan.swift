//
//  ExercisePlan.swift
//  Heavier
//

import Foundation

/// Pairs an exercise with its AI-recommended lift and tracks whether it has been completed in today's workout.
public struct ExercisePlan: Identifiable {
    public let id: UUID
    public let exercise: Exercise
    public let recommendedLift: RecommendedLiftResponse?
    public var isCompleted: Bool

    public init(
        exercise: Exercise,
        recommendedLift: RecommendedLiftResponse? = nil,
        isCompleted: Bool = false
    ) {
        self.id = exercise.id ?? UUID()
        self.exercise = exercise
        self.recommendedLift = recommendedLift
        self.isCompleted = isCompleted
    }
}
