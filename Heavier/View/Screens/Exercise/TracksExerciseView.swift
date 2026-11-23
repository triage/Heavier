//
//  TracksExerciseView.swift
//  Heavier
//

import SwiftUI

/// Marks the modified screen as showing `exercise` while it is on screen, so Siri's
/// `RecordLiftIntent` knows which exercise the user is looking at (`ExerciseViewTracker`).
private struct TracksExerciseView: ViewModifier {
    let exercise: Exercise

    /// This appearance's token; it only clears what it recorded itself.
    @State private var token: UUID?
    @Environment(\.scenePhase) private var scenePhase

    private let tracker = ExerciseViewTracker()

    func body(content: Content) -> some View {
        content
            .onAppear {
                token = tracker.startedViewing(exerciseName: exercise.name)
            }
            .onDisappear {
                if let token {
                    tracker.stoppedViewing(token: token)
                }
                token = nil
            }
            .onChange(of: scenePhase) { _, _ in
                // Leaving the app (or Siri covering it) with this screen open keeps it
                // the exercise the user was last looking at.
                if let token {
                    tracker.stillViewing(token: token)
                }
            }
    }
}

extension View {
    /// Record `exercise` as the one on screen while this view is visible.
    func tracksExerciseView(_ exercise: Exercise) -> some View {
        modifier(TracksExerciseView(exercise: exercise))
    }
}
