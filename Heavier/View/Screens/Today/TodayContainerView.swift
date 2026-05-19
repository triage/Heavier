//
//  TodayContainerView.swift
//  Heavier

import SwiftUI

struct TodayContainerView: View {
    let date: Date
    let trendsText: String
    let trendsService: WorkoutTrendsService
    let planService: PlanService
    var onSettingsChanged: (() -> Void)?

    @State private var plan: [ExercisePlan] = []
    @State private var movementTypes: [MovementType] = []

    var body: some View {
        TodayView(
            date: date,
            trendsText: trendsText,
            onSettingsChanged: onSettingsChanged,
            plan: $plan,
            movementTypes: $movementTypes
        )
        .onAppear {
            // Initialize movementTypes from trendsService
            if let recommendation = trendsService.movementTypeRecommendation {
                movementTypes = recommendation.compactMap { MovementType(rawValue: $0) }
            }
        }
        .task(id: movementTypes) {
            plan = []
            plan = await planService.fetchPlan(for: movementTypes)
            applyCompletion()
        }
    }

    private func applyCompletion() {
        for index in plan.indices {
            guard let recommendedSets = plan[index].recommendedLift?.sets else { continue }
            let liftsToday = plan[index].exercise.liftsToday() ?? []
            let totalSetsToday = liftsToday.reduce(0) { $0 + Int($1.sets) }
            plan[index].isCompleted = totalSetsToday >= recommendedSets
        }
    }
}
