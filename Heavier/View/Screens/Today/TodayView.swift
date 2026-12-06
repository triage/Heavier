//
//  TodayView.swift
//  Heavier

import SwiftUI
import Foundation

struct TodayView: View {
    let date: Date
    let trendsText: String
    @Binding var plan: [ExercisePlan]
    let movementTypes: [MovementType]
    var onSettingsChanged: (() -> Void)?
    @Environment(\.managedObjectContext) var context
    @Environment(\.scenePhase) private var scenePhase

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
        static let cardShadowYOffset: CGFloat = 3
    }
    
    var body: some View {
        NavigationStack {
            ScrollView {
                WorkoutTrendsView(date: date, trendsText: trendsText, onSettingsChanged: onSettingsChanged)
                    .padding(.horizontal, Theme.Spacing.edgesDefault)
                    .padding(.top, Theme.Spacing.edgesDefault)
                    .frame(minHeight: 300)
                    .matchedTransitionSource(id: "trends", in: trendsNamespace)
//                    .onTapGesture {
//                        showTrendsSheet = true
//                    }
                if !plan.isEmpty {
                    VStack {
                        VStack {
                            PlanView(plan: $plan, movementTypes: movementTypes)
                                .allowsHitTesting(false)
                                .padding(.bottom, safeAreaInsets.bottom)
                        }
                        .frame(maxWidth: .infinity)
                        .background(Color(UIColor.systemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: Constants.cardCornerRadius))
                        .shadow(
                            color: Color.black.opacity(0.40),
                            radius: Constants.cardShadowRadius,
                            x: 0,
                            y: Constants.cardShadowYOffset
                        )
                        .padding(.vertical, 25)
                        .padding(.horizontal, 10)
                        .contentShape(RoundedRectangle(cornerRadius: Constants.cardCornerRadius))
                        .onTapGesture {
                            showPlanSheet = true
                        }
                        .matchedTransitionSource(id: "planCard", in: planCardNamespace)
                        .zIndex(1)
                    }
                }
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentMargins(.top, 20.0, for: .scrollIndicators)
            .contentMargins(.bottom, 50, for: .scrollIndicators)
            .contentMargins(.bottom, -25, for: .scrollContent)
        }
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
                PlanView(plan: $plan, movementTypes: movementTypes)
                    .navigationTitle(date.formatted(.dateTime.month(.wide).day().year()))
                    .navigationBarTitleDisplayMode(.inline)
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
                        .padding(.top, 40)
                        .padding(.horizontal, Theme.Spacing.edgesDefault)
                }
            }
            .presentationDragIndicator(.visible)
            .navigationTransition(.zoom(sourceID: "trends", in: trendsNamespace))
        }
        // Checking today's plan usually comes just before recording the first lift with Siri,
        // so start the functions Siri waits on now (`SiriFunctionWarmer`).
        .onAppear(perform: warmSiriFunctions)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { warmSiriFunctions() }
        }
    }

    private func warmSiriFunctions() {
#if !APPCLIP
        Task { await SiriFunctionWarmer.shared.warmIfNeeded() }
#endif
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
    let trendsText: String = """
    Over the past two weeks you've steadily increased volume on pressing movements, but *horizontal pulling has lagged behind*.

    *Highlights:*

    • Bench press: *good progressive overload* — you hit 3 sets of 8 at 185 lbs two sessions ago and maintained volume since.

    • Rows: volume decreased last week; consider adding an extra back set to keep balance. Rows: volume decreased last week; consider adding an extra back set to keep balance. Rows: volume decreased last week; consider adding an extra back set to keep balance.
    """
    TodayView(
        date: Date(),
        trendsText: trendsText,
        plan: $plan,
        movementTypes: [.legs, .core],
        onSettingsChanged: nil
    )
    .environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
}
