//
//  TodayView.swift
//  Heavier
//

import SwiftUI

struct TodayView: View {
    let date: Date
    let trendsText: String
    var onSettingsChanged: (() -> Void)?
    @Binding var plan: [ExercisePlan]
    @Binding var movementTypes: [MovementType]
    @Environment(\.managedObjectContext) var context

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    HStack {
                        Text(date, format: .dateTime.month(.wide).day().year())
                            .sfDisplay(.bold, size: Theme.Font.Size.large)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        //                    .padding(.horizontal)
                            .padding(.top)
                        Spacer()
                    }.padding(.horizontal, Theme.Spacing.edgesDefault)
                    
                    HStack {
                        MovementTypeSelector(
                            movementTypesSelected: Binding<Set<MovementType>?>(
                                get: { Set(movementTypes) },
                                set: { movementTypes = Array($0 ?? []) }
                            )
                        )
                        Spacer()
                    }
                    .padding(.horizontal, Theme.Spacing.edgesDefault)
                    .padding(.vertical, Theme.Spacing.large)
                    
                    WorkoutTrendsView(date: date, trendsText: trendsText, onSettingsChanged: onSettingsChanged)
                        .padding(.horizontal, Theme.Spacing.edgesDefault)
                        .padding(.bottom, Theme.Spacing.small)
                    
                    //                HStack {
                    //                    Text("Today's plan:")
                    //                        .sfDisplay(.bold, size: Theme.Font.Size.large)
                    //                        .padding(.horizontal, Theme.Spacing.edgesDefault)
                    //                    Spacer()
                    //                }
                    // TODO: PlanView and other downstream components need to be updated to support multiple movement types.
                    PlanView(plan: $plan, movementTypes: $movementTypes)
                    Spacer()
                }
            }
        }            .navigationDestination(for: Exercise.self) { exercise in
            ExerciseView(
                exercise: exercise,
                managedObjectContext: context,
                recommendedLift: plan.first { $0.exercise.objectID == exercise.objectID }?.recommendedLift
            )
        }
//        .background(.blue)
    }
}
#Preview {
    @Previewable @State var plan: [ExercisePlan] = {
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
    
    @Previewable @State var movementTypes: [MovementType] = [.legs, .core]
    let trendsText: String = """
    Over the past two weeks you've steadily increased volume on pressing movements, but *horizontal pulling has lagged behind*.

    *Highlights:*
    
    • Bench press: good progressive overload — you hit 3 sets of 8 at 185 lbs two sessions ago and maintained volume since.
    
    • Rows: volume decreased last week; consider adding an extra back set to keep balance.
    """
    NavigationStack {
        TodayView(
            date: Date(),
            trendsText: trendsText,
            onSettingsChanged: nil,
            plan: $plan,
            movementTypes: $movementTypes
        )
    }
}

