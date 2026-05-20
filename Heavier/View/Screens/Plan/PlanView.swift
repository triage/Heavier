//
//  PlanView.swift
//  Heavier

import Foundation
import SwiftUI

struct PlanView: View {
    @Binding var plan: [ExercisePlan]
    @Binding var movementTypes: [MovementType]
    var bottomPadding: CGFloat = 0
    @Environment(\.managedObjectContext) var context

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                // Movement type badges at the top
                HStack {
                    MovementTypeBadges(movementTypes: movementTypes)
                    Spacer()
                }
                .padding(.horizontal, Theme.Spacing.edgesDefault)
                .padding(.top, Theme.Spacing.large)
                .padding(.bottom, Theme.Spacing.small)

                VStack(spacing: 0) {
                    ForEach(plan.indices, id: \.self) { index in
                        PlanCell(item: Binding(
                            get: { plan[index] },
                            set: { newValue in
                                plan[index] = newValue
                            }
                        ))
                        if index != plan.count - 1 {
                            Divider()
                                .background(Color.secondary.opacity(0.2))
                        }
                    }
                }
                .padding(.vertical, Theme.Spacing.medium)

                // Bottom safe area padding
                Color.clear
                    .frame(height: bottomPadding)
            }
        }
    }
}

struct PlanCell: View {
    @Binding var item: ExercisePlan
    @State private var recommendedService: RecommendedLiftService

    var settings = Settings.shared

    private enum Constants {
        /// Diameter of the completion indicator circle
        static let indicatorSize: CGFloat = 24.0
        /// Border width for the empty (incomplete) circle
        static let indicatorBorderWidth: CGFloat = 2.0
    }

    init(item: Binding<ExercisePlan>) {
        self._item = item
        _recommendedService = State(
            initialValue: RecommendedLiftService(
                exercise: item.wrappedValue.exercise,
                recommendedLift: nil
            )
        )
    }

    /// Derived from the per-cell RecommendedLiftService once it has a `sets` target.
    /// While the recommendation is still loading, the cell is treated as incomplete.
    private var isCompleted: Bool {
        guard let recommendedSets = recommendedService.sets else { return false }
        let liftsToday = item.exercise.liftsToday() ?? []
        let totalSetsToday = liftsToday.reduce(0) { $0 + Int($1.sets) }
        return totalSetsToday >= recommendedSets
    }

    var body: some View {
        NavigationLink(value: item.exercise) {
            HStack(alignment: .center, spacing: Theme.Spacing.medium) {
                completionIndicator

                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    Text(item.exercise.name ?? "")
                        .sfCompactDisplay(.medium, size: Theme.Font.Size.large)
                        .strikethrough(isCompleted)
                        .foregroundColor(.primary)

                    PlanRecommendedLiftSummary(service: recommendedService, settings: settings)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color(.systemGray3))
            }
            .contentShape(Rectangle())
            .padding(.vertical, Theme.Spacing.medium)
            .padding(.horizontal, Theme.Spacing.edgesDefault)
        }
        .buttonStyle(PlainButtonStyle())
        .task {
            try? await recommendedService.fetchRecommendation()
        }
    }

    private var completionIndicator: some View {
        ZStack {
            if isCompleted {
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
    let service: RecommendedLiftService
    let settings: Settings

    private var units: String {
        settings.units == .imperial ? String(localized: "lb") : String(localized: "kg")
    }

    var body: some View {
        if let sets = service.sets, let reps = service.reps, let weight = service.weight {
            HStack(spacing: Theme.Spacing.small) {
                Text("\(sets)")
                    .sfCompactDisplay(.bold, size: Theme.Font.Size.mediumPlus)
                Text("sets")
                    .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
                Text("\(reps)")
                    .sfCompactDisplay(.bold, size: Theme.Font.Size.mediumPlus)
                Text("reps")
                    .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
                if weight > 0 {
                    Text("\(Int(weight))")
                        .sfCompactDisplay(.bold, size: Theme.Font.Size.mediumPlus)
                    Text(units)
                        .sfCompactDisplay(.regular, size: Theme.Font.Size.medium)
                }
            }
            .foregroundColor(.secondary)
        } else if service.state == .loading {
            ProgressView()
                .controlSize(.small)
        }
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
    @State static var plan: [ExercisePlan] = {
        let moc = PersistenceController.preview.container.viewContext

        let exercises: [(String, String?, RecommendedLiftResponse?, Bool)] = [
            ("Romanian Deadlift", "pull",
             RecommendedLiftResponse(weight: 135, reps: 10, sets: 3, change: nil, reason: nil),
             false),
            ("Bench Press", "push",
             RecommendedLiftResponse(weight: 185, reps: 5, sets: 5, change: nil, reason: nil),
             true),
            ("Pull-ups", "pull",
             RecommendedLiftResponse(weight: 0, reps: 8, sets: 4, change: nil, reason: nil),
             false),
            ("Squat", "legs",
             RecommendedLiftResponse(weight: 225, reps: 5, sets: 3, change: nil, reason: nil),
             true),
        ]

        return exercises.map { name, movementType, lift, completed in
            let exercise = Exercise(context: moc)
            exercise.name = name
            exercise.id = UUID()
            exercise.movementType = movementType
            return ExercisePlan(exercise: exercise, recommendedLift: lift, isCompleted: completed)
        }
    }()

    @State static var movementTypes: [MovementType] = [.pull, .core]

    static var previews: some View {
        Group {
            NavigationStack { PlanView(plan: $plan, movementTypes: $movementTypes) }
            NavigationStack { PlanView(plan: $plan, movementTypes: $movementTypes) }
                .colorScheme(.dark)
                .previewDisplayName("Dark")
        }
        .environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
    }
}
