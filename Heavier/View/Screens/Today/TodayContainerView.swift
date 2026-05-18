//
//  TodayContainerView.swift
//  Heavier
//

import SwiftUI

struct TodayContainerView: View {
    let date: Date
    let trendsText: String
    var onSettingsChanged: (() -> Void)?

    @State private var service = PlanService()
    @State private var plan: [ExercisePlan] = []
    @State private var movementTypes: [MovementType] = [.push]

    var body: some View {
        ZStack {
            TodayView(
                date: date,
                trendsText: trendsText,
                onSettingsChanged: onSettingsChanged,
                plan: $plan,
                movementTypes: $movementTypes
            )

            if service.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(UIColor.systemBackground).opacity(0.7))
                    .ignoresSafeArea()
            }
        }
        .task(id: movementTypes) {
            plan = []
            plan = await service.fetchPlan(for: movementTypes)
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
