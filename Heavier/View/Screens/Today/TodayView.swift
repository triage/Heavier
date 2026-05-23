//
//  TodayView.swift
//  Heavier

import SwiftUI
import Foundation

struct TodayView: View {
    let date: Date
    let trendsText: String
    var onSettingsChanged: (() -> Void)?
    @Binding var plan: [ExercisePlan]
    @Binding var movementTypes: [MovementType]
    @Environment(\.managedObjectContext) var context

    /// Whether the full plan is presented as a sheet (after tapping the inline card).
    @State private var showPlanSheet = false
    /// Whether the trends view is presented as a sheet (after tapping the inline trends).
    @State private var showTrendsSheet = false
    /// Namespace tying the inline plan card to the presented sheet for the zoom transition.
    @Namespace private var planCardNamespace
    /// Namespace tying the inline trends view to the presented sheet for the zoom transition.
    @Namespace private var trendsNamespace
    /// Safe area insets of TodayView's container, captured via the reusable preference reader.
    @State private var safeAreaInsets: EdgeInsets = .init()

    private enum Constants {
        /// Width-to-height ratio of the inline plan card preview
        static let planCardAspectRatio: CGFloat = 3.0 / 2.5
        /// Corner radius of the inline plan card
        static let cardCornerRadius: CGFloat = 20
        /// Shadow radius giving the plan card its raised, card-like appearance
        static let cardShadowRadius: CGFloat = 12
        /// Vertical shadow offset for the plan card
        static let cardShadowYOffset: CGFloat = 4
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    HStack(alignment: .top) {
                        WorkoutTrendsView(date: date, trendsText: trendsText, onSettingsChanged: onSettingsChanged)
                            .padding(.horizontal, Theme.Spacing.edgesDefault)
                            .matchedTransitionSource(id: "trends", in: trendsNamespace)
                            .onTapGesture {
                                showTrendsSheet = true
                            }
                            .frame(height: 300, alignment: .top)
                            .clipped()
                    }
                    // Inline plan card: a clipped 3:1 preview that opens the full plan when tapped.
                    VStack {
                        PlanView(plan: $plan, movementTypes: $movementTypes)
                            .allowsHitTesting(false)
                            .padding(.bottom, safeAreaInsets.bottom)
                    }
                    
                    .frame(maxWidth: .infinity)
                    .background(Color(UIColor.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: Constants.cardCornerRadius))
                    .shadow(
                        color: Color.black.opacity(0.20),
                        radius: Constants.cardShadowRadius,
                        x: 0,
                        y: Constants.cardShadowYOffset
                    )
                    .padding(Theme.Spacing.edgesDefault)
                    .padding(.top, 0.0)
                    .contentShape(RoundedRectangle(cornerRadius: Constants.cardCornerRadius))
                    .matchedTransitionSource(id: "planCard", in: planCardNamespace)
                    .onTapGesture {
                        showPlanSheet = true
                    }
                }
            }
//            .contentMargins(.bottom, 140, for: .scrollIndicators)
//            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(.container, edges: .bottom)
            .readSafeAreaInsets(into: $safeAreaInsets)
            .navigationTitle(date.formatted(.dateTime.month(.wide).day().year()))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Exercise.self) { exercise in
                ExerciseView(
                    exercise: exercise,
                    managedObjectContext: context,
                    recommendedLift: plan.first { $0.exercise.objectID == exercise.objectID }?.recommendedLift
                )
            }
            .sheet(isPresented: $showPlanSheet) {
                NavigationStack {
                    PlanView(plan: $plan, movementTypes: $movementTypes)
                        .navigationTitle(date.formatted(.dateTime.month(.wide).day().year()))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button {
                                    showPlanSheet = false
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .accessibilityLabel("Close")
                            }
                        }
                        .navigationDestination(for: Exercise.self) { exercise in
                            ExerciseView(
                                exercise: exercise,
                                managedObjectContext: context,
                                recommendedLift: plan.first { $0.exercise.objectID == exercise.objectID }?.recommendedLift
                            )
                        }
                }
                .presentationDragIndicator(.visible)
                .navigationTransition(.zoom(sourceID: "planCard", in: planCardNamespace))
            }
            .sheet(isPresented: $showTrendsSheet) {
                NavigationStack {
                    ScrollView {
                        WorkoutTrendsView(date: date, trendsText: trendsText, onSettingsChanged: onSettingsChanged)
                            .padding(.horizontal, Theme.Spacing.edgesDefault)
                            .padding(.vertical, Theme.Spacing.large)
                    }
                    .navigationTitle(date.formatted(.dateTime.month(.wide).day().year()))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                showTrendsSheet = false
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityLabel("Close")
                        }
                    }
                }
                .presentationDragIndicator(.visible)
                .navigationTransition(.zoom(sourceID: "trends", in: trendsNamespace))
            }
        }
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
            ("Another Item", "legs",
             RecommendedLiftResponse(weight: 225, reps: 5, sets: 3, change: nil, reason: nil),
             true),
            ("Another Item", "legs",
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
    
    • Rows: volume decreased last week; consider adding an extra back set to keep balance.
    
    • Rows: volume decreased last week; consider adding an extra back set to keep balance.
    """
    TodayView(
        date: Date(),
        trendsText: trendsText,
        onSettingsChanged: nil,
        plan: $plan,
        movementTypes: $movementTypes
    )
    .environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
}
