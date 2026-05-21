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
    @Binding var isPlanLoaded: Bool
    @Environment(\.managedObjectContext) var context

    @State private var showFullTrends = false
    /// Resting detent of the plan sheet. Snaps between minimized, collapsed, and expanded.
    @State private var detent: Detent = .collapsed
    /// Live drag translation while the user is dragging the sheet. Negative means dragging up.
    @State private var dragOffset: CGFloat = 0

    private enum Detent {
        case minimized
        case collapsed
        case expanded

        var fraction: CGFloat {
            switch self {
            case .minimized: return Constants.minimizedFraction
            case .collapsed: return Constants.collapsedFraction
            case .expanded: return Constants.expandedFraction
            }
        }
    }

    private enum Constants {
        /// Sheet height fraction when minimized (just a peek at the bottom)
        static let minimizedFraction: CGFloat = 0.1
        /// Sheet height fraction in the default (collapsed) state
        static let collapsedFraction: CGFloat = 0.5
        /// Sheet height fraction when fully expanded
        static let expandedFraction: CGFloat = 0.95
        /// Drag distance, as a fraction of screen height, needed to snap to the adjacent detent
        static let snapThresholdFraction: CGFloat = 0.1
        /// Background-trends scroll offset (pts) past which the plan sheet auto-minimizes
        static let trendsScrollMinimizeOffset: CGFloat = 20
        /// Corner radius of the floating plan sheet
        static let sheetCornerRadius: CGFloat = 20
        /// Width of the drag handle pill
        static let handleWidth: CGFloat = 36
        /// Height of the drag handle pill
        static let handleHeight: CGFloat = 5
        /// Height of the tappable area containing the drag handle pill
        static let handleTouchTargetHeight: CGFloat = 44
        /// Spring animation used when the sheet snaps between detents
        static let snapAnimation: Animation = .spring(response: 0.4, dampingFraction: 0.8)
        /// Spring animation used when the sheet first animates up after loading
        static let revealAnimation: Animation = .spring(response: 0.5, dampingFraction: 0.85)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let safeAreaBottom = geometry.safeAreaInsets.bottom
                // Total height including the bottom safe area so the sheet can extend into it.
                let totalHeight = geometry.size.height + safeAreaBottom
                let minHeight = totalHeight * Constants.minimizedFraction
                let maxHeight = totalHeight * Constants.expandedFraction
                let restingHeight = totalHeight * detent.fraction
                // Sheet grows/shrinks live with the drag; clamped between the min/max detents.
                let sheetHeight = min(max(restingHeight - dragOffset, minHeight), maxHeight)

                ZStack(alignment: .top) {
                    // Background: WorkoutTrendsView at 100% height, aligned to top
                    ScrollView {
                        WorkoutTrendsView(date: date, trendsText: trendsText, onSettingsChanged: onSettingsChanged)
                            .padding(.horizontal, Theme.Spacing.edgesDefault)
                            .frame(minHeight: geometry.size.height, alignment: .top)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .onScrollGeometryChange(for: Bool.self) { scrollGeometry in
                        scrollGeometry.contentOffset.y > Constants.trendsScrollMinimizeOffset
                    } action: { _, isScrolledPastThreshold in
                        if isScrolledPastThreshold && detent != .minimized {
                            withAnimation(Constants.snapAnimation) {
                                detent = .minimized
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        showFullTrends = true
                    }

                    // Floating PlanView sheet, always pinned to the bottom of the screen.
                    VStack(spacing: 0) {
                        // Drag handle — pill is visually small but sits inside a tall touch target.
                        ZStack {
                            Color.clear
                            RoundedRectangle(cornerRadius: Constants.handleHeight / 2)
                                .fill(Color.secondary.opacity(0.3))
                                .frame(width: Constants.handleWidth, height: Constants.handleHeight)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: Constants.handleTouchTargetHeight)
                        .contentShape(Rectangle())

                        PlanView(plan: $plan, movementTypes: $movementTypes, bottomPadding: safeAreaBottom)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: sheetHeight)
                    .background(Color(UIColor.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: Constants.sheetCornerRadius))
                    .shadow(color: Color.black.opacity(0.20), radius: 20, x: 0, y: -5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
                    // Hidden off-screen until the plan finishes loading, then animates up.
                    .offset(y: isPlanLoaded ? 0 : sheetHeight)
                    .animation(Constants.revealAnimation, value: isPlanLoaded)
                    .gesture(planSheetDragGesture(totalHeight: totalHeight))
                }
            }
            .navigationTitle(date.formatted(.dateTime.month(.wide).day().year()))
            .navigationBarTitleDisplayMode(.inline)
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
                        // Drag up → step to the next larger detent
                        switch detent {
                        case .minimized: detent = .collapsed
                        case .collapsed: detent = .expanded
                        case .expanded: break
                        }
                    } else if value.translation.height > snapThreshold {
                        // Drag down → step to the next smaller detent
                        switch detent {
                        case .expanded: detent = .collapsed
                        case .collapsed: detent = .minimized
                        case .minimized: break
                        }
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
    @Previewable @State var isPlanLoaded: Bool = true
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
        movementTypes: $movementTypes,
        isPlanLoaded: $isPlanLoaded
    )
    .environment(\.managedObjectContext, PersistenceController.preview.container.viewContext)
}
