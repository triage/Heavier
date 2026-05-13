//
//  PlanView.swift
//  Heavier
//

import Foundation
import SwiftUI

struct PlanView: View {
    @Binding var movementType: MovementType
    @Environment(\.managedObjectContext) var context
    @State private var service = PlanService()
    @State private var plan: [ExercisePlan] = []

    private var completedCount: Int {
        plan.filter { $0.isCompleted }.count
    }

    private var progress: Double {
        guard !plan.isEmpty else { return 0 }
        return Double(completedCount) / Double(plan.count)
    }

    private func satisfiesFilter(_ item: ExercisePlan) -> Bool {
        return MovementType(rawValue: item.exercise.movementType ?? "") == movementType
    }

    private func refreshCompletion() {
        for index in plan.indices {
            guard let recommendedSets = plan[index].recommendedLift?.sets else { continue }
            let liftsToday = plan[index].exercise.liftsToday() ?? []
            let totalSetsToday = liftsToday.reduce(0) { $0 + Int($1.sets) }
            plan[index].isCompleted = totalSetsToday >= recommendedSets
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("Movement type:")
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.large)
                    Menu {
                        ForEach(MovementType.allCases.filter { $0 != .unknown }, id: \.rawValue) { type in
                            Button(type.localizedDescription ?? type.rawValue) {
                                movementType = type
                            }
                        }
                    } label: {
                        MovementTypeItem(movementTypeSelected: movementType, movementType: movementType) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.trailing, Theme.Spacing.large)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, Theme.Spacing.edgesDefault)
                .padding(.vertical, Theme.Spacing.medium)

                ZStack {
                    List {
                        ForEach(plan.indices, id: \.self) { index in
                            if satisfiesFilter(plan[index]) {
                                PlanCell(item: $plan[index])
                            }
                        }
                    }
                    .listStyle(PlainListStyle())

                    if service.isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(UIColor.systemBackground).opacity(0.7))
                    }
                }

                WorkoutProgressBar(
                    progress: progress,
                    completed: completedCount,
                    total: plan.count
                )
            }
            .navigationTitle("Today's Plan")
            .navigationDestination(for: Exercise.self) { exercise in
                ExerciseView(
                    exercise: exercise,
                    managedObjectContext: context,
                    recommendedLift: plan.first { $0.exercise.objectID == exercise.objectID }?.recommendedLift
                )
            }
            .task(id: movementType) {
                plan = []
                let result = await service.fetchPlan(for: movementType)
                plan = result
                refreshCompletion()
            }
            .onAppear {
                refreshCompletion()
            }
        }
    }
}

struct PlanCell: View {
    @Binding var item: ExercisePlan

    var settings = Settings.shared

    private enum Constants {
        /// Diameter of the completion indicator circle
        static let indicatorSize: CGFloat = 24.0
        /// Border width for the empty (incomplete) circle
        static let indicatorBorderWidth: CGFloat = 2.0
    }

    var body: some View {
        NavigationLink(value: item.exercise) {
            HStack(alignment: .center, spacing: Theme.Spacing.medium) {
                completionIndicator

                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    Text(item.exercise.name ?? "")
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                        .strikethrough(item.isCompleted)

                    if let recommended = item.recommendedLift {
                        PlanRecommendedLiftSummary(recommended: recommended, settings: settings)
                    }
                }

                Spacer()
            }
            .padding(.vertical, Theme.Spacing.medium)
        }
        .buttonStyle(.plain)
    }

    private var completionIndicator: some View {
        ZStack {
            if item.isCompleted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: Constants.indicatorSize))
                    .foregroundColor(.accentColor)
            } else {
                Circle()
                    .strokeBorder(Color.secondary, lineWidth: Constants.indicatorBorderWidth)
                    .frame(width: Constants.indicatorSize, height: Constants.indicatorSize)
            }
        }
        .frame(width: Constants.indicatorSize, height: Constants.indicatorSize)
    }
}

private struct PlanRecommendedLiftSummary: View {
    let recommended: RecommendedLiftResponse
    let settings: Settings

    private var units: String {
        settings.units == .imperial ? String(localized: "lb") : String(localized: "kg")
    }

    private var isBodyweight: Bool {
        recommended.weight <= 0
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            Text("\(recommended.sets)")
                .sfCompactDisplay(.bold, size: Theme.Font.Size.mediumPlus)
            Text("sets")
                .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
            Text("\(recommended.reps)")
                .sfCompactDisplay(.bold, size: Theme.Font.Size.mediumPlus)
            Text("reps")
                .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
            if !isBodyweight {
                Text("\(Int(recommended.weight))")
                    .sfCompactDisplay(.bold, size: Theme.Font.Size.mediumPlus)
                Text(units)
                    .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
            }
        }
        .foregroundColor(.secondary)
    }
}

private struct WorkoutProgressBar: View {
    let progress: Double
    let completed: Int
    let total: Int

    private enum Constants {
        /// Height of the filled progress track
        static let barHeight: CGFloat = 8.0
        /// Vertical padding above and below the progress bar container
        static let verticalPadding: CGFloat = 16.0
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.small) {
            HStack {
                Text("\(completed) of \(total) complete")
                    .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
                    .foregroundColor(.secondary)
                Spacer()
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: Constants.barHeight / 2)
                        .fill(Color.secondary.opacity(0.2))
                    RoundedRectangle(cornerRadius: Constants.barHeight / 2)
                        .fill(Color.accentColor)
                        .frame(width: max(0, geo.size.width * progress))
                        .animation(.easeInOut, value: progress)
                }
            }
            .frame(height: Constants.barHeight)
        }
        .padding(.horizontal, Theme.Spacing.edgesDefault)
        .padding(.vertical, Constants.verticalPadding)
        .background(Color(UIColor.systemBackground))
        .shadow(color: Color.black.opacity(0.08), radius: 4, x: 0, y: -2)
    }
}

struct PlanView_Previews: PreviewProvider {
    @State static var movementType: MovementType = .pull

    static var previews: some View {
        Group {
            PlanView(movementType: $movementType)
            PlanView(movementType: $movementType)
                .colorScheme(.dark)
                .previewDisplayName("Dark")
        }
        .environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
