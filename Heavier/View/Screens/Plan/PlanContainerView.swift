//
//  PlanContainerView.swift
//  Heavier
//

import SwiftUI

/// Owns PlanService and drives PlanView with fetched data.
/// Re-fetches whenever movementType changes.
struct PlanContainerView: View {
    @Binding var movementType: MovementType
    @State private var service = PlanService()
    @State private var plan: [ExercisePlan] = []

    var body: some View {
        ZStack {
            PlanView(plan: $plan, movementType: $movementType)

            if service.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(UIColor.systemBackground).opacity(0.7))
                    .ignoresSafeArea()
            }
        }
        .task(id: movementType) {
            plan = []
            plan = await service.fetchPlan(for: movementType)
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
