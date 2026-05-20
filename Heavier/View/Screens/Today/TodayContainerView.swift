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
    /// Drives the plan sheet's reveal animation. Becomes true after the first plan fetch completes
    /// and stays true thereafter so re-fetches don't slide the sheet off-screen again.
    @State private var isPlanLoaded: Bool = false

    var body: some View {
        TodayView(
            date: date,
            trendsText: trendsText,
            onSettingsChanged: onSettingsChanged,
            plan: $plan,
            movementTypes: $movementTypes,
            isPlanLoaded: $isPlanLoaded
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
            if !isPlanLoaded {
                isPlanLoaded = true
            }
        }
    }
}
