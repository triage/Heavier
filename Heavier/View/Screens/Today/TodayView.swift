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
    
    @State private var showFullTrends = false
    /// Resting height of the plan sheet as a fraction of the screen. Snaps between the two detents.
    @State private var planRestingFraction: CGFloat = Constants.collapsedFraction
    /// Live drag translation while the user is dragging the sheet. Negative means dragging up.
    @State private var dragOffset: CGFloat = 0

    private enum Constants {
        /// Sheet height fraction in the default (collapsed) state
        static let collapsedFraction: CGFloat = 0.5
        /// Sheet height fraction when fully expanded
        static let expandedFraction: CGFloat = 0.95
        /// Drag distance, as a fraction of screen height, needed to snap to the other detent
        static let snapThresholdFraction: CGFloat = 0.1
        /// Corner radius of the floating plan sheet
        static let sheetCornerRadius: CGFloat = 20
        /// Width of the drag handle
        static let handleWidth: CGFloat = 36
        /// Height of the drag handle
        static let handleHeight: CGFloat = 5
        /// Spring animation used when the sheet snaps between detents
        static let snapAnimation: Animation = .spring(response: 0.4, dampingFraction: 0.8)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let safeAreaBottom = geometry.safeAreaInsets.bottom
                // Total height including the bottom safe area so the sheet can extend into it.
                let totalHeight = geometry.size.height + safeAreaBottom
                let minHeight = totalHeight * Constants.collapsedFraction
                let maxHeight = totalHeight * Constants.expandedFraction
                let restingHeight = totalHeight * planRestingFraction
                // Sheet grows/shrinks live with the drag; clamped between the two detents.
                let sheetHeight = min(max(restingHeight - dragOffset, minHeight), maxHeight)

                ZStack(alignment: .top) {
                    // Background: WorkoutTrendsView at 100% height, aligned to top
                    ScrollView {
                        WorkoutTrendsView(date: date, trendsText: trendsText, onSettingsChanged: onSettingsChanged)
                            .padding(.horizontal, Theme.Spacing.edgesDefault)
                            .frame(minHeight: geometry.size.height, alignment: .top)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        showFullTrends = true
                    }
                    
                    // Floating PlanView sheet, always pinned to the bottom of the screen.
                    VStack(spacing: 0) {
                        // Drag handle
                        RoundedRectangle(cornerRadius: Constants.handleHeight / 2)
                            .fill(Color.secondary.opacity(0.3))
                            .frame(width: Constants.handleWidth, height: Constants.handleHeight)
                            .padding(.top, 8)
                            .padding(.bottom, 4)

                        PlanView(plan: $plan, movementTypes: $movementTypes, bottomPadding: safeAreaBottom)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: sheetHeight)
                    .background(Color(UIColor.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: Constants.sheetCornerRadius))
                    .shadow(color: Color.black.opacity(0.15), radius: 20, x: 0, y: -5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
                    .gesture(planSheetDragGesture(totalHeight: totalHeight))
                }
            }
            .navigationTitle(date.formatted(.dateTime.month(.wide).day().year()))
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(for: Exercise.self) { exercise in
                ExerciseView(
                    exercise: exercise,
                    managedObjectContext: context,
                    recommendedLift: plan.first { $0.exercise.objectID == exercise.objectID }?.recommendedLift
                )
            }
            .sheet(isPresented: $showFullTrends) {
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
                            Button("Done") {
                                showFullTrends = false
                            }
                        }
                    }
                }
            }
        }
    }

    private func planSheetDragGesture(totalHeight: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { value in
                dragOffset = value.translation.height
            }
            .onEnded { value in
                let snapThreshold = totalHeight * Constants.snapThresholdFraction
                withAnimation(Constants.snapAnimation) {
                    if value.translation.height < -snapThreshold {
                        planRestingFraction = Constants.expandedFraction
                    } else if value.translation.height > snapThreshold {
                        planRestingFraction = Constants.collapsedFraction
                    }
                    dragOffset = 0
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
    TodayView(
        date: Date(),
        trendsText: trendsText,
        onSettingsChanged: nil,
        plan: $plan,
        movementTypes: $movementTypes
    )
    .environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
}
