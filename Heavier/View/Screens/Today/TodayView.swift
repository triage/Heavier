//
//  TodayView.swift
//  Heavier

import SwiftUI
import Foundation

struct TodayView: View {
    let date: Date
    let trendsText: String
    @ObservedObject var trendsService: WorkoutTrendsService
    let planService: PlanService
    var onSettingsChanged: (() -> Void)?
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

    /// Movement types derived from the trends service's recommendation. Updates reactively
    /// when fetchMovementTypeRecommendation/fetchTrends publishes a new value.
    private var movementTypes: [MovementType] {
        (trendsService.movementTypeRecommendation ?? []).compactMap { MovementType(rawValue: $0) }
    }
    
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
        @Bindable var planService = planService
        NavigationStack {
            ScrollView {
                WorkoutTrendsView(date: date, trendsText: trendsText, onSettingsChanged: onSettingsChanged)
                    .padding(.horizontal, Theme.Spacing.edgesDefault)
                    .padding(.vertical, Theme.Spacing.edgesDefault)
                    .frame(minHeight: 300)
                    .matchedTransitionSource(id: "trends", in: trendsNamespace)
//                    .onTapGesture {
//                        showTrendsSheet = true
//                    }
                if !planService.plan.isEmpty {
                    VStack {
                        PlanView(plan: $planService.plan, movementTypes: movementTypes)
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
                    .padding(.horizontal, 10)
                    .contentShape(RoundedRectangle(cornerRadius: Constants.cardCornerRadius))
                    .onTapGesture {
                        showPlanSheet = true
                    }
                    .matchedTransitionSource(id: "planCard", in: planCardNamespace)
                }
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .readSafeAreaInsets(into: $safeAreaInsets)
        .navigationTitle(date.formatted(.dateTime.month(.wide).day().year()))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: Exercise.self) { exercise in
            ExerciseView(
                exercise: exercise,
                managedObjectContext: context,
                recommendedLift: planService.plan.first { $0.exercise.objectID == exercise.objectID }?.recommendedLift
            )
        }
        .sheet(isPresented: $showPlanSheet) {
            NavigationStack {
                PlanView(plan: $planService.plan, movementTypes: movementTypes)
                    .navigationTitle(date.formatted(.dateTime.month(.wide).day().year()))
                    .navigationBarTitleDisplayMode(.inline)
                    .navigationDestination(for: Exercise.self) { exercise in
                        ExerciseView(
                            exercise: exercise,
                            managedObjectContext: context,
                            recommendedLift: planService.plan.first { $0.exercise.objectID == exercise.objectID }?.recommendedLift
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
    }
}

#Preview {
    let trendsText: String = """
    Over the past two weeks you've steadily increased volume on pressing movements, but *horizontal pulling has lagged behind*.

    *Highlights:*

    • Bench press: good progressive overload — you hit 3 sets of 8 at 185 lbs two sessions ago and maintained volume since.

    • Rows: volume decreased last week; consider adding an extra back set to keep balance.
    """
    TodayView(
        date: Date(),
        trendsText: trendsText,
        trendsService: WorkoutTrendsService(),
        planService: PlanService(),
        onSettingsChanged: nil
    )
    .environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
}
