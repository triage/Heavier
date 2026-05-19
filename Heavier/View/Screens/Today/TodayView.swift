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
    @State private var planSheetHeight: CGFloat = 0.5 // 50% or 95%
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let safeAreaBottom = geometry.safeAreaInsets.bottom
                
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
                    
                    // Floating PlanView
                    VStack(spacing: 0) {
                        // Drag handle
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(Color.secondary.opacity(0.3))
                            .frame(width: 36, height: 5)
                            .padding(.top, 8)
                            .padding(.bottom, 4)
                        
                        PlanView(plan: $plan, movementTypes: $movementTypes, bottomPadding: safeAreaBottom)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .frame(height: geometry.size.height * planSheetHeight)
                    .background(Color(UIColor.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .shadow(color: Color.black.opacity(0.15), radius: 20, x: 0, y: -5)
                    .offset(y: geometry.size.height * (1 - planSheetHeight) + dragOffset)
                    .ignoresSafeArea(edges: .bottom)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                // Allow dragging in both directions
                                if planSheetHeight < 1.0 && value.translation.height < 0 {
                                    // Dragging up - restrict to not go negative
                                    dragOffset = max(value.translation.height, -geometry.size.height * (1.0 - planSheetHeight))
                                } else if planSheetHeight > 0.5 && value.translation.height > 0 {
                                    // Dragging down
                                    dragOffset = value.translation.height
                                }
                            }
                            .onEnded { value in
                                let threshold = geometry.size.height * 0.1
                                withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                                    if value.translation.height < -threshold {
                                        // Dragged up significantly
                                        if planSheetHeight == 0.5 {
                                            planSheetHeight = 0.95
                                        } else if planSheetHeight == 0.95 {
                                            planSheetHeight = 1.0
                                        }
                                    } else if value.translation.height > threshold {
                                        // Dragged down significantly
                                        if planSheetHeight == 1.0 {
                                            planSheetHeight = 0.95
                                        } else if planSheetHeight == 0.95 {
                                            planSheetHeight = 0.5
                                        }
                                    }
                                    dragOffset = 0
                                }
                            }
                    )
                    .onTapGesture {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                            if planSheetHeight == 0.5 {
                                planSheetHeight = 0.95
                            } else if planSheetHeight == 0.95 {
                                planSheetHeight = 1.0
                            } else {
                                planSheetHeight = 0.5
                            }
                        }
                    }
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
